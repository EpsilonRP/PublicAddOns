local _, E = ...
-- The Gizmo Dial's panels. A right-click on one of the dial's options opens that option's settings
-- beside the ring, in a panel that stays open while the player clicks, drags and places, in and out
-- of Edit Mode. Several can be open at once. A panel moves by its title and comes back where it was
-- left. It closes with its X, with another right-click on its option, or with Esc while the pointer
-- is over it; anywhere else Esc goes to the player's work.
-- The rows are the bar's and Settings' own (DockSettings.RenderRow, BarMenus.ChoiceRows), so a
-- panel, the bar and Settings always show the same values.
local Panels = {frames={}}
E.WheelPanels = Panels
local COMBAT = "Edit Mode is unavailable in combat."
-- A panel's inset, where its contents start under the title, its least distance from the screen's
-- edge, and from the ring's centre when it opens beside it (UIParent units).
local PAD, TOP, EDGE, BESIDE = 14, 40, 8, 60
local ROW = {barTags=false, help=false, compact=true}

local function number(value)
    value = tonumber(value)
    if value and value == value and math.abs(value) < math.huge then return value end
end
local function editing() return E.IsEditMode ~= nil and E.IsEditMode() and true or false end
local function outside() return not editing() end

-- Contents ---------------------------------------------------------------------------------
-- A panel's contents, top to bottom. A string is a Settings row by its id; {head=text} a heading;
-- {def=row} a row with no id of its own; {fill=fn} a frame across the panel that fn fills, starting
-- at its top, returning its height unless it sets it. when leaves an item out while it returns false.
local function selectedTarget() return E.LiteActions and E.LiteActions.Target() or nil end
local function editButtons(f)
    local Chips, Skin, State = E.BarChips, E.DockSkin, E.DockState
    -- Each is as wide as its word needs in the client's font, which draws about a fifth wider than
    -- the font's own widths. Together they fill the panel.
    local gap, x = 4, PAD
    local buttons = {}
    for i, item in ipairs({
        {"Copy", "copy", function() State.Run("copy") end, "Copy the selection.", 57},
        {"Paste", "paste", function() State.Run("paste") end, "Place what you copied.", 58},
        {"Delete", "delete", function() State.Run("delete") end, "Delete the selection. Undo brings it back.", 65},
        {"Deselect", "x", function() E.GroupEditing.RunLiteSelection("deselect") end, "Clear the selection.", 80},
    }) do
        local width = item[5]
        local button = Chips.Button(f, item[1], x, 0, width, item[3],
            {height=24, glyph=item[2], glyphSize=13, fontSize=10, padding=3})
        button.Glyph:ClearAllPoints(); button.Glyph:SetPoint("LEFT", 4, 0)
        button.Label:ClearAllPoints(); button.Label:SetPoint("LEFT", 19, 0); button.Label:SetPoint("RIGHT", -2, 0)
        -- Edit Mode clears the selection with Esc; the game's Deselect key works only outside it.
        local title = State.KeyedTitle(item[1], item[2])
        if item[2] == "x" then
            title = function() return editing() and item[1] or State.Titled(item[1], State.Key("deselect")) end
        end
        Skin.Tooltip(button, title, item[4])
        buttons[i], x = button, x + width + gap
    end
    function f.Refresh()
        local target = selectedTarget() ~= nil
        Chips.SetEnabled(buttons[1], target)
        Chips.SetEnabled(buttons[2], E.Clipboard ~= nil and E.Clipboard.source ~= nil)
        Chips.SetEnabled(buttons[3], target)
        Chips.SetEnabled(buttons[4], target)
    end
    return 28
end
local function precisionRows(f)
    local row = E.DockConfig.Find("wheelMode")
    return -E.BarMenus.ChoiceRows(f, E.BarUI.choices.precision, row.get,
        function(value) E.DockConfig.Set(row, value) end, {y=0})
end
local STEP = {"moveMode", "moveScale", "moveStep"}
local DEFS = {
    snap={title="Snapping", width=600, fill=function(f) E.LayoutsSnapping.Fill(f) end},
    move={title="Move", width=300, items={STEP[1], STEP[2], STEP[3], {head="GRID"}, "snapType",
        {head="NUDGE KEYS"}, "arrowDirectionSource", "smoothMoveSpeed"}},
    rotate={title="Rotate", width=300, items={"rotationStep", {head="PRECISION"}, {fill=precisionRows},
        "wheelTurn", "wheelScale", {head="MATCHING"}, "targetAlignSnap90"}},
    gizmo={title="Gizmo", width=300, items={
        {def={id="wheelGizmoOutside", kind="toggle", label="Show outside Edit Mode",
            help="Keeps the gizmo and its keys on after Edit Mode closes.",
            get=function() return E.LiteMode.KeepWhenClosed("tools") end,
            set=function(value) E.LiteMode.SetKeepWhenClosed("tools", value) end}},
        {def={id="wheelGizmoSpace", kind="choice", label="Turns with", choices={{1, "Local"}, {0, "World"}},
            help="Local turns the gizmo with the object. World keeps it lined up with the world.",
            get=function() return tonumber(EPSILON_EDIT_MODE_SPACE) or 1 end,
            set=function(value) return E.SetPivotSpace(value) end}},
        {head="PIVOT"}, {fill=function(f) return -E.BarUI.FillPivot(f, 0) end}}},
    placing={title="Placing", width=400, items={
        {row="spawnWithGrabInEditMode", when=editing}, {row="spawnWithGrab", when=outside}, "contact",
        {head="EACH NEW OBJECT"}, {fill=function(f) return -E.BarUI.FillSpawn(f, 0) end}}},
    view={title="Noclip/Vision", width=330, vision=true},
    edit={title="Edit", width=300, items={{fill=editButtons}, {head="HISTORY"},
        -- The list sets its own height. It starts 34 higher than under the History popover's title.
        {fill=function(f) E.HistoryList.Fill(f, 34) end}},
        shown=function(f) E.HistoryList.ShowCurrent(f.list) end},
}
Panels.DEFS = DEFS
function Panels.Title(id) return DEFS[id] and DEFS[id].title or "" end

-- Lays the items out again on every refresh, as the Snapping popover does its rows, and gives the
-- panel the height they take, so it follows a row that appears, goes or grows.
local function fillItems(f, items)
    local Skin, Config = E.DockSkin, E.DockConfig
    local width, placed = f:GetWidth() - 2 * PAD, {}
    for _, item in ipairs(items) do
        local entry = type(item) == "table" and item or {row=item}
        local part = {when=entry.when, x=PAD, before=0, after=0}
        if entry.head then
            part.frame = Skin.Section(f, entry.head, PAD, 0, width)
            part.frame.label:SetFont("Fonts\\FRIZQT__.TTF", 10, "")
            part.frame.label:SetTextColor(.85, .70, .35)
            part.before, part.after = 7, 5
        elseif entry.fill then
            local block = CreateFrame("Frame", nil, f)
            block:SetSize(f:GetWidth(), 1)
            block:SetPoint("TOPLEFT")
            block.widgets, part.frame, part.x = {}, block, 0
            local height = entry.fill(block)
            if height then block:SetHeight(height) end
            f.list = f.list or block.historyRise and block or nil
            f.widgets[#f.widgets + 1] = {Refresh=function()
                if block.Refresh then block.Refresh() end
                Skin.Refresh(block)
            end}
        else
            local d = entry.def or Config.Find(entry.row)
            local _, row = E.DockSettings.RenderRow(f, d, PAD, 0, width, ROW)
            part.frame = row
            if d.visibleWhen and not part.when then part.when = d.visibleWhen end
        end
        placed[#placed + 1] = part
    end
    local function layout()
        local y = -TOP
        for _, part in ipairs(placed) do
            local shown = not part.when or part.when() and true or false
            part.frame:SetShown(shown)
            if shown then
                y = y - part.before
                part.frame:ClearAllPoints()
                part.frame:SetPoint("TOPLEFT", part.x, y)
                y = y - part.frame:GetHeight() - part.after
            end
        end
        f:SetHeight(-y + 10)
    end
    f.widgets[#f.widgets + 1] = {Refresh=layout}
    layout()
end

-- Placement --------------------------------------------------------------------------------
-- Positions are a panel's top-left corner in UIParent units from the bottom left, saved by panel in
-- EpsilonEditModeDB.gizmoDial.panels when one is dragged.
function Panels.Fit(x, y, w, h, width, height)
    x = math.max(EDGE, math.min(width - w - EDGE, x))
    y = math.max(h + EDGE, math.min(height - EDGE, y))
    return x, y
end
-- Where a w x h panel opens: beside the ring's centre, or in a corner, wherever it covers the least
-- of the areas to keep clear ({left, bottom, right, top}). The first place wins a tie.
function Panels.Spot(w, h, hubX, hubY, avoid, width, height)
    local bestX, bestY, least
    for _, place in ipairs({
        {hubX + BESIDE, hubY + h / 2}, {hubX - BESIDE - w, hubY + h / 2},
        {hubX - w / 2, hubY - BESIDE}, {hubX - w / 2, hubY + BESIDE + h},
        {width, 0}, {0, 0}, {width, height}, {0, height},
    }) do
        local x, y = Panels.Fit(place[1], place[2], w, h, width, height)
        local covered = 0
        for _, area in ipairs(avoid) do
            local across = math.min(x + w, area[3]) - math.max(x, area[1])
            local up = math.min(y, area[4]) - math.max(y - h, area[2])
            if across > 0 and up > 0 then covered = covered + across * up end
        end
        if not least or covered < least - .5 then bestX, bestY, least = x, y, covered end
    end
    return bestX, bestY
end
local function saved(create)
    local db = EpsilonEditModeDB
    if type(db) ~= "table" then return nil end
    if create and type(db.gizmoDial) ~= "table" then db.gizmoDial = {} end
    local dial = type(db.gizmoDial) == "table" and db.gizmoDial or nil
    if not dial then return nil end
    if create and type(dial.panels) ~= "table" then dial.panels = {} end
    return type(dial.panels) == "table" and dial.panels or nil
end
local function uiScale(f) return f:GetEffectiveScale() / UIParent:GetEffectiveScale() end
local function place(f, x, y)
    local scale = f:GetScale()
    f:ClearAllPoints()
    f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x / scale, y / scale)
    f.spotX, f.spotY = x, y
end
-- A panel's size and spot on screen, in UIParent units.
local function area(f)
    local scale = uiScale(f)
    local w, h = f:GetWidth() * scale, f:GetHeight() * scale
    return f.spotX or 0, f.spotY or 0, w, h
end
-- The bar's scale, so a panel is the size of its popovers. A new scale keeps the panel's corner.
local function applyScale(f)
    local layout = E.LayoutFrames
    local scale = layout and layout.Scale and number((layout.Scale())) or 1
    if f.wantedScale == scale then return end
    f.wantedScale = scale
    f:SetScale(scale)
    if f.spotX then place(f, f.spotX, f.spotY) end
end
local function openAt(id, f, hubX, hubY)
    local width, height = UIParent:GetWidth(), UIParent:GetHeight()
    local _, _, w, h = area(f)
    local spots = saved(false)
    local spot = spots and spots[id]
    local x, y = type(spot) == "table" and number(spot[1]), type(spot) == "table" and number(spot[2])
    if x and y then return place(f, Panels.Fit(x, y, w, h, width, height)) end
    local avoid = {}
    local row = E.GizmoToolRow
    if row and row.GizmoArea then
        local left, bottom, right, top = row.GizmoArea()
        if left then avoid[1] = {left, bottom, right, top} end
    end
    for other, open in pairs(Panels.frames) do
        if other ~= id and open:IsShown() then
            local ox, oy, ow, oh = area(open)
            avoid[#avoid + 1] = {ox, oy - oh, ox + ow, oy}
        end
    end
    place(f, Panels.Spot(w, h, hubX, hubY, avoid, width, height))
end

-- Frames -----------------------------------------------------------------------------------
-- Keyboard passthrough can only be arranged out of combat; in a fight every key is the game's.
local function setKeyboard(f, combat)
    if combat then f:EnableKeyboard(false)
    else f:EnableKeyboard(true); f:SetPropagateKeyboardInput(true) end
end
local function refresh(f)
    applyScale(f)
    E.DockSkin.Refresh(f)
end
local function setOver(f, over)
    if f.over == over then return end
    f.over = over
    -- While the pointer is over it the panel owns Esc, so the runtime leaves the key alone too.
    if E.SetEscapeCapture then E.SetEscapeCapture(f, over) end
end
local function create(id)
    local def, Skin, Chips = DEFS[id], E.DockSkin, E.BarChips
    -- Under the ring (FULLSCREEN) and the bar's popovers, as Settings is. It sits on UIParent, so it
    -- stays through Edit Mode opening and closing.
    local f = CreateFrame("Frame", "EpsilonEditModeWheelPanel"..id, UIParent)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:SetSize(def.width, 100)
    f.widgets, f.controls = {}, {}
    Chips.Panel(f)
    f.Title = Skin.Text(f, def.title, 13, -13, 14)
    f.Title:SetWordWrap(false)
    f.Grip = Chips.Glyph(f, "grip", 14)
    f.Grip:ClearAllPoints()
    f.Grip:SetPoint("LEFT", f.Title, "RIGHT", 8, 0)
    f.Grip:SetAlpha(.55)
    f.Close = Skin.Close(f, function() Panels.Close(id) end)
    f.Close:SetScale(.8)
    f.Close:ClearAllPoints()
    f.Close:SetPoint("TOPRIGHT", 5, 5)
    local drag = CreateFrame("Button", nil, f)
    f.HeaderDrag = drag
    drag:SetPoint("TOPLEFT", 4, -2)
    drag:SetPoint("TOPRIGHT", -24, -2)
    drag:SetHeight(32)
    drag:SetFrameLevel(f:GetFrameLevel() + 2)
    f.Close:SetFrameLevel(f:GetFrameLevel() + 4)
    drag:RegisterForDrag("LeftButton")
    local function stop()
        if not f.moving then return end
        f.moving = nil
        f:StopMovingOrSizing()
        f:SetUserPlaced(false)
        local scale, left, top = uiScale(f), f:GetLeft(), f:GetTop()
        if not (left and top) then return end
        place(f, left * scale, top * scale)
        local spots = saved(true)
        if spots then spots[id] = {f.spotX, f.spotY} end
    end
    drag:SetScript("OnDragStart", function()
        if InCombatLockdown() then return end
        f.moving = true
        f:StartMoving()
    end)
    drag:SetScript("OnDragStop", stop)
    drag:SetScript("OnEnter", function() f.Grip:SetAlpha(1) end)
    drag:SetScript("OnLeave", function() f.Grip:SetAlpha(.55) end)
    if def.fill then def.fill(f)
    else fillItems(f, def.vision and E.BarUI.visionRows or def.items) end

    f:SetScript("OnKeyDown", function(self, key)
        local close = key == "ESCAPE" and self:IsMouseOver()
        if not InCombatLockdown() then self:SetPropagateKeyboardInput(not close) end
        -- Esc closes the steps menu first, then the panel.
        if close and not E.LayoutsSnapping.CloseWords() then Panels.Close(id) end
    end)
    f:SetScript("OnKeyUp", function(self)
        if not InCombatLockdown() then self:SetPropagateKeyboardInput(true) end
    end)
    f:SetScript("OnUpdate", function(self, elapsed)
        setOver(self, self:IsMouseOver() and true or false)
        self.elapsed = (self.elapsed or 0) + elapsed
        if self.elapsed < .1 then return end
        self.elapsed = 0
        refresh(self)
    end)
    f:SetScript("OnHide", function(self)
        stop()
        setOver(self, false)
        -- An open ring lights the options whose panels are open.
        if E.GizmoDial and E.GizmoDial.level then E.GizmoDial.Refresh() end
    end)
    f:RegisterEvent("PLAYER_REGEN_DISABLED")
    f:RegisterEvent("PLAYER_REGEN_ENABLED")
    f:SetScript("OnEvent", function(self, event)
        if self:IsShown() then setKeyboard(self, event == "PLAYER_REGEN_DISABLED") end
    end)
    f:Hide()
    Panels.frames[id] = f
    return f
end

function Panels.IsOpen(id)
    local f = Panels.frames[id]
    return f ~= nil and f:IsShown()
end
function Panels.Close(id)
    local f = Panels.frames[id]
    if not (f and f:IsShown()) then return false end
    f:Hide()
    return true
end
function Panels.CloseAll()
    for id in pairs(Panels.frames) do Panels.Close(id) end
end
-- Opens a panel beside the ring's centre (UIParent units), or closes it while it is open. Built the
-- first time it opens.
function Panels.Toggle(id, hubX, hubY)
    if not (DEFS[id] and E.db) then return false end
    if Panels.Close(id) then return true end
    if InCombatLockdown() then
        if E.Feedback then E.Feedback.Info(COMBAT) end
        return false
    end
    -- The panel takes over from the bar's popover of the same settings.
    local menus = E.BarMenus
    if menus and menus.current and menus.current.wheelPanel == id then menus.Close() end
    local f = Panels.frames[id] or create(id)
    refresh(f)
    openAt(id, f, number(hubX) or UIParent:GetWidth() / 2, number(hubY) or UIParent:GetHeight() / 2)
    setKeyboard(f, false)
    f:Show()
    f:Raise()
    refresh(f)
    if DEFS[id].shown then DEFS[id].shown(f) end
    return true
end

-- View is only on the dial in Edit Mode, and outside it noclip follows Settings' Keep switches.
if E.RegisterEditModeCallback then E.RegisterEditModeCallback(nil, function() Panels.Close("view") end) end
