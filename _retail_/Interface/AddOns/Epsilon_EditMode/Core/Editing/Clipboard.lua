local _, EditMode = ...
-- Shared selected-object operations used by both release profiles.
local Feedback = EditMode.Feedback
-- A code in plain words (EditMode.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if EditMode.ReasonText then return EditMode.ReasonText(reason, context, rest) end
    return reason
end
local function curPhase() return (C_Epsilon and C_Epsilon.GetPhaseId and tonumber(C_Epsilon.GetPhaseId())) or 0 end
local function safecall(fn, ...) local ok, err = pcall(fn, ...); if not ok then geterrorhandler()(err) end end
local POSE_KEYS = {"x", "y", "z", "rx", "ry", "rz", "scale"}
local function finite(value)
    value = tonumber(value)
    if not value or value ~= value or math.abs(value) == math.huge then return nil end
    return value
end
-- The character's position and map, as C_Epsilon reports them; nil when it can't say.
local function Position()
    if not (C_Epsilon and type(C_Epsilon.GetPosition) == "function") then return nil end
    local ok, x, y, z, map = pcall(C_Epsilon.GetPosition)
    if not ok then return nil end
    return finite(x), finite(y), finite(z), tonumber(map)
end
local function curMap() return select(4, Position()) end
local function copyGuid(guid)
    if type(guid) ~= "table" or guid[1] == nil then return nil end
    return { guid[1], guid[2], guid[3], guid[4] }
end
-- The exact pose a paste at the copied location goes back to. A record read from legacy text is
-- rounded, so without an exact one the copy is made where the source stands when pasted.
local function ExactPose(spawn)
    local session = EditMode.Session
    -- A released edit may still have its old observation until the reply arrives.
    -- Without a settled pose, paste copies the source where it stands instead.
    if session and session.HasPending and session:HasPending(spawn) then return nil end
    local observed = session and session.observations and session.observations[spawn]
    if not observed or observed.rounded or not EditMode.ContextMatches(observed.context) then return nil end
    local pose = {}
    for _, key in ipairs(POSE_KEYS) do
        local value = tonumber(observed[key])
        if not value or value ~= value or math.abs(value) == math.huge then return nil end
        pose[key] = value
    end
    return pose
end
-- The session's settled exact record of spawn (no edit of it waiting for its reply, its pose not
-- rounded text), or nil.
local function ExactRecord(spawn)
    local session = EditMode.Session
    if session and session.HasPending and session:HasPending(spawn) then return nil end
    local observed = session and session.observations and session.observations[spawn]
    if not observed or observed.rounded or observed.partial or observed.cached
        or type(observed.guid) ~= "table" or not EditMode.ContextMatches(observed.context) then return nil end
    return observed
end

-- A copy that outlives its originals, held in memory with the clipboard and nowhere else: what a
-- Create needs to make each record again (entry, exact pose, tint or overlay colour, spell and
-- animation), in the copy's order, and the phase and map it was copied in. Visibility and
-- collision go back to their defaults, as the server's own copy leaves them. portable: copied
-- where this character can build, so it may be pasted anywhere they can; any other copy pastes
-- only where it was made, as before. Nil when a record can't be read that way.
function EditMode.Clipboard:Snapshot(records)
    local undo = EditMode.DeleteUndo
    if type(records) ~= "table" or not records[1] or not (undo and undo.Snapshot and undo.RestoreValues) then return nil end
    local members = {}
    for i, record in ipairs(records) do
        if type(record) ~= "table" or type(record.guid) ~= "table" then return nil end
        local snapshot = undo:Snapshot(record)
        if not snapshot then return nil end
        for _, key in ipairs(POSE_KEYS) do
            local value = finite(record[key])
            if not value then return nil end
            snapshot[key] = value
        end
        local animation = finite(snapshot.animation)
        snapshot.animation = animation and animation > 0 and animation or nil
        snapshot.restoreSpawn, snapshot.visibility, snapshot.collision = nil, nil, nil
        local values, fields = undo:RestoreValues(snapshot)
        values.restoreSpawn = nil
        members[i] = { values = values, fields = fields }
    end
    local permission = EditMode.BuildPermission
    return { members = members, phase = curPhase(), map = curMap(),
        portable = permission ~= nil and permission.CanBuildHere() == true }
end

-- Takes a single object's snapshot: the session's exact record of it, else one read of it. Waits
-- while an edit of it has not been answered. Without a record the copy pastes only where it was
-- made.
function EditMode.Clipboard:KeepSnapshot(source, tries)
    if self.source ~= source or source.snapshot or source.phase ~= curPhase() then return end
    local session = EditMode.Session
    if session and session.HasPending and session:HasPending(source.spawn) then
        tries = (tries or 0) + 1
        if tries <= 20 and C_Timer and C_Timer.After then
            C_Timer.After(.25, function() self:KeepSnapshot(source, tries) end)
        end
        return
    end
    local exact = ExactRecord(source.spawn)
    if exact and tonumber(exact.entry) == tonumber(source.entry) then
        source.snapshot = self:Snapshot({ exact })
        if source.snapshot then source.guid = source.guid or copyGuid(exact.guid); return end
    end
    local editing = EditMode.ObjectEditing
    if not (editing and editing.Query) then return end
    editing.Query({ targets = { { spawn = source.spawn, guid = source.guid } } }, function(read, status)
        local record = status == "confirmed" and read and read.records and read.records[1]
        if self.source ~= source or source.snapshot or not record or source.phase ~= curPhase()
            or tostring(record.spawn) ~= source.spawn or tonumber(record.entry) ~= tonumber(source.entry)
            or (source.guid and not EditMode.ObjectRecords.SameGuid(source.guid, record.guid)) then return end
        source.snapshot = self:Snapshot({ record })
        if source.snapshot then source.guid = source.guid or copyGuid(record.guid) end
    end)
end

local function Portable(source)
    return source ~= nil and source.snapshot ~= nil and source.snapshot.portable == true
end
-- Whether the copy was made on the map the character is on now (true when either map is unknown).
local function SameMap(source)
    local copied, map = source.snapshot and source.snapshot.map or source.map, curMap()
    return copied == nil or map == nil or copied == map
end
-- Whether the client holds every original now (the runtime's own check), by its newest known
-- identity: an edit since the copy can have recreated it. A server copy makes its copies where the
-- originals stand, and only copies the client holds can be picked up. True when the runtime can't say.
local function OriginalsLoaded(source)
    local check = _G.EpsilonEditMode_ObjectResident
    local world = tonumber(_G.EPSILON_EDIT_MODE_BRIDGEWORLD)
    if type(check) ~= "function" or not world then return true end
    local observations = EditMode.Session and EditMode.Session.observations or {}
    for _, original in ipairs(source.members or { source }) do
        local observed = original.spawn and observations[original.spawn]
        local guid = observed and EditMode.ContextMatches(observed.context) and observed.guid or original.guid
        if type(guid) == "table" and guid[1] then
            local ok, answer = pcall(check, world, guid[1], guid[2], guid[3], guid[4])
            if ok and answer ~= nil and tonumber(answer) ~= 1 then return false end
        end
    end
    return true
end
EditMode.Clipboard.Portable, EditMode.Clipboard.SameMap, EditMode.Clipboard.CurrentMap = Portable, SameMap, curMap

function EditMode.CopySelection()
    if InCombatLockdown and InCombatLockdown() then return false end
    if not (EditMode.IsEditMode() or EditMode.LiteMode.IsToolsActive()) then return false end
    if EditMode.Clipboard.paste or EditMode.Clipboard.copying or EditMode.Clipboard.adopting or EditMode.HasPendingAdoption() then
        Feedback.Warning("Finish the current placement before copying another object.")
        return false
    end
    if EditMode.SelectionClipboard and EditMode.SelectionClipboard.IsAssembly() then
        return EditMode.SelectionClipboard.Copy()
    end
    if EditMode.GroupEditing and EditMode.GroupEditing.BlockSingleObjectAction() then return false end
    if EditMode.IsResolving() then
        local generation = EditMode.GetSelectionToken()
        if EditMode.RequestHoveredCopy and generation > 0 then
            EditMode.Clipboard.pendingCopyGen = generation
            Feedback.Info("Copy queued while the selected object is identified.")
            return true
        end
        Feedback.Warning("Wait for the current object operation to finish before copying.")
        return false
    end
    local spawn = EditMode.GetCurrentSpawn()
    if spawn then
        local target = EditMode.LiteActions and EditMode.LiteActions.Target()
        if not target or target.spawn ~= spawn then
            Feedback.Info("Select a gameobject in the current phase before copying it.")
            return false
        end
        return EditMode.Clipboard:Save(spawn)
    end
    if EditMode.IsEditMode() and EditMode.RequestHoveredCopy then return EditMode.RequestHoveredCopy() end
    Feedback.Info("Select a gameobject before copying it.")
    return false
end

function EditMode.Clipboard:Record(spawn, fallback)
    if not spawn then return nil end
    spawn = tostring(spawn)
    local d = OPLastSelectedObjectData
    local selectedMatches = d and d[1] ~= nil and tostring(d[1]) == spawn
    local entry = selectedMatches and tonumber(d[2])
        or (EditMode.GetCurrentSpawn() == spawn and tonumber(EPSILON_EDIT_MODE_SELENTRY))
        or (fallback and tonumber(fallback.entry))
    local x, y, z, name, fileID
    if selectedMatches then
        x, y, z = tonumber(d[5]), tonumber(d[6]), tonumber(d[7])
        name, fileID = d[3], tonumber(d[4])
    end
    if not (x and y and z) and EditMode.Session then
        local observed = EditMode.Session.observations[spawn]
        if observed and EditMode.ContextMatches(observed.context) then
            x, y, z = observed.x, observed.y, observed.z
            entry, name = entry or observed.entry, name or observed.name
            fileID = fileID or tonumber(observed.fileID)
        end
    end
    if not (x and y and z) and fallback then
        x, y, z = tonumber(fallback.x), tonumber(fallback.y), tonumber(fallback.z)
    end
    if not entry then return nil end
    local observed = EditMode.Session and EditMode.Session.observations and EditMode.Session.observations[spawn]
    return {
        spawn = spawn, entry = entry, phase = curPhase(), map = curMap(), fileID = fileID or (fallback and tonumber(fallback.fileID)),
        x = x, y = y, z = z, name = name, pose = ExactPose(spawn),
        guid = observed and EditMode.ContextMatches(observed.context) and copyGuid(observed.guid) or nil,
    }
end

function EditMode.Clipboard:Save(spawn, fallback, label)
    local record = self:Record(spawn, fallback)
    if not record then
        Feedback.Error("Couldn't copy that object. Select it again and retry.")
        return false
    end
    self.source = record
    self.pendingCopyGen = nil
    self:KeepSnapshot(record)
    if PlaySound then PlaySound(856) end
    Feedback.Success("Copied " .. EditMode.ObjectRecords.Name(record, label or "object"))
    return true
end

function EditMode.Clipboard:FirstCommandFailure(messages)
    if type(messages) ~= "table" then return nil end
    for i = 1, #messages do
        local rows = messages[i]
        if type(rows) == "string" then return rows end
        if type(rows) == "table" and rows[1] then return tostring(rows[1]) end
    end
    return nil
end

function EditMode.Clipboard:FailPaste(transaction, reason)
    if self.paste ~= transaction then return end
    if transaction.operation and transaction.operation.status=="unknown" then
        return self:MarkPasteUnknown(transaction, reason)
    end
    self.paste = nil
    if EditMode.SetPendingAdoption then
        EditMode.SetPendingAdoption(false,transaction.ownerToken)
    end
    Feedback.Error("Couldn't paste. " .. tostring(plainReason(reason, transaction.operation) or "Try again."))
end

function EditMode.Clipboard:InvalidatePasteHistory(transaction)
    if transaction.historyInvalidated or not EditMode.ContextMatches(transaction.context) then return end
    local history = EditMode.History
    if history and history.Invalidate then
        transaction.historyInvalidated = true
        history:Invalidate("History cleared after creating an object. Creation cannot be undone here.")
    end
end

function EditMode.Clipboard:MarkPasteUnknown(transaction, reason)
    if self.paste~=transaction then return end
    -- A sent copy can create an object even without a final reply, so the old history is unsafe.
    if transaction.operation then self:InvalidatePasteHistory(transaction) end
    transaction.status="unknown"
    local operation=transaction.operation
    if operation and operation.finished and not operation.inFlight then
        -- A finished operation reports nothing more, so this unknown outcome is final.
        -- Release the paste and its adoption lease instead of holding them until a phase change.
        self.paste=nil
        if EditMode.SetPendingAdoption then EditMode.SetPendingAdoption(false,transaction.ownerToken) end
        Feedback.Warning("The server didn't confirm the paste. Check the world before pasting again.")
        return
    end
    if transaction.unconfirmedReported then return end
    transaction.unconfirmedReported=true
    Feedback.Warning("Waiting for the server to confirm the paste.")
end

function EditMode.Clipboard:TryAdoptPaste(transaction)
    if self.paste~=transaction or not transaction.createdSpawn
        or not EditMode.ContextMatches(transaction.context) then return false end
    local cached=self.records and self.records[transaction.context.."|"..transaction.createdSpawn]
    if not cached or cached.serial<transaction.minimumObservation then return false end
    if cached.source then cached.record,cached.source=EditMode.CopyClipboardRecord(cached.source),nil end
    local record=cached.record
    self.paste=nil
    transaction.status="confirmed"
    EditMode.SetPendingAdoption(false,transaction.ownerToken)
    local Spawn=EditMode.Cat and EditMode.Cat.Spawn
    local foreground=not transaction.detached and (EditMode.IsEditMode() or EditMode.LiteMode.IsToolsActive())
        and EditMode.GetSelectionToken()==transaction.ownerToken
        and EPSILON_EDIT_MODE_PREVIEWACTIVE~=1
        and not (Spawn and Spawn.GetPreview and Spawn.GetPreview())
    if foreground then
        local inPlace=transaction.inPlace==true
        local adopted=EditMode.AdoptSpawn and EditMode.AdoptSpawn(record.spawn,record.entry,
            record.x,record.y,record.z,inPlace or nil,not inPlace,transaction.ownerToken,record,true)
        if adopted~=false and EditMode.AdoptSpawn then
            -- On the cursor, a cancel removes the copy (SelectionClipboard.WatchCarry).
            if not inPlace and EditMode.SelectionClipboard and EditMode.SelectionClipboard.WatchCarry then
                EditMode.SelectionClipboard.WatchCarry({record})
            end
            -- With housing sounds on, the cursor pickup plays retail's pickup sound instead.
            if EditMode.HousingSounds then EditMode.HousingSounds.Legacy(856) elseif PlaySound then PlaySound(856) end
            Feedback.Success(inPlace and (transaction.copiedLocation and "Pasted object at the copied location"
                or "Pasted object at the source's current location") or "Pasted object. Click to place")
        else Feedback.Warning("The object was pasted but couldn't be picked up.") end
    end
    return true
end

function EditMode.Clipboard:CompletePaste(transaction,success,messages,operation)
    if self.paste~=transaction then return end
    transaction.operation=operation or transaction.operation
    if operation and operation.status=="unknown" then
        return self:MarkPasteUnknown(transaction,operation.finished and "the server did not confirm the result."
            or "waiting for the command's final result.")
    end
    if success==false then
        return self:FailPaste(transaction,self:FirstCommandFailure(messages)
            or (operation and operation.reason))
    end
    -- Only the copy step's correlated result may name the created object. The source select's
    -- hyperlink is deliberately excluded, even when the copy returns no message rows.
    local created=operation and operation.createdSpawn
    if not created and type(messages)=="table" then
        created=EditMode.ExtractCreatedSpawnId(messages[2])
    end
    if not created then
        return self:MarkPasteUnknown(transaction,"the result did not identify one exact new object.")
    end
    transaction.createdSpawn=tostring(created)
    transaction.status="waiting_record"
    if self:TryAdoptPaste(transaction) then return end
    C_Timer.After(self.pasteTimeout,function()
        if self.paste==transaction and transaction.status=="waiting_record" then
            self:MarkPasteUnknown(transaction,"the new object's exact record did not arrive.")
        end
    end)
end

function EditMode.CopyClipboardRecord(record)
    local snapshot={}
    for k,value in pairs(record) do snapshot[k]=value end
    if type(record.raw)=="table" then
        snapshot.raw={}
        for k,value in pairs(record.raw) do snapshot.raw[k]=value end
    end
    return snapshot
end
-- The newest 128 records. The oldest is retired by advancing a head; the retired prefix is cut
-- once it is most of the list. A bulk publication (deferred) keeps each record in order but
-- copies only those still held when it ends (SettleClipboardRecords) or when a paste adopts one.
function EditMode.ObserveClipboardRecord(record,deferred)
    if type(record)~="table" or not record.spawn or not record.context
        or not EditMode.ContextMatches(record.context) then return end
    local Clipboard=EditMode.Clipboard
    Clipboard.records=Clipboard.records or {}
    Clipboard.recordOrder=Clipboard.recordOrder or {}
    if Clipboard.recordHeadOf~=Clipboard.recordOrder then Clipboard.recordHead,Clipboard.recordHeadOf=1,Clipboard.recordOrder end
    Clipboard.recordSerial=(Clipboard.recordSerial or 0)+1
    local key=record.context.."|"..tostring(record.spawn)
    local order,head=Clipboard.recordOrder,Clipboard.recordHead
    if not Clipboard.records[key] then order[#order+1]=key end
    if deferred then
        Clipboard.records[key]={serial=Clipboard.recordSerial,source=record}
        Clipboard.unsettled=true
    else Clipboard.records[key]={serial=Clipboard.recordSerial,record=EditMode.CopyClipboardRecord(record)} end
    while #order-head+1>128 do
        Clipboard.records[order[head]]=nil;head=head+1
    end
    if head>128 and head>#order/2 then
        local kept={};for i=head,#order do kept[#kept+1]=order[i] end
        order,head=kept,1
    end
    Clipboard.recordOrder,Clipboard.recordHead,Clipboard.recordHeadOf=order,head,order
    if Clipboard.paste then Clipboard:TryAdoptPaste(Clipboard.paste) end
end
function EditMode.SettleClipboardRecords()
    local Clipboard=EditMode.Clipboard
    if not Clipboard.unsettled then return end
    Clipboard.unsettled=nil
    local order=Clipboard.recordOrder or {}
    for i=Clipboard.recordHeadOf==order and Clipboard.recordHead or 1,#order do
        local held=Clipboard.records[order[i]]
        if held and held.source then held.record,held.source=EditMode.CopyClipboardRecord(held.source),nil end
    end
end

-- toCursor is for gestures that pick the copy up (Shift + Grab), whatever the paste setting says.
function EditMode.PasteClipboard(toCursor)
    if InCombatLockdown and InCombatLockdown() then return false end
    if EditMode.GroupEditing and EditMode.GroupEditing.request then return false end
    if EPSILON_EDIT_MODE_MULTIBUSY == 1 then return false end
    if not (EditMode.IsEditMode() or EditMode.LiteMode.IsToolsActive()) then return false end
    local Clipboard = EditMode.Clipboard
    local source = Clipboard.source
    if not source then
        Feedback.Warning("Copy an object before pasting.")
        return false
    end
    -- A copy stays on the clipboard through phase and map changes. Only a portable one pastes elsewhere.
    local here = source.phase == curPhase() and SameMap(source)
    if not here and not Portable(source) then
        Feedback.Warning(source.phase ~= curPhase() and "The copied object belonged to another phase; copy it again here."
            or "The copied object is on another map; copy it again here.")
        return false
    end
    if Clipboard.paste or Clipboard.copying or Clipboard.adopting or EditMode.HasPendingAdoption() or EditMode.IsResolving() then
        Feedback.Warning("Wait for the current object operation to finish before pasting.")
        return false
    end
    if EPSILON_EDIT_MODE_CARRYACTIVE == 1 or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 then
        Feedback.Warning("Place or cancel the object already on the cursor before pasting.")
        return false
    end

    local GO = EpsilonLib and EpsilonLib.GameObject
    if GO and type(GO.CanSpawn) == "function" then
        local okPermission, allowed = pcall(GO.CanSpawn, false)
        if okPermission and not allowed then
            Feedback.Error("You do not have permission to paste objects in this phase.")
            return false
        end
    end

    local inPlace = toCursor ~= true and EditMode.db ~= nil and EditMode.db.pasteAtCopiedLocation == true
    -- Elsewhere, or where the server can't copy the originals for the cursor (the client doesn't
    -- hold them), a portable copy is made again from its snapshot.
    if Portable(source) and not (here and OriginalsLoaded(source)) then
        return Clipboard:PasteSnapshot(source, inPlace and SameMap(source))
    end
    if source.members then return EditMode.SelectionClipboard.Paste(inPlace) end

    local pose = inPlace and source.pose or nil
    local transaction = {
        source = source,
        sourceSpawn = source.spawn,
        entry = source.entry,
        phase = source.phase,
        x = source.x, y = source.y, z = source.z,
        started = GetTime(),
        context = EditMode.GetOperationContext(), ownerToken = EditMode.GetSelectionToken(),
        minimumObservation = (Clipboard.recordSerial or 0) + 1, inPlace = inPlace,
        copiedLocation = pose ~= nil,
    }
    Clipboard.paste = transaction
    if EditMode.SetPendingAdoption then
        EditMode.SetPendingAdoption(true,transaction.ownerToken)
    end

    local function onStatus(operation,status)
        if status=="rejected" and Clipboard:FallBack(transaction,operation) then return end
        if status=="unknown" then Clipboard:CompletePaste(transaction,false,operation.rows,operation)
        elseif status=="confirmed" then Clipboard:CompletePaste(transaction,true,operation.rows,operation)
        elseif status=="rejected" or status=="cancelled" then
            Clipboard:CompletePaste(transaction,false,operation.rows,operation)
        end
    end
    local operation,reason=EditMode.ObjectEditing.Edit({targets={{spawn=transaction.sourceSpawn}}},
        {action="Copy",fields=pose and 7 or 0,values={pose or {}}},function(tx,status)
            if tx.records then for _,r in ipairs(tx.records) do EditMode.ObserveClipboardRecord(r) end end
            onStatus(tx,status)
        end)
    transaction.operation=operation or transaction.operation
    if not operation and Clipboard.paste==transaction then Clipboard:FailPaste(transaction,reason) end
    return true
end

-- Refusals of a server copy, before it made anything, that say only that its originals could not
-- be read as they were copied: out of range or gone (Missing), changed since (Stale), or a read
-- that did not name them. A refusal for permission or a cancelled paste is not one.
local UNREADABLE = { Missing = true, Stale = true, ["identity-mismatch"] = true, ["invalid-guid"] = true }
function EditMode.Clipboard:CopyUnreadable(transaction, operation)
    if not operation or operation.status ~= "rejected" or transaction.applied
        or (operation.confirmedCount or 0) > 0 then return false end
    local code = operation.statusCode or operation.reason
    -- The paste's own check found the originals changed since they were copied.
    if code == "stale" then return transaction.sourcesChanged == true end
    return UNREADABLE[code] == true
end

-- A server copy refused that way: a portable copy is made again from its snapshot instead. True
-- when the snapshot took the paste over.
function EditMode.Clipboard:FallBack(transaction, operation)
    local source = transaction.source
    if self.paste ~= transaction or transaction.detached or not Portable(source)
        or (InCombatLockdown and InCombatLockdown()) or not self:CopyUnreadable(transaction, operation)
        or not EditMode.ContextMatches(transaction.context) or EditMode.GetSelectionToken() ~= transaction.ownerToken then
        return false
    end
    self.paste = nil
    EditMode.SetPendingAdoption(false, transaction.ownerToken)
    self:PasteSnapshot(source, transaction.inPlace == true and SameMap(source))
    return true
end

-- Makes a portable copy again from its snapshot, with Create. At the copied location (inPlace)
-- every member goes back to its exact pose and stays selected. Otherwise the whole copy moves so
-- its first member (a saved group's leader) stands where the character stands, every member
-- keeping its offset and turn, and goes to the cursor as a server copy does. Members that need
-- the same fields go in one request, and every request joins the paste's one Undo step. Like an
-- undone deletion, the copies don't get the originals' teleport settings or saved state.
function EditMode.Clipboard:PasteSnapshot(source, inPlace)
    local members = source.snapshot.members
    local multi = source.members ~= nil
    if multi then
        local most = EditMode.MultiSelection and EditMode.MultiSelection.Limit() or 32
        if #members > most then
            Feedback.Warning(("This selection has more than %d objects, the most Edit Mode can select at once."):format(most))
            return false
        end
    end
    local dx, dy, dz = 0, 0, 0
    if not inPlace then
        local x, y, z = Position()
        if not (x and y and z) then
            Feedback.Warning("Your position isn't known yet. Try again.")
            return false
        end
        local lead = members[1].values
        dx, dy, dz = x - lead.x, y - lead.y, z - lead.z
    end
    local batches, byFields = {}, {}
    for i, member in ipairs(members) do
        local batch = byFields[member.fields]
        if not batch then
            batch = { fields = member.fields, indices = {}, values = {} }
            byFields[member.fields], batches[#batches + 1] = batch, batch
        end
        local value = {}
        for key, v in pairs(member.values) do value[key] = v end
        value.x, value.y, value.z = value.x + dx, value.y + dy, value.z + dz
        batch.indices[#batch.indices + 1], batch.values[#batch.values + 1] = i, value
    end
    local session = EditMode.Session
    local transaction = {
        source = source, fromSnapshot = true, inPlace = inPlace, copiedLocation = inPlace, started = GetTime(),
        context = EditMode.GetOperationContext(), world = session and session.world,
        ownerToken = EditMode.GetSelectionToken(), revision = tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0,
        minimumObservation = (self.recordSerial or 0) + 1, records = {}, placementBatch = {},
    }
    self.paste = transaction
    EditMode.SetPendingAdoption(true, transaction.ownerToken)
    self:SendSnapshotBatch(transaction, batches, 1)
    local wire = EditMode.ObjectServiceWire
    if multi and transaction.operation and self.paste == transaction and wire and #members > wire.MaxTargets then
        Feedback.Info((inPlace and "Pasting %d objects." or "Pasting %d objects. They follow your cursor when the paste finishes."):format(#members))
    end
    return transaction.operation ~= nil
end

-- The copies the snapshot paste has made so far, in the copy's order.
local function madeCopies(transaction)
    local made = {}
    for i = 1, #transaction.source.snapshot.members do
        if transaction.records[i] then made[#made + 1] = transaction.records[i] end
    end
    return made
end
local function release(Clipboard, transaction)
    if Clipboard.paste == transaction then Clipboard.paste = nil end
    EditMode.SetPendingAdoption(false, transaction.ownerToken)
end
-- A paste that stops short of its last request removes the copies it made, so nothing is left half pasted.
local function removeMade(transaction)
    local made = madeCopies(transaction)
    local S = EditMode.SelectionClipboard
    if made[1] and S and S.RemoveCopies then S.RemoveCopies(made) end
end

function EditMode.Clipboard:SendSnapshotBatch(transaction, batches, index)
    local batch = batches[index]
    local single = transaction.source.members == nil
    local operation, reason = EditMode.ObjectEditing.Edit(nil, { action = "Create", fields = batch.fields,
        values = batch.values, placementBatch = transaction.placementBatch }, function(tx, status)
        if status == "applied" then transaction.applied = true; return end
        if single then
            -- One object ends as a server copy of it does, and goes to the cursor the same way.
            if tx.records then for _, r in ipairs(tx.records) do EditMode.ObserveClipboardRecord(r) end end
            if status == "unknown" or status == "confirmed" or status == "rejected" or status == "cancelled" then
                self:CompletePaste(transaction, status == "confirmed", tx.rows, tx)
            end
            return
        end
        self:SnapshotBatchDone(transaction, batches, index, tx, status)
    end)
    transaction.operation = operation or transaction.operation
    if not operation and self.paste == transaction then
        self:FailPaste(transaction, reason)
        removeMade(transaction)
    end
end

function EditMode.Clipboard:SnapshotBatchDone(transaction, batches, index, tx, status)
    if self.paste ~= transaction then return end
    transaction.operation = tx
    if status == "unknown" then
        transaction.status = "unknown"
        if tx.finished and not tx.inFlight then
            -- Final: copies may exist, so creation history is unsafe. Nothing is retried.
            self:InvalidatePasteHistory(transaction)
            release(self, transaction)
            Feedback.Warning("Paste is unconfirmed. Check the world before pasting again; no copies will be retried.")
            return
        end
        if not transaction.warned then
            transaction.warned = true
            Feedback.Warning("Waiting for the server to confirm the paste.")
        end
        return
    end
    if status == "rejected" or status == "cancelled" then
        self:FailPaste(transaction, tx.reason)
        release(self, transaction)
        removeMade(transaction)
        return
    end
    if status ~= "confirmed" then return end
    local batch, records = batches[index], tx.records or {}
    local valid, seen = #records == #batch.values, {}
    for j, r in ipairs(records) do
        local value = batch.values[j]
        if not value or not r.spawn or seen[r.spawn] or type(r.guid) ~= "table"
            or tonumber(r.entry) ~= tonumber(value.entry) then valid = false
        else seen[r.spawn] = true end
    end
    if not valid then
        -- The confirmed request is finished, so its unidentified copies are a final outcome.
        transaction.status = "unknown"
        self:InvalidatePasteHistory(transaction)
        release(self, transaction)
        Feedback.Warning("The copies were made but couldn't all be selected. Check the world.")
        return
    end
    for j, r in ipairs(records) do transaction.records[batch.indices[j]] = r end
    if index < #batches then
        if transaction.detached or not EditMode.ContextMatches(transaction.context) then
            release(self, transaction)
            removeMade(transaction)
            return
        end
        self:SendSnapshotBatch(transaction, batches, index + 1)
        return
    end
    release(self, transaction)
    EditMode.SelectionClipboard.HandOff(transaction, transaction.records, transaction.inPlace)
end

function EditMode.CancelClipboardPaste(preserveSubmitted)
    local Clipboard = EditMode.Clipboard
    local transaction = Clipboard.paste
    if EditMode.SelectionClipboard then EditMode.SelectionClipboard.Interrupt() end
    Clipboard.pendingCopyGen = nil
    if not transaction then return end
    transaction.detached=true
    EditMode.SetPendingAdoption(false,transaction.ownerToken)
    if not preserveSubmitted and transaction.operation and EditMode.Transactions then
        if EditMode.InteractionLifecycle then
            EditMode.InteractionLifecycle.CancelOperation(transaction.operation,"Paste cancelled.")
        elseif transaction.operation.objectService then EditMode.ObjectEditing.Cancel(transaction.operation)
        else EditMode.Transactions:Cancel(transaction.operation,"Paste cancelled.") end
    end
    -- A finished operation has nothing left to report; only a sent request stays tracked.
    local operation=transaction.operation
    if Clipboard.paste==transaction and operation and operation.finished and not operation.inFlight then
        Clipboard.paste=nil
    end
end
