local _, EditMode = ...
local Session = {}
EditMode.EditSession = Session
local Records = EditMode.ObjectRecords
local PREFIX = "EPSILON_EDIT_MODE_"
-- Readbacks run at ages 1, 2 and 4 s; an unmatched edit finishes at the next slot,
-- or at the ceiling when a readback cannot be sent or never settles.
local READBACKS, OBSERVATION_CEILING = 3, 60
-- The longest an identification pass waiting on reads skips frames before it looks again.
local IDENTIFY_SLEEP_LIMIT = 1
-- Identification and record reads leave two of the object service's seven request slots free,
-- for an edit's read and its mutation.
local IDENTIFY_SLOTS = 5
-- The record cache never shrinks below this, so selecting a few objects does not discard the
-- records of a large selection made just before it, which reselecting would read again.
local OBSERVATION_FLOOR = 2048
-- A target this long out of the foreground, behind a newer selection, gives up its reads (Prune).
local TARGET_RELEASE_SECONDS = 10
local EVENT_KINDS = {"ADOPT", "RESET"}

-- Bridge keys read every frame, built once instead of concatenated on each poll.
local K = setmetatable({}, { __index = function(keys, name)
    local key = PREFIX .. name
    keys[name] = key
    return key
end })
local function guidKeys(prefix)
    return { prefix .. "LOW_LO", prefix .. "LOW_HI", prefix .. "HIGH_LO", prefix .. "HIGH_HI" }
end
local SEL_GUID, COMMIT_GUID = guidKeys(PREFIX .. "SEL_GUID_"), guidKeys(PREFIX .. "COMMITGUID_")
-- Roster keys for each member index, built on first use.
local memberKeys = setmetatable({}, { __index = function(keys, index)
    local prefix = PREFIX .. "MULTI" .. index .. "_"
    local value = { generation = prefix .. "GEN", world = prefix .. "WORLD", guid = guidKeys(prefix .. "GUID_") }
    keys[index] = value
    return value
end })

-- Native capability bounds parsing while the runtime starts.
function Session.SelectionCapacity(globals)
    local value=tonumber((globals or _G)[K.MULTICAPACITY])
    return value and value==math.floor(value) and value>=32 and value<=4294967295 and value or 32
end

function Session.ScaleLimitReason(isGroup)
    return isGroup and "That would make part of the group larger than scale 50."
        or "Objects can't be larger than scale 50."
end

-- A whole 32-bit word, as guid() requires of each of its four.
local function word(v)
    return v and v >= 0 and v < 4294967296 and v == math.floor(v)
end

local function guid(g, keys)
    local out = { tonumber(g[keys[1]]), tonumber(g[keys[2]]), tonumber(g[keys[3]]), tonumber(g[keys[4]]) }
    for i = 1, 4 do
        local v = out[i]
        if not v or v < 0 or v >= 4294967296 or v ~= math.floor(v) then return nil end
    end
    if out[1] == 0 and out[2] == 0 and out[3] == 0 and out[4] == 0 then return nil end
    return out
end

local function quaternion(rx, ry, rz)
    local x, y, z = math.rad(rx or 0) / 2, math.rad(ry or 0) / 2, math.rad(rz or 0) / 2
    local cx, sx, cy, sy, cz, sz = math.cos(x), math.sin(x), math.cos(y), math.sin(y), math.cos(z), math.sin(z)
    return { sx*cy*cz-cx*sy*sz, cx*sy*cz+sx*cy*sz, cx*cy*sz-sx*sy*cz, cx*cy*cz+sx*sy*sz }
end

local function positionMatches(expected, observed)
    if math.abs(observed-expected) <= .03 then return true end
    -- SendObjectInfo uses std::stringstream's default six significant digits,
    -- so 12345.046875 comes back as 12345. Compare that exact wire value too.
    -- Do not round the observation or loosen the tolerance for other positions.
    return observed == tonumber(("%.6g"):format(expected))
end

-- Each pose key with its bridge name, built once: every member of a large edit sends a pose.
local POSE_FIELDS = { {"x","X"}, {"y","Y"}, {"z","Z"}, {"rx","RX"}, {"ry","RY"}, {"rz","RZ"}, {"scale","SCALE"} }
local function canonicalPosePayload(record)
    if not record then return end
    local payload = { POSEVALID = 1 }
    for i = 1, 7 do
        local field = POSE_FIELDS[i]
        local value = record[field[1]]
        if type(value) ~= "number" or value ~= value or math.abs(value) > 1000000 then return end
        payload[field[2]] = value
    end
    if payload.SCALE <= .0001 then return end
    return payload
end

function Session.Matches(op, record)
    if not record or record.spawn ~= op.spawn or record.context ~= op.context then return false end
    if op.isGroup and record.groupLeader ~= op.spawn then return false end
    if op.kind ~= 1 then return true end
    local t, p = op.tool, op.pose
    if t == 1 or t == 4 or t == 5 then
        if not positionMatches(p.x, record.x) or not positionMatches(p.y, record.y) or
            not positionMatches(p.z, record.z) then return false end
    end
    if t == 2 or t == 4 or t == 5 then
        if not (record.rx and record.ry and record.rz) then return false end
        local a, b = quaternion(p.rx,p.ry,p.rz), quaternion(record.rx,record.ry,record.rz)
        local dot = math.abs(a[1]*b[1]+a[2]*b[2]+a[3]*b[3]+a[4]*b[4])
        if dot < .99999 then return false end
    end
    if t == 3 or t == 4 then
        if not record.scale or math.abs(record.scale-p.scale) > .001 then return false end
    end
    return true
end

function Session.New(options)
    local self = { options = options, globals = options.globals or _G, targets = {}, operations = {},
        order = {}, liveCount = 0, reactiveCount = 0, liveEpoch = 0, pruneDirty = true, observations = {}, observationOrder = {}, refreshes = {}, outbound = {}, eventSerial = 0,
        manualSequence = 0, operationOrdinal = 0, commitBatches = {}, restoringOps = {}, latestTransform = {},
        interruptionSequence = tonumber((options.globals or _G)[PREFIX.."INTERRUPTSEQ"]) or 0,
        context = options.context(), world = 0, foreground = 0, maximum = options.maximum or math.huge }
    setmetatable(self, { __index = Session })
    -- The newest-transform index describes this order list; Reset replaces both together.
    self.latestTransformOrder = self.order
    self:SeedEvents()
    return self
end

-- Native keeps its last-seen event sequences across /reload and compares them by
-- inequality. Continue past every published sequence and acknowledgement so a new
-- event can never look already seen.
function Session:SeedEvents()
    for _, kind in ipairs(EVENT_KINDS) do
        self.eventSerial = math.max(self.eventSerial, tonumber(self.globals[K[kind.."SEQ"]]) or 0,
            tonumber(self.globals[K[kind.."ACK"]]) or 0)
    end
end

-- Ordered live nodes are operation objects. Retained history keeps its own order.
-- Removed nodes keep their next link so callbacks may finish other nodes safely.
function Session:AddLive(op)
    op.livePrevious, op.liveNext = self.liveTail, nil
    if self.liveTail then self.liveTail.liveNext = op else self.liveHead = op end
    self.liveTail, self.liveCount = op, self.liveCount + 1
    op.live = true
    if op.manual then self:MarkReactive(op) end
end

function Session:RemoveLive(op)
    if not op.live then return end
    if op.livePrevious then op.livePrevious.liveNext = op.liveNext else self.liveHead = op.liveNext end
    if op.liveNext then op.liveNext.livePrevious = op.livePrevious else self.liveTail = op.livePrevious end
    self.liveCount, op.live = self.liveCount - 1, false
    if op.reactive then op.reactive, self.reactiveCount = nil, (self.reactiveCount or 1) - 1 end
end

-- Only manual and command-confirmed edits act on an observation (RefreshManualIncarnation and
-- TryConfirm return at once for every other edit). Count the live ones, each once, so an
-- observation skips the walk of a large edit's live members when none of them can react.
function Session:MarkReactive(op)
    if op.live and not op.reactive then op.reactive, self.reactiveCount = true, (self.reactiveCount or 0) + 1 end
end

function Session:VisitLive(action)
    local epoch, stop, op = self.liveEpoch, self.operationOrdinal, self.liveHead
    while op and epoch == self.liveEpoch and op.ordinal <= stop do
        local nextOp = op.liveNext
        if self.operations[op.id] == op and not op.terminal and action(op) == false then return end
        op = nextOp
    end
end

function Session:Status(op, status)
    op.status = status
    -- Readers that cache what edits show (the Inspector) compare this serial.
    self.statusSerial = (self.statusSerial or 0) + 1
    if EditMode.History then EditMode.History:SessionStatus(op, status) end
    if self.options.onStatus then self.options.onStatus(op, status) end
end

function Session:SendEvent(kind, payload)
    self.pruneDirty = true
    local event = { kind = kind, payload = payload }
    self.outbound[#self.outbound + 1] = event
    return event
end

-- Native membership retains independent intent generations. A background member
-- still needs identification and its binding, even before a drag. Object data
-- reads use server selection and are deferred until an action needs them.
function Session:SelectionGenerations()
    local out, seen = {}, {}
    local function add(generation)
        if generation and generation > 0 and generation == math.floor(generation) and not seen[generation] then
            seen[generation] = true
            out[#out + 1] = generation
        end
    end
    add(self.foreground)
    local g = self.globals
    if tonumber(g[K.BRIDGEWORLD]) == self.world then
        local count = tonumber(g[K.MULTICOUNT]) or 0
        if count >= 0 and count <= Session.SelectionCapacity(g) and count == math.floor(count) then
            for index = 1, count do
                local keys = memberKeys[index]
                if tonumber(g[keys.world]) == self.world then
                    add(tonumber(g[keys.generation]))
                end
            end
        end
    end
    return out
end

local function Clear(values)
    for key in pairs(values) do values[key] = nil end
    return values
end
-- A large batch (a multi-object commit's results, a page of identities) finds the targets of
-- one spawn, or the unbound targets of one GUID, through an index built once for the batch,
-- instead of scanning every target for each member. The index is built on first use, so a
-- batch that never needs it costs nothing. Bind and Target keep it current.
local EMPTY = {}
local function guidKey(value) return value and (value[1]..":"..value[2]..":"..value[3]..":"..value[4]) or "" end
local function indexAppend(index, key, target)
    local list = index[key]
    if not list then list = {}; index[key] = list end
    list[#list + 1] = target
end
local function MarkGeneration(out, generation)
    if generation and generation > 0 and generation == math.floor(generation) then out[generation] = true end
end
function Session:MarkSelectionGenerations(out)
    MarkGeneration(out, self.foreground)
    local g = self.globals
    if tonumber(g[K.BRIDGEWORLD]) == self.world then
        local count = tonumber(g[K.MULTICOUNT]) or 0
        if count >= 0 and count <= Session.SelectionCapacity(g) and count == math.floor(count) then
            for index = 1, count do
                local keys = memberKeys[index]
                if tonumber(g[keys.world]) == self.world then
                    MarkGeneration(out, tonumber(g[keys.generation]))
                end
            end
        end
    end
    return out
end

function Session:BeginBatch()
    self.batchDepth = (self.batchDepth or 0) + 1
    if self.batchDepth > 1 then return end
    self.batch = {}
end

function Session:EndBatch()
    self.batchDepth = math.max(0, (self.batchDepth or 0) - 1)
    if self.batchDepth == 0 then self.batch = nil end
end

-- The open batch with its target index (targets by spawn, unbound targets by GUID), or nil.
function Session:BatchIndex()
    local batch = self.batch
    if batch and not batch.bySpawn then
        local bySpawn, unbound = {}, {}
        for _, target in pairs(self.targets) do
            if target.spawn then indexAppend(bySpawn, target.spawn, target)
            elseif target.guid then indexAppend(unbound, guidKey(target.guid), target) end
        end
        batch.bySpawn, batch.unbound = bySpawn, unbound
    end
    return batch
end

-- The selected generations as the open batch first saw them, or nil outside a batch.
function Session:BatchSelected()
    local batch = self.batch
    if batch and not batch.selected then batch.selected = self:MarkSelectionGenerations({}) end
    return batch and batch.selected
end

-- Live operations not yet sent: the gestures a published restore may still cancel. A batch
-- collects them once; outside one the live list is walked.
function Session:UnsentOps()
    local batch = self.batch
    if batch and batch.unsent then return batch.unsent end
    local out, op = {}, self.liveHead
    while op do
        if not op.dispatched and not op.terminal then out[#out + 1] = op end
        op = op.liveNext
    end
    if batch then batch.unsent = out end
    return out
end

-- The spawn an unsent operation acts on, as far as the session knows it yet.
function Session:UnsentSpawn(op)
    local target = self.targets[op.generation]
    return op.spawn or op.expectedSpawn or (target and target.spawn)
end

function Session:IndexUnsent(index, op)
    local key, list = self:UnsentSpawn(op), index.unknown
    if key then
        list = index.bySpawn[key]
        if not list then list = {}; index.bySpawn[key] = list end
    end
    list[#list + 1] = op
end

-- The unsent operations that may act on this spawn. A batch indexes them by spawn once, so
-- restoring every member of a refused selection does not walk every other member for each;
-- an operation whose object is not known yet is listed for every spawn, and callers still
-- compare each one's spawn. Outside a batch this is every unsent operation.
function Session:UnsentOpsOf(spawn)
    local batch = self.batch
    if not batch then return self:UnsentOps() end
    local index = batch.unsentBySpawn
    if not index then
        index = { unknown = {}, bySpawn = {} }
        for _, queued in ipairs(self:UnsentOps()) do self:IndexUnsent(index, queued) end
        batch.unsentBySpawn = index
    end
    local known = spawn and index.bySpawn[spawn]
    if not known then return index.unknown end
    if #index.unknown == 0 then return known end
    local out = {}
    for _, queued in ipairs(known) do out[#out + 1] = queued end
    for _, queued in ipairs(index.unknown) do out[#out + 1] = queued end
    return out
end

-- The native roster is published together; SELSEQ drains only one intent per
-- frame. Admit every exact member now so a large box selection can be identified
-- together, and Delete does not depend on the selection-event queue catching up.
function Session:CaptureMultiSelection()
    local g=self.globals
    if tonumber(g[K.BRIDGEWORLD])~=self.world or tonumber(g[K.MULTIWORLD])~=self.world then return end
    local count=tonumber(g[K.MULTICOUNT]) or 0
    -- A complete capture holds until native publishes another roster or the session
    -- resets. An incomplete one (a member was missing or failed its checks) retries.
    local revision,capture=g[K.MULTIREVISION],self.multiCapture
    if capture and capture.complete and capture.revision==revision and capture.count==count and
        capture.world==self.world and capture.targets==self.targets then return end
    if count<2 or count>Session.SelectionCapacity(g) or count~=math.floor(count) then return end
    capture=capture or {}
    self.multiCapture,capture.complete=capture,false
    -- Every member is checked before any is captured. A large roster republishes after each run of
    -- its members' new incarnations, so the checked values go in flat arrays instead of tables per
    -- member, and a member whose target already names exactly these words passes that target's own
    -- GUID table, which is the same value for Target.
    local generations,words,seen=capture.generations or {},capture.words or {},{}
    capture.generations,capture.words=generations,words
    for index=1,count do
        local keys=memberKeys[index]
        local generation,world=tonumber(g[keys.generation]),tonumber(g[keys.world])
        local w=keys.guid
        local a,b,c,d=tonumber(g[w[1]]),tonumber(g[w[2]]),tonumber(g[w[3]]),tonumber(g[w[4]])
        -- The checks of guid(g,keys.guid): four whole 32-bit words, not all zero.
        if not generation or generation<=0 or generation>=9007199254740992 or generation~=math.floor(generation) or
            seen[generation] or world~=self.world or not (word(a) and word(b) and word(c) and word(d)) or
            (a==0 and b==0 and c==0 and d==0) then return end
        seen[generation]=true
        local at=(index-1)*4
        generations[index],words[at+1],words[at+2],words[at+3],words[at+4]=generation,a,b,c,d
    end
    -- One batch: a member bound from the identity cache then finds its spawn's other targets
    -- through the batch index instead of a pass over every target.
    local complete=true
    self:BeginBatch()
    local ok,failure=pcall(function()
        for index=1,count do
            local generation,at=generations[index],(index-1)*4
            local a,b,c,d=words[at+1],words[at+2],words[at+3],words[at+4]
            local held=self.targets[generation]
            local value=held and held.guid
            if not (value and value[1]==a and value[2]==b and value[3]==c and value[4]==d) then value={a,b,c,d} end
            if not self:Target(generation,self.world,value) then complete=false end
        end
    end)
    self:EndBatch()
    if not ok then error(failure,0) end
    capture.revision,capture.count,capture.world,capture.targets,capture.complete=
        revision,count,self.world,self.targets,complete
end

-- Published events and identities referenced by a released operation are leases.
-- Only obsolete, unpublished selection bindings may be coalesced.
function Session:Prune()
    local g, now = self.globals, self.options.now()
    local revision = tonumber(g[K.MULTIREVISION]) or 0
    local sequence = tonumber(g[K.SEQ]) or 0
    local ack = tonumber(g[K.COMMITACK]) or 0
    if not self.pruneDirty and self.pruneForeground == self.foreground and
        self.pruneRevision == revision and self.pruneSequence == sequence and self.pruneAck == ack and
        now < (self.nextPruneAt or 0) then return end
    -- No part of a pass depends on time. The interval only backs up a missed change flag,
    -- so an idle large selection is not walked every second.
    self.pruneDirty, self.nextPruneAt = false, now + 10
    self.pruneForeground, self.pruneRevision = self.foreground, revision
    self.pruneSequence, self.pruneAck = sequence, ack
    self.pruneNeeded = self.pruneNeeded or {}
    local needed = Clear(self.pruneNeeded)
    needed[self.foreground] = true
    self:MarkSelectionGenerations(needed)
    for generation, target in pairs(self.targets) do
        if target.identityRequest then needed[generation] = true end
    end
    local g = self.globals
    if g[PREFIX.."SEQ"] ~= g[PREFIX.."COMMITACK"] then
        needed[tonumber(g[PREFIX.."COMMITTARGETGEN"]) or 0] = true
    end
    local neededOp = self.liveHead
    while neededOp do
        needed[neededOp.generation] = true
        neededOp = neededOp.liveNext
    end
    -- Compact in one pass; removing entries one at a time is quadratic in a large batch.
    local outbound, kept = self.outbound, 0
    for i = 1, #outbound do
        local event = outbound[i]
        if not (event.kind == "BIND" and not event.sequence and not needed[event.payload.GEN]) then
            kept = kept + 1; outbound[kept] = event
        end
    end
    for i = #outbound, kept + 1, -1 do outbound[i] = nil end
    self.pruneSelected, self.pruneGenerations = self.pruneSelected or {}, self.pruneGenerations or {}
    local refreshSelected = Clear(self.pruneSelected)
    local selectedGenerations = self:MarkSelectionGenerations(Clear(self.pruneGenerations))
    for generation in pairs(selectedGenerations) do
        local target = self.targets[generation]
        if target and target.spawn then refreshSelected[target.spawn] = true end
    end
    local excess = #self.order - 256
    if excess > 0 then
        local order, retained, lost = self.order, 0, nil
        for i = 1, #order do
            local op = self.operations[order[i]]
            if i <= excess and op.terminal and op.resultAcknowledged and
                not (self.refreshes[op.spawn] == op and refreshSelected[op.spawn]) then
                if self.refreshes[op.spawn] == op then self.refreshes[op.spawn] = nil end
                if self.latestTransform[op.generation] == op then
                    self.latestTransform[op.generation] = nil
                    lost = lost or {}; lost[op.generation] = true
                end
                self.restoringOps[op] = nil
                self.operations[op.id] = nil
            else retained = retained + 1; order[retained] = order[i] end
        end
        for i = #order, retained + 1, -1 do order[i] = nil end
        -- A pruned latest transform hands its place to an older one still retained, if any.
        if lost then
            for _, id in ipairs(order) do
                local op = self.operations[id]
                if op.kind == 1 and lost[op.generation] then self.latestTransform[op.generation] = op end
            end
        end
    end
    -- A target that no live edit, selection or identity read needs stays here until there are
    -- 256. Once it is interrupted, or has been out of the foreground for TARGET_RELEASE_SECONDS
    -- behind a newer selection, it is not shown or edited again: it gives up its reads (a saved
    -- group's are whole rosters). Its finished edits and events still keep the target itself.
    local editing = EditMode.ObjectEditing
    if editing and editing.ReleaseTarget then
        for generation, target in pairs(self.targets) do
            if not needed[generation] and (target.interrupted or
                (self.foreground > generation and target.leftForegroundAt and
                 now - target.leftForegroundAt >= TARGET_RELEASE_SECONDS)) then
                editing.ReleaseTarget(target)
            end
        end
    end
    for _, id in ipairs(self.order) do needed[self.operations[id].generation] = true end
    for _, event in ipairs(self.outbound) do
        if event.payload.GEN then needed[event.payload.GEN] = true end
        if event.payload.OWNERGEN then needed[event.payload.OWNERGEN] = true end
    end
    self.pruneOld = self.pruneOld or {}
    local old, total = Clear(self.pruneOld), 0
    for generation in pairs(self.targets) do
        total = total + 1
        if not needed[generation] then old[#old+1] = generation end
    end
    if total > 256 then table.sort(old) end
    for _, generation in ipairs(old) do
        if total <= 256 then break end
        self.targets[generation] = nil
        self.targetsVersion = (self.targetsVersion or 0) + 1
        self.retiredGeneration = math.max(self.retiredGeneration or 0, generation)
        total = total - 1
    end
end

function Session:Bind(target, spawn, currentGuid, canonical)
    if target.context ~= self.context or not spawn or Records.Decimal(spawn) ~= spawn or spawn == "0" then return false end
    if target.spawn and target.spawn ~= spawn then return false end
    local changed = target.spawn ~= spawn or not Records.SameGuid(target.guid, currentGuid or target.guid)
    local batch = self.batch
    -- Readers that cache per-target data (identification, the Inspector) compare this version.
    if changed then self.targetsVersion = (self.targetsVersion or 0) + 1 end
    if not target.spawn then
        if batch and batch.bySpawn then
            -- The target leaves the batch's unbound index for its spawn's list.
            local list = batch.unbound[guidKey(target.guid)]
            if list then for i = #list, 1, -1 do if list[i] == target then table.remove(list, i) end end end
            indexAppend(batch.bySpawn, spawn, target)
        end
    end
    if currentGuid and target.guid and not Records.SameGuid(target.guid, currentGuid) then
        -- Retain a bounded history of retired incarnations for this selection.
        -- A delayed INFO must not send an idle gizmo back to a deleted instance.
        target.retiredGuids = target.retiredGuids or {}
        target.retiredGuids[#target.retiredGuids + 1] = target.guid
        if #target.retiredGuids > 64 then table.remove(target.retiredGuids, 1) end
    end
    target.spawn = spawn
    target.guid = currentGuid or target.guid
    target.resolved = true
    if changed and self.options.identityCache then
        self.options.identityCache.Store(target.guid, spawn, target.context, target.world)
    end
    if target.identification and target.identification.objectService then
        target.identification.closed = true
    elseif target.identification and self.options.completeIdentification then
        self.options.completeIdentification(target.identification)
    end
    if changed then
        -- A record read of the previous incarnation can only answer Missing. The next pass
        -- reads the new GUID at once, without the old one's failures.
        if target.recordRequest then target.recordRequest.closed = true end
        target.recordRequest, target.recordFailures, target.nextRecordAt = nil, nil, nil
    end
    local index = self:BatchIndex()
    if index then
        for _, other in ipairs(index.bySpawn[spawn] or EMPTY) do
            if self.targets[other.generation] == other and (other.proofOperation or 0) > (target.proofOperation or 0) then
                target.proof, target.proofOperation = other.proof, other.proofOperation
            end
        end
    else
        for _, other in pairs(self.targets) do
            if other.spawn == spawn and (other.proofOperation or 0) > (target.proofOperation or 0) then
                target.proof, target.proofOperation = other.proof, other.proofOperation
            end
        end
    end
    if (changed or canonical) and target.guid then
        local payload = canonical or {}
        payload.GEN, payload.WORLD, payload.spawn, payload.guid = target.generation, target.world, spawn, target.guid
        self:SendEvent("BIND", payload)
    end
    if target.generation == self.foreground and self.options.onForeground then self.options.onForeground(target) end
    return true
end

-- External commands and other addons can respawn the selected DB object without
-- owning one of our transactions. Refresh presentation only: this is not command
-- confirmation and must not complete a gesture or create an Undo entry.
local function retiredGuid(target, value)
    for _, retired in ipairs(target and target.retiredGuids or {}) do
        if Records.SameGuid(retired, value) then return true end
    end
    return false
end

function Session:RefreshExternalSelection(record, groupSnapshot)
    local g = self.globals
    local target = self.targets[self.foreground]
    local verifiedGroup=target and target.isGroup and groupSnapshot and groupSnapshot.group==target.spawn and
        groupSnapshot.records and groupSnapshot.records[1]==record
    if not target or target.interrupted or target.rejected or (target.isGroup and not verifiedGroup) or not target.spawn or
        target.world ~= self.world or target.context ~= self.context or
        self.options.context() ~= self.context or
        tonumber(g[PREFIX.."BRIDGEWORLD"]) ~= self.world or
        tonumber(g[PREFIX.."FOREGROUNDGEN"]) ~= target.generation or
        not self.options.canRefreshSelection or not self.options.canRefreshSelection(target) or
        not record or record.cached or record.source ~= "EPSILON_OBJ_INFO" or
        record.context ~= self.context or record.spawn ~= target.spawn or
        not record.receivedAt or record.receivedAt < target.selectedAt or
        self.observations[record.spawn] ~= record or not record.guid or
        Records.SameGuid(record.guid, {0,0,0,0}) or
        not canonicalPosePayload(record) then
        if target and target.externalRecord == record then target.externalRecord = nil end
        return
    end
    if retiredGuid(target, record.guid) then
        if target.externalRecord == record then target.externalRecord = nil end
        return
    end
    if self:HasPending(record.spawn) or self.refreshes[record.spawn] or
        (tonumber(g[PREFIX.."SEQ"]) or 0) ~= (tonumber(g[PREFIX.."COMMITACK"]) or 0) then
        target.externalRecord = nil
        return
    end
    local pending = target.externalPending
    if target.externalRecord == record and pending and
        (pending.ordinal ~= self.operationOrdinal or
            pending.sequence ~= (tonumber(g[PREFIX.."SEQ"]) or 0) or
            not Records.SameGuid(pending.guid, target.guid)) then
        target.externalRecord = nil
        return
    end
    -- A live gesture owns its preview and rollback pose. Keep only the latest
    -- observation until idle; a released edit or a new selection discards it.
    for _, key in ipairs({"DRAGGING", "CARRYACTIVE", "PREVIEWACTIVE", "MULTIBUSY"}) do
        if (tonumber(g[PREFIX..key]) or 0) ~= 0 then
            if target.externalRecord ~= record then
                target.externalRecord = record
                target.externalPending = {ordinal=self.operationOrdinal,
                    sequence=tonumber(g[PREFIX.."SEQ"]) or 0, guid=target.guid}
            end
            return
        end
    end
    target.externalRecord = nil
    if target.externalApplied == record then return end
    if record.entry then target.entry = record.entry end
    -- A rounded legacy record is followed for its incarnation only. The exact read it started
    -- (Session:ReadExact) brings the pose that native edits and their proof start from.
    if record.rounded then
        if self:Bind(target, record.spawn, record.guid) then target.externalApplied = record end
        return
    end
    local payload = canonicalPosePayload(record)
    if not self:Bind(target, record.spawn, record.guid, payload) then return end
    target.externalApplied = record
    -- Later manual edits must baseline from the new server pose, rather than the
    -- last editor-owned transform's proof. Share the same monotonic proof order.
    self.operationOrdinal = self.operationOrdinal + 1
    target.proof, target.proofOperation = record, self.operationOrdinal
    if self.options.onObjectRefresh then
        self.options.onObjectRefresh({spawn=record.spawn, external=true}, record)
    end
end

function Session:Target(generation, world, value, entry)
    local target = self.targets[generation]
    if target then
        if target.world ~= world or target.context ~= self.context then return nil end
        if value and not Records.SameGuid(value, target.originalGuid) and not Records.SameGuid(value, target.guid) then
            -- The runtime moves an identified object onto the copy a server edit put at its pose
            -- before the server names it, and records that copy under the object's spawn. Follow
            -- such an incarnation, never a retired one or one recorded for another spawn.
            local cache = self.options.identityCache
            if not target.spawn or target.isGroup or retiredGuid(target, value) or not cache or
                cache.Lookup(value, target.context, world) ~= target.spawn then return nil end
            self:Bind(target, target.spawn, value)
        end
        if entry then target.entry = entry end
        return target
    end
    if not value or generation <= 0 or generation ~= math.floor(generation) or world ~= self.world then return nil end
    target = { generation = generation, world = world, guid = value, originalGuid = value,
        context = self.context, entry = entry, selectedAt = self.options.now(),
        interrupted = generation <= (self.interruptedGeneration or 0) }
    self.targets[generation] = target
    self.pruneDirty = true
    self.targetsVersion = (self.targetsVersion or 0) + 1
    if self.batch and self.batch.unbound and value then indexAppend(self.batch.unbound, guidKey(value), target) end
    if self.options.identityCache then
        local spawn = self.options.identityCache.Lookup(value, target.context, world)
        if spawn then self:Bind(target, spawn) end
    end
    return target
end

function Session:Resolve(generation, world, status, spawn)
    local target = self.targets[generation]
    if not target or world ~= self.world or target.context ~= self.context then return false end
    -- An older ID-less wire request may finish after exact command discovery has
    -- already bound this lease, or after a released edit replaced its incarnation.
    if target.spawn then return true end
    if status == 0 and spawn and spawn ~= "0" then
        self.identityPendingNotice = nil
        self:Bind(target, spawn)
        self:Dispatch()
    elseif status == 1 then
        target.rejected = true
        self.targetsVersion = (self.targetsVersion or 0) + 1
        for _, id in ipairs(self.order) do
            local op = self.operations[id]
            if op and op.generation == generation and not op.dispatched then self:Finish(op, 2, "rejected") end
        end
        if self.options.onIdentityFailure then self.options.onIdentityFailure(target) end
    else
        target.unconfirmed = true
        if self.options.onIdentityPending then self.options.onIdentityPending(target) end
    end
    return true
end

function Session:StoreProof(op)
    if op.kind == 1 and op.spawn then
        local index = self:BatchIndex()
        if index then
            for _, target in ipairs(index.bySpawn[op.spawn] or EMPTY) do
                if self.targets[target.generation] == target and op.ordinal >= (target.proofOperation or 0) then
                    target.proof, target.proofOperation = op.observed or false, op.ordinal
                end
            end
            return
        end
        for _, target in pairs(self.targets) do
            if target.spawn == op.spawn and op.ordinal >= (target.proofOperation or 0) then
                target.proof, target.proofOperation = op.observed or false, op.ordinal
            end
        end
    end
end

-- Successful Lite commands own completion. Their object messages only refresh
-- the client incarnation, independently of the requested numeric pose.
function Session:RefreshObject(op)
    local record = op.refreshRecord
    if self.refreshes[op.spawn] ~= op or not op.commandConfirmed or op.failureStatus or
        op.context ~= self.context or op.world ~= self.world or not record or not record.guid then return end
    op.observed = record
    self.refreshes[op.spawn] = nil
    local batch = self:BatchIndex()
    if batch then
        -- The same targets as below: this spawn's selected targets and the edit's own.
        local selected = self:BatchSelected()
        for _, target in ipairs(batch.bySpawn[op.spawn] or EMPTY) do
            if self.targets[target.generation] == target and target.spawn == op.spawn and
                (selected[target.generation] or target.generation == op.generation) and
                target.selectedAt <= record.receivedAt then
                self:Bind(target, op.spawn, record.guid)
            end
        end
    else
        local generations = self:SelectionGenerations()
        generations[#generations+1] = op.generation
        for _, generation in ipairs(generations) do
            local target = self.targets[generation]
            if target and target.spawn == op.spawn and target.selectedAt <= record.receivedAt then
                self:Bind(target, op.spawn, record.guid)
            end
        end
    end
    if op.terminal then self:StoreProof(op) end
    if self.options.onObjectRefresh then self.options.onObjectRefresh(op, record) end
end

-- A mutation INFO can reach Lua before its command callback. Refresh the
-- selected incarnation immediately; command success and canonical pose proof
-- still wait for the acknowledged transaction.
function Session:RefreshManualIncarnation(op, record)
    if not op.manual or op.terminal or not op.dispatched or op.commandConfirmed or
        op.failureStatus or op.provisionalRecord == record or not record or record.cached or
        record.source ~= "EPSILON_OBJ_INFO" or record.spawn ~= op.spawn or
        record.context ~= op.context or op.context ~= self.context or op.world ~= self.world or
        not op.mutationStartedAt or record.receivedAt < op.mutationStartedAt or
        not record.guid or not canonicalPosePayload(record) or not Session.Matches(op, record) then return end
    local target = self.targets[op.generation]
    if not target or target.spawn ~= op.spawn or target.selectedAt > record.receivedAt or
        not self:Bind(target, op.spawn, record.guid) then return end
    op.provisionalRecord = record
    if self.options.onObjectRefresh then self.options.onObjectRefresh(op, record) end
end

-- Retain the historical method name for both numeric fields and native gizmos.
-- This is a bounded display lease, never proof that another edit may be sent.
function Session:ManualSelectionHold()
    local now = self.options.now()
    -- Native can briefly publish foreground zero while a replacement is adopted.
    -- A zero without an operation also means a real deselection. Retain only the
    -- foreground that just disappeared, for at most one second.
    if self.foreground == 0 and (not self.foregroundZeroAt or
        now - self.foregroundZeroAt >= 1) then return end
    local generation = self.foreground ~= 0 and self.foreground or self.foregroundZeroGeneration
    if not generation or generation == 0 then return end
    for i = #self.order, 1, -1 do
        local op = self.operations[self.order[i]]
        if op.generation == generation then
            local settling = op.selectionHoldUntil and now < op.selectionHoldUntil
            if op.kind == 1 and not op.duplicate and op.dispatched and (not op.terminal or settling) and
                op.status ~= "unknown" and not op.selectionDropped and
                op.context == self.context and op.world == self.world then
                local target = self.targets[generation]
                if target and not target.rejected and target.spawn == op.spawn then return target, op end
            end
            -- A failed or expired latest edit must not revive an older hold.
            return
        end
    end
end

function Session:Interrupt(reason, cutoff)
    local g=self.globals
    local bounded=cutoff~=nil
    cutoff=cutoff or math.max(self.interruptedGeneration or 0,self.foreground or 0,
        tonumber(g[PREFIX.."SELGEN"]) or 0,tonumber(g[PREFIX.."FOREGROUNDGEN"]) or 0)
    -- The bridge can publish a newer roster before Lua polls its selection queue.
    if not bounded then
        for _,generation in ipairs(self:SelectionGenerations()) do cutoff=math.max(cutoff,generation) end
    end
    if not bounded and g[PREFIX.."SEQ"]~=g[PREFIX.."COMMITACK"] then
        cutoff=math.max(cutoff,tonumber(g[PREFIX.."COMMITTARGETGEN"]) or 0)
    end
    for generation,target in pairs(self.targets) do
        if not bounded then cutoff=math.max(cutoff,generation) end
        if generation<=cutoff then
            target.interrupted=true
            if target.identification and self.options.cancelIdentification then
                self.options.cancelIdentification(target.identification)
                target.identification=nil
            end
            if target.recordRequest then target.recordRequest.closed=true;target.recordRequest=nil end
        end
    end
    self.interruptedGeneration=math.max(self.interruptedGeneration or 0,cutoff)
    self.targetsVersion=(self.targetsVersion or 0)+1
    self:ReleaseManualSelectionHold(cutoff)
    -- Freeze the roster before callbacks can mutate the live operation list. Released Opcodes
    -- edits are not part of it: they go through whatever happens to the selection.
    local operations={}
    self:VisitLive(function(op)
        if op.generation<=cutoff and not self:GoesThrough(op) then operations[#operations+1]=op end
    end)
    -- One batch, so finishing a large selection's edits stays linear.
    self:BeginBatch()
    local ok,failure=pcall(function()
        for _,op in ipairs(operations) do
            local tx=op.transaction
            local cancelled
            if tx and EditMode.InteractionLifecycle then
                cancelled=EditMode.InteractionLifecycle.CancelOperation(tx,reason)
            elseif not tx then
                if op.preparationQuery then op.preparationQuery.cancelled=true end
                cancelled=true
            end
            if cancelled and not op.terminal then
                op.reason=reason
                self:Finish(op,4,"cancelled")
            end
        end
    end)
    self:EndBatch()
    if not ok then error(failure,0) end
end

-- An edit the builder has already let go of reaches the server even when the selection is then
-- cleared or the click mode changes. Every edit names its object, so nothing depends on the
-- selection once it is released; only gestures still held and previews stop. An edit whose
-- object is not identified yet cannot reach the server once its selection is gone, because
-- identification stops with the selection, so it is cancelled.
function Session:GoesThrough(op)
    if not (op.kind >= 1 and op.kind <= 3 and op.context == self.context and op.world == self.world) then return false end
    local target = self.targets[op.generation]
    return op.dispatched or (target ~= nil and target.spawn ~= nil and not target.rejected) or false
end

function Session:ReleaseManualSelectionHold(cutoff)
    for _, id in ipairs(self.order) do
        local op = self.operations[id]
        if op.kind == 1 and (not cutoff or op.generation<=cutoff) then op.selectionDropped = true end
    end
end

local function guidText(value)
    return value and table.concat(value, "/") or "none"
end
local function logEdit(level, message)
    local log = EditMode.OperationLog
    if log and log.Add then pcall(log.Add, level, "Edit", message) end
end

-- The runtime can name another incarnation of an object than the session holds for a moment:
-- it takes the copy a server edit put at a pose before the session reads that copy's GUID, and
-- the session's reads can bind a copy before the runtime adopts it. When the runtime still names
-- the object's spawn, a member of a multi-object edit keeps the session's binding, which the
-- server checks when the edit is sent, rather than being refused: one refused member drops the
-- whole move. A single-object edit naming an incarnation the session cannot follow is refused.
function Session:SameObjectTarget(op)
    local target = self.targets[op.generation]
    if not op.batch or not target or not op.guid or not op.expectedSpawn or target.spawn ~= op.expectedSpawn or
        target.isGroup or op.isGroup or target.rejected or target.world ~= op.world or
        target.context ~= self.context then return nil end
    return target
end

-- The Operation Log says when that happens, once per commit batch, so a session log can tell a
-- runtime that is behind the session from one that is ahead of it.
function Session:LogIdentityMismatch(op, target)
    local key = op.batch or op.id
    if self.mismatchLogged == key then return end
    self.mismatchLogged = key
    logEdit("info", ("edit #%s spawn=%s: the runtime named %s (%s), the editor holds %s; the edit keeps the editor's")
        :format(tostring(op.id), tostring(target.spawn), guidText(op.guid),
            retiredGuid(target, op.guid) and "an earlier copy" or "a copy the editor has not read", guidText(target.guid)))
end

-- An edit refused before it is sent. A member of a multi-object edit takes the batch's message,
-- since the rest of the selection is put back with it (AbandonFailedBatches). The cause goes to
-- the Operation Log once per batch: the notice alone cannot tell a client refusal from a server one.
function Session:Refuse(op, cause, target)
    if op.batch and not op.reason then op.reason = "Not every selected object could be changed, so none were." end
    local key = op.batch or op.id
    if self.refusalLogged ~= key then
        self.refusalLogged = key
        logEdit("warning", ("edit #%s refused before sending: %s (spawn=%s, runtime %s, editor %s)")
            :format(tostring(op.id), cause, tostring(op.expectedSpawn or (target and target.spawn)),
                guidText(op.guid), guidText(target and target.guid)))
    end
    self:Finish(op, 2, "rejected")
end

-- A multi-object edit with a member refused or cancelled before it went out can never be sent,
-- since the server takes a selection whole.
function Session:NoteFailedBatch(id)
    if not self.commitBatches[id] then return end
    self.failedBatches = self.failedBatches or {}
    self.failedBatches[id] = true
end
-- Once every member of such an edit has arrived, the rest are put back and refused together at
-- once, instead of staying shown until the edits ahead of it are saved and only then put back.
function Session:AbandonFailedBatches()
    local failed = self.failedBatches
    self.failedBatches = nil
    for id in pairs(failed) do
        local batch = self.commitBatches[id]
        if batch and (not batch.count or batch.received < batch.count) then
            self.failedBatches = self.failedBatches or {}
            self.failedBatches[id] = true
        elseif batch then
            self:BeginBatch()
            local ok, failure = pcall(function()
                for _, member in pairs(batch.members) do
                    if not member.terminal and not member.dispatched and self.operations[member.id] == member then
                        member.reason = member.reason or "Not every selected object could be changed, so none were."
                        self:RestorePreview(member)
                        self:Finish(member, 2, "rejected")
                    end
                end
            end)
            self:EndBatch()
            if not ok then error(failure, 0) end
        end
    end
end

function Session:Finish(op, status, label)
    if op.terminal or self.operations[op.id] ~= op then return end
    op.terminal = true
    -- A finished edit's restore no longer blocks anything (Admit), so the index lets go of it.
    self.restoringOps[op] = nil
    -- A refused edit plays retail housing's invalid placement sound.
    local sounds = EditMode.HousingSounds
    if sounds then sounds.OnFinish(op, status) end
    local batch=op.batch and self.commitBatches[op.batch]
    if batch then
        batch.live=batch.live-1;batch.failed=batch.failed or status~=1
        if status~=1 and not op.dispatched then self:NoteFailedBatch(op.batch) end
        if batch.live==0 and (batch.received==op.batchCount or batch.failed) then
            -- A failed or timed-out batch is released once its received members finish.
            -- Remember the id briefly, so a member arriving late is refused rather than
            -- opening a new batch that could never complete.
            self.commitBatches[op.batch]=nil
            if batch.failed and batch.received<(op.batchCount or 0) then
                local retired=self.retiredBatches or {order={},ids={}}
                self.retiredBatches=retired
                if not retired.ids[op.batch] then
                    retired.ids[op.batch]=true;retired.order[#retired.order+1]=op.batch
                    if #retired.order>64 then retired.ids[table.remove(retired.order,1)]=nil end
                end
            end
        end
    end
    self:RemoveLive(op)
    self.pruneDirty = true
    if op.kind == 1 and op.dispatched and (op.observed or status == 1) and not op.selectionDropped then
        -- Native may publish foreground zero for one more poll while the
        -- respawned object is adopted. A real new selection cancels this grace.
        op.selectionHoldUntil = self.options.now() + 1
    end
    self:StoreProof(op)
    self:Status(op, label)
    if self.operations[op.id] ~= op then return end
    local opcodeBaseline=op.kind==1 and op.observed and op.observed.opcodePose and
        (status==1 or (status==2 and op.opcodeBaselineRecovered))
    local canonical=(op.failureStatus or opcodeBaseline) and canonicalPosePayload(op.observed)
    if op.manual then
        -- Lua field edits have no native pending operation. Publishing their
        -- negative ID as RESULT could complete an unrelated native gesture.
        op.resultAcknowledged = true
        if opcodeBaseline and canonical then
            local target=self.targets[op.generation]
            if target and not target.interrupted then self:Bind(target,op.spawn,op.observed.guid,canonical) end
        end
    else
        local payload = { OPID = op.id, STATUS = status, WORLD = op.world,
            spawn = op.spawn, guid = self.targets[op.generation] and self.targets[op.generation].guid }
        -- BIND owns incarnation changes. A delayed RESULT must never put an older
        -- GUID back after an independent refresh has already published a new one.
        if op.commandCompletesEdit then payload.guid = nil end
        if canonical then
            payload.BASELINEVALID = 1
            for i = 1, 7 do local field = POSE_FIELDS[i]; payload[field[2]] = op.observed[field[1]] end
        end
        self:SendEvent("RESULT", payload)
    end
    if op.readbackTransaction and not op.readbackTransaction.finished and self.options.cancel and
        not (op.manual and op.observed and op.readbackTransaction.inFlight) then
        -- An already sent readback select still owns the command lane. Let its
        -- actual reply or timeout surface instead of silently quarantining it.
        self.options.cancel(op.readbackTransaction)
    end
end

function Session:TryConfirm(op)
    if op.terminal or not op.commandConfirmed then return end
    if op.kind ~= 1 then return self:Finish(op, 1, "confirmed") end
    -- A group read first selects the leader individually. Do not finish and
    -- cancel its command tail before the selected group has been restored.
    if op.isGroup and op.readbackStartedAt and not op.readbackConfirmed then return end
    local record = self.observations[op.spawn]
    local matches = record and record.receivedAt >= (op.sentAt or 0) and Session.Matches(op, record)
    if op.failureStatus then
        matches = record and op.readbackConfirmed and record.receivedAt >= (op.readbackStartedAt or math.huge) and record.guid
        for _, key in ipairs({"x","y","z","rx","ry","rz","scale"}) do
            local v = record and record[key]
            if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then matches = false end
        end
        if not record or not record.scale or record.scale <= 0 then matches = false end
    end
    local canonical = op.manual and canonicalPosePayload(record)
    if op.manual and not (matches and not record.cached and record.guid and
        record.receivedAt >= (op.mutationStartedAt or op.sentAt or math.huge)) then matches = false end
    if op.manual and op.mutationObservationSerial and
        (not record or (record.sessionObservationSerial or 0) <= op.mutationObservationSerial) then matches = false end
    if op.manual and not canonical then matches = false end
    if matches then
        local target = self.targets[op.generation]
        local bound = target and record.guid and self:Bind(target, op.spawn, record.guid)
        op.observed = record
        if op.manual then
            -- The server record is the new incarnation. Refresh every retained
            -- intent for this spawn, while the selected UI is updated only if
            -- it still points at this exact spawn.
            for _, generation in ipairs(self:SelectionGenerations()) do
                local related = self.targets[generation]
                if related and related ~= target and related.spawn == op.spawn and
                    related.selectedAt <= record.receivedAt then
                    self:Bind(related, op.spawn, record.guid)
                end
            end
            if canonical and bound then
                canonical.GEN, canonical.WORLD = target.generation, target.world
                canonical.spawn, canonical.guid = op.spawn, record.guid
                -- Native rollback needs the server's full pose even when this
                -- edit failed partway or kept the same GUID.
                self:SendEvent("BIND", canonical)
            end
            if self.options.onObjectRefresh then self.options.onObjectRefresh(op, record) end
        end
        self:Finish(op, op.failureStatus or 1, op.failureStatus == 2 and "rejected" or
            op.failureStatus == 4 and "cancelled" or "confirmed")
    end
end

function Session:RestorePreview(op)
    if not op.commandCompletesEdit or op.previewRestorePublished then return end
    op.previewRestorePublished, op.unknownPublished = true, true
    if not op.terminal then self.restoringOps[op] = true end
    if not op.manual then
        self:SendEvent("RESULT", { OPID=op.id, STATUS=3, WORLD=op.world,
            spawn=op.spawn, RESTOREPREVIEW=1 })
    end
    -- Later unsent gestures on this object depend on an unconfirmed baseline.
    -- Retire their previews too, while preserving the in-flight command listener.
    -- Only unsent live operations can qualify; a batch collects them once, by object.
    for _, queued in ipairs(self:UnsentOpsOf(op.spawn)) do
        if queued.ordinal > op.ordinal and not queued.terminal and not queued.dispatched and
            queued.context == op.context and queued.world == op.world and self:UnsentSpawn(queued) == op.spawn then
            self:Finish(queued, 4, "cancelled")
        end
    end
end

-- The result will not be confirmed any more. Finish as cancelled: native drops its
-- pending gesture and restores the preview as for any unapplied edit, and Dispatch
-- sends later edits. The "unknown" status already cleared any unsafe history.
function Session:FinishUnknown(op)
    if op.terminal or self.operations[op.id] ~= op then return end
    self:RestorePreview(op)
    if op.status ~= "unknown" then self:Status(op, "unknown") end
    if op.terminal or self.operations[op.id] ~= op then return end
    op.outcomeUnknown = true
    local now = self.options.now()
    -- One notice per frame covers every member of a batch that ends together.
    if self.unknownNoticeAt ~= now and EditMode.Feedback and EditMode.Feedback.Warning then
        self.unknownNoticeAt = now
        EditMode.Feedback.Warning("The edit could not be confirmed. Check the object in the world before editing it again.")
    end
    self:Finish(op, 4, "cancelled")
end

function Session:CommandStatus(op, transaction, status)
    if op.context ~= self.context or op.world ~= self.world or self.operations[op.id] ~= op or op.terminal then return end
    if EditMode.History then EditMode.History:TransactionStatus(op, transaction, status) end
    if status == "running" then
        if not op.started then op.started=true; op.sentAt=self.options.now() end
        local mutation = transaction and transaction.command and
            (transaction.command:match("^gobject move ") or transaction.command:match("^gobject rotate ") or
                transaction.command:match("^gobject scale "))
        local legacyMutation = transaction and not transaction.command and transaction.step and
            transaction.step >= (op.tool == 1 and 1 or 2)
        if op.manual and (mutation or legacyMutation) and not op.mutationStartedAt then
            op.mutationStartedAt = self.options.now()
            op.mutationObservationSerial = self.observationSerial or 0
        end
        if op.commandCompletesEdit then
            -- Discard selection/intermediate records before the next mutation.
            op.refreshRecord = nil
            op.refreshStartedAt = self.options.now()
        end
    elseif status == "confirmed" then
        op.commandConfirmed = true
        self:MarkReactive(op)
        op.confirmedAt=self.options.now()
        if op.commandCompletesEdit then
            self:Finish(op, 1, "confirmed")
            self:RefreshObject(op)
            return
        end
        self:Status(op, "waiting_observation")
        self:TryConfirm(op)
    elseif status == "unknown" then
        -- An Opcodes edit that has not answered within its first wait is still being polled
        -- for. Keep its pose and the edits behind it until the server says what happened; only
        -- a final unknown (below, FinishUnknown) restores the preview.
        if op.objectService and transaction and not transaction.finished and not transaction.outcomeUnknown and
            not op.commandConfirmed then
            op.slow = true
            return
        end
        self:RestorePreview(op)
        if op.status ~= "unknown" then self:Status(op, "unknown") end
        if not op.unknownPublished then
            op.unknownPublished = true
            if not op.manual then
                self:SendEvent("RESULT", { OPID = op.id, STATUS = 3, WORLD = op.world, spawn = op.spawn })
            end
        end
        -- A finished transport operation reports nothing more, so this is final. A
        -- command-confirmed edit's observation timeout is not; Poll ends it after its readbacks.
        if transaction and (transaction.finished or transaction.outcomeUnknown) and not op.commandConfirmed then
            self:FinishUnknown(op)
        end
    elseif status == "rejected" or status == "cancelled" then
        op.reason = (transaction and transaction.reason) or op.reason
        op.reasonContext = transaction and transaction.reasonContext or op.reasonContext
        if self.refreshes[op.spawn] == op then self.refreshes[op.spawn] = nil end
        self:RestorePreview(op)
        -- ACS chains are serialized, not atomic. A failure after dispatch may leave
        -- a replacement object or a partial pose; read it before retiring recovery.
        if op.kind == 1 and transaction and transaction.sentAt then
            op.failureStatus = status == "rejected" and 2 or 4
            op.commandConfirmed, op.confirmedAt = true, self.options.now()
            self:MarkReactive(op)
            self:Status(op, op.commandCompletesEdit and "recovering" or "waiting_observation")
        else self:Finish(op, status == "rejected" and 2 or 4, status) end
    end
end

-- The server takes one mutation at a time. While one is in flight, the next released transforms
-- of an object wait here and then go out as one edit with the newest pose, so the server catches
-- up on what the builder did instead of replaying every step; each still keeps its own history
-- step and native result. Meanwhile the object is read, so the merged edit is sent the moment the
-- lane frees. Returns false while waiting, else the earlier edits covered and the edit to send.
local function coalescible(op)
    return op.kind == 1 and not op.duplicate and not op.batch and not op.isGroup and not op.manual
end
function Session:Coalesce(op, target)
    if not coalescible(op) then return nil, op end
    local service = EditMode.ObjectService
    if service and service.MutationInFlight and service:MutationInFlight() then
        if EditMode.ObjectEditing.Prefreeze then EditMode.ObjectEditing.Prefreeze(self, target) end
        return false
    end
    local covered, newest, nextOp = {}, op, op.liveNext
    while nextOp and self.operations[nextOp.id] == nextOp and not nextOp.terminal and not nextOp.dispatched and
        nextOp.generation == op.generation and nextOp.context == op.context and nextOp.world == op.world and
        coalescible(nextOp) and (not nextOp.expectedSpawn or nextOp.expectedSpawn == target.spawn) do
        covered[#covered + 1], newest = newest, nextOp
        nextOp = nextOp.liveNext
    end
    if newest == op then return nil, op end
    return covered, newest
end

function Session:Dispatch()
    if self.failedBatches then self:AbandonFailedBatches() end
    if self.stagingManual or not self.liveHead then return end
    self:VisitLive(function(op)
        if op and op.dispatched and not op.terminal then return false end
        if op and not op.terminal and not op.dispatched then
            local target = self.targets[op.generation]
            if target and target.interrupted and not self:GoesThrough(op) then self:Finish(op,4,"cancelled")
            elseif not target or target.rejected then
                self:Refuse(op, target and "the server could not identify its object" or "its object is not one the editor holds", target)
            elseif not target.spawn then return false
            elseif op.expectedSpawn and op.expectedSpawn ~= target.spawn then self:Refuse(op, "its object is another spawn", target)
            else
                op.spawn = target.spawn
                op.sentAt = self.options.now()
                if target.isGroup ~= nil and (op.isGroup == true) ~= (target.isGroup == true) then
                    self:Refuse(op, target.isGroup and "its object is now a group" or "its object is no longer a group", target)
                    return false
                end
                local covered, newest = self:Coalesce(op, target)
                if covered == false then return false end
                if newest ~= op then newest.spawn, newest.sentAt = target.spawn, op.sentAt end
                EditMode.ObjectEditing.Dispatch(self,newest,target,covered)
                return false
            end
        end
    end)
end

local POSE_KEYS={"x","y","z","rx","ry","rz","scale"}
-- A copy of record with the pose of source, in its raw fields as well.
local function withPose(record, source)
    local copy={}; for key,value in pairs(record) do copy[key]=value end
    for _,key in ipairs(POSE_KEYS) do copy[key]=source[key] end
    if record.raw then
        copy.raw={}; for key,value in pairs(record.raw) do copy.raw[key]=value end
        for index,key in pairs({[5]="x",[6]="y",[7]="z",[9]="rx",[10]="ry",[11]="rz",[18]="scale"}) do
            copy.raw[index]=tostring(copy[key])
        end
        copy.raw[8]=tostring(math.rad(copy.rz))
    end
    return copy
end
-- Legacy object messages print six significant digits. Keep an opcode pose when
-- the same incarnation reports those exact rounded values, while retaining fresh
-- appearance, permissions and other metadata. A real pose or GUID change stays visible.
local function preserveOpcodePose(record, previous)
    if not previous or not previous.opcodePose or record.opcodePose or record.cached or
        not Records.SameGuid(record.guid,previous.guid) or
        (record.source~="EPSILON_OBJ_INFO" and record.source~="EPSILON_OBJ_SEL") then return record end
    for _,key in ipairs(POSE_KEYS) do
        local exact,reported=previous[key],record[key]
        if type(exact)~="number" or type(reported)~="number" or
            (reported~=exact and reported~=tonumber(("%.6g"):format(exact))) then return record end
    end
    local retained=withPose(record,previous)
    retained.opcodePose,retained.rounded=true,nil
    return retained
end
-- Legacy text rounds the pose to six significant digits, so its record is never an edit baseline
-- (Records.Parse). Each selected target of that object reads it again: the foreground through
-- its inspection (ObjectEditing.Tick), a multi-selection member through the identification
-- pass, without the failures of a read that did bring a record, as after a new incarnation.
function Session:ReadExact(spawn)
    local index = self:BatchIndex()
    for _, target in pairs(index and (index.bySpawn[spawn] or EMPTY) or self.targets) do
        if target.spawn == spawn and not target.isGroup then
            target.serviceSnapshot, target.inspection = nil, nil
            if target.recordRequest then target.recordRequest.closed = true end
            target.recordRequest, target.recordFailures, target.nextRecordAt = nil, nil, nil
        end
    end
    self.identifySettled, self.identifySleep = nil, nil
end
-- The record cache keeps 256 records beyond the selection's size, and at least
-- OBSERVATION_FLOOR, so a large selection keeps the record of each member it has read
-- (appearance edits and set baselines use them) and a smaller one does not drop them.
local function observationKeep(self)
    local selected = tonumber(self.globals[K.MULTICOUNT]) or 0
    if selected ~= selected or selected < 0 then selected = 0 end
    return math.max(OBSERVATION_FLOOR, 256 + math.min(math.floor(selected), 4294967295))
end
-- Each spawn's place in the queue. A queue replaced from outside starts with none: its entries
-- count as live.
local function observationQueue(self)
    local order = self.observationOrder
    if self.observationAtOrder ~= order then
        self.observationAt, self.observationStale, self.observationAtOrder = {}, 0, order
    end
    return order, self.observationAt
end
-- Queued entries past the head, less those a later observation of the same spawn left behind.
local function observationLive(self)
    return #self.observationOrder - (self.observationHead or 1) + 1 - (self.observationStale or 0)
end
-- How many more records the cache takes before it retires the oldest.
function Session:ObservationRoom()
    observationQueue(self)
    return math.max(0, observationKeep(self) - observationLive(self))
end
function Session:Observe(record)
    if record.context ~= self.context then return end
    local selected = self.targets[self.foreground]
    if selected and selected.spawn == record.spawn and retiredGuid(selected, record.guid) then
        -- Keep the current canonical observation as well as the native binding.
        -- Numeric fields read this cache independently.
        if selected.externalRecord and retiredGuid(selected, selected.externalRecord.guid) then
            selected.externalRecord = nil
        end
        return
    end
    local previous = self.observations[record.spawn]
    -- Lite may reparse OPLastSelectedObjectData with a fresh timestamp after a
    -- foreground change. That cache cannot replace a newer trusted packet.
    if record.cached and previous and not previous.cached then return end
    if previous and (record.receivedAt or 0) < (previous.receivedAt or 0) then return end
    record=preserveOpcodePose(record,previous)
    self.observationSerial = (self.observationSerial or 0) + 1
    record.sessionObservationSerial = self.observationSerial
    -- A record observed again moves to the back of the queue; its old entry stays behind, stale.
    local order, at = observationQueue(self)
    local spawn = record.spawn
    local position = at[spawn]
    if position and position ~= #order or not position and not self.observations[spawn] then
        if position then self.observationStale = self.observationStale + 1 end
        order[#order+1] = spawn; at[spawn] = #order
    end
    self.observations[spawn] = record
    -- Retire the oldest past observationKeep by advancing a head, skipping stale entries, and
    -- drop the retired prefix once it is most of the queue, rather than shifting the whole queue
    -- for every new record. The foreground's record is never retired: it goes to the back.
    local keep = observationKeep(self)
    local head, stale, kept = self.observationHead or 1, self.observationStale, selected and selected.spawn
    while #order - head + 1 - stale > keep do
        local oldest = order[head]
        if at[oldest] and at[oldest] ~= head then stale = math.max(0, stale - 1)
        elseif oldest == kept then order[#order+1] = oldest; at[oldest] = #order
        else self.observations[oldest] = nil; at[oldest] = nil end
        head = head + 1
    end
    if head > 256 and head > #order / 2 or stale > 256 and stale * 2 > #order - head + 1 then
        local queue, positions = {}, {}
        for i = head, #order do
            local queued = order[i]
            local place = at[queued]
            if not place or place == i then
                queue[#queue+1] = queued
                if place then positions[queued] = #queue end
            end
        end
        self.observationOrder, self.observationAt, self.observationAtOrder = queue, positions, queue
        head, stale = 1, 0
    end
    self.observationHead, self.observationStale = head, stale
    if record.rounded then self:ReadExact(record.spawn) end
    self:ApplyObservation(record)
end

-- What an observation completes: a waiting refresh, unbound targets of its GUID, live edits of
-- its spawn and an external change to the foreground selection.
function Session:ApplyObservation(record)
    local refresh = self.refreshes[record.spawn]
    -- Only a record of the foreground's spawn, or of its GUID while it is still unbound (it may
    -- bind below), can refresh the foreground selection.
    local foreground = self.targets[self.foreground]
    local selected = foreground and (foreground.spawn == record.spawn or
        (not foreground.spawn and Records.SameGuid(foreground.guid, record.guid)))
    local owned = selected and (refresh or self:HasPending(record.spawn))
    if refresh and not record.cached and record.guid and
        record.receivedAt >= refresh.refreshStartedAt then
        refresh.refreshRecord = record
        self:RefreshObject(refresh)
    end
    local batch = self:BatchIndex()
    if batch then
        -- Only unbound targets of this exact GUID can bind to it.
        local list = batch.unbound[guidKey(record.guid)]
        if list then
            for i = #list, 1, -1 do
                local target = list[i]
                if target and not target.spawn then self:BindRecord(target, record) end
            end
        end
    else
        for _, target in pairs(self.targets) do
            if not target.spawn then self:BindRecord(target, record) end
        end
    end
    if (self.reactiveCount or 0) > 0 then
        self:VisitLive(function(op)
            if op and op.spawn == record.spawn then
                self:RefreshManualIncarnation(op, record)
                if self.operations[op.id] == op then self:TryConfirm(op) end
            end
        end)
    end
    if selected and not owned then self:RefreshExternalSelection(record) end
end

-- A partial record: the identity and pose an edit computed for a member the session held no
-- service record of, without display data. It completes what an observation completes, and a
-- record held of the same incarnation takes its pose (a member moved in place keeps its GUID).
-- It never becomes a record that displays read.
function Session:ObserveIdentity(record)
    if record.context ~= self.context or not record.guid then return end
    local selected = self.targets[self.foreground]
    if selected and selected.spawn == record.spawn and retiredGuid(selected, record.guid) then return end
    local previous = self.observations[record.spawn]
    if previous and previous.spawn == record.spawn and previous.context == record.context and
        Records.SameGuid(previous.guid, record.guid) and (record.receivedAt or 0) >= (previous.receivedAt or 0) then
        local current = withPose(previous, record)
        current.receivedAt, current.opcodePose, current.rounded = record.receivedAt, record.opcodePose, record.rounded
        self.observationSerial = (self.observationSerial or 0) + 1
        current.sessionObservationSerial = self.observationSerial
        self.observations[record.spawn] = current
    end
    self:ApplyObservation(record)
end

function Session:BindRecord(target, record)
    if self.targets[target.generation] ~= target or target.world ~= self.world or target.rejected or
        record.context ~= self.context or target.context ~= self.context or
        (record.receivedAt or 0) < target.selectedAt or not Records.SameGuid(target.guid, record.guid) then return false end
    local bound = self:Bind(target, record.spawn, record.guid)
    if bound then self:Dispatch() end
    return bound
end

-- Whether the session holds a service record of this target's exact incarnation.
function Session:HasRecord(target)
    local record = target.spawn and self.observations[target.spawn]
    return record and not record.cached and not record.rounded and record.source == "EPSILON_OBJ_INFO" and
        record.context == self.context and Records.SameGuid(record.guid, target.guid) or false
end

-- Busy and a full request queue pause the whole identification queue, from a quarter second
-- doubling to two seconds while held reads keep meeting them, like the service's own Busy retry.
-- Once the pause ends the pass sends one held read again, and the next only after that one's
-- answer, so reads the server keeps refusing cannot drain the budget between them. Until every
-- held read has its answer, no other read starts except one a live edit waits for.
function Session:HoldIdentification(batch, resume)
    local now = self.options.now()
    local pause = self.identifyPause
    if not pause then pause = { delay = .25, held = {}, recovering = {} }; self.identifyPause = pause end
    if not pause.untilAt or now >= pause.untilAt then
        pause.untilAt, pause.delay = now + pause.delay, math.min(2, pause.delay * 2)
    end
    -- Nothing can start before the pause ends, so a sleeping pass sleeps through it.
    local sleep = self.identifySleep
    if sleep and sleep.wakeAt < pause.untilAt then sleep.wakeAt = pause.untilAt end
    -- The read just sent again stays first; it is the one split when it stays Busy.
    local entry = { batch = batch, resume = resume }
    if pause.retrying == batch then pause.retrying = nil; table.insert(pause.held, 1, entry)
    else pause.held[#pause.held + 1] = entry end
    pause.recovering[batch] = true
end

-- A held read was answered, or nothing of it is left to ask. The next pause starts from a quarter
-- second again, and a sleeping pass looks again.
function Session:ReleaseIdentification(batch)
    local pause = self.identifyPause
    if not (pause and pause.recovering[batch]) then return end
    pause.recovering[batch] = nil
    if pause.retrying == batch then pause.retrying = nil end
    if not pause.held[1] then pause.delay = .25 end
    self.identifyReplies = (self.identifyReplies or 0) + 1
end

function Session:IdentifyPending()
    -- Identification waits for the object service. Hosts without one supply options.identify.
    if EditMode.ObjectService and not EditMode.ObjectService.ready then return end
    local service=EditMode.ObjectEditing and EditMode.ObjectEditing.Ready()
    local identify=service and EditMode.ObjectEditing.Identify or self.options.identify
    if not identify then return end
    local batch=service and EditMode.ObjectEditing.IdentifyBatch
    local mode = service and 1 or 0
    local now = self.options.now()
    local pending = 0
    local requests = service and EditMode.ObjectService.pending
    if requests then for _ in pairs(requests) do pending = pending + 1 end end
    -- Once a pause ends the first held read is sent again, whether or not the pass itself sleeps;
    -- the next waits for its answer.
    local pause = self.identifyPause
    if pause and pause.held[1] and not pause.retrying and now >= pause.untilAt and pending < IDENTIFY_SLOTS then
        local entry = table.remove(pause.held, 1)
        pause.retrying = entry.batch
        entry.resume()
    end
    -- Without targets there is nothing to identify or cancel; only the mode is recorded.
    if not next(self.targets) then self.identificationMode = mode; return end
    -- A settled selection needs no pass every frame. Repeat it only after the roster, a target,
    -- an admitted edit or the mode changes; a pass that leaves a needed target unbound, or a
    -- multi-selection member without its record, never settles.
    local g = self.globals
    local settled = self.identifySettled
    if settled and settled.ordinal == self.operationOrdinal and settled.targets == self.targets and settled.version == self.targetsVersion and
        settled.revision == g[K.MULTIREVISION] and settled.count == g[K.MULTICOUNT] and
        settled.world == g[K.BRIDGEWORLD] and settled.foreground == self.foreground and settled.mode == mode then return end
    self.identifySettled = nil
    -- A pass that could send nothing, because every member it waits for is already being read or
    -- backing off, sleeps until the earliest retry, an answer, a change of the settle key or of
    -- the live edits, or a second at most. Waking repeats the same pass, so nothing is lost. A pass
    -- that waited for a request slot also wakes when the service's pending requests change.
    pending = 0
    if requests then for _ in pairs(requests) do pending = pending + 1 end end
    local sleep = self.identifySleep
    if sleep and sleep.ordinal == self.operationOrdinal and sleep.targets == self.targets and sleep.version == self.targetsVersion and
        sleep.revision == g[K.MULTIREVISION] and sleep.count == g[K.MULTICOUNT] and
        sleep.world == g[K.BRIDGEWORLD] and sleep.foreground == self.foreground and sleep.mode == mode and
        sleep.live == self.liveCount and sleep.replies == (self.identifyReplies or 0) and
        (not sleep.slots or sleep.slots == pending) and now < sleep.wakeAt then return end
    self.identifySleep = nil
    -- Only batched service reads report their answers (identifyReplies), so only they sleep.
    local sleepy = service and batch and true or false
    local blocked, wakeAt = false, now + IDENTIFY_SLEEP_LIMIT
    -- Batched reads start only when the server can take them: none while the queue is paused, none
    -- while the request slots left are kept for edits, and, while a held read waits for its answer
    -- or a session edit is live or queued, only an identification that a live edit waits for.
    pause = self.identifyPause
    local paused = sleepy and pause and pause.untilAt and now < pause.untilAt or false
    local open = not paused and (not sleepy or pending < IDENTIFY_SLOTS)
    local background = not sleepy or (self.liveCount == 0 and not (pause and next(pause.recovering)))
    local urgent = not background and {} or nil
    local unbound = false
    local jobs={}
    local batchLimit=math.min(256,service and EditMode.ObjectService and
        EditMode.ObjectService.capabilities and EditMode.ObjectService.capabilities.maxTargets or 256)
    -- Lease scratch storage for this call. Nested callbacks get independent storage.
    local needed = Clear(self.identifyNeeded or {})
    self.identifyNeeded = nil
    local epoch = self.liveEpoch
    -- HELLO chooses the service or command path. Saved resolver settings cannot
    -- leave a selection waiting for the retired standalone resolver.
    local members
    if mode == 0 or service then
        local selected=self.targets[self.foreground]
        if selected and not selected.interrupted then needed[self.foreground] = true end
        self:MarkSelectionGenerations(needed)
        -- The members of a multi-selection also need their service records (the Inspector, its
        -- actions and appearance edits read them); those the session does not hold are read once.
        if service and batch and (tonumber(g[K.MULTICOUNT]) or 0) >= 2 then
            members = {}
            for generation in pairs(needed) do members[generation] = true end
        end
    end
    local neededOp = self.liveHead
    while neededOp do
        needed[neededOp.generation] = true
        if urgent then urgent[neededOp.generation] = true end
        neededOp = neededOp.liveNext
    end
    for generation, target in pairs(self.targets) do
        if target.identityRequest then needed[generation] = true end
        if mode ~= 0 and not needed[generation] and target.identification and
            not target.identification.closed and self.options.cancelIdentification then
            self.options.cancelIdentification(target.identification)
            target.identification, target.nextIdentifyAt = nil, nil
        end
    end
    for generation in pairs(needed) do
        if self.liveEpoch ~= epoch then break end
        local target = self.targets[generation]
        if target and not target.spawn and not target.rejected and self.options.identityCache then
            local spawn = self.options.identityCache.Lookup(target.guid, target.context, target.world)
            if spawn then self:Bind(target, spawn) end
        end
        local waiting = target and not target.spawn and not target.rejected
        if target and target.spawn and members and members[generation] and not target.rejected and
            not target.interrupted and (target.recordFailures or 0) < 5 and not self:HasRecord(target) then
            local reading = target.recordRequest
            if reading and reading.closed then
                -- A read that brought no record (busy, lost, or the object changed) backs off;
                -- after five the member stays without one rather than keeping the pass awake.
                target.recordFailures, target.recordRequest = (target.recordFailures or 0) + 1, nil
                target.nextRecordAt = self.options.now() + math.min(30, 2 ^ (target.recordFailures - 1))
            end
            if (target.recordFailures or 0) < 5 then unbound = true end
            -- No edit waits for a record read, so it also waits while an edit is live.
            if (target.recordFailures or 0) < 5 and not target.recordRequest and #jobs < batchLimit and
                open and background and self.options.now() >= (target.nextRecordAt or 0) then
                local request = {objectService=true}
                target.recordRequest = request
                jobs[#jobs+1] = {target=target, request=request, callback=function() return true end}
            end
            -- In flight (its answer wakes the pass), backing off until nextRecordAt, or waiting for
            -- the queue (a change of it wakes the pass).
            if (target.recordFailures or 0) < 5 and not target.recordRequest and
                ((open and background) or now < (target.nextRecordAt or 0)) then
                wakeAt = math.min(wakeAt, target.nextRecordAt or 0)
            end
        end
        if target and not target.spawn and not target.rejected and (target.entry or (batch and target.guid)) and
            not (target.identityRequest and target.identityRequest.objectService) and
            (mode == 0 or service or target.unconfirmed) then
            if mode ~= self.identificationMode and target.identification and target.identification.closed then
                target.identification = nil
                target.nextIdentifyAt = nil
            end
            local failed = target.identification
            if failed and failed.closed and failed.retry then
                -- The lookup got no answer (full queue, lost reply or busy server). Ask again,
                -- doubling the delay per failure up to 30 seconds.
                target.identifyFailures = (target.identifyFailures or 0) + 1
                target.identification = nil
                target.nextIdentifyAt = self.options.now() + math.min(30, 2 ^ (target.identifyFailures - 1))
            end
            if not target.identification and self.options.now() >= (target.nextIdentifyAt or 0) then
                -- Capacity rejection is retryable; a completed request is retained
                -- until another selection or an explicit method change.
                if not batch then
                    target.nextIdentifyAt = self.options.now() + 1
                    target.identification = identify(target, function(record) return self:BindRecord(target, record) end)
                elseif #jobs<batchLimit and open and (background or urgent[generation]) then
                    target.nextIdentifyAt=self.options.now()+1
                    local request={objectService=true}
                    target.identification=request
                    jobs[#jobs+1]={target=target,request=request,
                        callback=function(record) return self:BindRecord(target,record) end}
                end
            end
        end
        if waiting then
            local request = target.identification
            local owned = sleepy and (target.entry or target.guid) and
                not (target.identityRequest and target.identityRequest.objectService)
            if owned and request and request.closed and not request.retry then
                -- A final answer (Missing, Forbidden): this target is not asked about again
                -- until another selection or a method change, so it settles the pass.
            else
                unbound = true
                if not owned then blocked = true
                elseif request and not request.closed then
                    -- In flight; its answer wakes the pass.
                elseif not request and self.options.now() < (target.nextIdentifyAt or 0) then
                    wakeAt = math.min(wakeAt, target.nextIdentifyAt)
                elseif not request and not (open and (background or urgent[generation])) then
                    -- Waiting for the queue: its pause, a request slot, a held read or the live edits.
                else blocked = true end
            end
        end
    end
    if #jobs>0 then
        if self.liveEpoch==epoch then
            -- Name reads that fetch the record of a member already bound but no longer cached, so
            -- a session log shows why a selection is read again. Identity reads are not logged.
            local log = EditMode.OperationLog
            if log and log.Add then
                local records = 0
                for _,job in ipairs(jobs) do if job.target.spawn then records = records + 1 end end
                if records > 0 then
                    pcall(log.Add, "info", "Identify", ("members=%d identities=%d records=%d"):format(#jobs, #jobs - records, records))
                end
            end
            batch(jobs,self)
        else for _,job in ipairs(jobs) do job.request.closed=true end end
    end
    if self.liveEpoch == epoch then self.identificationMode = mode end
    if self.liveEpoch == epoch and not unbound and #jobs == 0 then
        self.identifySettled = { ordinal = self.operationOrdinal, targets = self.targets, version = self.targetsVersion, revision = g[K.MULTIREVISION],
            count = g[K.MULTICOUNT], world = g[K.BRIDGEWORLD], foreground = self.foreground, mode = mode }
    elseif self.liveEpoch == epoch and sleepy and not blocked and #jobs == 0 then
        -- Nothing can start before a pause ends, so the pass sleeps through it.
        if paused then wakeAt = pause.untilAt end
        self.identifySleep = { ordinal = self.operationOrdinal, targets = self.targets, version = self.targetsVersion, revision = g[K.MULTIREVISION],
            count = g[K.MULTICOUNT], world = g[K.BRIDGEWORLD], foreground = self.foreground, mode = mode,
            live = self.liveCount, replies = self.identifyReplies or 0, wakeAt = wakeAt,
            slots = not paused and pending >= IDENTIFY_SLOTS and pending or nil }
    end
    if not self.identifyNeeded then self.identifyNeeded = Clear(needed) end
end

function Session:Admit(op)
    if type(op.id) ~= "number" or op.id == 0 or op.id ~= math.floor(op.id) or
        (op.manual and op.id > 0) or (not op.manual and op.id < 0) then return false, "invalid_id" end
    if self.operations[op.id] then return true end
    if self.liveCount >= self.maximum then return false, "queue_full" end
    local target = self:Target(op.generation, op.world, op.guid)
    local namedOtherwise = false
    if not target then
        target = self:SameObjectTarget(op)
        namedOtherwise = target ~= nil
    end
    self.operationOrdinal = self.operationOrdinal + 1
    op.ordinal = self.operationOrdinal
    op.admittedAt = op.admittedAt or self.options.now()
    self.operations[op.id] = op
    -- A Grab drop or stamp plays retail housing's place sound.
    local sounds = EditMode.HousingSounds
    if sounds then sounds.OnCommit(op) end
    local retiredBatch=op.batch and self.retiredBatches and self.retiredBatches.ids[op.batch]
    if op.batch and not retiredBatch then
        local batch=self.commitBatches[op.batch]
        if not batch then batch={members={},received=0,live=0,count=op.batchCount};self.commitBatches[op.batch]=batch end
        local index=(op.batchIndex or 0)+1
        if batch.members[index] then batch.failed=true;self:NoteFailedBatch(op.batch)
        else batch.received=batch.received+1;batch.live=batch.live+1 end
        batch.members[index]=op
    end
    self.order[#self.order+1] = op.id
    -- The newest transform of each target, so readers do not walk every operation for it.
    if op.kind == 1 then self.latestTransform[op.generation] = op end
    self:AddLive(op)
    local open = self.batch
    if open and open.unsent then open.unsent[#open.unsent + 1] = op end
    if open and open.unsentBySpawn then self:IndexUnsent(open.unsentBySpawn, op) end
    self.pruneDirty = true
    if namedOtherwise then self:LogIdentityMismatch(op, target) end
    if retiredBatch then
        op.reason = "Not every selected object could be changed, so none were."
        self:Finish(op, 2, "rejected")
        return true
    end
    if op.generation <= (self.interruptedGeneration or 0) or (target and target.interrupted) then
        op.selectionDropped=true
        if not self:GoesThrough(op) then
            self:Finish(op,4,"cancelled")
            return true
        end
    end
    if EditMode.History and EditMode.History.pending then
        op.reason = "Wait for undo or redo to finish before making another edit."
        self:Finish(op, 4, "cancelled")
        return true
    end
    if not target or (op.expectedSpawn and not self:Bind(target, op.expectedSpawn)) then
        self:Refuse(op, target and "its object is another spawn" or "its object is not one the editor holds", target)
        return true
    end
    local valid = op.kind == 1 or op.kind == 2 or op.kind == 3
    if op.kind == 1 and (op.tool < 1 or op.tool > 5 or op.tool ~= math.floor(op.tool)) then valid = false end
    if op.kind ~= 3 then
        for _, key in ipairs({"x","y","z","rx","ry","rz","scale"}) do
            local value = op.pose and op.pose[key]
            if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then valid = false end
        end
        if valid and op.pose.scale <= 0 then valid = false end
    end
    if not valid then self:Refuse(op, "its pose is not valid", target); return true end
    local changesScale = op.kind == 2 or (op.kind == 1 and (op.tool == 3 or op.tool == 4))
    if changesScale and op.pose.scale > 50 then
        op.reason = Session.ScaleLimitReason(op.isGroup)
        self:Finish(op, 2, "rejected")
        return true
    end
    -- Capture the host mode when the gesture is admitted, even if the UI closes
    -- or switches modes while its command is still in flight.
    op.commandCompletesEdit = not op.manual and op.kind == 1 and not op.isGroup and
        self.options.commandCompletesEdit and self.options.commandCompletesEdit() == true or false
    if op.commandCompletesEdit and target.spawn then
        -- Only edits with a published restore can block this one; check those, not every
        -- operation, so admitting a large batch stays linear.
        for previous in pairs(self.restoringOps) do
            if previous.terminal or self.operations[previous.id] ~= previous then self.restoringOps[previous] = nil
            elseif previous ~= op and previous.spawn == target.spawn then
                op.rejectedWhileRecovering = true
                self:Finish(op, 4, "cancelled")
                return true
            end
        end
    end
    if op.manual then
        -- A rounded legacy record is no baseline; the edit reads the object first instead.
        local baseline=target.proof or self.observations[target.spawn]
        op.baseline=baseline and not baseline.rounded and baseline or nil
    end
    self:Status(op, target.spawn and "ready" or "waiting_identity")
    self:Dispatch()
    return true
end

-- Numeric fields are Lua-owned edits. Keep them in the same serialized session
-- lane as native gestures, but use negative IDs so they cannot collide with the
-- native commit sequence. A matching server record proves the new pose and GUID.
function Session:AdmitManualTransform(target, tool, pose)
    if not target or target.interrupted or self.targets[target.generation] ~= target or
        (self.foreground ~= target.generation and not (self.manualBatch and self.manualBatch.targets[target])) or target.context ~= self.context or
        target.world ~= self.world or not target.spawn or
        Records.Decimal(target.spawn) ~= target.spawn or not target.guid then
        return nil, "Selected object changed."
    end
    -- A native Lite command can be acknowledged before its replacement object
    -- record arrives. Wait briefly for that record so the fields keep a fresh
    -- base, then release the UI action if the server never sends one.
    local refresh = self.refreshes[target.spawn]
    if refresh then
        local started = refresh.confirmedAt or refresh.refreshStartedAt
        if started and self.options.now() - started < 3 then return "pending" end
        local reason = "Your last change is still updating. Select the object again and retry."
        if EditMode.Feedback and EditMode.Feedback.Warning then EditMode.Feedback.Warning(reason) end
        return nil, reason, true
    end
    -- 4: a typed scale about the pivot, which moves the position with the scale (LiteControls).
    if tool ~= 1 and tool ~= 2 and tool ~= 3 and tool ~= 4 then return nil, "That change couldn't be sent. Try again." end
    if type(pose) ~= "table" then return nil, "Invalid transform." end
    local copy = {}
    for _, key in ipairs({"x","y","z","rx","ry","rz","scale"}) do
        local value = pose[key]
        if type(value) ~= "number" or value ~= value or math.abs(value) > 1000000 then
            return nil, "Invalid transform."
        end
        copy[key] = value
    end
    if copy.scale <= .0001 then return nil, "Scale must be above 0 and at most 50." end
    if copy.scale > 50 then return nil, Session.ScaleLimitReason(false) end
    self.manualSequence = self.manualSequence - 1
    local op = { id=self.manualSequence, manual=true, generation=target.generation,
        world=target.world, guid=target.guid, context=target.context,
        kind=1, tool=tool, isGroup=target.isGroup==true, expectedSpawn=target.spawn, pose=copy }
    if self.manualBatch then
        op.batch,op.batchIndex,op.batchCount=self.manualBatch.id,self.manualBatch.index,self.manualBatch.count
    end
    local accepted, reason = self:Admit(op)
    if not accepted or (op.terminal and op.status ~= "confirmed") then
        return nil, reason or op.reason or "That change couldn't be sent. Try again."
    end
    return op
end

-- Admit the whole typed roster before dispatching anything; ObjectEditing.Dispatch coalesces
-- the batch.
function Session:AdmitManualTransforms(edits, tool)
    if #edits<2 or #edits>Session.SelectionCapacity(self.globals) or self.manualBatch or self.liveCount+#edits>self.maximum
        or (EditMode.History and EditMode.History.pending) then return nil,"Wait for the current edit to finish." end
    local targets={}
    for _,edit in ipairs(edits) do
        local t,p=edit.target,edit.pose
        if not t or targets[t] or t.isGroup or t.rejected or self.targets[t.generation]~=t
            or t.context~=self.context or t.world~=self.world or not t.spawn or not t.guid
            or self:HasPending(t.spawn) or self.refreshes[t.spawn] then return nil,"The selection is still loading. Try again in a moment." end
        for _,key in ipairs({"x","y","z","rx","ry","rz","scale"}) do
            local v=p and p[key]
            if type(v)~="number" or v~=v or math.abs(v)>1000000 then return nil,"Invalid transform." end
        end
        if p.scale<=.0001 or p.scale>50 then return nil,Session.ScaleLimitReason(false) end
        targets[t]=true
    end
    self.manualBatch={id=self.manualSequence-1,count=#edits,targets=targets}
    self.stagingManual=true
    local operations,reason={}
    for i,edit in ipairs(edits) do
        self.manualBatch.index=i-1
        local op,why=self:AdmitManualTransform(edit.target,tool,edit.pose)
        if type(op)~="table" then reason=why or "The selection changed.";break end
        operations[#operations+1]=op
    end
    self.manualBatch=nil;self.stagingManual=nil
    if reason then
        for _,op in ipairs(operations) do if not op.terminal then self:Finish(op,4,"cancelled") end end
        return nil,reason
    end
    self:Dispatch()
    return operations
end

function Session:Reset(context, world)
    local previous = self.operations
    local oldTargets = self.targets
    self.targets, self.operations, self.order, self.observations, self.observationOrder = {}, {}, {}, {}, {}
    self.observationHead, self.batch, self.batchDepth, self.identifySettled, self.identifySleep = 1, nil, 0, nil, nil
    self.identifyPause = nil
    self.targetsVersion, self.retiredBatches = (self.targetsVersion or 0) + 1, nil
    self.refreshes = {}
    self.liveHead, self.liveTail, self.liveCount, self.reactiveCount = nil, nil, 0, 0
    self.liveEpoch, self.pruneDirty = self.liveEpoch + 1, true
    self.manualSequence, self.operationOrdinal, self.commitBatches, self.restoringOps = 0, 0, {}, {}
    self.latestTransform, self.latestTransformOrder = {}, self.order
    self.outbound, self.retiredGeneration, self.awaitingResetWorld, self.interruptedGeneration = {}, nil, nil, nil
    self.context, self.world, self.foreground = context, world, 0
    self.foregroundZeroAt, self.foregroundZeroGeneration = self.options.now(), nil
    self.identityPendingNotice, self.multiCapture = nil, nil
    -- The outbound queue is empty now. Native may have published acknowledgements since
    -- construction (its sequences from before a /reload), so the next one starts past them.
    self:SeedEvents()
    if EditMode.History then EditMode.History:Invalidate("History cleared after changing phase or map.") end
    -- The old targets belong to a context that is gone: they give up their reads (a saved group's
    -- are whole rosters), as a pruned target does, so a window or capture that still holds one
    -- holds only its shell.
    local editing = EditMode.ObjectEditing
    for _, target in pairs(oldTargets) do
        if target.identification and self.options.cancelIdentification then
            self.options.cancelIdentification(target.identification)
        end
        if editing and editing.ReleaseTarget then editing.ReleaseTarget(target) end
    end
    for _, op in pairs(previous) do
        if op.transaction and op.transaction.objectService then EditMode.ObjectEditing.Cancel(op.transaction)
        elseif op.transaction and self.options.cancel then self.options.cancel(op.transaction) end
        if op.readbackTransaction and op.readbackTransaction ~= op.transaction and self.options.cancel then
            self.options.cancel(op.readbackTransaction)
        end
    end
    if self.options.onReset then self.options.onReset() end
    self.interruptedGeneration=nil
end

-- The native bridge carries one commit, one BIND and one RESULT per frame through globals,
-- so a large batch would take frames per member. A runtime with the bulk bridge (feature 8192)
-- hands over every queued commit in one call and applies a run of BIND/RESULT events in one
-- call, with the same native handling. Every run goes that way, even one event: through the
-- globals each object of an edit got its RESULT and BIND a frame apart, so selection
-- highlights came back one object at a time.
local BULK_MINIMUM_EVENTS = 1
-- One poll delivers at most this many events in bulk; the rest follow on the next polls, in order.
-- Each member of a large set move has a RESULT and a BIND, and encoding all of them in the frame
-- that finished the move made that frame much longer.
local BULK_EVENTS_PER_POLL = 1024
function Session:Bulk()
    if self.options.bulk ~= nil then return self.options.bulk or nil end
    local service, bridge = EditMode.ObjectService, EpsilonEditMode_ObjectService
    if type(bridge) ~= "function" or not service then return nil end
    self.nativeBulk = self.nativeBulk or {
        drain = function(after) return bridge(8, tonumber(self.globals[K.BRIDGEWORLD]) or 0, after) end,
        deliver = function(bytes) return bridge(9, tonumber(self.globals[K.BRIDGEWORLD]) or 0, bytes) end,
    }
    return self.nativeBulk
end

-- Admits, in order, the commits the bridge holds after the last one taken, stopping at the
-- first that cannot be admitted yet; it and those after it stay queued for a later poll.
-- Returns true whenever the bulk call answered, so the per-frame globals never admit a commit
-- it took. Returns false when the bulk call is unavailable or malformed, so the caller uses
-- the per-frame globals instead.
function Session:DrainCommits(bulk, world, context)
    local W = EditMode.ObjectServiceWire
    local bytes = W and bulk.drain(self.bulkDrained or 0)
    if type(bytes) ~= "string" or #bytes < 4 then return false end
    local ok, ops = pcall(function()
        local r, out = W.Reader(bytes), {}
        for i = 1, r:UInt(4) do
            local id, generation, opWorld = r:UInt(8), r:UInt(8), r:UInt(8)
            local spawn = r:Spawn()
            local value = { r:UInt(4), r:UInt(4), r:UInt(4), r:UInt(4) }
            local tool, kind, flags = r:UInt(1), r:UInt(1), r:UInt(1)
            local op = { id = id, generation = generation, world = opWorld, context = context, kind = kind, tool = tool,
                guid = (value[1] ~= 0 or value[2] ~= 0 or value[3] ~= 0 or value[4] ~= 0) and value or nil,
                isGroup = flags % 2 == 1, duplicate = math.floor(flags / 2) % 2 == 1,
                exact = math.floor(flags / 4) % 2 == 1,
                expectedSpawn = spawn ~= "0" and spawn or nil, pose = {} }
            local pose, baseline = op.pose, {}
            for k = 1, 7 do pose[POSE_FIELDS[k][1]] = r:Float() end
            op.batch, op.batchIndex, op.batchCount = r:Take(8), r:UInt(4), r:UInt(4)
            if op.batch == W.Zero then op.batch = nil end
            op.baseline = baseline
            for k = 1, 7 do baseline[POSE_FIELDS[k][1]] = r:Float() end
            out[i] = op
        end
        assert(r.pos == #bytes + 1, "trailing bulk commit data")
        return out
    end)
    if not ok then return false end
    local g = self.globals
    self:BeginBatch()
    local admitted, failure = pcall(function()
        for _, op in ipairs(ops) do
            -- The same admission rules as one commit read from the globals.
            if op.world == world and op.id > 0 and op.id == math.floor(op.id) and not self:Admit(op) then break end
            self.bulkDrained = op.id
            g[K.COMMITBULKACK] = op.id
        end
    end)
    self:EndBatch()
    if not admitted then error(failure, 0) end
    -- The globals still show the oldest commit native published; it is taken, so acknowledge it.
    local seq = tonumber(g[K.SEQ]) or 0
    if seq ~= 0 and seq ~= tonumber(g[K.COMMITACK]) and self.bulkDrained and seq <= self.bulkDrained then g[K.COMMITACK] = seq end
    return true
end

local function bulkFloat(W, value)
    return W.Float(type(value) == "number" and value == value and math.abs(value) < 1e30 and value or 0)
end
local BULK_POSE_KEYS = {"X","Y","Z","RX","RY","RZ","SCALE"}
-- Seven absent pose values encode as seven zero floats: these bytes.
local BULK_NO_POSE = string.rep(string.char(0), 28)
-- An event without a GUID sends zero words; flags and kinds are single bytes.
local BULK_NO_GUID = string.rep(string.char(0), 16)
local BULK_BYTE = { [0] = string.char(0), string.char(1), string.char(2) }
-- Sends a run of unsent BIND and RESULT events from the head of the queue in one bridge call,
-- at most limit of them. Returns how many it sent.
function Session:DeliverBulk(limit)
    local bulk, W = self:Bulk(), EditMode.ObjectServiceWire
    if not bulk or not W then return false end
    local run = {}
    limit = math.min(4096, limit or 4096)
    for i = 1, #self.outbound do
        local event = self.outbound[i]
        if event.sequence or (event.kind ~= "BIND" and event.kind ~= "RESULT") or #run >= limit then break end
        run[#run + 1] = event
    end
    if #run < BULK_MINIMUM_EVENTS then return false end
    local ok, bytes = pcall(function()
        local out = { W.UInt(#run, 4) }
        -- A large edit's members each have a RESULT and a BIND naming the same spawn, all in one
        -- world: each spawn and world is encoded once per run.
        local spawns, worlds = {}, {}
        for _, event in ipairs(run) do
            local p, guid = event.payload, event.payload.guid
            local words = guid and W.U64(guid[1], guid[2]) .. W.U64(guid[3], guid[4]) or BULK_NO_GUID
            local name = p.spawn or "0"
            local spawn = spawns[name]
            if not spawn then spawn = W.Spawn(name); spawns[name] = spawn end
            local world = p.WORLD ~= nil and worlds[p.WORLD]
            if not world then world = W.UInt(p.WORLD, 8); worlds[p.WORLD] = world end
            if event.kind == "BIND" then
                out[#out + 1] = BULK_BYTE[1] .. W.UInt(p.GEN, 8) .. world .. spawn .. words .. BULK_BYTE[p.POSEVALID == 1 and 1 or 0]
            else
                out[#out + 1] = BULK_BYTE[2] .. W.UInt(p.OPID, 8) .. world .. W.UInt(p.STATUS, 1) ..
                    BULK_BYTE[p.RESTOREPREVIEW == 1 and 1 or 0] .. spawn .. words .. BULK_BYTE[p.BASELINEVALID == 1 and 1 or 0]
            end
            if p.X == nil and p.Y == nil and p.Z == nil and p.RX == nil and p.RY == nil and p.RZ == nil and p.SCALE == nil then
                out[#out + 1] = BULK_NO_POSE
            else
                for _, key in ipairs(BULK_POSE_KEYS) do out[#out + 1] = bulkFloat(W, p[key]) end
            end
        end
        return table.concat(out)
    end)
    if not ok or bulk.deliver(bytes) ~= #run then return false end
    for _, event in ipairs(run) do
        if event.kind == "RESULT" and event.payload.STATUS ~= 3 then
            local op = self.operations[event.payload.OPID]
            if op then op.resultAcknowledged = true end
        end
    end
    local outbound, kept = self.outbound, 0
    for i = #run + 1, #outbound do kept = kept + 1; outbound[kept] = outbound[i] end
    for i = #outbound, kept + 1, -1 do outbound[i] = nil end
    self.pruneDirty = true
    return #run
end

-- budget: the bulk events this poll may still deliver (BULK_EVENTS_PER_POLL when omitted). Events
-- after a spent budget wait for the next poll, behind those sent before them.
function Session:DrainEvents(budget)
    budget = budget or BULK_EVENTS_PER_POLL
    local g, event = self.globals, self.outbound[1]
    if not event then return end
    local prefix = PREFIX .. event.kind
    if event.sequence and tonumber(g[prefix .. "ACK"]) == event.sequence then
        self.pruneDirty = true
        table.remove(self.outbound,1)
        return self:DrainEvents(budget)
    end
    if event.sequence then return end
    if event.kind == "BIND" or event.kind == "RESULT" then
        if budget <= 0 then return end
        local sent = self:DeliverBulk(budget)
        if sent then return self:DrainEvents(budget - sent) end
        return
    end
    self.eventSerial = self.eventSerial + 1
    event.sequence = self.eventSerial
    local p = event.payload
    if event.kind == "ADOPT" then g[prefix.."GROUP"] = p.GROUP or 0 end
    for key, value in pairs(p) do if key ~= "spawn" and key ~= "guid" then g[prefix .. key] = value end end
    local lo, hi = Records.Words(p.spawn or "0")
    g[prefix .. "SPAWN_LO"], g[prefix .. "SPAWN_HI"] = lo or 0, hi or 0
    local v = p.guid or {0,0,0,0}
    g[prefix.."GUID_LOW_LO"],g[prefix.."GUID_LOW_HI"] = v[1],v[2]
    g[prefix.."GUID_HIGH_LO"],g[prefix.."GUID_HIGH_HI"] = v[3],v[4]
    g[prefix .. "SEQ"] = event.sequence
end

function Session:Poll()
    local g = self.globals
    if (tonumber(g[K.BRIDGE_VERSION]) or 0) < 2 then return false end
    local world = tonumber(g[K.BRIDGEWORLD]) or 0
    local context = self.options.context()
    if self.options.identityCache then self.options.identityCache.Sync(context, world) end
    local resetNative = self.options.resetNative and (not self.initialized or
        (context ~= self.context and world == self.world))
    self.initialized = true
    if resetNative or context ~= self.context or world ~= self.world then self:Reset(context, world) end
    if resetNative then
        self.awaitingResetWorld = world
        self:SendEvent("RESET", { WORLD = world })
    end
    if self.awaitingResetWorld == world then self:DrainEvents(); return true end
    local interruption=tonumber(g[K.INTERRUPTSEQ]) or 0
    if interruption~=self.interruptionSequence then
        self.interruptionSequence=interruption
        if interruption>0 and tonumber(g[PREFIX.."INTERRUPTWORLD"])==world then
            local request=tonumber(g[PREFIX.."INTERRUPTREQUEST"]) or 0
            local cutoff=tonumber(g[PREFIX.."INTERRUPTGEN"]) or 0
            -- A Lua clear already ran the shared boundary. Native may still have
            -- newer, unpublished generations to retire through its exact cutoff.
            if request~=0 and request==(tonumber(g[PREFIX.."CLROVR"]) or 0) then
                self:Interrupt("Selection cleared.",cutoff)
            elseif self.options.onInterrupt then self.options.onInterrupt(cutoff)
            else self:Interrupt("Selection cleared.",cutoff) end
        end
    end
    local foreground = tonumber(g[K.FOREGROUNDGEN]) or 0
    if foreground ~= self.foreground then
        local previous = self.targets[self.foreground]
        -- When it left the foreground: a target long out of it gives up its reads (Prune).
        if previous then previous.externalRecord, previous.leftForegroundAt = nil, self.options.now() end
        local current = self.targets[foreground]
        if current then current.leftForegroundAt = nil end
        self.foregroundZeroGeneration = foreground == 0 and self.foreground or nil
        self.foreground = foreground
        self.foregroundZeroAt = foreground == 0 and self.options.now() or nil
        if foreground ~= 0 then
            for _, id in ipairs(self.order) do
                local op = self.operations[id]
                if op.kind == 1 and not op.batch and op.generation ~= foreground and
                    (not op.terminal or (op.selectionHoldUntil and self.options.now() < op.selectionHoldUntil)) then
                    op.selectionDropped = true
                end
            end
        end
        if self.options.onForeground then self.options.onForeground(self.targets[foreground], foreground) end
    end
    local seq = tonumber(g[K.SELSEQ]) or 0
    if seq ~= 0 and seq ~= tonumber(g[K.SELACK]) then
        local generation, selectionWorld = tonumber(g[PREFIX.."SELGEN"]) or 0, tonumber(g[PREFIX.."SELWORLD"]) or 0
        local target = self:Target(generation,selectionWorld,guid(g,SEL_GUID),g[PREFIX.."SELENTRY"])
        if target then
            target.isGroup = g[PREFIX.."SELGROUP"] == 1
        end
        if target and target.generation == foreground and self.options.onForeground then self.options.onForeground(target) end
        g[PREFIX.."SELACK"] = seq
    end
    self:CaptureMultiSelection()
    seq = tonumber(g[K.SEQ]) or 0
    -- Native publishes its oldest queued commit, so with none unacknowledged there is nothing
    -- to drain and an idle frame makes no bridge call.
    local bulk = seq ~= 0 and seq ~= tonumber(g[K.COMMITACK]) and self:Bulk()
    if bulk and self:DrainCommits(bulk, world, context) then
        -- The bulk call took every commit it could admit; any others wait for a later poll.
    elseif seq ~= 0 and seq ~= tonumber(g[K.COMMITACK]) then
        local spawn = self.options.spawn(g[PREFIX.."COMMITTARGETSPAWN_LO"],g[PREFIX.."COMMITTARGETSPAWN_HI"])
        local op = { id=tonumber(g[PREFIX.."COMMITOPID"]),generation=tonumber(g[PREFIX.."COMMITTARGETGEN"]) or 0,
            world=tonumber(g[PREFIX.."COMMITWORLD"]) or 0,guid=guid(g,COMMIT_GUID), context=context,
            kind=tonumber(g[PREFIX.."COMMITKIND"]) or 1,tool=tonumber(g[PREFIX.."TOOL"]) or 0,
            isGroup=g[PREFIX.."COMMITGROUP"]==1,
            duplicate=g[PREFIX.."COMMITDUP"]==1,exact=g[PREFIX.."COMMITDUP"]==2,expectedSpawn=spawn~="0" and spawn or nil,
            pose={x=g[PREFIX.."X"],y=g[PREFIX.."Y"],z=g[PREFIX.."Z"],rx=g[PREFIX.."RX"],
                ry=g[PREFIX.."RY"],rz=g[PREFIX.."RZ"],scale=g[PREFIX.."SCALE"]} }
        if EditMode.ObjectEditing then EditMode.ObjectEditing.CommitMetadata(op) end
        if op.world ~= world then g[PREFIX.."COMMITACK"] = seq
        elseif not op.id or op.id <= 0 or op.id ~= math.floor(op.id) or self:Admit(op) then
            g[PREFIX.."COMMITACK"] = seq
        end
    end
    seq = tonumber(g[K.GUIDRESSEQ]) or 0
    if seq ~= 0 and seq ~= tonumber(g[K.GUIDRESACK]) then
        local resultWorld = tonumber(g[PREFIX.."GUIDRESWORLD"]) or 0
        local generation = tonumber(g[PREFIX.."GUIDRESREQID"]) or 0
        if resultWorld ~= world or (generation <= (self.retiredGeneration or 0) and not self.targets[generation]) or
            self:Resolve(generation,resultWorld,tonumber(g[PREFIX.."GUIDRESSTATUS"]),
            self.options.spawn(g[PREFIX.."GUIDRESSPAWN_LO"],g[PREFIX.."GUIDRESSPAWN_HI"])) then
            g[PREFIX.."GUIDRESACK"] = seq
        end
    end
    -- Without live operations there is nothing to observe; skip building the visitor. Edits that
    -- time out together finish in one batch. Only a command-confirmed edit has anything to do here,
    -- and each one is counted as reactive while it is live (MarkReactive), so a large set move's
    -- members waiting for their server job are not walked on every frame.
    if self.liveHead and (self.reactiveCount or 0) > 0 then
        self:BeginBatch()
        local visited, failure = pcall(self.VisitLive, self, function(op)
        if op.commandConfirmed and not op.terminal then
            local age = self.options.now() - op.confirmedAt
            local expired = age >= (self.options.observationTimeout or 5)
            if expired and op.status ~= "unknown" then self:CommandStatus(op, op.transaction, "unknown") end
            if self.operations[op.id] ~= op or op.terminal then return end
            if self.options.readback and (op.readbacks or 0) < READBACKS and age >= 2 ^ (op.readbacks or 0) and
                (not op.readbackTransaction or op.readbackTransaction.finished) then
                local readbackStarted = false
                local tx = self.options.readback(op, function(transaction, status)
                    if self.operations[op.id] ~= op or op.world ~= self.world or op.terminal then return end
                    if status == "running" and not readbackStarted then
                        readbackStarted = true
                        op.readbackStartedAt = self.options.now(); op.readbackConfirmed = false
                    elseif status == "confirmed" then op.readbackConfirmed = true; self:TryConfirm(op) end
                end)
                if self.operations[op.id] ~= op then
                    if tx and self.options.cancel then self.options.cancel(tx) end
                    return
                end
                if tx then op.readbacks = (op.readbacks or 0) + 1; op.readbackTransaction = tx end
            end
            -- The last readback had one more backoff interval to deliver its record. Still
            -- unmatched, the edit stays unconfirmed; release the lane so later edits are sent.
            local settled = not op.readbackTransaction or op.readbackTransaction.finished
            if expired and not op.terminal and (age >= OBSERVATION_CEILING or (settled and age >= 2 ^ READBACKS and
                (not self.options.readback or (op.readbacks or 0) >= READBACKS))) then
                self:FinishUnknown(op)
            end
        end
        end)
        self:EndBatch()
        if not visited then error(failure, 0) end
    end
    self:IdentifyPending()
    if EditMode.ObjectEditing then EditMode.ObjectEditing.Tick(self) end
    self:Dispatch()
    local external = self.targets[self.foreground]
    if external and external.externalRecord then self:RefreshExternalSelection(external.externalRecord) end
    self:DrainEvents()
    self:Prune()
    return true
end

function Session:HasPending(spawn)
    spawn = tostring(spawn)
    local op = self.liveHead
    while op do
        local target = self.targets[op.generation]
        if (op.spawn or op.expectedSpawn or (target and target.spawn)) == spawn then return true end
        op = op.liveNext
    end
    return false
end

-- The spawns HasPending is true for, as a set, in one walk of the live edits. Nil when no edit
-- is live.
function Session:PendingSpawns()
    local op = self.liveHead
    if not op then return nil end
    local spawns = {}
    while op do
        local target = self.targets[op.generation]
        local spawn = op.spawn or op.expectedSpawn or (target and target.spawn)
        if spawn ~= nil then spawns[spawn] = true end
        op = op.liveNext
    end
    return spawns
end

-- HasPending for many spawns at once, such as every member of a selection: HasPending walks the
-- live edits for each spawn it is asked about, this walks them once. Returns nil when no edit is
-- live, or a function answering HasPending for one spawn. A session that answers HasPending
-- itself is asked for each spawn.
function Session.PendingCheck(session)
    if session.HasPending ~= Session.HasPending then
        return function(spawn) return session:HasPending(spawn) end
    end
    local spawns = session:PendingSpawns()
    if not spawns then return nil end
    return function(spawn) return spawns[tostring(spawn)] == true end
end
