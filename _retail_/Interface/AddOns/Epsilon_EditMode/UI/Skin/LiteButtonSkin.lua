local ADDON, EditMode = ...

-- Retail game-menu art, recolored to the existing Epsilon blue button palette.
-- Bundled coordinates keep the modern atlas independent of the 9.2.7 client.

local Skin = {}
EditMode.LiteButtonSkin = Skin
local MEDIA = EditMode.MEDIA or ("Interface/AddOns/" .. ADDON .. "/media/")
local TEXTURE = MEDIA .. "retail-buttons/epsilon-menu.tga"
Skin.font = MEDIA .. "wc3/FRIZQT__.TTF"
local stateTop = { normal=0, hover=0, pressed=256, disabled=128 }
local setUIFont = EditMode.UIFont and EditMode.UIFont.Set or function(label, path, size, flags) label:SetFont(path, size, flags) end

function Skin.Font(label, size)
    setUIFont(label, Skin.font, size or 12, "")
    label:SetShadowColor(0, 0, 0, 0.9)
    label:SetShadowOffset(0, -1)
end

-- Port the retail ThreeSliceButtonMixin width policy. Scale the original end
-- art with height and repeat the 64px center. On narrow controls, clip the
-- inner ends of the caps instead of squeezing the outer beveled corners.
-- Legacy style names remain accepted so existing Light callers keep their API.
function Skin.Layout(style, width, height, emit)
    if width <= 0 or height <= 0 then return end
    local scale = height / 128
    local left, right = 114 * scale, 292 * scale
    if left + right > width then
        if width >= 2 * left then
            right = width - left
        else
            left, right = width / 2, width / 2
        end
    end
    emit(0, 0, left, height, 0, left/scale/512, 0, 128/512)
    local x, finish = left, width - right
    while x < finish - 0.0001 do
        local tile = math.min(64 * scale, finish - x)
        emit(x, 0, tile, height, 114/512, (114 + tile/scale)/512, 0, 128/512)
        x = x + tile
    end
    emit(finish, 0, right, height, (470 - right/scale)/512, 470/512, 0, 128/512)
end

local colors = {
    normal={1,1,1}, hover={1,1,1},
    pressed={1,1,1}, disabled={0.4,0.4,0.4},
}

function Skin.Refresh(button)
    local skin = button.liteSkin
    if not skin then return end
    local selected = skin.selected or (button.GetChecked and button:GetChecked())
    local state = not button:IsEnabled() and "disabled"
        or (selected or skin.pressed) and "pressed" or skin.hover and "hover" or "normal"
    if skin.state == state then return end
    skin.state = state
    for _, piece in ipairs(skin.pieces) do
        local top = stateTop[state]
        piece.base:SetTexCoord(piece.left, piece.right, top/512, (top+128)/512)
    end
    local color = colors[state]
    skin.label:SetTextColor(color[1], color[2], color[3])
    skin.label:ClearAllPoints()
    skin.label:SetPoint("CENTER", 0, state == "pressed" and -1 or 0)
end

function Skin.SetSelected(button, selected)
    button.liteSkin.selected = selected and true or false
    Skin.Refresh(button)
end

function Skin.Apply(button, style, size)
    if button.liteSkin then return end
    button:SetNormalTexture(nil)
    button:SetPushedTexture(nil)
    button:SetHighlightTexture(nil)
    button:SetDisabledTexture(nil)
    if button.SetCheckedTexture then button:SetCheckedTexture(nil) end
    local label = button:CreateFontString(nil, "OVERLAY")
    Skin.Font(label, size or 12)
    label:SetJustifyH("CENTER")
    label:SetWordWrap(false)
    button:SetFontString(label)
    button:SetPushedTextOffset(0, 0)
    -- Let the native Button own hover visibility, independently of tooltip
    -- scripts and skin refreshes. This also highlights a selected button.
    local glow = button:CreateTexture(nil, "HIGHLIGHT")
    glow:SetTexture(TEXTURE)
    glow:SetBlendMode("ADD")
    glow:SetAllPoints(button)
    glow:SetTexCoord(0,441/512,384/512,1)
    button:SetHighlightTexture(glow)
    local skin = {style=style, pieces={}, label=label, glow=glow}
    button.liteSkin = skin
    local function Layout()
        local count = 0
        Skin.Layout(skin.style, button:GetWidth(), button:GetHeight(), function(x,y,w,h,l,r)
            count = count+1
            local piece = skin.pieces[count]
            if not piece then
                piece = {base=button:CreateTexture(nil, "BACKGROUND")}
                piece.base:SetTexture(TEXTURE)
                skin.pieces[count] = piece
            end
            piece.left, piece.right = l, r
            piece.base:ClearAllPoints()
            piece.base:SetPoint("TOPLEFT", button, "TOPLEFT", x, -y)
            piece.base:SetSize(w,h)
            piece.base:Show()
        end)
        for i = count+1, #skin.pieces do
            local piece = skin.pieces[i]
            piece.base:Hide()
        end
        label:SetWidth(math.max(1,button:GetWidth()-(skin.textInset or 10)))
        skin.state = nil
        Skin.Refresh(button)
    end
    button:HookScript("OnSizeChanged", Layout)
    button:HookScript("OnEnter", function() skin.hover=true; Skin.Refresh(button) end)
    button:HookScript("OnLeave", function() skin.hover=false; skin.pressed=false; Skin.Refresh(button) end)
    button:HookScript("OnMouseDown", function(_, mouse)
        if mouse == "LeftButton" and button:IsEnabled() then skin.pressed=true; Skin.Refresh(button) end
    end)
    button:HookScript("OnMouseUp", function() skin.pressed=false; Skin.Refresh(button) end)
    button:HookScript("OnEnable", function() Skin.Refresh(button) end)
    button:HookScript("OnDisable", function() skin.pressed=false; Skin.Refresh(button) end)
    button:HookScript("OnHide", function() skin.hover=false; skin.pressed=false; Skin.Refresh(button) end)
    Layout()
end

function Skin.Dropdown(dropdown, width)
    local button = dropdown.Button
    if button.liteDropdown then return end
    local art = EditMode.RetailDropdownArt
    dropdown.Left:Hide(); dropdown.Middle:Hide(); dropdown.Right:Hide()
    button:ClearAllPoints()
    button:SetPoint("TOPLEFT", dropdown, "TOPLEFT", 16, -4)
    button:SetSize(width+18, 25)
    button:SetNormalTexture(nil)
    button:SetPushedTexture(nil)
    button:SetHighlightTexture(nil)
    button:SetDisabledTexture(nil)
    button.Background = art.CreateTextHolder(button)
    button.Arrow = button:CreateTexture(nil, "OVERLAY")
    button.Arrow:SetSize(27, 27)
    button.Arrow:SetPoint("RIGHT", button, "RIGHT", 1, -3)

    -- Keep UIDropDownMenu's own text region as the displayed selection. A second
    -- Button font string can lose its initial text during native button setup.
    local label = dropdown.Text
    label:SetParent(button)
    label:SetDrawLayer("OVERLAY")
    label:ClearAllPoints()
    Skin.Font(label, 10)
    label:SetHeight(10)
    label:SetPoint("TOPLEFT", 8, -8)
    label:SetPoint("TOPRIGHT", button.Arrow, "LEFT", 0, 0)
    label:SetJustifyH("LEFT")
    label:SetWordWrap(false)
    label:Show()
    button.liteDropdown = true

    local function Refresh()
        art.Update(button)
        local brightness = button:IsEnabled() and 1 or 0.4
        label:SetTextColor(brightness, brightness, brightness)
    end
    button:HookScript("OnEnter", function() button._hovered=true; Refresh() end)
    button:HookScript("OnLeave", function() button._hovered=false; button._pressed=false; Refresh() end)
    button:HookScript("OnMouseDown", function(_, mouse)
        if mouse == "LeftButton" and button:IsEnabled() then button._pressed=true; Refresh() end
    end)
    button:HookScript("OnMouseUp", function() button._pressed=false; Refresh() end)
    button:HookScript("OnEnable", Refresh)
    button:HookScript("OnDisable", function() button._pressed=false; Refresh() end)
    button:HookScript("OnHide", function() button._hovered=false; button._pressed=false; Refresh() end)

    -- These per-dropdown callbacks are supported by 9.2.7 UIDropDownMenu.
    -- The shared list frame must shed our artwork before another menu uses it.
    dropdown.hideBackdrops = true
    dropdown.listFrameOnShow = function()
        local menu = _G.DropDownList1
        if not menu.epsilonLiteBackground then
            menu.epsilonLiteBackground = art.CreateMenuBackground(menu)
            menu:HookScript("OnHide", function()
                for _, texture in pairs(menu.epsilonLiteBackground) do texture:Hide() end
            end)
        end
        for _, texture in pairs(menu.epsilonLiteBackground) do texture:Show() end
        button._menuOpen = true
        Refresh()
    end
    dropdown.onHide = function()
        button._menuOpen = false
        Refresh()
    end
    Refresh()
end
