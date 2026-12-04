local ADDON, EditMode = ...
-- Catalogue spawning: build the command, send it, adopt the object the server spawns.
--
-- The command-correlated successful result supplies the exact created spawn ID. A normalized
-- object observation for that ID supplies the client handoff, in either arrival order. Neither
-- entry equality nor proximity authorizes adoption. Foreground ownership is captured at enqueue.

local Spawn = {}

local WMO_TYPES = { [14] = true, [15] = true, [33] = true, [38] = true, [43] = true, [54] = true }

local PLACEHOLDER_FILEID    = 130738        -- the GODI placeholder model...
local PLACEHOLDER_DISPLAYID = -804602       -- ...only spawns under this negative display id
local TIMEOUT     = 3                       -- feedback deadline, never a cancellation/drain proof
local STANDALONE_ACK_TIMEOUT = 10
local CMD_MAX     = 250                     -- AddonCommands hard-error()s at >= 250 (AddonCommands.lua:285)
local RECENT_PER_PHASE = 20
local RECENT_TOTAL     = 100
local REQUEST_QUEUE_MAX = 32
local PREVIEW_ACK_TIMEOUT = 2.0             -- the DLL now reads the file before creating a preview
local PREVIEW_ACK_STEP = 0.05
local PREVIEW_MODE_WMO = 0
local PREVIEW_MODE_M2 = 1
-- A record whose name, listfile entry or patch data proves neither WMO nor M2 asks the DLL
-- which loader its file needs, through AssetFamily (the one owner of that question slot; a
-- placement's question goes ahead of the Catalogue tiles'). WoW's M2 loader crashes on a WMO, so
-- a record without an answer never starts a native preview; the server spawns it and Edit Mode
-- carries it instead.
local ASSET_FAMILY_WMO, ASSET_FAMILY_M2 = 1, 2
local familyWait                            -- the outstanding question; any newer placement drops it

local pending   = nil       -- single in-flight spawn: request identity, origin and optional target
local lastSpawn = nil       -- last confirmed adoption, for /editmode catdebug
local previewIdx = nil      -- catalogue record currently represented by the DLL's pure visual
local previewPhase, previewBeginSeq = nil, nil
local previewFileID, previewDisplayID, previewGeneration = nil, nil, nil
local previewOptions, previewDrop
local requestQueue, activeRequest = {}, nil
local foregroundRequest
local pumpQueue
local observations, observationOrder = {}, {}
local OBSERVATION_LIMIT = 128
local observationSerial = 0
local lateJoins, lateJoinOrder = {}, {}     -- released requests whose exact created ID can still join
local LATE_JOIN_LIMIT = 16
local tryAdopt

-- Degraded-sender notice. Each affected spawn also raises the warning through the shared
-- transient-feedback service.
Spawn.lastWarning = nil

local function opcodes()
    local transport=EditMode.GameObjectTransport
    return transport and transport.Opcodes()
end
local function fallbackTransport()
    if EditMode.IsFallbackTransport then return EditMode.IsFallbackTransport() end
    return EditMode.sendIsFallback
end
-- The editor is loaded but Edit Mode is closed. (A pending spawn's `standalone` means no editor at
-- all, and without one there is no object service to ask.)
local function outsideEditMode()
    local host = EditMode.GetEditor and EditMode.GetEditor()
    return host and host.IsEditMode and not host.IsEditMode() or false
end

function Spawn.GetLast()    return lastSpawn end
function Spawn.GetPending() return pending end
function Spawn.GetPreview() return previewIdx end

-- ========================================================================================
-- Helpers
-- ========================================================================================
local function curPhase()
    if not (C_Epsilon and C_Epsilon.GetPhaseId) then return nil end
    local ok, p = pcall(C_Epsilon.GetPhaseId)
    return ok and tonumber(p) or nil
end

local function currentContext()
    return EditMode.GetOperationContext and EditMode.GetOperationContext() or tostring(curPhase())
end

local function contextMatches(context)
    if EditMode.ContextMatches then return EditMode.ContextMatches(context) end
    return currentContext() == context
end

local function selectionToken()
    return EditMode.GetSelectionToken and EditMode.GetSelectionToken()
        or tonumber(EPSILON_EDIT_MODE_SELGEN) or 0
end

local function fail(idx, msg)
    EditMode.Cat.Fire("SPAWN_FAILED", idx, msg)
end

-- The runtime keeps a committed placement's preview where it was put until the spawned object
-- arrives. It lets go of every placement through EPSILON_EDIT_MODE_PLACEHOLDSETTLED: those whose
-- spawn has settled (created, refused or never sent). A spawn still queued or in flight keeps the
-- number below its own placement sequence.
local holdSeen = 0
local function settleHolds()
    local lowest
    local function consider(token)
        local seq = token and token.holdSeq
        if seq and (not lowest or seq < lowest) then lowest = seq end
    end
    consider(activeRequest)
    for i = 1, #requestQueue do consider(requestQueue[i]) end
    -- Nothing was placed through the runtime yet (or the Catalogue runs without the editor).
    if not lowest and holdSeen == 0 then return end
    local settled = lowest and lowest - 1 or holdSeen
    if EPSILON_EDIT_MODE_PLACEHOLDSETTLED ~= settled then EPSILON_EDIT_MODE_PLACEHOLDSETTLED = settled end
end

local function finishRequest(token)
    if activeRequest ~= token then return end
    activeRequest = nil
    settleHolds()
    C_Timer.After(0, function() if pumpQueue then pumpQueue() end end)
end

-- Clears the in-flight spawn iff it is still the one the caller armed. Returns true when it was.
local function clearIfMine(mine)
    if pending ~= mine then return false end
    pending = nil
    if EditMode.SetPendingAdoption then EditMode.SetPendingAdoption(false, mine.ownerToken) end
    return true
end

-- Front-insert, then trim on the WRITE side: at most 20 entries of this phase (a busy phase must
-- not evict another phase's history) and 100 overall so SavedVariables stays bounded.
local function pushRecent(phase, guid, displayid, name)
    local c = EditMode.db and EditMode.db.catalogue
    if not c then return end
    c.recent = c.recent or {}
    local r = c.recent
    table.insert(r, 1, { phase = phase, guid = tostring(guid), displayid = displayid,
                         name = name, t = time() })
    local seen, i = 0, 1
    while i <= #r do
        if r[i] and r[i].phase == phase then
            seen = seen + 1
            if seen > RECENT_PER_PHASE then table.remove(r, i) else i = i + 1 end
        else
            i = i + 1
        end
    end
    while #r > RECENT_TOTAL do table.remove(r) end
end

-- ========================================================================================
-- Request pipeline
-- ========================================================================================
local function markUnknown(mine, reason)
    if pending ~= mine then return end
    mine.status = "unknown"
    if mine.unconfirmedReported then return end
    mine.unconfirmedReported = true
    EditMode.Cat.Fire("SPAWN_UNCONFIRMED", mine.idx)
end

local function lateJoinKey(p) return tostring(p.context) .. "|" .. tostring(p.createdSpawn) end

-- Frees the browser from a sent spawn that cannot settle normally. A sent command is never
-- retried. An exact created ID stays joinable, so a late observation still reconciles it.
local function releasePending(mine)
    if pending ~= mine then return false end
    if mine.createdSpawn then
        local key = lateJoinKey(mine)
        if not lateJoins[key] then lateJoinOrder[#lateJoinOrder + 1] = key end
        lateJoins[key] = mine
        while #lateJoinOrder > LATE_JOIN_LIMIT do lateJoins[table.remove(lateJoinOrder, 1)] = nil end
    end
    clearIfMine(mine)
    finishRequest(mine.token)
    return true
end

-- Like the standalone timeout: also discard unsent clicks queued behind the unconfirmed one.
-- An earlier interim "unconfirmed" notice already told the player; do not repeat it.
local function releaseUnconfirmed(mine, reason, warning)
    if pending ~= mine then return false end
    if mine.createdSpawn and tryAdopt(mine) then return true end
    local reported = mine.unconfirmedReported
    markUnknown(mine, reason)
    wipe(requestQueue)
    releasePending(mine)
    settleHolds()
    if warning and not reported and EditMode.Feedback and EditMode.Feedback.Warning then
        EditMode.Feedback.Warning(warning)
    end
    return true
end
local UNCONFIRMED_WARNING = "The server didn't confirm the spawn. Check the world before spawning again."

-- A finished "unknown" is final: no further status arrives for this operation.
local function releaseFinalUnknown(mine, operation)
    local created = operation.createdSpawn and tostring(operation.createdSpawn)
    if created and created:match("^%d+$") and created ~= "0" then mine.createdSpawn = created end
    return releaseUnconfirmed(mine, "the command outcome is unconfirmed", UNCONFIRMED_WARNING)
end

local function completeCommand(mine, success, rows, operation)
    if pending ~= mine then return end
    if operation then mine.operation = operation end
    if operation and operation.status == "unknown" then
        if operation.finished then return releaseFinalUnknown(mine, operation) end
        return markUnknown(mine, "the command outcome is not yet known")
    end
    if success == false then
        if clearIfMine(mine) then
            local messages = rows
            if type(messages) == "table" and type(messages[1]) == "table" then messages = messages[1] end
            local msg = type(messages) == "table" and messages[1] or operation and operation.reason or "Creation failed"
            fail(mine.idx, msg)
            finishRequest(mine.token)
        end
        return
    end
    -- Ordinary standalone spawning finishes on the command acknowledgement. It
    -- has no cursor to adopt and must never wait for an editor's object observer.
    if mine.standalone then
        clearIfMine(mine)
        EditMode.Cat.Fire("SPAWN_CONFIRMED", mine.idx)
        finishRequest(mine.token)
        return
    end
    local created = operation and operation.createdSpawn
    if not created and EditMode.ExtractCreatedSpawnId then
        created = EditMode.ExtractCreatedSpawnId(rows)
    end
    created = created and tostring(created)
    if not created or not created:match("^%d+$") or created == "0" then
        return markUnknown(mine, "the successful result did not identify one exact created object")
    end
    mine.createdSpawn, mine.status = created, "waiting_record"
    if tryAdopt(mine) then return end
    -- A successful command without its object observation is not a usable cursor handoff.
    -- Keep the exact ID and request alive so a late observation can still reconcile it.
    C_Timer.After(TIMEOUT, function()
        if pending == mine and mine.status == "waiting_record" then
            markUnknown(mine, "waiting for the created object's record")
        end
    end)
    -- The created ID stays joinable after this bounded wait; only the browser queue is freed.
    C_Timer.After(STANDALONE_ACK_TIMEOUT, function()
        if pending == mine and mine.createdSpawn == created then releasePending(mine) end
    end)
end

-- A pick from the Interactable view carries the gameobject template entry to spawn (positive,
-- like a saved object's recipe.entry), decided when the tile was picked. Every other pick has
-- none and spawns the catalogue row's plain template exactly as before. A recipe wins.
local function pickEntry(options)
    if type(options) ~= "table" or options.recipe then return nil end
    local entry = tonumber(options.entry)
    if entry and entry > 0 and entry < 4294967296 and entry == math.floor(entry) then return entry end
    return nil
end

local function runRequest(idx, opts, token)
    idx = tonumber(idx)
    if opts and opts.requireOpcodes and not opcodes() then
        fail(idx, "Object placement is unavailable. No object was spawned.")
        return finishRequest(token)
    end
    if token.cancelled or not contextMatches(token.context) then
        fail(idx, "The world or phase changed before this spawn was sent.")
        return finishRequest(token)
    end

    -- 1. record
    local Data = EditMode.Cat.Data
    local fileid, displayid, name
    if token.displayid then
        displayid, name = token.displayid, token.name
    else
        if not idx or type(Data) ~= "table" or type(Data.Get) ~= "function" then
            fail(idx, "The Catalogue is still loading. Try again in a moment.")
            return finishRequest(token)
        end
        local ok
        ok, fileid, displayid, name = pcall(Data.Get, idx)
        if not ok then fail(idx, "The Catalogue is still loading. Try again in a moment."); return finishRequest(token) end
        local expectedFileID = tonumber(token.expectedFileID)
        local expectedDisplayID = tonumber(token.expectedDisplayID)
        if expectedFileID and (tonumber(fileid) ~= expectedFileID
            or tonumber(displayid) ~= expectedDisplayID) then
            fail(idx, "The Catalogue changed. Try again.")
            return finishRequest(token)
        end
        if type(Data.ValidateLiveRow) == "function" then
            local valid, reason = Data.ValidateLiveRow(idx, expectedFileID or fileid,
                expectedDisplayID or displayid, token.expectedGeneration)
            if not valid then
                fail(idx, reason or "The Catalogue changed. Try again.")
                return finishRequest(token)
            end
        end
    end
    displayid = tonumber(displayid)
    if not displayid or displayid == 0 then
        fail(idx, "This object has no display id.")
        return finishRequest(token)
    end

    -- 2. placeholder special case / duplicate-FileDataID canonicalization. The catalogue hides
    --    redundant stock rows, but a favorite or stale result can still
    --    request one; spawn its generated same-model alias instead.
    if tonumber(fileid) == PLACEHOLDER_FILEID then
        displayid = PLACEHOLDER_DISPLAYID
    elseif idx and Data and type(Data.GetSpawnDisplayID) == "function" then
        local resolved = tonumber(Data.GetSpawnDisplayID(idx))
        if not resolved or resolved == 0 then
            fail(idx, "Couldn't spawn this object. Try again.")
            return finishRequest(token)
        end
        displayid = resolved
    end

    -- 3. permission gate. CanSpawn(false) -- the vocal variant's SendSystemMessage would be eaten
    --    by Edit Mode's AddMessage hook, so the shared feedback service reports it instead.
    --    (EpsilonLib GameObject.lua:33-39 `canSpawn(vocal)`, exported at :1165.)
    local GO = EpsilonLib and EpsilonLib.GameObject
    if GO and type(GO.CanSpawn) == "function" then
        local okPerm, allowed = pcall(GO.CanSpawn, false)
        if okPerm and not allowed then
            fail(idx, "No spawn permission in this phase.")
            return finishRequest(token)
        end
    end

    -- 4. degraded sender: the chat fallback never invokes callbacks and, guildless, sends nothing
    --    at all. Spawn still fires, but surface the reliability warning at the attempted action.
    if not opcodes() and fallbackTransport() then
        Spawn.lastWarning = "EpsilonLib required for reliable spawning"
        local feedback = EditMode and EditMode.Feedback
        if feedback and type(feedback.Warning) == "function" then
            feedback.Warning(Spawn.lastWarning)
        end
    end

    local target = opts and opts.target
    local scale = (not target) and opts and tonumber(opts.scale)
    -- An Interactable placed at the scale it started with sends none: the server gives it its
    -- template's own size.
    local templateSize = target and opts.templateSize
    local recipe=opts and opts.recipe
    if recipe then displayid=recipe.entry
    elseif pickEntry(opts) then displayid=pickEntry(opts) end
    -- A model that draws nothing in Stand spawns in the animation that shows it. Only the
    -- object service carries this initial state; command spawns are unchanged.
    local animation = EditMode.Cat.Animations and EditMode.Cat.Animations.For(fileid)

    local function proceed()
        if activeRequest ~= token then return end
        if token.cancelled or not contextMatches(token.context) then
            fail(idx, "The world or phase changed before this spawn was sent.")
            return finishRequest(token)
        end
        -- 6. command + length guard
        local cmd = "gobject spawn " .. tostring(displayid)
        if target then
            if not (target.x and target.y and target.z) then
                fail(idx, "Placement target was incomplete.")
                return finishRequest(token)
            end
            -- Apply the final transform in the spawn command itself. Moving the object from its
            -- selection event races the creation command and can leave it under the player.
            cmd = cmd
                .. (templateSize and "" or " scale " .. EditMode.fnum(target.scale or 1))
                .. " posx " .. EditMode.fnum(target.x)
                .. " posy " .. EditMode.fnum(target.y)
                .. " posz " .. EditMode.fnum(target.z)
                .. " pitch " .. EditMode.fnum(target.ry or 0) .. " roll " .. EditMode.fnum(target.rx or 0)
                .. " face north turn " .. EditMode.fnum(target.yaw or 0)
        elseif scale then
            cmd = cmd .. " scale " .. EditMode.fnum(scale)
        end
        local appearance=recipe and recipe.appearance
        if appearance then
            if appearance.mode==2 then cmd=cmd..(" overlay %d %d %d %d %d"):format(unpack(appearance.color))
            elseif appearance.mode==1 then local c=appearance.color;cmd=cmd..(" tint %d %d %d %d"):format(c[1],c[2],c[3],c[5])
            elseif (appearance.spell or 0)>0 then cmd=cmd.." spell "..appearance.spell end
        end
        if not opcodes() and #cmd >= CMD_MAX then
            fail(idx, "Spawn command too long.")
            return finishRequest(token)
        end

        -- Lite's owner also handles replacing/cancelling an unplaced object.
        -- Let it own the entire operation instead of borrowing only native Grab.
        if not target and EditMode.WantsSpawnCarry and EditMode.WantsSpawnCarry() then
            local notified = false
            local function result(success, rows, operation)
                if notified then return end
                notified = true
                if token.cancelled or not contextMatches(token.context) then return end
                if success then
                    EditMode.Cat.Fire("SPAWN_CONFIRMED", idx)
                else
                    local messages = rows
                    if type(messages) == "table" and type(messages[1]) == "table" then messages = messages[1] end
                    local msg = type(messages) == "table" and messages[1] or operation and operation.reason or "Couldn't spawn that object."
                    fail(idx, msg)
                end
            end
            local family = 0
            if idx and Data then
                if type(Data.IsWMO) == "function" and Data.IsWMO(idx) then family = 1
                elseif type(Data.IsM2) == "function" and Data.IsM2(idx) then family = 2 end
            end
            local fdid = tonumber(fileid)
            -- The shared owner chooses hidden spawning when this identity is usable,
            -- otherwise normal spawning followed by exact acknowledged adoption.
            EditMode.Cat.Fire("SPAWN_SENT", idx)
            local ok, accepted, reason = pcall(EditMode.DelegateSpawnWithGrab, cmd, result,
                { context = token.context, family = family, fileID = fdid,
                  creation={entry=displayid,scale=scale,animation=animation,visibility=recipe and recipe.visibility,
                      pose=recipe and recipe.pose,appearance=appearance,select=true} })
            if not ok then
                reason, accepted = "Spawn with Grab failed. Check the world before trying again.", false
            end
            if not accepted then result(false, { reason or "Spawn with Grab is unavailable." }) end
            -- A subsequent click belongs to SpawnWithGrab's replacement lifecycle.
            return finishRequest(token)
        end

        pending = { idx = idx, fileid = fileid, displayid = displayid, t = GetTime(), phase = token.phase,
                    context = token.context, ownerToken = token.ownerToken,
                    name = name, target = target, status = "queued",
                    minimumObservation = observationSerial + 1,
                    cursorCarry = opts and opts.cursorCarry and true or false, token = token,
                    standalone = EditMode.GetEditor and not EditMode.GetEditor() }
        local mine = pending
        if EditMode.SetPendingAdoption then EditMode.SetPendingAdoption(true, mine.ownerToken) end
        EditMode.Cat.Fire("SPAWN_SENT", idx)

        local function onStatus(operation, status)
            if pending ~= mine then return end
            mine.operation = operation
            if status == "unknown" then
                if operation and operation.finished then
                    releaseFinalUnknown(mine, operation)
                else
                    markUnknown(mine, "the command outcome is not yet known")
                end
            elseif status == "confirmed" then
                if operation.objectService and operation.observation then Spawn.ObserveRecord(operation.observation) end
                completeCommand(mine, true, operation.rows, operation)
            elseif status == "rejected" or status == "cancelled" then
                completeCommand(mine, false, operation.rows, operation)
            elseif status == "running" then
                mine.status = status
            end
        end
        local sent,operation,reason
        if opcodes() then
            local placement=target and {x=target.x,y=target.y,z=target.z,rx=target.rx or 0,ry=target.ry or 0,rz=target.yaw or 0,
                    scale=not templateSize and (target.scale or 1) or nil}
                or scale and {scale=scale} or nil
            if appearance then placement=placement or {};placement.appearance=appearance end
            if animation then placement=placement or {};placement.animation=animation end
            if recipe and recipe.visibility then placement=placement or {};placement.visibility=recipe.visibility end
            -- Outside Edit Mode the server selects the new object, as `.gob sel` would. Inside it,
            -- Edit Mode selects its own way.
            sent,operation,reason=pcall(EditMode.ObjectEditing.Create,displayid,placement,onStatus,
                outsideEditMode() and {select=true} or nil)
        else
            sent,operation,reason=pcall(EditMode.send,cmd,function(success,rows,op)
                completeCommand(mine,success,rows,op)
            end,false,{context=token.context,kind="create",onStatus=onStatus})
        end
        if not sent then
            reason, operation = tostring(operation), nil
        end
        if pending == mine then
            mine.operation = operation or mine.operation
            if not operation and reason then
                completeCommand(mine, false, { tostring(reason) })
            elseif not opcodes() and fallbackTransport() then
                markUnknown(mine, "the chat transport cannot confirm creation")
                -- No callback can arrive on the normal chat route. Release this
                -- request so one fallback spawn cannot permanently block the browser.
                if mine.standalone then clearIfMine(mine); finishRequest(token)
                else
                    -- An editor host may still deliver a late result; wait a bounded time.
                    C_Timer.After(STANDALONE_ACK_TIMEOUT, function()
                        releaseUnconfirmed(mine, "the chat transport cannot confirm creation", UNCONFIRMED_WARNING)
                    end)
                end
            elseif mine.standalone then
                C_Timer.After(STANDALONE_ACK_TIMEOUT, function()
                    -- A timeout cannot undo a sent command. Discard only unsent
                    -- clicks, never retry it, and allow a new explicit action.
                    releaseUnconfirmed(mine, "the server response was not received",
                        "Spawn result not received. Check the world before trying again.")
                end)
            end
        end
    end

    -- The shared coordinator owns selection-dependent ordering, including resolver traffic.
    proceed()
end

-- Serialize requests through their correlated result and exact object observation. A timeout
-- retains the active request. Repeat placement can enqueue faster than a server round trip.
local function enqueueRequest(idx, opts, expectedIdentity, displayid, name)
    idx = tonumber(idx)
    if not idx and not displayid then return end
    if #requestQueue >= REQUEST_QUEUE_MAX then
        return fail(idx, "Too many objects are waiting to spawn. Give it a moment.")
    end
    local target = opts and opts.target
    local normalizedOpts
    if opts then
        normalizedOpts = {
            scale = tonumber(opts.scale),
            cursorCarry = opts.cursorCarry and true or false,
            requireOpcodes = opts.requireOpcodes and true or false,
            entry = pickEntry(opts),
        }
        normalizedOpts.templateSize = opts.templateSize and target and normalizedOpts.entry and true or nil
        if opts.recipe then
            local host=EditMode.GetEditor and EditMode.GetEditor()
            normalizedOpts.recipe=host and host.Hotbar and host.Hotbar.NormalizeRecipe(opts.recipe)
            if not normalizedOpts.recipe then return fail(idx,"This saved object is incomplete. Sample it again.") end
            if not target and not normalizedOpts.scale then normalizedOpts.scale = normalizedOpts.recipe.pose.scale end
        end
        if target then
            normalizedOpts.target = {
                x = tonumber(target.x), y = tonumber(target.y), z = tonumber(target.z),
                yaw = tonumber(target.yaw), scale = tonumber(target.scale),
                rx = tonumber(target.rx), ry = tonumber(target.ry),
            }
        end
    end
    local expectedFileID, expectedDisplayID, expectedGeneration
    if type(expectedIdentity) == "table" then
        expectedFileID = tonumber(expectedIdentity.fileid)
        expectedDisplayID = tonumber(expectedIdentity.displayid)
        expectedGeneration = tonumber(expectedIdentity.generation)
    elseif idx then
        local Data = EditMode.Cat and EditMode.Cat.Data
        if Data and type(Data.Get) == "function" then
            expectedFileID, expectedDisplayID = Data.Get(idx)
            expectedGeneration = type(Data.GetGeneration) == "function" and Data.GetGeneration() or nil
        end
    end
    local token = {
        idx = idx,
        opts = normalizedOpts,
        expectedFileID = expectedFileID,
        expectedDisplayID = expectedDisplayID,
        expectedGeneration = expectedGeneration,
        displayid = displayid,
        name = name,
        context = currentContext(),
        phase = curPhase(),
        ownerToken = selectionToken(),
        holdSeq = opts and tonumber(opts.holdSeq) or nil,
    }
    requestQueue[#requestQueue + 1] = token
    foregroundRequest = token
    settleHolds()
    if pumpQueue then pumpQueue() end
    return true
end

function Spawn.Request(idx, opts, expectedIdentity)
    return enqueueRequest(idx, opts, expectedIdentity)
end

-- Chat links carry an exact signed display ID, independently of mutable catalogue row indices.
function Spawn.RequestDisplayID(displayid, opts)
    displayid = tonumber(displayid)
    if not displayid or displayid >= 0 or displayid < -2147483648
        or displayid ~= math.floor(displayid) then return false end
    return enqueueRequest(nil, opts, nil, displayid)
end

pumpQueue = function()
    if activeRequest or pending or #requestQueue == 0 then return end
    local token = table.remove(requestQueue, 1)
    activeRequest = token
    runRequest(token.idx, token.opts, token)
end

-- Start placement without creating a server object. M2 records use Blizzard's native
-- SpellWorldObject owner; the addon publishes its exact GameObjectDisplayInfo row alongside fdid.
-- WMOs use the exact same cursor ray / click / atomic-target spawn transaction without trying to
-- instantiate their file through the M2-only visual API.
function Spawn.RecordPick(idx)
    local D = EditMode.Cat and EditMode.Cat.Data
    local c = EditMode.db and EditMode.db.catalogue
    if not (D and D.Get and c) then return end
    local fid, did, name = D.Get(idx)
    if not fid or not did then return end
    c.recentPicks = type(c.recentPicks) == "table" and c.recentPicks or {}
    for i = #c.recentPicks, 1, -1 do
        if c.recentPicks[i].fileid == fid and c.recentPicks[i].displayid == did then table.remove(c.recentPicks, i) end
    end
    table.insert(c.recentPicks, 1, { fileid = fid, displayid = did, name = name })
    while #c.recentPicks > 24 do table.remove(c.recentPicks) end
    EditMode.Cat.Fire("RECENT_PICKS_CHANGED")
end
function Spawn.GetRecentPicks()
    local c = EditMode.db and EditMode.db.catalogue
    local picks = c and c.recentPicks or {}
    local D = EditMode.Cat and EditMode.Cat.Data
    if not (D and D.IsFileAvailable) then return picks end
    if D.IsReady and not D.IsReady() then return {} end
    local out = {}
    for _, pick in ipairs(picks) do
        if D.IsFileAvailable(pick.fileid) then out[#out + 1] = pick end
    end
    return out
end
-- Recent's Clear: empties the strip. Spawned objects and their history are untouched.
function Spawn.ClearRecentPicks()
    local c = EditMode.db and EditMode.db.catalogue
    if not (c and type(c.recentPicks) == "table" and #c.recentPicks > 0) then return false end
    c.recentPicks = {}
    EditMode.Cat.Fire("RECENT_PICKS_CHANGED")
    return true
end
-- The record whose placement preview is on the cursor, or nil. The catalogue glows its cell.
function Spawn.GetPlacementRecord() return previewIdx end

local beginPlacement, preparePlacement

-- Spawns the record at the player and lets Edit Mode carry it to the cursor. The server creates
-- it with its real type, so no client preview ever has to guess the file's loader.
local function spawnWithCarry(idx, options)
    return Spawn.Request(idx, { cursorCarry = true, recipe = options and options.recipe,
        entry = pickEntry(options) })
end

local function assetFamilies()
    return EditMode.Cat and EditMode.Cat.AssetFamily
end

local function dropFamilyWait()
    local wait = familyWait
    familyWait = nil
    local families = assetFamilies()
    if wait and families then families.Drop(wait) end
end

local function askAssetFamily(idx, options, fileid, drop)
    local wait
    wait = assetFamilies().Resolve(fileid, function(family)
        if familyWait ~= wait then return end
        familyWait = nil
        if family == nil then
            if drop then return fail(idx, "The object preview could not start. No object was spawned.") end
            -- A slow answer is not kept; the next pick asks again.
            return spawnWithCarry(idx, options)
        end
        -- AssetFamily remembers the answer, so this returns with a known family.
        if drop then return preparePlacement(idx, options, drop) end
        return beginPlacement(idx, options)
    end)
    if not wait then
        if drop then return fail(idx, "The object preview could not start. No object was spawned.") end
        return spawnWithCarry(idx, options)
    end
    familyWait = wait
end

function Spawn.BeginPlacement(idx,options)
    Spawn.RecordPick(idx)
    return beginPlacement(idx, options)
end

beginPlacement = function(idx, options)
    dropFamilyWait()
    if EditMode.CanUseCursorPlacement and not EditMode.CanUseCursorPlacement() then
        return Spawn.Request(idx, { cursorCarry = EditMode.WantsSpawnCarry and EditMode.WantsSpawnCarry(),
            recipe = options and options.recipe, entry = pickEntry(options) })
    end
    return preparePlacement(idx, options)
end

-- An explicit world drop owns its location regardless of either Grab-new-spawns setting.
-- Never fall back to a spawn at the player.
-- identity is the drag payload; its entry is the template a tile dragged from the
-- Interactable view spawns.
function Spawn.DropAtScreen(idx, x, y, identity)
    if not opcodes() then return false end
    x, y = tonumber(x), tonumber(y)
    if not (x and y and x >= 0 and x <= 1 and y >= 0 and y <= 1) then return false end
    local D = EditMode.Cat and EditMode.Cat.Data
    if not (D and D.Get) then return false end
    local fileid, displayid = D.Get(idx)
    if not fileid or (identity and (identity.fileid ~= fileid or identity.displayid ~= displayid)) then return false end
    Spawn.AbortPlacement()
    Spawn.RecordPick(idx)
    local entry = pickEntry(identity)
    preparePlacement(idx, entry and { entry = entry } or nil, { x = x, y = y, fileid = fileid, displayid = displayid,
        generation = D.GetGeneration and D.GetGeneration(), context = currentContext() })
    return true
end

local function dropFailure()
    if not previewDrop or tonumber(EPSILON_EDIT_MODE_PLACEDROPACK) ~= previewBeginSeq then return end
    local status = tonumber(EPSILON_EDIT_MODE_PLACEDROPSTATUS)
    if status == 2 then return "No placeable surface found" end
    if status == 3 then return "The object could not be placed. No object was spawned." end
end

local function cancelNativeDrop()
    if previewDrop and previewBeginSeq then
        EPSILON_EDIT_MODE_PLACEDROPCANCELSEQ = previewBeginSeq
    end
end

preparePlacement = function(idx, options, drop)
    cancelNativeDrop()
    idx = tonumber(idx)
    local Data = EditMode.Cat and EditMode.Cat.Data
    if not (idx and Data and Data.Get) then return end
    local fileid, displayid = Data.Get(idx)
    if drop and (not contextMatches(drop.context) or fileid ~= drop.fileid or displayid ~= drop.displayid
        or (drop.generation and Data.GetGeneration and Data.GetGeneration() ~= drop.generation)) then
        return fail(idx, "The world or the Catalogue changed. Try again.")
    end
    local catalogueDisplayID = displayid
    local generation = type(Data.GetGeneration) == "function" and Data.GetGeneration() or nil
    if type(Data.ValidateLiveRow) == "function" then
        local valid, reason = Data.ValidateLiveRow(idx, fileid, displayid, generation)
        if not valid then return fail(idx, reason or "The Catalogue changed. Try again.") end
    end
    if type(Data.GetSpawnDisplayID) == "function" then
        local resolved = tonumber(Data.GetSpawnDisplayID(idx))
        if not resolved or resolved == 0 then
            return fail(idx, "Couldn't spawn this object. Try again.")
        end
        displayid = resolved
    end
    local isWmo = Data.IsWMO and Data.IsWMO(idx) and true or false

    if not fileid or fileid == 0 then
        return fail(idx, "This object has no model file for cursor placement; no object was spawned.")
    end
    local host=EditMode.GetEditor and EditMode.GetEditor()
    local requested = options
    if options and options.recipe then
        local recipe=host and host.Hotbar and host.Hotbar.NormalizeRecipe(options.recipe)
        if not recipe or recipe.fileid~=tonumber(fileid) then
            return fail(idx,"This saved object is incomplete. Sample it again.")
        end
        options={recipe=recipe}
    elseif options then
        -- Only the Interactable entry rides along; the preview and every later stamp keep it.
        -- Its template's size, when known, is where the preview starts.
        local entry = pickEntry(options)
        options = entry and { entry = entry } or nil
        local I = EditMode.Cat.Interactables
        if entry and I and I.KnownSize then
            I.AskSize(entry)
            options.size = I.KnownSize(entry)
        end
    end
    if not isWmo and not (type(Data.IsM2) == "function" and Data.IsM2(idx)) then
        local families = assetFamilies()
        local family = families and families.Get(fileid)
        if family == nil and families and families.Available() then
            return askAssetFamily(idx, requested, fileid, drop)
        end
        if family == ASSET_FAMILY_WMO then
            isWmo = true
        elseif family ~= ASSET_FAMILY_M2 then
            if drop then return fail(idx, "The object preview could not start. No object was spawned.") end
            return spawnWithCarry(idx, options)
        end
    end
    -- Catalogue-cell preview flags describe the isolated ModelScene thumbnail only. They must not
    -- disable the independent in-world ghost, which loads the M2 directly by FileDataID.
    local initialMode = isWmo and PREVIEW_MODE_WMO or PREVIEW_MODE_M2
    local scaleChosen = false
    if host and host.Hotbar and host.Hotbar.PlacementSeed then
        local pose, reason, chosen = host.Hotbar.PlacementSeed(idx, options)
        if not pose then return fail(idx, reason or "Couldn't read your placement settings. Try again.") end
        scaleChosen = chosen == true or (chosen == nil and tonumber(pose.scale) ~= 1)
    end
    -- An Interactable whose scale nothing chose keeps its template's own size until the scale
    -- is changed while placing.
    if options and pickEntry(options) and not scaleChosen then options.templateSize = true end
    -- Retire the old selection and its input owners before publishing the new
    -- preview. Dropping afterward would cancel this placement through the same lifecycle.
    if host and type(host.DropSelection) == "function" then
        host.DropSelection("Object placement started.")
    end

    foregroundRequest = nil
    previewFileID, previewDisplayID, previewGeneration = fileid, catalogueDisplayID, generation
    previewIdx = idx
    previewOptions=options
    previewDrop = drop
    previewPhase = curPhase()
    EditMode.Cat.Fire("PLACEMENT_PREVIEW", idx)

    local startPreview
    startPreview = function(mode)
        EPSILON_EDIT_MODE_PLACEFID = tonumber(fileid) or 0
        EPSILON_EDIT_MODE_PLACEDISPLAYID = math.abs(tonumber(displayid) or 0)
        EPSILON_EDIT_MODE_PLACEGHOST = mode
        -- A model hidden in Stand previews in the animation its spawn will hold.
        EPSILON_EDIT_MODE_PLACEANIM = mode ~= 0 and EditMode.Cat.Animations
            and EditMode.Cat.Animations.For(fileid) or 0
        EPSILON_EDIT_MODE_PLACEBEGINSEQ = (EPSILON_EDIT_MODE_PLACEBEGINSEQ or 0) + 1
        previewBeginSeq = EPSILON_EDIT_MODE_PLACEBEGINSEQ
        if drop then
            EPSILON_EDIT_MODE_PLACEDROPX, EPSILON_EDIT_MODE_PLACEDROPY = drop.x, drop.y
            EPSILON_EDIT_MODE_PLACEDROPSEQ = previewBeginSeq
        end

        local mySeq, deadline = previewBeginSeq, GetTime() + (drop and 8 or PREVIEW_ACK_TIMEOUT)
        local function fallback(reason)
            if previewIdx ~= idx or previewBeginSeq ~= mySeq then return end
            cancelNativeDrop()
            previewIdx, previewPhase, previewBeginSeq = nil, nil, nil
            previewFileID, previewDisplayID, previewGeneration = nil, nil, nil
            previewOptions=nil
            previewDrop=nil
            EditMode.Cat.Fire("PLACEMENT_CANCELLED", idx)
            fail(idx, "The object preview could not start. No object was spawned.")
        end
        local function pollAck()
            if previewIdx ~= idx or previewBeginSeq ~= mySeq then return end
            if drop then
                local message = dropFailure()
                if message then Spawn.AbortPlacement(); return fail(idx, message) end
                if tonumber(EPSILON_EDIT_MODE_PLACEDROPACK) == mySeq then
                    if tonumber(EPSILON_EDIT_MODE_PLACEDROPSTATUS) == 4 then Spawn.AbortPlacement() end
                    return
                end
                if GetTime() >= deadline then return fallback("drop result timed out") end
                C_Timer.After(PREVIEW_ACK_STEP, pollAck)
                return
            end
            if tonumber(EPSILON_EDIT_MODE_PLACEACKSEQ) == mySeq then
                if EPSILON_EDIT_MODE_PLACEACKOK ~= 1 then fallback("native create failed") end
                return
            end
            if GetTime() >= deadline then return fallback("native acknowledgement timed out") end
            C_Timer.After(PREVIEW_ACK_STEP, pollAck)
        end
        C_Timer.After(0, pollAck)
    end
    startPreview(initialMode)
end

local commitPlacement
function Spawn.CommitPlacement(x, y, z, yaw, scale, repeatPlacement)
    -- The placement sequence this commit was published under; its preview is held until settled.
    local holdSeq = tonumber(EPSILON_EDIT_MODE_PLACESEQ)
    if holdSeq and holdSeq > holdSeen then holdSeen = holdSeq end
    commitPlacement(x, y, z, yaw, scale, repeatPlacement, holdSeq)
    settleHolds()
end

commitPlacement = function(x, y, z, yaw, scale, repeatPlacement, holdSeq)
    local idx = previewIdx
    if not idx then return end
    -- The runtime names the begin sequence each commit belongs to.
    if tonumber(EPSILON_EDIT_MODE_PLACERESULTBEGINSEQ) ~= previewBeginSeq then return end
    if previewDrop then
        if not contextMatches(previewDrop.context) or tonumber(EPSILON_EDIT_MODE_PLACEDROPACK) ~= previewBeginSeq
            or tonumber(EPSILON_EDIT_MODE_PLACEDROPSTATUS) ~= 1 then return end
        repeatPlacement = false
    end
    -- Shift-click keeps the same visual (including its yaw, scale and lift) for another stamp.
    if not repeatPlacement then
        previewIdx, previewPhase, previewBeginSeq = nil, nil, nil
    end
    local recipe=previewOptions and previewOptions.recipe
    -- The runtime says with each click whether the wheel or a nudge changed the scale. One that
    -- does not say yet counts a scale still at its starting 1 as unchanged.
    local changed = tonumber(EPSILON_EDIT_MODE_PLACESCALESET)
    local unchanged = changed == 0 or (changed == nil and tonumber(scale) == 1)
    local templateSize = previewOptions and previewOptions.templateSize and unchanged or nil
    Spawn.Request(idx, { recipe=recipe, entry=pickEntry(previewOptions), templateSize=templateSize,
                         requireOpcodes=previewDrop ~= nil, holdSeq=not repeatPlacement and holdSeq or nil,
                         target = { x = tonumber(x), y = tonumber(y), z = tonumber(z),
                                    rx=tonumber(EPSILON_EDIT_MODE_PLACERX) or recipe and recipe.pose.rx or 0,
                                    ry=tonumber(EPSILON_EDIT_MODE_PLACERY) or recipe and recipe.pose.ry or 0,
                                    yaw = tonumber(yaw) or 0, scale = tonumber(scale) or 1 } }, {
        fileid = previewFileID, displayid = previewDisplayID, generation = previewGeneration,
    })
    if repeatPlacement then
        local host=EditMode.GetEditor and EditMode.GetEditor()
        if host and host.Hotbar and host.Hotbar.RepeatSeed then
            local _, scaleChosen = host.Hotbar.RepeatSeed(previewOptions,previewBeginSeq,tonumber(EPSILON_EDIT_MODE_PLACESEQ) or 0,
                {rx=tonumber(EPSILON_EDIT_MODE_PLACERX) or 0,ry=tonumber(EPSILON_EDIT_MODE_PLACERY) or 0,
                    rz=tonumber(yaw) or 0,scale=tonumber(scale) or 1})
            -- Spawn Randomization chose the next stamp's scale.
            if scaleChosen and previewOptions then previewOptions.templateSize = nil end
        end
    end
    if not repeatPlacement then
        previewFileID, previewDisplayID, previewGeneration = nil, nil, nil
        previewOptions=nil
        previewDrop=nil
    end
    -- A repeat (Shift) placement keeps the same preview on the cursor.
    EditMode.Cat.Fire("PLACEMENT_COMMITTED", idx, repeatPlacement and true or false)
end

function Spawn.CancelPlacement()
    -- A delayed cancel edge from an older preview cannot cancel this drop.
    if previewDrop and tonumber(EPSILON_EDIT_MODE_PLACEDROPACK) ~= previewBeginSeq then return end
    local idx = previewIdx
    local message = dropFailure()
    cancelNativeDrop()
    dropFamilyWait()
    foregroundRequest = nil
    previewIdx, previewPhase, previewBeginSeq = nil, nil, nil
    previewFileID, previewDisplayID, previewGeneration = nil, nil, nil
    previewOptions=nil
    previewDrop=nil
    if idx then EditMode.Cat.Fire("PLACEMENT_CANCELLED", idx) end
    if message then fail(idx, message) end
end

function Spawn.InterruptPlacement(reason)
    Spawn.AbortPlacement()
    for _,token in ipairs(requestQueue) do token.cancelled=true end
    wipe(requestQueue)
    settleHolds()
    if activeRequest then activeRequest.cancelled=true end
    if pending then
        local mine=pending
        mine.detached=true
        if EditMode.SetPendingAdoption then EditMode.SetPendingAdoption(false,mine.ownerToken) end
        local editor=EditMode.GetEditor and EditMode.GetEditor() or EditMode
        if editor.InteractionLifecycle and mine.operation then
            editor.InteractionLifecycle.CancelOperation(mine.operation,reason)
        end
        -- With no live operation left to cancel, nothing else can settle this request.
        if pending==mine and (not mine.operation or mine.operation.finished) then releasePending(mine) end
    end
end

function Spawn.AbortPlacement()
    local idx = previewIdx
    cancelNativeDrop()
    -- A world drop can replace a normal preview and fail before publishing its
    -- own begin. Retire that predecessor through the Release-build mailbox too.
    if previewBeginSeq then EPSILON_EDIT_MODE_PLACEDROPCANCELSEQ = previewBeginSeq end
    dropFamilyWait()
    foregroundRequest = nil
    previewIdx, previewPhase, previewBeginSeq = nil, nil, nil
    previewFileID, previewDisplayID, previewGeneration = nil, nil, nil
    previewOptions=nil
    previewDrop=nil
    if idx then
        EditMode.Cat.Fire("PLACEMENT_CANCELLED", idx)
    end
end

local function resetRequests()
    wipe(requestQueue)
    foregroundRequest = nil
    local old = pending
    pending, activeRequest = nil, nil
    settleHolds()
    wipe(observations)
    wipe(observationOrder)
    wipe(lateJoins)
    wipe(lateJoinOrder)
    if old and EditMode.SetPendingAdoption then
        EditMode.SetPendingAdoption(false, old.ownerToken)
    end
    if old then EditMode.Cat.Fire("SPAWN_UNCONFIRMED", old.idx) end
end

local contextAtLastCheck = currentContext()
local function checkPlacementPhase()
    local context = currentContext()
    if context == contextAtLastCheck then return end
    contextAtLastCheck = context
    Spawn.AbortPlacement()
    resetRequests()
end

local lifetime = CreateFrame("Frame")
lifetime:SetScript("OnEvent", function()
    Spawn.AbortPlacement()
    resetRequests()
end)
-- Watches only once the Catalogue wakes (Core.lua).
local function watch()
    contextAtLastCheck = currentContext()
    lifetime:RegisterEvent("PLAYER_LEAVING_WORLD")
    if EpsilonLib and EpsilonLib.EventManager and EpsilonLib.EventManager.Register then
        pcall(EpsilonLib.EventManager.Register, EpsilonLib.EventManager, "EPSILON_PHASE_CHANGE",
            checkPlacementPhase)
    end
    C_Timer.NewTicker(1, checkPlacementPhase)
end
if EditMode.RegisterLoginCallback then EditMode.RegisterLoginCallback(watch) else watch() end
-- The editor's CatalogueIntegration aborts placement when Edit Mode exits.

-- ========================================================================================
-- Exact creation result + normalized object observation join.
-- ========================================================================================
tryAdopt = function(p)
    local released = pending ~= p
    if released and lateJoins[lateJoinKey(p)] ~= p then return false end
    if not p.createdSpawn or not contextMatches(p.context) then return false end
    local cached = observations[tostring(p.context) .. "|" .. p.createdSpawn]
    if not cached or cached.serial < p.minimumObservation then return false end
    local record = cached.record
    local guid, entry = record.spawn, tonumber(record.entry)
    local x, y, z = tonumber(record.x), tonumber(record.y), tonumber(record.z)
    if not entry or not x or not y or not z then return false end
    local objType = tonumber(record.objType)
    local adoptedWmo = objType and WMO_TYPES[objType] and true or false
    local Data = EditMode.Cat.Data
    if p.idx and objType and Data and Data.IsWMO then
        local okWmo, expect = pcall(Data.IsWMO, p.idx)
        if okWmo and expect then adoptedWmo = true end
        if okWmo and ((expect and true or false) ~= (WMO_TYPES[objType] and true or false)) then
        end
    elseif p.idx and Data and Data.IsWMO then
        local okWmo, expect = pcall(Data.IsWMO, p.idx)
        if okWmo and expect then adoptedWmo = true end
    end

    if released then lateJoins[lateJoinKey(p)] = nil else pending = nil end
    p.status = "confirmed"
    if foregroundRequest == p.token and not previewIdx
        and selectionToken() == p.ownerToken and EditMode.AdoptSpawn then
        -- A target records the completed placement click. Late creation confirmation may
        -- select that object, but the direct-spawn WMO fallback must not pick it up again.
        local legacyWmoCarry = not p.target and adoptedWmo and (not EditMode.CanUseCursorPlacement
            or EditMode.CanUseCursorPlacement())
        EditMode.AdoptSpawn(guid, entry, x, y, z, p.target, p.cursorCarry or legacyWmoCarry,
            p.ownerToken, record, true)
    end
    -- An older completion still updates history after another click owns the foreground.
    -- A released request already dropped its latch; a newer spawn may hold the same owner's.
    if not released and EditMode.SetPendingAdoption then EditMode.SetPendingAdoption(false, p.ownerToken) end
    pushRecent(p.phase, guid, entry, record.name)
    lastSpawn = { idx = p.idx, guid = tostring(guid), displayid = entry, phase = p.phase,
                  name = record.name, t = time() }
    EditMode.Cat.Fire("SPAWN_CONFIRMED", p.idx, guid)
    finishRequest(p.token)
    return true
end

-- The main adapter validates sender/context and forwards one normalized observation. Snapshot
-- a bounded set so an object record arriving before its command result can still be joined.
function Spawn.ObserveRecord(record)
    if type(record) ~= "table" or not record.context or not contextMatches(record.context) then return end
    local spawn = record.spawn and tostring(record.spawn)
    if not spawn or spawn == "0" or not spawn:match("^%d+$") then return end
    local key = tostring(record.context) .. "|" .. spawn
    if not observations[key] then observationOrder[#observationOrder + 1] = key end
    observationSerial = observationSerial + 1
    local snapshot = {}
    for k, value in pairs(record) do snapshot[k] = value end
    snapshot.spawn = spawn
    if type(record.raw) == "table" then
        snapshot.raw = {}
        for k, value in pairs(record.raw) do snapshot.raw[k] = value end
    end
    observations[key] = { record = snapshot, serial = observationSerial }
    while #observationOrder > OBSERVATION_LIMIT do
        observations[table.remove(observationOrder, 1)] = nil
    end
    if pending then tryAdopt(pending) end
    local late = lateJoins[key]
    if late then tryAdopt(late) end
end

EditMode.Cat.Spawn = Spawn
