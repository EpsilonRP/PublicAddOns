local ADDON, EditMode = ...
local UI = {}
EditMode.LiteUI = UI

function UI.SetMenuShown(enabled)
    -- Retain the hidden control host while its shared controllers are migrated.
    EpsilonEditModeBar:Hide()
    if EditMode.DockUI then EditMode.DockUI.ApplyVisibility() end
end

-- Keep Lite and its popups on the same viewport-aligned Epsilon background.
-- EpsilonLib is optional, so share the native-size tile fallback as well.
local function ApplyBackground(frame, body)
    local epsilonAPI = EpsilonLib and EpsilonLib.API
    if epsilonAPI and type(epsilonAPI.Resource) == "function" then
        body:SetTexture(epsilonAPI.Resource("MainBg"), "REPEAT", "REPEAT")
        body:SetHorizTile(false); body:SetVertTile(false)
        local texSize = 1024
        local lastLeft, lastTop, lastWidth, lastHeight, lastScreenHeight
        local function UpdateBackground()
            local left, top = body:GetLeft(), body:GetTop()
            if not left or not top then return end
            -- Sample the actual fill rectangle in UIParent coordinates, including
            -- the window's scale, so the artwork stays fixed behind every panel.
            local scale = body:GetEffectiveScale() / UIParent:GetEffectiveScale()
            left, top = left * scale, top * scale
            local width, height = body:GetWidth() * scale, body:GetHeight() * scale
            local screenHeight = UIParent:GetHeight()
            if left == lastLeft and top == lastTop and width == lastWidth
                and height == lastHeight and screenHeight == lastScreenHeight then return end
            lastLeft, lastTop, lastWidth, lastHeight, lastScreenHeight = left, top, width, height, screenHeight
            local u, v = (left % texSize) / texSize, ((screenHeight - top) % texSize) / texSize
            -- Wrap only the origin. Wrapping the far edge discards whole tiles
            -- and stretches the remainder once expanded categories exceed 1024.
            body:SetTexCoord(u, u + width / texSize, v, v + height / texSize)
        end
        frame:HookScript("OnUpdate", UpdateBackground)
        UpdateBackground()
    else
        body:SetTexture(EditMode.MEDIA .. "catalogue/panel-bg-tile.tga", "REPEAT", "REPEAT")
        body:SetHorizTile(true); body:SetVertTile(true)
    end
    body:SetVertexColor(1, 1, 1); body:SetAlpha(1)
end

function UI.ApplyPopupBackdrop(frame)
    frame:SetBackdrop({
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 16,
    })
    frame:SetBackdropBorderColor(0.72, 0.48, 0.16, 1)
    local body = frame:CreateTexture(nil, "BACKGROUND")
    body:SetPoint("TOPLEFT", 4, -4)
    body:SetPoint("BOTTOMRIGHT", -4, 4)
    frame.Bg = body
    ApplyBackground(frame, body)
end

-- Shared Full Options and Nearby Objects shell: translucent tiled body,
-- repeating wood header, and inset gold edge rules.
function UI.ApplyOptionsChrome(parent, bare)
    local body = parent:CreateTexture(nil, "BACKGROUND", nil, 0)
    parent.Bg = body
    body:SetAllPoints()
    body:SetTexture(EditMode.MEDIA .. "catalogue/panel-bg-tile.tga", "REPEAT", "REPEAT")
    body:SetHorizTile(true)
    body:SetVertTile(true)
    body:SetVertexColor(0.45, 0.45, 0.45)
    body:SetAlpha(0.75)

    local header = parent:CreateTexture(nil, "BACKGROUND", nil, 2)
    header:SetTexture(EditMode.MEDIA .. "catalogue/nav-bg-primary-h.tga", "REPEAT", "CLAMP")
    header:SetHorizTile(true)
    header:SetVertTile(false)
    header:SetPoint("TOPLEFT", 2, -2)
    header:SetPoint("TOPRIGHT", -2, -2)
    header:SetHeight(29)
    header:SetShown(not bare)

    local top = parent:CreateTexture(nil, "BORDER")
    top:SetColorTexture(0.72, 0.48, 0.16, 0.9)
    top:SetHeight(1)
    top:SetPoint("TOPLEFT", 2, -1)
    top:SetPoint("TOPRIGHT", -2, -1)

    local bottom = parent:CreateTexture(nil, "BORDER")
    bottom:SetColorTexture(0.32, 0.20, 0.07, 0.95)
    bottom:SetHeight(2)
    bottom:SetPoint("BOTTOMLEFT", 2, 1)
    bottom:SetPoint("BOTTOMRIGHT", -2, 1)

    local left = parent:CreateTexture(nil, "BORDER")
    left:SetColorTexture(0.40, 0.26, 0.09, 0.95)
    left:SetWidth(2)
    left:SetPoint("TOPLEFT", 1, -2)
    left:SetPoint("BOTTOMLEFT", 1, 2)

    local right = parent:CreateTexture(nil, "BORDER")
    right:SetColorTexture(0.40, 0.26, 0.09, 0.95)
    right:SetWidth(2)
    right:SetPoint("TOPRIGHT", -1, -2)
    right:SetPoint("BOTTOMRIGHT", -1, 2)

    local headerRule = parent:CreateTexture(nil, "BORDER")
    headerRule:SetColorTexture(0, 0, 0, 0.7)
    headerRule:SetHeight(1)
    headerRule:SetPoint("TOPLEFT", 4, -31)
    headerRule:SetPoint("TOPRIGHT", -4, -31)
    headerRule:SetShown(not bare)
    parent.optionsChrome={body,header,top,bottom,left,right,headerRule}
end

local function WindowScale(value)
    value = tonumber(value)
    if not value or value ~= value or value == math.huge or value == -math.huge then return 1 end
    return math.max(0.5, math.min(2, value))
end

function UI.AddResizeHandle(light)
    local handle = CreateFrame("Button", nil, light)
    light.ResizeDragger = handle
    handle:SetSize(16, 16)
    handle:SetPoint("BOTTOMRIGHT", -2, 2)
    handle:SetFrameLevel(light.NineSlice:GetFrameLevel() + 1)
    handle:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    handle:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    handle:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")

    local drag
    local function Save()
        EpsilonEditModeDB = EpsilonEditModeDB or {}
        EpsilonEditModeDB.liteWindowScale = light:GetScale()
        local point, _, relativePoint, x, y = light:GetPoint()
        EpsilonEditModeDB.pos = {point, relativePoint, x, y}
    end
    local function SetScale(value)
        local scale, previous = WindowScale(value), light:GetScale()
        if scale == previous then return end
        -- ObjectMover keeps its bottom-left corner fixed while scaling. Convert
        -- the anchor too, including at the limits, so the window does not jump.
        local x, y = light:GetLeft(), light:GetBottom()
        light:ClearAllPoints()
        light:SetScale(scale)
        light:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x * previous / scale, y * previous / scale)
    end
    local function Stop()
        if not drag then return end
        drag = nil
        Save()
    end
    handle:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" then
            drag = {x=GetCursorPosition(), scale=light:GetScale(),
                width=light:GetWidth() * light:GetEffectiveScale()}
            GameTooltip:Hide()
        elseif button == "RightButton" then
            drag = nil
            SetScale(1)
            Save()
        end
    end)
    handle:SetScript("OnMouseUp", function(_, button) if button == "LeftButton" then Stop() end end)
    handle:SetScript("OnHide", Stop)
    handle:SetScript("OnUpdate", function()
        if not drag then return end
        if not IsMouseButtonDown("LeftButton") then Stop(); return end
        -- Use the initial cursor offset so grabbing anywhere on the handle has
        -- no first-frame jump. Effective scale includes the global UI scale.
        local x = GetCursorPosition()
        SetScale(drag.scale * (1 + (x - drag.x) / drag.width))
    end)
    handle:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText("Window Size")
        GameTooltip:AddLine("Drag to resize (50% to 200%). Right-click to reset.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    handle:SetScript("OnLeave", function() GameTooltip:Hide() end)
    handle:RegisterEvent("ADDON_LOADED")
    handle:SetScript("OnEvent", function(self, _, name)
        if name ~= ADDON then return end
        light:SetScale(WindowScale(EpsilonEditModeDB and EpsilonEditModeDB.liteWindowScale))
        self:UnregisterEvent("ADDON_LOADED")
    end)
    return handle
end

-- Shared by the full and standalone profiles. Hosts supply only their entry-point placement.
function UI.CreatePanel()
    local MEDIA = EditMode.MEDIA
    local MODES, MakeToolButton = EditMode.Tools.modes, EditMode.Tools.MakeButton
    local liteToolButtons = {}
    local L_BTN, L_GAP = 42, 10
    local light = CreateFrame("Frame", "EpsilonEditModeBar", UIParent, "PortraitFrameTemplateNoCloseButton")
    light:SetSize(300, 330)
    light:SetPoint("CENTER")
    light:SetMovable(true); light:EnableMouse(true); light:SetClampedToScreen(true); light:SetToplevel(true)
    light:SetFrameStrata("HIGH")
    ButtonFrameTemplateMinimizable_HidePortrait(light)
    light.TopTileStreaks:Hide()
    -- Use ObjectMover's shared Epsilon shell, including its two header-button sockets.
    -- Keep the native border when the optional EpsilonLib layout is unavailable.
    local lightLayout = "EpsilonGoldBorderFrameDoubleButtonTemplateNoPortrait"
    if NineSliceUtil.GetLayout(lightLayout) then
        NineSliceUtil.ApplyLayoutByName(light.NineSlice, lightLayout)
    end
    -- Keep NineSlicePanelTemplate's overlay level so the window border covers
    -- the full-width category artwork, as it does in ObjectMover.

    -- Match ObjectMover's viewport-anchored "thumbprint" body: the window moves over one fixed
    -- screen-space background while its header, controls, and borders travel with the frame.
    ApplyBackground(light, light.Bg)
    local lightHeader = light.TitleBg
    lightHeader:SetTexture(MEDIA .. "catalogue/nav-bg-primary-h.tga", "REPEAT", "CLAMP")
    lightHeader:SetTexCoord(0, 1, 0, 1)
    lightHeader:SetHorizTile(true); lightHeader:SetVertTile(false)
    lightHeader:ClearAllPoints()
    lightHeader:SetPoint("TOPLEFT", 2, -2); lightHeader:SetPoint("TOPRIGHT", -46, -2); lightHeader:SetHeight(18)

    local lTitle = light.TitleText
    lTitle:ClearAllPoints()
    lTitle:SetPoint("TOP", 0, -5)
    lTitle:SetPoint("LEFT", 15, 0); lTitle:SetPoint("RIGHT", -52, 0)
    lTitle:SetText("Edit Mode")
    -- Match the close control inherited by ObjectMover's portrait-frame shell.
    local lightClose = CreateFrame("Button", nil, light, "UIPanelCloseButton")
    light.CloseButton = lightClose
    lightClose:SetPoint("TOPRIGHT", 5.6, 5)
    lightClose:SetScript("OnClick", function()
        EditMode.SetLiteMode(false)
    end)

    local lightDrag = CreateFrame("Button", nil, light)
    lightDrag:SetPoint("TOPLEFT", 4, -2); lightDrag:SetPoint("TOPRIGHT", -48, -2)
    lightDrag:SetHeight(18); lightDrag:RegisterForDrag("LeftButton")
    lightDrag:SetScript("OnDragStart", function() light:StartMoving() end)
    lightDrag:SetScript("OnDragStop", function()
        light:StopMovingOrSizing()
        local p,_,rp,x,y = light:GetPoint()
        EpsilonEditModeDB = EpsilonEditModeDB or {}; EpsilonEditModeDB.pos = { p, rp, x, y }
    end)
    UI.AddResizeHandle(light)
    light:Hide()

    -- Native toast shade with the stock dark-gold strip used by ObjectMover
    -- before its red tint. Both layers stay below the controls and window border.
    local selectionShade = light:CreateTexture(nil, "BACKGROUND", nil, 1)
    selectionShade:SetAtlas("AftLevelup-ToastBG")
    selectionShade:SetPoint("TOPLEFT", 4, -29)
    selectionShade:SetPoint("TOPRIGHT", -4, -29)
    selectionShade:SetHeight(84)
    local selectionGold = light:CreateTexture(nil, "BACKGROUND", nil, 2)
    selectionGold:SetAtlas("search-select")
    selectionGold:SetVertexColor(0.55, 0.55, 0.55)
    selectionGold:SetPoint("TOPLEFT", 6, -31)
    selectionGold:SetPoint("TOPRIGHT", -6, -31)
    selectionGold:SetHeight(80)

    do
        local row = CreateFrame("Frame", nil, light)
        row:SetSize(L_BTN * 3 + L_GAP * 2, L_BTN)
        row:SetPoint("TOP", light, "TOP", 0, -39)
        local prev
        for i, m in ipairs(MODES) do
            local b = MakeToolButton(row, m, L_BTN, false)
            liteToolButtons[#liteToolButtons + 1] = b
            if i == 1 then b:SetPoint("LEFT", row, "LEFT", 0, 0)
            else b:SetPoint("LEFT", prev, "RIGHT", L_GAP, 0) end
            prev = b
        end
    end

    local liteEmptyState = light:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    liteEmptyState:SetPoint("CENTER", selectionShade, "CENTER")
    liteEmptyState:SetText("Select a GameObject")
    liteEmptyState:SetTextColor(0.72, 0.69, 0.63)

    local liteControlsEnabled
    local selectionName = CreateFrame("Frame", "EpsilonEditModeLiteSelectionName", light)
    selectionName:SetPoint("TOPLEFT", 16, -85)
    selectionName:SetPoint("TOPRIGHT", -16, -85)
    selectionName:SetHeight(22)
    selectionName:EnableMouse(true)
    selectionName.Text = selectionName:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    selectionName.Text:SetAllPoints()
    selectionName.Text:SetWordWrap(false)
    selectionName.Text:SetJustifyH("CENTER")
    EditMode.LiteButtonSkin.Font(selectionName.Text, 12)
    selectionName:Hide()
    local function ShowSelectionName(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText("Selected Object")
        GameTooltip:AddLine(self.Text:GetText(), 1, 0.82, 0, true)
        GameTooltip:Show()
    end
    selectionName:SetScript("OnEnter", ShowSelectionName)
    selectionName:SetScript("OnLeave", function() GameTooltip:Hide() end)
    selectionName:SetScript("OnHide", function(self)
        if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
    end)
    light.RefreshSelectionName = function()
        -- The host already owns and clears this server selection record.
        local selected = liteControlsEnabled and OPLastSelectedObjectData
        local name = ""
        if selected and selected[1] then
            name = EditMode.ObjectRecords.Name(selected)
            if type(name) ~= "string" or not name:find("%S") then
                name = "GameObject "..tostring(selected[2] or selected[1])
            end
            name = name:gsub("|", "||"):gsub("%c", " ")
        end
        if selectionName.Text:GetText() == name then return end
        selectionName.Text:SetText(name)
        selectionName:SetShown(name ~= "")
        if GameTooltip:IsOwned(selectionName) then ShowSelectionName(selectionName) end
    end
    local function SetLiteControlsEnabled(enabled)
        enabled = enabled and true or false
        if liteControlsEnabled == enabled then return end
        liteControlsEnabled = enabled
        light.RefreshSelectionName()
        for i = 1, #liteToolButtons do
            liteToolButtons[i]:SetShown(enabled)
        end
        if EditMode.RefreshLiteControls then EditMode.RefreshLiteControls() end
        liteEmptyState:SetShown(not enabled)
    end
    SetLiteControlsEnabled(false)
    return light, SetLiteControlsEnabled
end

function UI.CreateToggle(parent)
    local liteButton = CreateFrame("CheckButton", "EpsilonEditModeLiteButton", parent)
    liteButton:SetSize(36, 36)
    -- Like the other tray icons: T's icon alone (ToolUI.lua TRAY_BUTTON), with no held or on look,
    -- and the launcher's glow at half strength while the pointer is over it.
    local art = EditMode.TrayButtonArt
    liteButton:SetNormalTexture(art.texture)
    EditMode.SetTrayButtonTexture(liteButton:GetNormalTexture(), "icon")
    liteButton:SetHighlightAtlas("ChallengeMode-KeystoneSlotFrameGlow")
    local highlight = liteButton:GetHighlightTexture()
    highlight:ClearAllPoints()
    highlight:SetPoint("CENTER")
    highlight:SetAlpha(0.5)
    liteButton:SetScript("OnClick", function(self) EditMode.SetMenuOpen(self:GetChecked()) end)
    liteButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText("Edit Mode", 1, 1, 1)
        GameTooltip:AddLine("Provides gizmo and mouse controls for placing gameobjects.", 0.8, 0.8, 0.8, true)
        GameTooltip:Show()
    end)
    liteButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return liteButton
end
