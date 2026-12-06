local _, EditMode = ...
local History = { undoStack = {}, redoStack = {} }
EditMode.History = History
-- A code in plain words (EditMode.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if EditMode.ReasonText then return EditMode.ReasonText(reason, context, rest) end
    return reason
end
local Records = EditMode.ObjectRecords
local poseKeys = { "x", "y", "z", "rx", "ry", "rz", "scale" }

local function pose(source)
    if not source then return end
    local result = {}
    for _, key in ipairs(poseKeys) do
        local value = source[key]
        if type(value) ~= "number" or value ~= value or math.abs(value) > 1000000 then return end
        result[key] = value
    end
    if result.scale <= .0001 then return end
    return result
end

local function context()
    return EditMode.GetOperationContext and EditMode.GetOperationContext()
end

local function warning(message)
    if message and EditMode.Feedback and EditMode.Feedback.Warning then EditMode.Feedback.Warning(message) end
end

local function normalizeLimit(value)
    value = tonumber(value)
    if not value or value ~= value or value == math.huge or value == -math.huge then return 10 end
    return math.max(10, math.min(100, math.floor(value)))
end

function History:GetLimit()
    return normalizeLimit(EpsilonEditModeDB and EpsilonEditModeDB.historyLimit or self.limit)
end

function History:Trim()
    local limit = self:GetLimit()
    -- Both stacks describe one bounded timeline, not two independent allowances.
    while #self.undoStack + #self.redoStack > limit do
        if #self.undoStack > 0 then table.remove(self.undoStack, 1)
        else table.remove(self.redoStack, 1) end
    end
    if EditMode.DeleteUndo then EditMode.DeleteUndo:PruneRestores() end
end

function History:SetLimit(value)
    self.limit = normalizeLimit(value)
    -- Settings are only persisted after the host has initialized SavedVariables.
    if EpsilonEditModeDB then EpsilonEditModeDB.historyLimit = self.limit end
    self:Trim()
    return self.limit
end

function History:Invalidate(reason)
    self.undoStack, self.redoStack, self.pending = {}, {}, nil
    self.reason = reason
    if EditMode.DeleteUndo then EditMode.DeleteUndo:PruneRestores() end
end

function History:SyncContext()
    local current = context()
    if self.context and self.context ~= current then self:Invalidate("History cleared after changing phase or map.") end
    self.context = current
end

function History:Record(action)
    self:SyncContext()
    if type(action) ~= "table" or action.context ~= context() or
        type(action.undo) ~= "function" or type(action.redo) ~= "function" then return false end
    if action.world and EditMode.Session and action.world ~= EditMode.Session.world then return false end
    if self.pending then self:Invalidate("History changed during an unfinished undo or redo.") end
    -- Only placements may follow a carried placement. End its mark before another edit buries it,
    -- so undoing that edit cannot make a later Grab look like the original placing click.
    if not action.placement then
        for _, entry in ipairs(self.undoStack) do entry.carried = nil end
    end
    self.undoStack[#self.undoStack + 1] = action
    self.redoStack, self.reason = {}, nil
    self:Trim()
    return true
end

function History:Peek(direction)
    self:SyncContext()
    local stack = direction == "redo" and self.redoStack or self.undoStack
    return stack[#stack]
end

function History:Unavailable()
    if self.pending then return self.pending.uncertain and "Waiting for the server to finish the last Undo or Redo."
        or "An undo or redo is still in progress." end
    if EditMode.LiteMode and not EditMode.LiteMode.IsToolsActive() then return "Activate Edit Mode Lite to use history." end
    if InCombatLockdown and InCombatLockdown() then return "You can't undo or redo in combat." end
    local session, transactions = EditMode.Session, EditMode.Transactions
    if EPSILON_EDIT_MODE_DRAGGING == 1 or EPSILON_EDIT_MODE_CARRYACTIVE == 1 or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 then
        return "Finish the current edit before using history."
    end
    if transactions and ((transactions.active and not transactions.active.finished) or #transactions.queue > 0) then
        return "Waiting for the server."
    end
    if session then
        for _, id in ipairs(session.order) do
            if not session.operations[id].terminal then return "Waiting for the current edit to finish." end
        end
        if #session.outbound > 0 then return "Waiting for your last change to finish." end
    end
    if EditMode.LiteActions and EditMode.LiteActions.Busy and EditMode.LiteActions.Busy(nil) then
        return "Finish the current action before using history."
    end
    -- A paste's copies are still joining the selection: Undo must not remove them meanwhile.
    if (EditMode.Clipboard and EditMode.Clipboard.adopting) or
        (EditMode.InspectorActions and EditMode.InspectorActions.adoption) then
        return "Finish the current action before using history."
    end
end

function History:CanUndo() return self:Peek("undo") ~= nil and not self:Unavailable() end
function History:CanRedo() return self:Peek("redo") ~= nil and not self:Unavailable() end

function History:GetTooltip(direction)
    direction = direction == "redo" and "redo" or "undo"
    local action = self:Peek(direction)
    local title = direction == "redo" and "Redo" or "Undo"
    if not action then return title .. "\n" .. (self.reason or ("No action to " .. direction .. ".")) end
    local lines = { title .. ": " .. (action[direction .. "Text"] or action.label or "Edit object") }
    -- A bulk delete can hold up to the selection limit; list the first few objects only.
    -- A multi-object move keeps only those first few and its total.
    local objects = action.objects or {}
    local total = action.objectCount or #objects
    for index, object in ipairs(objects) do
        if index > 10 then break end
        local name = tostring(object.name or "Unknown object"):gsub("|", "||")
        lines[#lines + 1] = name .. " (GUID: " .. tostring(object.spawn or object.guid or "unknown") .. ")"
    end
    if total > 10 then lines[#lines + 1] = ("and %d more"):format(total - 10) end
    local unavailable = self:Unavailable()
    if unavailable then lines[#lines + 1] = unavailable end
    return table.concat(lines, "\n")
end

function History:Run(direction)
    local action = self:Peek(direction)
    local unavailable = self:Unavailable()
    if not action or unavailable then warning(unavailable); return false end
    if action.world and EditMode.Session and action.world ~= EditMode.Session.world then
        self:Invalidate("History cleared after changing phase or map.")
        return false
    end
    local request = { action = action, direction = direction }
    self.pending = request
    local function done(success, reason, uncertain, invalid)
        if self.pending ~= request then return end
        if action.context ~= context() then self:Invalidate("History cleared after changing phase or map."); return end
        if uncertain then
            request.uncertain = true
            if not request.warned then request.warned = true; warning(reason) end
            return
        end
        if invalid then self:Invalidate(reason or "History cleared because an action only partly completed."); warning(reason); return end
        self.pending = nil
        if not success then warning(reason); return end
        local source = direction == "redo" and self.redoStack or self.undoStack
        local destination = direction == "redo" and self.undoStack or self.redoStack
        if source[#source] ~= action then self:Invalidate("History changed while waiting for the server."); return end
        table.remove(source)
        destination[#destination + 1] = action
        self:Trim()
    end
    local ok, accepted, reason = pcall(action[direction], done, action)
    if not ok then done(false, "Undo didn't finish. Check the world; history was cleared.", false, true)
    elseif accepted == false then done(false, reason) end
    return ok and accepted ~= false
end

function History:Undo() return self:Run("undo") end
function History:Redo() return self:Run("redo") end

-- A saved-group transform keeps, per member, only what its replay reads: the spawn, the GUID
-- words and the seven pose values, in flat arrays. GroupMembers builds the member list again.
function History.GroupHistory(records)
    if not records then return nil end
    local out = { count = #records, spawns = {}, guids = {}, poses = {} }
    local spawns, guids, poses = out.spawns, out.guids, out.poses
    for i = 1, out.count do
        local r = records[i]
        local g, w, p = r.guid, (i - 1) * 4, (i - 1) * 7
        spawns[i] = r.spawn
        for k = 1, 4 do guids[w + k] = g and g[k] or false end
        for k, key in ipairs(poseKeys) do poses[p + k] = r[key] end
    end
    return out
end

function History.GroupMembers(flat)
    if not flat then return nil end
    local out, spawns, guids, poses = {}, flat.spawns, flat.guids, flat.poses
    for i = 1, flat.count do
        local w, p = (i - 1) * 4, (i - 1) * 7
        local member = { spawn = spawns[i] }
        if guids[w + 1] ~= false then member.guid = { guids[w + 1], guids[w + 2], guids[w + 3], guids[w + 4] } end
        for k, key in ipairs(poseKeys) do member[key] = poses[p + k] end
        out[i] = member
    end
    return out
end

-- A large set move may record a member whose entry the session never read; its pose still decides.
local function samePose(record, expected, action)
    return record and (action.entry == nil or record.entry == action.entry) and pose(record) and EditMode.EditSession.Matches({
        kind = 1, tool = 4, pose = expected, spawn = action.spawn, context = action.context,
        isGroup = action.isGroup,
    }, record)
end

local function refreshSelection(record)
    local session = EditMode.Session
    if not session or not record or not record.guid then return end
    for _, target in pairs(session.targets) do
        if not target.interrupted and target.spawn == record.spawn and target.context == record.context then
            session:Bind(target, record.spawn, record.guid)
            local payload = { GEN = target.generation, WORLD = target.world, spawn = record.spawn,
                guid = record.guid, POSEVALID = 1 }
            for _, key in ipairs(poseKeys) do payload[key:upper()] = record[key] end
            session:SendEvent("BIND", payload)
        end
    end
    if session.options.onObjectRefresh then session.options.onObjectRefresh({spawn=record.spawn}, record) end
end

-- A final "unknown" retires the pending action without assuming either outcome.
local unconfirmed = "History was cleared because the server did not confirm the history action. Check the object in the world."

function History:ReplayTransform(action, direction, done)
    local desired = direction == "undo" and action.before or action.after
    local expected = direction == "undo" and action.after or action.before
    local editing=EditMode.ObjectEditing
    local fields=({1,2,4,7,3})[action.tool]
    local function finished(tx,status)
        if status=="confirmed" then
            if action.isGroup then
                if direction=="undo" then action.membersBefore=History.GroupHistory(tx.records)
                else action.membersAfter=History.GroupHistory(tx.records) end
            end
            refreshSelection(tx.observation); done(true)
        elseif status=="unknown" and tx.finished then done(false,unconfirmed,false,true)
        elseif status=="unknown" then done(false,"Still waiting for the server.",true)
        elseif status=="rejected" or status=="cancelled" then
            -- The object is no longer where this step left it, so another builder (or anything
            -- outside this history) changed it since: Undo never overwrites that change.
            if tx.reason=="stale" or tx.reason=="Stale" or tx.reason=="Missing" then
                done(false,"The object changed outside this history. Select it and make a new edit before retrying.")
            else done(false,plainReason(tx.reason,tx)) end
        end
    end
    if action.isGroup then
        local op,reason=editing.ReplayGroup(action.spawn,fields,
            History.GroupMembers(direction=="undo" and action.membersAfter or action.membersBefore),
            History.GroupMembers(direction=="undo" and action.membersBefore or action.membersAfter),finished)
        return op~=nil,reason
    end
    local values={}
    for key,value in pairs(desired) do values[key]=value end
    local op,reason=editing.Edit({targets={{spawn=action.spawn}}},{action="Patch",fields=fields,values={values},
        validate=function(snapshot) return samePose(snapshot.records[1],expected,action) end},finished)
    return op~=nil,reason
end

function History:TransactionStatus(op, transaction, status)
    if op.context ~= context() or op.historyReplay or not transaction then return end
    op.historyMutationSucceeded = transaction.historyMutationSucceeded
    op.historyMutationUncertain = transaction.historyMutationUncertain
    if (op.kind == 1 and not op.duplicate) or op.historyBarrier then return end
    -- An object-service creation reports through CreationStatus, which records it.
    if transaction.objectService then return end
    local creating = transaction.command and (transaction.command:match("^gobject copy ") or
        transaction.command:match("^gobject spawn "))
    if transaction.createdSpawn or (creating and status == "unknown") then
        op.historyBarrier = true
        self:Invalidate("History cleared after creating an object. Creation cannot be undone here.")
    end
end

function History:CoordinatorStatus(transaction, status)
    -- Typed spawn and copy commands that Spawn with Grab takes over use the shared command lane.
    -- Restore adapters own their own identity remapping and history completion.
    if transaction.kind ~= "create" or transaction.context ~= context() or transaction.historyBarrier then return end
    local creating = transaction.command and (transaction.command:match("^gobject spawn ") or
        transaction.command:match("^gobject copy "))
    if transaction.createdSpawn or (creating and status == "unknown") or (creating and status == "confirmed") then
        transaction.historyBarrier = true
        self:Invalidate("History cleared after creating an object. Creation cannot be undone here.")
    end
end

-- Every object-service creation (Catalogue, hotbar, paste, copies) ends here. One whose objects the
-- reply names is recorded as a placement Undo can remove (HistoryDeletion); any other leaves objects
-- nothing can identify, so the history before it no longer describes the world. An "applied" reply
-- is not final: the same request reports its created objects when it is confirmed. A paged job's
-- reports counts instead, and only that it was queued.
function History:CreationStatus(op, options, status)
    if op.historyBarrier then return end
    if status == "applied" and not op.provisional then op.historyCreating = true; return end
    if (status == "rejected" or status == "cancelled") and not op.historyCreating then return end
    op.historyBarrier = true
    if status == "confirmed" and self.RecordPlacement and self:RecordPlacement(op, options) then return end
    -- A later chunk of this creation must not become a step that covers only part of it.
    if options.placementBatch then options.placementBatch.unrecorded = true end
    self:Invalidate("History cleared after creating objects.")
end

-- How long a carry may take to start, and how long after it ends its commit may take to appear.
local CARRY_START_WAIT, CARRY_END_WAIT = 10, 1
-- The longest a pickup is waited for while its object is still the selection (a large building or
-- a group can take many seconds to be picked up), and the longest an ended carry's mark is kept
-- while native has published a commit the session has not read yet.
local CARRY_PICKUP_LIMIT, CARRY_COMMIT_LIMIT = 60, 5
local function commitUnread()
    local seq = tonumber(EPSILON_EDIT_MODE_SEQ) or 0
    return seq ~= 0 and seq ~= (tonumber(EPSILON_EDIT_MODE_COMMITACK) or 0)
end
-- Created objects really handed to the cursor: only these have a click that belongs to their step.
function History:MarkCarried(records)
    local wanted, marked, now = {}, false, GetTime()
    for _, record in ipairs(records) do wanted[record.spawn] = true end
    for i = #self.undoStack, 1, -1 do
        local entry = self.undoStack[i]
        if not entry.placement then break end
        for _, item in ipairs(entry.items) do
            local spawn = item.object.spawn
            if wanted[spawn] then
                entry.carried = entry.carried or {}
                -- Each handoff keeps its own wait; newer marks cannot extend an older one.
                entry.carried[spawn] = entry.carried[spawn] or { at = now }
                marked = true
            end
        end
    end
    if not marked then return end
    self.carryWatch = self.carryWatch or {}
    self.carryDriver = self.carryDriver or (CreateFrame and CreateFrame("Frame"))
    if self.carryDriver then
        self.carryDriver:SetScript("OnUpdate",
            function() self:PollCarry() end)
    end
end
-- A carry that was cancelled, or never started, leaves the object where it is. Its mark ends with it,
-- so the next Grab of that object is an edit of its own. A commit still on its way keeps the mark, and
-- so does a pickup still pending for the selected object: its placing click still places the copy.
function History:PollCarry()
    if not self.carryWatch then return end
    local session, now, marked = EditMode.Session, GetTime(), false
    local active = EPSILON_EDIT_MODE_CARRYACTIVE == 1
    local selected = EditMode.GetCurrentSpawn and EditMode.GetCurrentSpawn()
    local unread = commitUnread()
    for i = #self.undoStack, 1, -1 do
        local entry = self.undoStack[i]
        if not entry.placement then break end
        local carried = entry.carried
        if carried then
            for spawn, watch in pairs(carried) do
                if active then watch.seen, watch.endedAt = true, nil
                elseif not (session and session.liveHead) then
                    if watch.seen then
                        watch.endedAt = watch.endedAt or now
                        local waited = now - watch.endedAt
                        if waited >= CARRY_END_WAIT and not (unread and waited < CARRY_COMMIT_LIMIT) then
                            carried[spawn] = nil
                        end
                    else
                        local waited = now - watch.at
                        if waited >= CARRY_START_WAIT and not (selected == spawn and waited < CARRY_PICKUP_LIMIT) then
                            carried[spawn] = nil
                        end
                    end
                end
            end
            if next(carried) then marked = true else entry.carried = nil end
        end
    end
    if marked then return end
    self.carryWatch = nil
    if self.carryDriver then self.carryDriver:SetScript("OnUpdate", nil) end
end

-- The commit that drops a carried placement belongs to its Undo step. Only placements can come
-- after it while it is carried: a copy stamped on the way (Shift-click) sits above it.
function History:AbsorbCarry(op)
    if op.manual or op.duplicate or op.tool ~= 4 then return false end
    for i = #self.undoStack, 1, -1 do
        local entry = self.undoStack[i]
        if not entry.placement then return false end
        local carried = entry.carried
        if carried and carried[op.spawn] then
            carried[op.spawn] = nil
            -- A saved group's one commit moves all of its members.
            if op.isGroup or not next(carried) then entry.carried = nil end
            return true
        end
    end
    return false
end

-- A placement Undo removed and Redo brought back has new spawns. The edits made to it after it was
-- placed wait on the redo stack, so they follow the object there.
local remapSpawns
function remapSpawns(entry, map)
    if map[entry.spawn] then entry.spawn = map[entry.spawn] end
    for _, object in ipairs(entry.objects or {}) do
        if map[object.spawn] then object.spawn = map[object.spawn] end
    end
    for _, flat in ipairs({ entry, entry.membersBefore or {}, entry.membersAfter or {} }) do
        for i, spawn in ipairs(flat.spawns or {}) do
            if map[spawn] then
                flat.spawns[i] = map[spawn]
                -- The old incarnation is gone: the replay reads the member by spawn.
                for k = 1, 4 do flat.guids[(i - 1) * 4 + k] = false end
            end
        end
    end
    for _, owner in ipairs(entry.owners or { entry.owner }) do
        if map[owner.spawn] then owner.spawn, owner.guid = map[owner.spawn], nil end
    end
    -- A later copy-drag moves this object as its original, and its copies may have joined its group.
    if entry.companion then remapSpawns(entry.companion, map) end
    for _, item in ipairs(entry.items or {}) do
        local snapshot = item.snapshot
        if snapshot and map[snapshot.groupLeader] then snapshot.groupLeader = map[snapshot.groupLeader] end
    end
end

function History:RemapSpawns(map)
    for _, entry in ipairs(self.redoStack) do remapSpawns(entry, map) end
end

function History:SessionStatus(op, status)
    if op.historyReplay or op.context ~= context() then return end
    if (status == "unknown" or status == "recovering") and
        (op.historyMutationSucceeded or op.historyMutationUncertain) then
        self:Invalidate("History cleared because the last edit has an unconfirmed or partial result.")
        op.historyInvalid = true
        return
    end
    if status ~= "confirmed" then return end
    self:RecordTransform(op)
end

-- membersAfter overrides a group transaction's records: a chunked group move that stopped
-- partway records the members it moved beside the rest at their original poses.
function History:RecordTransform(op, membersAfter, partial)
    if op.historyRecorded or op.historyInvalid or not op.historyBefore then return end
    if self:AbsorbCarry(op) then op.historyRecorded = true; return end
    if op.historyBatch then return self:RecordBatchMember(op) end
    op.historyRecorded = true
    local before, after = op.historyBefore, pose(op.historyBefore)
    local changed = false
    for _, key in ipairs(poseKeys) do
        local t = op.tool
        local applies = (key == "scale" and (t == 3 or t == 4)) or
            ((key == "x" or key == "y" or key == "z") and (t == 1 or t == 4 or t == 5)) or
            ((key == "rx" or key == "ry" or key == "rz") and (t == 2 or t == 4 or t == 5))
        if applies then
            after[key] = op.pose[key]
            if key ~= "rx" and key ~= "ry" and key ~= "rz" then changed = changed or after[key] ~= before[key] end
        end
    end
    if op.tool == 2 or op.tool == 4 or op.tool == 5 then
        local a, b = { EditMode.e2q(before.rx, before.ry, before.rz) }, { EditMode.e2q(after.rx, after.ry, after.rz) }
        local direct, opposite = 0, 0
        for index = 1, 4 do
            direct = direct + (a[index] - b[index]) ^ 2
            opposite = opposite + (a[index] + b[index]) ^ 2
        end
        -- Equivalent Euler representations and full turns are not new actions.
        -- This is float-noise tolerance, independent of server wire pose tolerance.
        changed = changed or math.min(direct, opposite) > 1e-24
    end
    if not changed then return end
    local labels = { "Move", "Rotate", "Scale", "Transform", "Move and rotate" }
    local action = { context = op.context, world = op.world, spawn = op.spawn, entry = op.historyRecord.entry,
        tool = op.tool, isGroup = op.isGroup, before = before, after = after,
        membersBefore=History.GroupHistory(op.historyMembers),
        membersAfter=History.GroupHistory(membersAfter or (op.isGroup and op.transaction and op.transaction.records) or nil),
        label = labels[op.tool] .. (op.isGroup and " group" or " object") .. (partial and " (partly applied)" or ""),
        objects = {{ spawn = op.spawn, name = Records.Name(op.historyRecord, "Object " .. tostring(op.historyRecord.entry)) }},
    }
    local function description(value)
        local components, t = {}, op.tool
        if t == 1 or t == 4 or t == 5 then
            components[#components + 1] = ("position %.3f, %.3f, %.3f"):format(value.x, value.y, value.z)
        end
        if t == 2 or t == 4 or t == 5 then
            components[#components + 1] = ("rotation %.2f, %.2f, %.2f degrees"):format(value.rx, value.ry, value.rz)
        end
        if t == 3 or t == 4 then components[#components + 1] = ("scale %.3f"):format(value.scale) end
        return (op.isGroup and "Set group " or "Set ") .. table.concat(components, "; ")
    end
    action.undoText, action.redoText = description(before), description(after)
    action.undo = function(done) return self:ReplayTransform(action, "undo", done) end
    action.redo = function(done) return self:ReplayTransform(action, "redo", done) end
    if op.duplicate then
        -- The copy's Undo step moves this original back; on its own this move is not a step. Another
        -- step can land above the copy's while this move is saving. A copy whose step is gone (history
        -- was cleared meanwhile) leaves a plain move.
        for i = #self.undoStack, 1, -1 do
            if self.undoStack[i].duplicateId == op.id then self.undoStack[i].companion = action; return end
        end
    end
    self:Record(action)
end

-- A multi-object transform is one entry, as a bulk delete is: each confirmed member joins the
-- entry its batch opened while that entry is still the latest action. Members keep full poses,
-- because the others orbit the pivot when it turns or scales. They are kept in flat arrays:
-- spawns, entries (false when unknown), four GUID words each (false when unknown) and fourteen
-- pose values each, before then after. BatchMember builds one member's tables again.
local function addBatchMember(entry, spawn, entryId, guid, before, after)
    local n = entry.count + 1
    entry.count = n
    entry.spawns[n] = spawn
    if entryId == nil then entry.entries[n] = false else entry.entries[n] = entryId end
    local guids, w = entry.guids, (n - 1) * 4
    for k = 1, 4 do guids[w + k] = guid and guid[k] or false end
    local poses, p = entry.poses, (n - 1) * 14
    for k, key in ipairs(poseKeys) do poses[p + k], poses[p + 7 + k] = before[key], after[key] end
end

function History.BatchMember(entry, i)
    local w, p, poses = (i - 1) * 4, (i - 1) * 14, entry.poses
    local guids = entry.guids
    local member = { spawn = entry.spawns[i], before = {}, after = {} }
    if entry.entries[i] ~= false then member.entry = entry.entries[i] end
    if guids[w + 1] ~= false then member.guid = { guids[w + 1], guids[w + 2], guids[w + 3], guids[w + 4] } end
    for k, key in ipairs(poseKeys) do member.before[key], member.after[key] = poses[p + k], poses[p + 7 + k] end
    return member
end

local function describeBatch(entry)
    local labels = { "Move", "Rotate", "Scale", "Transform", "Move and rotate" }
    local count = entry.count
    entry.objectCount = count
    entry.label = ("%s %d %s"):format(labels[entry.tool] or "Transform", count, count == 1 and "object" or "objects")
    entry.undoText, entry.redoText = entry.label, entry.label
end

function History:RecordBatchMember(op)
    op.historyRecorded = true
    local editing = EditMode.ObjectEditing
    local before, after = op.historyBefore, pose(op.observed) or pose(op.pose)
    if not after or (editing and editing.SamePose(before, after)) then return end
    local batch, record = op.historyBatch, op.historyRecord
    local guid = op.observed and op.observed.guid or nil
    local object = { spawn = op.spawn, name = Records.Name(record, record.entry and ("Object " .. tostring(record.entry)) or nil) }
    local entry = batch.entry
    if entry and (self:Peek("undo") ~= entry or entry.context ~= op.context or entry.world ~= op.world) then entry = nil end
    if entry then
        addBatchMember(entry, op.spawn, record.entry, guid, before, after)
        if #entry.objects < 10 then entry.objects[#entry.objects + 1] = object end
        describeBatch(entry)
        return
    end
    entry = { context = op.context, world = op.world, tool = op.tool, count = 0, spawns = {}, entries = {}, guids = {}, poses = {},
        objects = { object } }
    addBatchMember(entry, op.spawn, record.entry, guid, before, after)
    describeBatch(entry)
    entry.undo = function(done) return self:ReplayBatch(entry, "undo", done) end
    entry.redo = function(done) return self:ReplayBatch(entry, "redo", done) end
    if self:Record(entry) then batch.entry = entry end
end

-- Rebinds the selected targets of replayed members to their new incarnations, through one
-- index rather than a pass over every target for each member.
local function refreshMembers(records)
    local session = EditMode.Session
    if not session or not records or not session.BeginBatch then return end
    session:BeginBatch()
    local ok, failure = pcall(function()
        local index = session.BatchIndex and session:BatchIndex()
        local bySpawn = index and index.bySpawn or {}
        for _, record in ipairs(records) do
            if record.guid then
                for _, target in ipairs(bySpawn[record.spawn] or {}) do
                    if not target.interrupted and target.spawn == record.spawn and target.context == record.context then
                        session:Bind(target, record.spawn, record.guid)
                        local payload = { GEN = target.generation, WORLD = target.world, spawn = record.spawn,
                            guid = record.guid, POSEVALID = 1 }
                        for _, key in ipairs(poseKeys) do payload[key:upper()] = record[key] end
                        session:SendEvent("BIND", payload)
                    end
                end
                if session.options.onObjectRefresh then session.options.onObjectRefresh({spawn=record.spawn}, record) end
            end
        end
    end)
    session:EndBatch()
    if not ok then error(failure, 0) end
end

function History:ReplayBatch(action, direction, done)
    local editing = EditMode.ObjectEditing
    if not (editing and editing.ReplayMembers) then
        return false, "Undo for several objects isn't available on this realm yet."
    end
    local members, expected, desired = {}, {}, {}
    for i = 1, action.count do
        local member = History.BatchMember(action, i)
        members[i] = { spawn = member.spawn, guid = member.guid, entry = member.entry }
        expected[i] = direction == "undo" and member.after or member.before
        desired[i] = direction == "undo" and member.before or member.after
    end
    local op, reason = editing.ReplayMembers(members, action.tool, expected, desired, function(tx, status)
        if status == "confirmed" then
            -- The next replay sends the members' new incarnations.
            local guids = action.guids
            for i = 1, action.count do
                local record = tx.records and tx.records[i]
                local guid = record and record.spawn == action.spawns[i] and record.guid or nil
                for k = 1, 4 do guids[(i - 1) * 4 + k] = guid and guid[k] or false end
            end
            refreshMembers(tx.records)
            done(true)
        elseif status == "unknown" and tx.finished then done(false, unconfirmed, false, true)
        elseif status == "unknown" then done(false, "Still waiting for the server.", true)
        elseif status == "rejected" or status == "cancelled" then
            if (tx.confirmedCount or 0) > 0 then
                done(false, "History was cleared because only some of the objects were restored. Check them in the world.", false, true)
            elseif tx.reason == "stale" or tx.reason == "Stale" or tx.reason == "Missing" then
                done(false, "An object changed outside this history. Select it and make a new edit before retrying.")
            else done(false, plainReason(tx.reason, tx)) end
        end
    end)
    return op ~= nil, reason
end
