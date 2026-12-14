local _, EditMode = ...
-- A spawn command retains its server validation, template lookup and macro options.
-- Only its exact acknowledged new spawn may enter Grab or be removed on replacement.
local Spawn = { enabled=false, wire={} }
EditMode.SpawnWithGrab = Spawn
-- A code in plain words (EditMode.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if EditMode.ReasonText then return EditMode.ReasonText(reason, context, rest) end
    return reason
end
-- A plain line that follows "Spawn with Grab: ".
local function clause(text)
    text = tostring(text or "")
    if text:find("^Edit Mode") then return text end
    return (text:gsub("^%u", string.lower, 1))
end
-- Only the outbound chat/addon hooks may mark a command as already initiated.
local initiatedOrigin = {}
local PREFIX = "EPSILON_EDIT_MODE_"
local HIDE_ARM_WAIT = 1.5
local HIDE_VERIFY_WAIT = 5
-- A refused discard delete is asked again a few times; an unconfirmed one never is.
local DISCARD_ATTEMPTS = 3
local DISCARD_RETRY_DELAY = 1
-- A confirmed creation that names no single new object cannot be adopted.
local IDENTITY_WAIT = 10
local PLACEMENT_UNAVAILABLE = "Cursor placement is unavailable for this object. Turn off Spawn with Grab under Grabbing to spawn normally."
local PLACEMENT_NOT_READY = "Cursor placement could not start. No object was spawned."
local function warn(message) EditMode.Feedback.Warning("Spawn with Grab: "..message) end
local function warnFor(request, message)
    if request and request.selectionOnly then EditMode.Feedback.Warning("Lite copy: "..message)
    else warn(message) end
end
local function warnRequest(request, message)
    if not request or type(request.onResult) ~= "function" then warnFor(request, message) end
end
local function validContext(request) return EditMode.ContextMatches(request.context) end
-- Marks a request to be dropped, keeping the first reason for an addon's onEnd (see ended()).
local function markDiscard(request, reason)
    request.discard = true
    request.discardReason = request.discardReason or reason
end
local function active() return EditMode.LiteMode.IsSpawnWithGrabActive() end
-- request.asked: another addon asked for this placement (EditMode.PlaceWithGrab), so it goes to the
-- cursor whatever the player's Spawn with Grab setting is. That setting still decides the player's
-- own typed, Catalogue and other addons' spawns.
local function requestActive(request)
    if request and request.selectionOnly then return EditMode.LiteMode.IsToolsActive() end
    if request and request.asked then return true end
    return active()
end
local function isCopy(command)
    return command and (command == "gobject copy" or command:match("^gobject copy%s+")
        or command:match("^gobject zcopy%s+")) ~= nil
end
-- ObjectMover's Text Generator and Fence Builder place many objects by command:
-- one spawn, then an EpsilonLib command chain that spawns and groups the rest.
-- Spawn with Grab holds one placement at a time, so it must let these through.
local OBJECTMOVER_SENDERS = { ObjectToolbox=true, ObjectMover=true, chat=true }
local function callerStack()
    if type(debugstack) ~= "function" then return "" end
    local ok, stack = pcall(debugstack, 1, 60, 0)
    if not ok or type(stack) ~= "string" then return "" end
    return (stack:lower():gsub("\\", "/"))
end
local function objectMoverOnStack(stack)
    for path in stack:gmatch("addons/objectmover/([^:\"%]]+)") do
        if not path:find("^libs/") then return true end
    end
    return false
end
-- sender is the EpsilonLib command registration name, or "chat".
local function objectMoverBuilderSpawn(command, sender)
    if not OBJECTMOVER_SENDERS[sender] or not command or not command:match("^gobject spawn ") then return false end
    local stack = callerStack()
    local fromObjectMover = objectMoverOnStack(stack)
    -- A chat spawn typed or macroed by the player keeps Grab.
    if sender == "chat" and not fromObjectMover then return false end
    -- Both Text Generators (the Toolbox tool and the older main-window button)
    -- place every letter with a relative move.
    if command:match("^gobject spawn %S+ move left %S") then return true end
    if stack:find("addons/objectmover/modules/textgen.lua", 1, true)
        or stack:find("addons/objectmover/modules/fencebuilder.lua", 1, true) then return true end
    -- The rest of a build comes from EpsilonLib's chain or send queue after the
    -- builder has returned. The Toolbox's own Spawn button sends from its files.
    return sender == "ObjectToolbox" and not fromObjectMover
end

function Spawn.IsActive() return active() end

-- A blueprint being selected or carried (Spawn.RequestBlueprint) holds native as a spawn does.
local function blueprintHeld()
    local bp = Spawn.blueprint
    return bp and bp.state ~= "sending" and validContext(bp) and bp or nil
end

function Spawn.NeedsNativeActivity()
    if (Spawn.current and Spawn.current.asked) or (Spawn.next and Spawn.next.asked) then return true end
    return active() and ((Spawn.current and not Spawn.current.selectionOnly)
        or (Spawn.next and not Spawn.next.selectionOnly) or blueprintHeld() ~= nil) or false
end

function Spawn.OwnsNativeSelection(data)
    local bp = blueprintHeld()
    if active() and bp and data and tostring(data[1]) == bp.leader
        and (bp.state == "carrying" or (bp.selection and bp.selection.adoption)) then return true end
    local request = Spawn.current
    return request and not request.selectionOnly and requestActive(request) and validContext(request) and not request.discard
        and request.record and request.record.guid and data and tostring(data[1]) == request.spawn
        and (request.state == "acquiring" or request.state == "carrying") or false
end

function Spawn.OnNativeSuspended(marker)
    local request = Spawn.current
    if request and not request.selectionOnly and requestActive(request) and validContext(request) and not request.adoption
        and not request.discard and marker and marker.generation == request.owner then
        request.retiringOwner = marker
    end
end

local function ownerReady(request)
    local generation = EditMode.GetSelectionToken()
    local marker = request.retiringOwner
    if marker then
        if marker ~= EditMode.liteSuspendedSelection or not EditMode.ContextMatches(marker.context) then
            markDiscard(request, "the selection changed before the object reached the cursor.")
            return false
        end
        if generation == 0 then
            -- Only the foreground deliberately retired by this window close may
            -- rebase. Explicit deselection/context changes revoke the marker.
            request.owner, request.retiringOwner = 0, nil
            EditMode.SetPendingAdoption(true, 0)
        elseif generation == marker.generation and not EditMode.LiteMode.IsToolsActive() then
            return false
        else
            request.retiringOwner = nil
        end
    end
    if request.owner ~= generation then
        markDiscard(request, "the selection changed before the object reached the cursor.")
        return false
    end
    return true
end

local function finite(value)
    return value and value == value and value > -1000000 and value < 1000000
end

local function spawnSpec(command)
    local rest = command:match("^gobject spawn%s+(.+)$")
    local operand = rest and rest:match("^(%S+)")
    if not operand then return nil, "spawn command has no object ID." end
    local id = operand:match("|Hgameobject_entry:(%d+)|h")
    if not id and operand:match("^[+-]?%d+$") then id = operand end
    id = tonumber(id)
    if not id or id == 0 or id ~= math.floor(id) or id < -2147483648 or id >= 4294967296 then
        return nil, "spawn command has an unsupported object ID."
    end
    local options = rest:sub(#operand + 1)
    if operand:find("|Hgameobject_entry:", 1, true) then
        local first = rest:find("|h", 1, true)
        local last
        if first then local _, finish = rest:find("|h", first + 2, true); last = finish end
        if not last then return nil, "spawn command has an incomplete object link." end
        options = rest:sub(last + 1)
    end
    local words = " "..options:lower().." "
    local hasX = words:find("%sposx%s") ~= nil
    local hasY = words:find("%sposy%s") ~= nil
    local hasZ = words:find("%sposz%s") ~= nil
    if (hasX or hasY or hasZ) and not (hasX and hasY and hasZ) then
        return nil, "spawn command has an incomplete position."
    end
    local spec = {kind=id < 0 and 2 or 1, id=math.abs(id)}
    if hasX then
        local x = tonumber(words:match("%sposx%s+(%S+)"))
        local y = tonumber(words:match("%sposy%s+(%S+)"))
        local z = tonumber(words:match("%sposz%s+(%S+)"))
        if not (finite(x) and finite(y) and finite(z)) then
            return nil, "spawn command has an invalid position."
        end
        spec.x, spec.y, spec.z = x, y, z
    end
    return spec
end

local function cancelHide(request)
    if request and request.hideSeq and not request.hideCancelled then
        request.hideCancelled = true
        _G[PREFIX.."SPAWNHIDE_CANCELSEQ"] = request.hideSeq
    end
end

local function hideCapability(request)
    local family = request and request.family or 0
    if family ~= 1 and family ~= 2 then
        return false, PLACEMENT_UNAVAILABLE
    end
    if (tonumber(_G[PREFIX.."SPAWNHIDE_CAP"]) or 0) < 1 then
        return false, PLACEMENT_UNAVAILABLE
    end
    if family == 1 and (tonumber(_G[PREFIX.."SPAWNHIDE_WMOCAP"]) or 0) < 1 then
        return false, PLACEMENT_UNAVAILABLE
    end
    if family == 2 and (tonumber(_G[PREFIX.."SPAWNHIDE_M2CAP"]) or 0) < 1 then
        return false, PLACEMENT_UNAVAILABLE
    end
    return true
end

local function validModel(family, fileID)
    return (family == 1 or family == 2) and fileID and fileID >= 1
        and fileID < 4294967296 and fileID == math.floor(fileID)
end

local function resolveModel(request, spec)
    request.fileID = tonumber(request.fileID)
    if validModel(request.family, request.fileID) then return true end
    -- Template IDs do not identify a display. Only use an optional catalogue's
    -- exact display identity, never guess from the object entry or nearby models.
    local data = EditMode.Cat and EditMode.Cat.Data
    if spec.kind == 2 and data and type(data.ResolveSpawnModel) == "function" then
        local ok, family, fileID = pcall(data.ResolveSpawnModel, -spec.id)
        fileID = tonumber(fileID)
        if ok and validModel(family, fileID) then
            request.family, request.fileID = family, fileID
            return true
        end
    end
    return false
end

local function retireHideMailbox()
    -- A replaced arm may not have reached the native reader yet. Neutralize its
    -- mailbox before normal spawning so it cannot capture the replacement.
    local seq = tonumber(_G[PREFIX.."SPAWNHIDE_SEQ"]) or 0
    if seq > 0 and seq <= 9007199254740991 and seq == math.floor(seq) then
        Spawn.hideSequence = math.max(Spawn.hideSequence or 0, seq)
        _G[PREFIX.."SPAWNHIDE_CANCELSEQ"] = seq
    end
    _G[PREFIX.."SPAWNHIDE_SEQ"] = 0
end

local function armHide(request, spec)
    local ready, reason = hideCapability(request)
    if not ready then return false, reason end
    local session = tonumber(_G[PREFIX.."SPAWNHIDE_SESSION"])
    if not session or session < 1 or session > 9007199254740991
        or session ~= math.floor(session) then
        return false, PLACEMENT_NOT_READY
    end
    local last = math.max(tonumber(_G[PREFIX.."SPAWNHIDE_SEQ"]) or 0,
        tonumber(_G[PREFIX.."SPAWNHIDE_LASTSEQ"]) or 0, Spawn.hideSequence or 0)
    if last ~= last or last < 0 or last >= 9007199254740991 then
        return false, PLACEMENT_NOT_READY
    end
    local seq = last + 1
    Spawn.hideSequence, request.hideSeq, request.hideArmAt, request.hideSession =
        seq, seq, GetTime(), session
    _G[PREFIX.."SPAWNHIDE_KIND"] = spec.kind
    _G[PREFIX.."SPAWNHIDE_ID"] = spec.id
    _G[PREFIX.."SPAWNHIDE_FAMILY"] = request.family or 0
    _G[PREFIX.."SPAWNHIDE_FDID"] = tonumber(request.fileID) or 0
    _G[PREFIX.."SPAWNHIDE_POSVALID"] = spec.x and 1 or 0
    if spec.x then
        _G[PREFIX.."SPAWNHIDE_POSX"] = spec.x
        _G[PREFIX.."SPAWNHIDE_POSY"] = spec.y
        _G[PREFIX.."SPAWNHIDE_POSZ"] = spec.z
    end
    _G[PREFIX.."SPAWNHIDE_ARMSESSION"] = session
    _G[PREFIX.."SPAWNHIDE_SEQ"] = seq
    return true
end

local function publishExact(request, record)
    local guid = record and record.guid
    if not (request and request.hideSeq and guid) then return end
    for i=1,4 do _G[PREFIX.."SPAWNHIDE_GUID"..(i-1)] = guid[i] end
    _G[PREFIX.."SPAWNHIDE_EXACTSEQ"] = request.hideSeq
end

-- An addon's placement (EditMode.PlaceWithGrab) hears once how it ended: placed, with its spawn, or
-- not, with a line that follows "Spawn with Grab: " (nil: its operation's own outcome says why).
-- Only those requests carry onEnd; every other request ends exactly as before. Its result comes
-- first: two ends clear the request just before they report its result.
local function ended(request, placed, value, operation)
    if not request or request.ended or type(request.onEnd) ~= "function" then return end
    if type(request.onResult) == "function" and not request.resultNotified then
        request.endPending = {placed=placed, value=value, operation=operation}
        return
    end
    request.ended, request.endPending = true, nil
    local ok, err = pcall(request.onEnd, placed, value, operation)
    if not ok then geterrorhandler()(err) end
end

-- Catalogue requests share this lifecycle rather than implementing another adoption/cancel
-- owner. Report the command outcome once; placement and replacement remain owned here.
local function notifyResult(request, success, rows, operation)
    if not request or request.resultNotified or type(request.onResult) ~= "function" then return end
    request.resultNotified = true
    local ok, err = pcall(request.onResult, success, rows or {}, operation)
    if not ok then geterrorhandler()(err) end
    local pending = request.endPending
    if pending then ended(request, pending.placed, pending.value, pending.operation) end
end

local function normalizeSpawnLink(text, chat)
    local normalize = EditMode.Cat and EditMode.Cat.NormalizeSpawnLinkCommand
    return normalize and normalize(text, chat) or text
end

function Spawn.Command(text, chat)
    if type(text) ~= "string" then return end
    text = normalizeSpawnLink(text, chat)
    if chat then
        if not text:match("^[.!][^.!]") then return end
        text = text:sub(2)
    end
    local family, verb, rest = text:match("^%s*(%S+)%s+(%S+)%s*(.*)$")
    if not family then return end
    family, verb = family:lower(), verb:lower()
    -- 'go' is a separate teleport command; the unambiguous object prefixes start at 'gob'.
    if #family < 3 or ("gobject"):sub(1,#family) ~= family or #verb < 2 then return end
    if ("spawn"):sub(1,#verb) == verb and rest:match("%S") then
        return "gobject spawn "..rest
    end
    local intent
    if ("copy"):sub(1,#verb) == verb then intent = "copy"
    elseif ("zcopy"):sub(1,#verb) == verb then intent = "zcopy"
    else return end
    local words = {}
    for word in rest:gmatch("%S+") do words[#words+1] = word end
    if #words == 0 then
        return intent == "copy" and "gobject copy" or nil
    end
    -- Core interprets the third directional argument as a batch count. A
    -- multi-copy result names only the final object, so it cannot own Grab.
    if #words < 2 or #words > 4 or (#words >= 3 and
        (not words[3]:match("^%d+$") or tonumber(words[3]) ~= 1)) then return end
    return "gobject "..intent.." "..rest
end

-- `.gobject blueprint spawn <name|id|link>`, read as the server reads it: "gob" or longer for
-- gobject, any start of "blueprint" ("b" names only blueprint under gobject), and "sp" or longer
-- for spawn ("s" alone also names share). Returns the canonical form, or nil.
function Spawn.BlueprintCommand(text, chat)
    if type(text) ~= "string" then return end
    if chat then
        if not text:match("^[.!][^.!]") then return end
        text = text:sub(2)
    end
    local family, group, verb, rest = text:match("^%s*(%S+)%s+(%S+)%s+(%S+)%s*(.*)$")
    if not family or not rest:match("%S") then return end
    family, group, verb = family:lower(), group:lower(), verb:lower()
    if #family < 3 or ("gobject"):sub(1,#family) ~= family then return end
    if ("blueprint"):sub(1,#group) ~= group then return end
    if #verb < 2 or ("spawn"):sub(1,#verb) ~= verb then return end
    return "gobject blueprint spawn "..rest
end

-- The spawned group's leader, from the reply row that says "with leader ... (GUID: <link>)".
-- Nil when no row names exactly one leader: a refused or failed spawn names none.
function Spawn.BlueprintLeader(rows)
    if type(rows) ~= "table" then return end
    local found
    for _, row in ipairs(rows) do
        if type(row) == "string" and row:find("with leader", 1, true) then
            for candidate in row:gmatch("|Hgameobject_GUID:(%d+)|h") do
                candidate = EditMode.ObjectRecords.Decimal(candidate)
                if not candidate or candidate == "0" or (found and found ~= candidate) then return end
                found = candidate
            end
        end
    end
    return found
end

local function finishUnsent(request, message)
    if not request or request.sent or request.finished then return end
    if not request.started then cancelHide(request) end
    request.finished = true
    notifyResult(request, false, {message}, {status="cancelled", reason=message})
    local data = request.data
    if data then
        local commands = EpsilonLib and EpsilonLib.AddonCommands
        local buffer = commands and commands._CommandBuffer
        if buffer and buffer[request.wireID] == data then buffer[request.wireID] = nil end
        local callback = data.callback
        data.callback, data.status, data.returnMessages = nil, "failure", {message}
        if callback then
            local ok, err = pcall(callback, false, data.returnMessages)
            if not ok then geterrorhandler()(err) end
        end
    end
    -- A request Grab started ends through clear(), which says why.
    if not request.started then ended(request, false, message) end
end

local function journal(request)
    if not EditMode.db then return end
    EditMode.db.spawnGrabPending = request and {spawn=request.spawn,
        phase=C_Epsilon and C_Epsilon.GetPhaseId and tostring(C_Epsilon.GetPhaseId()) or "0"} or nil
end

-- Every request Grab started ends here. placed: the player's drop of it was committed; otherwise
-- reason and operation say why it ended (see ended()).
local function clear(request, placed, reason, operation)
    if Spawn.current ~= request then return end
    if not request.selectionOnly and not EditMode.LiteMode.IsToolsActive() and validContext(request) and request.record
        and (EditMode.GetCurrentSpawn() == request.spawn
            or (request.generation and request.generation == EditMode.GetSelectionToken())) then
        -- A second background spawn may arrive before native retires the placed
        -- object's foreground. Preserve only this deliberately released owner.
        EditMode.liteSuspendedSelection = {
            context=request.context, generation=EditMode.GetSelectionToken(),
        }
    end
    if EditMode.SetPendingAdoption then EditMode.SetPendingAdoption(false, request.owner) end
    Spawn.current = nil
    ended(request, placed == true, placed == true and request.spawn or reason, operation)
end

local function uncertain(request, message)
    if request.notice ~= message then request.notice=message; warnFor(request, message) end
end

-- A drop the session refused, or cancelled before it was sent, placed nothing. An outcome that is
-- unknown may have placed it, and counts as placed.
local function refusedDrop(op)
    return op.terminal and (op.status == "rejected" or op.status == "cancelled") and not op.outcomeUnknown
end

-- Poll commits before reading CarryActive: a click can complete and publish its
-- operation between Lua updates. A committed placement must never be deleted.
local function placedOperation(request)
    local session = EditMode.Session
    for _, op in pairs(session and session.operations or {}) do
        if op.context == request.context and op.kind == 1 and op.tool == 4 and not refusedDrop(op)
            and (op.spawn or op.expectedSpawn) == request.spawn then return op end
    end
end

local function hideFailed(request)
    return request and request.hideSeq and
        tonumber(_G[PREFIX.."SPAWNHIDE_FAILEDSEQ"]) == request.hideSeq
end

local function markHideFailure(request)
    if request.released or not hideFailed(request) or request.hideFailed
        or (request.spawn and placedOperation(request)) then return end
    local message = request.spawn and
        "couldn't place the new object, so it was removed." or
        "couldn't place the new object. It will be removed once it appears."
    request.hideFailed = true
    markDiscard(request, message)
    _G[PREFIX.."SPAWNHIDE_DISCARDSEQ"] = request.hideSeq
    if type(request.onResult) == "function" and not request.resultNotified then
        notifyResult(request, false, {message}, {status="rejected", reason="native-hide-failed"})
    else
        warn(message)
    end
end

local function retireAdoption(request)
    local session = EditMode.Session
    local event = request.adoption
    if not event then return true end
    if event.sequence then
        if (tonumber(_G[PREFIX.."ADOPTACK"]) or 0) < event.sequence then
            -- Native may still be waiting for the object to stream. Invalidate
            -- this exact handoff instead of allowing it to pick up the next object.
            if tonumber(_G[PREFIX.."ADOPTSEQ"]) == event.sequence then
                _G[PREFIX.."ADOPTCARRY"] = 0
                _G[PREFIX.."ADOPTSPAWN_LO"], _G[PREFIX.."ADOPTSPAWN_HI"] = 0, 0
            end
            return false
        end
    else
        for i, candidate in ipairs(session.outbound) do
            if candidate == event then table.remove(session.outbound,i); break end
        end
    end
    request.adoption = nil
    return true
end

local function selectedCopyReady(request, record)
    if not request.selectionOnly or EditMode.GetCurrentSpawn() ~= request.spawn then return false end
    local session = EditMode.Session
    local target = session and session.targets and session.targets[EditMode.GetSelectionToken()]
    return target and target.spawn == request.spawn and target.context == request.context
        and EditMode.ObjectRecords.SameGuid(target.guid, record.guid) or false
end

local function rawGuid(raw)
    if type(raw) ~= "table" then return end
    local words = EditMode.ObjectRecords.Words
    local lowLo, lowHi = words(raw[22])
    local highLo, highHi = words(raw[23])
    if lowLo and highLo then return {lowLo, lowHi, highLo, highHi} end
end

local function restoreSelectionOnlyRaw(request)
    if not request.selectionOnly or not request.record or
        request.sourceContext ~= request.context or not validContext(request) or
        EditMode.GetSelectionToken() ~= request.owner or
        EditMode.GetCurrentSpawn() ~= request.sourceSpawn then return end
    local selected = OPLastSelectedObjectData
    if not selected or tostring(selected[1]) ~= request.spawn or
        not EditMode.ObjectRecords.SameGuid(rawGuid(selected), request.record.guid) then return end
    if not request.sourceSpawn then
        OPLastSelectedObjectData = nil
        return
    end
    local source = request.sourceRaw
    local session = EditMode.Session
    local target = session and session.targets and session.targets[request.owner]
    if target then
        if target.spawn ~= request.sourceSpawn or target.context ~= request.context then
            source = nil
        else
            local observed = session.observations and session.observations[request.sourceSpawn]
            if observed and observed.context == request.context and observed.raw and
                EditMode.ObjectRecords.SameGuid(observed.guid, target.guid) then
                source = observed.raw
            elseif not EditMode.ObjectRecords.SameGuid(rawGuid(source), target.guid) then
                source = nil
            end
        end
    end
    -- If the source incarnation cannot be proven, withdraw only the exact
    -- temporary copy raw. Leaving it published could passively select the copy.
    OPLastSelectedObjectData = source and tostring(source[1]) == request.sourceSpawn and source or nil
end

local function deletePending(request)
    if not validContext(request) then
        local message = "the editing context changed. Unplaced object "..request.spawn.." was left in its original phase."
        uncertain(request, message)
        clear(request, false, message); return
    end
    if request.hideSeq then _G[PREFIX.."SPAWNHIDE_DISCARDSEQ"] = request.hideSeq end
    if not retireAdoption(request) then return end
    local deletes = EditMode.DeleteUndo and EditMode.DeleteUndo.pendingDeletes
    if deletes and deletes[request.context.."|"..request.spawn] then return end
    if not request.stopped then
        request.stopped = true
        local selected = EditMode.GetCurrentSpawn()
        -- The addon names the copy's spawn only while its target is bound and not interrupted; the
        -- runtime's selection token still being the carry's says the copy is selected all the same.
        if selected == request.spawn or (request.generation and request.generation ~= 0
            and EditMode.GetSelectionToken() == request.generation) then
            EPSILON_EDIT_MODE_GRABMODE = 0
            EditMode.DropSelection()
        end
        -- Allow the native pump to retire its carry before server deletion.
        request.stopAt = GetTime()
        return
    end
    if EPSILON_EDIT_MODE_CARRYACTIVE == 1 or GetTime()-request.stopAt < .1 then return end
    if request.deletion or GetTime() < (request.deleteRetryAt or 0) then return end
    request.deletion = true
    request.deleteAttempts = (request.deleteAttempts or 0) + 1
    -- Release the latch without a further delete; the object may still be in the world.
    local function release(message)
        cancelHide(request)
        journal(nil); clear(request, false, message or request.discardReason or "the placement was cancelled.")
        if message then uncertain(request, message) end
    end
    local function status(op, state)
        if Spawn.current ~= request then return end
        if state == "confirmed" then
            if request.hideSeq then _G[PREFIX.."SPAWNHIDE_DELETESEQ"] = request.hideSeq end
            release()
        elseif state == "rejected" or state == "cancelled" then
            if op and op.reason == "Missing" then
                -- Gone already: native retires a hidden candidate it can no longer find only after
                -- a confirmed deletion, so the lease would otherwise stay and block later spawns.
                if request.hideSeq then _G[PREFIX.."SPAWNHIDE_DELETESEQ"] = request.hideSeq end
                release()
            elseif request.deleteAttempts >= DISCARD_ATTEMPTS then
                release("couldn't remove the unplaced object ("..request.spawn.."). It may still be in the world.")
            else
                -- A refused or cancelled delete did not run; ask again shortly.
                request.deletion, request.deleteRetryAt = nil, GetTime() + DISCARD_RETRY_DELAY
            end
        elseif state == "unknown" and op and op.finished then
            release("removal of unplaced object "..request.spawn.." could not be confirmed. Check it in the world.")
        elseif state == "unknown" then
            uncertain(request,"waiting for the server. Your next spawn will follow.")
        end
    end
    -- Goes through a deselection, which would otherwise cancel it before it is sent.
    local op=EditMode.ObjectEditing.Edit({targets={{spawn=request.spawn}}},{action="Delete",goesThrough=true},status)
    if not op and Spawn.current == request and request.deletion then
        if request.deleteAttempts >= DISCARD_ATTEMPTS then
            release("could not queue removal of unplaced object "..request.spawn..". It may remain in the world.")
        else request.deletion, request.deleteRetryAt = nil, GetTime() + DISCARD_RETRY_DELAY end
    end
end

local function begin(request)
    if request.selectionOnly and request.sourceSpawn and validContext(request) then
        -- A queued copy may have captured the preceding copy's temporary raw.
        -- Once its own command is ready, use the still-selected source instead.
        local selected = OPLastSelectedObjectData
        if selected and tostring(selected[1]) == request.sourceSpawn then
            request.sourceRaw, request.sourceContext = selected, request.context
        end
    end
    Spawn.current, Spawn.next = request, nil
    request.started, request.owner = GetTime(), EditMode.GetSelectionToken()
    request.records, request.state = {}, "spawning"
    if not EditMode.LiteMode.IsToolsActive() then Spawn.OnNativeSuspended(EditMode.liteSuspendedSelection) end
    EditMode.SetPendingAdoption(true,request.owner)
    local function status(op, state)
        -- Once the request is final no reply can follow: its wire entry goes, whether or not this
        -- request still owns Grab (a timeout, an interrupt or a context change ends it too).
        if (state == "confirmed" or state == "rejected" or state == "cancelled" or (state == "unknown" and op.finished))
            and request.wireID and Spawn.wire[request.wireID] == request then
            Spawn.wire[request.wireID] = nil
        end
        -- An object-service creation records its own Undo step (History:CreationStatus).
        if (state == "unknown" or (state == "confirmed" and request.commandInitiated)) and not request.historyInvalidated
            and validContext(request) and EditMode.History and EditMode.History.Invalidate then
            request.historyInvalidated = true
            EditMode.History:Invalidate("History cleared after creating an object. Creation cannot be undone here.")
        end
        if Spawn.current ~= request then
            if state == "confirmed" and op.createdSpawn then
                warnFor(request,"object "..op.createdSpawn.." was created after the editing context changed. Check it in its original phase.")
            end
            return
        end
        request.operation = op
        local final = state == "confirmed" or state == "rejected" or state == "cancelled"
            or (state == "unknown" and op.finished)
        if final then request.answeredAt = request.answeredAt or GetTime() end
        if request.released then
            -- Its addon's burst took this spawn back from Grab. The object stays where
            -- the addon put it: nothing is adopted or removed.
            if final then
                cancelHide(request)
                notifyResult(request, state == "confirmed", op.rows and op.rows[1], op)
                clear(request)
            end
            return
        end
        if state == "confirmed" then
            -- Alias commands on the original transport (such as "gob sp")
            -- need the same whole-result check as canonical commands.
            local spawn = op.createdSpawn or EditMode.ExtractCreatedSpawnId(op.rows and op.rows[1])
            if not spawn or (not request.commandSourceUnbound and request.sourceSpawn and tostring(spawn) == request.sourceSpawn) then
                markHideFailure(request)
                if request.selectionOnly then
                    uncertain(request,"couldn't find the new object. Check the world before spawning again.")
                    if retireAdoption(request) then clear(request) end
                    return
                end
                request.state, request.unknownAt = "unknown", GetTime()
                uncertain(request,"couldn't find the new object. Check the world before spawning again.")
                return
            end
            request.spawn, request.state = tostring(spawn), "record"
            if op.objectService and op.observation then request.records[request.spawn]=op.observation end
            if not request.selectionOnly then journal(request) end
            markHideFailure(request)
            notifyResult(request, true, op.rows and op.rows[1], op)
        elseif state == "unknown" and op.finished then
            -- Final: no result will identify the object, so nothing can be adopted or removed.
            cancelHide(request)
            notifyResult(request, false, {"The server didn't confirm the spawn. Check the world before spawning again."}, op)
            warnRequest(request,"the server didn't confirm the spawn. Check the world before spawning again.")
            clear(request, false, "the server didn't confirm the spawn. Check the world before spawning again.")
        elseif state == "unknown" then
            markHideFailure(request)
            if not request.hideFailed then
                uncertain(request,"waiting for the server. Your next spawn will follow.")
            end
        elseif state == "rejected" or state == "cancelled" then
            cancelHide(request)
            notifyResult(request, false, op.rows and op.rows[1], op)
            finishUnsent(request,"Spawn with Grab request cancelled.")
            if validContext(request) and not request.hideFailed then
                local rows = op.rows and op.rows[1]
                warnRequest(request, rows and rows[1] or op.reason and clause(plainReason(op.reason, op.reasonContext or { action = "Create" }))
                    or "couldn't spawn that object.")
            end
            -- Without a reason of its own, the addon hears the refusal its callback got.
            clear(request, false, request.discardReason, op)
        end
    end
    local transport
    if request.send then
        transport = function(_, callback)
            request.sent, request.result, request.rows = true, callback, {}
            Spawn.wire[request.wireID] = request
            local wasForwarding = Spawn.forwarding
            Spawn.forwarding = true
            local ok, result = pcall(request.send)
            Spawn.forwarding = wasForwarding
            if not ok then error(result) end
            return result
        end
    end
    local op,reason
    if request.objectService and not request.commandInitiated then
        local creation,sample=request.creation,request.initialTransform or {}
        local placement={scale=sample.scale or creation.scale,animation=creation.animation,
            visibility=creation.visibility,appearance=creation.appearance}
        if creation.pose then
            placement.rx,placement.ry,placement.rz=creation.pose.rx,creation.pose.ry,creation.pose.rz
            placement.scale=creation.pose.scale
        elseif sample.z~=nil then placement.rx,placement.ry,placement.rz=0,0,sample.z end
        -- Checked as it is sent: the hide can take seconds to arm, and Edit Mode may open meanwhile.
        -- Inside it, the adoption below selects the object its own way.
        local selecting=creation.select and not EditMode.IsEditMode()
        op,reason=EditMode.ObjectEditing.Create(creation.entry,placement,status,selecting and {select=true} or nil)
        if op then request.sent=true end
    else
        local command=request.transportCommand or request.command
        op,reason=EditMode.Transactions:Submit({commands={command},single=true,
            initiatedCommand=request.commandInitiated and command or nil,
            kind="spawn-grab",context=request.context,override=false,transport=transport,onStatus=status})
    end
    request.operation = op or request.operation
    if not op then
        cancelHide(request)
        clear(request, false, plainReason(reason) or "Couldn't reach the server. Try again.")
        finishUnsent(request,plainReason(reason) or "Couldn't reach the server. Try again.")
        warnRequest(request, reason and clause(plainReason(reason)) or "couldn't reach the server. Try again.")
    end
end

function Spawn.Tick()
    if Spawn.ticking then return end
    Spawn.ticking = true
    local function tick()
        if EditMode.Session then EditMode.Session:Poll() end
        local request = Spawn.current
        if request then
            if not validContext(request) then
                local message = "The editing context changed before this creation completed."
                if request.spawn and not request.selectionOnly then
                    message = "unplaced object "..request.spawn.." was left in its original phase after the context changed."
                    uncertain(request,message)
                end
                notifyResult(request, false, {"The editing context changed before this creation completed."},
                    {status="cancelled", reason="context-changed"})
                cancelHide(request)
                if not request.selectionOnly or retireAdoption(request) then
                    restoreSelectionOnlyRaw(request)
                    clear(request, false, message)
                end
            else
                local placed = not request.selectionOnly and request.spawn and placedOperation(request)
                if placed then
                    -- Admission proves the player placed it, including a no-op
                    -- placement at its starting pose. Release the native hide lease
                    -- even when a model never reached its first reveal callback;
                    -- otherwise that lease can block every later catalogue arm.
                    cancelHide(request)
                    journal(nil); clear(request, true)
                elseif request.released then
                    -- Released before its reply: the reply's status clears it, never a delete.
                else
                    markHideFailure(request)
                    if not requestActive(request) then request.discard = true end
                    if request.selectionOnly and request.discard then
                        if retireAdoption(request) then
                            restoreSelectionOnlyRaw(request)
                            clear(request)
                        end
                    elseif request.discard and not request.spawn and request.operation and request.operation.objectService and not request.operation.request
                        and not request.operation.historyMutationSucceeded and EditMode.ObjectEditing.Cancel(request.operation) then
                        cancelHide(request); clear(request, false, request.discardReason or "Placement cancelled before creation was sent.")
                        notifyResult(request,false,{"Placement cancelled before creation was sent."},{status="cancelled"})
                    elseif request.spawn and request.discard then deletePending(request)
                    elseif request.state == "record" then
                        local record = request.records[request.spawn]
                        if record and record.guid then
                            if selectedCopyReady(request, record) then
                                request.record = record
                                OPLastSelectedObjectData = record.raw
                                clear(request)
                                return
                            end
                            if request.selectionOnly and EditMode.GetCurrentSpawn() == request.spawn then
                                -- Native may have selected the exact copy before
                                -- its target binding becomes visible to Lua.
                                if GetTime()-request.started > 10 then
                                    request.discard = true
                                    uncertain(request,"the copy was made but couldn't be picked up. It was left where it is.")
                                end
                                return
                            end
                            if not ownerReady(request) then return end
                            request.record = record
                            publishExact(request, record)
                            -- Native consumes ACTIVE in the same pump as ADOPT. Give it
                            -- only this exact server-created record, never the old selection.
                            OPLastSelectedObjectData = record.raw
                            local adopted = EditMode.AdoptSpawn(record.spawn,record.entry,record.x,record.y,record.z,
                                nil,not request.selectionOnly,request.owner,record,true)
                            if adopted == false then markDiscard(request, "the new object could not be picked up."); return end
                            -- Both hosts enqueue one shared ADOPT event for this handoff.
                            local outbound = EditMode.Session.outbound
                            request.adoption = outbound[#outbound]
                            request.state, request.adoptAt = "acquiring", GetTime()
                            -- ADOPT can still be queued behind another event with no
                            -- sequence yet. Prevent native auto-selection from racing it.
                            EditMode.SetPendingAdoption(true, request.owner)
                            EPSILON_EDIT_MODE_RESOLVING = 1
                        elseif request.selectionOnly and request.owner ~= EditMode.GetSelectionToken() and
                            EditMode.GetCurrentSpawn() ~= request.spawn then
                            request.discard = true
                            uncertain(request,"selection changed before the copy's identity arrived. The copy was left in the world.")
                        elseif GetTime()-request.started > 10 then
                            if request.selectionOnly then
                                request.discard = true
                                uncertain(request,"the copy was made but couldn't be picked up. It was left where it is.")
                            else
                                warn("the new object could not be picked up. Cancelling this placement.")
                                markDiscard(request, "the new object could not be picked up.")
                            end
                        end
                    elseif request.state == "acquiring" then
                        local event = request.adoption
                        if event and (not event.sequence or (tonumber(_G[PREFIX.."ADOPTACK"]) or 0) < event.sequence) then
                            if EditMode.SetPendingAdoption(true, request.owner) ~= false then EPSILON_EDIT_MODE_RESOLVING = 1 end
                        else EditMode.SetPendingAdoption(false, request.owner) end
                        if request.selectionOnly then
                            if request.record and selectedCopyReady(request, request.record) then
                                if retireAdoption(request) then clear(request) end
                            elseif request.owner ~= EditMode.GetSelectionToken() and
                                EditMode.GetCurrentSpawn() ~= request.spawn then
                                request.discard = true
                                uncertain(request,"the copy was made but couldn't be picked up. It was left where it is.")
                            elseif GetTime()-request.adoptAt > 10 then
                                request.discard = true
                                uncertain(request,"the copy was made but couldn't be picked up. It was left where it is.")
                            end
                        elseif EditMode.GetCurrentSpawn() == request.spawn and EPSILON_EDIT_MODE_CARRYACTIVE == 1 then
                            request.state, request.generation = "carrying", EditMode.GetSelectionToken()
                            if request.replacement then
                                local name = EditMode.ObjectRecords.Name(request.record)
                                if type(name) ~= "string" or name == "" then
                                    name = "Object "..tostring(request.record.entry or request.spawn)
                                end
                                EditMode.Feedback.Info("Replaced grab placement object with "..name..". Previous object not placed.")
                            end
                        elseif GetTime()-request.adoptAt > 10 then
                            markDiscard(request, "the object could not enter Grab.")
                            warn("the object could not enter Grab. Cancelling this placement.")
                        end
                    elseif request.state == "carrying" and EPSILON_EDIT_MODE_CARRYACTIVE ~= 1 then
                        markDiscard(request, "the placement was cancelled.")
                    elseif request.state == "unknown" and GetTime()-(request.unknownAt or request.started) > IDENTITY_WAIT then
                        -- Nothing can identify the created object now; stop holding later spawns.
                        cancelHide(request)
                        notifyResult(request, false, {"Couldn't find the new object. Check the world before spawning again."}, request.operation)
                        warnRequest(request,"couldn't find the new object. Check the world before spawning again.")
                        clear(request, false, "couldn't find the new object. Check the world before spawning again.")
                    end
                end
            end
        end
        local nextRequest = Spawn.next
        if nextRequest and (not requestActive(nextRequest) or not validContext(nextRequest)) then
            Spawn.next=nil
            finishUnsent(nextRequest,nextRequest.selectionOnly and
                "Lite copy selection cancelled before sending." or
                "Spawn with Grab placement cancelled before sending.")
        elseif nextRequest and not Spawn.current then
            local actions = EditMode.LiteActions
            if not actions or not actions.Busy(actions.Target()) then
                if nextRequest.intent == "copy" or nextRequest.intent == "zcopy" then
                    -- Copies use the server's selected source, which may have a
                    -- different model or entry. Never arm spawn-hide against it.
                    if not nextRequest.commandSourceUnbound and nextRequest.sourceSpawn and EditMode.GetCurrentSpawn() ~= nextRequest.sourceSpawn then
                        local reason = "the selected copy source changed before sending."
                        Spawn.next = nil
                        finishUnsent(nextRequest, reason)
                        warnRequest(nextRequest, reason)
                    else
                        retireHideMailbox()
                        begin(nextRequest)
                    end
                elseif not nextRequest.hideSeq then
                    local spec, reason = spawnSpec(nextRequest.command)
                    if spec then
                        if resolveModel(nextRequest, spec) and hideCapability(nextRequest) then
                            local armed
                            armed, reason = armHide(nextRequest, spec)
                            if not armed then spec = nil end
                        else
                            -- Missing suppression metadata/capability is not a Grab
                            -- failure. Once armed, however, never retry as a new spawn.
                            retireHideMailbox()
                            begin(nextRequest)
                        end
                    end
                    if not spec then
                        Spawn.next = nil
                        finishUnsent(nextRequest, reason)
                        warnRequest(nextRequest, reason)
                    end
                end
                if Spawn.next == nextRequest and nextRequest.hideSeq then
                    local ready, capabilityReason = hideCapability(nextRequest)
                    if not ready then
                        local reason = capabilityReason or PLACEMENT_UNAVAILABLE
                        Spawn.next = nil; finishUnsent(nextRequest, reason); warnRequest(nextRequest, reason)
                    elseif tonumber(_G[PREFIX.."SPAWNHIDE_SESSION"]) ~= nextRequest.hideSession then
                        local reason = PLACEMENT_NOT_READY
                        Spawn.next = nil; finishUnsent(nextRequest, reason); warnRequest(nextRequest, reason)
                    elseif hideFailed(nextRequest) then
                        local reason = PLACEMENT_NOT_READY
                        Spawn.next = nil; finishUnsent(nextRequest, reason); warnRequest(nextRequest, reason)
                    elseif tonumber(_G[PREFIX.."SPAWNHIDE_ACK"]) == nextRequest.hideSeq then
                        begin(nextRequest)
                    elseif GetTime() - nextRequest.hideArmAt >=
                        (tonumber(_G[PREFIX.."SPAWNHIDE_VERIFYSEQ"]) == nextRequest.hideSeq
                            and HIDE_VERIFY_WAIT or HIDE_ARM_WAIT) then
                        local reason = PLACEMENT_NOT_READY
                        Spawn.next = nil; finishUnsent(nextRequest, reason); warnRequest(nextRequest, reason)
                    end
                end
            end
        end
    end
    local ok, err = pcall(tick)
    if EditMode.LiteMode.RefreshActivity then EditMode.LiteMode.RefreshActivity() end
    Spawn.ticking = false
    if not ok then geterrorhandler()(err) end
end

function Spawn.Request(command, request)
    request = request or {}
    request.objectService=true
    request.commandInitiated=request.origin==initiatedOrigin
    if request.objectService and not request.creation and not request.commandInitiated then
        local reason="This spawn can't be placed with Grab."
        finishUnsent(request,reason); warnRequest(request,reason)
        return false,reason
    end
    if request.selectionOnly then
        request.sourceRaw = OPLastSelectedObjectData
        request.sourceContext = EditMode.GetOperationContext()
    end
    Spawn.Tick()
    if request.selectionOnly and not isCopy(command) then return false, "Only copies can select without Grab." end
    if (tonumber(EPSILON_EDIT_MODE_BRIDGE_VERSION) or 0) < 2 then
        local reason = PLACEMENT_UNAVAILABLE
        finishUnsent(request,reason)
        warnRequest(request,reason)
        return false, reason
    end
    request.command, request.context = command, EditMode.GetOperationContext()
    request.intent = command:match("^gobject%s+(%S+)")
    if request.intent == "spawn" and not request.selectionOnly and EditMode.GrabTransform
        and not (request.creation and request.creation.pose) then
        local prepared, sample = EditMode.GrabTransform.Prepare(command)
        if not prepared then
            finishUnsent(request, sample); warnRequest(request, sample)
            return false, sample
        end
        request.command, request.initialTransform = prepared, sample
        if prepared ~= command then request.transportCommand = prepared end
    end
    if request.intent == "copy" or request.intent == "zcopy" then
        local source = EditMode.GetCurrentSpawn()
        request.sourceSpawn = source and tostring(source) or nil
        -- Explicit command copies use the server command selection, which can differ
        -- from the editor selection. Never select an editor target first.
        request.commandSourceUnbound=request.objectService and request.commandInitiated
    end
    request.queuedAt = GetTime()
    local previous = Spawn.next
    local current = Spawn.current
    -- Copying an object already in Grab must wait for its placement. Deleting
    -- the current unplaced object as a replacement would delete the source.
    -- A released spawn is no longer Grab's to replace; the new request waits for its reply.
    local keepSource = current and (current.released or current.selectionOnly or request.commandSourceUnbound or
        (request.sourceSpawn and current.spawn == request.sourceSpawn and not current.discard))
    request.replacement = previous ~= nil or (current ~= nil and not keepSource)
    Spawn.next = request -- Publish first, so callbacks may safely issue a newer request.
    if current and not keepSource then markDiscard(current, "replaced by a newer Spawn with Grab request before placement.") end
    finishUnsent(previous,"Replaced by a newer Spawn with Grab request before placement.")
    Spawn.Tick()
    return true
end

function Spawn.RequestCatalogue(command, callback, options)
    if not active() then return false, "Spawn with Grab is not active." end
    command = Spawn.Command(command)
    if not command or not command:match("^gobject spawn ") then
        return false, "Invalid gameobject spawn command."
    end
    if options and options.context and not EditMode.ContextMatches(options.context) then
        return false, "The editing context changed before this spawn was sent."
    end
    return Spawn.Request(command, {onResult=callback, family=options and options.family,
        fileID=options and options.fileID,creation=options and options.creation})
end

function Spawn.Interrupt(reason)
    -- A blueprint keeps its command (the player asked for it) but is not picked up.
    if Spawn.blueprint then Spawn.blueprint.cancelled=true end
    local nextRequest=Spawn.next
    Spawn.next=nil
    if nextRequest then finishUnsent(nextRequest,reason or "Placement cancelled.") end
    local request=Spawn.current
    if request and not request.released then
        if request.spawn and placedOperation(request) then
            cancelHide(request);journal(nil);clear(request, true)
        else
            markDiscard(request, reason or "placement cancelled.")
            if request.hideSeq then _G[PREFIX.."SPAWNHIDE_DISCARDSEQ"]=request.hideSeq end
            if request.operation and EditMode.InteractionLifecycle then
                EditMode.InteractionLifecycle.CancelOperation(request.operation,reason)
            end
        end
    end
end

function Spawn.SetEnabledInEditMode(value)
    if EditMode.db then EditMode.db.spawnWithGrabInEditMode = not not value end
    Spawn.Tick()
end

function Spawn.SetEnabled(value)
    Spawn.enabled = not not value
    _G[PREFIX.."SPAWNWITHGRAB"] = Spawn.enabled and 1 or 0
    if EditMode.db then EditMode.db.spawnWithGrab = Spawn.enabled end
    Spawn.Tick()
end

function Spawn.OnDeleted(spawn, context)
    local request = Spawn.current
    if request and request.spawn == spawn and request.context == context then
        if request.selectionOnly then
            request.discard = true
            if retireAdoption(request) then
                restoreSelectionOnlyRaw(request)
                clear(request)
            end
            return
        end
        if request.hideSeq then _G[PREFIX.."SPAWNHIDE_DELETESEQ"] = request.hideSeq end
        cancelHide(request)
        -- Placed already: the drop was committed before the object was deleted.
        local placed = type(request.onEnd) == "function" and placedOperation(request) ~= nil
        journal(nil); clear(request, placed, request.discardReason or "the object was deleted before it was placed.")
    end
end

-- Delete on the object Grab is handing to, or carrying on, the cursor removes it as a cancel does,
-- leaving history as it was before it was made. True when this owns that deletion. One whose drop
-- has already committed is placed: its Delete is an ordinary deletion.
function Spawn.DiscardOnDelete(spawn)
    spawn = spawn and tostring(spawn)
    local request = Spawn.current
    if not (spawn and request and request.spawn == spawn and not request.selectionOnly and not request.released
        and validContext(request) and (request.state == "acquiring" or request.state == "carrying")) then return false end
    if placedOperation(request) then return false end
    markDiscard(request, "the object was deleted before it was placed.")
    if request.hideSeq then _G[PREFIX.."SPAWNHIDE_DISCARDSEQ"] = request.hideSeq end
    Spawn.Tick()
    return true
end

-- A blueprint spawn spawns its saved group at the player's feet and names the leader in its
-- reply. With Grab on, the group is selected by that leader and carried as a whole, as a typed
-- spawn is. Grab drops the group with one group move, and that placement is one Undo step, which
-- removes the group as a Catalogue placement's does. A blueprint that never reaches the cursor, or
-- whose carry ends any other way (Escape, a right-click, Delete, an interruption), is removed, as a
-- cancelled spawn is. One that arrives while another object is being placed or carried, or after
-- the editing context changed, stays where it spawned, and chat says so.
local BLUEPRINT_TIMEOUT = 10
-- How long native may take to start the carry once the group is selected: a large group's members
-- can take many seconds to load and be picked up.
local BLUEPRINT_CARRY_WAIT = 60
-- How long the selection may name something else before the blueprint counts as deselected: the
-- session can publish a new foreground a moment before its target.
local BLUEPRINT_DESELECT_GRACE = 1
-- After a carry ends, how long its drop has to reach the session before the group counts as not
-- placed, and the longest a commit native has published but the session has not read holds that.
local BLUEPRINT_DROP_WAIT, BLUEPRINT_DROP_HOLD = .5, 3
local BLUEPRINT_LEFT = " The blueprint's group was left where it spawned."
local BLUEPRINT_CANCELLED = "the blueprint was cancelled before it reached the cursor, so its group was removed."
local BLUEPRINT_NOT_PICKED = "the blueprint's group couldn't be picked up, so it was removed."

-- A blueprint whose group may still be unplaced is noted, so a reload or disconnect can say so.
local function journalBlueprint(leader)
    if not EditMode.db then return end
    EditMode.db.spawnGrabBlueprintPending = leader and {spawn=leader,
        phase=C_Epsilon and C_Epsilon.GetPhaseId and tostring(C_Epsilon.GetPhaseId()) or "0"} or nil
end
local function unjournalBlueprint(leader)
    local pending = EditMode.db and EditMode.db.spawnGrabBlueprintPending
    if pending and pending.spawn == leader then journalBlueprint(nil) end
end

-- keepJournal: its group is still being removed (discardBlueprint), so the note stays until it is gone.
local function finishBlueprint(bp, keepJournal)
    if Spawn.blueprint ~= bp then return end
    Spawn.blueprint = nil
    if bp.leader and not keepJournal then unjournalBlueprint(bp.leader) end
    local groups = EditMode.GroupEditing
    local current = groups and groups.Current and groups.Current()
    if bp.leader and current and current.spawn == bp.leader and validContext(bp)
        and not EditMode.LiteMode.IsToolsActive() then
        -- As clear() does for a placed spawn: a later spawn may arrive before native retires
        -- this released foreground.
        EditMode.liteSuspendedSelection = {context=bp.context, generation=EditMode.GetSelectionToken()}
    end
end

-- Another placement, carry or selection under way, when sent or when its reply arrives.
local function blueprintBlocked()
    local groups = EditMode.GroupEditing
    return Spawn.current ~= nil or Spawn.next ~= nil
        or EPSILON_EDIT_MODE_CARRYACTIVE == 1 or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1
        or EPSILON_EDIT_MODE_DRAGGING == 1 or not groups or groups.request ~= nil
end

-- The members the group read named when the blueprint was selected, kept for its removal.
local function blueprintMembers(bp)
    local snapshot = bp.selection and bp.selection.snapshot
    local members = {}
    for _, record in ipairs(snapshot and snapshot.records or {}) do
        if record.spawn then members[#members + 1] = {spawn=record.spawn, entry=tonumber(record.entry)} end
    end
    return members
end

-- The removal of a blueprint's group that was never placed, retried a few times when refused
-- (DISCARD_ATTEMPTS), as a cancelled spawn's is. Keyed by context and leader.
Spawn.discards = {}
local REMOVE_FAILED = "couldn't remove every object of the blueprint. Check where it spawned."
-- Missing answers a group's removal once its leader leads no group: the group was taken apart, or
-- its leader was deleted and the group passed to another member. The members the selection read
-- are then removed by spawn; Missing again means they are gone too.
local function discardMembers(discard, finish)
    if #discard.members == 0 then finish(nil, discard.notice); return end
    local targets, entries = {}, {}
    for i, member in ipairs(discard.members) do targets[i], entries[i] = {spawn=member.spawn}, member.entry end
    local done = false
    local function status(tx, state)
        if done then return end
        local code = tx and (tx.statusCode or tx.reason)
        if state == "confirmed" or code == "Missing" then done = true; finish(nil, discard.notice)
        elseif state == "rejected" or state == "cancelled" or (state == "unknown" and tx and tx.finished) then
            done = true; finish(REMOVE_FAILED)
        end
    end
    -- Only the objects the blueprint made: a spawn that now holds another kind of object stops it.
    local op = EditMode.ObjectEditing.Edit({targets=targets}, {action="Delete", goesThrough=true,
        validate=function(snapshot)
            for n, record in ipairs(snapshot and snapshot.records or {}) do
                if entries[n] and tonumber(record.entry) ~= entries[n] then return false end
            end
            return true
        end}, status)
    if not op and not done then done = true; finish(REMOVE_FAILED) end
end

local function sendDiscard(discard)
    local key = discard.context.."|"..discard.leader
    if Spawn.discards[key] ~= discard then return end
    local function finish(message, notice)
        if Spawn.discards[key] == discard then Spawn.discards[key] = nil end
        unjournalBlueprint(discard.leader)
        if message then warn(message) elseif notice then EditMode.Feedback.Info("Spawn with Grab: "..notice) end
    end
    if not EditMode.ContextMatches(discard.context) then
        finish("the editing context changed."..BLUEPRINT_LEFT)
        return
    end
    discard.attempts = discard.attempts + 1
    local function again()
        if discard.attempts >= DISCARD_ATTEMPTS then
            finish("couldn't remove the blueprint's group. It is still where it spawned.")
        else C_Timer.After(DISCARD_RETRY_DELAY, function() sendDiscard(discard) end) end
    end
    local groups = EditMode.GroupEditing
    local sent, why = false, nil
    if groups and groups.Discard then
        sent, why = groups.Discard(discard.leader, function(status, tx)
            local code = tx and (tx.statusCode or tx.reason)
            if status == "confirmed" then finish(nil, discard.notice)
            elseif code == "Missing" then discardMembers(discard, finish)
            elseif status == "unknown" then finish("removal of the blueprint's group could not be confirmed. Check it in the world.")
            else again() end
        end)
    end
    -- Another deletion of the group is already under way; it answers for itself.
    if not sent and why == "pending" then finish()
    elseif not sent then again() end
end

-- notice: said in chat once the group is gone, for a removal the player did not ask for directly.
local function discardBlueprint(bp, notice)
    local discard = {leader=bp.leader, context=bp.context, attempts=0, members=blueprintMembers(bp), notice=notice}
    local carried = bp.state == "carrying"
    finishBlueprint(bp, true)
    journalBlueprint(discard.leader)
    if not carried then
        -- Never handed to the cursor: let go of its selection and any group read still under way,
        -- so native cannot pick it up while it is removed.
        local groups = EditMode.GroupEditing
        if groups and groups.request and groups.request == bp.selection and groups.Interrupt then
            groups.Interrupt("Blueprint removed.")
        end
        local current = groups and groups.Current and groups.Current()
        if current and current.spawn == discard.leader and EditMode.DropSelection then EditMode.DropSelection() end
    end
    Spawn.discards[discard.context.."|"..discard.leader] = discard
    sendDiscard(discard)
end

local function selectBlueprint(bp, leader)
    bp.leader, bp.state = leader, "selecting"
    journalBlueprint(leader)
    local multi = EditMode.MultiSelection
    local options = {carry=true, replaceSelection=multi and multi.Count() >= 2 or nil,
        valid=function() return Spawn.blueprint == bp and not bp.cancelled and active() and validContext(bp) end}
    bp.selection = EditMode.GroupEditing.Select(true, leader, false, options)
    if not bp.selection then discardBlueprint(bp, BLUEPRINT_NOT_PICKED) end
end

local function blueprintStatus(bp, op, state)
    local final = state == "confirmed" or state == "rejected" or state == "cancelled"
        or (state == "unknown" and op.finished)
    if final and bp.wireID and Spawn.wire[bp.wireID] == bp then Spawn.wire[bp.wireID] = nil end
    if Spawn.blueprint ~= bp then return end
    if state == "confirmed" then
        local leader = Spawn.BlueprintLeader(op.rows and op.rows[1])
        if not leader then finishBlueprint(bp); return end
        bp.leader = leader
        if not validContext(bp) then
            finishBlueprint(bp); warn("the editing context changed."..BLUEPRINT_LEFT)
        elseif not active() then
            -- Spawn with Grab was turned off meanwhile: it stays where it spawned, as its spawns do.
            finishBlueprint(bp)
        elseif bp.cancelled then
            discardBlueprint(bp, BLUEPRINT_CANCELLED)
        elseif blueprintBlocked() then
            finishBlueprint(bp); warn("another object was being placed or carried."..BLUEPRINT_LEFT)
        else selectBlueprint(bp, leader) end
    elseif state == "rejected" or state == "cancelled" then
        if not op.sentAt then
            -- Never reached the server (the phase or map changed while it waited in line).
            local reason = "blueprint not spawned. "..(plainReason(op.reason) or "It could not be sent.")
            finishUnsent(bp, reason); warn(reason)
        end
        finishBlueprint(bp)
    elseif state == "unknown" then
        -- A late reply would pick the group up long after the spawn; it stays where it spawned.
        finishBlueprint(bp)
    end
end

-- The group move a drop commits for this carry. Polled first: a click can complete and publish its
-- commit between Lua updates, and a placed group must never be removed.
local function blueprintPlaced(bp)
    local session = EditMode.Session
    if session and session.Poll then session:Poll() end
    for _, op in pairs(session and session.operations or {}) do
        if op.context == bp.context and op.kind == 1 and op.tool == 4 and not refusedDrop(op)
            and ((op.spawn or op.expectedSpawn) == bp.leader or (bp.carryGeneration and op.generation == bp.carryGeneration))
            and (op.ordinal or math.huge) > (bp.carryOrdinal or 0) then return true end
    end
    return false
end

-- Native has published a commit the session has not read yet.
local function commitWaiting()
    local seq = tonumber(_G[PREFIX.."SEQ"]) or 0
    return seq ~= 0 and seq ~= (tonumber(_G[PREFIX.."COMMITACK"]) or 0)
end

-- The carry is over, or Edit Mode let go of it. A drop placed the group; anything else left it
-- unplaced where it spawned, and it is removed. Undecided while a commit may still be on its way.
local function endBlueprintCarry(bp)
    if blueprintPlaced(bp) then finishBlueprint(bp); return end
    -- An interruption native has not acted on yet: still carrying.
    if EPSILON_EDIT_MODE_CARRYACTIVE == 1 then bp.endedAt = nil; return end
    local now = GetTime()
    bp.endedAt = bp.endedAt or now
    local waited = now - bp.endedAt
    if waited < BLUEPRINT_DROP_WAIT then return end
    if commitWaiting() then
        -- Never removed while its drop may still arrive: past the hold it stays where it is.
        if waited >= BLUEPRINT_DROP_HOLD then finishBlueprint(bp) end
        return
    end
    discardBlueprint(bp)
end

-- The carry has started: the group is one placement step from here, so Undo removes it, and the drop
-- that places it belongs to that step (History:RecordBlueprint).
local function startBlueprintCarry(bp)
    local session = EditMode.Session
    -- Only a commit admitted from here on can be this carry's drop.
    bp.state, bp.carryGeneration = "carrying", EditMode.GetSelectionToken()
    bp.carryOrdinal = session and session.operationOrdinal or 0
    local history = EditMode.History
    local snapshot = bp.selection and bp.selection.snapshot
    if history and history.RecordBlueprint then history:RecordBlueprint(snapshot and snapshot.records, bp.leader) end
end

-- Delete on a blueprint's group that Grab has not placed removes it as a cancelled carry does.
-- True when this owns that deletion. A group whose drop has already committed is placed: its
-- Delete is an ordinary group deletion.
function Spawn.DiscardBlueprint(spawn)
    spawn = spawn and tostring(spawn)
    local bp = Spawn.blueprint
    if bp and spawn and bp.leader == spawn and validContext(bp) and
        (bp.state == "selecting" or bp.state == "carrying") then
        if bp.state == "carrying" and blueprintPlaced(bp) then finishBlueprint(bp); return false end
        discardBlueprint(bp)
        return true
    end
    return spawn ~= nil and Spawn.discards[EditMode.GetOperationContext().."|"..spawn] ~= nil
end

-- A new blueprint finds the previous one still held: a carry that has ended is settled at once (a
-- drop or a commit on its way keeps it; anything else removes it), and one that never reached the
-- cursor is removed. False while that one is still sent or carried: the new one is not taken.
local function settlePreviousBlueprint()
    local bp = Spawn.blueprint
    if not bp then return true end
    if not validContext(bp) then finishBlueprint(bp); return true end
    if bp.state == "carrying" then
        if EPSILON_EDIT_MODE_CARRYACTIVE == 1 then return false end
        if blueprintPlaced(bp) or commitWaiting() then finishBlueprint(bp) else discardBlueprint(bp) end
        return true
    end
    if bp.state == "selecting" then
        if EPSILON_EDIT_MODE_CARRYACTIVE == 1 then return false end
        discardBlueprint(bp, BLUEPRINT_CANCELLED)
        return true
    end
    return false
end

-- Takes a blueprint spawn command for Grab. False when it should go through unchanged: Grab off,
-- another placement, carry or edit under way (said in chat), or the command lane unavailable.
-- options.send: an addon's own envelope (EpsilonLib command wireID, with its buffer entry data).
function Spawn.RequestBlueprint(command, options)
    options = options or {}
    if not active() or type(command) ~= "string" or #command >= 250
        or not (EditMode.RuntimeRunning and EditMode.RuntimeRunning()) then return false end
    if not settlePreviousBlueprint() or blueprintBlocked() then
        warn("another object is being placed or carried, so the new blueprint will stay where it spawns.")
        return false
    end
    local bp = {command=command, context=EditMode.GetOperationContext(), state="sending",
        startedAt=GetTime(), send=options.send, wireID=options.wireID, data=options.data}
    local transport
    if bp.send then
        transport = function(_, callback)
            bp.sent, bp.result, bp.rows = true, callback, {}
            Spawn.wire[bp.wireID] = bp
            local wasForwarding = Spawn.forwarding
            Spawn.forwarding = true
            local ok, result = pcall(bp.send)
            Spawn.forwarding = wasForwarding
            if not ok then error(result) end
            return result
        end
    end
    Spawn.blueprint = bp
    -- Shown in chat as the server's lines are without Edit Mode; an addon's envelope keeps its own.
    local op = EditMode.Transactions:Submit({commands={command}, single=true, initiatedCommand=command,
        kind="blueprint-grab", context=bp.context, override=true, timeout=BLUEPRINT_TIMEOUT,
        transport=transport, onStatus=function(operation, state) blueprintStatus(bp, operation, state) end})
    if not op then
        if Spawn.blueprint == bp then Spawn.blueprint = nil end
        return false
    end
    bp.operation = op
    -- An interrupted interaction keeps the command, which the player asked for, and removes the
    -- group once it has spawned (blueprintStatus).
    op.cancelInteraction = function() bp.cancelled = true; return true end
    return true
end

function Spawn.TickBlueprint()
    local bp = Spawn.blueprint
    if not bp or bp.state == "sending" then return end
    if not validContext(bp) then
        finishBlueprint(bp); warn("the editing context changed."..BLUEPRINT_LEFT)
        return
    end
    if bp.state == "carrying" and (bp.cancelled or not active() or EPSILON_EDIT_MODE_CARRYACTIVE ~= 1) then
        endBlueprintCarry(bp)
        return
    end
    local groups = EditMode.GroupEditing
    if bp.state == "selecting" then
        local current = not (groups.request and groups.request == bp.selection) and groups.Current() or nil
        local mine = current and current.spawn == bp.leader
        if mine and EPSILON_EDIT_MODE_CARRYACTIVE == 1 then startBlueprintCarry(bp); return end
        -- Spawn with Grab turned off: it stays where it spawned, as its spawns do.
        if not active() then finishBlueprint(bp); return end
        if bp.cancelled then discardBlueprint(bp, BLUEPRINT_CANCELLED); return end
        local now = GetTime()
        if groups.request and groups.request == bp.selection then
            -- The group read is still under way; the pickup wait covers it too.
            bp.selectedAt = bp.selectedAt or now
        elseif not mine then
            bp.deselectedAt = bp.deselectedAt or now
            if now - bp.deselectedAt >= BLUEPRINT_DESELECT_GRACE then discardBlueprint(bp, BLUEPRINT_CANCELLED) end
            return
        end
        bp.deselectedAt = nil
        -- Native starts the carry once the leader is loaded and its pose is ready.
        bp.selectedAt = bp.selectedAt or now
        if now - bp.selectedAt > BLUEPRINT_CARRY_WAIT then
            discardBlueprint(bp, "the blueprint didn't reach the cursor within a minute, so its group was removed.")
        end
    elseif bp.state == "carrying" then
        bp.endedAt = nil
    end
end

-- Addons that place objects themselves (Furnish, builders) send many spawns at once.
-- Grab holds one object and would replace each with the next, so another addon's
-- spawn passes through when it names its own position, or is part of a burst.
-- The player's typed and macro spawns, and an addon's single spawn, keep Grab.
local MANUAL_COMMAND = "EL: Manual Command" -- EpsilonLib's route for chat commands
-- A spawn is part of a burst when its addon's previous spawn is still held here and
-- has not been answered, or was answered less than CHAIN_GAP seconds ago (a chain
-- sending its next spawn from the reply). The burst lasts until the addon pauses.
local CHAIN_GAP, BURST_QUIET = .5, 3
Spawn.bursts = {}
local function startsWord(word, keyword) return #word > 0 and keyword:sub(1, #word) == word end
-- Whether a spawn names where its object goes, read as the server reads it: posx,
-- posy or posz with a number, or a relative move. The server accepts any shortening
-- of a keyword and tests move and relative before the positions.
local function placesItself(command)
    local rest = command:gsub("|H.-|h.-|h", "x"):match("^gobject spawn%s+%S+(.*)$")
    local words = {}
    for word in (rest or ""):gmatch("%S+") do words[#words+1] = word:lower() end
    for i = 1, #words - 1 do
        local word = words[i]
        if startsWord(word, "move") or startsWord(word, "relative") then return true end
        if (startsWord(word, "posx") or startsWord(word, "posy") or startsWord(word, "posz"))
            and tonumber(words[i+1]) then return true end
    end
    return false
end
-- "chat" is the player typing or running a macro, which goes through the chat edit box.
-- Any other chat spawn was sent by an addon's code, such as a Spawn button.
local function chatSender(command)
    if not command:match("^gobject spawn ") then return "chat" end
    local stack = callerStack()
    if stack == "" or stack:find("chatedit_sendtext", 1, true) then return "chat" end
    return "chat-addon"
end
local function forward(request)
    if not request.passThrough then return end
    local wasForwarding = Spawn.forwarding
    Spawn.forwarding = true
    local ok, err = pcall(request.passThrough)
    Spawn.forwarding = wasForwarding
    if not ok then geterrorhandler()(err) end
end
-- Give an addon's earlier spawn back once its burst shows. One still queued is sent
-- unchanged; one already sent keeps its object where the addon put it. One already
-- handed to the cursor stays with Grab; it is never removed.
local function releaseHeld(request)
    if request == Spawn.next then
        Spawn.next, request.released = nil, true
        cancelHide(request)
        if request.hideSeq and tonumber(_G[PREFIX.."SPAWNHIDE_SEQ"]) == request.hideSeq then retireHideMailbox() end
        forward(request)
    elseif request == Spawn.current and not request.adoption
        and request.state ~= "acquiring" and request.state ~= "carrying" then
        request.released = true
        cancelHide(request)
        -- A spawn still waiting in the transport lane goes out without Grab's randomization.
        if request.originalTransport then request.transportCommand = request.originalTransport end
        -- Answered already: nothing more will arrive to clear it.
        if request.answeredAt then journal(nil); clear(request) end
    end
end
local function heldFrom(sender)
    for _, request in ipairs({Spawn.next or false, Spawn.current or false}) do
        if request and request.sender == sender and not request.released
            and not request.selectionOnly and not request.discard then return request end
    end
end
local function burstSpawn(sender, now)
    local burst = Spawn.bursts[sender]
    if burst and now - burst.at <= BURST_QUIET then burst.at = now; return true end
    Spawn.bursts[sender] = nil
    local held = heldFrom(sender)
    if not held or (held.answeredAt and now - held.answeredAt > CHAIN_GAP) then return false end
    Spawn.bursts[sender] = {at=now}
    releaseHeld(held)
    return true
end
-- sender: an EpsilonLib registration name, "chat", "chat-addon", or nil for an
-- envelope EpsilonLib did not record.
local function addonPlacesSpawn(command, sender)
    if not command or not command:match("^gobject spawn ") or sender == "chat" then return false end
    -- The chat hook already decided this one before EpsilonLib rerouted it.
    if sender == MANUAL_COMMAND then return true end
    local burst = sender ~= nil and burstSpawn(sender, GetTime())
    return burst or placesItself(command)
end

local function takeOverEpsilonLibGameobjectSpawns(original)
    return function(prefix, payload, channel, ...)
        if Spawn.forwarding or prefix ~= "Command" or type(payload) ~= "string" or channel ~= "GUILD" then
            return original(prefix,payload,channel,...)
        end
        local grab = active()
        local tools = EditMode.LiteMode.IsToolsActive() and not EditMode.IsEditMode()
        if grab then
            -- An addon's blueprint spawn (Blueprint Manager sends `gobject blueprint spawn <id>`) goes out
            -- in its own envelope, so the addon still gets its reply. Edit Mode's own lane, and a chat
            -- command the chat hook already let through, are not taken again.
            local id, text = payload:match("^i([%w][%w][%w][%w])(.*)$")
            local commands = EpsilonLib and EpsilonLib.AddonCommands
            local data = id and commands and commands._CommandBuffer and commands._CommandBuffer[id]
            local sender = data and data.name
            if text and sender ~= "EpsilonEditMode" and sender ~= MANUAL_COMMAND and Spawn.BlueprintCommand(text) then
                local args, n = {...}, select("#",...)
                if Spawn.RequestBlueprint(text, {wireID=id, data=data,
                    send=function() return original(prefix,payload,channel,unpack(args,1,n)) end}) then return end
            end
        end
        if grab or tools then
            local id, command = payload:match("^i([%w][%w][%w][%w])(.*)$")
            local transportCommand = normalizeSpawnLink(command)
            command = Spawn.Command(transportCommand)
            local commands = EpsilonLib and EpsilonLib.AddonCommands
            local data = id and commands and commands._CommandBuffer and commands._CommandBuffer[id]
            local sender = data and data.name
            -- Our coordinated catalogue/Undo commands already have a placement or
            -- restoration owner. Do not recapture them or deadlock their command lane.
            if command and (grab or isCopy(command)) and sender ~= "EpsilonEditMode"
                and not objectMoverBuilderSpawn(command, sender)
                and not addonPlacesSpawn(command, sender) then
                local args, n = {...}, select("#",...)
                local request = {origin=initiatedOrigin,wireID=id,data=data,transportCommand=transportCommand,
                    originalTransport=transportCommand,selectionOnly=not grab,sender=sender}
                request.send = function()
                    return original(prefix,"i"..id..request.transportCommand,channel,unpack(args,1,n))
                end
                request.passThrough = function()
                    return original(prefix,"i"..id..transportCommand,channel,unpack(args,1,n))
                end
                Spawn.Request(command,request)
                return
            end
        end
        return original(prefix,payload,channel,...)
    end
end

local driver = (EditMode.DriverFrame or CreateFrame)("Frame")
local whenAwake = EditMode.WhenAwake or function(fn) fn() end
whenAwake(function() driver:RegisterEvent("CHAT_MSG_ADDON") end)
driver:SetScript("OnEvent",function(_,_,prefix,message,channel,sender)
    if prefix ~= "Command" and prefix ~= "EPSILON_OBJ_SEL" and prefix ~= "EPSILON_OBJ_INFO" then return end
    if prefix == "Command" then
        if not next(Spawn.wire) then return end
    elseif not Spawn.current then return end
    local name, realm = UnitFullName("player")
    local fullName = name and (name.."-"..((realm and realm~="") and realm or GetRealmName()))
    if not EditMode.ObjectRecords.TrustedSender(channel,sender,name,fullName) then return end
    if prefix == "Command" then
        local opcode,id,rest = message:match("^([afom])([%w][%w][%w][%w])(.*)$")
        local request = id and Spawn.wire[id]
        if not request or not request.result then return end
        if opcode == "m" then request.rows[#request.rows+1] = rest
        elseif opcode == "o" or opcode == "f" then
            local callback = request.result; request.result = nil
            Spawn.wire[id] = nil
            callback(opcode == "o",request.rows)
        end
    else
        local request = Spawn.current
        if not request or not validContext(request) then return end
        local record = EditMode.ObjectRecords.Parse(prefix,message,request.context,GetTime())
        -- A selected spawn's message can arrive after its Create reply. Its text rounds the pose,
        -- so it never replaces the reply's exact record of the same incarnation.
        local held = record and request.records[record.spawn]
        if record and not (held and not held.rounded and EditMode.ObjectRecords.SameGuid(held.guid,record.guid)) then
            request.recordOrder = request.recordOrder or {}
            if not held then request.recordOrder[#request.recordOrder+1] = record.spawn end
            request.records[record.spawn] = record
            if #request.recordOrder > 128 then request.records[table.remove(request.recordOrder,1)] = nil end
        end
    end
end)
local elapsed = 0
driver:SetScript("OnUpdate",function(_,dt)
    elapsed=elapsed+dt
    if elapsed < .05 then return end
    elapsed=0
    if Spawn.current or Spawn.next then Spawn.Tick() end
    if Spawn.blueprint then Spawn.TickBlueprint() end
end)

-- The takeovers below are installed once Edit Mode wakes (Dormancy.lua), never under DirectX 12.
local whenStarted = EditMode.WhenAwake or EditMode.RegisterLoginCallback
whenStarted(function()
    Spawn.enabled = EditMode.db and EditMode.db.spawnWithGrab == true
    _G[PREFIX.."SPAWNWITHGRAB"] = Spawn.enabled and 1 or 0
    if Spawn.installed then return end
    Spawn.installed = true
    -- The current mode's Grab setting owns typed spawn and copy placement.
    -- Outside Edit Mode, tools can still select a copy without carrying it.
    local sendChatMessage = SendChatMessage
    if type(sendChatMessage) == "function" then
        local function SendChatMessageTakingOverGameobjectSpawns(text, ...)
            if type(text) ~= "string" or not text:find("^%s*[%.!]") then return sendChatMessage(text, ...) end
            local grab = active()
            -- A typed or macro blueprint spawn: picked up as a whole group, or sent below unchanged.
            if grab and Spawn.BlueprintCommand(text, true) and Spawn.RequestBlueprint(text:sub(2)) then return end
            local tools = EditMode.LiteMode.IsToolsActive() and not EditMode.IsEditMode()
            local command = (grab or tools) and Spawn.Command(text,true)
            if command and (grab or isCopy(command)) and not objectMoverBuilderSpawn(command, "chat") then
                local sender = chatSender(command)
                if not addonPlacesSpawn(command, sender) then
                    local args, n = {...}, select("#",...)
                    Spawn.Request(command,{origin=initiatedOrigin,selectionOnly=not grab,sender=sender,
                        passThrough=function() return sendChatMessage(text, unpack(args,1,n)) end})
                    return
                end
            end
            return sendChatMessage(text, ...)
        end
        SendChatMessage = SendChatMessageTakingOverGameobjectSpawns
    end
    if C_ChatInfo and type(C_ChatInfo.SendAddonMessage) == "function" then
        C_ChatInfo.SendAddonMessage = takeOverEpsilonLibGameobjectSpawns(C_ChatInfo.SendAddonMessage)
    end
    if type(SendAddonMessage) == "function" then
        SendAddonMessage = takeOverEpsilonLibGameobjectSpawns(SendAddonMessage)
    end
    local pending = EditMode.db and EditMode.db.spawnGrabPending
    if pending and pending.spawn then
        warn("placement was interrupted by a reload or disconnect. Check unplaced object "..tostring(pending.spawn)
            .." in phase "..tostring(pending.phase).." before spawning again.")
        journal(nil)
    end
    local blueprint = EditMode.db and EditMode.db.spawnGrabBlueprintPending
    if blueprint and blueprint.spawn then
        warn("a blueprint's placement was interrupted by a reload or disconnect. Check the group led by "
            ..tostring(blueprint.spawn).." in phase "..tostring(blueprint.phase).." before spawning again.")
        journalBlueprint(nil)
    end
end)
