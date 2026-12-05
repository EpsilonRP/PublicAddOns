local _, E = ...
-- Clean Up's doodad mode. The Clean Up tray switches between the phase's gameobjects and the map's own
-- doodads and buildings (its placed M2s and WMOs). In doodad mode the runtime outlines the map doodad under
-- the cursor, red to delete or green to import, and hands a click to this module, which asks the server's
-- object service to change it for the phase as .doodad delete and .doodad import do. Import places a
-- gameobject where the doodad stood and hides the doodad. Put back restores the doodad, and after an import
-- also deletes the gameobject it became.
local D = { target = "objects", inFlight = {}, seq = nil }
E.DoodadCleanup = D
local W = E.ObjectServiceWire
local P = "EPSILON_EDIT_MODE_"
-- The runtime's DOODADMODE: 0 off, 1 delete, 2 import.
local Modes = { delete = 1, import = 2 }

local function prefs()
    local p = E.LayoutFrames and E.LayoutFrames.Preferences()
    if not p then return { action = "delete" } end
    p.cleanup = type(p.cleanup) == "table" and p.cleanup or {}
    if p.cleanup.doodadAction ~= "import" then p.cleanup.doodadAction = "delete" end
    return p.cleanup
end
local function feedback(kind, text)
    if E.Feedback and E.Feedback[kind] then pcall(E.Feedback[kind], text) end
end
local function refresh()
    if E.BarUI and E.BarUI.Refresh then E.BarUI.Refresh() end
end

-- "objects" or "doodads". The choice lasts the session: a new session starts on gameobjects.
function D.Target() return D.target end
-- "delete" or "import", kept with the layout's other choices.
function D.Action() return prefs().doodadAction end
function D.Publish()
    _G[P .. "DOODADMODE"] = D.target == "doodads" and (Modes[D.Action()] or 1) or 0
end
-- Doodad mode needs a runtime that picks map doodads and a server that changes them. The server is known
-- once it has greeted the editor; before that a click is checked again (Request).
function D.Available()
    local service = E.ObjectService
    if service and service.options and service.options.features and not service:Runtime(W.Feature.Doodads) then
        return false, "Cleaning up map doodads needs a newer version of Edit Mode."
    end
    if service and service.ready and service.capabilities and not service:ServerFeature(W.Feature.Doodads) then
        return false, "This realm's server can't change map doodads yet."
    end
    return true
end
function D.SetTarget(value)
    if value ~= "objects" and value ~= "doodads" then return false end
    if value == "doodads" then
        local available, reason = D.Available()
        if not available then feedback("Info", reason); return false end
    end
    D.target = value
    D.Publish(); refresh()
    return true
end
function D.SetAction(value)
    if value ~= "delete" and value ~= "import" then return false end
    prefs().doodadAction = value
    D.Publish(); refresh()
    return true
end

-- What a player reads about a doodad: the Catalogue's name for its model, when it has one.
local function label(kind, fdid, uid)
    return E.ObjectRecords.ShownName(fdid, (kind == 2 and "Map building " or "Map doodad ") .. tostring(uid))
end

-- Clean Up's areas name their doodads and explain refusals the same way (CleanupArea.lua).
D.Label = label

-- A code in plain words (E.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if E.ReasonText then return E.ReasonText(reason, context, rest) end
    return reason
end

local Reasons = {
    Missing = "That doodad isn't in this realm's doodad list, so it can't be changed here.",
    Forbidden = "You need build rights in this phase to change its doodads.",
    ContextChanged = "You left the phase before the server answered, so nothing changed.",
    BadRequest = "The server couldn't read that doodad request.",
}
local function failure(op, reason)
    if reason == "Conflict" then
        return op == "Import" and "That doodad was already imported here." or op == "Restore" and
            "That doodad is already back." or "That doodad is already removed in this phase."
    end
    if reason == "runtime-too-old" then return "Cleaning up map doodads needs a newer version of Edit Mode." end
    if reason == "server-too-old" then return "This realm's server can't change map doodads yet." end
    if reason == "timeout" or reason == "result-expired" then
        return "The server didn't confirm the doodad change. Check the world before trying again."
    end
    return Reasons[reason] or plainReason(reason or "no reply")
end

D.Failure = failure

-- Sends one doodad request. done(entry, reason) gets the doodad's own reply entry when it changed, or nil and
-- the reason it did not.
function D.Request(op, uid, done)
    local service = E.ObjectService
    if not service then done(nil, "transport-unavailable"); return false end
    service:Ensure(function(ready, why)
        if not ready then done(nil, why or "unsupported"); return end
        if not service:Runtime(W.Feature.Doodads) then done(nil, "runtime-too-old"); return end
        if not service:ServerFeature(W.Feature.Doodads) then done(nil, "server-too-old"); return end
        local handle, reason = service:Doodad(op, { uid }, function(reply, status, why2, final)
            if status == "applied" then return end
            if not final then return end
            local entry = reply and reply.doodads and reply.doodads[1]
            if entry and entry.uid == uid and entry.status == W.Status.Ok then done(entry); return end
            local name
            if entry then for key, value in pairs(W.Status) do if value == entry.status then name = key end end end
            done(nil, name or why2 or status)
        end)
        if not handle then done(nil, reason) end
    end)
    return true
end

-- Ctrl+Z puts a deleted or imported doodad back, as Put back does; Ctrl+Y does the change again. Both go
-- through Edit Mode's history, beside object edits, and keep the Removed list row in step.
local function remember(item, name)
    local history = E.History
    if not (history and history.Record) or not item then return end
    local verb = item.op == "Import" and "Import " or "Delete "
    local removed = E.RemovedList
    history:Record({
        context = item.context, world = item.world, label = verb .. name,
        undoText = verb .. name, redoText = verb .. name,
        objects = { { name = name, spawn = "doodad " .. tostring(item.uid) } },
        undo = function(done)
            if item.status == "restored" then done(true); return true end
            if removed and removed.MarkDoodad then removed.MarkDoodad(item, "restoring") end
            D.PutBack(item, function(success, message, alreadyBack)
                local back = success or alreadyBack
                if removed and removed.MarkDoodad then removed.MarkDoodad(item, back and "restored" or "removed") end
                if back and message then feedback("Warning", message) end
                done(back, not back and message or nil)
                refresh()
            end)
            return true
        end,
        redo = function(done)
            if D.inFlight[item.uid] then return false, "That doodad is still being changed." end
            D.inFlight[item.uid] = item.op
            D.Request(item.op, item.uid, function(entry, reason)
                D.inFlight[item.uid] = nil
                if not entry then done(false, failure(item.op, reason)); refresh(); return end
                local spawn = entry.spawn ~= "0" and entry.spawn or false
                if removed and removed.MarkDoodad then removed.MarkDoodad(item, "removed", spawn) else item.spawn = spawn or nil end
                done(true)
                refresh()
            end)
            return true
        end,
    })
end

-- Changes one doodad (action 1 delete, 2 import): a world click's and a Nearby row's way. Returns whether a
-- request went out (not while one for that doodad is still waiting).
function D.Apply(uid, kind, fdid, action, x, y, z)
    if not uid or uid <= 0 then return false end
    if D.inFlight[uid] then return false end
    local op = action == 2 and "Import" or "Delete"
    local context, world = E.GetOperationContext and E.GetOperationContext(), E.Session and E.Session.world
    D.inFlight[uid] = op
    local name = label(kind, fdid, uid)
    D.Request(op, uid, function(entry, reason)
        D.inFlight[uid] = nil
        if not entry then feedback("Warning", failure(op, reason)); refresh(); return end
        local record = { uid = uid, kind = kind, fdid = fdid, op = op, name = name, x = x, y = y, z = z,
            spawn = entry.spawn ~= "0" and entry.spawn or nil, context = context, world = world }
        local item = E.RemovedList and E.RemovedList.CaptureDoodad and E.RemovedList.CaptureDoodad(record)
        if not item then record.doodad, record.status = true, "removed"; item = record end
        remember(item, name)
        if E.HousingSounds and op == "Delete" then pcall(E.HousingSounds.OnDeleted) end
        if op == "Import" then feedback("Success", name .. " is now an object you can edit.") end
        refresh()
        -- The Nearby window's doodad list drops it.
        local nearby = E.NearbyObjects
        if nearby and nearby.OnDoodadsChanged then nearby.OnDoodadsChanged({ { uid = uid, kind = kind } }) end
    end)
    return true
end
-- A click in doodad mode, from the runtime: the hovered doodad's unique ID and what to do with it.
function D.OnClick(uid, kind, fdid, action, x, y, z)
    D.Apply(uid, kind, fdid, action, x, y, z)
end

-- Put back: the doodad comes back for the phase; an imported one's gameobject is deleted after it.
function D.PutBack(item, done)
    D.Request("Restore", item.uid, function(entry, reason)
        if not entry then
            if done then done(false, failure("Restore", reason), reason == "Conflict") end
            return
        end
        if item.op ~= "Import" or not item.spawn then
            if done then done(true) end
            return
        end
        local editing = E.ObjectEditing
        local operation = editing and editing.Edit and editing.Edit({ targets = { { spawn = item.spawn } } }, { action = "Delete" },
            function(_, status)
                if status == "confirmed" then if done then done(true) end
                elseif status == "rejected" or status == "cancelled" or status == "unknown" then
                    if done then done(true, "The doodad is back, but its imported object couldn't be deleted. Delete it yourself.") end
                end
            end)
        if not operation and done then done(true, "The doodad is back, but its imported object couldn't be deleted. Delete it yourself.") end
    end)
end

-- Reads the runtime's click publications: the payload first, DOODADSEQ last.
local function poll()
    local seq = _G[P .. "DOODADSEQ"]
    if seq == nil or seq == D.seq then return end
    local first = D.seq == nil
    D.seq = seq
    -- A sequence already there when the addon loaded belongs to an earlier session.
    if first then return end
    if D.target ~= "doodads" or not (E.IsEditMode and E.IsEditMode()) then return end
    local world = tonumber(_G[P .. "DOODADWORLD"])
    local bridgeWorld = tonumber(_G[P .. "BRIDGEWORLD"])
    if world and bridgeWorld and bridgeWorld > 0 and world ~= bridgeWorld then return end
    D.OnClick(tonumber(_G[P .. "DOODADUID"]), tonumber(_G[P .. "DOODADKIND"]), tonumber(_G[P .. "DOODADFDID"]),
        tonumber(_G[P .. "DOODADACTION"]), tonumber(_G[P .. "DOODADX"]), tonumber(_G[P .. "DOODADY"]),
        tonumber(_G[P .. "DOODADZ"]))
end
D.Poll = poll
_G[P .. "DOODADMODE"] = 0
-- A Doodads choice the runtime or the server turns out not to support goes back to Objects, once, with the
-- reason, so the brush never outlines doodads it cannot change.
function D.CheckSupport()
    if D.target ~= "doodads" then return end
    local available, reason = D.Available()
    if available then return end
    D.target = "objects"
    feedback("Info", reason)
    D.Publish(); refresh()
end
if CreateFrame then
    local frame, checked = CreateFrame("Frame"), 0
    frame:SetScript("OnUpdate", function(_, elapsed)
        checked = checked + (tonumber(elapsed) or 0)
        if checked >= 1 then checked = 0; D.CheckSupport() end
        -- Doodad mode belongs to Clean Up: leaving it, or Edit Mode, turns the runtime's mode off too.
        local cleanup = E.LayoutsRuntime and E.LayoutsRuntime.Behavior() == "cleanup"
        local wanted = cleanup and D.target == "doodads" and (Modes[D.Action()] or 1) or 0
        if _G[P .. "DOODADMODE"] ~= wanted then _G[P .. "DOODADMODE"] = wanted end
        poll()
    end)
end
