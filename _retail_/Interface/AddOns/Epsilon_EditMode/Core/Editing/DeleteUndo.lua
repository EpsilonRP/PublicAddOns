local _, EditMode = ...
-- Shared selected-object operations used by both release profiles.
local Feedback = EditMode.Feedback
-- A code in plain words (EditMode.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if EditMode.ReasonText then return EditMode.ReasonText(reason, context, rest) end
    return reason
end
-- A plain line that follows a colon: "Couldn't undo deleting Chair: this deletion can't be undone any more."
local function clause(text)
    text = tostring(text or "")
    if text:find("^Edit Mode") then return text end
    return (text:gsub("^%u", string.lower, 1))
end
local function curPhase() return (C_Epsilon and C_Epsilon.GetPhaseId and tonumber(C_Epsilon.GetPhaseId())) or 0 end
local function safecall(fn, ...) local ok, err = pcall(fn, ...); if not ok then geterrorhandler()(err) end end

EditMode.DeleteUndo = {
    actions = {}, order = {}, orderHead = 1, serial = 0, maxActions = 100,
    records = {}, recordOrder = {}, recordHead = 1, maxRecords = 100,
    session = tostring(type(time) == "function" and time() or 0) .. "-"
        .. tostring(math.floor(((type(GetTime) == "function" and GetTime()) or 0) * 1000)),
}

function EditMode.DeleteUndo:Chat(message)
    local line = (EditMode.CHAT_SENTINEL or "|cff4594c1[Epsilon Edit Mode]|r")
        .. " " .. tostring(message or "")
    local frame = rawget(_G, "DEFAULT_CHAT_FRAME")
    if frame and type(frame.AddMessage) == "function" then frame:AddMessage(line)
    elseif type(print) == "function" then print(line) end
end

-- Whether this exact object is the selection, or a member of a multi-selection, right now.
function EditMode.DeleteUndo:Selected(spawn)
    local session=EditMode.Session
    local targets=session and session.targets
    if not targets or not spawn then return false end
    local multi=EditMode.MultiSelection
    local count=multi and multi.Count() or 0
    if count>1 then
        for i=1,count do
            local member=targets[tonumber(_G["EPSILON_EDIT_MODE_MULTI"..i.."_GEN"])]
            if member and member.spawn==spawn then return true end
        end
        return false
    end
    local target=targets[EditMode.GetSelectionToken and EditMode.GetSelectionToken() or session.foreground]
    return target~=nil and target.spawn==spawn and not target.isGroup and not target.interrupted
end

-- The Catalogue's name for the object's model, else the name its record carries.
function EditMode.DeleteUndo:Label(record)
    local label = tostring(EditMode.ObjectRecords.Name(record, "object") or "object")
    label = label:gsub("%[.-%]%s*", ""):gsub("[\r\n]+", " "):gsub("[%c|]", " ")
    label = label:match("([^\\/]+)$") or label
    label = label:gsub("^%s+", ""):gsub("%s+$", "")
    return label ~= "" and label or "object"
end

function EditMode.DeleteUndo:Snapshot(record)
    if type(record) ~= "table" then return nil end
    if record.raw and record.spawn then
        local snapshot=self:Snapshot(record.raw)
        if snapshot then
            snapshot.visibility,snapshot.collision,snapshot.animation=record.visibility,record.collision,record.animation
            snapshot.state,snapshot.restoreSpawn=record.state,record.restoreSpawn
        end
        return snapshot
    end
    local snapshot
    if record.transform and record.transform.position and record.transform.rotation then
        snapshot = {
            spawn = record.guid and tostring(record.guid) or nil,
            entry = tonumber(record.entry), name = record.name, fileID = tonumber(record.fileID),
            x = tonumber(record.transform.position.x), y = tonumber(record.transform.position.y),
            z = tonumber(record.transform.position.z), rx = tonumber(record.transform.rotation.x),
            ry = tonumber(record.transform.rotation.y), rz = tonumber(record.transform.rotation.z),
            hasTint = tonumber(record.HasTint) or 0,
            red = record.color and tonumber(record.color.red),
            green = record.color and tonumber(record.color.green),
            blue = record.color and tonumber(record.color.blue),
            alpha = record.color and tonumber(record.color.alpha),
            saturation = record.color and tonumber(record.color.saturation),
            spell = tonumber(record.spell) or 0, scale = tonumber(record.scale) or 1,
            groupLeader = record.groupLeader and tostring(record.groupLeader) or nil,
            phase = tonumber(record.phase) or curPhase(), map = tonumber(record.map),
        }
    else
        snapshot = {
            spawn = record[1] and tostring(record[1]) or nil,
            entry = tonumber(record[2]), name = record[3], fileID = tonumber(record[4]),
            x = tonumber(record[5]), y = tonumber(record[6]), z = tonumber(record[7]),
            rx = tonumber(record[9]) or 0, ry = tonumber(record[10]) or 0,
            rz = tonumber(record[11]) or 0, hasTint = tonumber(record[12]) or 0,
            red = tonumber(record[13]), green = tonumber(record[14]), blue = tonumber(record[15]),
            alpha = tonumber(record[16]), spell = tonumber(record[17]) or 0,
            scale = tonumber(record[18]) or 1,
            groupLeader = record[19] and tostring(record[19]) or nil,
            saturation = tonumber(record[21]), phase = curPhase(),
        }
    end
    if not (snapshot.spawn and snapshot.entry and snapshot.x and snapshot.y and snapshot.z) then
        return nil
    end
    if snapshot.groupLeader then
        snapshot.groupLeader = snapshot.groupLeader:match("^%d+$") and snapshot.groupLeader or nil
        if snapshot.groupLeader and snapshot.groupLeader:match("^0+$") then snapshot.groupLeader = nil end
        -- A deleted leader cannot rejoin its own group: the group passed to a new leader, which the
        -- server's record names instead, or it was removed.
        if snapshot.groupLeader == snapshot.spawn then snapshot.groupLeader = nil end
    end
    if not snapshot.map and C_Epsilon and type(C_Epsilon.GetPosition) == "function" then
        local ok, _, _, _, map = pcall(C_Epsilon.GetPosition)
        if ok then snapshot.map = tonumber(map) end
    end
    snapshot.name = self:Label(snapshot)
    return snapshot
end

-- A bounded list retires its oldest entries by advancing its head, and drops the retired prefix
-- once it is most of the list, rather than shifting the whole list for every new entry.
local function retire(map, list, head, keep)
    while #list - head + 1 > keep do map[list[head]] = nil; head = head + 1 end
    if head > keep and head > #list / 2 then
        local kept = {}
        for i = head, #list do kept[#kept + 1] = list[i] end
        return kept, 1
    end
    return list, head
end
-- A bulk publication remembers each raw record in order, but takes the snapshot only of those
-- this cache still holds when it ends (Settle) or when one is read before then.
local DEFERRED = {}

function EditMode.DeleteUndo:Remember(record, deferred)
    local snapshot, spawn
    if deferred and type(record) == "table" and record.raw == nil and record.transform == nil then
        -- Exactly the records Snapshot keeps.
        if not (record[1] and tonumber(record[2]) and tonumber(record[5]) and tonumber(record[6]) and tonumber(record[7])) then
            return nil
        end
        spawn, snapshot, self.unsettled = tostring(record[1]), { [DEFERRED] = record }, true
    else
        snapshot = self:Snapshot(record)
        if not snapshot then return nil end
        spawn = snapshot.spawn
    end
    if not self.records[spawn] then
        self.recordOrder[#self.recordOrder + 1] = spawn
        self.recordOrder, self.recordHead = retire(self.records, self.recordOrder, self.recordHead or 1, self.maxRecords)
    end
    self.records[spawn] = snapshot
    if snapshot[DEFERRED] then return nil end
    return snapshot
end

function EditMode.DeleteUndo:Settle()
    if not self.unsettled then return end
    self.unsettled = nil
    for i = self.recordHead or 1, #self.recordOrder do
        local spawn = self.recordOrder[i]
        local held = self.records[spawn]
        if held and held[DEFERRED] then self.records[spawn] = self:Snapshot(held[DEFERRED]) end
    end
end

function EditMode.DeleteUndo:GetRecord(spawn, record)
    spawn = spawn and tostring(spawn) or nil
    if not spawn then return nil end
    local snapshot = self:Snapshot(record)
    if snapshot and snapshot.spawn == spawn then return snapshot end
    snapshot = self.records[spawn]
    if snapshot and snapshot[DEFERRED] then snapshot = self:Snapshot(snapshot[DEFERRED]); self.records[spawn] = snapshot end
    if snapshot then return snapshot end
    local selected = rawget(_G, "OPLastSelectedObjectData")
    snapshot = self:Snapshot(selected)
    if snapshot and snapshot.spawn == spawn then return snapshot end
    local GO = EpsilonLib and EpsilonLib.GameObject
    if GO and type(GO.GetSelected) == "function" then
        local ok, object = pcall(GO.GetSelected, GO)
        snapshot = ok and self:Snapshot(object) or nil
        if snapshot and snapshot.spawn == spawn then return snapshot end
    end
    return nil
end

function EditMode.DeleteUndo:RememberAction(record)
    if not record then return nil end
    self.serial = self.serial + 1
    local token = self.session .. "-" .. tostring(self.serial)
    self.actions[token] = record
    self.order[#self.order + 1] = token
    self.order, self.orderHead = retire(self.actions, self.order, self.orderHead or 1, self.maxActions)
    self:PruneRestores()
    return token
end

-- Whether token still holds one of the newest maxActions places.
function EditMode.DeleteUndo:Ordered(token)
    local order = self.order
    for i = self.orderHead or 1, #order do if order[i] == token then return true end end
    return false
end
-- A refused restore puts its record back for another try. A token that had already left the
-- newest maxActions (an older Undo step's object, reinstated only for that attempt) stays out:
-- its step keeps the record and offers it again, and nothing else could ever retire it.
function EditMode.DeleteUndo:GiveBack(token, action)
    if self:Ordered(token) then self.actions[token] = action end
end

-- Finished operations need only a duplicate guard, never their request/callback graph.
function EditMode.DeleteUndo:CompactRestore(token, transaction)
    self.restoreOperations[token]={finished=true,status=transaction.status,
        outcomeUnknown=transaction.outcomeUnknown,createdSpawn=transaction.createdSpawn,createdGuid=transaction.createdGuid,
        spawnSucceeded=transaction.spawnSucceeded,reason=transaction.reason}
end

-- The server's answers for other deletions showed that it no longer holds this one's record. The
-- token ends as a refused restore of it would, without asking.
function EditMode.DeleteUndo:Retire(token)
    self.actions[token]=nil
    self.restoreOperations=self.restoreOperations or {}
    self:CompactRestore(token,{status="unavailable",reason="This deletion can't be undone any more."})
end

function EditMode.DeleteUndo:PruneRestores()
    if not self.restoreOperations or next(self.restoreOperations)==nil then return end
    -- A batch walks the retained tokens once when it ends, not once per object.
    if self.batching then self.pruneDue=true;return end
    -- The finished guards nothing else names yet are the candidates; the history and Removed
    -- list then clear those they still name. This walks every retained token as before, but
    -- builds no set of them (a bulk step holds thousands).
    local candidates
    for token,operation in pairs(self.restoreOperations) do
        if operation.finished and not self.actions[token] then
            candidates=candidates or {};candidates[token]=true
        end
    end
    if not candidates then return end
    local removed=EditMode.RemovedList
    local entries=removed and removed.entries or {}
    for i=removed and removed.First and removed.First() or 1,#entries do candidates[entries[i].token]=nil end
    local history=EditMode.History
    for _,stack in ipairs({history and history.undoStack or {},history and history.redoStack or {}}) do
        for _,entry in ipairs(stack) do
            for _,item in ipairs(entry.items or {}) do
                -- A placement's objects have no token until Undo deletes them.
                if item.token then candidates[item.token]=nil end
            end
        end
    end
    for token in pairs(candidates) do self.restoreOperations[token]=nil end
end

-- One reply can confirm hundreds of deletions. Report them inside one batch so
-- pruning, which walks every retained token, runs once afterwards.
function EditMode.DeleteUndo:Batch(report)
    if self.batching then return report() end
    self.batching=true
    local ok,err=pcall(report)
    self.batching=nil
    if self.pruneDue then self.pruneDue=nil;self:PruneRestores() end
    if not ok then error(err,0) end
end

function EditMode.DeleteUndo:ReportDeleted(record, context, world, quiet)
    if not record then
        if not quiet then self:Chat("Deleted. This one can't be undone.") end
        return
    end
    local token = self:RememberAction(record)
    -- Bulk deletion retains each recovery record, but its owner reports once
    -- after all acknowledged chunks finish, rather than once per object.
    if quiet then return token end
    self:Chat(("Deleted |cffffffff%s|r. %s%s"):format(self:Label(record), self:UndoLink(token),
        self:RestoreWarning(record)))
    return token
end

-- The clickable [Undo] a deletion's chat line carries.
function EditMode.DeleteUndo:UndoLink(token)
    return ("|cff33ccff|Hepsiloneditmode_delete_undo:%s|h[Undo]|h|r"):format(token)
end

function EditMode.DeleteUndo:RestoreWarning(record)
    return record and record.restoreSpawn and "" or
        " Undo won't bring back its teleport settings or saved state."
end

function EditMode.DeleteUndo:FirstFailure(messages)
    if type(messages) ~= "table" then return nil end
    local first = messages[1]
    if type(first) == "table" then first = first[1] end
    return first and tostring(first) or nil
end

-- The Create value that recreates one deletion, and its field mask.
function EditMode.DeleteUndo:RestoreValues(action)
    local values={entry=action.entry,x=action.x,y=action.y,z=action.z,rx=action.rx or 0,
        ry=action.ry or 0,rz=action.rz or 0,scale=action.scale or 1}; local fields=15
    if action.hasTint==1 or action.hasTint==2 then
        fields=fields+(action.hasTint==2 and 32 or 16)
        values.color={action.red or 100,action.green or 100,action.blue or 100,action.saturation or 100,action.alpha or 0}
    elseif action.spell and action.spell~=0 then fields=fields+64; values.spell=action.spell end
    for _,field in ipairs({{"visibility",256},{"collision",512},{"animation",128}}) do
        if action[field[1]]~=nil then fields=fields+field[2]; values[field[1]]=action[field[1]] end
    end
    values.restoreSpawn=action.restoreSpawn
    return values,fields
end

-- quiet: a bulk Undo reports its objects once, so each restore keeps its routine lines to itself.
function EditMode.DeleteUndo:Restore(token, action, historyDone, quiet)
    self.restoreOperations=self.restoreOperations or {}
    if self.restoreOperations[token] then
        self:Chat(self.restoreOperations[token].reason or
            "That Undo is already running.")
        return true
    end
    if not self.actions[token] then
        self:Chat("That deletion Undo is no longer available.")
        return true
    end
    if tonumber(action.phase) ~= tonumber(curPhase()) then
        self:Chat(("Return to phase %s to undo deletion of |cffffffff%s|r.")
            :format(tostring(action.phase), self:Label(action)))
        return true
    end
    local currentMap
    if C_Epsilon and type(C_Epsilon.GetPosition) == "function" then
        local ok, _, _, _, map = pcall(C_Epsilon.GetPosition)
        if ok then currentMap = tonumber(map) end
    end
    if action.map and currentMap and tonumber(action.map) ~= currentMap then
        self:Chat(("Return to map %s to undo deletion of |cffffffff%s|r.")
            :format(tostring(action.map), self:Label(action)))
        return true
    end
    local GO = EpsilonLib and EpsilonLib.GameObject
    if GO and type(GO.CanSpawn) == "function" then
        local ok, allowed = pcall(GO.CanSpawn, false)
        if ok and not allowed then
            self:Chat("You do not have permission to restore objects in this phase.")
            return true
        end
    end

    self.actions[token]=nil
    if not action.restoreSpawn and not quiet then self:Chat(self:RestoreWarning(action):sub(2)) end
    local transaction={context=EditMode.GetOperationContext(),status="queued"}
    self.restoreOperations[token]=transaction
    local function completed(success,messages,operation)
        if transaction.finished then return end
        transaction.operation=operation or transaction.operation
        -- A final unknown after the spawn succeeded is a partial restore, handled below.
        if operation and operation.status=="unknown" and not (operation.finished and transaction.spawnSucceeded) then
            transaction.status="unknown"
            if operation.finished then
                -- Final: no result will arrive. The token stays retired, so this record can never
                -- spawn a second copy, and history stops waiting without assuming either result.
                transaction.finished,transaction.outcomeUnknown=true,true
                self:CompactRestore(token,transaction)
                self:Chat(("The server didn't confirm restoring |cffffffff%s|r. Check the world.")
                    :format(self:Label(action)))
                if historyDone then historyDone(false, "The restore result is unconfirmed. Check the world; history was cleared.", false, true) end
                return
            end
            if not transaction.warned then
                transaction.warned=true
                self:Chat("Still waiting for the server to restore it.")
            end
            if historyDone then historyDone(false, "Still waiting for the server to restore it.", true) end
            return
        end
        transaction.createdSpawn=operation and operation.createdSpawn or transaction.createdSpawn
        transaction.finished=true
        if success then
            transaction.status=transaction.createdSpawn and "confirmed" or "unknown"
            self:CompactRestore(token,transaction)
            if not quiet or not transaction.createdSpawn then
                self:Chat(("Restored |cffffffff%s|r.%s"):format(self:Label(action),
                    ""))
            end
            if historyDone then
                historyDone(transaction.createdSpawn ~= nil, "Restored, but history was cleared.",
                    false, transaction.createdSpawn == nil, transaction.createdSpawn)
            end
        elseif transaction.spawnSucceeded then
            transaction.status="partially_applied"
            self:CompactRestore(token,transaction)
            self:Chat("The object is back, but some of its settings weren't restored.")
            if historyDone then historyDone(false, "The object is back, but some of its settings weren't restored.", false, true) end
        elseif action.restoreSpawn and operation and operation.reason=="Missing" then
            -- Behavior reports live state, not persisted state, and has no teleporter marker.
            -- An ordinary Create cannot be proved equivalent after the archive is gone.
            transaction.status="unavailable"
            transaction.reason="This deletion can't be undone any more."
            self:CompactRestore(token,transaction)
            if not quiet then self:Chat(transaction.reason) end
            if historyDone then historyDone(false, transaction.reason, false, true) end
        else
            transaction.status="rejected"
            self.restoreOperations[token]=nil
            self:GiveBack(token,action)
            self:Chat("Couldn't undo deleting |cffffffff"..self:Label(action)
                .."|r: "..clause(plainReason((operation and operation.reason) or self:FirstFailure(messages) or "command failed",
                    { restore = true })))
            if historyDone then historyDone(false, self:FirstFailure(messages) or "Couldn't undo that deletion.") end
        end
    end
    local function onStatus(operation,status)
        if status=="unknown" then completed(false,operation.rows,operation)
        elseif status=="confirmed" then completed(true,operation.rows,operation)
        elseif status=="rejected" or status=="cancelled" then completed(false,operation.rows,operation) end
    end
    local values,fields=self:RestoreValues(action)
    local operation,reason=EditMode.ObjectEditing.Edit(nil,{action="Create",fields=fields,values={values},
        restore=action.restoreSpawn~=nil,historyReplay=true},function(tx,status)
        if status=="confirmed" then
            transaction.spawnSucceeded=true; transaction.createdSpawn=tx.createdSpawn
            transaction.createdGuid=tx.observation and tx.observation.guid
            if action.groupLeader then
                local attach,why=EditMode.ObjectEditing.Edit({targets={{spawn=action.groupLeader},{spawn=tx.createdSpawn}}},
                    {action="GroupAdd"},function(rejoin,state)
                        -- Joining can recreate the object: selecting it again needs this identity.
                        for _,r in ipairs(rejoin.records or {}) do
                            if r.spawn==transaction.createdSpawn then transaction.createdGuid=r.guid end
                        end
                        onStatus(rejoin,state)
                    end)
                if not attach then completed(false,{why or "The objects are back, but not as a group."}) end
            else onStatus(tx,status) end
        else onStatus(tx,status) end
    end)
    if not transaction.finished then transaction.operation=operation or transaction.operation end
    if not operation and not transaction.finished then completed(false,{reason or "command unavailable"}) end
    return true
end

-- A bulk Undo sends the server's archived deletions in batches. An unpaged Create makes all of them
-- in one call on the server's world thread, so it takes at most RestoreBatchSize. A server with
-- paged jobs makes a larger batch in slices: one of RestoreJobSize fills its group's one GroupAdd
-- (the leader and 255 members).
EditMode.DeleteUndo.RestoreBatchSize=32
EditMode.DeleteUndo.RestoreJobSize=255
-- Refusals a server gives before it creates anything that may concern one value only. The other
-- objects of that batch can still come back, so the batch is sent again one object at a time.
EditMode.DeleteUndo.RetryEach={Missing=true,Conflict=true,Forbidden=true,BadRequest=true}

-- Whether Restore would send this archived deletion now: its checks before any request, without
-- their messages. Only a server that keeps deletion archives takes several in one request.
function EditMode.DeleteUndo:Restorable(token, action)
    local service,W=EditMode.ObjectService,EditMode.ObjectServiceWire
    if type(action)~="table" or not action.restoreSpawn or
        not (service and service.Feature and W and service:Feature(W.Feature.DeleteRestore)) then return false end
    if (self.restoreOperations and self.restoreOperations[token]) or not self.actions[token] then return false end
    if tonumber(action.phase) ~= tonumber(curPhase()) then return false end
    if C_Epsilon and type(C_Epsilon.GetPosition) == "function" then
        local ok, _, _, _, map = pcall(C_Epsilon.GetPosition)
        if ok and action.map and tonumber(map) and tonumber(action.map) ~= tonumber(map) then return false end
    end
    local GO = EpsilonLib and EpsilonLib.GameObject
    if GO and type(GO.CanSpawn) == "function" then
        local ok, allowed = pcall(GO.CanSpawn, false)
        if ok and not allowed then return false end
    end
    return true
end

local function zero(guid) return not guid or (guid[1]==0 and guid[2]==0 and guid[3]==0 and guid[4]==0) end
-- Whether a created object's record can be the object these values ask for. Values taken from a
-- record in text form are rounded to six digits.
local function alike(record,value)
    if record.entry and record.entry~=value.entry then return false end
    for _,axis in ipairs({"x","y","z"}) do
        if record[axis] and value[axis] and math.abs(record[axis]-value[axis])>.1 then return false end
    end
    return true
end
-- Which objects a paged restore that ended Partial may have made, as {[place in the request]=true}.
-- A paged job carries on past an object it could not make. Each one it made, and each one that
-- failed with its new spawn allocated (a record with no GUID), has a record, in request order. An
-- object with no record was never made, and the server still holds its deletion. The records do
-- not say which objects those are, so they are lined up with the request by entry and position: an
-- object counts as made if any way of lining up every record, in order, gives it one. nil means the
-- reply does not add up, so any of them may have been made.
local function madeByJob(tx,values)
    local records,count,made=tx.records or {},#values,0
    for _,r in ipairs(records) do if not zero(r.guid) then made=made+1 end end
    if tx.total~=count or tx.applied~=made or made+(tx.skipped or 0)~=count or #records>count then return nil end
    -- The earliest and the latest object each record can be.
    local first,last,at={},{},0
    for n=1,#records do
        repeat at=at+1 until at>count or alike(records[n],values[at])
        if at>count then return nil end
        first[n]=at
    end
    at=count+1
    for n=#records,1,-1 do
        repeat at=at-1 until alike(records[n],values[at])
        last[n]=at
    end
    local may={}
    for n=1,#records do
        for i=first[n],last[n] do if alike(records[n],values[i]) then may[i]=true end end
    end
    return may
end

-- Restores several archived deletions with one Create. list holds {token=,action=} entries,
-- newest first, that Restorable accepted and that share one field mask. Each object ends as
-- Restore ends it: handlers.item(i,...) receives what Restore's callback would for entry i, and
-- handlers.returned(i) says entry i was not attempted, so its token is back as it was. A restored
-- object rejoins its group with one GroupAdd per leader after the batch. handlers.done(again)
-- follows the last of them; again means the server refused the whole request before creating
-- anything, for a reason that can concern a single object, and every token is back.
function EditMode.DeleteUndo:RestoreBatch(list, quiet, handlers)
    self.restoreOperations=self.restoreOperations or {}
    local values,fields={},nil
    for i,entry in ipairs(list) do
        local value,mask=self:RestoreValues(entry.action)
        assert(not fields or mask==fields,"A restore batch shares one field mask.")
        values[i],fields=value,mask
    end
    local items,open,again,ended={},#list,false,false
    for i,entry in ipairs(list) do
        self.actions[entry.token]=nil
        local transaction={context=EditMode.GetOperationContext(),status="queued"}
        self.restoreOperations[entry.token]=transaction
        items[i]={token=entry.token,action=entry.action,transaction=transaction}
    end
    -- The objects of one batch share their routine lines: each is printed once.
    local said={}
    local function say(message) if not said[message] then said[message]=true;self:Chat(message) end end
    local function report(i,...) if handlers.item then handlers.item(i,...) end end
    local function settle()
        if open==0 and not ended then ended=true;if handlers.done then handlers.done(again) end end
    end
    local function giveBack(i)
        local item=items[i]
        if item.transaction.finished then return end
        item.transaction.finished=true
        self.restoreOperations[item.token]=nil
        self:GiveBack(item.token,item.action)
        open=open-1
        if handlers.returned then handlers.returned(i) end
    end
    local function restored(i)
        local item=items[i];local transaction=item.transaction
        transaction.finished=true
        transaction.status=transaction.createdSpawn and "confirmed" or "unknown"
        self:CompactRestore(item.token,transaction)
        open=open-1
        if not quiet or not transaction.createdSpawn then
            self:Chat(("Restored |cffffffff%s|r.%s"):format(self:Label(item.action),
                ""))
        end
        report(i,transaction.createdSpawn~=nil,"Restored, but history was cleared.",
            false,transaction.createdSpawn==nil,transaction.createdSpawn)
    end
    local function partial(i,reason)
        local transaction=items[i].transaction
        transaction.finished,transaction.status=true,"partially_applied"
        self:CompactRestore(items[i].token,transaction)
        open=open-1
        say("The object is back, but some of its settings weren't restored.")
        report(i,false,"The object is back, but some of its settings weren't restored.",false,true)
    end
    -- Final: no result will arrive. These tokens stay retired, so none of these records can
    -- spawn a second copy.
    local function unconfirmed(indices)
        for _,i in ipairs(indices) do
            local transaction=items[i].transaction
            transaction.status,transaction.finished,transaction.outcomeUnknown="unknown",true,true
            self:CompactRestore(items[i].token,transaction)
            open=open-1
        end
        if #indices==1 then
            self:Chat(("The server didn't confirm restoring |cffffffff%s|r. Check the world.")
                :format(self:Label(items[indices[1]].action)))
        elseif #indices>1 then
            self:Chat(("The server didn't confirm restoring %d objects. Check the world.")
                :format(#indices))
        end
        for _,i in ipairs(indices) do report(i,false,"The restore result is unconfirmed. Check the world; history was cleared.",false,true) end
    end
    local function waiting(indices)
        for _,i in ipairs(indices) do items[i].transaction.status="unknown" end
        say("Still waiting for the server to restore it.")
        for _,i in ipairs(indices) do report(i,false,"Still waiting for the server to restore it.",true) end
    end
    -- The whole request was refused: the newest object is refused as Restore refuses it, and the
    -- others were never attempted.
    local function refused(reason,why)
        local first=items[1]
        first.transaction.status,first.transaction.finished="rejected",true
        self.restoreOperations[first.token]=nil
        self:GiveBack(first.token,first.action)
        open=open-1
        self:Chat("Couldn't undo deleting |cffffffff"..self:Label(first.action)
            .."|r: "..clause(plainReason(reason or "command failed", { restore = true })))
        report(1,false,plainReason(why, { restore = true }) or "Couldn't undo that deletion.")
        for i=2,#items do giveBack(i) end
    end
    -- Each leader's restored members rejoin its group in requests of up to 255 children, one at a time.
    local groups={}
    local function rejoin()
        local group=table.remove(groups,1)
        if not group then settle();return end
        local targets={{spawn=group.leader}}
        for n,i in ipairs(group.members) do targets[n+1]={spawn=items[i].transaction.createdSpawn} end
        local settled=false
        local function outcome(tx,status)
            if settled then return end
            if status=="unknown" and not tx.finished then waiting(group.members);return end
            if status~="confirmed" and status~="unknown" and status~="rejected" and status~="cancelled" then return end
            settled=true
            -- Joining can recreate an object: selecting it again needs this identity.
            local joined={}
            for _,r in ipairs(status=="confirmed" and tx.records or {}) do joined[r.spawn]=r.guid end
            self:Batch(function()
                for _,i in ipairs(group.members) do
                    local transaction=items[i].transaction
                    transaction.createdGuid=joined[transaction.createdSpawn] or transaction.createdGuid
                    if status=="confirmed" then restored(i)
                    else partial(i,tx.reason or self:FirstFailure(tx.rows)) end
                end
            end)
            rejoin()
        end
        local attach,why=EditMode.ObjectEditing.Edit({targets=targets},{action="GroupAdd"},outcome)
        if not attach and not settled then
            settled=true
            self:Batch(function()
                for _,i in ipairs(group.members) do partial(i,why or "The objects are back, but not as a group.") end
            end)
            rejoin()
        end
    end
    local answered=false
    local operation,reason=EditMode.ObjectEditing.Edit(nil,{action="Create",fields=fields,values=values,
        restore=true,historyReplay=true},function(tx,status)
        if answered or status=="applied" then return end
        if status=="unknown" and not tx.finished then
            local indices={};for i in ipairs(items) do indices[i]=i end
            waiting(indices);return
        end
        if status~="confirmed" and status~="unknown" and status~="rejected" and status~="cancelled" then return end
        answered=true
        self:Batch(function()
            if status=="confirmed" then
                -- The records of a whole restore are its objects, in request order. Any other
                -- number of them cannot be told apart.
                local byLeader,records={},tx.records and #tx.records==#items and tx.records or {}
                for i,item in ipairs(items) do
                    local record=records[i]
                    local transaction=item.transaction
                    transaction.spawnSucceeded,transaction.createdSpawn=true,record and record.spawn
                    transaction.createdGuid=record and record.guid
                    local leader=item.action.groupLeader
                    if leader and transaction.createdSpawn then
                        local group=byLeader[leader]
                        if not group or #group.members>=255 then
                            group={leader=leader,members={}};byLeader[leader]=group;groups[#groups+1]=group
                        end
                        group.members[#group.members+1]=i
                    else restored(i) end
                end
            elseif status=="unknown" then
                -- A request applied in one call stops at the first create that failed: the objects
                -- before it were created, it may have been (a record with no GUID), and the rest
                -- were not attempted. A paged job (its reply counts objects) is worked out from its
                -- records instead. Whether the created ones were saved is not reported, so they and
                -- the failed ones stay unconfirmed. Any other final unknown leaves every object
                -- unknown.
                local made
                if tx.reason=="Partial" and tx.total then made=madeByJob(tx,values)
                elseif tx.reason=="Partial" and tx.records then
                    local count=#tx.records
                    if count==0 or not zero(tx.records[count].guid) then count=count+1 end
                    made={}
                    for i=1,count do made[i]=true end
                end
                local unknown,rest={},{}
                for i in ipairs(items) do
                    local list=(not made or made[i]) and unknown or rest
                    list[#list+1]=i
                end
                unconfirmed(unknown)
                for _,i in ipairs(rest) do giveBack(i) end
            elseif self.RetryEach[tx.statusCode] then
                again=true
                for i in ipairs(items) do giveBack(i) end
            else refused(tx.reason) end
        end)
        rejoin()
    end)
    for _,item in ipairs(items) do
        if not item.transaction.finished then item.transaction.operation=operation end
    end
    if not operation and not answered then
        answered=true
        self:Batch(function() refused(reason or "command unavailable",reason or "command unavailable") end)
        settle()
    end
    return true
end

function EditMode.HandleDeleteUndoLink(link)
    local token = type(link) == "string" and link:match("^epsiloneditmode_delete_undo:([^|]+)$")
    if not token then return false end
    local action = EditMode.DeleteUndo.actions[token]
    if not action then
        EditMode.DeleteUndo:Chat("That deletion Undo is no longer available.")
        return true
    end
    return EditMode.DeleteUndo:Restore(token, action)
end

function EditMode.DeleteSpawn(spawn, record, finished, quiet)
    spawn = spawn and tostring(spawn) or nil
    if not spawn then return false end
    local snapshot = EditMode.DeleteUndo:GetRecord(spawn, record)
    local context=EditMode.GetOperationContext()
    local identityWorld=tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0
    local nearby=EditMode.NearbyObjects
    local deletedGuid=nearby and nearby.KnownGuid and nearby.KnownGuid(spawn,context)
    -- Undo selects it again only if it was selected when the player asked to delete it.
    local wasSelected=EditMode.DeleteUndo:Selected(spawn)
    EditMode.DeleteUndo.pendingDeletes=EditMode.DeleteUndo.pendingDeletes or {}
    local key=context.."|"..spawn
    if EditMode.DeleteUndo.pendingDeletes[key] then return false end
    local transaction={spawn=spawn,context=context,status="queued"}
    EditMode.DeleteUndo.pendingDeletes[key]=transaction
    local function completed(success, messages,operation)
        if transaction.finished then return end
        transaction.operation=operation or transaction.operation
        if operation and operation.status=="unknown" then
            transaction.status="unknown"
            if operation.finished then
                -- Final: release the duplicate guard. A later Delete is the player's choice,
                -- never an automatic resend. Bulk owners report this once themselves.
                transaction.finished,transaction.outcomeUnknown=true,true
                EditMode.DeleteUndo.pendingDeletes[key]=nil
                if not quiet then Feedback.Warning("Deletion is unconfirmed. Check the world before deleting it again.") end
                if type(finished) == "function" then safecall(finished, false, messages, nil, true) end
                return
            end
            if not transaction.warned then
                transaction.warned=true
                Feedback.Warning("Deletion is unconfirmed. The same request is still being tracked.")
            end
            return
        end
        transaction.finished=true
        transaction.status=success and "confirmed" or "rejected"
        EditMode.DeleteUndo.pendingDeletes[key]=nil
        if success == false then
            Feedback.Error("Couldn't delete that object. "
                .. tostring(plainReason(EditMode.DeleteUndo:FirstFailure(messages) or (operation and operation.reason) or "command failed", operation)))
            if type(finished) == "function" then safecall(finished, false, messages) end
            return
        end
        if snapshot then snapshot.selected=wasSelected or nil end
        EditMode.DeleteUndo:ReportDeleted(snapshot, context, identityWorld, quiet)
        if transaction.ledGroup and not quiet then
            -- A group left with fewer than two members is removed.
            EditMode.DeleteUndo:Chat(transaction.handedTo and
                "The deleted object led a group. Its nearest remaining member now leads the group." or
                "The deleted object led a group, which was removed because fewer than two members were left.")
        end
        if EditMode.SpawnWithGrab then EditMode.SpawnWithGrab.OnDeleted(spawn, context) end
        if EditMode.NearbyObjects then EditMode.NearbyObjects.OnDeleted(spawn, context, deletedGuid) end
        if EditMode.IdentityCache then EditMode.IdentityCache.Forget(spawn, context, identityWorld) end
        if type(finished) == "function" then safecall(finished, true, messages, snapshot) end
    end
    local function onStatus(operation,status)
        if status=="unknown" then completed(false,operation.rows,operation)
        elseif status=="confirmed" then completed(true,operation.rows,operation)
        elseif status=="rejected" or status=="cancelled" then completed(false,operation.rows,operation) end
    end
    -- With LeaderSuccession a leader's group passes to its nearest remaining member.
    local operation,reason=EditMode.ObjectEditing.Edit({targets={{spawn=spawn}}},{action="Delete"},function(tx,status)
        if tx.records and tx.records[1] then snapshot=EditMode.DeleteUndo:Snapshot(tx.records[1]) end
        local before=tx.snapshot and tx.snapshot.records and tx.snapshot.records[1]
        transaction.ledGroup=tx.force and before and before.groupLeader==spawn or nil
        transaction.handedTo=tx.heirs and tx.heirs[spawn]
        onStatus(tx,status)
    end)
    transaction.operation=operation or transaction.operation
    if not operation and not transaction.finished then completed(false,{reason or "command unavailable"}) end
    return operation~=nil
end

-- Public single-object deletion entry point for EpsilonLib/ObjectMover consumers. Native editor
-- requests already arrive with an exact raw EPSILON_OBJ record and call DeleteSpawn directly; API
-- consumers carry the equivalent EpsilonLib GameObject object instead.
function EditMode.DeleteGameObject(object)
    if type(object) ~= "table" or object.isGroup or not object.guid then return false end
    if object.isDeleted then
        Feedback.Warning("That object has already been deleted.")
        return false
    end
    if type(object.CanEdit) == "function" and not object:CanEdit(true) then return false end
    return EditMode.DeleteSpawn(object.guid, object, function(success)
        if success then object.isDeleted = true end
    end)
end

-- ObjectMover exposes deletion through both EpsilonLib's object:Delete() method and its legacy
-- OPManagerCMD("gobject del") button. Route both single-object forms through the same acknowledged
-- snapshot path while leaving group deletion alone: a group cannot be restored from one object.
function EditMode.InstallDeleteMethodHooks()
    local GO = EpsilonLib and EpsilonLib.GameObject
    if GO and not EditMode.epsilonLibDeleteHookInstalled then
        local object = type(GO.GetSelected) == "function" and GO:GetSelected() or nil
        if not object and type(GO.GetLast) == "function" then object = GO:GetLast() end
        if not object and type(GO._create) == "function" then
            local ok, probe = pcall(GO._create)
            if ok then object = probe end
        end
        local meta = object and getmetatable(object)
        local methods = meta and meta.__index
        if type(methods) == "table" and type(methods.Delete) == "function" then
            EditMode.originalGameObjectDelete = methods.Delete
            methods.Delete = function(target)
                if type(target) == "table" and not target.isGroup and target.guid then
                    EditMode.DeleteGameObject(target)
                    return
                end
                return EditMode.originalGameObjectDelete(target)
            end
            EditMode.epsilonLibDeleteHookInstalled = true
        end
    end

    if not EditMode.objectMoverDeleteHookInstalled and type(_G.OPManagerCMD) == "function" then
        EditMode.originalOPManagerCMD = _G.OPManagerCMD
        _G.OPManagerCMD = function(mainCommand, text, groupCheck, ...)
            local command = tostring(mainCommand or "")
            if text ~= nil and tostring(text) ~= "" then command = command .. " " .. tostring(text) end
            command = command:lower():gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
            if not groupCheck and (command == "gobject del" or command == "gobject delete") then
                local selected = GO and type(GO.GetSelected) == "function" and GO:GetSelected() or nil
                if type(selected) == "table" and not selected.isGroup and selected.guid then
                    EditMode.DeleteGameObject(selected)
                    return
                end
            end
            return EditMode.originalOPManagerCMD(mainCommand, text, groupCheck, ...)
        end
        EditMode.objectMoverDeleteHookInstalled = true
    end
end

local whenAwake = EditMode.WhenAwake or function(fn) fn() end
whenAwake(EditMode.InstallDeleteMethodHooks)


-- Undo belongs to the operation layer, including builds without catalogue cells.
local function InstallUndoLinkHandler()
    if EditMode.deleteUndoLinkHandlerInstalled or type(ChatFrame_OnHyperlinkShow) ~= "function" then return end
    local original = ChatFrame_OnHyperlinkShow
    ChatFrame_OnHyperlinkShow = function(frame, link, text, button, ...)
        local chatLinkClick = (type(IsModifiedClick) == "function" and IsModifiedClick("CHATLINK"))
            or (type(IsShiftKeyDown) == "function" and IsShiftKeyDown())
        if button == "LeftButton" and not chatLinkClick
            and EditMode.HandleDeleteUndoLink(link) then return end
        return original(frame, link, text, button, ...)
    end
    EditMode.deleteUndoLinkHandlerInstalled = true
end
whenAwake(InstallUndoLinkHandler)
