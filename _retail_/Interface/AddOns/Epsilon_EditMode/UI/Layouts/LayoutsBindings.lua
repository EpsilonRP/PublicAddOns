local _, E = ...
local function bind(name, action, legacy)
    local button = _G[name] or CreateFrame("Button",name,UIParent)
    local previous = button:GetScript("OnClick")
    E.SetProtectedBindingHandler(button,function(self,...)
        if E.LayoutFrames.Active() then return action(self,...) end
        if legacy then return legacy(self,...) end
        if previous then return previous(self,...) end
    end)
end
for _,id in ipairs({"move","rotate","scale"}) do
    bind("EpsilonEditModeBind"..id:gsub("^%l",string.upper),function() E.LayoutsRuntime.SetTool(id) end)
end
for _,item in ipairs({{"Select","select"},{"Grab","grab"},{"DeleteMode","cleanup"},{"Paint","paint"}}) do
    -- Shortcuts select a behavior; only its active bar button toggles it off.
    bind("EpsilonEditModeBind"..item[1],function() E.LayoutsRuntime.SetBehavior(item[2],false) end)
end
local function toggleCatalogue() return E.ToggleCatalogue() end
bind("EpsilonEditModeBindCatalogue",toggleCatalogue,toggleCatalogue)
bind("EpsilonEditModeBindNearby",function() E.NearbyObjects.Toggle() end)
for slot=1,10 do bind("EpsilonEditModeBindHotbar"..slot,function() E.Hotbar.Use(slot) end) end

local escape=CreateFrame("Frame",nil,UIParent)
escape:EnableKeyboard(true);escape:SetPropagateKeyboardInput(true)
-- It sees every key press, so it waits for Edit Mode to wake (Dormancy.lua).
if E.WhenAwake then escape:Hide();E.WhenAwake(function() escape:Show() end) end
local escapeHeld,escapeConsumed=false,false
function E.RefreshLayoutsEscape()
    local p=E.LayoutFrames.Preferences()
    local active=E.LayoutFrames.Active() and E.IsEditMode() and
        ((E.Hotbar and E.Hotbar.sampling) or (p and not p.locked) or
        (E.PaintBehavior and (E.PaintBehavior.GetPickup() or E.PaintBehavior.armed)) or E.LayoutsRuntime.PivotState().picking)
    E.SetEscapeCapture(escape,active)
end
local function ownerName(owner)
    if type(owner)~="table" then return tostring(owner) end
    local ok,name=pcall(function() return owner.GetDebugName and owner:GetDebugName() or owner.GetName and owner:GetName() end)
    return ok and name or tostring(owner)
end
-- Returns whether Escape was used, and what it did or what kept it from clearing the selection.
local function escapeAction(self)
    if not E.LayoutFrames.Active() then return false,"other-look" end
    if E.IsKeyboardInputProtected() then return false,"keyboard-owned" end
    local owner=E.EscapeCaptureOwner(self)
    if owner then return false,"popup "..ownerName(owner) end
    if E.BarMenus.current and E.BarMenus.current:IsShown() then return false,"bar-menu" end
    -- Outside Edit Mode the key is the game's, whatever was left waiting inside it.
    if not E.IsEditMode() then return false,"editor-closed" end
    if E.Hotbar and E.Hotbar.sampling then E.Hotbar.CancelSample();return true,"hotbar-sample"
    elseif E.PaintBehavior and E.PaintBehavior.GetPickup() then E.PaintBehavior.SetPickup(false);return true,"paint-pickup"
    elseif E.PaintBehavior and E.PaintBehavior.GetErase() then E.PaintBehavior.SetErase(false);return true,"paint-eraser"
    elseif E.LayoutsRuntime.PivotState().picking then E.LayoutsRuntime.CancelPivot();return true,"pivot-pick"
    elseif not E.LayoutFrames.Preferences().locked then E.LayoutFrames.SetLocked(true);return true,"lock-frames"
    elseif E.PaintBehavior and E.PaintBehavior.armed then E.PaintBehavior.Arm(false);E.LayoutsRuntime.SetBehavior("none",false);return true,"paint-off"
    elseif E.IsReleasingSelection() then return false,"releasing"
    end
    local state=E.DockState.Snapshot()
    -- Native gestures keep their Escape cancellation before ordinary selection input.
    if state.carrying then return false,"carrying" end
    if state.placing then return false,"placing" end
    if EPSILON_EDIT_MODE_DRAGGING==1 then return false,"dragging" end
    if not (E.GetSelectionToken()>0 or state.target) then return false,"no-selection" end
    E.DropSelection("Selection cleared with Escape.")
    return true,"cleared"
end
-- One frame log line per press in Edit Mode, so a press that clears nothing says why.
local function noteEscape(ok,handled,why)
    local log=_G.EpsilonEditMode_FrameDiagnostics
    if type(log)~="function" or not E.IsEditMode() then return end
    local spawn=E.SpawnWithGrab
    local cat=_G.EpsilonGameobjectCatalogue
    local catSpawn=cat and cat.Cat and cat.Cat.Spawn
    local target=E.LiteActions and E.LiteActions.Target()
    pcall(log,1,"escape",("Escape %s: %s (gen=%s target=%s carry=%s preview=%s drag=%s grabSpawn=%s cataloguePreview=%s)"):format(
        not ok and "failed" or handled and "used" or "passed",tostring(why),tostring(E.GetSelectionToken()),
        target and tostring(target.spawn) or "none",tostring(EPSILON_EDIT_MODE_CARRYACTIVE),tostring(EPSILON_EDIT_MODE_PREVIEWACTIVE),
        tostring(EPSILON_EDIT_MODE_DRAGGING),tostring(spawn and spawn.NeedsNativeActivity and spawn.NeedsNativeActivity()),
        tostring(catSpawn and catSpawn.GetPreview and catSpawn.GetPreview())))
end
escape:SetScript("OnKeyDown",function(self,key)
    self:SetPropagateKeyboardInput(true)
    if key~="ESCAPE" then return end
    if escapeHeld then self:SetPropagateKeyboardInput(not escapeConsumed);return end
    escapeHeld=true
    local failure
    local ok,handled,why=xpcall(function() return escapeAction(self) end,function(err) failure=err;return err end)
    pcall(noteEscape,ok,handled,ok and why or failure)
    handled=ok and handled or false
    escapeConsumed=handled
    self:SetPropagateKeyboardInput(not handled)
    if handled then C_Timer.After(0,E.RefreshLayoutsEscape) end
    if not ok and geterrorhandler then geterrorhandler()(failure) end
end)
escape:SetScript("OnKeyUp",function(self,key)
    if key~="ESCAPE" then return end
    self:SetPropagateKeyboardInput(not escapeConsumed)
    escapeHeld,escapeConsumed=false,false
end)
escape:SetScript("OnUpdate",function(self)
    -- Focus changes or a higher popup can prevent this frame receiving key-up.
    if escapeHeld and type(IsKeyDown)=="function" and not IsKeyDown("ESCAPE") then
        escapeHeld,escapeConsumed=false,false
        self:SetPropagateKeyboardInput(true)
    end
end)
