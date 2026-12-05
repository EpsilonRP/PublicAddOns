local _, EditMode = ...
local light = EpsilonEditModeBar
local settingsMenu, modifierPanel

local function Panel(name, parent, width, height, title)
    local panel = CreateFrame("Frame", name, parent, "BackdropTemplate")
    panel:SetSize(width, height)
    panel:SetFrameStrata("DIALOG")
    panel:SetClampedToScreen(true)
    panel:EnableMouse(true)
    EditMode.LiteUI.ApplyPopupBackdrop(panel)
    local label = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("TOP", 0, -14)
    label:SetText(title)
    EditMode.LiteButtonSkin.Font(label, 13)
    local close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 0, 0)
    close:SetScript("OnClick", function() panel:Hide() end)
    table.insert(UISpecialFrames, name)
    panel:Hide()
    return panel
end

function EditMode.OpenLiteModifierBindings()
    if InCombatLockdown() then
        EditMode.Feedback.Warning("You can't change Edit Mode keys in combat.")
        return
    end
    if settingsMenu then settingsMenu:Hide() end
    if not modifierPanel then
        modifierPanel = Panel("EpsilonEditModeLiteModifierBindings", light, 360, 242, "Modifier Keys")
        modifierPanel:SetPoint("CENTER", UIParent, "CENTER")
        modifierPanel:SetMovable(true)
        local drag = CreateFrame("Button", nil, modifierPanel)
        drag:SetPoint("TOPLEFT", 6, -4)
        drag:SetPoint("TOPRIGHT", -38, -4)
        drag:SetHeight(26)
        drag:RegisterForDrag("LeftButton")
        drag:SetScript("OnDragStart", function() modifierPanel:StartMoving() end)
        drag:SetScript("OnDragStop", function() modifierPanel:StopMovingOrSizing() end)
        local buttons = {}
        local prompt = modifierPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        prompt:SetPoint("TOPLEFT", 18, -174)
        prompt:SetWidth(324)
        prompt:SetJustifyH("LEFT")
        EditMode.LiteButtonSkin.Font(prompt, 11)
        local hint = "Click a binding, then press one key. Ctrl, Alt and Shift are supported. Choosing another action's key swaps their bindings."
        local function FinishCapture()
            modifierPanel.bindingId = nil
            modifierPanel:EnableKeyboard(false)
            EditMode.SetKeyboardCapture(modifierPanel, false)
            prompt:SetText(hint)
            EditMode.RefreshLiteModifierBindings()
        end
        function EditMode.RefreshLiteModifierBindings()
            for id, button in pairs(buttons) do
                button:SetText(id == modifierPanel.bindingId and "Press a key" or
                    EditMode.FormatBindingKey(EditMode.GetModifierBinding(id)))
            end
        end
        for index, definition in ipairs(EditMode.modifierBindingDefinitions) do
            local label = modifierPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            label:SetPoint("TOPLEFT", 18, -53 - (index - 1) * 37)
            label:SetText(definition.label)
            EditMode.LiteButtonSkin.Font(label, 11)
            local button = CreateFrame("Button", nil, modifierPanel)
            button:SetSize(100, 27)
            button:SetPoint("TOPRIGHT", -18, -46 - (index - 1) * 37)
            EditMode.LiteButtonSkin.Apply(button, "watch", 11)
            buttons[definition.id] = button
            button:SetScript("OnClick", function()
                if InCombatLockdown() then return end
                modifierPanel.bindingId = definition.id
                EditMode.ReleaseLiteNudges()
                EditMode.SetKeyboardCapture(modifierPanel, true)
                modifierPanel:EnableKeyboard(true)
                modifierPanel:SetPropagateKeyboardInput(false)
                prompt:SetText("Press one key for " .. definition.label .. ". Escape cancels.")
                EditMode.RefreshLiteModifierBindings()
            end)
        end
        modifierPanel:SetScript("OnKeyDown", function(self, raw)
            if not self.bindingId then return end
            local key, reason = EditMode.NormalizeModifierKey(raw)
            if reason == "cancel" then FinishCapture(); return end
            if not key then prompt:SetText(reason); return end
            local ok, errorText = EditMode.SetModifierBinding(self.bindingId, key)
            if ok then FinishCapture() else prompt:SetText(errorText) end
        end)
        modifierPanel:SetScript("OnShow", FinishCapture)
        modifierPanel:SetScript("OnHide", FinishCapture)
        modifierPanel:RegisterEvent("PLAYER_REGEN_DISABLED")
        modifierPanel:SetScript("OnEvent", FinishCapture)
    end
    modifierPanel:Show()
end

function EditMode.OpenLiteKeybindings()
    if InCombatLockdown() then
        EditMode.Feedback.Warning("Keybindings cannot be opened during combat.")
        return
    end
    KeyBindingFrame_LoadUI()
    if not KeyBindingFrame then
        EditMode.Feedback.Warning("The WoW Key Bindings interface could not be loaded.")
        return
    end
    if settingsMenu then settingsMenu:Hide() end
    if not KeyBindingFrame:IsShown() then
        -- The game's window reopens the Game Menu when it closes, as if it had come from there.
        -- Opened from Edit Mode, closing it goes back to the game instead.
        if not KeyBindingFrame.epsilonEditModeHook then
            KeyBindingFrame.epsilonEditModeHook = true
            KeyBindingFrame:HookScript("OnHide", function(self)
                if not self.openedByEditMode then return end
                self.openedByEditMode = nil
                if GameMenuFrame and GameMenuFrame:IsShown() then HideUIPanel(GameMenuFrame) end
            end)
        end
        KeyBindingFrame.openedByEditMode = not (GameMenuFrame and GameMenuFrame:IsShown())
        KeyBindingFrame.mode = 1
        ShowUIPanel(KeyBindingFrame)
    end
    -- Use the 9.2.7 category button's normal handler, which resets its scroll and selection.
    for _, button in ipairs(KeyBindingFrame.categoryList.buttons) do
        if button.element and button.element.name == BINDING_HEADER_EPSILON_EDIT_MODE_LITE then
            button:OnClick("LeftButton")
            break
        end
    end
end

-- ObjectMover uses this native square button and options icon beside its close control.
local gear = CreateFrame("Button", "EpsilonEditModeLiteSettingsButton", light, "SquareIconButtonTemplate")
light.SettingsButton = gear
gear:SetSize(28, 28)
gear:SetPoint("RIGHT", light.CloseButton, "LEFT", 8, 0)
gear:SetIcon("Interface/Buttons/UI-OptionsButton")
gear:SetTooltipInfo("Edit Mode Settings")
gear:SetScript("OnClick", function()
    if EditMode.DockState and EditMode.DockState.Enabled() then return EditMode.DockSettings.Toggle() end
    if not settingsMenu then
        settingsMenu = Panel("EpsilonEditModeLiteSettingsMenu", light, 300, 396, "Settings")
        settingsMenu:SetPoint("TOPLEFT", light, "TOPRIGHT", 6, 0)
        local keybindings = CreateFrame("Button", nil, settingsMenu)
        keybindings:SetSize(170, 27)
        keybindings:SetPoint("TOP", 0, -42)
        EditMode.LiteButtonSkin.Apply(keybindings, "watch", 12)
        keybindings:SetText("Keybindings")
        keybindings:SetScript("OnClick", EditMode.OpenLiteKeybindings)

        local modifiers = CreateFrame("Button", nil, settingsMenu)
        modifiers:SetSize(170, 27)
        modifiers:SetPoint("TOP", 0, -76)
        EditMode.LiteButtonSkin.Apply(modifiers, "watch", 12)
        modifiers:SetText("Modifier Keys")
        modifiers:SetScript("OnClick", EditMode.OpenLiteModifierBindings)

        local function KeepOption(name, text, x, y, description, getter, setter)
            local check = CreateFrame("CheckButton", name, settingsMenu)
            check:SetSize(22, 22)
            check:SetPoint("TOPLEFT", x, y)
            local art = EditMode.MEDIA .. "housing-options-checkbox.blp"
            check:SetNormalTexture(art); check:SetPushedTexture(art)
            check:SetHighlightTexture(art, "ADD"); check:SetCheckedTexture(art)
            for _, texture in ipairs({check:GetNormalTexture(), check:GetPushedTexture(), check:GetHighlightTexture()}) do
                texture:SetTexCoord(1/64, 31/64, 1/64, 30/64)
            end
            check:GetHighlightTexture():SetAlpha(0.35)
            check:GetCheckedTexture():SetTexCoord(1/64, 31/64, 32/64, 61/64)
            check:SetHitRectInsets(0, x - 260, 0, 0)
            local label = check:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            label:SetPoint("LEFT", check, "RIGHT", 5, 0)
            label:SetText(text)
            EditMode.LiteButtonSkin.Font(label, 11)
            check.Text = label
            check:SetScript("OnClick", function(self) setter(self:GetChecked()) end)
            check:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText(text, 1, 1, 1)
                GameTooltip:AddLine(description, 0.8, 0.8, 0.8, true)
                GameTooltip:Show()
            end)
            check:SetScript("OnLeave", function() GameTooltip:Hide() end)
            check.Refresh = function() check:SetChecked(getter()) end
            return check
        end
        local keepRows, RefreshKeepOptions = {}, nil
        local keepAll = KeepOption("EpsilonEditModeLiteKeepWhenClosed",
            "Keep active when closed", 18, -114,
            "Choose which enabled features stay active after closing the Edit Mode. Click to select all or clear all preferences. This does not turn features on.",
            function() local all = EditMode.LiteMode.AllKeptWhenClosed(); return all end,
            function()
                local all = EditMode.LiteMode.AllKeptWhenClosed()
                EditMode.LiteMode.SetAllKeepWhenClosed(not all)
                RefreshKeepOptions()
            end)
        keepAll.MixedMark = keepAll:CreateTexture(nil, "OVERLAY")
        keepAll.MixedMark:SetSize(10, 2)
        keepAll.MixedMark:SetPoint("CENTER")
        keepAll.MixedMark:SetColorTexture(1, 0.82, 0, 1)
        local options = {
            {key="tools", name="Tools", label="Gizmos and keybindings"},
            {key="spawnWithGrab", name="SpawnWithGrab", label="Spawn with Grab"},
            {key="camera", name="Camera", label="Noclip camera"},
            {key="movement", name="Movement", label="Noclip movement"},
            {key="wmoInteriors", name="WmoInteriors", label="WMO interiors"},
            {key="extendedZoom", name="ExtendedZoom", label="Extended camera zoom"},
        }
        for index, option in ipairs(options) do
            local key = option.key
            keepRows[index] = KeepOption("EpsilonEditModeLiteKeep" .. option.name .. "WhenClosed",
                option.label, 36, -144 - (index - 1) * 28,
                "Keep this feature active after closing the Edit Mode if it is enabled. This preference does not turn it on.",
                function() return EditMode.LiteMode.KeepWhenClosed(key) end,
                function(value)
                    EditMode.LiteMode.SetKeepWhenClosed(key, value)
                    RefreshKeepOptions()
                end)
        end
        RefreshKeepOptions = function()
            local all, any = EditMode.LiteMode.AllKeptWhenClosed()
            keepAll:SetChecked(all)
            keepAll.MixedMark:SetShown(any and not all)
            for _, check in ipairs(keepRows) do check.Refresh() end
        end

        local historyLimit = CreateFrame("Slider", "EpsilonEditModeLiteHistoryLimit", settingsMenu, "OptionsSliderTemplate")
        historyLimit:SetSize(240, 17)
        historyLimit:SetPoint("TOPLEFT", 30, -348)
        historyLimit:SetMinMaxValues(10, 100)
        historyLimit:SetValueStep(1)
        historyLimit:SetObeyStepOnDrag(true)
        historyLimit.Low:SetText("10")
        historyLimit.High:SetText("100")
        EditMode.LiteButtonSkin.Font(historyLimit.Text, 11)
        local updatingHistoryLimit
        local function RefreshHistoryLimit()
            local value = EditMode.History:GetLimit()
            updatingHistoryLimit = true
            historyLimit:SetValue(value)
            updatingHistoryLimit = false
            historyLimit.Text:SetText(("History: %d actions"):format(value))
        end
        historyLimit:SetScript("OnValueChanged", function(_, value)
            if updatingHistoryLimit then return end
            EditMode.History:SetLimit(value)
            RefreshHistoryLimit()
        end)
        historyLimit:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText("Undo and redo history", 1, 1, 1)
            GameTooltip:AddLine("Choose how many actions to keep, from 10 to 100. Lowering this limit discards the oldest actions. Changes are saved immediately.", 0.8, 0.8, 0.8, true)
            GameTooltip:Show()
        end)
        historyLimit:SetScript("OnLeave", function() GameTooltip:Hide() end)

        local warning = settingsMenu:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        warning:SetPoint("TOPLEFT", 16, -384)
        warning:SetWidth(268)
        warning:SetJustifyH("LEFT")
        warning:SetTextColor(1, 0.82, 0)
        EditMode.LiteButtonSkin.Font(warning, 11)
        local function RefreshWarning()
            RefreshKeepOptions()
            RefreshHistoryLimit()
            local labels = EditMode.LiteCopyMovementLabels()
            local show = #labels > 0
            warning:SetShown(show)
            if show then
                local key = EditMode.FormatBindingKey(EditMode.GetModifierBinding("duplicate"))
                warning:SetText(key .. " movement bindings: " .. table.concat(labels, ", ") ..
                    ".\n\nThese movement actions won't copy objects. Remove " .. key ..
                    " from those bindings or choose a different Copy key in Modifier Keys.")
                settingsMenu:SetSize(300, 400 + warning:GetStringHeight())
            else settingsMenu:SetSize(300, 396) end
        end
        EditMode.RefreshLiteSettings = RefreshWarning
        settingsMenu:SetScript("OnShow", RefreshWarning)
        settingsMenu:RegisterEvent("UPDATE_BINDINGS")
        settingsMenu:SetScript("OnEvent", function()
            if settingsMenu:IsShown() then RefreshWarning() end
        end)
    end
    settingsMenu:SetShown(not settingsMenu:IsShown())
end)
light:HookScript("OnHide", function()
    if settingsMenu then settingsMenu:Hide() end
    if modifierPanel then modifierPanel:Hide() end
end)
