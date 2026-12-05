local _, E = ...
-- Clean Up's box and lasso. With Clean Up on, holding the Box or Lasso key and dragging draws an area, as
-- in Paint, and everything in it gets Clean Up's current choice as one step: one Ctrl+Z puts the whole area
-- back. Over the phase's objects the runtime selects what the area holds (CLEANUPBOXSEQ) and this deletes
-- that selection as the Delete key would. In doodad mode the runtime lists the map's doodads in the area
-- (DOODADAREA, counted by DOODADAREASEQ) and this deletes or imports them all, as a click does for one.
local A = { serial = 0 }
-- A code in plain words (E.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if E.ReasonText then return E.ReasonText(reason, context, rest) end
    return reason
end
E.CleanupArea = A
local P = "EPSILON_EDIT_MODE_"
-- The most map doodads the runtime lists for one area (MapDoodadArea.inl).
A.MaxDoodads = 512
-- How long an area's objects may take to arrive before it is given up.
local AREA_WAIT = 6

local function feedback(kind, text)
    if E.Feedback and E.Feedback[kind] then pcall(E.Feedback[kind], text) end
end
local function refresh()
    if E.BarUI and E.BarUI.Refresh then E.BarUI.Refresh() end
end
local function plural(count, one, many) return count == 1 and one or many end

-- What an area does now: "objects", or "delete" or "import" for map doodads; nil while Clean Up is off.
local function choice()
    if not (E.IsEditMode and E.IsEditMode()) or not E.LayoutsRuntime or E.LayoutsRuntime.Behavior() ~= "cleanup" then return end
    local D = E.DoodadCleanup
    if not D or D.Target() ~= "doodads" then return "objects" end
    return D.Action() == "import" and "import" or "delete"
end
A.Choice = choice

-- ------------------------------------------------------------------------------------------
-- Objects: the area's selection is deleted as the Delete key would, then the selection goes.
-- ------------------------------------------------------------------------------------------
local function selectionCurrent(box)
    return E.Session and box.world == E.Session.world and E.ContextMatches(box.context)
        and box.world == tonumber(_G[P .. "LITESELWORLD"])
        and box.generation == tonumber(_G[P .. "LITESELGEN"])
        and box.roster == tonumber(_G[P .. "LITESELROSTER"])
end
-- Clean Up shows no selection, so one left behind would only make the next click select. It goes.
local function clearSelection(box, reason)
    if box and selectionCurrent(box) then E.DropSelection(reason) end
end
local function startDelete(box)
    local state = E.DockState.Snapshot()
    local multi = E.MultiSelection
    if state.multiCount > 1 then
        local owner, world, revision = E.GetSelectionToken(), E.Session.world, tonumber(_G[P .. "MULTIREVISION"])
        if revision ~= box.roster or not (multi and multi.DeleteReady and multi.DeleteReady(owner, world, revision)) then return false end
        if not multi.Delete(owner, world, revision) then return false end
        box.request = multi.request
        return true
    end
    if state.target and state.target.generation == box.generation and not state.busy and state.record then
        -- One object: the Delete key's own path, which drops the selection once the server confirms.
        box.single = true
        box.at = GetTime()
        E.LiteControls.Delete()
        return true
    end
    return false
end
local function pumpObjects()
    local seq = tonumber(_G[P .. "CLEANUPBOXSEQ"])
    if seq and seq ~= A.boxSeen then
        -- The runtime keeps its count across a reload, so the first count seen is history.
        local fresh = A.boxSeen ~= nil
        A.boxSeen = seq
        if fresh and A.key == "objects" and tonumber(_G[P .. "CLEANUPBOXREQUEST"]) == A.serial then
            local box = { at = GetTime(), context = E.GetOperationContext(), world = tonumber(_G[P .. "CLEANUPBOXWORLD"]),
                generation = tonumber(_G[P .. "CLEANUPBOXGEN"]), roster = tonumber(_G[P .. "CLEANUPBOXROSTER"]) }
            -- A newer area replaces one still waiting for its objects.
            if A.box and not A.box.request and not A.box.single then A.box = nil end
            if not A.box then A.box = box end
        end
    end
    local box = A.box
    if not box then return end
    if box.request then
        -- The multi-object delete owns the selection until it ends; after a success it drops the selection.
        if E.MultiSelection and E.MultiSelection.request == box.request then return end
        A.box = nil
        if box.request.failed then clearSelection(box, "Clean Up could not remove the area.") end
        return
    end
    if box.single then
        if not selectionCurrent(box) then A.box = nil; return end
        -- Still selected long after: the delete failed and said why. The selection goes.
        if GetTime() - box.at > AREA_WAIT * 2 then A.box = nil; clearSelection(box, "Clean Up could not remove the area.") end
        return
    end
    if not selectionCurrent(box) then
        A.box = nil
        feedback("Warning", "The selection changed before Clean Up could remove it. Draw the area again.")
        return
    end
    if startDelete(box) then return end
    if GetTime() - box.at > AREA_WAIT then
        A.box = nil
        feedback("Warning", "Some objects are still loading. Draw the area again.")
        clearSelection(box, "Clean Up could not remove the area.")
    end
end

-- ------------------------------------------------------------------------------------------
-- Map doodads: every one in the area is deleted or imported, 32 to a request, as one step.
-- ------------------------------------------------------------------------------------------
-- "uid,kind,fdid,x,y,z;" for each doodad, as the runtime lists them.
function A.Parse(text)
    local items, seen = {}, {}
    if type(text) ~= "string" then return items end
    for uid, kind, fdid, x, y, z in text:gmatch("(%d+),(%d+),(%d+),([-%d%.]+),([-%d%.]+),([-%d%.]+);") do
        uid = tonumber(uid)
        if uid and uid > 0 and uid <= 4294967295 and not seen[uid] then
            seen[uid] = true
            items[#items + 1] = { uid = uid, kind = tonumber(kind), fdid = tonumber(fdid), x = tonumber(x), y = tonumber(y), z = tonumber(z) }
        end
    end
    return items
end

local function statusName(status)
    local W = E.ObjectServiceWire
    for key, value in pairs(W and W.Status or {}) do if value == status then return key end end
    return tostring(status)
end
-- Sends op for every doodad in list, a request's worth at a time, one request after another.
-- done(changed, failed, why): changed maps each changed doodad's unique ID to its reply entry, failed maps
-- each reason to how many doodads it stopped, and why maps each unchanged doodad to its reason.
function A.Request(op, list, done)
    local service, W = E.ObjectService, E.ObjectServiceWire
    local chunk = W and W.MaxDoodadTargets or 32
    local changed, failed, why, index = {}, {}, {}, 1
    local function fail(reason, uid)
        reason = reason or "no reply"
        failed[reason] = (failed[reason] or 0) + 1
        why[uid] = reason
    end
    local step
    step = function()
        if index > #list then done(changed, failed, why); return end
        local uids = {}
        for i = index, math.min(#list, index + chunk - 1) do uids[#uids + 1] = list[i].uid end
        index = index + #uids
        local function miss(reason) for _, uid in ipairs(uids) do fail(reason, uid) end; step() end
        if not service then miss("transport-unavailable"); return end
        service:Ensure(function(ready, why)
            if not ready then miss(why or "unsupported"); return end
            if not service:Runtime(W.Feature.Doodads) then miss("runtime-too-old"); return end
            if not service:ServerFeature(W.Feature.Doodads) then miss("server-too-old"); return end
            local handle, refused = service:Doodad(op, uids, function(reply, status, reason, final)
                if status == "applied" or not final then return end
                local answered = {}
                for _, entry in ipairs(reply and reply.doodads or {}) do
                    if not answered[entry.uid] then
                        answered[entry.uid] = true
                        if entry.status == W.Status.Ok then changed[entry.uid] = entry else fail(statusName(entry.status), entry.uid) end
                    end
                end
                for _, uid in ipairs(uids) do if not answered[uid] then fail(reason or status, uid) end end
                step()
            end)
            if not handle then miss(refused) end
        end)
    end
    step()
end

-- Why some of an area's doodads did not change: one sentence for the commonest reason.
local function failureText(op, failed)
    local reason, most, total = nil, 0, 0
    for key, count in pairs(failed) do
        total = total + count
        if count > most then reason, most = key, count end
    end
    if total == 0 then return nil, 0 end
    local count = most
    if reason == "Conflict" then
        return ("%d %s already %s."):format(count, plural(count, "was", "were"),
            op == "Import" and "imported here" or op == "Restore" and "back" or "removed in this phase"), total
    end
    if reason == "Missing" then
        return ("%d %s in this realm's doodad list."):format(count, plural(count, "isn't", "aren't")), total
    end
    local D = E.DoodadCleanup
    return D and D.Failure and D.Failure(op, reason) or plainReason(reason or "no reply"), total
end
A.FailureText = failureText

-- The area's imported objects, deleted after their doodads came back. done(ok).
local function deleteImported(members, done)
    local editing = E.ObjectEditing
    local spawns = {}
    for _, member in ipairs(members) do if member.spawn then spawns[#spawns + 1] = member end end
    if #spawns == 0 then done(true); return end
    local W = E.ObjectServiceWire
    local chunk = W and W.MaxDirectTargets or 32
    local index, ok = 1, true
    local step
    step = function()
        if index > #spawns then done(ok); return end
        local targets, batch = {}, {}
        for i = index, math.min(#spawns, index + chunk - 1) do
            targets[#targets + 1] = { spawn = spawns[i].spawn }; batch[#batch + 1] = spawns[i]
        end
        index = index + #targets
        local finished = false
        local operation = editing and editing.Edit and editing.Edit({ targets = targets }, { action = "Delete" }, function(_, status)
            if finished then return end
            if status == "confirmed" then
                finished = true
                for _, member in ipairs(batch) do member.spawn = nil end
                step()
            elseif status == "rejected" or status == "cancelled" or status == "unknown" then
                finished = true; ok = false; step()
            end
        end)
        if not operation and not finished then finished = true; ok = false; step() end
    end
    step()
end

-- Puts an area's doodads back: each comes back for the phase, and after an import the objects they became
-- are deleted. done(back, message): back when every doodad is back.
function A.PutBack(area, done)
    local list = {}
    for _, member in ipairs(area.members) do if member.status ~= "restored" then list[#list + 1] = member end end
    if #list == 0 then if done then done(true) end; return end
    A.Request("Restore", list, function(changed, failed, why)
        -- One the server finds already back counts as back.
        local back = true
        for _, member in ipairs(list) do
            if changed[member.uid] or why[member.uid] == "Conflict" then member.status = "restored" else back = false end
        end
        failed.Conflict = nil
        local text = failureText("Restore", failed)
        if area.op ~= "Import" then
            if done then done(back, not back and text or nil) end
            return
        end
        local restored = {}
        for _, member in ipairs(list) do if member.status == "restored" then restored[#restored + 1] = member end end
        deleteImported(restored, function(ok)
            local message = not back and text or nil
            if not ok then
                message = (message and message .. " " or "") ..
                    "Some doodads are back, but the objects they became couldn't all be deleted. Delete them yourself."
            end
            if done then done(back, message) end
        end)
    end)
end

-- Deletes or imports the area's doodads again, after an undo. done(all, message).
local function redo(area, done)
    local list = {}
    for _, member in ipairs(area.members) do if member.status == "restored" then list[#list + 1] = member end end
    if #list == 0 then done(true); return end
    A.Request(area.op, list, function(changed, failed)
        for _, member in ipairs(list) do
            local entry = changed[member.uid]
            if entry then
                member.status = "removed"
                member.spawn = entry.spawn ~= "0" and entry.spawn or nil
            end
        end
        local text, total = failureText(area.op, failed)
        done(total == 0, text)
    end)
end

-- One history step and one Removed list row for the area.
local function remember(area)
    local count = #area.members
    local verb = area.op == "Import" and "Import " or "Delete "
    local name = ("%d map %s"):format(count, plural(count, "doodad", "doodads"))
    local removed = E.RemovedList
    local item = removed and removed.CaptureDoodadArea and removed.CaptureDoodadArea(area, name)
    local function mark(status) if item and removed.MarkDoodad then removed.MarkDoodad(item, status) end end
    local history = E.History
    if not (history and history.Record) then return end
    local objects = {}
    for i, member in ipairs(area.members) do
        if i > 50 then break end
        objects[i] = { name = member.name, spawn = "doodad " .. tostring(member.uid) }
    end
    history:Record({
        context = area.context, world = area.world, label = verb .. name, undoText = verb .. name, redoText = verb .. name,
        objects = objects,
        undo = function(finish)
            if A.busy[area] then return false, "Those doodads are still being changed." end
            A.busy[area] = true
            mark("restoring")
            A.PutBack(area, function(back, message)
                A.busy[area] = nil
                mark(back and "restored" or "removed")
                if back and message then feedback("Warning", message) end
                finish(back, not back and message or nil)
                refresh()
            end)
            return true
        end,
        redo = function(finish)
            if A.busy[area] then return false, "Those doodads are still being changed." end
            A.busy[area] = true
            redo(area, function(all, message)
                A.busy[area] = nil
                mark(all and "removed" or "restored")
                finish(all, not all and message or nil)
                refresh()
            end)
            return true
        end,
    })
end
A.busy = setmetatable({}, { __mode = "k" })

-- The doodads one area listed, changed with op ("Delete" or "Import").
function A.ChangeDoodads(items, op)
    local D = E.DoodadCleanup
    if not D then return false end
    local context, world = E.GetOperationContext(), E.Session and E.Session.world
    local list = {}
    for _, item in ipairs(items) do
        if not D.inFlight[item.uid] then
            D.inFlight[item.uid] = op
            list[#list + 1] = item
        end
    end
    if #list == 0 then return false end
    A.Request(op, list, function(changed, failed)
        local members = {}
        for _, item in ipairs(list) do
            D.inFlight[item.uid] = nil
            local entry = changed[item.uid]
            if entry then
                members[#members + 1] = { uid = item.uid, kind = item.kind, fdid = item.fdid, x = item.x, y = item.y, z = item.z,
                    name = D.Label and D.Label(item.kind, item.fdid, item.uid) or tostring(item.uid),
                    spawn = entry.spawn ~= "0" and entry.spawn or nil, status = "removed" }
            end
        end
        local text, total = failureText(op, failed)
        if #members == 0 then
            feedback("Warning", text or "Nothing in that area changed.")
            refresh()
            return
        end
        remember({ op = op, members = members, context = context, world = world })
        -- The Nearby window's doodad list drops them.
        if E.NearbyObjects and E.NearbyObjects.OnDoodadsChanged then E.NearbyObjects.OnDoodadsChanged(members) end
        local count = #members
        local message = op == "Import"
            and ("Imported %d map %s as objects you can edit."):format(count, plural(count, "doodad", "doodads"))
            or ("Removed %d map %s."):format(count, plural(count, "doodad", "doodads"))
        if total > 0 then message = message .. " " .. text end
        if op == "Delete" and E.HousingSounds then pcall(E.HousingSounds.OnDeleted) end
        feedback(total > 0 and "Warning" or "Success", message)
        refresh()
    end)
    return true
end

local function pumpDoodads()
    local seq = tonumber(_G[P .. "DOODADAREASEQ"])
    if not seq or seq == A.areaSeen then return end
    local fresh = A.areaSeen ~= nil
    A.areaSeen = seq
    if not fresh or (A.key ~= "delete" and A.key ~= "import") then return end
    if tonumber(_G[P .. "DOODADAREAREQUEST"]) ~= A.serial then return end
    if not E.Session or tonumber(_G[P .. "DOODADAREAWORLD"]) ~= E.Session.world then return end
    if tonumber(_G[P .. "DOODADAREASTATUS"]) == 1 then
        feedback("Info", ("That area holds more than %d map doodads. Draw a smaller one."):format(A.MaxDoodads))
        return
    end
    local items = A.Parse(_G[P .. "DOODADAREA"])
    if #items == 0 then feedback("Info", "There are no map doodads in that area."); return end
    A.ChangeDoodads(items, tonumber(_G[P .. "DOODADAREAACTION"]) == 2 and "Import" or "Delete")
end

-- Each frame: arm the runtime for the current choice, then take what its areas found. Another choice is
-- another arming, so an area drawn for the old one changes nothing.
function A.Pump()
    local key = choice()
    if key ~= A.key then
        A.key = key
        if key then A.serial = A.serial + 1 end
        local box = A.box
        if box and not box.request and not box.single then A.box = nil; clearSelection(box, "Clean Up changed.") end
        A.boxSeen = tonumber(_G[P .. "CLEANUPBOXSEQ"])
        A.areaSeen = tonumber(_G[P .. "DOODADAREASEQ"])
    end
    local value = key and A.serial or 0
    if _G[P .. "CLEANUPAREA"] ~= value then _G[P .. "CLEANUPAREA"] = value end
    pumpObjects()
    pumpDoodads()
end
_G[P .. "CLEANUPAREA"] = 0

if CreateFrame then
    local frame = CreateFrame("Frame")
    frame:SetScript("OnUpdate", function() A.Pump() end)
end
