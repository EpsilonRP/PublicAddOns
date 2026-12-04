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
    return {
        spawn = spawn, entry = entry, phase = curPhase(), fileID = fileID or (fallback and tonumber(fallback.fileID)),
        x = x, y = y, z = z, name = name, pose = ExactPose(spawn),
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
    if not Clipboard.source then
        Feedback.Warning("Copy an object before pasting.")
        return false
    end
    if Clipboard.source.phase ~= curPhase() then
        Clipboard.source = nil
        Feedback.Warning("The copied object belonged to another phase; copy it again here.")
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
    if Clipboard.source.members then return EditMode.SelectionClipboard.Paste(inPlace) end

    local pose = inPlace and Clipboard.source.pose or nil
    local transaction = {
        sourceSpawn = Clipboard.source.spawn,
        entry = Clipboard.source.entry,
        phase = Clipboard.source.phase,
        x = Clipboard.source.x, y = Clipboard.source.y, z = Clipboard.source.z,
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
