local ADDON, EditMode = ...
-- Shared dropdown artwork, independent of full editor settings.
local DROPDOWN_ART = (EditMode.MEDIA or ("Interface/AddOns/" .. ADDON .. "/media/")) .. "common-dropdown.blp"
local function Crop(texture, file, sheetW, sheetH, left, top, right, bottom)
    texture:SetTexture(file)
    texture:SetTexCoord(left/sheetW, right/sheetW, top/sheetH, bottom/sheetH)
end
-- Exact CommonDropdown atlas members used by retail's WowStyle1DropdownTemplate.
-- These are shipped locally because none of the common-dropdown-* atlases exist in 9.2.7.
local RETAIL_DROPDOWN_ATLAS = {
    textholder = { 1, 163, 55, 204 },
    normal = { 57, 163, 84, 190 },
    disabled = { 93, 221, 120, 248 },
    hover = { 175, 221, 202, 248 },
    open = { 216, 209, 243, 236 },
    pressed = { 257, 86, 284, 113 },
    pressedhover = { 257, 144, 284, 171 },
}

local function SetRetailDropdownAtlas(texture, atlas)
    local member = RETAIL_DROPDOWN_ATLAS[atlas]
    Crop(texture, DROPDOWN_ART, 512, 256, member[1], member[2], member[3], member[4])
end

local function CreateRetailDropdownTextHolder(button)
    local member = RETAIL_DROPDOWN_ATLAS.textholder
    local left, top, right, bottom = member[1], member[2], member[3], member[4]
    -- common-dropdown-textholder is authored as an exact 18/18/18 horizontal
    -- three-slice. The 9px margins used by the 27px arrow sprites do not apply.
    local cap = (right - left) / 3

    local holder = {}
    holder.Left = button:CreateTexture(nil, "BACKGROUND")
    holder.Left:SetPoint("TOPLEFT", button, "TOPLEFT", -8, 7)
    holder.Left:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", -8, -9)
    holder.Left:SetWidth(cap)
    Crop(holder.Left, DROPDOWN_ART, 512, 256, left, top, left + cap, bottom)

    holder.Right = button:CreateTexture(nil, "BACKGROUND")
    holder.Right:SetPoint("TOPRIGHT", button, "TOPRIGHT", 8, 7)
    holder.Right:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", 8, -9)
    holder.Right:SetWidth(cap)
    Crop(holder.Right, DROPDOWN_ART, 512, 256, right - cap, top, right, bottom)

    holder.Middle = button:CreateTexture(nil, "BACKGROUND")
    holder.Middle:SetPoint("TOPLEFT", holder.Left, "TOPRIGHT")
    holder.Middle:SetPoint("BOTTOMRIGHT", holder.Right, "BOTTOMLEFT")
    Crop(holder.Middle, DROPDOWN_ART, 512, 256, left + cap, top, right - cap, bottom)

    return holder
end

local function CreateRetailDropdownMenuBackground(menu)
    -- common-dropdown-bg is a 68px square with 17px corners. Retail expands
    -- it 10px horizontally and 3px vertically around the menu content frame.
    local left, top, right, bottom = 1, 93, 69, 161
    local cap = 17
    local pieces = {}

    local function Piece(name, l, t, r, b)
        local texture = menu:CreateTexture(nil, "BACKGROUND", nil, -8)
        Crop(texture, DROPDOWN_ART, 512, 256, l, t, r, b)
        texture:SetAlpha(0.925)
        pieces[name] = texture
        return texture
    end

    local tl = Piece("TopLeft", left, top, left + cap, top + cap)
    tl:SetSize(cap, cap)
    tl:SetPoint("TOPLEFT", menu, "TOPLEFT", -10, 3)

    local tr = Piece("TopRight", right - cap, top, right, top + cap)
    tr:SetSize(cap, cap)
    tr:SetPoint("TOPRIGHT", menu, "TOPRIGHT", 10, 3)

    local bl = Piece("BottomLeft", left, bottom - cap, left + cap, bottom)
    bl:SetSize(cap, cap)
    bl:SetPoint("BOTTOMLEFT", menu, "BOTTOMLEFT", -10, -3)

    local br = Piece("BottomRight", right - cap, bottom - cap, right, bottom)
    br:SetSize(cap, cap)
    br:SetPoint("BOTTOMRIGHT", menu, "BOTTOMRIGHT", 10, -3)

    local topEdge = Piece("TopEdge", left + cap, top, right - cap, top + cap)
    topEdge:SetPoint("TOPLEFT", tl, "TOPRIGHT")
    topEdge:SetPoint("BOTTOMRIGHT", tr, "BOTTOMLEFT")

    local bottomEdge = Piece("BottomEdge", left + cap, bottom - cap, right - cap, bottom)
    bottomEdge:SetPoint("TOPLEFT", bl, "TOPRIGHT")
    bottomEdge:SetPoint("BOTTOMRIGHT", br, "BOTTOMLEFT")

    local leftEdge = Piece("LeftEdge", left, top + cap, left + cap, bottom - cap)
    leftEdge:SetPoint("TOPLEFT", tl, "BOTTOMLEFT")
    leftEdge:SetPoint("BOTTOMRIGHT", bl, "TOPRIGHT")

    local rightEdge = Piece("RightEdge", right - cap, top + cap, right, bottom - cap)
    rightEdge:SetPoint("TOPLEFT", tr, "BOTTOMLEFT")
    rightEdge:SetPoint("BOTTOMRIGHT", br, "TOPRIGHT")

    local center = Piece("Center", left + cap, top + cap, right - cap, bottom - cap)
    center:SetPoint("TOPLEFT", tl, "BOTTOMRIGHT")
    center:SetPoint("BOTTOMRIGHT", br, "TOPLEFT")

    return pieces
end

-- Mirrors retail's GetWowStyle1ArrowButtonState ordering.
local function UpdateRetailDropdownArt(button)
    local state
    if not button:IsEnabled() then
        state = "disabled"
    elseif button._pressed and button._hovered then
        state = "pressedhover"
    elseif button._hovered then
        state = "hover"
    elseif button._pressed then
        state = "pressed"
    elseif button._menuOpen then
        state = "open"
    else
        state = "normal"
    end
    SetRetailDropdownAtlas(button.Arrow, state)
end

-- Light uses the same retail artwork while retaining the 9.2.7 dropdown menu.
EditMode.RetailDropdownArt = {
    CreateTextHolder = CreateRetailDropdownTextHolder,
    CreateMenuBackground = CreateRetailDropdownMenuBackground,
    Update = UpdateRetailDropdownArt,
}
