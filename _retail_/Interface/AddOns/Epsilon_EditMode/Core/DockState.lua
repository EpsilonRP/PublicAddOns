local _, EditMode = ...
local State = {}
EditMode.DockState = State

function State.Preferences()
    return EditMode.db and EditMode.db.dock1
end
function State.Enabled()
    return type(State.Preferences()) == "table"
end
local modeTools = {"move", "rotate", "scale"}
function State.Placing()
    local placing = EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 or
        (EditMode.SpawnWithGrab and EditMode.SpawnWithGrab.NeedsNativeActivity())
    local catalogue = _G.EpsilonGameobjectCatalogue
    local spawn = catalogue and catalogue.Cat and catalogue.Cat.Spawn
    if spawn and type(spawn.GetPreview) == "function" then placing = placing or spawn.GetPreview() ~= nil end
    return placing and true or false
end
function State.Snapshot()
    local actions = EditMode.LiteActions
    local target = actions and actions.Target()
    local session = EditMode.Session
    local record = target and session and session.observations[target.spawn]
    if record and (record.context ~= target.context or
        not EditMode.ObjectRecords.SameGuid(record.guid, target.guid)) then record = nil end
    local tool = EPSILON_EDIT_MODE_DELETEMODE == 1 and "cleanup"
        or EPSILON_EDIT_MODE_GRABMODE == 1 and "grab"
        or modeTools[tonumber(EPSILON_EDIT_MODE_MODE) or 1] or "move"
    return {target=target, record=record, full=true, world=EditMode.IsEditMode(), tool=tool,
        busy=actions and actions.Busy(target) or false, carrying=EPSILON_EDIT_MODE_CARRYACTIVE == 1,
        -- Released edits still saving do not hold the click mode, tool or shape (LiteActions.Interacting).
        interacting=actions and actions.Interacting and actions.Interacting() or false,
        -- What holds a native-backed Dock nudge (LiteActions.Holds; Busy where it is missing).
        holds=actions and (actions.Holds and actions.Holds(target) or not actions.Holds and actions.Busy(target)) or false,
        placing=State.Placing(), open=EditMode.IsMenuOpen() or EditMode.IsEditMode(),
        multiCount=EditMode.MultiSelection and EditMode.MultiSelection.Count() or 0,
        snap=EditMode.db and EditMode.db.liteSnap or {}, grab=EditMode.db and EditMode.db.liteGrab or {}}
end
function State.Run(action)
    if InCombatLockdown() then return false end
    local state = State.Snapshot()
    if action == "undo" or action == "redo" then
        local history, method = EditMode.History, action == "undo" and "Undo" or "Redo"
        if history and history["Can" .. method](history) then return history[method](history) end
        return false
    end
    if action == "snap" then return EditMode.LiteControls.ToggleSnap() end
    if action == "wheel" then return EditMode.LiteControls.CycleMousewheelRotation() end
    if action == "pivot" then return EditMode.SetPivotSpace(EPSILON_EDIT_MODE_SPACE == 1 and 0 or 1) end
    if action == "catalogue" then return EditMode.ToggleCatalogue() end
    if action == "world" then return EditMode.Menu.Run("world") end
    if action == "move" or action == "rotate" or action == "scale" then
        return EditMode.Tools.SetTool(({move=1,rotate=2,scale=3})[action])
    end
    if action == "cleanup" then
        if state.full and state.world and not state.busy then return EditMode.ToggleDeleteMode() end
        return false
    end
    if action == "grab" then
        if state.full and state.world then return EditMode.slash.grab("") end
        return EditMode.LiteControls.Grab(false)
    end
    if action == "copy" or action == "paste" or action == "customize" then return EditMode.Menu.Run(action) end
    if action == "delete" then
        if state.multiCount > 1 then
            return EditMode.MultiSelection.Delete(EditMode.GetSelectionToken(), EditMode.Session.world,
                tonumber(EPSILON_EDIT_MODE_MULTIREVISION))
        end
        return EditMode.LiteControls.Delete()
    end
    return false
end
local function keyLabel(id)
    local fullID=id=="snap" and "snapToggle" or id
    -- The entry, Gizmo Dial and Select keys work with the editor closed too; the rest are modal.
    if (EditMode.IsEditMode() or fullID=="enterEditMode" or fullID=="gizmoDial" or fullID=="selectPick")
        and EditMode.GetBinding then
        for _, definition in ipairs(EditMode.bindingDefinitions or {}) do
            if definition.id == fullID then return EditMode.FormatBindingKey(EditMode.GetBinding(fullID)) end
        end
    end
    for _, definition in ipairs(EditMode.liteBindingDefinitions or {}) do
        if definition.id == id then
            local key = type(GetBindingKey) == "function" and GetBindingKey(definition.command)
            return key and EditMode.FormatBindingKey(key) or ""
        end
    end
    return ""
end
-- The bar, hotbar and hints ask for about 35 key labels on every 0.1 s refresh. A label changes
-- only with the bindings (EditMode.bindingGeneration), a replaced saved-bindings table, or Edit
-- Mode opening or closing (closed, the menu labels come from the game's bindings).
local keyLabels,keyGeneration,keyMode,keyDB,keyBindings={}
function State.Key(id)
    local generation=EditMode.bindingGeneration
    if id==nil or generation==nil then return keyLabel(id) end
    local mode=EditMode.IsEditMode() and true or false
    local db=EpsilonEditModeDB
    local bindings=type(db)=="table" and db.bindings or nil
    if keyGeneration~=generation or keyMode~=mode or keyDB~=db or keyBindings~=bindings then
        keyLabels,keyGeneration,keyMode,keyDB,keyBindings={},generation,mode,db,bindings
    end
    local label=keyLabels[id]
    if label==nil then label=keyLabel(id);keyLabels[id]=label end
    return label
end
-- A tooltip title names the action's current key in parentheses, as "Snap (G)", and stays
-- plain while the action has none. KeyedTitle reads the key each time the tooltip draws.
function State.Titled(title,key)
    return key and key~="" and (title.." ("..key..")") or title
end
function State.KeyedTitle(title,id)
    return function() return State.Titled(title,State.Key(id)) end
end
