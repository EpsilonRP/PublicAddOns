local _, EditMode = ...
local History, Deletes = EditMode.History, EditMode.DeleteUndo
if not History or not Deletes then return end
-- A code in plain words (EditMode.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if EditMode.ReasonText then return EditMode.ReasonText(reason, context, rest) end
    return reason
end

-- Restoring a deletion creates a new spawn GUID. Previous entries cannot keep
-- referring to the deleted identity, so deletion starts a fresh history chain.
-- A bulk delete passes one table as its quiet flag. Every object that request
-- confirms joins one entry, so Undo and Redo cover the whole request.
-- links finds a chat link's entry while history keeps it; linked remembers that a token had one,
-- so a link whose entry history has since dropped still answers as before. Only history holds an
-- entry: one it dropped (a bulk deletion holds every object's record) can go.
local links = setmetatable({}, { __mode = "v" })
local linked = {}

local function describe(entry)
    local count = #entry.items
    if entry.placement then
        local copied = entry.duplicateId ~= nil
        if count == 1 then
            entry.label = copied and "Copy object" or "Place object"
            entry.undoText, entry.redoText = "Remove placed object", "Put placed object back"
        else
            entry.label = (copied and "Copy %d objects" or "Place %d objects"):format(count)
            entry.undoText = ("Remove %d placed objects"):format(count)
            entry.redoText = ("Put %d placed objects back"):format(count)
        end
    elseif count == 1 then
        entry.label, entry.undoText, entry.redoText = "Delete object", "Restore deleted object", "Delete restored object"
    else
        entry.label = ("Delete %d objects"):format(count)
        entry.undoText = ("Restore %d deleted objects"):format(count)
        entry.redoText = ("Delete %d restored objects"):format(count)
    end
end

-- A bulk step that stops partway names its progress. Running it again resumes
-- with the objects that are left, so finished objects are never sent twice.
local function progress(entry, restored, reason, context)
    local count, finished = #entry.items, 0
    context = context or (restored and { restore = true } or nil)
    if count < 2 then return plainReason(reason, context) end
    for _, item in ipairs(entry.items) do
        if (item.restored == true) == restored then finished = finished + 1 end
    end
    if finished == 0 then return plainReason(reason, context) end
    return ("%s %d of %d objects. %s"):format(restored and "Restored" or "Deleted", finished, count,
        tostring(plainReason(reason, context, true) or ""))
end

-- Redo's delete chunks stay requests the server applies in one call. Such a request checks every
-- object before it changes any and reports in item order, which the per-object fallback relies on.
-- A paged job (more than PagedMinimum objects) carries on past a changed object and reports counts
-- only, which would leave the objects it did delete without Undo or Removed-list entries.
local function unpagedLimit(limit)
    local service = EditMode.ObjectService
    local paged = service and tonumber(service.PagedMinimum)
    return paged and math.min(limit, paged) or limit
end
-- The most objects of Undo's next restore. It can be paged: the job checks every object before it
-- makes any, and its result lists the objects it made, in order (RestoreBatch works out one that
-- ends Partial). A server without paged jobs makes a batch in one call, so it stays small.
-- newer is how many of the step's objects are newer than the batch. The server's limit, when it is
-- what ended the archive, is usually a power of two (1,024 once, now 16,384), so no batch crosses
-- one: the next batch's newest object is then the first one missing, which is tried first.
local function restoreLimit(newer)
    local single = unpagedLimit(Deletes.RestoreBatchSize)
    local service, W = EditMode.ObjectService, EditMode.ObjectServiceWire
    local paged = service and service.PagedMinimum and service.Feature and W and service:Feature(W.Feature.PagedJobs)
    local size, edge = paged and math.max(single, Deletes.RestoreJobSize or single) or single, 1024
    while edge <= newer do edge = edge * 2 end
    return math.min(size, edge - newer)
end
-- Looking for the object a refused batch was refused for, each further refusal is another error on
-- the player's screen. At most this many more are spent on finding one object.
local SearchRefusals = 2
-- How many suspects this many requests are enough to search, when at most refusals of them may be
-- refused. A refused batch narrows the search to its own objects, and an object refused on its own
-- ends it.
local function searchable(requests, refusals)
    if requests < 1 then return 0 end
    if refusals < 2 then return requests end
    return math.max(1, searchable(requests - 1, refusals - 1)) + searchable(requests - 1, refusals)
end
-- How many of the suspects the next request asks for: as many as still lets the search keep to its
-- refusals, in as few requests as that allows. Never all of them, unless only one is left.
local function searchSize(suspects, refusals)
    local requests = 1
    while searchable(requests, refusals) < suspects do requests = requests + 1 end
    return refusals < 2 and 1 or math.max(1, searchable(requests - 1, refusals - 1))
end

-- The objects a step brought back that were selected when they went are selected again, the way a
-- paste selects its copies. Their new identities come from the restore's reply. Objects that were
-- not selected stay unselected, and a step with none selected leaves the selection alone.
-- What the player selected or picked up while the step ran is theirs: a selection that changed since
-- it started, or a carry, adoption or drag in hand, is left alone.
local function selectionAtStart()
    return { revision = tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0,
        token = EditMode.GetSelectionToken and EditMode.GetSelectionToken() or 0 }
end
local function selectionUntouched(entry)
    local start = entry.selectionStart
    if not start or start.revision ~= (tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0) or
        start.token ~= (EditMode.GetSelectionToken and EditMode.GetSelectionToken() or 0) then return false end
    if EPSILON_EDIT_MODE_DRAGGING == 1 or EPSILON_EDIT_MODE_CARRYACTIVE == 1 or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 then return false end
    if EditMode.HasPendingAdoption and EditMode.HasPendingAdoption() then return false end
    local actions = EditMode.InspectorActions
    return not (actions and actions.adoption)
end
local function reselect(entry)
    local actions = EditMode.InspectorActions
    if not (actions and actions.BeginAdoption) then return end
    if not selectionUntouched(entry) then return end
    local records, restores = {}, Deletes.restoreOperations or {}
    for _, item in ipairs(entry.items) do
        local restore = item.selected and item.restored and restores[item.token]
        if restore and restore.createdGuid then
            records[#records + 1] = { spawn = item.object.spawn, guid = restore.createdGuid, context = entry.context }
        end
    end
    if #records == 0 or not EditMode.ContextMatches(entry.context) then return end
    actions.BeginAdoption(records, { context = entry.context, world = entry.world, revision = entry.selectionStart.revision })
end

-- The selection must not keep naming objects this step just deleted. A newer selection stays.
local function dropSelected(entry)
    local session = EditMode.Session
    local target = session and session.targets and
        session.targets[EditMode.GetSelectionToken and EditMode.GetSelectionToken() or session.foreground]
    local selected = entry.groupSelected and target and target.isGroup and target.spawn == entry.groupLeader
    for _, item in ipairs(entry.items) do
        selected = selected or (item.selected and item.gone == nil and Deletes:Selected(item.object.spawn))
    end
    if selected and EditMode.DropSelection then EditMode.DropSelection() end
end

-- Undo restores the newest deletion first: the server's archive keeps only the newest records.
-- An object whose record the server no longer holds is skipped and the rest still come back;
-- the entry then keeps only the objects it can restore and delete again. A bulk Undo reports
-- once, at the end.
-- The server drops its oldest records first, so once one is missing, everything older usually is
-- too. After a big delete, asking for each would take minutes and log an error every time. Undo
-- then tries only a few of the older objects (see probe), and gives up on the rest only if none
-- of those comes back.
local function restoreItems(entry, finished)
    -- Tokens that had left the chat-link map (prepare) are back in it only while this Undo runs:
    -- once it ends, any its restores did not take go again, as before it began.
    local reinstated = {}
    local function done(ok, reason, uncertain, ...)
        if not uncertain then
            for token in pairs(reinstated) do
                reinstated[token] = nil
                if Deletes.actions[token] and not Deletes:Ordered(token) then Deletes.actions[token] = nil end
            end
        end
        return finished(ok, reason, uncertain, ...)
    end
    local quiet, total, missing, legacy, why = #entry.items > 1, #entry.items, 0, false, nil
    -- A placement's Undo can leave objects in the world that it could not reach: they do not come back.
    local present = 0
    for _, item in ipairs(entry.items) do if item.restored then present = present + 1 end end
    entry.selectionStart = selectionAtStart()
    local function finish()
        local restored = -present
        for _, item in ipairs(entry.items) do if item.restored then restored = restored + 1 end end
        if missing > 0 then
            local items, objects = {}, {}
            for _, item in ipairs(entry.items) do
                if not item.unavailable then items[#items + 1] = item; objects[#objects + 1] = item.object end
            end
            entry.items, entry.objects = items, objects
            if #items == 0 then
                if quiet then
                    why = ("None of the %d objects can be restored any more."):format(total)
                    Deletes:Chat(why)
                end
                done(false, why, false, true)
                return
            end
            describe(entry)
        end
        if quiet and (restored > 0 or missing > 0) then
            local message = missing > 0 and ("Restored %d of %d objects. The other %d can't be restored any more."):format(restored, total, missing)
                or restored == 1 and "Restored 1 deleted object."
                or ("Restored %d deleted objects."):format(restored)
            if legacy then message = message .. " Their teleport settings and saved state weren't restored." end
            Deletes:Chat(message)
            -- An incomplete Undo also says so on screen and in the Operation Log.
            if missing > 0 then EditMode.Feedback.Warning(message) end
        end
        done(true)
        reselect(entry)
    end
    -- The chat-link map keeps only the newest tokens. An item keeps its own token, so the
    -- Removed list sees this restore and can never put the object back a second time; only
    -- a token that already restored an earlier incarnation is replaced.
    local function prepare(item)
        if not Deletes.actions[item.token] then
            if Deletes.restoreOperations and Deletes.restoreOperations[item.token] then
                item.token = Deletes:RememberAction(item.snapshot)
            else Deletes.actions[item.token] = item.snapshot; reinstated[item.token] = true end
        end
    end
    -- A refused batch restores nothing and does not say which of its objects was at fault. From
    -- the next object to restore down to faultTo, at least one is. The newest is tried alone, as it
    -- is the first to be missing when the archive ends between two batches. The rest are searched
    -- newest first, in batches that get smaller (searchSize), until one object is left.
    local faultTo, alone
    local refusals -- how many more refusals this search may spend
    local heldTo -- the oldest object tried so far whose record the server still held
    -- With the server's archive, consecutive objects that share a field mask come back together,
    -- newest first, up to restoreLimit() at a time. An object Restore would not send now ends
    -- the run and takes the single path, which reports why.
    local function run(index)
        if not quiet or not Deletes.RestoreBatch then return end
        local list, indices, mask, size = {}, {}, nil, restoreLimit(#entry.items - index)
        if faultTo and index < faultTo then faultTo = nil end
        if faultTo then
            local suspects = 0
            for i = index, faultTo, -1 do
                local item = entry.items[i]
                if not (item.restored or item.unavailable) then suspects = suspects + 1 end
            end
            size = alone and 1 or math.min(size, searchSize(suspects, refusals))
        end
        alone = nil
        for i = index, 1, -1 do
            if #list >= size then break end
            local item = entry.items[i]
            if not (item.restored or item.unavailable) then
                local _, fields = Deletes:RestoreValues(item.snapshot)
                if mask and fields ~= mask then break end
                mask = fields
                prepare(item)
                if not Deletes:Restorable(item.token, item.snapshot) then break end
                list[#list + 1] = { token = item.token, action = item.snapshot }; indices[#indices + 1] = i
            end
        end
        if #list > 1 then return list, indices end
    end
    local step
    local function restoreRun(list, indices)
        local outcomes = {}
        Deletes:RestoreBatch(list, quiet, {
            item = function(n, success, reason, uncertain, invalid, spawn)
                if uncertain then done(false, reason, uncertain); return end
                outcomes[n] = { success = success, reason = reason, invalid = invalid, spawn = spawn }
            end,
            done = function(again)
                if again then
                    alone = faultTo == nil
                    refusals = alone and SearchRefusals or math.max(1, refusals - 1)
                    faultTo = indices[#indices]
                    step(indices[1])
                    return
                end
                -- Every object the batch restored stays restored; the first one it did not
                -- stops the Undo, as a single restore would. One whose result clears history
                -- decides before one the batch only gave back: in a paged job either can be newer.
                local failure
                for n, index in ipairs(indices) do
                    local outcome, item = outcomes[n], entry.items[index]
                    if outcome and outcome.success then
                        item.restored, item.object.spawn = true, outcome.spawn
                    else
                        outcome = outcome or { reason = "The object could not be restored." }
                        if not failure or (outcome.invalid and not failure.invalid) then failure = outcome end
                    end
                end
                if failure then done(false, progress(entry, true, failure.reason), false, failure.invalid)
                else step(indices[#indices] - 1) end
            end,
        })
    end
    -- One object on its own. after(restored) runs unless the Undo ends here; false means that the
    -- server no longer holds its record.
    local function restoreOne(item, after)
        prepare(item)
        local token, settled = item.token, false
        Deletes:Restore(token, item.snapshot, function(success, reason, uncertain, invalid, spawn)
            if settled then return end
            if uncertain then done(false, reason, uncertain); return end
            settled = true
            local operation = Deletes.restoreOperations and Deletes.restoreOperations[token]
            if success then
                item.restored, item.object.spawn = true, spawn
                legacy = legacy or not item.snapshot.restoreSpawn
                after(true)
            elseif operation and operation.status == "unavailable" then
                item.unavailable, missing, why = true, missing + 1, reason
                after(false)
            else done(false, progress(entry, true, reason), false, invalid) end
        end, quiet)
        -- Preflight failures do not submit an operation or invoke its callback.
        if not settled and (not Deletes.restoreOperations or not Deletes.restoreOperations[token]) then
            settled = true
            done(false, progress(entry, true, "The object could not be restored."))
        end
    end
    -- A record is missing and none older is known to be held. Tries the next older object and then
    -- ones 4, 16, 64 and so on further back, ending with the oldest. If one comes back, the archive
    -- reaches that far, so the missing object was an exception and the rest are restored as usual.
    local function probe(index)
        local older, tries = {}, {}
        for i = index, 1, -1 do
            local item = entry.items[i]
            if item.snapshot.restoreSpawn and not (item.restored or item.unavailable) then older[#older + 1] = i end
        end
        local at = 1
        while at < #older do tries[#tries + 1] = older[at]; at = at * 4 end
        tries[#tries + 1] = older[#older]
        local function try(n)
            local i = tries[n]
            if i then
                restoreOne(entry.items[i], function(restored)
                    if restored then heldTo = i; step(index) else try(n + 1) end
                end)
                return
            end
            Deletes:Batch(function()
                for _, rest in ipairs(older) do
                    local item = entry.items[rest]
                    if not item.unavailable then
                        item.unavailable, missing = true, missing + 1
                        Deletes:Retire(item.token)
                    end
                end
            end)
            step(index)
        end
        try(1)
    end
    step = function(index)
        local item = entry.items[index]
        while item and (item.restored or item.unavailable) do index = index - 1; item = entry.items[index] end
        if not item then finish(); return end
        prepare(item)
        local list, indices
        -- Tokens minted for one run prune the retired restore guards once.
        Deletes:Batch(function() list, indices = run(index) end)
        if list then restoreRun(list, indices); return end
        restoreOne(item, function(restored)
            if restored then step(index - 1); return end
            faultTo = nil
            if heldTo and heldTo < index then step(index - 1) else probe(index - 1) end
        end)
    end
    step(#entry.items)
end

-- Refusals of a whole delete request, before it deletes anything, that may concern one object
-- only. Its objects are then deleted one at a time, as without chunks.
local deleteEach = { Missing = true, Stale = true, stale = true, Conflict = true, Forbidden = true, BadRequest = true, Limit = true }
-- With the server's archive, Redo deletes the restored objects in exact requests of up to
-- PagedMinimum (32), each named by spawn: the server reads them fresh, and its reply records (with
-- each group's current leader) become the next Undo's snapshots, as a single Redo's do.
local function chunked(entry)
    local service, W = EditMode.ObjectService, EditMode.ObjectServiceWire
    return #entry.items > 1 and
        service and service.Feature and W and service:Feature(W.Feature.DeleteRestore) and true or false
end
-- Redo has a new deletion archive, keyed by the restored spawn.
local function redeleted(entry, item, spawn, record)
    local snapshot=record and Deletes:Snapshot(record)
    if snapshot then item.snapshot=snapshot
    elseif item.snapshot then item.snapshot.restoreSpawn=nil
    -- A placement has no record of its own until it is deleted: nothing can bring this one back.
    else item.gone=true end
    if EditMode.IdentityCache then EditMode.IdentityCache.Forget(spawn, entry.context, entry.world) end
    if EditMode.SpawnWithGrab then EditMode.SpawnWithGrab.OnDeleted(spawn, entry.context) end
end
-- The deletion joins the Removed list and takes the token its later restore uses.
local function listRemoved(entry, item, spawn)
    if not item.snapshot then return end
    if EditMode.RemovedList then
        item.token = EditMode.RemovedList.OnRedoDeleted(item.token, item.snapshot, spawn, entry.context, entry.world)
    end
    item.token = item.token or Deletes:RememberAction(item.snapshot)
end
-- A placement's objects are only ever the ones the step created: a request naming any spawn that
-- now holds another kind of object is refused before it deletes anything.
local function placedObjects(entry, indices)
    if not entry.placement then return nil end
    return function(snapshot)
        for n, index in ipairs(indices) do
            local record = snapshot.records[n]
            if not record or tonumber(record.entry) ~= entry.items[index].placedEntry then return false end
        end
        return true
    end
end
local function deleteItems(entry, done)
    -- Items up to this index are deleted one at a time: their chunk was refused for a reason
    -- that may concern one object only.
    local eachTo = 0
    local step
    -- Only the Undo of a placement meets these. A spawn holding another kind of object leaves the
    -- step. Missing also answers for an object that is loaded nowhere near the player, so it cannot
    -- prove the object went: it stays in the step, and Redo then Undo tries it again from closer.
    local function complete()
        if entry.placement then
            local items, objects, gone, unreached = {}, {}, 0, 0
            for _, item in ipairs(entry.items) do
                if item.gone then gone = gone + 1
                else items[#items + 1] = item; objects[#objects + 1] = item.object end
                if item.unreached then unreached, item.unreached = unreached + 1, nil end
            end
            if gone > 0 then
                entry.items, entry.objects = items, objects
                describe(entry)
                Deletes:Chat(gone == 1 and "One placed object was no longer there." or ("%d placed objects were no longer there."):format(gone))
            end
            if unreached > 0 then
                Deletes:Chat((unreached == 1 and "One placed object was not removed" or ("%d placed objects were not removed"):format(unreached))
                    .. ": it is gone or too far away. Move closer, then use Redo and Undo to try again.")
            end
        end
        done(true)
        dropSelected(entry)
        if #entry.items == 0 then History:Forget(entry) end
    end
    local function deleteChunk(indices)
        local nearby = EditMode.NearbyObjects
        local targets, guids = {}, {}
        for n, index in ipairs(indices) do
            local spawn = entry.items[index].object.spawn
            entry.items[index].selected = Deletes:Selected(spawn)
            targets[n] = { spawn = spawn }
            guids[n] = nearby and nearby.KnownGuid and nearby.KnownGuid(spawn, entry.context)
        end
        local finished = false
        local function status(tx, state)
            if finished then return end
            if state == "unknown" and tx.finished then
                finished = true
                done(false, "The deletion result is unconfirmed. Check the world; history was cleared.", false, true)
            elseif state == "unknown" then done(false, "Still waiting for the server to delete it.", true)
            elseif state == "confirmed" then
                finished = true
                local bySpawn = {}
                for _, record in ipairs(tx.records or {}) do bySpawn[record.spawn] = bySpawn[record.spawn] or record end
                Deletes:Batch(function()
                    local deleted = {}
                    for n, index in ipairs(indices) do
                        local item, spawn = entry.items[index], targets[n].spawn
                        redeleted(entry, item, spawn, bySpawn[spawn])
                        deleted[n] = { spawn = spawn, guid = guids[n] }
                        listRemoved(entry, item, spawn)
                        item.restored = false
                    end
                    -- One pass over the Nearby rows for the whole chunk.
                    if nearby and nearby.OnDeletedMany then nearby.OnDeletedMany(deleted, entry.context)
                    elseif nearby then
                        for _, object in ipairs(deleted) do nearby.OnDeleted(object.spawn, entry.context, object.guid) end
                    end
                end)
                step(indices[#indices] + 1)
            elseif state == "rejected" or state == "cancelled" then
                finished = true
                if deleteEach[tx.statusCode] then eachTo = indices[#indices]; step(indices[1])
                else done(false, progress(entry, false, tx.reason or "The server didn't delete it.", tx)) end
            end
        end
        local tx, reason = EditMode.ObjectEditing.Edit({ targets = targets },
            { action = "Delete", validate = placedObjects(entry, indices) }, status)
        if not tx and not finished then status({ reason = reason }, "rejected") end
    end
    step = function(index)
        local item = entry.items[index]
        while item and not item.restored do index = index + 1; item = entry.items[index] end
        if not item then complete(); return end
        if index > eachTo and chunked(entry) then
            local indices, size = {}, unpagedLimit(EditMode.ObjectServiceWire.MaxTargets)
            for i = index, #entry.items do
                if entry.items[i].restored then
                    indices[#indices + 1] = i
                    if #indices >= size then break end
                end
            end
            if #indices > 1 then deleteChunk(indices); return end
        end
        local spawn = item.object.spawn
        item.selected = Deletes:Selected(spawn)
        local nearby=EditMode.NearbyObjects
        local deletedGuid=nearby and nearby.KnownGuid and nearby.KnownGuid(spawn,entry.context)
        local finished = false
        local function status(tx, state)
            if finished then return end
            if state == "unknown" and tx.finished then
                -- Final: nothing more will arrive. Release history without assuming either result.
                finished = true
                done(false, "The deletion result is unconfirmed. Check the world; history was cleared.", false, true)
            elseif state == "unknown" then done(false, "Still waiting for the server to delete it.", true)
            elseif state == "confirmed" then
                finished = true
                -- Redo has a new deletion archive, keyed by the restored spawn.
                redeleted(entry, item, spawn, tx.records and tx.records[1])
                if EditMode.NearbyObjects then EditMode.NearbyObjects.OnDeleted(spawn, entry.context, deletedGuid) end
                listRemoved(entry, item, spawn)
                item.restored = false
                step(index + 1)
            elseif state == "rejected" or state == "cancelled" then
                finished = true
                if entry.placement and (tx.statusCode == "stale" or tx.reason == "stale") then
                    item.restored, item.gone = false, true
                    step(index + 1)
                elseif entry.placement and (tx.statusCode == "Missing" or tx.reason == "Missing") then
                    item.unreached, item.selected = true, nil
                    step(index + 1)
                else done(false, progress(entry, false, tx.reason or "The server didn't delete it.", tx)) end
            end
        end
        local tx,reason=EditMode.ObjectEditing.Edit({targets={{spawn=spawn}}},
            {action="Delete",validate=placedObjects(entry,{index})},status)
        if not tx and not finished then status({reason = reason}, "rejected") end
    end
    step(1)
end

-- Runs a copy's original back to where it was (Undo), or out again (Redo). A step stopped between
-- that move and its copies does not repeat the move when it is run again.
local function moveOriginal(entry, direction, onward, done)
    local move, back = entry.companion, direction == "undo"
    if not move or (entry.originalBack == true) == back then return onward() end
    local accepted, reason = move[direction](function(ok, why, uncertain, invalid)
        if uncertain then done(false, why, true); return end
        if not ok then done(false, why, false, invalid); return end
        entry.originalBack = back
        onward()
    end)
    if accepted == false then done(false, reason) end
end

-- A saved group's copies come back as a group again, led by the object that led them.
local function regroup(entry, onward, done)
    local leader, targets = entry.groupLeader, {}
    for _, item in ipairs(leader and entry.items or {}) do
        if item.object.spawn == leader then table.insert(targets, 1, { spawn = leader })
        else targets[#targets + 1] = { spawn = item.object.spawn } end
    end
    if #targets < 2 or targets[1].spawn ~= leader then return onward() end
    local closed = false
    local function status(tx, state)
        if closed then return end
        if state == "unknown" and not tx.finished then done(false, "Still waiting for the server to regroup them.", true); return end
        if state ~= "confirmed" and state ~= "unknown" and state ~= "rejected" and state ~= "cancelled" then return end
        closed = true
        if state == "confirmed" then onward()
        else done(false, "The objects are back, but not as a group. Check them in the world; history was cleared.", false, true) end
    end
    local tx, reason = EditMode.ObjectEditing.Edit({ targets = targets }, { action = "GroupAdd" }, status)
    if not tx and not closed then status({ reason = reason }, "rejected") end
end

-- Redo of a placement: the objects come back under new spawns, as an undone deletion's do.
local function restorePlaced(entry, done)
    local before, members = {}, {}
    for _, item in ipairs(entry.items) do before[item], members[item.object.spawn] = item.object.spawn, true end
    -- A leader inside this step comes back with it; the group is built again once all are back.
    for _, item in ipairs(entry.items) do
        if item.snapshot and item.snapshot.groupLeader and members[item.snapshot.groupLeader] then
            item.snapshot.groupLeader = nil
        end
    end
    restoreItems(entry, function(ok, reason, uncertain, invalid)
        if uncertain then done(false, reason, true); return end
        local map = {}
        -- Keyed by item: restoring can drop an object from the step whose record the server lost.
        for _, item in ipairs(entry.items) do
            if before[item] ~= item.object.spawn then map[before[item]] = item.object.spawn end
            before[item] = item.object.spawn
        end
        entry.groupLeader = entry.groupLeader and map[entry.groupLeader] or entry.groupLeader
        if next(map) then History:RemapSpawns(map) end
        if not ok then done(false, reason, false, invalid); return end
        regroup(entry, function()
            moveOriginal(entry, "redo", function()
                done(true)
                if entry.groupSelected and EditMode.GroupEditing and selectionUntouched(entry) then
                    EditMode.GroupEditing.Select(true, entry.groupLeader)
                end
            end, done)
        end, done)
    end)
end

-- A placement step's Undo removes its objects; its Redo brings them back.
local function placementSteps(entry)
    entry.undo = function(done)
        entry.carried = nil
        local session = EditMode.Session
        local target = session and session.targets and
            session.targets[EditMode.GetSelectionToken and EditMode.GetSelectionToken() or session.foreground]
        entry.groupSelected = entry.groupLeader and target and target.isGroup and target.spawn == entry.groupLeader or nil
        return moveOriginal(entry, "undo", function() deleteItems(entry, done) end, done)
    end
    entry.redo = function(done) restorePlaced(entry, done) end
end

-- Records a confirmed creation as one Undo step, from the created objects its reply names. false
-- when the reply does not name every one of them: nothing could remove the others.
function History:RecordPlacement(op, options)
    local records = op.records
    if options.placementUntracked or not records then return false end
    local sources = op.snapshot and op.snapshot.records
    local expected = sources and #sources or (options.values and #options.values) or 0
    if expected == 0 or #records ~= expected or op.context ~= EditMode.GetOperationContext() then return false end
    local old = {}
    for _, source in ipairs(sources or {}) do old[source.spawn] = true end
    for _, record in ipairs(records) do
        if not record.spawn or old[record.spawn] or not tonumber(record.entry) then return false end
    end
    local batch = options.placementBatch
    if batch and batch.unrecorded then return false end
    local entry = batch and batch.entry
    if entry and self:Peek("undo") ~= entry then entry = nil end
    local created = not entry
    if created then
        entry = { context = op.context, world = op.world, placement = true, items = {}, objects = {},
            duplicateId = options.placementDuplicate }
    end
    for _, record in ipairs(records) do
        local object = { spawn = record.spawn, name = Deletes:Label(record) }
        -- restored: the object is in the world, for Undo to delete as Redo deletes a restored one.
        entry.items[#entry.items + 1] = { restored = true, object = object, placedEntry = tonumber(record.entry) }
        entry.objects[#entry.objects + 1] = object
    end
    -- The copies of a saved group form a new group.
    local leader = records[1].spawn
    local group = #records > 1 and not batch
    for _, record in ipairs(records) do group = group and record.groupLeader == leader end
    if group then entry.groupLeader = leader end
    describe(entry)
    if created then
        placementSteps(entry)
        if not self:Record(entry) then return false end
        if batch then batch.entry = entry end
    end
    return true
end

-- A blueprint's group, read by the selection that hands it to Grab, as one placement step: Undo
-- removes the group and Redo brings it back, as for a Catalogue placement, and the drop that places
-- it belongs to the step (MarkCarried, AbsorbCarry). When the read does not name every member with
-- its entry, nothing could remove the others, so history is cleared instead. False then.
function History:RecordBlueprint(records, leader)
    local count = type(records) == "table" and records[1] and records[1].groupCount
    local whole, hasLeader = type(count) == "number" and #records == count, false
    for _, record in ipairs(whole and records or {}) do
        if not record.spawn or not tonumber(record.entry) or record.groupLeader ~= leader then whole = false; break end
        hasLeader = hasLeader or record.spawn == leader
    end
    local session = EditMode.Session
    local entry = { context = EditMode.GetOperationContext(), world = session and session.world, placement = true,
        items = {}, objects = {}, groupLeader = leader }
    if whole and hasLeader then
        for _, record in ipairs(records) do
            local object = { spawn = record.spawn, name = Deletes:Label(record) }
            entry.items[#entry.items + 1] = { restored = true, object = object, placedEntry = tonumber(record.entry) }
            entry.objects[#entry.objects + 1] = object
        end
        describe(entry)
        placementSteps(entry)
        if self:Record(entry) then
            self:MarkCarried(records)
            return true
        end
    end
    self:Invalidate("History cleared after creating objects.")
    return false
end

-- Copies grouped after they were made (a Grab copy of a saved group is made object by object)
-- are a group in the step that placed them too, so Redo brings them back as one.
function History:GroupPlacement(records)
    local leader = records and records[1] and records[1].spawn
    if not leader then return false end
    local wanted, count = {}, 0
    for _, record in ipairs(records) do
        if record.spawn and not wanted[record.spawn] then wanted[record.spawn] = true; count = count + 1 end
    end
    for _, stack in ipairs({ self.undoStack, self.redoStack }) do
        for i = #stack, 1, -1 do
            local entry = stack[i]
            if entry.placement and #entry.items == count then
                local all = true
                for _, item in ipairs(entry.items) do
                    if not wanted[item.object.spawn] then all = false; break end
                end
                if all then entry.groupLeader = leader; return true end
            end
        end
    end
    return false
end

-- A step left with nothing to undo or redo leaves the timeline.
function History:Forget(entry)
    for _, stack in ipairs({ self.undoStack, self.redoStack }) do
        for i = #stack, 1, -1 do if stack[i] == entry then table.remove(stack, i) end end
    end
end

-- A deletion this history did not run (a discarded placement, a Delete, Furnish) takes its objects
-- out of the placements that made them: Undo has nothing left to remove there.
function History:ObjectsDeleted(records)
    if self.pending or not records or #records == 0 then return end
    local gone
    for _, stack in ipairs({ self.undoStack, self.redoStack }) do
        for i = #stack, 1, -1 do
            local entry = stack[i]
            if entry.placement then
                if not gone then
                    gone = {}
                    for _, record in ipairs(records) do
                        if record.spawn then gone[record.spawn] = true end
                    end
                end
                local items, objects = {}, {}
                for _, item in ipairs(entry.items) do
                    if not gone[item.object.spawn] then items[#items + 1] = item; objects[#objects + 1] = item.object end
                end
                if #items ~= #entry.items then
                    entry.items, entry.objects = items, objects
                    if entry.carried then
                        for spawn in pairs(gone) do entry.carried[spawn] = nil end
                        if not next(entry.carried) then entry.carried = nil end
                    end
                    if #items == 0 then table.remove(stack, i) else describe(entry) end
                end
            end
        end
    end
end

-- One reply can confirm thousands of deletions. A bulk entry is labelled once, when its batch ends.
local unlabelled = {}
local batch = Deletes.Batch
function Deletes:Batch(report)
    if self.batching then return batch(self, report) end
    local ok, err = pcall(batch, self, report)
    for entry in pairs(unlabelled) do unlabelled[entry] = nil; describe(entry) end
    if not ok then error(err, 0) end
end

local reportDeleted = Deletes.ReportDeleted
function Deletes:ReportDeleted(snapshot, context, world, quiet)
    local token = reportDeleted(self, snapshot, context, world, quiet)
    context = context or EditMode.GetOperationContext()
    world = world or (EditMode.Session and EditMode.Session.world) or tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0
    if not EditMode.ContextMatches(context) then return token end
    local batch = type(quiet) == "table" and quiet or nil
    local entry = batch and batch.entry
    -- Another action replaced the bulk entry; the remaining objects start a new one.
    if entry and (History:Peek("undo") ~= entry or entry.context ~= context or entry.world ~= world) then entry = nil end
    if not entry then
        History:Invalidate("Deleting an object starts a new history because restoring it creates a new GUID.")
        for previous in pairs(linked) do
            if not self.actions[previous] then links[previous], linked[previous] = nil, nil end
        end
        if batch then batch.entry = nil end
    end
    if not token or not snapshot then return token end
    -- A snapshot's name is already its label (Label of a label is the same text).
    local name = type(snapshot.name) == "string" and snapshot.name or self:Label(snapshot)
    local item = { token = token, snapshot = snapshot, selected = snapshot.selected,
        object = { spawn = snapshot.spawn, name = name } }
    if entry then
        entry.items[#entry.items + 1] = item
        entry.objects[#entry.objects + 1] = item.object
        if self.batching then unlabelled[entry] = true else describe(entry) end
    else
        entry = { context = context, world = world, items = { item }, objects = { item.object } }
        describe(entry)
        entry.undo = function(done) restoreItems(entry, done) end
        entry.redo = function(done) deleteItems(entry, done) end
        History:Record(entry)
        if batch then batch.entry = entry end
    end
    links[token], linked[token] = entry, true
    -- The bulk request's chat line links one token of its entry; clicking it undoes the whole entry.
    if batch then batch.token = token end
    return token
end

local handleLink = EditMode.HandleDeleteUndoLink
function EditMode.HandleDeleteUndoLink(link)
    local token = type(link) == "string" and link:match("^epsiloneditmode_delete_undo:([^|]+)$")
    local entry = token and links[token]
    if not entry and not (token and linked[token]) then return handleLink(link) end
    if not entry or History:Peek("undo") ~= entry then
        for _, undone in ipairs(entry and History.redoStack or {}) do
            if undone == entry then
                Deletes:Chat("That deletion was already undone.")
                return true
            end
        end
        Deletes:Chat("Undo newer edits first, or use the Undo button to inspect the available action.")
        return true
    end
    History:Undo()
    return true
end
