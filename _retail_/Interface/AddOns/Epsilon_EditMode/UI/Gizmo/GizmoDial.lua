local _, E = ...
-- The Edit Mode button and the Gizmo Dial, shown in and out of Edit Mode.
-- The button is the housing button (the house and pencil): any click enters or leaves Edit
-- Mode. The Gizmo Dial is a ring of tools and settings, opened like a pie menu: holding its key
-- (Tab by default) opens the ring around the pointer, pointing picks the option in that direction,
-- and letting go uses it and closes the ring. A right-click on an option with an arrow closes the
-- ring and opens that option's panel (WheelPanels.lua), which stays open while the player works.
-- It reads and writes Edit Mode's existing settings through their existing setters, and
-- never changes a saved value at load.
local Dial = {}
E.GizmoDial = Dial
local P = "EPSILON_EDIT_MODE_"
local FRIZ, NARROW = "Fonts\\FRIZQT__.TTF", "Fonts\\ARIALN.TTF"
local CIRCLE = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMask"
local TOOLS = {"move", "rotate", "scale"}
local TOOL_NAME = {move="Move", rotate="Rotate", scale="Scale"}
local COMBAT = "Edit Mode is unavailable in combat."

-- Steps ------------------------------------------------------------------------------------
-- Move steps are yards (Static) or a share of the selection's size (Dynamic). Snap has no scale
-- step of its own: Scale's stops are the Precision presets' steps (Precise 0.01, Standard 0.1).
local STOPS = {yd={.25, .5, 1, 2, 5}, size={.25, .5, 1}, rotate={5, 15, 45, 90}, scale={.01, .1}}
local SCALE_PRECISION = {"precise", "standard"}
local EPS = 1e-6
Dial.STOPS = STOPS
local function number(value)
    value = tonumber(value)
    if value and value == value and math.abs(value) < math.huge then return value end
end
-- The same step formatting as the Snapping popover.
function Dial.Format(value)
    value = number(value)
    if not value then return "" end
    return (("%.4f"):format(value):gsub("0+$", ""):gsub("%.$", ""))
end
-- The value's place on a scale: whole numbers at the stops, fractions between them.
function Dial.Place(stops, value)
    local n = #stops
    value = number(value)
    if not value or n == 0 or value <= stops[1] then return 0 end
    if value >= stops[n] then return n - 1 end
    for k = 1, n - 1 do
        local low, high = stops[k], stops[k + 1]
        if value <= high then return (k - 1) + (value - low) / (high - low) end
    end
    return n - 1
end
-- Degrees clockwise from straight up: -100 at the first stop, +100 at the last.
function Dial.Angle(place, n)
    if n <= 1 then return 0 end
    return -100 + 200 * place / (n - 1)
end
-- One wheel notch: up to the smallest stop above the value, down to the largest below it.
function Dial.WheelValue(stops, value, direction)
    value = number(value) or stops[1]
    if direction > 0 then
        for i = 1, #stops do if stops[i] > value + EPS then return stops[i] end end
    else
        for i = #stops, 1, -1 do if stops[i] < value - EPS then return stops[i] end end
    end
end
function Dial.Lit(stop, value)
    value = number(value)
    return value ~= nil and math.abs(value - stop) <= EPS
end

-- Settings ---------------------------------------------------------------------------------
local function snapPreferences()
    local db = E.db or EpsilonEditModeDB
    return type(db) == "table" and type(db.liteSnap) == "table" and db.liteSnap or {}
end
local function dialPreferences(create)
    local db = EpsilonEditModeDB
    if type(db) ~= "table" then return end
    if create and type(db.gizmoDial) ~= "table" then db.gizmoDial = {} end
    return type(db.gizmoDial) == "table" and db.gizmoDial or nil
end
-- Precision's scale step, which snapped scaling uses (LiteControls publishes it as SNAPSCALE).
local function scaleStep()
    local controls = E.LiteControls
    local step = controls and controls.GetScaleStep and number(controls.GetScaleStep())
    return step or number(_G[P.."SNAPSCALE"]) or .1
end
local function noclipOn()
    local noclip = E.LiteNoclip
    return noclip ~= nil and (noclip.CameraEnabled() or noclip.MovementEnabled()) or false
end
-- Reads only: the snapping record is not migrated or normalized here.
function Dial.Read()
    local s = snapPreferences()
    local raw = OPLastSelectedObjectData
    local selected = type(raw) == "table" and raw[1] ~= nil
    local name
    if selected then
        name = E.ObjectRecords.Name(raw)
        if type(name) ~= "string" or not name:find("%S") then name = "GameObject "..tostring(raw[2] or raw[1]) end
        name = name:gsub("|", "||"):gsub("%c", " ")
    end
    local steps = type(s.step) == "table" and s.step or {}
    local x, y, z = number(steps[1]), number(steps[2]), number(steps[3])
    local dynamic = s.stepMode == "dynamic"
    local mode = E.LiteMode
    local keep = mode and mode.KeepWhenClosed
    local settings = E.DockSettings and E.DockSettings.frame
    local edit = E.IsEditMode and E.IsEditMode() or false
    local open = E.CatalogueOpen ~= nil and E.CatalogueOpen()
    return {
        selected=selected, name=name, edit=edit,
        tool=TOOLS[tonumber(_G[P.."MODE"]) or 1] or "move", snap=s.enabled == true, dynamic=dynamic,
        moveStep=x or 1, mixed=not dynamic and x ~= nil and (x ~= y or y ~= z),
        moveScale=number(s.stepScale) or 1, rotate=number(s.rotationStep) or 15,
        scale=scaleStep(), space=(tonumber(_G[P.."SPACE"]) or 1) == 1 and 1 or 0,
        gizmo=keep and keep("tools") or false,
        -- Grab New Spawns is two switches: each side of Edit Mode shows and sets its own.
        grab=E.db ~= nil and (edit and E.db.spawnWithGrabInEditMode ~= false
            or not edit and E.db.spawnWithGrab == true),
        settings=settings ~= nil and settings:IsVisible() or false,
        picking=E.SelectPick ~= nil and E.SelectPick.Armed(),
        catalogue=open or false, noclip=noclipOn(),
        undo=E.History ~= nil and E.History.CanUndo ~= nil and E.History:CanUndo() or false,
    }
end
function Dial.StepKey(tool, st)
    if tool == "move" then return st.dynamic and "size" or "yd" end
    return tool
end
function Dial.StepValue(key, st)
    if key == "yd" then return st.moveStep end
    if key == "size" then return st.moveScale end
    if key == "rotate" then return st.rotate end
    return st.scale
end
function Dial.StepText(tool, st)
    local key = Dial.StepKey(tool, st)
    if key == "yd" then return st.mixed and "Mixed" or Dial.Format(st.moveStep).." yd" end
    if key == "size" then return Dial.Format(st.moveScale).."× size" end
    if key == "rotate" then return Dial.Format(st.rotate).."°" end
    return Dial.Format(st.scale)
end

local function refreshOthers()
    local settings = E.DockSettings
    if settings and settings.frame and settings.frame:IsShown() and settings.Refresh then settings.Refresh() end
    if E.BarUI and E.BarUI.Refresh then E.BarUI.Refresh() end
end
-- The setters refuse in combat; show the real values afterwards either way.
local function write(fn)
    if InCombatLockdown() then
        if E.Feedback then E.Feedback.Info(COMBAT) end
        Dial.Refresh()
        return false
    end
    local result = fn()
    refreshOthers()
    Dial.Refresh()
    return result
end
local function configure(id, value)
    local config = E.DockConfig
    local row = config and config.Find(id)
    return row ~= nil and config.Set(row, value)
end
local function snapOn()
    if not snapPreferences().enabled and E.LayoutsSnapping then E.LayoutsSnapping.SetEnabled(true) end
end
-- A Scale stop picks the Precision preset with that step, as the R key switches it.
local function setScaleStep(value)
    local controls = E.LiteControls
    if not (controls and controls.SetWheelMode) then return false end
    for i, stop in ipairs(STOPS.scale) do
        if Dial.Lit(stop, value) then return controls.SetWheelMode(SCALE_PRECISION[i]) ~= false end
    end
    return false
end
-- The wheel's step: one value on every axis, as Edit Mode's own Step field and the bar's Snap chip
-- set it.
function Dial.SetStep(tool, value)
    return write(function()
        local key = Dial.StepKey(tool, Dial.Read())
        local okay
        if key == "yd" then okay = E.LayoutsSnapping.SetAllSteps(value)
        elseif key == "size" then okay = E.LayoutsSnapping.SetScale(value)
        elseif key == "rotate" then okay = configure("rotationStep", value)
        else okay = setScaleStep(value) end
        if okay then snapOn() end
        return okay
    end)
end
function Dial.Wheel(tool, direction)
    local st = Dial.Read()
    local key = Dial.StepKey(tool, st)
    local value = Dial.WheelValue(STOPS[key], Dial.StepValue(key, st), direction)
    if value then return Dial.SetStep(tool, value) end
    return write(function() snapOn(); return true end)
end
function Dial.SetTool(tool)
    return write(function() return E.LayoutsRuntime.SetTool(tool) ~= false end)
end
function Dial.Act(id)
    if id == "settings" then return Dial.ToggleSettings() end
    -- Select waits for the next object clicked in the world; the ring closes for it.
    if id == "select" then
        local pick = E.SelectPick
        local result = pick ~= nil and pick.Toggle()
        if pick and pick.Armed() then Dial.Close() end
        Dial.Refresh()
        return result
    end
    return write(function()
        local st, mode = Dial.Read(), E.LiteMode
        if id == "gizmo" then
            -- Edit Mode always shows the gizmo, so there the option switches Local and World.
            if st.edit then E.SetPivotSpace(st.space == 1 and 0 or 1)
            else mode.SetKeepWhenClosed("tools", not st.gizmo) end
        elseif TOOL_NAME[id] then
            if E.LayoutsRuntime.SetTool(id) == false then return false end
            -- Outside Edit Mode a tool needs the gizmo. In it, the outside choice stays as it is.
            if not st.edit and not st.gizmo then mode.SetKeepWhenClosed("tools", true) end
        elseif id == "snap" then return E.LayoutsSnapping.SetEnabled(not st.snap)
        elseif id == "catalogue" then
            if st.edit then return E.ToggleCatalogue() end
            return E.SetCatalogueOutside(not st.catalogue)
        elseif id == "undo" then return st.undo and E.DockState.Run("undo") ~= false
        elseif id == "view" then return E.BarUI ~= nil and E.BarUI.ToggleNoclip()
        elseif id == "grab" then
            if st.edit then E.SpawnWithGrab.SetEnabledInEditMode(not st.grab)
            else E.SpawnWithGrab.SetEnabled(not st.grab) end
        end
        return true
    end)
end
-- Edit Mode's Settings window, in or out of Edit Mode (the gear button's call).
function Dial.ToggleSettings()
    E.ToggleOptions()
    -- Settings draws under the ring (DIALOG below FULLSCREEN), so the ring makes way for it.
    local settings = E.DockSettings and E.DockSettings.frame
    if settings and settings:IsShown() then Dial.Close() end
    Dial.Refresh()
    return true
end
function Dial.ToggleEditMode()
    Dial.Close()
    Dial.DismissTip()
    -- Like the Toggle Edit Mode key, the dial never queues a change for after combat.
    if InCombatLockdown() then
        if E.Feedback then E.Feedback.Info(COMBAT) end
    else E.SetMenuOpen(not E.IsMenuOpen()) end
    Dial.Refresh()
end

-- Drawing ----------------------------------------------------------------------------------
local RIM = {.541, .439, .282}
local GOLD, ARROW = {1, .82, 0}, {.839, .698, .384}
local FACE = {{.204, .188, .165}, {.059, .051, .039}}
local WARM = {{.365, .267, .09}, {.106, .075, .031}}
local NAME_COLOR, VALUE_COLOR, ON_COLOR = {.902, .863, .776}, {.788, .745, .643}, {1, .847, .447}
local HOVER_VALUE = {1, .902, .627}
-- The sockets' centres, the captions, the disc's edge, and how far from the hub the ring takes
-- clicks: past the captions, so a right-click on one opens its panel.
local R, RC, DISC, REACH = 124, 168, 152, 236
-- The crumb's and the socket tooltip's near edges, from the hub, and the room the tooltip needs
-- past its edge (a title and two wrapped lines).
local CRUMB, TOOLTIP, TOOLTIP_ROOM = 208, 274, 76
local VERT_UL, VERT_LL = UPPER_LEFT_VERTEX or 1, LOWER_LEFT_VERTEX or 2
local VERT_UR, VERT_LR = UPPER_RIGHT_VERTEX or 3, LOWER_RIGHT_VERTEX or 4

local function Disc(parent, layer, sublevel, size, r, g, b, a)
    local texture = parent:CreateTexture(nil, layer, nil, sublevel)
    texture:SetTexture(CIRCLE)
    texture:SetSize(size, size)
    texture:SetPoint("CENTER")
    texture:SetVertexColor(r, g, b, a or 1)
    return texture
end
-- A radial gradient is approximated by a vertical one, lighter at the top.
local function Shade(texture, colors)
    local top, edge = colors[1], colors[2]
    texture:SetGradientAlpha("VERTICAL", edge[1], edge[2], edge[3], 1, top[1], top[2], top[3], 1)
end
local function polar(radius, degrees)
    local a = math.rad(degrees)
    return radius * math.sin(a), radius * math.cos(a)
end
-- A 2x2 texture on the owner's centre, its corners moved to four points (y up).
local function Quad(texture, owner, ulx, uly, llx, lly, urx, ury, lrx, lry)
    texture:ClearAllPoints()
    texture:SetSize(2, 2)
    texture:SetPoint("CENTER", owner, "CENTER")
    texture:SetVertexOffset(VERT_UL, ulx + 1, uly - 1)
    texture:SetVertexOffset(VERT_LL, llx + 1, lly + 1)
    texture:SetVertexOffset(VERT_UR, urx - 1, ury - 1)
    texture:SetVertexOffset(VERT_LR, lrx - 1, lry + 1)
end
-- A band between two radii and two angles (degrees clockwise from straight up).
local function Segment(texture, owner, inner, outer, from, to)
    local ox0, oy0 = polar(outer, from)
    local ox1, oy1 = polar(outer, to)
    local ix0, iy0 = polar(inner, from)
    local ix1, iy1 = polar(inner, to)
    Quad(texture, owner, ox0, oy0, ix0, iy0, ox1, oy1, ix1, iy1)
end
local function Arc(owner, layer, sublevel, inner, outer, from, to, step, color)
    local list = {}
    local a = from
    while a < to - EPS do
        local texture = owner:CreateTexture(nil, layer, nil, sublevel)
        texture:SetColorTexture(1, 1, 1, 1)
        texture:SetVertexColor(color[1], color[2], color[3], color[4] or 1)
        Segment(texture, owner, inner, outer, a, math.min(to, a + step))
        list[#list + 1] = texture
        a = a + step
    end
    return list
end
-- A triangle whose tip points away from the owner's centre, at an angle (degrees clockwise from
-- straight up): its base is half degrees to each side at one radius, its tip at the other.
local function Pointer(owner, sublevel, angle, base, tip, half, color)
    local texture = owner:CreateTexture(nil, "ARTWORK", nil, sublevel)
    texture:SetColorTexture(1, 1, 1, 1)
    texture:SetVertexColor(color[1], color[2], color[3])
    local tx, ty = polar(tip, angle)
    local ax, ay = polar(base, angle - half)
    local bx, by = polar(base, angle + half)
    Quad(texture, owner, tx, ty, ax, ay, tx, ty, bx, by)
    return texture
end
local setUIFont = E.UIFont and E.UIFont.Set or function(label, path, size, flags) label:SetFont(path, size, flags) end
local function Font(parent, path, size, color, layer)
    local text = parent:CreateFontString(nil, layer or "OVERLAY")
    setUIFont(text, path, size, "")
    text:SetShadowColor(0, 0, 0, 1)
    text:SetShadowOffset(1, -1)
    text:SetTextColor(color[1], color[2], color[3])
    return text
end
local function Glyph(texture, name)
    local art = E.LayoutsArt
    if art and art.members["glyph-"..name] then art.Set(texture, "glyph-"..name) end
end
-- A round socket: rim, face, a glyph, and a glow for hover.
local function Socket(parent, size, glyphSize)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(size, size)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:EnableMouseWheel(true)
    b.size, b.glyphSize = size, glyphSize
    b.Glow = Disc(b, "BACKGROUND", -2, size + 10, GOLD[1], GOLD[2], GOLD[3], .3)
    b.Glow:Hide()
    b.Rim = Disc(b, "BACKGROUND", 0, size, RIM[1], RIM[2], RIM[3])
    b.Face = Disc(b, "BORDER", 0, size - 3, 1, 1, 1)
    b.Glyph = b:CreateTexture(nil, "ARTWORK")
    b.Glyph:SetSize(glyphSize, glyphSize)
    b.Glyph:SetPoint("CENTER")
    return b
end
-- states: on (gold face), hover (grown, gold rim and glow).
local function PaintSocket(b, on, hover, grow)
    Shade(b.Face, on and WARM or FACE)
    local rim = (on or hover) and GOLD or RIM
    b.Rim:SetVertexColor(rim[1], rim[2], rim[3])
    b.Glow:SetShown(on or hover)
    local scale = hover and grow or 1
    if b:GetScale() ~= scale then
        b:SetScale(scale)
        b:ClearAllPoints()
        b:SetPoint("CENTER", b:GetParent(), "CENTER", b.x / scale, b.y / scale)
    end
    local size = b.glyphSize * (hover and 1.15 / grow or 1)
    b.Glyph:SetSize(size, size)
end
local function Place(b, x, y)
    b.x, b.y = x, y
    b:ClearAllPoints()
    b:SetPoint("CENTER", b:GetParent(), "CENTER", x / b:GetScale(), y / b:GetScale())
end
local function Caption(parent)
    local c = CreateFrame("Frame", nil, parent)
    c:SetSize(1, 1)
    c.Name = Font(c, FRIZ, 12.5, NAME_COLOR)
    c.Value = Font(c, NARROW, 12.5, VALUE_COLOR)
    return c
end
-- The caption sits just outside its socket, on the side away from the dial.
local function PlaceCaption(c, owner, screenDegrees, name, value)
    c.Name:SetText(name)
    local hasValue = value ~= nil and value ~= ""
    c.Value:SetText(hasValue and value or "")
    c.Value:SetShown(hasValue)
    local nameHeight = math.ceil(c.Name:GetStringHeight() or 13)
    local w = math.max(c.Name:GetStringWidth() or 0, hasValue and c.Value:GetStringWidth() or 0)
    local h = nameHeight + (hasValue and math.ceil(c.Value:GetStringHeight() or 13) + 1 or 0)
    w = math.ceil(w) + 2
    c:SetSize(w, h)
    local a = math.rad(screenDegrees)
    local cs, sn = math.cos(a), math.sin(a)
    c.cx, c.cy, c.w, c.h = RC * cs + .5 * cs * w, -RC * sn - .5 * sn * h, w, h
    c:ClearAllPoints()
    c:SetPoint("CENTER", owner, "CENTER", c.cx, c.cy)
    local justify = cs > .15 and "LEFT" or cs < -.15 and "RIGHT" or "CENTER"
    local point = justify == "LEFT" and "TOPLEFT" or justify == "RIGHT" and "TOPRIGHT" or "TOP"
    c.Name:ClearAllPoints(); c.Name:SetPoint(point); c.Name:SetJustifyH(justify)
    c.Value:ClearAllPoints(); c.Value:SetPoint(point, 0, -(nameHeight + 1)); c.Value:SetJustifyH(justify)
end
local function ColorCaption(c, hover, on)
    local name = hover and GOLD or NAME_COLOR
    local value = hover and HOVER_VALUE or on and ON_COLOR or VALUE_COLOR
    c.Name:SetTextColor(name[1], name[2], name[3])
    c.Value:SetTextColor(value[1], value[2], value[3])
end

-- The ring's ten options, 36 degrees apart and clockwise from Move (screen degrees, 0 = right), with
-- Rotate straight up. Only one place differs in Edit Mode: View there, Select outside it.
local MAIN_SPAN, MAIN_START = 36, 234
local OUTSIDE = {"move", "rotate", "scale", "snap", "settings", "catalogue", "undo", "grab", "select", "gizmo"}
local INSIDE = {"move", "rotate", "scale", "snap", "settings", "catalogue", "undo", "grab", "view", "gizmo"}
Dial.OUTSIDE, Dial.INSIDE = OUTSIDE, INSIDE
-- The panel a right-click opens (WheelPanels.lua). Scale, Settings, Catalogue and Select have none:
-- Rotate's panel holds Precision, which sets Scale's step too.
local PANEL = {move="move", rotate="rotate", snap="snap", undo="edit", grab="placing", view="view", gizmo="gizmo"}
Dial.PANEL = PANEL
local TIPS = {
    gizmo={"Gizmo", "Show the gizmo on the object you selected with a command."},
    move={"Move", "Drag the arrows to move the selected object."},
    rotate={"Rotate", "Drag the ring to turn the selected object."},
    scale={"Scale", "Drag a corner to resize the selected object."},
    snap={"Snap", "Moves, turns and sizes in steps. Scroll over the ring to change the step."},
    grab={"Grab New Spawns", "A new spawn outside Edit Mode follows the pointer until you click to place it."},
    settings={"Settings", "Open every Edit Mode setting."},
    catalogue={"Catalogue", "Show the Catalogue outside Edit Mode."},
    undo={"Undo", "Take back your last edit."},
    view={"View", "Let the camera and your character pass through walls."},
    select={"Select", "Selects the next object you click, as .gob select does."},
}
-- In Edit Mode these options do something else.
local EDIT_TIPS = {
    gizmo={"Gizmo", "Local turns the gizmo with the object. World keeps it lined up with the world."},
    grab={"Grab New Spawns", "A new spawn in Edit Mode follows the pointer until you click to place it."},
    catalogue={"Catalogue", "Open or close the Catalogue."},
}
Dial.TIPS, Dial.EDIT_TIPS = TIPS, EDIT_TIPS
-- glyph, on, caption name, caption value, dimmed
local function Look(id, st)
    local onOff = function(value) return value and "On" or "Off" end
    if TOOL_NAME[id] then return id, st.tool == id, TOOL_NAME[id], st.snap and Dial.StepText(id, st) or "" end
    if id == "snap" then return "snap", st.snap, "Snap", onOff(st.snap) end
    if id == "grab" then return "grab", st.grab, "Grab New Spawns", onOff(st.grab) end
    if id == "settings" then return "settings", st.settings, "Settings", "" end
    if id == "catalogue" then return "catalogue", st.catalogue, "Catalogue", onOff(st.catalogue) end
    if id == "undo" then return "undo", false, "Undo", "", not st.undo end
    if id == "view" then return "view", st.noclip, "View", st.noclip and "Noclip on" or "Noclip off" end
    if id == "select" then return "select", st.picking, "Select", st.picking and "Click an object" or "" end
    -- The bar's orientation glyphs (LayoutsArt glyph-orient-local and glyph-orient-world).
    if st.edit then
        return st.space == 1 and "orient-local" or "orient-world", false, "Gizmo", st.space == 1 and "Local" or "World"
    end
    return st.gizmo and "view" or "eyeoff", st.gizmo, "Gizmo", onOff(st.gizmo)
end
Dial.Look = Look

local function tooltipScale(owner) return owner:GetEffectiveScale() / GameTooltip:GetEffectiveScale() end
local function ShowRingTooltip(title, body)
    local hub = Dial.anchor
    GameTooltip:SetOwner(Dial.ring, "ANCHOR_NONE")
    GameTooltip:ClearAllPoints()
    if Dial.flip then GameTooltip:SetPoint("TOP", hub, "CENTER", 0, -TOOLTIP * tooltipScale(hub))
    else GameTooltip:SetPoint("BOTTOM", hub, "CENTER", 0, TOOLTIP * tooltipScale(hub)) end
    GameTooltip:SetText(title, nil, nil, nil, nil, true)
    GameTooltip:AddLine(body, 1, 1, 1, true)
    GameTooltip:Show()
end
-- An Edit Mode key as the player has it bound; "" while it is unbound.
local function boundKey(id)
    if type(E.GetBinding) ~= "function" or type(E.FormatBindingKey) ~= "function" then return "" end
    local key = E.GetBinding(id)
    if type(key) ~= "string" or key == "" then return "" end
    return E.FormatBindingKey(key)
end
-- The key that enters and leaves Edit Mode, and the key held for the Gizmo Dial.
local function toggleKey() return boundKey("enterEditMode") end
local function dialKey() return boundKey("gizmoDial") end
local function editing() return E.IsEditMode and E.IsEditMode() or false end
-- The key that does a control's action where the dial is now: Edit Mode's own key while Edit
-- Mode is open, the game's Key Bindings command outside it (DockState.Key). "" while unbound.
local function actionKey(id)
    local state = E.DockState
    if state and state.Key then return state.Key(id) or "" end
    return editing() and boundKey(id == "snap" and "snapToggle" or id) or ""
end
-- The binding each control's tooltip title names in parentheses, as the bar's do.
local TIP_KEYS = {move="move", rotate="rotate", scale="scale", snap="snap", catalogue="catalogue", select="selectPick",
    undo="undo"}
function Dial.TipTitle(id, title)
    -- The key for Local and World does what Gizmo does only in Edit Mode.
    local action = TIP_KEYS[id] or id == "gizmo" and editing() and "pivot"
    local key = action and actionKey(action) or ""
    return key ~= "" and (title.." ("..key..")") or title
end
-- The Edit Mode button's tooltip: its title names the key that enters and leaves Edit Mode, as
-- bound, the text says how to move and hide the button, and a line names the key held for the
-- Gizmo Dial while it has one.
local BUTTON_TIP = "Hold Shift and drag to move this button. Can be hidden by left-clicking the Edit Mode"
    .." button in the Epsilon Addon tray."
function Dial.ButtonTip()
    local st = Dial.state or Dial.Read()
    local key, held = toggleKey(), dialKey()
    local lines = {st.edit and ("Edit Mode is on. "..BUTTON_TIP) or BUTTON_TIP}
    if held ~= "" then lines[2] = "Hold "..held.." for the Gizmo Dial." end
    return key ~= "" and ("Edit Mode ("..key..")") or "Edit Mode", lines
end
local function ShowDialTooltip()
    local dial = Dial.frame
    GameTooltip:SetOwner(dial, "ANCHOR_NONE")
    GameTooltip:ClearAllPoints()
    if (dial:GetLeft() or 400) < 330 then GameTooltip:SetPoint("LEFT", dial, "RIGHT", 10 * tooltipScale(dial), 0)
    else GameTooltip:SetPoint("RIGHT", dial, "LEFT", -10 * tooltipScale(dial), 0) end
    local title, lines = Dial.ButtonTip()
    GameTooltip:SetText(title, nil, nil, nil, nil, true)
    GameTooltip:AddLine(lines[1], 1, 1, 1, true)
    if lines[2] then GameTooltip:AddLine(lines[2], GOLD[1], GOLD[2], GOLD[3], true) end
    GameTooltip:Show()
end
local function HideTooltip(owner) if GameTooltip:GetOwner() == owner then GameTooltip:Hide() end end

-- Ring -------------------------------------------------------------------------------------
local function overRing()
    local ring = Dial.ring
    local cx, cy = ring:GetCenter()
    if not cx then return false end
    local scale = ring:GetEffectiveScale()
    local x, y = GetCursorPosition()
    local dx, dy = x / scale - cx, y / scale - cy
    return math.abs(dx) <= REACH and math.abs(dy) <= REACH
end
local function windowScale()
    local value = number(E.db and E.db.liteWindowScale) or 1
    return math.max(.5, math.min(2, value))
end
-- The ring scales from 0.88 to 1 and fades in over 0.16 s, around the dial's centre.
local function Animate()
    local ring = Dial.ring
    local start = GetTime()
    ring:SetAlpha(0)
    ring:SetScale(Dial.scale * .88)
    ring:SetScript("OnUpdate", function(self)
        local k = math.min(1, (GetTime() - start) / .16)
        self:SetAlpha(k)
        self:SetScale(Dial.scale * (.88 + .12 * k))
        if k >= 1 then self:SetScript("OnUpdate", nil) end
    end)
end
local function Wedge(screenDegrees, span)
    local center = screenDegrees + 90
    local from = center - span / 2
    for i, texture in ipairs(Dial.wedge) do
        Segment(texture, Dial.ring, DISC * .24, DISC, from + (i - 1) * span / 4, from + i * span / 4)
        texture:Show()
    end
end
local function HideWedge() for _, texture in ipairs(Dial.wedge) do texture:Hide() end end

-- The panel of the option pointed at, for the crumb: "Snapping panel", or "Close the Snapping
-- panel" while it is open. nil for an option without one.
local function panelHint(id)
    local panels, panel = E.WheelPanels, id and PANEL[id]
    if not (panels and panel) then return nil end
    local title = panels.Title(panel)
    return panels.IsOpen(panel) and ("Close the "..title.." panel") or (title.." panel")
end
local function RefreshCrumb(st)
    local crumb = Dial.crumb
    crumb.Title:SetText(st.name or "Nothing selected")
    if st.edit then crumb.Sub:SetText(st.selected and "Scroll to change the step" or "Click an object to select it.")
    else crumb.Sub:SetText(st.selected and "Selected by command" or "Pick one with Select or .gob select.") end
    -- The hint's row keeps its room while nothing with a panel is pointed at.
    local hint = panelHint(Dial.hover)
    crumb.Hint:SetText(hint or "")
    crumb.HintRow:SetShown(hint ~= nil)
    crumb.HintRow:SetWidth(13 + 5 + math.ceil(crumb.Hint:GetStringWidth() or 0))
    crumb.HintRow:ClearAllPoints()
    crumb.Sub:ClearAllPoints()
    crumb.Title:ClearAllPoints()
    if Dial.flip then
        -- Below the ring the same rows read top to bottom.
        crumb.Title:SetPoint("TOP", Dial.ring, "CENTER", 0, -CRUMB)
        crumb.Sub:SetPoint("TOP", crumb.Title, "BOTTOM", 0, -3)
        crumb.HintRow:SetPoint("TOP", crumb.Sub, "BOTTOM", 0, -3)
    else
        crumb.HintRow:SetPoint("BOTTOM", Dial.ring, "CENTER", 0, CRUMB)
        crumb.Sub:SetPoint("BOTTOM", crumb.HintRow, "TOP", 0, 3)
        crumb.Title:SetPoint("BOTTOM", crumb.Sub, "TOP", 0, 3)
    end
end

local function RefreshRing(st)
    local shown = Dial.Options()
    for _, item in pairs(Dial.main) do item.wanted = false end
    for _, id in ipairs(shown) do Dial.main[id].wanted = true end
    local panels = E.WheelPanels
    for id, item in pairs(Dial.main) do
        item.socket:SetShown(item.wanted)
        item.caption:SetShown(item.wanted)
        local hover, open = Dial.hover == id, item.wanted and PANEL[id] ~= nil and panels ~= nil and panels.IsOpen(PANEL[id])
        for _, texture in ipairs(item.arrow) do texture:SetShown(item.wanted) end
        for _, texture in ipairs(item.arc) do texture:SetShown(open) end
        if item.wanted then
            local glyph, on, name, value, dim = Look(id, st)
            Glyph(item.socket.Glyph, glyph)
            local tint = on and GOLD or {1, 1, 1}
            item.socket.Glyph:SetVertexColor(tint[1], tint[2], tint[3])
            PaintSocket(item.socket, on, hover, 1.2)
            item.socket:SetAlpha(dim and .45 or 1)
            PlaceCaption(item.caption, Dial.ring, item.degrees, name, value)
            ColorCaption(item.caption, hover, on)
            local fill, color = item.arrow[2], (hover or open) and GOLD or ARROW
            if fill then fill:SetVertexColor(color[1], color[2], color[3]) end
        end
    end
    RefreshCrumb(st)
end

local function HoverTip(id, st)
    local tip = st.edit and EDIT_TIPS[id] or TIPS[id]
    if tip then ShowRingTooltip(Dial.TipTitle(id, tip[1]), tip[2]) end
end
-- The options the ring shows now.
function Dial.Options() return editing() and INSIDE or OUTSIDE end
-- Hovered control in the ring: wedge, tooltip, crumb.
function Dial.Hover(id)
    Dial.hover = id
    HideWedge()
    if id and Dial.main[id] then Wedge(Dial.main[id].degrees, MAIN_SPAN) end
    local st = Dial.Read()
    Dial.state = st
    if Dial.level then RefreshRing(st) end
    if not id then HideTooltip(Dial.ring); return end
    HoverTip(id, st)
end

-- Pointing ---------------------------------------------------------------------------------
-- As in a pie menu, the pointer's direction from the hub picks an option, wherever the pointer is.
-- Nothing is picked inside the hub.
local DEAD_ZONE = 36
local atan2 = math.atan2 or math.atan
-- Degrees clockwise from the right, for an offset with y up.
local function screenDegrees(x, y) return math.deg(atan2(-y, x)) % 360 end
local function apart(a, b)
    local d = math.abs(a - b) % 360
    return d > 180 and 360 - d or d
end
-- The option in the direction of an offset from the hub (ring units, y up), or nil. Runs every
-- frame while the ring is open, so it walks the options without building anything.
function Dial.PointAt(dx, dy)
    if not Dial.level or not Dial.main or dx * dx + dy * dy < DEAD_ZONE * DEAD_ZONE then return nil end
    local angle, best, nearest = screenDegrees(dx, dy), nil, MAIN_SPAN / 2 + EPS
    for _, id in ipairs(Dial.Options()) do
        local d = apart(angle, Dial.main[id].degrees)
        if d <= nearest then best, nearest = id, d end
    end
    return best
end
-- Highlights what the pointer points at now; runs every frame while the ring is open.
function Dial.Point()
    local ring = Dial.ring
    if not Dial.level or not ring then return end
    local cx, cy = ring:GetCenter()
    if not cx then return end
    local scale = ring:GetEffectiveScale()
    local x, y = GetCursorPosition()
    local id = Dial.PointAt(x / scale - cx, y / scale - cy)
    if id == Dial.hover then return end
    -- A control clicked during the hold is used again only after pointing somewhere else.
    if id ~= Dial.used then Dial.used = nil end
    Dial.Hover(id)
end

-- Hold to open ------------------------------------------------------------------------------
-- The Gizmo Dial key's press opens the ring around the pointer; its release uses what the pointer
-- points at and closes the ring. Released inside the hub, or after Esc, a click outside or a panel
-- closed the ring, it does nothing else.
function Dial.Press()
    if (Dial.held and Dial.level) or not Dial.frame or InCombatLockdown() or not Dial.Available() then return end
    Dial.DismissTip()
    Dial.Close()
    Dial.Open()
    Dial.held, Dial.used = Dial.level ~= nil or nil, nil
end
function Dial.Release()
    if not Dial.held then return end
    Dial.held = nil
    if not Dial.level then return end
    Dial.Point()
    local id = Dial.hover
    if id and id ~= Dial.used then Dial.Act(id) end
    Dial.Close()
end

-- Placement --------------------------------------------------------------------------------
-- The saved point, or the default centred near the top of the screen. Opening the ring never saves.
-- Offsets saved with ui=true are in UIParent units, so a UI scale change leaves the dial where it
-- was; older saves are in the dial's own units. A point with an unknown anchor name is dropped.
local ANCHOR_POINTS = {TOPLEFT=true, TOP=true, TOPRIGHT=true, LEFT=true, CENTER=true, RIGHT=true,
    BOTTOMLEFT=true, BOTTOM=true, BOTTOMRIGHT=true}
function Dial.ApplySavedPoint(dial)
    dial = dial or Dial.frame
    if not dial then return end
    local saved = dialPreferences(false)
    local p = saved and saved.point
    dial:ClearAllPoints()
    if type(p) == "table" and ANCHOR_POINTS[p[1]] and ANCHOR_POINTS[p[2]] and number(p[3]) and number(p[4]) then
        local scale = p.ui and (dial:GetScale() or 1) or 1
        dial:SetPoint(p[1], UIParent, p[2], p[3] / scale, p[4] / scale)
    else
        if p ~= nil then saved.point = nil end
        dial:SetPoint("TOP", UIParent, "TOP", 0, -80)
    end
end
-- Where the hub goes on a width x height screen so the ring fits: ext holds how far the disc and
-- captions reach left, right, up and down from the hub, and above how far the crumb and tooltip
-- reach on their side. The hub moves as little as it can; the crumb and tooltip go below the
-- ring (flip) when that needs less movement than keeping them above.
function Dial.Fit(cx, cy, width, height, ext, above)
    local function between(low, high, value)
        if low > high then return (low + high) / 2 end
        return math.max(low, math.min(high, value))
    end
    local x = between(ext.left, width - ext.right, cx)
    local keep = between(ext.down, height - math.max(ext.up, above), cy)
    local flipped = between(math.max(ext.down, above), height - ext.up, cy)
    if math.abs(flipped - cy) + .5 < math.abs(keep - cy) then return x, flipped, true end
    return x, keep, false
end
-- Put the hub where the ring opened, moved inward as needed so everything stays on screen.
function Dial.FitRing()
    local hub = Dial.anchor
    if not hub or not Dial.level or not Dial.home then return end
    local ext = {left=DISC, right=DISC, up=DISC, down=DISC}
    local function include(c)
        if not (c:IsShown() and c.cx) then return end
        ext.left = math.max(ext.left, c.w / 2 - c.cx)
        ext.right = math.max(ext.right, c.cx + c.w / 2)
        ext.up = math.max(ext.up, c.cy + c.h / 2)
        ext.down = math.max(ext.down, c.h / 2 - c.cy)
    end
    for _, item in pairs(Dial.main) do include(item.caption) end
    -- The opening point is in UIParent units; the hub's offsets are in its own.
    local ratio = UIParent:GetEffectiveScale() / hub:GetEffectiveScale()
    local width, height = UIParent:GetWidth() * ratio, UIParent:GetHeight() * ratio
    local x, y, flip = Dial.Fit(Dial.home[1] * ratio, Dial.home[2] * ratio, width, height, ext, TOOLTIP + TOOLTIP_ROOM)
    Dial.flip = flip
    hub:ClearAllPoints()
    hub:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x, y)
    if Dial.state then RefreshCrumb(Dial.state) end
end
-- The one-time tip sits left of the dial, or right of it when there is no room on the left.
function Dial.PlaceTip()
    local tip, dial = Dial.tip, Dial.frame
    if not tip or not dial then return end
    tip:ClearAllPoints()
    local left = dial:GetLeft()
    if left and left - 10 - tip:GetWidth() < 0 then tip:SetPoint("LEFT", dial, "RIGHT", 10, 0)
    else tip:SetPoint("RIGHT", dial, "LEFT", -10, 0) end
end

-- Open and close ----------------------------------------------------------------------------
-- The ring is built on first use, not at login: Open builds it before anything else, and every
-- other ring user runs from its controls or while it is open.
local EnsureRing
-- Keyboard passthrough can only be arranged out of combat; in combat Esc is left to the game.
local function RingKeyboard(combat)
    local ring = Dial.ring
    if combat then ring:EnableKeyboard(false)
    else ring:EnableKeyboard(true); ring:SetPropagateKeyboardInput(true) end
end
-- The ring opens around the pointer.
function Dial.Open()
    EnsureRing()
    if not Dial.frame then return end
    if not Dial.level then
        local scale = UIParent:GetEffectiveScale()
        local x, y = GetCursorPosition()
        Dial.home = {x / scale, y / scale}
    end
    Dial.level = "ring"
    Dial.hover = nil
    HideWedge()
    local ring = Dial.ring
    HideTooltip(Dial.frame)
    ring:Show()
    RingKeyboard(InCombatLockdown())
    ring:RegisterEvent("GLOBAL_MOUSE_DOWN")
    Animate()
    Dial.Refresh()
    Dial.FitRing()
end
function Dial.Close()
    Dial.held = nil
    if not Dial.frame or not Dial.level then return end
    Dial.level, Dial.hover, Dial.used = nil, nil, nil
    HideTooltip(Dial.ring)
    Dial.ring:UnregisterEvent("GLOBAL_MOUSE_DOWN")
    Dial.ring:SetScript("OnUpdate", nil)
    Dial.ring:Hide()
    Dial.flip, Dial.home = false, nil
    Dial.Refresh()
end
function Dial.Escape()
    if Dial.level then Dial.Close() end
end
-- A right-click on an option that has a panel closes the ring, then opens the panel beside where
-- the ring was, or closes it while it is open. An option without one leaves the ring as it is.
function Dial.OpenPanel(id)
    local panels, panel, hub = E.WheelPanels, id and PANEL[id], Dial.anchor
    if not (panels and panel and Dial.level) then return false end
    local x, y = hub:GetCenter()
    local ratio = hub:GetEffectiveScale() / UIParent:GetEffectiveScale()
    Dial.Close()
    return panels.Toggle(panel, (x or 0) * ratio, (y or 0) * ratio)
end

-- First-time tip ---------------------------------------------------------------------------
function Dial.DismissTip()
    local tip = Dial.tip
    if not tip or not tip:IsShown() then return end
    tip:Hide()
    Dial.pulse.Animation:Stop()
    Dial.pulse:Hide()
    local preferences = dialPreferences(true)
    if preferences then preferences.holdTipSeen = true end
end

-- Shown or hidden ---------------------------------------------------------------------------
-- Edit Mode's tray button and Settings > Windows and buttons > Show the Edit Mode button show or hide the
-- house button and its tip (one saved setting, kept under its old name; shown by default), in and
-- out of Edit Mode. The Gizmo Dial's key works either way.
function Dial.IsHidden()
    local preferences = dialPreferences(false)
    return preferences ~= nil and preferences.hidden == true
end
-- The button and the dial are also away, without changing that setting, where this character
-- can't build.
function Dial.CanBuildHere()
    local permission = E.BuildPermission
    return not permission or (E.IsEditMode and E.IsEditMode()) or permission.CanBuildHere() == true
end
-- Under DirectX 12 Edit Mode can't start: the button and the dial are away and the key is free,
-- and the tray and the Enter Edit Mode key offer the switch to DirectX 11 instead.
local function directX12() return E.RunsDirectX12 ~= nil and E.RunsDirectX12() or false end
function Dial.Available() return not directX12() and Dial.CanBuildHere() end
local function ShowTipIfUnseen()
    local preferences = dialPreferences(false)
    if preferences and preferences.holdTipSeen then return end
    Dial.LayoutTip()
    Dial.tip:Show()
    Dial.pulse:Show()
    Dial.pulse.Animation:Play()
end
-- Shows or hides the button as the setting and the build rights here say.
function Dial.ApplyShown()
    local dial = Dial.frame
    if not dial then return end
    if not Dial.Available() then
        Dial.Close()
        if E.WheelPanels then E.WheelPanels.CloseAll() end
    end
    local shown = not Dial.IsHidden() and Dial.Available()
    if not shown then
        if not dial:IsShown() then return end
        HideTooltip(dial)
        Dial.tip:Hide()
        Dial.pulse.Animation:Stop()
        Dial.pulse:Hide()
        dial:Hide()
    elseif not dial:IsShown() then
        dial:Show()
        ShowTipIfUnseen()
        Dial.Refresh()
    end
end
function Dial.SetHidden(hidden)
    hidden = hidden and true or false
    local preferences = dialPreferences(true)
    if not preferences then return false end
    preferences.hidden = hidden or nil
    -- An open Settings window shows the same setting; keep its switch in step with the tray.
    if E.DockSettings and E.DockSettings.Refresh then E.DockSettings.Refresh() end
    if not Dial.frame then return true end
    Dial.ApplyShown()
    if not hidden and directX12() and E.Feedback then
        E.Feedback.Info("The Edit Mode button needs DirectX 11.")
    elseif not hidden and not Dial.CanBuildHere() and E.Feedback then
        E.Feedback.Info("The Edit Mode button shows in phases where you can build.")
    end
    return true
end

-- Refresh ----------------------------------------------------------------------------------
-- The ring's hub: the tool its steps are for, a notch at the step's place on the scale, and the
-- step on a plate below.
local function RefreshHub(st, tool)
    local hub = Dial.hub
    Glyph(hub.Glyph, tool)
    hub.Glyph:SetVertexColor(GOLD[1], GOLD[2], GOLD[3])
    hub.Notch:SetShown(st.snap)
    if st.snap then
        local key = Dial.StepKey(tool, st)
        local stops = STOPS[key]
        local angle = Dial.Angle(Dial.Place(stops, Dial.StepValue(key, st)), #stops)
        local ox, oy = polar(27, angle)
        local tx, ty = polar(20, angle)
        local px, py = 4 * math.cos(math.rad(angle)), -4 * math.sin(math.rad(angle))
        Quad(hub.Notch, hub, ox - px, oy - py, tx, ty, ox + px, oy + py, tx, ty)
    end
    local plate = hub.Plate
    plate.Text:SetText(st.snap and Dial.StepText(tool, st) or "Snap Off")
    plate:SetWidth(math.ceil(plate.Text:GetStringWidth() or 0) + 14)
end
-- The Edit Mode button's look: pressed while a mouse button is held over it, lit while Edit Mode
-- is open (pressed wins while held), idle otherwise, with the lit cell added at half strength while
-- the pointer is over it.
local function PaintButton(dial)
    local cell = dial.press and dial.hovered and "pressed" or editing() and "active" or "inactive"
    if dial.cell ~= cell then
        dial.cell = cell
        E.SetEditModeButtonTexture(dial.Art, cell)
    end
    dial.Highlight:SetShown(dial.hovered == true)
end
function Dial.Refresh()
    local dial = Dial.frame
    if not dial then return end
    local st = Dial.Read()
    Dial.state = st
    local scale = windowScale()
    if Dial.scale ~= scale then
        Dial.scale = scale
        dial:SetScale(scale)
        -- A saved spot is in UIParent units: place it again for the new scale.
        if not dial.moving then Dial.ApplySavedPoint(dial) end
        Dial.tip:SetScale(scale)
        if Dial.anchor then Dial.anchor:SetScale(scale) end
        if Dial.ring and not Dial.ring:GetScript("OnUpdate") then Dial.ring:SetScale(scale) end
        Dial.PlaceTip()
        Dial.FitRing()
    end
    PaintButton(dial)
    local level = Dial.level
    if level then RefreshHub(st, st.tool); RefreshRing(st) end
    if GameTooltip:GetOwner() == dial then ShowDialTooltip() end
    if Dial.tip:IsShown() then Dial.LayoutTip() end
    -- A ring control's tooltip follows a changed key or state while it is shown.
    if level and Dial.hover and GameTooltip:GetOwner() == Dial.ring then HoverTip(Dial.hover, st) end
    Dial.RefreshKey()
end

-- Change watch -----------------------------------------------------------------------------
-- The addon has no selection callback; its driver polls the native selection every frame.
-- Ride that poll and refresh only when something the dial shows has changed.
local last = {}
local function differ(i, value)
    if last[i] ~= value then last[i] = value; return true end
    return false
end
function Dial.Watch()
    if not Dial.frame then return end
    local db = EpsilonEditModeDB
    if type(db) ~= "table" then return end
    local s = type(db.liteSnap) == "table" and db.liteSnap or nil
    local step = s and type(s.step) == "table" and s.step or nil
    local keep = type(db.liteKeepWhenClosed) == "table" and db.liteKeepWhenClosed or nil
    local raw = OPLastSelectedObjectData
    local settings = E.DockSettings and E.DockSettings.frame
    local changed = differ(1, raw)
    changed = differ(2, type(raw) == "table" and raw[1] or nil) or changed
    changed = differ(3, type(raw) == "table" and raw[3] or nil) or changed
    changed = differ(4, E.IsEditMode()) or changed
    changed = differ(5, _G[P.."MODE"]) or changed
    changed = differ(6, s and s.enabled) or changed
    changed = differ(7, s and s.stepMode) or changed
    changed = differ(8, s and s.stepScale) or changed
    changed = differ(9, step and step[1]) or changed
    changed = differ(10, step and step[2]) or changed
    changed = differ(11, step and step[3]) or changed
    changed = differ(12, s and s.rotationStep) or changed
    changed = differ(13, _G[P.."SNAPSCALE"]) or changed
    changed = differ(14, _G[P.."SPACE"]) or changed
    changed = differ(15, db.spawnWithGrabInEditMode) or changed
    changed = differ(17, keep and keep.tools) or changed
    changed = differ(19, db.spawnWithGrab) or changed
    changed = differ(20, settings ~= nil and settings:IsVisible()) or changed
    changed = differ(21, db.liteWindowScale) or changed
    changed = differ(22, db.catalogueOutsideEditMode) or changed
    changed = differ(23, E.CatalogueOpen ~= nil and E.CatalogueOpen()) or changed
    changed = differ(24, E.bindingGeneration) or changed
    changed = differ(25, noclipOn()) or changed
    -- Only the open ring shows whether there is an edit to undo.
    changed = differ(26, Dial.level ~= nil and E.History ~= nil and E.History.CanUndo ~= nil
        and E.History:CanUndo()) or changed
    if differ(27, Dial.Available()) then Dial.ApplyShown(); changed = true end
    if changed then Dial.Refresh() end
end

-- The key ----------------------------------------------------------------------------------
-- The Gizmo Dial key is one of Edit Mode's keys ("gizmoDial", Tab by default), pressed and
-- released on one binding button. In Edit Mode, Edit Mode's own key owner binds it with its other
-- keys; closed, this secure owner does, only where the character can build. Both let go of it in
-- combat, so the key does its usual job in a fight. Select's key ("selectPick", SelectPick.lua) is
-- bound the same way.
local KEY_BUTTON = "EpsilonEditModeBindGizmoDial"
local keyOwner, keyBound
local function EnsureKey()
    if keyOwner or type(CreateFrame) ~= "function" then return end
    local proxy = CreateFrame("Button", KEY_BUTTON, UIParent)
    proxy:RegisterForClicks("AnyDown", "AnyUp")
    local function handler(_, _, down)
        if down == false then Dial.Release() else Dial.Press() end
    end
    if E.SetProtectedBindingHandler then E.SetProtectedBindingHandler(proxy, handler)
    else proxy:SetScript("OnClick", handler) end
    keyOwner = CreateFrame("Frame", "EpsilonEditModeGizmoDialKeys", UIParent, "SecureHandlerStateTemplate")
    keyOwner:SetAttribute("_onstate-combat", [[ if newstate == "1" then self:ClearBindings() end ]])
    if RegisterStateDriver then RegisterStateDriver(keyOwner, "combat", "[combat] 1; 0") end
    -- The state driver has let go of the key by the time PLAYER_REGEN_DISABLED arrives, so a hold
    -- in progress ends there; the key is bound again once the fight is over.
    local events = CreateFrame("Frame")
    events:RegisterEvent("PLAYER_REGEN_DISABLED")
    events:RegisterEvent("PLAYER_REGEN_ENABLED")
    events:SetScript("OnEvent", function(_, event)
        keyBound = nil
        if event == "PLAYER_REGEN_DISABLED" then
            if Dial.held then Dial.Close() end
        else Dial.RefreshKey() end
    end)
end
-- Binds the Gizmo Dial key and Select's key while Edit Mode is closed, where the character can
-- build under DirectX 11 (Dial.Available()). Changes only when a key, Edit Mode or the build
-- rights here change, and never in combat.
function Dial.RefreshKey()
    if not keyOwner or InCombatLockdown() then return end
    local key, pickKey = "", ""
    if Dial.frame and not editing() and Dial.Available() and type(E.GetBinding) == "function" then
        key = E.GetBinding("gizmoDial") or ""
        pickKey = E.SelectPick and _G[E.SelectPick.KEY_BUTTON] and E.GetBinding("selectPick") or ""
        if pickKey == key then pickKey = "" end
    end
    local bound = key.."|"..pickKey
    if bound == keyBound then return end
    ClearOverrideBindings(keyOwner)
    if key ~= "" then SetOverrideBindingClick(keyOwner, true, key, KEY_BUTTON) end
    if pickKey ~= "" then SetOverrideBindingClick(keyOwner, true, pickKey, E.SelectPick.KEY_BUTTON) end
    keyBound = bound
end

-- Build ------------------------------------------------------------------------------------
-- The button, the ring and the tip draw above Edit Mode's windows (HIGH and DIALOG) and the game's
-- panels, and below popups, menus and tooltips (FULLSCREEN_DIALOG and TOOLTIP).
local STRATA = "FULLSCREEN"
-- The button's frame keeps the 52 px the saved spots and the tip's placement were made for. The
-- housing button's art fills it; its idle circle reaches 22.3 px from the centre at that size
-- (visibleRadiusAt52px in media/edit-mode-button/provenance.json), so the tip's 54 px pulse shows
-- as a halo about 4.7 px wide just outside it.
local BUTTON_SIZE, PULSE_SIZE = 52, 54
-- A round face: glow, black edge, rim and face, as the ring's hub draws it.
local function Face(frame)
    frame:SetSize(52, 52)
    frame.Glow = Disc(frame, "BACKGROUND", -7, 60, GOLD[1], GOLD[2], GOLD[3], .35)
    Disc(frame, "BACKGROUND", -6, 52, 0, 0, 0)
    frame.Rim = Disc(frame, "BACKGROUND", -5, 46, RIM[1], RIM[2], RIM[3])
    frame.Face = Disc(frame, "BORDER", 0, 43, 1, 1, 1)
end
local function BuildDial()
    local dial = CreateFrame("Button", "EpsilonEditModeGizmoDial", UIParent)
    dial:SetSize(BUTTON_SIZE, BUTTON_SIZE)
    dial:SetFrameStrata(STRATA)
    dial:EnableMouse(true)
    dial:RegisterForDrag("LeftButton")
    dial:SetMovable(true)
    dial:SetClampedToScreen(true)
    -- The housing button's art alone, with its own ring and face (PaintButton picks the cell).
    dial.Art = dial:CreateTexture(nil, "ARTWORK")
    dial.Art:SetAllPoints(dial)
    dial.Highlight = dial:CreateTexture(nil, "HIGHLIGHT")
    dial.Highlight:SetAllPoints(dial)
    E.SetEditModeButtonTexture(dial.Highlight, "active")
    dial.Highlight:SetBlendMode("ADD")
    dial.Highlight:SetAlpha(.5)
    dial.Highlight:Hide()

    -- The one-time tip's gold halo pulses from 0 to .9 and back over 1.8 s.
    local pulse = Disc(dial, "BACKGROUND", -8, PULSE_SIZE, GOLD[1], GOLD[2], GOLD[3], 1)
    pulse:SetAlpha(0)
    local group = pulse:CreateAnimationGroup()
    group:SetLooping("BOUNCE")
    local fade = group:CreateAnimation("Alpha")
    fade:SetFromAlpha(0)
    fade:SetToAlpha(.9)
    fade:SetDuration(.9)
    pulse.Animation = group
    pulse:Hide()
    Dial.pulse = pulse

    -- Any mouse button enters or leaves Edit Mode once per press, however long it is held: the
    -- press only arms it, and its release over the button acts. If Edit Mode changed during the
    -- press (another control or a transition), the release leaves it alone. A Shift-drag moves
    -- the button instead. The armed press also shows the pressed cell while the pointer is over it.
    dial:SetScript("OnMouseDown", function(self, button)
        if not self.press then self.press = {button=button, open=E.IsMenuOpen()} end
        PaintButton(self)
    end)
    dial:SetScript("OnMouseUp", function(self, button)
        local press = self.press
        if not press or press.button ~= button then return end
        self.press = nil
        PaintButton(self)
        if not self:IsMouseOver() then return end
        Dial.DismissTip()
        if E.IsMenuOpen() ~= press.open then Dial.Refresh(); return end
        Dial.ToggleEditMode()
    end)
    dial:HookScript("OnHide", function(self) self.press, self.hovered = nil, nil; PaintButton(self) end)
    dial:SetScript("OnEnter", function()
        dial.hovered = true
        Dial.Refresh()
        if not Dial.tip:IsShown() then ShowDialTooltip() end
    end)
    dial:SetScript("OnLeave", function()
        dial.hovered = nil
        HideTooltip(dial)
        Dial.Refresh()
    end)
    -- Shift and drag moves the button; the point is saved with Edit Mode's settings.
    dial:SetScript("OnDragStart", function(self)
        if not IsShiftKeyDown() or InCombatLockdown() then return end
        self.press = nil
        PaintButton(self)
        HideTooltip(self)
        self.moving = true
        self:StartMoving()
    end)
    dial:SetScript("OnDragStop", function(self)
        if not self.moving then return end
        self.moving = nil
        self:StopMovingOrSizing()
        self:SetUserPlaced(false)
        local point, _, relativePoint, x, y = self:GetPoint(1)
        local preferences = dialPreferences(true)
        local scale = self:GetScale() or 1
        if preferences and point then preferences.point = {point, relativePoint, x * scale, y * scale, ui=true} end
        Dial.PlaceTip()
    end)
    Dial.ApplySavedPoint(dial)
    return dial
end

local function BuildRing()
    -- The ring scales around its hub, a point placed where the ring opened.
    local anchor = CreateFrame("Frame", nil, UIParent)
    anchor:SetSize(1, 1)
    Dial.anchor = anchor
    local ring = CreateFrame("Frame", "EpsilonEditModeGizmoRing", UIParent)
    ring:SetSize(304, 304)
    ring:SetPoint("CENTER", anchor, "CENTER")
    ring:SetFrameStrata(STRATA)
    ring:EnableMouse(true)
    ring:EnableMouseWheel(true)
    ring:SetHitRectInsets(DISC - REACH, DISC - REACH, DISC - REACH, DISC - REACH)
    ring:Hide()
    local shadow = Disc(ring, "BACKGROUND", -8, 326, 0, 0, 0, .4)
    shadow:SetPoint("CENTER", 0, -6)
    Disc(ring, "BACKGROUND", -6, 300, .043, .051, .082, .93)
    Disc(ring, "BACKGROUND", -5, 210, .118, .137, .2, .45)
    Arc(ring, "BORDER", 0, 150, 152, 0, 360, 5, {.839, .698, .384, .62})
    Dial.wedge = {}
    for i = 1, 4 do
        local texture = ring:CreateTexture(nil, "BORDER", nil, 1)
        texture:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], .24)
        texture:Hide()
        Dial.wedge[i] = texture
    end
    -- The hub: the tool's glyph, its step's notch and plate. It also follows the pointer.
    local hub = CreateFrame("Frame", nil, ring)
    Face(hub)
    hub:SetPoint("CENTER")
    Shade(hub.Face, WARM)
    hub.Rim:SetVertexColor(GOLD[1], GOLD[2], GOLD[3])
    hub.Glyph = hub:CreateTexture(nil, "ARTWORK", nil, 1)
    hub.Glyph:SetSize(24, 24)
    hub.Glyph:SetPoint("CENTER")
    hub.Notch = hub:CreateTexture(nil, "OVERLAY")
    hub.Notch:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 1)
    local plate = CreateFrame("Frame", nil, hub)
    plate:SetSize(40, 18)
    plate:SetPoint("TOP", hub, "CENTER", 0, -32)
    local back = plate:CreateTexture(nil, "BACKGROUND")
    back:SetAllPoints()
    back:SetColorTexture(.035, .031, .024, .88)
    for _, edge in ipairs({{"TOPLEFT", "TOPRIGHT", nil, 1}, {"BOTTOMLEFT", "BOTTOMRIGHT", nil, 1},
        {"TOPLEFT", "BOTTOMLEFT", 1, nil}, {"TOPRIGHT", "BOTTOMRIGHT", 1, nil}}) do
        local line = plate:CreateTexture(nil, "BORDER")
        line:SetColorTexture(.839, .698, .384, .55)
        line:SetPoint(edge[1]); line:SetPoint(edge[2])
        if edge[3] then line:SetWidth(edge[3]) else line:SetHeight(edge[4]) end
    end
    plate.Text = Font(plate, NARROW, 12.5, ON_COLOR)
    plate.Text:SetPoint("CENTER", 0, 0)
    hub.Plate = plate
    hub:SetScript("OnUpdate", function() Dial.Point() end)
    Dial.hub = hub

    -- Pointing drives the hover; entering a socket only gets there a frame sooner.
    local function wire(socket, id)
        socket:SetScript("OnEnter", function() Dial.Hover(id()) end)
        socket:SetScript("OnLeave", function() Dial.Point() end)
    end
    Dial.main = {}
    local function add(id, index)
        if Dial.main[id] then return end
        local degrees = (MAIN_START + (index - 1) * MAIN_SPAN) % 360
        local socket = Socket(ring, 46, 28)
        Place(socket, R * math.cos(math.rad(degrees)), -R * math.sin(math.rad(degrees)))
        socket:SetScript("OnClick", function(_, button)
            if button == "RightButton" then return Dial.OpenPanel(id) end
            Dial.used = id
            Dial.Act(id)
        end)
        socket:SetScript("OnMouseWheel", function(_, delta)
            Dial.Wheel(TOOL_NAME[id] and id or Dial.Read().tool, delta > 0 and 1 or -1)
        end)
        wire(socket, function() return id end)
        local item = {socket=socket, caption=Caption(ring), degrees=degrees, arrow={}, arc={}}
        if PANEL[id] then
            -- An option with a panel has an arrow on the rim, pointing outward. While its panel is
            -- open the arrow and the rim beside it are lit. Both use degrees from straight up.
            local up = degrees + 90
            item.arrow[1] = Pointer(ring, 1, up, 151, 161.5, 4.5, {0, 0, 0})
            item.arrow[2] = Pointer(ring, 2, up, 152, 160, 3.3, ARROW)
            item.arc = Arc(ring, "BORDER", 2, 149, 152, up - 13, up + 13, 6.5, GOLD)
        end
        Dial.main[id] = item
    end
    for i, id in ipairs(OUTSIDE) do add(id, i) end
    for i, id in ipairs(INSIDE) do add(id, i) end

    local crumb = {}
    crumb.HintRow = CreateFrame("Frame", nil, ring)
    crumb.HintRow:SetSize(100, 18)
    crumb.HintRow:SetPoint("BOTTOM", ring, "CENTER", 0, CRUMB)
    local mouse = E.DockSkin.MouseGlyph(crumb.HintRow, "right")
    mouse:SetPoint("LEFT")
    crumb.Hint = Font(crumb.HintRow, NARROW, 13.5, {.847, .8, .69})
    crumb.Hint:SetPoint("LEFT", mouse, "RIGHT", 5, 0)
    crumb.Sub = Font(ring, NARROW, 13.5, {.847, .8, .69})
    crumb.Title = Font(ring, FRIZ, 13.5, GOLD)
    -- A long object name is cut to the ring's width on one line instead of running off the screen.
    crumb.Title:SetWidth(300); crumb.Title:SetWordWrap(false)
    Dial.crumb = crumb

    ring:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" and overRing() then Dial.Point(); Dial.OpenPanel(Dial.hover) end
    end)
    -- The ring frame takes clicks and the wheel out past its captions, so a right-click there
    -- opens the panel of the option pointed at, and the wheel steps the tool.
    ring:SetScript("OnMouseWheel", function(_, delta)
        Dial.Wheel(Dial.Read().tool, delta > 0 and 1 or -1)
    end)
    -- Only Esc is taken; every other key passes through to the game.
    ring:SetScript("OnKeyDown", function(self, key)
        local escape = key == "ESCAPE"
        if not InCombatLockdown() then self:SetPropagateKeyboardInput(not escape) end
        if escape then Dial.Escape() end
    end)
    -- Esc's release lets every key through again.
    ring:SetScript("OnKeyUp", function(self)
        if not InCombatLockdown() then self:SetPropagateKeyboardInput(true) end
    end)
    -- Lockdown starts after PLAYER_REGEN_DISABLED and ends before PLAYER_REGEN_ENABLED, so an open
    -- ring can still hand the keyboard to the game for a fight and take Esc back afterwards.
    ring:RegisterEvent("PLAYER_REGEN_DISABLED")
    ring:RegisterEvent("PLAYER_REGEN_ENABLED")
    -- A mouse-down farther out than the ring takes clicks closes it without swallowing the click.
    ring:SetScript("OnEvent", function(_, event)
        if event == "GLOBAL_MOUSE_DOWN" then
            if Dial.level and not overRing() then Dial.Close() end
        elseif Dial.level then RingKeyboard(event == "PLAYER_REGEN_DISABLED") end
    end)
    return ring
end

EnsureRing = function()
    if Dial.ring or not Dial.frame then return Dial.ring end
    Dial.ring = BuildRing()
    -- Dial.Refresh scaled the button at login; the ring takes the same scale.
    if Dial.scale then Dial.ring:SetScale(Dial.scale); Dial.anchor:SetScale(Dial.scale) end
    return Dial.ring
end

-- The one-time tip: what the button does and how the Gizmo Dial opens, with the key as bound.
function Dial.TipText()
    local key = dialKey()
    if key == "" then
        return "The Gizmo Dial holds Edit Mode's tools and settings. "
            .."Give it a key in Settings, under Keys in Edit Mode."
    end
    return "Hold "..key.." for the Gizmo Dial. Point at an option and let go of "..key.." to use it, or "
        .."right-click one with an arrow for its panel."
end
function Dial.LayoutTip()
    local tip = Dial.tip
    if not tip then return end
    tip.Body:SetText(Dial.TipText())
    tip:SetHeight(10 + (tip.Title:GetStringHeight() or 14) + 8 + 18 + 8 + (tip.Body:GetStringHeight() or 42) + 12)
end
local function BuildTip()
    local tip = CreateFrame("Frame", "EpsilonEditModeGizmoDialTip", UIParent, "TooltipBackdropTemplate")
    tip:SetFrameStrata(STRATA)
    tip:SetClampedToScreen(true)
    tip:SetWidth(290)
    local title = tip:CreateFontString(nil, "OVERLAY", "GameTooltipHeaderText")
    title:SetPoint("TOPLEFT", 10, -10)
    title:SetText("Edit Mode")
    local mouse = E.DockSkin.MouseGlyph(tip, "left")
    mouse:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 2, -8)
    local text = tip:CreateFontString(nil, "OVERLAY", "GameTooltipText")
    text:SetPoint("LEFT", mouse, "RIGHT", 6, 0)
    text:SetText("Enter or leave Edit Mode")
    local body = tip:CreateFontString(nil, "OVERLAY", "GameTooltipText")
    body:SetPoint("TOPLEFT", mouse, "BOTTOMLEFT", -2, -8)
    body:SetWidth(266)
    body:SetJustifyH("LEFT")
    tip.Title, tip.Body = title, body
    local close = CreateFrame("Button", nil, tip, "UIPanelCloseButton")
    close:SetScale(.8)
    close:SetPoint("TOPRIGHT", 2 / .8, 2 / .8)
    close:SetScript("OnClick", function() Dial.DismissTip() end)
    tip:Hide()
    return tip
end

function Dial.Build()
    if Dial.frame or not E.db then return end
    EnsureKey()
    local dial = BuildDial()
    Dial.frame = dial
    Dial.tip = BuildTip()
    Dial.LayoutTip()
    Dial.PlaceTip()
    if Dial.IsHidden() or not Dial.Available() then dial:Hide() else ShowTipIfUnseen() end
    -- A click on the tray's Edit Mode button also dismisses the tip.
    local tray = _G.EpsilonEditModeLiteButton
    if tray then tray:HookScript("PostClick", function() Dial.DismissTip() end) end
    if E.RegisterEditModeCallback then E.RegisterEditModeCallback(Dial.Refresh, Dial.Refresh) end
    if E.LiteMode and E.LiteMode.RefreshActivity then hooksecurefunc(E.LiteMode, "RefreshActivity", Dial.Watch) end
    Dial.Refresh()
end

-- Built once Edit Mode wakes (Dormancy.lua), with its key; under DirectX 12 it never does.
local whenAwake = E.WhenAwake or E.RegisterLoginCallback
if whenAwake then whenAwake(Dial.Build) end
