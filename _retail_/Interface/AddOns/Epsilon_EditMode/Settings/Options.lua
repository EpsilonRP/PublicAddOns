local ADDON, EditMode = ...

-- A compact, single-page settings panel patterned after retail's Housing House Settings frame.
-- Presentation is rebuilt for the 9.2.7 runtime; the small bundled BLP sheets are retail art crops.

local GLOBALS = {
    selectionLimit = "EPSILON_EDIT_MODE_MULTILIMITREQUEST",
    hoverTooltip = "EPSILON_EDIT_MODE_HOVERTOOLTIP",
    hideTooltipBrackets = "EPSILON_EDIT_MODE_HOVERTOOLTIP_HIDE_BRACKETS",
    origins    = "EPSILON_EDIT_MODE_ORIGINSELECT",
    originScope = "EPSILON_EDIT_MODE_ORIGIN_SCOPE",
    originDistanceFade = "EPSILON_EDIT_MODE_ORIGIN_DISTANCE_FADE",
    originFadeStart = "EPSILON_EDIT_MODE_ORIGIN_FADE_START",
    originFadeEnd = "EPSILON_EDIT_MODE_ORIGIN_FADE_END",
    originCursorFade = "EPSILON_EDIT_MODE_ORIGIN_CURSOR_FADE",
    originCursorBaseAlpha = "EPSILON_EDIT_MODE_ORIGIN_CURSOR_BASE_ALPHA",
    originCursorRadius = "EPSILON_EDIT_MODE_ORIGIN_CURSOR_RADIUS",
    snap       = "EPSILON_EDIT_MODE_SNAP",
    vsnap      = "EPSILON_EDIT_MODE_VSNAP",
    snapMove   = "EPSILON_EDIT_MODE_SNAPMOVE",
    placementBase = "EPSILON_EDIT_MODE_PLACEMENT_BASE",
    smoothMoveSpeed = "EPSILON_EDIT_MODE_SMOOTH_MOVE_SPEED",
    arrowDirectionSource = "EPSILON_EDIT_MODE_ARROW_DIRECTION_SOURCE",
    nonUniformScale = "EPSILON_EDIT_MODE_NONUNIFORM_SCALE",
    gizmoReadout = "EPSILON_EDIT_MODE_GIZMO_READOUT",
    gizmoStyle = "EPSILON_EDIT_MODE_GIZMO_STYLE",
    nativeGlowOutlineAlpha = "EPSILON_EDIT_MODE_NATIVE_GLOW_OUTLINE_ALPHA",
    nativeGlowBodyIntensity = "EPSILON_EDIT_MODE_NATIVE_GLOW_BODY_INTENSITY",
}

local UI_ELEMENT_OPTIONS = {
    hideActionBars = "actionBars",
    hidePlayerFrame = "playerFrame",
    hideTargetFrame = "targetFrame",
    hideMinimap = "minimap",
    hideAuras = "auras",
    hideChat = "chat",
    hideAddonFrames = "addonFrames",
    hideTRPToolbar = "trpToolbar",
    hideArcanumBooks = "arcanumBooks",
}

local DEPENDENT_TOGGLE_PARENTS = {
    hideTooltipBrackets = "hoverTooltip",
    hideActionBars = "hideUI",
    hidePlayerFrame = "hideUI",
    hideTargetFrame = "hideUI",
    hideMinimap = "hideUI",
    hideAuras = "hideUI",
    hideChat = "hideUI",
    hideAddonFrames = "hideUI",
    hideTRPToolbar = "hideUI",
    hideArcanumBooks = "hideUI",
}

local DEFAULTS = {
    selectionLimit = 0,
    hoverOutlineColor = 0xA852FF,
    selectedOutlineColor = 0x34E4ED,
    groupOutlineColor = 0x288BED,
    nativeGlowOutlineAlpha = 1.0,
    nativeGlowBodyIntensity = 0.02,
    placementBase = 2,
    smoothMoveSpeed = 4.0,
    arrowDirectionSource = 0,
    nonUniformScale = false,
    -- The number by the pivot while a gizmo handle is dragged: off by default.
    gizmoReadout = false,
    -- The gizmo's look: 0 Modern (soft, glowing handles), 1 Simple (the classic thin lines).
    gizmoStyle = 0,
    originScope = 0,
    originDistanceFade = true,
    originFadeStart = 12,
    originFadeEnd = 68,
    originCursorFade = true,
    originCursorBaseAlpha = 0.20,
    originCursorRadius = 140,
    hoverTooltip = true,
    hideTooltipBrackets = true,
    catalogueQuickAssign = false,
    catalogueQuickCollectionAssign = true,
    numberRowAllowNone = false,
    numberRowAllowShift = false,
    numberRowAllowCtrl = false,
    numberRowAllowAlt = false,
    hideUI = true,
    hideActionBars = true,
    hidePlayerFrame = false,
    hideTargetFrame = false,
    hideMinimap = false,
    hideAuras = false,
    hideChat = false,
    hideAddonFrames = false,
    hideTRPToolbar = false,
    hideArcanumBooks = false,

    -- Still saved by their toolbar controls and slash commands, though no longer presented here.
    origins = 1,
    snap = 0,
    vsnap = 1,
    snapMove = 1,
}

local PLACEMENT_BASE_NAMES = {
    [0] = "Origin",
    [1] = "Bounding Box",
    [2] = "Visible Mesh",
    [3] = "Collision Mesh",
}
local ARROW_DIRECTION_SOURCE_NAMES = {
    [0] = "Camera",
    [1] = "Character",
    [2] = "Model",
}

local NUMBER_ROW_PASS_OPTIONS = {
    numberRowAllowNone = true,
    numberRowAllowShift = true,
    numberRowAllowCtrl = true,
    numberRowAllowAlt = true,
}

local PLACEMENT_BASE_CHOICES = {
    { value = 0, text = PLACEMENT_BASE_NAMES[0] },
    { value = 2, text = PLACEMENT_BASE_NAMES[2] },
    { value = 3, text = PLACEMENT_BASE_NAMES[3] },
}
local ARROW_DIRECTION_SOURCE_CHOICES = {
    { value = 0, text = ARROW_DIRECTION_SOURCE_NAMES[0] },
    { value = 1, text = ARROW_DIRECTION_SOURCE_NAMES[1] },
    { value = 2, text = ARROW_DIRECTION_SOURCE_NAMES[2] },
}

local frame, optionsButton, hideElementsPanel, hoverTooltipDetails, openDropdown, bindingCapture
local controls = {}
local customizationBodyHighlightHidden = false
local bindingControls = {}

local function Clamp(value, minimum, maximum)
    value = tonumber(value) or minimum
    if value < minimum then return minimum end
    if value > maximum then return maximum end
    return value
end

-- Settings no longer offers these. Each keeps one value, whatever a profile
-- saved: no selection limit (the runtime's whole capacity), no one-axis scale preview, and
-- building previews that face the world (the Catalogue holds that one too).
local FIXED = {
    selectionLimit = 0,
    nonUniformScale = false,
}

local function UnpackRgb(packed)
    packed = math.floor(Clamp(packed, 0, 0xFFFFFF))
    local red = math.floor(packed / 65536) % 256
    local green = math.floor(packed / 256) % 256
    local blue = packed % 256
    return red / 255, green / 255, blue / 255
end

local function PackRgb(red, green, blue)
    red = math.floor(Clamp(red, 0, 1) * 255 + 0.5)
    green = math.floor(Clamp(green, 0, 1) * 255 + 0.5)
    blue = math.floor(Clamp(blue, 0, 1) * 255 + 0.5)
    return red * 65536 + green * 256 + blue
end

local function ColorHex(packed)
    return ("#%06X"):format(math.floor(Clamp(packed, 0, 0xFFFFFF)))
end

local function DB()
    EpsilonEditModeDB = EpsilonEditModeDB or {}
    EpsilonEditModeDB.options = EpsilonEditModeDB.options or {}
    EpsilonEditModeDB.snap = EpsilonEditModeDB.snap or {}
    EpsilonEditModeDB.hideEditUIElements = EpsilonEditModeDB.hideEditUIElements or {}
    return EpsilonEditModeDB.options
end

-- Character-distance falloff is authored as a full-opacity start and a hard invisible
-- cutoff. Keep the pair ordered so native code never receives a backwards interval.
local function NormalizeOriginFadeOptions()
    local o = DB()
    o.originFadeStart = Clamp(o.originFadeStart, 0, 249)
    o.originFadeEnd = Clamp(o.originFadeEnd, 1, 250)
    if o.originFadeEnd <= o.originFadeStart then
        o.originFadeEnd = math.min(250, o.originFadeStart + 1)
    end
end

local function Bootstrap()
    local o = DB()
    local elements = EpsilonEditModeDB.hideEditUIElements

    for key, value in pairs(DEFAULTS) do
        if o[key] == nil then
            local elementKey = UI_ELEMENT_OPTIONS[key]
            if key == "hideUI" and EpsilonEditModeDB.hideEditUI ~= nil then
                o[key] = EpsilonEditModeDB.hideEditUI and true or false
            elseif elementKey and elements[elementKey] ~= nil then
                o[key] = elements[elementKey] and true or false
            elseif key == "vsnap" and EpsilonEditModeDB.snap.vsnap ~= nil then
                o[key] = EpsilonEditModeDB.snap.vsnap
            elseif key == "snapMove" and EpsilonEditModeDB.snap.move ~= nil then
                o[key] = EpsilonEditModeDB.snap.move
            else
                o[key] = value
            end
        end
        local elementKey = UI_ELEMENT_OPTIONS[key]
        if elementKey then elements[elementKey] = o[key] and true or false end
    end
    local placementBase = tonumber(o.placementBase)
    o.placementBase = PLACEMENT_BASE_NAMES[placementBase] and placementBase or 0
    local arrowDirectionSource = tonumber(o.arrowDirectionSource)
    o.arrowDirectionSource = ARROW_DIRECTION_SOURCE_NAMES[arrowDirectionSource]
        and arrowDirectionSource or DEFAULTS.arrowDirectionSource
    for key, value in pairs(FIXED) do o[key] = value end
    o.nativeGlowBodyIntensity = Clamp(o.nativeGlowBodyIntensity, 0, 0.10)
    -- 0: objects without a collision mesh, 1: all objects.
    o.originScope = tonumber(o.originScope) == 1 and 1 or 0
    -- 0: Modern, 1: Simple.
    o.gizmoStyle = tonumber(o.gizmoStyle) == 1 and 1 or 0
    NormalizeOriginFadeOptions()
end

local function ApplyOne(key, value)
    if key == "nativeGlowBodyIntensity" and customizationBodyHighlightHidden then value = 0 end
    if key == "hoverOutlineColor" or key == "selectedOutlineColor" or key == "groupOutlineColor" then
        local red, green, blue = UnpackRgb(value)
        local prefix = key == "hoverOutlineColor" and "EPSILON_EDIT_MODE_OUTLINE_" or
            (key == "groupOutlineColor" and "EPSILON_EDIT_MODE_GROUP_OUTLINE_" or "EPSILON_EDIT_MODE_SELECTED_OUTLINE_")
        _G[prefix .. "R"] = red
        _G[prefix .. "G"] = green
        _G[prefix .. "B"] = blue
    elseif GLOBALS[key] then
        -- Native-facing option globals use numeric level signals. Checkbox values are booleans
        -- in SavedVariables, so normalize them at the bridge instead of publishing Lua `true`.
        _G[GLOBALS[key]] = type(value) == "boolean" and (value and 1 or 0) or value
    end

    local elementKey = UI_ELEMENT_OPTIONS[key]
    if elementKey then
        EpsilonEditModeDB.hideEditUIElements[elementKey] = value and true or false
        if EditMode.SetHideEditUIElement then EditMode.SetHideEditUIElement(elementKey, value) end
    elseif key == "hideUI" then
        EpsilonEditModeDB.hideEditUI = value and true or false
        if EditMode.SetHideEditUI then EditMode.SetHideEditUI(value) end
    elseif key == "vsnap" then
        EpsilonEditModeDB.snap.vsnap = value
    elseif key == "snapMove" then
        EpsilonEditModeDB.snap.move = value
    elseif key == "snap" then
        EpsilonEditModeDB.snap.on = value
    end
    if NUMBER_ROW_PASS_OPTIONS[key] and EditMode.RefreshEditModeBindings then
        EditMode.RefreshEditModeBindings()
    end
end

-- Suppress the shared body fill while inspecting appearance, keeping the saved
-- brightness and outline settings intact. Settings changes still take effect on close.
EditMode.SetCustomizationBodyHighlightHidden = function(hidden)
    customizationBodyHighlightHidden = not not hidden
    ApplyOne("nativeGlowBodyIntensity", DB().nativeGlowBodyIntensity)
end

local function ApplyAll()
    Bootstrap()
    for key, value in pairs(DB()) do
        if DEFAULTS[key] ~= nil then ApplyOne(key, value) end
    end
    if EditMode.LiteControls then EditMode.LiteControls.Publish() end
    if EditMode.UpdateInstructions then EditMode.UpdateInstructions() end
    if EditMode.RefreshGridPanel then EditMode.RefreshGridPanel() end
end

local function SettingName(key, value)
    if key == "arrowDirectionSource" then
        return ARROW_DIRECTION_SOURCE_NAMES[value] or tostring(value)
    elseif key == "placementBase" then
        return PLACEMENT_BASE_NAMES[value] or tostring(value)
    end
    return tostring(value)
end

local function CloseDropdown()
    if openDropdown then openDropdown:Hide(); openDropdown = nil end
end

local function SetToggleEnabled(control, enabled)
    if not control or control.kind ~= "toggle" then return end

    local button = control.button
    button:SetEnabled(enabled)

    local tint = enabled and 1 or 0.46
    control.normal:SetVertexColor(tint, tint, tint)
    control.pushed:SetVertexColor(tint, tint, tint)
    control.checked:SetDesaturated(not enabled)
    local checkedTint = enabled and 1 or 0.72
    control.checked:SetVertexColor(checkedTint, checkedTint, checkedTint)
    control.highlight:SetAlpha(enabled and 0.35 or 0)
    control.label:SetTextColor(enabled and 1 or 0.48, enabled and 1 or 0.48, enabled and 1 or 0.48)
    if control.description then
        control.description:SetTextColor(enabled and 0.65 or 0.40, enabled and 0.62 or 0.40, enabled and 0.56 or 0.40)
    end
end

local function SetSliderEnabled(control, enabled)
    if not control or control.kind ~= "slider" then return end

    local slider = control.slider
    slider:SetEnabled(enabled)
    local tint = enabled and 1 or 0.46
    if slider.Low then slider.Low:SetTextColor(tint, tint, tint) end
    if slider.High then slider.High:SetTextColor(tint, tint, tint) end
    if slider.Text then slider.Text:SetTextColor(tint, tint, tint) end
    control.value:SetTextColor(enabled and 0.82 or 0.46, enabled and 0.82 or 0.46,
        enabled and 0.82 or 0.46)
end

local function Refresh()
    local o = DB()
    if frame then frame.refreshingControls = true end
    for key, control in pairs(controls) do
        local value = o[key]
        local catalogue = _G.EpsilonGameobjectCatalogue
        local catalogueValue = catalogue and catalogue.GetOption and catalogue.GetOption(key)
        if catalogueValue ~= nil then value = catalogueValue end
        if control.kind == "toggle" then
            control.button:SetChecked(value == 1 or value == true)
        elseif control.kind == "dropdown" then
            control.value:SetText(SettingName(key, value))
        elseif control.kind == "slider" then
            control.slider:SetValue(tonumber(value) or control.minimum)
            control.value:SetText(control.format(value))
        elseif control.kind == "color" then
            local red, green, blue = UnpackRgb(value)
            control.swatch:SetBackdropColor(red, green, blue, 1)
            control.value:SetText(ColorHex(value))
        end
    end
    local addonRow = 0
    for _, key in ipairs({"hideTRPToolbar", "hideArcanumBooks"}) do
        local control = controls[key]
        if control then
            local shown = EditMode.AddonVisibility.Available(control.addonVisibility)
            control.button:SetShown(shown)
            if shown then
                control.button:ClearAllPoints()
                control.button:SetPoint("TOPLEFT", 10, -132 - addonRow * 32)
                addonRow = addonRow + 1
            end
            control.button:GetParent():SetHeight(134 + addonRow * 32)
        end
    end
    for bindingId, control in pairs(bindingControls) do
        control.button:SetText(EditMode.FormatBindingKey(EditMode.GetBinding(bindingId)))
    end
    if frame then frame.refreshingControls = false end
    if hideElementsPanel then hideElementsPanel:Show() end

    for key, parentKey in pairs(DEPENDENT_TOGGLE_PARENTS) do
        local parentValue = o[parentKey]
        SetToggleEnabled(controls[key], parentValue == true or parentValue == 1)
    end
    local characterFadeEnabled = o.originDistanceFade == true or o.originDistanceFade == 1
    local cursorFadeEnabled = o.originCursorFade == true or o.originCursorFade == 1
    SetSliderEnabled(controls.originFadeStart, characterFadeEnabled)
    SetSliderEnabled(controls.originFadeEnd, characterFadeEnabled)
    SetSliderEnabled(controls.originCursorBaseAlpha, cursorFadeEnabled)
    SetSliderEnabled(controls.originCursorRadius, cursorFadeEnabled)
end

local function SyncCatalogueOption(key, value)
    local catalogue = _G.EpsilonGameobjectCatalogue
    if catalogue and catalogue.SaveOption then catalogue.SaveOption(key, value, true) end
end

local function SyncMenuOption(key, value)
    local fields = {snap="on", snapMove="move", placementBase="placementBase"}
    if fields[key] and EditMode.LiteControls then
        EditMode.LiteControls.ApplyLegacySetting(fields[key], value)
    end
end

local function SetValue(key, value)
    if FIXED[key] ~= nil then value = FIXED[key] end
    if key == "nativeGlowBodyIntensity" then value = Clamp(value, 0, 0.10) end
    DB()[key] = value
    SyncCatalogueOption(key, value)
    NormalizeOriginFadeOptions()
    ApplyOne(key, value)
    SyncMenuOption(key, value)
    if key == "originFadeStart" or key == "originFadeEnd" then
        ApplyOne("originFadeStart", DB().originFadeStart)
        ApplyOne("originFadeEnd", DB().originFadeEnd)
    end
    if EditMode.UpdateInstructions then EditMode.UpdateInstructions() end
    if EditMode.RefreshGridPanel then EditMode.RefreshGridPanel() end
    Refresh()
end

EditMode.SaveOption = function(key, value)
    if DEFAULTS[key] == nil then return end
    if FIXED[key] ~= nil then value = FIXED[key] end
    if key == "nativeGlowBodyIntensity" then value = Clamp(value, 0, 0.10) end
    DB()[key] = value
    SyncCatalogueOption(key, value)
    NormalizeOriginFadeOptions()
    ApplyOne(key, value)
    SyncMenuOption(key, value)
    if key == "originFadeStart" or key == "originFadeEnd" then
        ApplyOne("originFadeStart", DB().originFadeStart)
        ApplyOne("originFadeEnd", DB().originFadeEnd)
    end
    Refresh()
end
EditMode.RefreshOptions = Refresh
-- Presentation adapter; retains normalization, catalogue sync and warning behavior.
EditMode.SetDockOption = function(key, value)
    if DEFAULTS[key] == nil or InCombatLockdown() then return false end
    SetValue(key, value)
    return true
end
EditMode.GetDockOption = function(key) return DB()[key] end

local function Tooltip(widget, title, body, titleR, titleG, titleB)
    widget:SetScript("OnEnter", function(self)
        if self.IsEnabled and not self:IsEnabled() then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title, titleR or 1, titleG or 0.82, titleB or 0)
        if body then GameTooltip:AddLine(body, 0.85, 0.85, 0.85, true) end
        GameTooltip:Show()
    end)
    widget:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local CHECKBOX_ART = EditMode.MEDIA .. "housing-options-checkbox.blp"
local DROPDOWN_ART = EditMode.MEDIA .. "common-dropdown.blp"

local function Crop(texture, file, sheetW, sheetH, left, top, right, bottom)
    texture:SetTexture(file)
    texture:SetTexCoord(left / sheetW, right / sheetW, top / sheetH, bottom / sheetH)
end

local function CreateRetailDropdownTextHolder(...) return EditMode.RetailDropdownArt.CreateTextHolder(...) end
local function CreateRetailDropdownMenuBackground(...) return EditMode.RetailDropdownArt.CreateMenuBackground(...) end
local function UpdateRetailDropdownArt(...) return EditMode.RetailDropdownArt.Update(...) end

local function Section(parent, title, y)
    local text = parent:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    text:SetPoint("TOPLEFT", 30, y)
    text:SetText(title)
    text:SetTextColor(1, 0.82, 0)

    local line = parent:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(0.72, 0.54, 0.24, 0.36)
    line:SetHeight(1)
    line:SetPoint("LEFT", text, "RIGHT", 12, 0)
    line:SetPoint("RIGHT", parent, "RIGHT", -30, 0)
end

local function CreateToggle(parent, key, label, description, x, y, width, compact)
    local button = CreateFrame("CheckButton", nil, parent)
    button:SetSize(30, 29)
    button:SetPoint("TOPLEFT", x, y)
    button:SetHitRectInsets(0, -(width - 30), 0, compact and 0 or -14)

    button:SetNormalTexture(CHECKBOX_ART)
    Crop(button:GetNormalTexture(), CHECKBOX_ART, 64, 64, 1, 1, 31, 30)
    button:SetPushedTexture(CHECKBOX_ART)
    Crop(button:GetPushedTexture(), CHECKBOX_ART, 64, 64, 1, 1, 31, 30)
    button:SetHighlightTexture(CHECKBOX_ART, "ADD")
    Crop(button:GetHighlightTexture(), CHECKBOX_ART, 64, 64, 1, 1, 31, 30)
    button:GetHighlightTexture():SetAlpha(0.35)
    button:SetCheckedTexture(CHECKBOX_ART)
    Crop(button:GetCheckedTexture(), CHECKBOX_ART, 64, 64, 1, 32, 31, 61)

    local text = button:CreateFontString(nil, "ARTWORK", compact and "GameFontHighlightSmall" or "GameFontHighlight")
    text:SetPoint("LEFT", button, "RIGHT", compact and 2 or 4, 1)
    text:SetWidth(width - 36)
    text:SetJustifyH("LEFT")
    text:SetText(label)

    local desc
    if description and not compact then
        desc = button:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        desc:SetPoint("TOPLEFT", text, "BOTTOMLEFT", 0, -3)
        desc:SetWidth(width - 36)
        desc:SetJustifyH("LEFT")
        desc:SetTextColor(0.65, 0.62, 0.56)
        desc:SetText(description)
    end

    button:SetScript("OnClick", function(self)
        if PlaySound then PlaySound(self:GetChecked() and 856 or 857) end
        SetValue(key, self:GetChecked() and true or false)
    end)
    controls[key] = {
        kind = "toggle",
        button = button,
        label = text,
        description = desc,
        normal = button:GetNormalTexture(),
        pushed = button:GetPushedTexture(),
        checked = button:GetCheckedTexture(),
        highlight = button:GetHighlightTexture(),
    }
    return button
end

local function CreateDropdown(parent, key, label, description, choices, y)
    local labelText = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    labelText:SetPoint("TOPLEFT", 40, y)
    labelText:SetText(label)

    local desc = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    desc:SetPoint("TOPLEFT", labelText, "BOTTOMLEFT", 0, -3)
    desc:SetWidth(285)
    desc:SetJustifyH("LEFT")
    desc:SetTextColor(0.65, 0.62, 0.56)
    desc:SetText(description)

    -- Retail WowStyle1DropdownTemplate: 25px button, an oversized text-holder atlas
    -- behind it, a 27px stateful arrow, and text anchored between the two.
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(240, 25)
    button:SetPoint("TOPRIGHT", -40, y + 4)
    button:RegisterForClicks("LeftButtonUp")

    -- Retail stretches this atlas as a sliced texture. 9.2.7 has no texture-slice
    -- support, so retain its authored 18px end caps and stretch only the center.
    button.Background = CreateRetailDropdownTextHolder(button)

    local arrow = button:CreateTexture(nil, "OVERLAY")
    arrow:SetSize(27, 27)
    arrow:SetPoint("RIGHT", button, "RIGHT", 1, -3)
    button.Arrow = arrow

    local valueText = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    valueText:SetHeight(10)
    valueText:SetPoint("TOPLEFT", 8, -8)
    valueText:SetPoint("TOPRIGHT", arrow, "LEFT", 0, 0)
    valueText:SetJustifyH("LEFT")
    button.Text = valueText

    -- Retail MenuStyle1: 8px top/side insets, 15px bottom inset, 20px rows.
    -- Keep the menu outside the scroll child so the ScrollFrame never clips it.
    local popup = CreateFrame("Frame", nil, frame or parent)
    popup:SetSize(240, #choices * 20 + 23)
    popup:SetPoint("TOPLEFT", button, "BOTTOMLEFT", 0, 0)
    popup:SetFrameStrata("FULLSCREEN_DIALOG")
    popup:SetFrameLevel(50)
    popup:EnableMouse(true)
    popup.Background = CreateRetailDropdownMenuBackground(popup)
    popup:SetScript("OnHide", function()
        button._menuOpen = false
        UpdateRetailDropdownArt(button)
    end)
    popup:Hide()

    for i, choice in ipairs(choices) do
        local row = CreateFrame("Button", nil, popup)
        row:SetHeight(20)
        row:SetPoint("TOPLEFT", 8, -8 - (i - 1) * 20)
        row:SetPoint("TOPRIGHT", -8, -8 - (i - 1) * 20)
        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        local rowText = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        rowText:SetPoint("LEFT")
        rowText:SetPoint("RIGHT")
        rowText:SetHeight(20)
        rowText:SetJustifyH("LEFT")
        rowText:SetText(choice.text)
        local rowHighlight = row:CreateTexture(nil, "HIGHLIGHT")
        rowHighlight:SetAllPoints()
        rowHighlight:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
        rowHighlight:SetBlendMode("ADD")
        row:SetScript("OnClick", function()
            SetValue(key, choice.value)
            CloseDropdown()
        end)
    end

    button:SetScript("OnEnter", function(self)
        self._hovered = true
        UpdateRetailDropdownArt(self)
    end)
    button:SetScript("OnLeave", function(self)
        self._hovered = false
        UpdateRetailDropdownArt(self)
    end)
    button:SetScript("OnMouseDown", function(self, mouseButton)
        if mouseButton == "LeftButton" then
            self._pressed = true
            UpdateRetailDropdownArt(self)
        end
    end)
    button:SetScript("OnMouseUp", function(self, mouseButton)
        if mouseButton == "LeftButton" then
            self._pressed = false
            UpdateRetailDropdownArt(self)
        end
    end)
    button:SetScript("OnClick", function(self)
        if openDropdown and openDropdown ~= popup then openDropdown:Hide() end
        if popup:IsShown() then
            popup:Hide()
            openDropdown = nil
        else
            popup:Show()
            openDropdown = popup
            self._menuOpen = true
            UpdateRetailDropdownArt(self)
        end
    end)
    UpdateRetailDropdownArt(button)
    controls[key] = { kind = "dropdown", button = button, value = valueText, popup = popup }
    return button
end

local function CreateSlider(parent, key, label, minimum, maximum, step, x, y, width, formatter)
    local slider = CreateFrame("Slider", nil, parent, "OptionsSliderTemplate")
    slider:SetSize(width, 16)
    slider:SetPoint("TOPLEFT", x, y)
    slider:SetMinMaxValues(minimum, maximum)
    slider:SetValueStep(step)
    slider:SetObeyStepOnDrag(true)
    slider.Low:SetText(tostring(minimum))
    slider.High:SetText(tostring(maximum))
    slider.Text:SetText(label)

    local valueText = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    valueText:SetPoint("TOP", slider, "BOTTOM", 0, -3)
    valueText:SetTextColor(0.82, 0.82, 0.82)

    local function Format(value)
        value = tonumber(value) or minimum
        return formatter and formatter(value) or ("%.2f"):format(value)
    end
    slider:SetScript("OnValueChanged", function(_, value)
        valueText:SetText(Format(value))
        if frame and frame.refreshingControls then return end
        SetValue(key, value)
    end)
    controls[key] = {
        kind = "slider", slider = slider, value = valueText,
        minimum = minimum, maximum = maximum, format = Format,
    }
    return slider
end

local function CreateColorControl(parent, key, label, description, x, y)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(250, 34)
    button:SetPoint("TOPLEFT", x, y)

    local swatch = CreateFrame("Frame", nil, button, "BackdropTemplate")
    swatch:SetSize(30, 22)
    swatch:SetPoint("LEFT", 0, 0)
    swatch:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 10,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    swatch:SetBackdropBorderColor(0.72, 0.54, 0.24, 0.9)

    local labelText = button:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    labelText:SetPoint("LEFT", swatch, "RIGHT", 8, 5)
    labelText:SetText(label)

    local valueText = button:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    valueText:SetPoint("TOPLEFT", labelText, "BOTTOMLEFT", 0, -2)
    valueText:SetTextColor(0.82, 0.82, 0.82)

    button:SetScript("OnClick", function()
        local original = DB()[key]
        local red, green, blue = UnpackRgb(original)
        local function Assign(r, g, b)
            SetValue(key, PackRgb(r, g, b))
        end
        ColorPickerFrame:Hide()
        ColorPickerFrame:SetFrameStrata("FULLSCREEN_DIALOG")
        ColorPickerFrame:SetFrameLevel((frame and frame:GetFrameLevel() or 1) + 10)
        ColorPickerFrame:SetClampedToScreen(true)
        ColorPickerFrame.hasOpacity = false
        ColorPickerFrame.opacityFunc = nil
        ColorPickerFrame.func = function()
            Assign(ColorPickerFrame:GetColorRGB())
        end
        ColorPickerFrame.cancelFunc = function()
            local r, g, b = UnpackRgb(original)
            Assign(r, g, b)
        end
        ColorPickerFrame.previousValues = { red, green, blue }
        ColorPickerFrame:SetColorRGB(red, green, blue)
        ColorPickerFrame:Show()
    end)
    Tooltip(button, label, description)
    controls[key] = {
        kind = "color", button = button, swatch = swatch,
        label = labelText, value = valueText,
    }
    return button
end

local function EnsureBindingCapture()
    if bindingCapture then return bindingCapture end
    local capture = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    bindingCapture = capture
    capture:SetAllPoints(UIParent)
    capture:SetFrameStrata("FULLSCREEN_DIALOG")
    capture:SetFrameLevel(250)
    capture:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" })
    capture:SetBackdropColor(0, 0, 0, 0.34)
    -- The dimmed backdrop must let world clicks reach camera controls.
    capture:EnableMouse(false)
    capture:EnableKeyboard(true)
    if capture.SetPropagateKeyboardInput then capture:SetPropagateKeyboardInput(false) end

    local panel = CreateFrame("Frame", nil, capture, "BackdropTemplate")
    panel:SetSize(390, 118)
    panel:SetPoint("CENTER")
    panel:EnableMouse(true)
    local close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 0, 0)
    close:SetScript("OnClick", function() capture:Hide() end)
    capture.CloseButton = close
    panel:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 20,
        insets = { left = 5, right = 5, top = 5, bottom = 5 },
    })
    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -20)
    capture.title = title
    local prompt = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    prompt:SetPoint("TOP", title, "BOTTOM", 0, -14)
    prompt:SetWidth(350)
    prompt:SetJustifyH("CENTER")
    capture.prompt = prompt

    capture:SetScript("OnKeyDown", function(self, rawKey)
        local key, reason = EditMode.NormalizeCapturedBinding(rawKey, self.bindingId)
        if reason == "cancel" then self:Hide(); return end
        if reason == "wait" then return end -- a modifier pressed first: wait for the key
        if not key then
            self.prompt:SetTextColor(1, 0.35, 0.20)
            self.prompt:SetText(reason or "That key cannot be used here.")
            return
        end
        local ok, err = EditMode.SetBinding(self.bindingId, key)
        if not ok then
            self.prompt:SetTextColor(1, 0.35, 0.20)
            self.prompt:SetText(err or "That key cannot be assigned.")
            return
        end
        self:Hide()
    end)
    capture:SetScript("OnShow", function(self)
        EditMode.SetKeyboardCapture(self, true)
        self:EnableKeyboard(true)
    end)
    capture:SetScript("OnHide", function(self)
        self:EnableKeyboard(false)
        EditMode.SetKeyboardCapture(self, false)
        self.bindingId = nil
    end)
    capture:Hide()
    return capture
end

function EditMode.BeginBindingCapture(definition)
    CloseDropdown()
    local capture = EnsureBindingCapture()
    capture.bindingId = definition.id
    capture.title:SetText("Bind " .. definition.label)
    capture.prompt:SetTextColor(0.82, 0.82, 0.82)
    capture.prompt:SetText(definition.native
        and "Press one physical key. Escape or close to cancel."
        or "Press a key or modifier chord. Escape or close to cancel.")
    capture:Show()
end

local function CreateBindingControl(parent, definition, x, y)
    local label = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    label:SetPoint("TOPLEFT", x, y - 5)
    label:SetWidth(158)
    label:SetJustifyH("LEFT")
    label:SetText(definition.label)

    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(88, 24)
    button:SetPoint("TOPLEFT", x + 162, y)
    button:SetText(EditMode.FormatBindingKey(EditMode.GetBinding(definition.id)))
    button:SetScript("OnClick", function()
        EditMode.BeginBindingCapture(definition)
    end)
    Tooltip(button, definition.label,
        definition.native and "Held action: one physical keyboard key. Its gameplay binding is suppressed only while Edit Mode is active."
        or "Click, then press the key or modifier chord to use while Edit Mode is active.")
    bindingControls[definition.id] = { button = button, label = label }
end

local function RestoreFramePosition(f)
    local p = EpsilonEditModeDB and EpsilonEditModeDB.optionsFramePos
    if type(p) == "table" and p[1] and p[2] and tonumber(p[3]) and tonumber(p[4]) then
        f:ClearAllPoints()
        f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else
        f:SetPoint("CENTER", UIParent, "CENTER", 0, 25)
    end
end

local function BuildFrame()
    if frame then return frame end
    frame = CreateFrame("Frame", "EpsilonEditModeOptionsFrame", UIParent, "BackdropTemplate")
    frame:SetSize(640, 665)
    frame:SetFrameStrata("DIALOG")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    RestoreFramePosition(frame)
    frame:Hide()
    table.insert(UISpecialFrames, frame:GetName())

    EditMode.LiteUI.ApplyOptionsChrome(frame)

    local title = frame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    title:SetPoint("TOP", 0, -10)
    title:SetText("Edit Mode Options")

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetSize(32, 32)
    close:SetPoint("TOPRIGHT", -1, 1)
    close:SetScript("OnClick", function() frame:Hide() end)

    -- Unlike retail's fixed settings panel, only this wood header is a drag handle.
    local drag = CreateFrame("Button", nil, frame)
    drag:SetPoint("TOPLEFT", 2, -2)
    drag:SetPoint("TOPRIGHT", close, "TOPLEFT", -2, 0)
    drag:SetHeight(29)
    drag:RegisterForDrag("LeftButton")
    drag:SetScript("OnDragStart", function() CloseDropdown(); frame:StartMoving() end)
    drag:SetScript("OnDragStop", function()
        frame:StopMovingOrSizing()
        local point, _, relativePoint, x, y = frame:GetPoint()
        EpsilonEditModeDB.optionsFramePos = { point, relativePoint, x, y }
    end)

    local scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 8, -38)
    scroll:SetPoint("BOTTOMRIGHT", -30, 14)
    scroll:EnableMouseWheel(true)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(595, 2115)
    scroll:SetScrollChild(content)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        local maximum = math.max(0, content:GetHeight() - self:GetHeight())
        self:SetVerticalScroll(Clamp(self:GetVerticalScroll() - delta * 42, 0, maximum))
        CloseDropdown()
    end)

    Section(content, "Hover and selection", -18)
    CreateColorControl(content, "hoverOutlineColor", "Hover color",
        "Color of the engine glow outline and flat body highlight on hovered objects.", 40, -49)
    CreateColorControl(content, "selectedOutlineColor", "Selection color",
        "Color of the engine glow outline and flat body highlight on selected objects. Selection takes priority when you hover a selected object.", 330, -49)
    local glowOpacity = CreateSlider(content, "nativeGlowOutlineAlpha", "Glow opacity", 0.0, 1.0, 0.05,
        45, -116, 215, function(value) return ("%.0f%%"):format(value * 100) end)
    Tooltip(glowOpacity, "Glow opacity",
        "Opacity of the engine glow outline for hovered and selected objects.")
    local glowBrightness = CreateSlider(content, "nativeGlowBodyIntensity", "Body brightness", 0.0, 0.10, 0.001,
        335, -116, 215, function(value) return ("%.0f%%"):format(value * 1000) end)
    glowBrightness.Low:SetText("0%")
    glowBrightness.High:SetText("100%")
    Tooltip(glowBrightness, "Body brightness",
        "Brightness added to the object's own colors using its hover or selection color. Zero keeps only the glow outline.")
    CreateToggle(content, "hoverTooltip", "Show hovered object name",
        "Displays the object's name beside the cursor.", 35, -163, 285, false)
    hoverTooltipDetails = CreateToggle(content, "hideTooltipBrackets", "Hide text in square brackets",
        nil, 330, -163, 240, true)
    Tooltip(hoverTooltipDetails, "Hide text in square brackets",
        "Omits bracketed tags from hovered object names without changing the catalogue name.")

    Section(content, "Origin selectors", -235)
    CreateToggle(content, "originDistanceFade", "Fade by character distance",
        "Origin points fade out with distance from your character and become unselectable past the cutoff.",
        35, -265, 285, false)
    local originFadeStartSlider = CreateSlider(content, "originFadeStart", "Full opacity through", 0, 249, 1,
        335, -269, 215, function(value) return ("%.0f yd"):format(value) end)
    Tooltip(originFadeStartSlider, "Full-opacity distance",
        "Origin points remain fully opaque up to this distance from your character.")
    local originFadeEndSlider = CreateSlider(content, "originFadeEnd", "Invisible past", 1, 250, 1,
        335, -321, 215, function(value) return ("%.0f yd"):format(value) end)
    Tooltip(originFadeEndSlider, "Origin visibility cutoff",
        "Origin points smoothly fade between the start distance and this cutoff, then stop being selectable.")

    CreateToggle(content, "originCursorFade", "Fade by cursor distance",
        "Independently brighten origin points as the cursor approaches them.",
        35, -376, 285, false)
    local originCursorRadiusSlider = CreateSlider(content, "originCursorRadius", "Cursor influence radius", 16, 500, 4,
        335, -380, 215, function(value) return ("%.0f px"):format(value) end)
    Tooltip(originCursorRadiusSlider, "Cursor influence radius",
        "Controls how far the cursor can brighten an origin point. Touching the point is always fully opaque.")
    local originCursorBaseAlphaSlider = CreateSlider(content, "originCursorBaseAlpha", "Cursor-idle opacity", 0.20, 0.60, 0.05,
        335, -432, 215, function(value) return ("%.0f%%"):format(value * 100) end)
    Tooltip(originCursorBaseAlphaSlider, "Cursor-idle opacity",
        "The opacity retained when the cursor is outside the influence radius. This setting is independent of character-distance fading.")

    Section(content, "Placement", -519)
    CreateDropdown(content, "placementBase", "Placement base",
        "Contact used when grabbed and catalogue objects meet the place cursor. Invalid model data falls back to Origin.",
        PLACEMENT_BASE_CHOICES, -546)

    Section(content, "Movement", -598)
    CreateDropdown(content, "arrowDirectionSource", "Arrow direction reference",
        "Camera uses the view heading; Character uses your facing. Both match the closest arrows on the active gizmo. Model always uses the gizmo's own arrows; forward is the model's front.",
        ARROW_DIRECTION_SOURCE_CHOICES, -625)
    local smoothMoveSpeedSlider = CreateSlider(content, "smoothMoveSpeed", "Smooth movement speed",
        0.5, 20.0, 0.5, 45, -690, 505,
        function(value) return ("%.1f yd/s"):format(value) end)
    Tooltip(smoothMoveSpeedSlider, "Smooth movement speed",
        "Controls free Arrow-key and Page Up/Page Down movement while snapping is off, including Page Up/Page Down lift while grabbing an object.")

    Section(content, "Catalogue", -758)
    CreateToggle(content, "catalogueQuickCollectionAssign", "Enable Ctrl-click collection assignment",
        "Ctrl-click a catalogue object to add it to the last collection explicitly chosen for another object.",
        35, -786, 520, false)

    Section(content, "Interface visibility", -1002)
    CreateToggle(content, "hideUI", "Hide UI while in Edit Mode",
        "Enable a clean editing view, then choose exactly which UI groups are hidden.", 35, -1030, 520, false)

    hideElementsPanel = CreateFrame("Frame", nil, content, "BackdropTemplate")
    hideElementsPanel:SetPoint("TOPLEFT", 30, -1080)
    hideElementsPanel:SetSize(535, 112)
    hideElementsPanel:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    hideElementsPanel:SetBackdropColor(0.025, 0.020, 0.016, 0.72)
    hideElementsPanel:SetBackdropBorderColor(0.38, 0.30, 0.17, 0.85)

    local hideElementsScroll = CreateFrame("ScrollFrame", nil, hideElementsPanel, "UIPanelScrollFrameTemplate")
    hideElementsScroll:SetPoint("TOPLEFT", 8, -6)
    hideElementsScroll:SetPoint("BOTTOMRIGHT", -28, 6)
    hideElementsScroll:EnableMouseWheel(true)

    local hideElementsContent = CreateFrame("Frame", nil, hideElementsScroll)
    hideElementsContent:SetSize(500, 134)
    hideElementsScroll:SetScrollChild(hideElementsContent)

    CreateToggle(hideElementsContent, "hideActionBars", "Action bars", nil, 10, -4, 240, true)
    CreateToggle(hideElementsContent, "hidePlayerFrame", "Player frame", nil, 10, -36, 240, true)
    CreateToggle(hideElementsContent, "hideTargetFrame", "Target frame", nil, 10, -68, 240, true)
    CreateToggle(hideElementsContent, "hideMinimap", "Minimap and attached buttons", nil, 10, -100, 250, true)
    CreateToggle(hideElementsContent, "hideAuras", "Buffs and debuffs", nil, 260, -4, 220, true)
    CreateToggle(hideElementsContent, "hideChat", "Chat frames", nil, 260, -36, 220, true)
    CreateToggle(hideElementsContent, "hideAddonFrames", "Other addon panels", nil, 260, -68, 220, true)
    Tooltip(controls.hideAddonFrames.button, "Other addon panels",
        "Hides currently shown addon panels registered to close with Escape. Edit Mode's own panels remain visible.")

    CreateToggle(hideElementsContent, "hideTRPToolbar", "Total RP 3 toolbar", nil, 10, -132, 470, true)
    controls.hideTRPToolbar.addonVisibility = "trpToolbar"
    CreateToggle(hideElementsContent, "hideArcanumBooks", "Arcanum quick-cast books", nil, 10, -164, 470, true)
    controls.hideArcanumBooks.addonVisibility = "arcanumBooks"

    Section(content, "Number-row hotkeys", -1214)
    local numberRowHelp = content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    numberRowHelp:SetPoint("TOPLEFT", 35, -1241)
    numberRowHelp:SetWidth(525)
    numberRowHelp:SetJustifyH("LEFT")
    numberRowHelp:SetTextColor(0.65, 0.62, 0.56)
    numberRowHelp:SetText("1 through = are blocked while Edit Mode is active. Allow modifier kinds through below; Edit Mode bindings always win. Multi-modifier chords require every held modifier to be allowed.")

    CreateToggle(content, "numberRowAllowNone", "Allow no modifier", nil, 35, -1286, 250, true)
    CreateToggle(content, "numberRowAllowShift", "Allow Shift", nil, 305, -1286, 240, true)
    CreateToggle(content, "numberRowAllowCtrl", "Allow Ctrl", nil, 35, -1318, 250, true)
    CreateToggle(content, "numberRowAllowAlt", "Allow Alt", nil, 305, -1318, 240, true)

    Section(content, "Edit Mode keybindings", -1386)
    local bindingHelp = content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    bindingHelp:SetPoint("TOPLEFT", 35, -1413)
    bindingHelp:SetWidth(410)
    bindingHelp:SetJustifyH("LEFT")
    bindingHelp:SetTextColor(0.65, 0.62, 0.56)
    bindingHelp:SetText("Click a binding, then press its new key. Conflicts swap keys so every action stays reachable.")
    local resetBindings = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
    resetBindings:SetSize(105, 24)
    resetBindings:SetPoint("TOPRIGHT", -35, -1408)
    resetBindings:SetText("Reset bindings")
    resetBindings:SetScript("OnClick", function() EditMode.ResetBindings() end)
    Tooltip(resetBindings, "Reset Edit Mode bindings", "Restores the original Edit Mode key map.")

    local bindingStartY = -1459
    for i = 1, #EditMode.bindingDefinitions do
        local column = (i - 1) % 2
        local row = math.floor((i - 1) / 2)
        CreateBindingControl(content, EditMode.bindingDefinitions[i], 35 + column * 270,
            bindingStartY - row * 31)
    end

    Section(content, "Experimental", -1875)
    CreateToggle(content, "nonUniformScale", "Enable non-uniform scaling",
        "Allows the scale gizmo's X, Y, and Z handles to resize independently. M2 and WMO collision is rebuilt locally from the per-axis transform.",
        35, -1903, 520, false)
    local nonUniformWarning = content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    nonUniformWarning:SetPoint("TOPLEFT", 35, -1954)
    nonUniformWarning:SetWidth(525)
    nonUniformWarning:SetJustifyH("LEFT")
    nonUniformWarning:SetTextColor(1.0, 0.35, 0.20)
    nonUniformWarning:SetText("Warning: non-uniform scale is client-side only. It is not visible to other players, cannot be saved to the server, and is discarded when the object is deselected or the option is disabled.")

    frame:SetScript("OnShow", function()
        CloseDropdown()
        Refresh()
        if optionsButton then optionsButton:SetChecked(true) end
    end)
    frame:SetScript("OnHide", function()
        CloseDropdown()
        if optionsButton then optionsButton:SetChecked(false) end
    end)
    return frame
end

local function ToggleOptions()
    if EditMode.DockState and EditMode.DockState.Enabled() then return EditMode.DockSettings.Toggle() end
    local f = BuildFrame()
    if f:IsShown() then f:Hide() else f:Show() end
end

EditMode.ToggleOptions = ToggleOptions
EditMode.slash.options = ToggleOptions
EditMode.slash.opts = ToggleOptions

-- Retail housing settings control beside the edit-mode button on the shared owner-control rail.
local topControls = _G.EpsilonEditModeTopControls
local editButton = _G.EpsilonEditModeEditButton
if topControls and editButton and EditMode.SetHousingControlsTexture then
    local button = CreateFrame("CheckButton", "EpsilonEditModeOptionsButton", topControls)
    optionsButton = button
    button:SetSize(36, 36)
    button:SetPoint("LEFT", editButton, "RIGHT", 10, 3)

    button:SetNormalTexture(EditMode.MEDIA .. "housing-decor-controls.blp")
    EditMode.SetHousingControlsTexture(button:GetNormalTexture(), 249, 85, 285, 121)
    button:SetPushedTexture(EditMode.MEDIA .. "housing-decor-controls.blp")
    EditMode.SetHousingControlsTexture(button:GetPushedTexture(), 287, 85, 323, 121)
    button:SetCheckedTexture(EditMode.MEDIA .. "housing-decor-controls.blp")
    EditMode.SetHousingControlsTexture(button:GetCheckedTexture(), 363, 47, 399, 83)
    button:SetHighlightTexture(EditMode.MEDIA .. "housing-decor-controls.blp", "ADD")
    EditMode.SetHousingControlsTexture(button:GetHighlightTexture(), 363, 47, 399, 83)
    button:GetHighlightTexture():SetAlpha(0.5)

    button:SetScript("OnClick", function(self)
        ToggleOptions()
        self:SetChecked(frame and frame:IsShown() or false)
    end)
    Tooltip(button, "Options", "Hover visuals, placement, movement and interface visibility.", 1, 1, 1)
end

-- Keep SavedVariables honest when toolbar controls or slash commands change menu-owned values.
local function WrapSlash(verb, keys)
    local old = EditMode.slash[verb]
    if not old then return end
    EditMode.slash[verb] = function(...)
        local result = old(...)
        for _, key in ipairs(keys) do
            local global = GLOBALS[key]
            if global then EditMode.SaveOption(key, _G[global]) end
        end
        return result
    end
end
WrapSlash("origins", {"origins"})
WrapSlash("vsnap", {"vsnap"})
WrapSlash("snap", {"snap"})
WrapSlash("snapmode", {"snapMove"})

local function RestoreSavedOptions()
    ApplyAll()
    Refresh()
end

local function SnapshotCurrentOptions()
    local o = DB()

    -- Globals are the native runtime's authoritative current values. Capture them again just
    -- before SavedVariables serialization so toolbar/slash/native-facing changes cannot leave
    -- the menu's persisted copy stale.
    for key, globalName in pairs(GLOBALS) do
        local value = _G[globalName]
        if value ~= nil and DEFAULTS[key] ~= nil
            and not (key == "nativeGlowBodyIntensity" and customizationBodyHighlightHidden) then
            if type(DEFAULTS[key]) == "boolean" then
                o[key] = value == true or tonumber(value) == 1
            else
                local number = tonumber(value)
                if number ~= nil then o[key] = number end
            end
        end
    end

    o.hideUI = EpsilonEditModeDB.hideEditUI == true
    local elements = EpsilonEditModeDB.hideEditUIElements or {}
    for optionKey, elementKey in pairs(UI_ELEMENT_OPTIONS) do
        o[optionKey] = elements[elementKey] == true
    end
    for key, value in pairs(FIXED) do o[key] = value end
    o.nativeGlowBodyIntensity = Clamp(o.nativeGlowBodyIntensity, 0, 0.10)
    NormalizeOriginFadeOptions()
end

-- Restore only after this addon's SavedVariables have loaded. Reapplying at PLAYER_LOGIN keeps
-- native globals correct even if another startup component touched them after ADDON_LOADED, and
-- PLAYER_LOGOUT takes one final authoritative snapshot immediately before WoW writes the file.
local init = CreateFrame("Frame")
init:RegisterEvent("ADDON_LOADED")
init:RegisterEvent("PLAYER_LOGIN")
init:RegisterEvent("PLAYER_LOGOUT")
init:SetScript("OnEvent", function(self, event, loadedAddon)
    if event == "ADDON_LOADED" then
        if loadedAddon ~= ADDON then return end
        self:UnregisterEvent("ADDON_LOADED")
        RestoreSavedOptions()
    elseif event == "PLAYER_LOGIN" then
        RestoreSavedOptions()
    else
        SnapshotCurrentOptions()
    end
end)
