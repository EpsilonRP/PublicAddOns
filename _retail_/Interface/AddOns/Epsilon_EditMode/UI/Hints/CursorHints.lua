local _, E = ...
-- Words that follow the pointer are a game tooltip (GameTooltipTemplate), so they look like the
-- game's own tooltips and grow and shrink with the UI scale. A source returns a title, an optional
-- second line, and how far right of the hot spot the tooltip starts as a share of the screen
-- height; or nothing. The first source with words wins.
local Hints = {sources = {}}
E.CursorHints = Hints
local tooltip, shownTitle, shownDetail

function Hints.Register(source)
    Hints.sources[#Hints.sources + 1] = source
end

-- T, then click. The runtime draws the reticle and publishes TARGETPICKCLEAR, the room the
-- reticle and the cursor picture need.
local PICK_TITLES = {
    "Click an object to snap to its grid",
    "Click an object to copy its rotation",
    "Click an object to copy its scale",
}
local cancelKey, cancelText
Hints.Register(function()
    local pick = tonumber(EPSILON_EDIT_MODE_TARGETPICK) or 0
    local clear = tonumber(EPSILON_EDIT_MODE_TARGETPICKCLEAR)
    if pick <= 0 then return end
    local title = pick == 2 and "Click an object to copy its alignment"
        or PICK_TITLES[tonumber(EPSILON_EDIT_MODE_MODE) or 1] or PICK_TITLES[1]
    local key = E.DockState and E.DockState.Key("targetAlign") or ""
    if key ~= cancelKey then
        cancelKey = key
        cancelText = key ~= "" and ("Esc or " .. key .. " cancels") or "Esc cancels"
    end
    return title, cancelText, clear
end)

-- Over a window the pointer cannot pick, and that window shows its own tooltips. While the
-- camera turns the pointer is hidden.
local function pointerOnWorld()
    if not (E.IsEditMode and E.IsEditMode()) then return false end
    if IsMouselooking and IsMouselooking() then return false end
    if IsMouseButtonDown and IsMouseButtonDown("RightButton") then return false end
    local focus = GetMouseFocus and GetMouseFocus()
    return focus == nil or focus == WorldFrame
end

local function current()
    for _, source in ipairs(Hints.sources) do
        local title, detail, clear = source()
        if title then return title, detail, clear end
    end
end

-- Below and right of the hot spot, beside the cursor picture; left of the pointer at the right
-- edge. The tooltip template keeps the bottom edge on screen.
local function place(clear)
    local scale = tooltip:GetEffectiveScale()
    local parentScale = UIParent:GetEffectiveScale()
    if not (scale and scale > 0 and parentScale and parentScale > 0) then return end
    local x, y = GetCursorPosition()
    local gap = (tonumber(clear) or 0) * UIParent:GetHeight() * parentScale / scale
    x, y = x / scale, y / scale
    local right = UIParent:GetWidth() * parentScale / scale
    tooltip:ClearAllPoints()
    if x + gap + tooltip:GetWidth() > right - 4 then
        tooltip:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", x - gap, y)
    else
        tooltip:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x + gap, y)
    end
end

local function hide()
    shownTitle, shownDetail = nil, nil
    if tooltip and tooltip:IsShown() then tooltip:Hide() end
end

function Hints.Update()
    local title, detail, clear = current()
    if not title or not pointerOnWorld() then hide(); return end
    if not tooltip then
        tooltip = CreateFrame("GameTooltip", "EpsilonEditModeCursorHint", UIParent, "GameTooltipTemplate")
        tooltip:SetFrameStrata("TOOLTIP")
    end
    if title ~= shownTitle or detail ~= shownDetail or not tooltip:IsShown() then
        tooltip:SetOwner(UIParent, "ANCHOR_NONE")
        tooltip:SetText(title, 1, 1, 1)
        if detail then tooltip:AddLine(detail, .82, .82, .82) end
        place(clear)
        tooltip:Show()
        shownTitle, shownDetail = title, detail
    end
    place(clear)
end
Hints.Hide = hide

local driver = (E.DriverFrame or CreateFrame)("Frame")
driver:SetScript("OnUpdate", function()
    Hints.Update()
end)
