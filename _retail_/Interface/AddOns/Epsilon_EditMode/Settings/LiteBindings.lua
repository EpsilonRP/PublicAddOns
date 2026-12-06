local _, EditMode = ...

BINDING_HEADER_EPSILON_EDIT_MODE_LITE = "Edit Mode"
BINDING_HEADER_EPSILON_EDIT_MODE_LITE_GIZMOS = "Gizmos"
BINDING_HEADER_EPSILON_EDIT_MODE_LITE_SELECTION = "Selection and Editing"
BINDING_HEADER_EPSILON_EDIT_MODE_LITE_GRABBING = "Grabbing and Spawning"
BINDING_HEADER_EPSILON_EDIT_MODE_LITE_SNAPPING = "Snapping"
BINDING_HEADER_EPSILON_EDIT_MODE_LITE_MOVEMENT = "Object Movement"
BINDING_HEADER_EPSILON_EDIT_MODE_LITE_CAMERA = "Camera and Visibility"
EditMode.liteBindingDefinitions = {
    { id = "cycleGizmo", label = "Cycle Gizmo", command = "EPSILON_EDIT_MODE_LITE_CYCLE_GIZMO" },
    { id = "move", label = "Move", command = "EPSILON_EDIT_MODE_LITE_MOVE" },
    { id = "rotate", label = "Rotate", command = "EPSILON_EDIT_MODE_LITE_ROTATE" },
    { id = "scale", label = "Scale", command = "EPSILON_EDIT_MODE_LITE_SCALE" },
    { id = "pivot", label = "Toggle Pivot", command = "EPSILON_EDIT_MODE_LITE_PIVOT" },
    { id = "select", label = "Select", command = "EPSILON_EDIT_MODE_LITE_SELECT" },
    { id = "group", label = "Select Group", command = "EPSILON_EDIT_MODE_LITE_SELECT_GROUP" },
    { id = "deselect", label = "Deselect", command = "EPSILON_EDIT_MODE_LITE_DESELECT" },
    { id = "delete", label = "Delete", command = "EPSILON_EDIT_MODE_LITE_DELETE" },
    { id = "copy", label = "Copy Object", command = "EPSILON_EDIT_MODE_MENU_COPY" },
    { id = "paste", label = "Paste Object", command = "EPSILON_EDIT_MODE_MENU_PASTE" },
    { id = "undo", label = "Undo", command = "EPSILON_EDIT_MODE_LITE_UNDO" },
    { id = "redo", label = "Redo", command = "EPSILON_EDIT_MODE_LITE_REDO" },
    { id = "grab", label = "Grab", command = "EPSILON_EDIT_MODE_LITE_GRAB" },
    { id = "cycleMousewheelRotation", label = "Cycle Mousewheel Rotation", command = "EPSILON_EDIT_MODE_LITE_CYCLE_MOUSEWHEEL_ROTATION" },
    { id = "randomizeTurn", label = "Toggle Spawn Turn", command = "EPSILON_EDIT_MODE_LITE_RANDOMIZE_TURN" },
    { id = "randomizeScale", label = "Toggle Spawn Scale", command = "EPSILON_EDIT_MODE_LITE_RANDOMIZE_SCALE" },
    { id = "snap", label = "Toggle Snap", command = "EPSILON_EDIT_MODE_LITE_SNAP" },
    { id = "fromSelected", label = "Align Grid From Selected", command = "EPSILON_EDIT_MODE_LITE_SET_FROM_SELECTED" },
    { id = "nudgeForward", label = "Move Forward", command = "EPSILON_EDIT_MODE_LITE_NUDGE_FORWARD" },
    { id = "nudgeBack", label = "Move Back", command = "EPSILON_EDIT_MODE_LITE_NUDGE_BACK" },
    { id = "nudgeLeft", label = "Move Left", command = "EPSILON_EDIT_MODE_LITE_NUDGE_LEFT" },
    { id = "nudgeRight", label = "Move Right", command = "EPSILON_EDIT_MODE_LITE_NUDGE_RIGHT" },
    { id = "nudgeUp", label = "Move Up", command = "EPSILON_EDIT_MODE_LITE_NUDGE_UP" },
    { id = "nudgeDown", label = "Move Down", command = "EPSILON_EDIT_MODE_LITE_NUDGE_DOWN" },
    { id = "nudgeTurnLeft", label = "Turn Left", command = "EPSILON_EDIT_MODE_MENU_TURN_LEFT" },
    { id = "nudgeTurnRight", label = "Turn Right", command = "EPSILON_EDIT_MODE_MENU_TURN_RIGHT" },
    { id = "nudgeScaleDown", label = "Scale Down", command = "EPSILON_EDIT_MODE_MENU_SCALE_DOWN" },
    { id = "nudgeScaleUp", label = "Scale Up", command = "EPSILON_EDIT_MODE_MENU_SCALE_UP" },
    { id = "noclipMovement", label = "Toggle Noclip Movement", command = "EPSILON_EDIT_MODE_LITE_NOCLIP_MOVEMENT" },
    { id = "noclipCamera", label = "Toggle Noclip Camera", command = "EPSILON_EDIT_MODE_LITE_NOCLIP_CAMERA" },
    { id = "wmoInteriors", label = "Toggle Show WMO interiors", command = "EPSILON_EDIT_MODE_LITE_WMO_INTERIORS" },
}

local definitions = {}
for _, definition in ipairs(EditMode.liteBindingDefinitions) do
    definitions[definition.id] = definition
    _G["BINDING_NAME_" .. definition.command] = definition.label
end

-- Bindings.xml registers unassigned commands. WoW owns assignment, conflict handling,
-- persistence and binding profiles; the retired private SavedVariables map is not applied.
local nudges = {nudgeForward=1, nudgeBack=2, nudgeLeft=3, nudgeRight=4, nudgeUp=5, nudgeDown=6}
function EditMode.LiteMovementUsesCopyKey(id)
    if not nudges[id] then return false end
    local copyKey = EditMode.GetModifierBinding("duplicate")
    local first, second = GetBindingKey(definitions[id].command)
    for _, key in pairs({first, second}) do
        -- Strip WoW's chord prefixes without splitting punctuation keys like '-'.
        local base = key
        while true do
            local modifier, rest = base:match("^(%u+)%-(.+)$")
            if modifier ~= "ALT" and modifier ~= "CTRL" and modifier ~= "SHIFT" then break end
            if modifier == copyKey then return true end
            base = rest
        end
        if base == copyKey then return true end
    end
    return false
end
function EditMode.LiteCopyMovementLabels()
    local labels = {}
    for _, definition in ipairs(EditMode.liteBindingDefinitions) do
        if EditMode.LiteMovementUsesCopyKey(definition.id) then
            labels[#labels + 1] = definition.label
        end
    end
    return labels
end
local held = {}
local pressedAt = {}
local mouseNudge = false
local function BindingsActive(fromMouse)
    -- Full keeps the shared tools available, but owns its own shortcuts.
    return (fromMouse or not (EditMode.IsEditMode and EditMode.IsEditMode())) and EditMode.LiteMode.IsToolsActive()
end
local nudgeOwner
local nudgeCarry
local nudgeGeneration = 0
local PREFIX = "EPSILON_EDIT_MODE_LITENUDGE"
local released = false
local function NudgeChanged()
    local value = (tonumber(EPSILON_EDIT_MODE_LITENUDGE_DIRTY) or 0) + 1
    EPSILON_EDIT_MODE_LITENUDGE_DIRTY = value < 9007199254740991 and value or 1
end
local function ReleaseNudges(cancelPending)
    -- A queued tap can outlive its key-up and an earlier hold's cleanup.
    if cancelPending then nudgeGeneration = nudgeGeneration + 1 end
    if released then return end
    released = true
    nudgeOwner = nil
    nudgeCarry = nil
    mouseNudge = false
    for id, index in pairs(nudges) do
        if type(EpsilonEditMode_NudgeHeldInput) == "function" then
            pcall(EpsilonEditMode_NudgeHeldInput,EPSILON_EDIT_MODE_BRIDGEWORLD or 0,
                EditMode.GetSelectionToken(),index-1,0,0,0)
        end
        held[id] = nil
        pressedAt[id] = nil
        _G[PREFIX..index.."H"] = 0
        _G[PREFIX..index.."B"] = 0
    end
    NudgeChanged()
end
EditMode.ReleaseLiteNudges = ReleaseNudges
local function PublishNudgeEdge(index, down, copyBound, elapsed, snapAtPress, copyAtPress)
    if type(EpsilonEditMode_NudgeHeldInput) ~= "function" then return end
    local snapped=(EPSILON_EDIT_MODE_LITESNAPMODE or 0) ~= 0
    if EditMode.ModifierBindingDown("tempSnap") then snapped=not snapped end
    if snapAtPress~=nil then snapped=snapAtPress end
    local copy=copyAtPress
    if copy==nil then copy=EditMode.ModifierBindingDown("duplicate") and not copyBound end
    pcall(EpsilonEditMode_NudgeHeldInput,EPSILON_EDIT_MODE_BRIDGEWORLD or 0,
        EditMode.GetSelectionToken(),index-1,down and 1 or 0,snapped and 1 or 0,
        copy and 1 or 0, elapsed)
end
local function ResumesNudgeCollection()
    if type(EpsilonEditMode_CanResumeNudgeInput) ~= "function" then return false end
    local ok,ready=pcall(EpsilonEditMode_CanResumeNudgeInput,EPSILON_EDIT_MODE_BRIDGEWORLD or 0,
        EditMode.GetSelectionToken())
    return ok and ready==1
end
local function RunBinding(id, down, fromMouse)
    local index = nudges[id]
    local dockNudge = id == "nudgeTurnLeft" or id == "nudgeTurnRight" or id == "nudgeScaleDown" or id == "nudgeScaleUp"
    if dockNudge and down == false then
        if EditMode.DockNudge then return EditMode.DockNudge.Run(id, false) end
        return
    end
    -- Always release even when Lite, combat or keyboard focus changed since key-down.
    if index and down == false then
        local input=pressedAt[id]
        if input then
            input.finished=GetTime()
            if input.published then PublishNudgeEdge(index,false,false) end
        end
        held[id]=nil; _G[PREFIX..index.."H"]=0; _G[PREFIX..index.."B"]=0; NudgeChanged(); return
    end
    if not definitions[id] or not BindingsActive(fromMouse) or InCombatLockdown() then return end
    if EditMode.IsKeyboardInputProtected() then return end
    if dockNudge then
        if EditMode.DockNudge then return EditMode.DockNudge.Run(id, true) end
        return
    end
    if index then
        local carrying = EPSILON_EDIT_MODE_CARRYACTIVE == 1
        if carrying and (not EditMode.LiteActions.Target() or
            EditMode.IsResolving() or EditMode.HasPendingAdoption()) then return end
        if held[id] then return end
        held[id] = true
        local input={started=GetTime()}
        pressedAt[id]=input
        released = false
        -- Either binding slot may reserve the Copy key for this movement action.
        -- Keep that decision through this press, including native hold/repeat.
        local copyBound = not fromMouse and EditMode.LiteMovementUsesCopyKey(id)
        local snapped = (EPSILON_EDIT_MODE_LITESNAPMODE or 0) ~= 0
        if EditMode.ModifierBindingDown("tempSnap") then snapped = not snapped end
        local channel = (EditMode.ModifierBindingDown("duplicate") and not copyBound and "D" or "") .. (snapped and "S" or "F")
        local generation = nudgeGeneration
        local function dispatch()
            if generation ~= nudgeGeneration or not BindingsActive(fromMouse) or InCombatLockdown() or
                EditMode.IsKeyboardInputProtected() then return end
            released = false
            if carrying ~= (EPSILON_EDIT_MODE_CARRYACTIVE == 1) then return end
            nudgeOwner = EditMode.LiteActions.Target and EditMode.LiteActions.Target()
            nudgeCarry = carrying
            mouseNudge = fromMouse == true
            _G[PREFIX.."OWNER"] = EditMode.GetSelectionToken()
            _G[PREFIX.."WORLD"] = EPSILON_EDIT_MODE_BRIDGEWORLD
            _G[PREFIX.."CARRY"] = carrying and 1 or 0
            local key = PREFIX..index..channel
            _G[key] = (_G[key] or 0) + 1
            if pressedAt[id]==input then
                _G[PREFIX..index.."B"] = held[id] and copyBound and 1 or 0
                _G[PREFIX..index.."H"] = held[id] and 1 or 0
            end
            if not input.finished then
                PublishNudgeEdge(index,true,copyBound);input.published=true
            else PublishNudgeEdge(index,false,copyBound,math.max(0,input.finished-input.started),snapped,channel:sub(1,1)=="D") end
            NudgeChanged()
        end
        local moving = false
        for _, axis in pairs(nudges) do if _G[PREFIX..axis.."H"] == 1 then moving = true end end
        -- Anchor movement is live input to the current Grab, so it must not wait in the
        -- ordinary action queue until that placement has ended.
        -- A tap on an object whose last edit is still saving moves it now: it no longer waits
        -- in the action queue behind that edit's server reply.
        local actions = EditMode.LiteActions
        if carrying or (moving and _G[PREFIX.."OWNER"] == EditMode.GetSelectionToken())
            or ResumesNudgeCollection() or (actions.CanNudge and (not actions.queue or #actions.queue == 0) and
                actions.CanNudge(actions.Target())) then dispatch()
        else actions.Run(dispatch, true) end
    elseif id == "copy" then
        if EditMode.CopySelection then EditMode.CopySelection() end
    elseif id == "paste" then
        if EditMode.PasteClipboard then EditMode.PasteClipboard() end
    elseif id == "undo" or id == "redo" then
        -- Pressed while the last edit is still on its way to the server, Undo waits for it in the
        -- action queue instead of being refused, so it undoes that edit a moment later.
        local history, actions = EditMode.History, EditMode.LiteActions
        local run = history and function() if id == "undo" then history:Undo() else history:Redo() end end
        if run and not (actions and actions.Run and actions.Run(run)) then run() end
    elseif id == "select" or id == "group" or id == "deselect" then
        EditMode.GroupEditing.RunLiteSelection(id)
    elseif id == "grab" then EditMode.LiteControls.Grab(EditMode.ModifierBindingDown("duplicate"))
    elseif id == "delete" then EditMode.LiteControls.Delete()
    elseif id == "fromSelected" then EditMode.LiteControls.AlignmentFromSelected()
    elseif id == "snap" then EditMode.LiteControls.ToggleSnap()
    elseif id == "cycleMousewheelRotation" then EditMode.LiteControls.CycleMousewheelRotation()
    elseif id == "randomizeTurn" or id == "randomizeScale" then
        if EditMode.GrabTransform then EditMode.GrabTransform.ToggleEnabled(id == "randomizeTurn" and "z" or "scale") end
    elseif id == "noclipMovement" or id == "noclipCamera" or id == "wmoInteriors" then
        local noclip = EditMode.LiteNoclip
        if not noclip then return end
        -- After Edit Mode closes, a choice whose Keep option is off would have no effect until
        -- Edit Mode opens again, so the key leaves it alone and says what it needs.
        local keep = id == "noclipMovement" and "movement" or id == "noclipCamera" and "camera" or "wmoInteriors"
        if noclip.FeatureActive and not noclip.FeatureActive(keep) then
            local label = keep == "movement" and "Noclip movement" or keep == "camera" and "Noclip camera" or "WMO interiors"
            if EditMode.Feedback then
                EditMode.Feedback.Warning("To use this key after Edit Mode closes, turn on " .. label ..
                    " under Keep on after Edit Mode closes in Settings.")
            end
            return
        end
        if id == "noclipMovement" then noclip.SetMovement(not noclip.MovementEnabled())
        elseif id == "noclipCamera" then noclip.SetCamera(not noclip.CameraEnabled())
        else noclip.SetWmoInteriors(not noclip.WmoInteriorsEnabled()) end
    else EditMode.RunLiteTool(id) end
end
function EditMode.RunLiteBinding(id, down)
    return RunBinding(id, down, false)
end
-- Mouse controls share native repeat/Undo ownership without changing Full's key priority.
function EditMode.RunMenuNudge(id, down)
    if nudges[id] then return RunBinding(id, down, true) end
end
local nudgeGuard = (EditMode.DriverFrame or CreateFrame)("Frame")
nudgeGuard:SetScript("OnUpdate", function()
    if mouseNudge and not IsMouseButtonDown("LeftButton") then ReleaseNudges(); return end
    if not BindingsActive(mouseNudge) or InCombatLockdown() or EditMode.IsKeyboardInputProtected() then
        ReleaseNudges(not released and not BindingsActive(mouseNudge)); return
    end
    if not nudgeOwner then return end
    if nudgeCarry ~= (EPSILON_EDIT_MODE_CARRYACTIVE == 1) then ReleaseNudges(); return end
    local target = EditMode.LiteActions.Target()
    if target and target.world == nudgeOwner.world and target.context == nudgeOwner.context and
        target.spawn == nudgeOwner.spawn and (target.generation == nudgeOwner.generation or
            EditMode.ObjectRecords.SameGuid(target.guid, nudgeOwner.guid)) then
        _G[PREFIX.."OWNER"] = target.generation
        nudgeOwner = target
    elseif (not target or (target.spawn == nudgeOwner.spawn and target.world == nudgeOwner.world
        and target.context == nudgeOwner.context)) and EditMode.Session:HasPending(nudgeOwner.spawn) then
        -- Wait for this transform's correlated replacement, without transferring
        -- its key hold to an unresolved or unrelated object.
        _G[PREFIX.."OWNER"] = 0
    else ReleaseNudges() end
end)
ReleaseNudges()

-- Both Blizzard binding windows capture keys without EditBox focus, including
-- action-bar Quick Keybind mode. Ordinary settings pages do not own the keyboard.
local hooked = {}
local function ProtectBindingUI()
    for _, name in ipairs({"KeyBindingFrame", "QuickKeybindFrame"}) do
        local frame = _G[name]
        if frame and not hooked[frame] then
            hooked[frame] = true
            frame:HookScript("OnShow", function(self) EditMode.SetKeyboardCapture(self, true) end)
            frame:HookScript("OnHide", function(self) EditMode.SetKeyboardCapture(self, false) end)
            EditMode.SetKeyboardCapture(frame, frame:IsShown())
        end
    end
end
local events = CreateFrame("Frame")
events:SetScript("OnEvent", function(_, event, name)
    if event == "UPDATE_BINDINGS" then
        ReleaseNudges()
        if EditMode.PublishBindingGlobals then EditMode.PublishBindingGlobals() end
        if EditMode.RefreshEditModeBindings then EditMode.RefreshEditModeBindings() end
        -- The Keys outside Edit Mode page shows the game's keys; repaint it when they change.
        if EditMode.DockSettings and EditMode.DockSettings.Refresh then EditMode.DockSettings.Refresh() end
    elseif name == "Blizzard_BindingUI" then ProtectBindingUI() end
end)
local whenAwake = EditMode.WhenAwake or function(fn) fn() end
whenAwake(function()
    events:RegisterEvent("ADDON_LOADED")
    events:RegisterEvent("UPDATE_BINDINGS")
    ProtectBindingUI()
end)
