local _, E = ...
-- The gizmo tool row: Move, Rotate and Scale buttons under the gizmo of the selected object,
-- outside Edit Mode and, when the setting asks, in it. The runtime draws the row itself, in the
-- same pass and from the same frame as the gizmo (EpsilonEditMode_GizmoToolRow,
-- GizmoToolRowPolicy.h), so it never trails the gizmo: a set distance under the current tool's
-- handles (over them near the screen's bottom edge), holding still while the pointer is on it when
-- the tool changes and then easing to its new place, and fading until the pointer comes near.
-- With "Keep the same height for every tool" on it sits that distance under the farthest any of
-- the three tools is drawn instead, so switching tools never moves it.
-- This file tells the runtime what to show, every frame, and keeps invisible buttons over the
-- drawn ones for clicks and tooltips; they may trail it by a frame, and the runtime counts the
-- drawn row as interface in Edit Mode, so a click there never reaches the world behind it. Without
-- the runtime, which registers EpsilonEditMode_GizmoToolRow, nothing shows.
-- In Edit Mode the row keeps clear of the bar docked to the screen's top or bottom. The buttons
-- show no key text: a tool's key is in its tooltip's title, and on the bar.
-- Settings > Gizmo and snapping > Tool buttons: shown outside Edit Mode (on), shown in Edit Mode
-- (on), fading (on), the distance from the gizmo, and one height for every tool (off).
local Row = {}
E.GizmoToolRow = Row
local TOOLS = {"move", "rotate", "scale"}
local TIPS = {
    move={"Move", "Drag the arrows to move the selected object."},
    rotate={"Rotate", "Drag the ring to turn the selected object."},
    scale={"Scale", "Drag a corner to resize the selected object."},
}
local COMBAT = "Edit Mode is unavailable in combat."

-- Sizes in the row's own units, as the runtime draws it: the bar's tool group, a 110x38 tray
-- holding three 34 px tool buttons 2 apart and 2 in from its edge.
local BUTTON, INSET, GAP = 34, 2, 2
local WIDTH, HEIGHT = 3 * BUTTON + 2 * GAP + 2 * INSET, BUTTON + 2 * INSET
-- The distance between the gizmo and the row, in UI units (GizmoToolRow::Distance*).
local DISTANCE_MIN, DISTANCE_MAX, DISTANCE_DEFAULT = 0, 40, 4
Row.WIDTH, Row.HEIGHT = WIDTH, HEIGHT
Row.DISTANCE_MIN, Row.DISTANCE_MAX, Row.DISTANCE_DEFAULT = DISTANCE_MIN, DISTANCE_MAX, DISTANCE_DEFAULT

local function number(value)
    value = tonumber(value)
    if value and value == value and math.abs(value) < math.huge then return value end
end

-- Saved settings ---------------------------------------------------------------------------
-- EpsilonEditModeDB.gizmoToolRow = {hideOutside=true, hideInside=true, noFade=true, distance=n,
-- steady=true}, each kept only while it differs from the default; the table is made only when a
-- setting changes.
local function preferences(create)
    local db = EpsilonEditModeDB
    if type(db) ~= "table" then return end
    local saved = db.gizmoToolRow
    if type(saved) ~= "table" then
        if not create then return end
        saved = {}
        db.gizmoToolRow = saved
    end
    return saved
end
function Row.ShowsOutside()
    local saved = preferences(false)
    return not (saved and saved.hideOutside == true)
end
function Row.ShowsInside()
    local saved = preferences(false)
    return not (saved and saved.hideInside == true)
end
function Row.Fades()
    local saved = preferences(false)
    return not (saved and saved.noFade == true)
end
-- Whole UI units from DISTANCE_MIN to DISTANCE_MAX.
function Row.ClampDistance(value)
    value = number(value)
    if not value then return nil end
    return math.max(DISTANCE_MIN, math.min(DISTANCE_MAX, math.floor(value + .5)))
end
function Row.Distance()
    local saved = preferences(false)
    return saved and Row.ClampDistance(saved.distance) or DISTANCE_DEFAULT
end
local function save(key, value, apply)
    local saved = preferences(true)
    if not saved then return false end
    saved[key] = value
    if apply then Row.Apply() end
    return true
end
function Row.SetShowsOutside(on) return save("hideOutside", (not on) or nil, true) end
function Row.SetShowsInside(on) return save("hideInside", (not on) or nil, true) end
function Row.SetFades(on) return save("noFade", (not on) or nil) end
function Row.SetDistance(value)
    value = Row.ClampDistance(value)
    if not value then return false end
    return save("distance", value ~= DISTANCE_DEFAULT and value or nil)
end
-- "Keep the same height for every tool" (off): the row sits the distance under the farthest any of
-- the three tools is drawn, so it stays put when the tool changes. Off, it follows the current
-- tool's shape. The runtime reads it as the request's ninth argument.
function Row.SteadyHeight()
    local saved = preferences(false)
    return saved ~= nil and saved.steady == true
end
function Row.SetSteadyHeight(on) return save("steady", on and true or nil) end
-- Either switch on: the per-frame driver runs.
function Row.Enabled() return Row.ShowsOutside() or Row.ShowsInside() end

-- When it shows ----------------------------------------------------------------------------
-- In Edit Mode with "Show in Edit Mode" on, outside it with "Show outside Edit Mode" on, and
-- never while the Gizmo Dial's ring is open.
function Row.Wanted()
    if E.IsEditMode and E.IsEditMode() then
        if not Row.ShowsInside() then return false end
    elseif not Row.ShowsOutside() then
        return false
    end
    local dial = E.GizmoDial
    return not (dial and dial.level)
end
-- The row's scale: the bar's, so the buttons are the bar's size.
function Row.Scale()
    local layout = E.LayoutFrames
    local scale = layout and layout.Scale and number((layout.Scale()))
    if not scale then scale = number(E.db and E.db.liteWindowScale) or 1 end
    return math.max(.5, math.min(2, scale))
end
-- In Edit Mode, how far the bar docked to the screen's top or bottom (and the edge hints beside
-- it) move that edge in, in UIParent units: the row flips over the gizmo near the bar as it does
-- near the screen's bottom edge, and keeps clear of it. A floating bar is a window like any other:
-- over the row it takes the click. Outside Edit Mode, 0 and 0.
function Row.Edges(edit)
    local layout = E.LayoutFrames
    if not (edit and layout and layout.Insets and layout.Active and layout.Active()) then return 0, 0 end
    local ok, top, bottom = pcall(layout.Insets)
    if not ok then return 0, 0 end
    local scale = Row.Scale()
    return math.max(0, (number(top) or 0) * scale), math.max(0, (number(bottom) or 0) * scale)
end
-- What the runtime is told: shown and fading (1 or 0), the bar's scale, UIParent's effective
-- scale, the screen's height in scale-1 units, the distance, the docked bar's top and bottom
-- edges, and one height for every tool (1 or 0).
function Row.Request(shown, edit)
    local uiScale = UIParent:GetEffectiveScale()
    local top, bottom = Row.Edges(shown and edit)
    return shown and 1 or 0, Row.Fades() and 1 or 0, Row.Scale(), uiScale, UIParent:GetHeight() * uiScale,
        Row.Distance(), top, bottom, Row.SteadyHeight() and 1 or 0
end
-- Tells the runtime, and returns where it last drew the row: its top-left corner in UIParent units
-- from the bottom left, and whether it sits over the gizmo. nil while it is not drawn, and without
-- the runtime.
function Row.Drawn(shown, edit)
    local tell = _G.EpsilonEditMode_GizmoToolRow
    if type(tell) ~= "function" then return nil end
    local drawn, left, top, _, _, above, width, height = tell(Row.Request(shown, edit))
    if not drawn then return nil end
    left, top, width, height = number(left), number(top), number(width), number(height)
    if not (left and top and width and height) or width <= 0 or height <= 0 then return nil end
    return left * UIParent:GetWidth() / width, (height - top) * UIParent:GetHeight() / height, number(above) == 1
end

-- No key text ------------------------------------------------------------------------------
-- The runtime can draw each tool's key over its button (EpsilonEditMode_GizmoToolRowKeys: for
-- each of the three a text, whether at the small size and whether with the shift glyph), and
-- keeps what it was last passed across a /reload. The row shows none, so the runtime is passed
-- empty texts once in a session, and never a key. Not when the row is built: that is at login, and
-- the runtime registers its functions on its first pump after login or a /reload. Row.Update
-- clears them on the first frame the row is wanted and the function is there, before it asks for
-- the row, so text from before a /reload is never drawn. Runtimes before the key text have no
-- such function, and are never called.
local keysCleared
local function clearKeys()
    local tell = _G.EpsilonEditMode_GizmoToolRowKeys
    if type(tell) ~= "function" then return end
    keysCleared = true
    tell("", 0, 0, "", 0, 0, "", 0, 0)
end

-- Switching tools ---------------------------------------------------------------------------
-- The Gizmo Dial's own setter, which refuses in combat and says why.
function Row.Select(tool)
    local dial = E.GizmoDial
    if dial and dial.SetTool then return dial.SetTool(tool) end
    if InCombatLockdown() then
        if E.Feedback then E.Feedback.Info(COMBAT) end
        return false
    end
    local runtime = E.LayoutsRuntime
    return runtime ~= nil and runtime.SetTool(tool) ~= false
end

-- Tooltips ---------------------------------------------------------------------------------
-- One per button, under the row (over it when the row is over the gizmo). The title names the
-- tool's key as the Gizmo Dial does, "Move (Shift-1)", while it has one: Edit Mode's own key in
-- Edit Mode, the game's Key Bindings command outside it.
function Row.TipText(tool)
    local dial = E.GizmoDial
    local tip = dial and dial.TIPS and dial.TIPS[tool] or TIPS[tool]
    local title = tip[1]
    if dial and dial.TipTitle then title = dial.TipTitle(tool, title) end
    return title, tip[2]
end
local function showTip(button)
    if Row.dragging or not button:IsVisible() then return end
    local title, body = Row.TipText(button.tool)
    GameTooltip:SetOwner(button, "ANCHOR_NONE")
    GameTooltip:ClearAllPoints()
    if Row.above then GameTooltip:SetPoint("BOTTOM", button, "TOP", 0, 6 + INSET)
    else GameTooltip:SetPoint("TOP", button, "BOTTOM", 0, -(6 + INSET)) end
    GameTooltip:SetText(title, 1, 1, 1)
    GameTooltip:AddLine(body, .82, .82, .82, true)
    GameTooltip:Show()
end
local function hideTip(button)
    if GameTooltip:IsOwned(button) then GameTooltip:Hide() end
end

-- Every frame ------------------------------------------------------------------------------
local function setDragging(row, dragging)
    if Row.dragging == dragging then return end
    Row.dragging = dragging
    -- A drag that passes over the row stays the gizmo's.
    for _, button in ipairs(row.buttons) do
        button:EnableMouse(not dragging)
        if dragging then hideTip(button) end
    end
end
local function hide(row)
    if row:IsShown() then
        for _, button in ipairs(row.buttons) do hideTip(button) end
        row:Hide()
    end
    Row.point = nil
end
function Row.Update()
    local row = Row.frame
    if not row then return end
    local wanted = Row.Wanted()
    if not wanted and not Row.asked then return hide(row) end
    -- Once more after it stops being wanted, so the runtime stops drawing it straight away.
    Row.asked = wanted or nil
    local edit = E.IsEditMode ~= nil and E.IsEditMode() and true or false
    if not keysCleared then clearKeys() end
    local x, y, above = Row.Drawn(wanted, edit)
    if not (wanted and x) then return hide(row) end
    local scale = Row.Scale()
    -- The row goes while the Gizmo Dial is open, so its last place stays for Row.GizmoArea.
    Row.lastX, Row.lastY, Row.lastAbove, Row.lastAt = x + WIDTH * scale / 2, y, above, GetTime()
    if Row.scale ~= scale then
        Row.scale = scale
        row:SetScale(scale)
        Row.point = nil
    end
    x, y = x / scale, y / scale
    local point = Row.point
    if not point or point[1] ~= x or point[2] ~= y then
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
        Row.point = {x, y}
    end
    setDragging(row, (number(_G.EPSILON_EDIT_MODE_GIZMODRAG) or 0) ~= 0)
    if Row.above ~= above then
        Row.above = above
        for _, button in ipairs(row.buttons) do
            if GameTooltip:IsOwned(button) then showTip(button) end
        end
    end
    if not row:IsShown() then row:Show() end
end
-- About where the gizmo is on screen: left, bottom, right and top in UIParent units, from where the
-- row was last drawn beside it. nil when that was more than a few seconds ago.
local AREA, AREA_AGE = 130, 10
function Row.GizmoArea()
    if not Row.lastAt or GetTime() - Row.lastAt > AREA_AGE then return nil end
    local x, y = Row.lastX, Row.lastY
    if Row.lastAbove then return x - AREA, y - 2 * AREA, x + AREA, y end
    return x - AREA, y - HEIGHT * Row.Scale(), x + AREA, y + 2 * AREA
end
-- Starts or stops the per-frame driver as the settings say.
function Row.Apply()
    local driver = Row.driver
    if not driver then return end
    local on = Row.Enabled()
    if driver:IsShown() ~= on then driver:SetShown(on) end
    if not on and Row.frame then hide(Row.frame) end
end

-- Frames -----------------------------------------------------------------------------------
function Row.Build()
    if Row.frame then return end
    -- The runtime draws under the game's interface, as it draws the gizmo, so the buttons sit
    -- under every other window too: anything drawn over the row takes the click.
    local row = CreateFrame("Frame", "EpsilonEditModeGizmoToolRow", UIParent)
    row:SetSize(WIDTH, HEIGHT)
    row:SetFrameStrata("BACKGROUND")
    row:Hide()
    row.buttons = {}
    for i, tool in ipairs(TOOLS) do
        local button = CreateFrame("Button", nil, row)
        button:SetSize(BUTTON, BUTTON)
        button:SetPoint("TOPLEFT", INSET + (i - 1) * (BUTTON + GAP), -INSET)
        button.tool = tool
        button:RegisterForClicks("LeftButtonUp")
        -- The dial's setter refreshes the bar and the dial itself; it says why in combat.
        button:SetScript("OnClick", function(self) Row.Select(self.tool) end)
        button:SetScript("OnEnter", showTip)
        button:SetScript("OnLeave", hideTip)
        button:SetScript("OnHide", hideTip)
        -- A shown tooltip is drawn again after a key is rebound (DockSkin.RefreshTooltip).
        button.layoutsTooltipRefresh = showTip
        row.buttons[i] = button
    end
    Row.frame = row
    local driver = CreateFrame("Frame", nil, UIParent)
    driver:SetScript("OnUpdate", function() Row.Update() end)
    -- Hidden with the interface (Alt-Z) or switched off: the runtime stops drawing the row now,
    -- rather than when it notices the requests stopped.
    driver:SetScript("OnHide", function() Row.asked = nil; Row.Drawn(false) end)
    Row.driver = driver
    -- After a /reload the runtime still holds the last request; it lapses on its own, but start
    -- clean. The key text it holds is cleared in Row.Update, once its functions are there.
    Row.Drawn(false)
    Row.Apply()
end

local whenAwake = E.WhenAwake or E.RegisterLoginCallback
if whenAwake then whenAwake(Row.Build) end
