local _, EditMode = ...
local Actions = { queue = {} }
EditMode.LiteActions = Actions

function Actions.Target()
    if not EditMode.LiteMode.IsToolsActive() then return end
    if EditMode.IsReleasingSelection and EditMode.IsReleasingSelection() then return end
    local session = EditMode.Session
    local target = session and session.targets[session.foreground]
    if not target and session and session.ManualSelectionHold then
        target = session:ManualSelectionHold()
    end
    if target and not target.interrupted and target.spawn and EditMode.ContextMatches(target.context) then return target end
end

-- An interaction a click mode change would cut short, including a tool switch that leaves one.
-- Saving released edits is not one: they reach the server whatever the selection or click mode
-- does next.
function Actions.Interacting()
    local tx = EditMode.Transactions
    return EPSILON_EDIT_MODE_DRAGGING == 1 or EPSILON_EDIT_MODE_CARRYACTIVE == 1
        or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 or EditMode.IsResolving()
        or (EditMode.IsReleasingSelection and EditMode.IsReleasingSelection())
        or EditMode.HasPendingAdoption() or (EditMode.Clipboard and EditMode.Clipboard.paste)
        or (EditMode.DockAppearance and EditMode.DockAppearance.pending)
        or (EditMode.GroupEditing and EditMode.GroupEditing.request)
        or (tx and tx.active and not tx.active.finished)
        or (tx and tx.queue and #tx.queue > 0)
        or false
end

-- Whether a key nudge of the target can start now, with its earlier edits still saving. The runtime
-- starts a gesture from the released poses of edits still waiting for the server, for one object
-- or a multi-selection; a saved group waits for its edits.
function Actions.CanNudge(target)
    -- Between incarnations (foreground zero) a tap would reach no native owner: it waits instead.
    local session = EditMode.Session
    if not target or not session or session.foreground == 0 or Actions.Interacting() then return false end
    if target.isGroup then return false end
    return true
end

-- What holds a native-backed nudge of the target: only an interaction under way or a selection
-- between incarnations.
function Actions.Holds(target)
    local session = EditMode.Session
    return Actions.Interacting() or (target and session and session.foreground == 0) or false
end

function Actions.Busy(target)
    local session, tx = EditMode.Session, EditMode.Transactions
    return EPSILON_EDIT_MODE_DRAGGING == 1 or EPSILON_EDIT_MODE_CARRYACTIVE == 1
        or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 or EditMode.IsResolving()
        or (EditMode.IsReleasingSelection and EditMode.IsReleasingSelection())
        or EditMode.HasPendingAdoption() or (EditMode.Clipboard and EditMode.Clipboard.paste)
        or (EditMode.DockAppearance and EditMode.DockAppearance.pending)
        or (EditMode.GroupEditing and EditMode.GroupEditing.request)
        or (tx and tx.active and not tx.active.finished)
        or (tx and tx.queue and #tx.queue > 0)
        or (target and session and session.foreground == 0)
        or (target and session:HasPending(target.spawn))
        or (session and session.outbound and #session.outbound > 0)
        or (EPSILON_EDIT_MODE_SEQ and EPSILON_EDIT_MODE_COMMITACK and EPSILON_EDIT_MODE_SEQ ~= EPSILON_EDIT_MODE_COMMITACK)
end

local function Owns(item, target)
    if not EditMode.ContextMatches(item.context) then return false end
    if not item.target then return target == nil end
    local original = item.target
    -- A transform may replace the GUID. Session keeps the captured spawn lease
    -- through its exact readback; an unrelated selection never inherits this queue.
    return target and target.spawn == original.spawn and target.world == original.world
        and (target.generation == original.generation or
            EditMode.ObjectRecords.SameGuid(target.guid, original.guid))
end

function Actions.Run(callback, needsSelection)
    if not EditMode.LiteMode.IsToolsActive() then return false end
    local target = Actions.Target()
    if needsSelection and not target then return false end
    if #Actions.queue == 0 and not Actions.Busy(target) and callback() ~= "pending" then return true end
    if #Actions.queue >= 32 then
        EditMode.Feedback.Warning("Too many actions are waiting. Give it a moment.")
        return false
    end
    Actions.queue[#Actions.queue + 1] = { callback=callback, target=target,
        context=EditMode.GetOperationContext() }
    return true
end

-- Whether an action Run accepted is still waiting. Tick drops the queue when its target changes.
function Actions.IsQueued(callback)
    for _, item in ipairs(Actions.queue) do
        if item.callback == callback then return true end
    end
    return false
end

function Actions.RebindSelection(previous, current)
    if not previous or not current then return end
    for _, item in ipairs(Actions.queue) do
        if item.target == previous then item.target = current end
    end
end

function Actions.Tick()
    if EditMode.OperationLog then pcall(EditMode.OperationLog.Tick) end
    if EditMode.Tools and EditMode.Tools.ApplyDeferred then EditMode.Tools.ApplyDeferred() end
    if not EditMode.LiteMode.IsToolsActive() then
        if #Actions.queue > 0 then Actions.queue = {} end
        return
    end
    local request = EditMode.GroupEditing and EditMode.GroupEditing.request
    if request and request.owns and request.owns() == nil then return end
    local item, target = Actions.queue[1], Actions.Target()
    if not item then return end
    if not Owns(item, target) then Actions.queue = {}; return end
    if Actions.Busy(target) then return end
    if item.callback() ~= "pending" then table.remove(Actions.queue, 1) end
end

local driver = (EditMode.DriverFrame or CreateFrame)("Frame")
driver:SetScript("OnUpdate", Actions.Tick)
local whenAwake = EditMode.WhenAwake or function(fn) fn() end
whenAwake(function()
    driver:RegisterEvent("LOADING_SCREEN_ENABLED")
    driver:RegisterEvent("LOADING_SCREEN_DISABLED")
end)
driver:SetScript("OnEvent", function(_, event)
    if EditMode.OperationLog then pcall(EditMode.OperationLog.SetLoading, event == "LOADING_SCREEN_ENABLED") end
end)
