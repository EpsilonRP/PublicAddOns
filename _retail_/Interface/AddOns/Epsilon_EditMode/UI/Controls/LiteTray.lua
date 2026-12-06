local _, EditMode = ...
-- Both hosts expose one Edit Mode entry point, with a floating fallback.
if not (EditMode.Build and EditMode.Build.tray) then return end

local registered = false
-- The hints' mouse art, inline: left and right buttons from dock1/mouse.tga (128x64).
local function MouseIcon(x)
    return ("|T%sdock1/mouse.tga:18:13:0:0:128:64:%d:%d:14:50|t "):format(EditMode.MEDIA, x, x + 26)
end
local function directX12() return EditMode.RunsDirectX12 ~= nil and EditMode.RunsDirectX12() end
function EditMode.TrayTooltipLines()
    if directX12() then return {"Edit Mode needs DirectX 11. The game is running DirectX 12."} end
    local dial = EditMode.GizmoDial
    local hidden = dial and dial.IsHidden and dial.IsHidden()
    return {MouseIcon(3)..(hidden and "Left-click to show the Edit Mode button." or "Left-click to hide the Edit Mode button."),
        MouseIcon(35)..(EditMode.IsEditMode() and "Right-click to leave Edit Mode." or "Right-click to enter Edit Mode.")}
end
function EditMode.ShowTrayTooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    -- The title names the key that enters and leaves Edit Mode, as bound.
    local state = EditMode.DockState
    local title = state and state.Titled and state.Titled("Edit Mode", state.Key("enterEditMode")) or "Edit Mode"
    GameTooltip:SetText(title, nil, nil, nil, nil, true)
    for _, line in ipairs(EditMode.TrayTooltipLines()) do GameTooltip:AddLine(line, 1, .82, 0) end
    GameTooltip:AddLine("Provides gizmo and mouse controls for placing gameobjects.", 1, 1, 1, true)
    GameTooltip:Show()
end
local events = CreateFrame("Frame")
local function RegisterTrayButton()
    if registered then return end
    local launcher = EpsilonLib and EpsilonLib.AddOnLauncher
    if not (launcher and type(launcher.new) == "function") and LibStub then
        local library = LibStub("EpsiLauncher-1.0", true)
        launcher = library and library.API
    end
    local button = _G.EpsilonEditModeLiteButton
    if not (launcher and type(launcher.new) == "function" and button) then return end

    -- EpsiLauncher accepts a premade frame and keeps its icon and glow.
    button.name = "Edit Mode"
    -- Its layout calls this extension even on premade frames, including during new(). The glow is
    -- sized as the launcher sizes its own icons' glow.
    function button:UpdateHighlightSize()
        local highlight = self:GetHighlightTexture()
        local w, h = self:GetSize()
        highlight:ClearAllPoints()
        highlight:SetPoint("CENTER")
        highlight:SetSize(w * 1.66, h * 1.66)
    end
    button:ClearAllPoints()
    launcher.new(button)
    registered = true
    button:Show()
    button:SetScript("OnDragStart", nil)
    button:SetScript("OnDragStop", nil)
    button:SetScript("OnEnter", EditMode.ShowTrayTooltip)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    -- Left-click shows or hides the Edit Mode button. The tray button stays checked while Edit Mode is on.
    button:RegisterForClicks("LeftButtonUp")
    button:SetScript("OnClick", function(self, mouse)
        if mouse ~= "LeftButton" then return end
        local dial = EditMode.GizmoDial
        -- Under DirectX 12 the Edit Mode button stays away, and either click offers DirectX 11.
        if directX12() then EditMode.OfferDirectX11()
        elseif dial then dial.SetHidden(not dial.IsHidden()) end
        self:SetChecked(EditMode.IsEditMode())
        if GameTooltip:GetOwner() == self then EditMode.ShowTrayTooltip(self) end
    end)
    -- Right-click enters or leaves Edit Mode once, on release over the button, however long it
    -- is held: the press only arms it, and a change during the hold is not repeated.
    button:HookScript("OnMouseDown", function(self, mouse)
        if mouse == "RightButton" then self.rightPress = {open=EditMode.IsMenuOpen()} end
    end)
    button:HookScript("OnMouseUp", function(self, mouse)
        if mouse ~= "RightButton" then return end
        local press = self.rightPress
        self.rightPress = nil
        if not press or not self:IsMouseOver() then return end
        if EditMode.GizmoDial then EditMode.GizmoDial.DismissTip() end
        -- Like the dial and the Toggle Edit Mode key, the tray never queues a change for after combat.
        if InCombatLockdown() then
            if EditMode.Feedback then EditMode.Feedback.Info("Edit Mode is unavailable in combat.") end
        elseif EditMode.IsMenuOpen() == press.open then EditMode.SetMenuOpen(not press.open) end
        self:SetChecked(EditMode.IsEditMode())
        if GameTooltip:GetOwner() == self then EditMode.ShowTrayTooltip(self) end
    end)
    button:HookScript("OnHide", function(self) self.rightPress = nil end)
    if _G.EpsilonEditModeTopControls then _G.EpsilonEditModeTopControls:Hide() end
    events:UnregisterEvent("ADDON_LOADED")
end

-- OptionalDeps handles the normal load order. Keep the floating control usable
-- when the tray is absent, and adopt it if the launcher is loaded later.
events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(_, _, name)
    if name == "Epsilon_Launcher" or name == "EpsilonLib" then RegisterTrayButton() end
end)
EditMode.RegisterLoginCallback(RegisterTrayButton)
