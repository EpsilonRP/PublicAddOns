local ADDON, EditMode = ...
-- The popup a bar menu or window holds open, and the 10 Hz driver that shows and hides the
-- editor's frames as Edit Mode opens and closes. BarUI.lua draws those frames.
local UI = {}
EditMode.DockUI = UI
local State = EditMode.DockState
function UI.ClosePopup()
    local popup = UI.popup
    UI.popup = nil
    if popup then popup:Hide() end
end
function UI.AdoptPopup(frame)
    if frame.dockPopup then return end
    frame.dockPopup = true
    frame:SetFrameStrata("FULLSCREEN_DIALOG") -- above the Gizmo Dial (FULLSCREEN)
    frame:EnableKeyboard(true)
    frame:SetPropagateKeyboardInput(true)
    frame:SetScript("OnKeyDown", function(self, key)
        self:SetPropagateKeyboardInput(key ~= "ESCAPE")
        if key == "ESCAPE" then self:Hide() end
    end)
    frame:HookScript("OnShow", function(self)
        self:SetPropagateKeyboardInput(true)
        EditMode.SetEscapeCapture(self, true)
    end)
    frame:HookScript("OnHide", function(self)
        EditMode.SetEscapeCapture(self, false)
        if UI.popup == self then UI.popup = nil end
    end)
    EditMode.SetEscapeCapture(frame, frame:IsShown())
end
local function applyVisibility()
    if EpsilonEditModeInstructions then
        EpsilonEditModeInstructions:Hide()
    end
    if EditMode.db and EditMode.BarUI then EditMode.BarUI.ApplyVisibility() end
end
-- Closed, one pass settles the editor's frames, popovers and click state. The 10 Hz driver
-- repeats it only when something that pass reads has changed: opening (every open tick
-- refreshes), the screen or window scale, a popover (one that stays open outside Edit Mode is
-- fitted to the screen), or a click behavior or paint pick left armed. Events
-- (DISPLAY_SIZE_CHANGED, entering and leaving) apply at once.
local CLOSED_INPUTS=10
local closedApplied,closedNow={},{}
local function readClosed(out)
    local db,menus,paint=EditMode.db,EditMode.BarMenus,EditMode.PaintBehavior
    local settings=EditMode.DockSettings and EditMode.DockSettings.frame
    out[1],out[2]=db,State.Enabled()
    out[3],out[4],out[5]=UIParent:GetWidth(),UIParent:GetHeight(),db and db.liteWindowScale
    out[6],out[7]=menus and menus.current or false,UI.popup or false
    out[8]=settings and settings:IsShown() or false
    out[9],out[10]=EPSILON_EDIT_MODE_CLICKNONE,paint and paint.armed or false
end
local function closedNowOpen() return EditMode.IsMenuOpen() or EditMode.IsEditMode() end
function UI.ApplyVisibility()
    applyVisibility()
    closedApplied.settled=EditMode.db~=nil and not closedNowOpen()
    if closedApplied.settled then readClosed(closedApplied) end
end
function UI.ClosedSettled()
    if not closedApplied.settled or closedNowOpen() then return false end
    readClosed(closedNow)
    for i=1,CLOSED_INPUTS do if closedNow[i]~=closedApplied[i] then return false end end
    return true
end
function UI.Refresh()
    if EditMode.BarUI then return EditMode.BarUI.Refresh() end
end

local driver, elapsed = (EditMode.DriverFrame or CreateFrame)("Frame"), 0
driver:RegisterEvent("ADDON_LOADED")
local whenAwake = EditMode.WhenAwake or function(fn) fn() end
whenAwake(function() driver:RegisterEvent("DISPLAY_SIZE_CHANGED") end)
driver:SetScript("OnEvent", function(_, event, name)
    if event == "ADDON_LOADED" and name ~= ADDON then return end
    EditMode.MigrateDockSettings(EditMode.db)
    if EditMode.DockConfig then EditMode.DockConfig.ApplyStored() end
    EditMode.LiteControls.Publish()
    UI.ApplyVisibility()
end)
driver:SetScript("OnUpdate", function(_, dt)
    -- World mouse buttons are camera controls, never a popup-dismiss gesture.
    elapsed = elapsed + dt
    if elapsed < .1 then return end
    elapsed = 0
    if State.Enabled() and not UI.ClosedSettled() then UI.ApplyVisibility() end
end)
if EditMode.RegisterEditModeCallback then EditMode.RegisterEditModeCallback(UI.ApplyVisibility, UI.ApplyVisibility) end
