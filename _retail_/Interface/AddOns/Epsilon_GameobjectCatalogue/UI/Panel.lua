local ADDON, EditMode = ...
-- Packed images are drawn from their sprite sheet (Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = EditMode.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetCoord(texture, ...) local s = EditMode.Sheets; if s then return s.TexCoord(texture, ...) end return texture:SetTexCoord(...) end
local function SheetButton(button, kind, file, blend) local s = EditMode.Sheets; if s then return s.Button(button, kind, file, blend) end if blend ~= nil then return button["Set" .. kind .. "Texture"](button, file, blend) end return button["Set" .. kind .. "Texture"](button, file) end
local function SheetEscape(file, height, width) local s = EditMode.Sheets; if s then return s.Escape(file, height, width) end return ("|T%s:%d:%d:0:0|t"):format(file, height, width) end
-- Catalogue panel chrome: the 728x660 root frame with its persistent file-tree pane, retail art
-- layers, header text strip, and the whole-panel collapse <-> drawer
-- pair.
--
-- Everything this file displays arrives as arguments (UpdateHeader, SetProgress) or
-- is re-read from EditMode.Cat.* at call time, so the chrome builds and renders correctly while its
-- peer modules are still stubs. This file subscribes to nothing; Wiring and Tray listen for
-- the panel events they need.

local Panel = {}

-- Metrics ---------------------------------------------------------------------------------
-- Single-sourced geometry. Categories.lua and Tree.lua read EditMode.Cat.Panel.METRICS instead of
-- re-declaring the header height, so a band and the widgets that sit in it cannot drift apart.
--
-- The file pane is permanent, so the panel and grid use one fixed geometry for their lifetime.
local METRICS = {
    H = 660, W = 728,
    CELL_SIZE = 108, CELL_GAP = 6, RECENT_SIZE = 54, RECENT_GAP = 3,
    -- Sidebar/rail offsets make Recent tile exactly to the grid column edge.
    SIDE_W = 226, RAIL_W = 55, GRID_CHROME_W = 39,
    -- The sidebar's own scrollbar lane between its rows and the grid: a 5-unit gap, the 8-unit
    -- silver bar, then the grid. The rail's bar fits its old gutter, so it gains one unit.
    SIDE_LANE = 16, RAIL_LANE = 1,
    RECENT_LEFT = 12, RECENT_RIGHT = 22,
    PANE_W = 180,                 -- tree pane width
    HEADER_A = 36,                -- band A: search + filter
    HEADER_TOTAL = 88,            -- band A + band B (52); pane/category anchors derive from this
    CONT_TOP = 93,                -- HEADER_TOTAL + 5
    CONT_LEFT = 190,              -- PANE_W + 10 gutter
    CONT_RIGHT = 5, CONT_BOTTOM = 10,
    DIVIDER_CX = 180,             -- divider centreline = pane right edge
}
-- Published at load rather than inside Create: every peer reads it at ITS OWN Create time (all
-- of which run after Panel.Create), so this is strictly earlier than the contract requires, and
-- the table cannot be missing for a peer that composes while Panel.Create is failing.
Panel.METRICS = METRICS
-- The Tile size setting: a percentage of the 108-unit Medium tile, the size before the setting
-- (Core.lua keeps it from 70% to 140%). A tile is one scaled 97-unit cell, so its caption, badges,
-- hover outline and preview follow together. At 70% (76) the 11-unit caption is about 8.6 on
-- screen; at 140% (151) three columns still fit beside the sidebar.
Panel.TILE_BASE = 108
function Panel.TileSize(percent)
    percent = tonumber(percent)
    if not percent or percent ~= percent or math.abs(percent) == math.huge then percent = 100 end
    return math.floor(Panel.TILE_BASE * percent / 100 + .5)
end

local GOLD_R, GOLD_G, GOLD_B = 0.85, 0.72, 0.50
local FADE_TIME     = 0.2
-- SETTLED after in-game tests + reading retail's storage XML: the piece anchors over the whole
-- frame as an atlas whose 64px member TILES (its baked border lines form the chest's subtle
-- lattice; its partial alpha is why retail's panel reads slightly translucent). Stretching it
-- (tried once) renders an overscaled blur. Tile at the file's native 64.
local BODY_TILED    = true
local CHROME_INSET  = 1

-- \226\128\166 is U+2026; written as byte escapes so the file stays pure ASCII on disk.
local PROGRESS_LABEL = "Building object index\226\128\166"

-- Widgets (nil until Create) ---------------------------------------------------------------
local panel, container, blocker, overlay, drawer, collapseBtn, body
local catText, catTotal, emptyText, progressFrame, progressText, progressCount, progressBar
local progressSpark, progressGlow
local building, ensuredData = false, false
local editorLayout
local resizing, fittingRows, rowFitPending, tileSizePending
local held                            -- the window's hold (Panel.HoldWindow), or nil

-- Shared helpers ---------------------------------------------------------------------------
-- Media root resolves after load (Epsilon_EditMode.lua owns EditMode.MEDIA), per the shared conventions.
local MEDIA
local function media()
    if not MEDIA then MEDIA = (EditMode.MEDIA or "Interface/AddOns/Epsilon_GameobjectCatalogue/media/") .. "catalogue/" end
    return MEDIA
end

local function positionProgressSpark(value)
    if not (progressBar and progressSpark) then return end
    value = math.max(0, math.min(1, tonumber(value) or 0))
    progressSpark:ClearAllPoints()
    progressSpark:SetPoint("CENTER", progressBar, "LEFT", progressBar:GetWidth() * value, 0)
end

-- The loading bar only moves forward while it is up. Loading runs through stages the bar cannot
-- know in advance, some counted and some not, so each stage gets a share of the room still left
-- on the bar and starts where the bar already is. A counted stage fills its share in step with
-- its count. A stage without a count creeps into its share, quickly at first and then slower, so
-- the bar keeps moving without ever reaching the end before the work is done.
local PROGRESS_STAGE_SHARE = 0.8
local PROGRESS_CREEP_SECONDS = 10

local function progressStageTarget(bar)
    local base = tonumber(bar.egStageBase) or 0
    local room = (1 - base) * PROGRESS_STAGE_SHARE
    if bar.egIndeterminate then
        local t = math.max(0, tonumber(bar.egStageElapsed) or 0)
        return base + room * (1 - math.exp(-t / PROGRESS_CREEP_SECONDS))
    end
    return base + room * math.max(0, math.min(1, tonumber(bar.egStageFraction) or 0))
end

-- The loading bar's cast-bar art is 512x32 with angled ends. Every layer is a three-slice: the
-- first and last 16 texels are the caps, drawn at the layer's height so they keep their shape,
-- and only the middle stretches to the bar's width.
local CASTBAR_ART_HEIGHT, CASTBAR_CAP = 32, 16
local CASTBAR_EDGE = CASTBAR_CAP / 512

local function castbarCapWidth(height)
    return CASTBAR_CAP * height / CASTBAR_ART_HEIGHT
end

-- Frame, glow and background: caps pinned to the bar's ends, `outset` outside it.
local function castbarSlices(bar, layer, sublevel, file, height, outset)
    local cap = castbarCapWidth(height + 2 * outset)
    local slices = {}
    for i = 1, 3 do
        slices[i] = bar:CreateTexture(nil, layer, nil, sublevel)
        slices[i]:SetTexture(file)
    end
    local left, middle, right = slices[1], slices[2], slices[3]
    left:SetPoint("TOPLEFT", bar, "TOPLEFT", -outset, outset)
    left:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", -outset, -outset)
    left:SetWidth(cap); left:SetTexCoord(0, CASTBAR_EDGE, 0, 1)
    right:SetPoint("TOPRIGHT", bar, "TOPRIGHT", outset, outset)
    right:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", outset, -outset)
    right:SetWidth(cap); right:SetTexCoord(1 - CASTBAR_EDGE, 1, 0, 1)
    middle:SetPoint("TOPLEFT", left, "TOPRIGHT")
    middle:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT")
    middle:SetTexCoord(CASTBAR_EDGE, 1 - CASTBAR_EDGE, 0, 1)
    return slices
end

-- The fill crops left to right like a StatusBar texture, slice by slice: the left cap, then the
-- middle, then the right cap once the value reaches the bar's end.
local function paintFillSlice(texture, size, full, from, span)
    if size > 0.01 and full > 0 then
        texture:SetWidth(size)
        texture:SetTexCoord(from, from + span * size / full, 0, 1)
        texture:Show()
    else
        texture:Hide()
    end
end

local function layoutProgressFill(bar, value)
    local fill = bar.egFill
    if not fill then return end
    local width, cap, edge = bar:GetWidth() or 0, fill.cap, CASTBAR_EDGE
    local shown = width * math.max(0, math.min(1, tonumber(value) or 0))
    paintFillSlice(fill[1], math.min(shown, cap), cap, 0, edge)
    paintFillSlice(fill[2], math.min(shown, width - cap) - cap, width - 2 * cap, edge, 1 - 2 * edge)
    paintFillSlice(fill[3], shown - (width - cap), cap, 1 - edge, edge)
end

local function peer(name) return EditMode.Cat[name] end   -- resolved at call time, never cached

local function allId()
    local t = peer("Taxonomy")
    return (t and t.ALL) or "ALL"
end

-- Wiring bootstraps db.catalogue, but Create may run under a stubbed Wiring, so the subtable
-- is materialised lazily instead of assumed.
local function pdb()
    local db = EditMode.db
    if not db then return nil end
    local c = db.catalogue; if not c then c = {}; db.catalogue = c end
    local p = c.panel;      if not p then p = {}; c.panel = p end
    return p
end

-- Reads from peers are pcall'd so a half-built module degrades the header to defaults instead
-- of blanking it; writes to peers (Grid.SetHeaderShown) are direct, and always issued after
-- this file's own widget state is already consistent.
local function query()
    local s = peer("Searcher")
    if s and type(s.GetQuery) == "function" then
        local ok, q = pcall(s.GetQuery)
        if ok and type(q) == "table" then return q end
    end
    return nil
end

local function resultCount()
    local s = peer("Searcher")
    if s and type(s.GetResults) == "function" then
        local ok, r = pcall(s.GetResults)
        if ok and type(r) == "table" then
            local R = peer("QueryResults")
            return R and R.Count(r) or #r
        end
    end
    return nil
end

local function dataReady()
    local d = peer("Data")
    if not d or type(d.IsReady) ~= "function" then return true end   -- no builder == not building
    local ok, r = pcall(d.IsReady)
    if not ok then return true end
    return r and true or false
end

local function pathString(cat, sub)
    local t = peer("Taxonomy")
    if t and type(t.PathString) == "function" then
        local ok, s = pcall(t.PathString, cat, sub)
        if ok and type(s) == "string" then return s end
    end
    -- Taxonomy may still be a stub: a readable header beats a blank one.
    if not cat or cat == allId() then return "All" end
    if sub then return tostring(cat) .. ": " .. tostring(sub) end
    return tostring(cat)
end

local function collectionPath(id)
    if id == nil then return "All Collections" end
    local c = peer("Collections")
    if c and type(c.PathString) == "function" then
        local ok, s = pcall(c.PathString, id)
        if ok and type(s) == "string" and s ~= "" then return "Collections: " .. s end
    end
    return "Collections"
end

-- The tree pane's scope is what the header line advertises now that the breadcrumb is gone.
-- Probed exactly like every other peer read here, so a missing/half-built Tree reads as root.
local function scopePath()
    local t = peer("Tree")
    if not (t and type(t.GetScope) == "function") then return "" end
    local ok, s = pcall(t.GetScope)
    if not (ok and type(s) == "string") then return "" end
    return s
end

local function fmtCount(n)
    n = tonumber(n) or 0
    if BreakUpLargeNumbers then
        local ok, s = pcall(BreakUpLargeNumbers, n)
        if ok and type(s) == "string" then return s end
    end
    return tostring(n)
end

local function setGridHeaderShown(shown)
    local g = peer("Grid")
    if g and type(g.SetHeaderShown) == "function" then g.SetHeaderShown(shown) end
end

-- 0.2 s alpha fade on show. OnFinished/OnStop pin alpha back to 1: an Alpha animation restores
-- the frame's own alpha when it stops, so an interrupted group would otherwise strand a
-- half-faded frame on screen.
local function attachFade(f)
    local ag = f:CreateAnimationGroup()
    local a = ag:CreateAnimation("Alpha")
    a:SetDuration(FADE_TIME)
    a:SetFromAlpha(0)
    a:SetToAlpha(1)
    local pin = function() f:SetAlpha(1) end
    ag:SetScript("OnFinished", pin)
    ag:SetScript("OnStop", pin)
    f.egFade = ag
end

local function showFaded(f)
    f:SetAlpha(1)
    f:Show()
    if f.egFade then f.egFade:Stop(); f.egFade:Play() end
end

-- Retail hover treatment: an additive copy of the button's own art at half alpha.
local function addHover(b, path)
    SheetButton(b, "Highlight", path, "ADD")
    local hl = b:GetHighlightTexture()
    if hl then hl:SetAllPoints(b); hl:SetAlpha(0.5) end
end

-- Position / collapse persistence ----------------------------------------------------------
-- Takes the frame explicitly: it runs during Create, before the panel is published.
local function restorePosition(f)
    local p = pdb()
    f:SetScale(Panel.WindowScale(p and p.scale))
    f:ClearAllPoints()
    if p and p.point then
        f:SetPoint(p.point, UIParent, p.relPoint or p.point, p.x or 0, p.y or 0)
    else
        f:SetPoint("LEFT", UIParent, "LEFT", 0, 150)
    end
end

function Panel.WindowScale(value)
    value = tonumber(value)
    if not value or value ~= value or math.abs(value) == math.huge then return 1 end
    return math.max(0.5, math.min(2, value))
end

function Panel.SideLane(side)
    return side == METRICS.RAIL_W and METRICS.RAIL_LANE or METRICS.SIDE_LANE
end
local function widthFor(side, cols, size)
    return side + Panel.SideLane(side) + METRICS.GRID_CHROME_W + cols * ((size or METRICS.CELL_SIZE) + METRICS.CELL_GAP) - METRICS.CELL_GAP
end
local function setCellSize(size)
    METRICS.CELL_SIZE = size
    METRICS.MIN_W, METRICS.DEFAULT_W, METRICS.MAX_W = widthFor(METRICS.RAIL_W, 2), widthFor(METRICS.SIDE_W, 3), widthFor(METRICS.SIDE_W, 9)
end
setCellSize(METRICS.CELL_SIZE)

-- A held window keeps the sidebar or rail it was held with: DEFAULT_W follows the tile size.
function Panel.IsNarrow(width) return width < (held and held.defaultWidth or METRICS.DEFAULT_W) - .001 end
function Panel.SnapWidth(width)
    width = math.max(METRICS.MIN_W, math.min(METRICS.MAX_W, tonumber(width) or METRICS.DEFAULT_W))
    local side = Panel.IsNarrow(width) and METRICS.RAIL_W or METRICS.SIDE_W
    local cols = math.max(2, math.min(9, math.floor((width - side - Panel.SideLane(side) - METRICS.GRID_CHROME_W
        + METRICS.CELL_GAP + .001) / (METRICS.CELL_SIZE + METRICS.CELL_GAP))))
    return widthFor(side, cols), cols, side == METRICS.RAIL_W
end

-- Keep Recent inside the width the main grid will retain on release.
-- At snapped widths the gutter is exactly 3, half the main grid's gutter.
function Panel.RecentLayout(width)
    local snappedWidth = held and held.snappedWidth or Panel.SnapWidth(width)
    width = math.min(width, snappedWidth)
    local available = math.max(METRICS.RECENT_SIZE, width - METRICS.RECENT_LEFT - METRICS.RECENT_RIGHT)
    local size, gap = METRICS.RECENT_SIZE, METRICS.RECENT_GAP
    local count = math.max(1, math.floor((available + gap + .001) / (size + gap)))
    local pitch = count > 1 and (available - size) / (count - 1) or 0
    return size, count, pitch
end

local function finite(value, fallback)
    value = tonumber(value)
    if not value or value ~= value or math.abs(value) == math.huge then return fallback end
    return value
end

-- A window measured at one tile size, at the other: the same sidebar or rail, and the column count
-- closest to its width. Three columns stay the sidebar's least, as the rail starts below them.
function Panel.RefitWidth(width, from, to)
    local side = width < widthFor(METRICS.SIDE_W, 3, from) - .001 and METRICS.RAIL_W or METRICS.SIDE_W
    local chrome = widthFor(side, 0, to) + METRICS.CELL_GAP
    local cols = math.floor((width - chrome + METRICS.CELL_GAP) / (to + METRICS.CELL_GAP) + .5)
    cols = math.max(side == METRICS.RAIL_W and 2 or 3, math.min(9, cols))
    while side == METRICS.RAIL_W and cols > 2 and widthFor(side, cols, to) >= widthFor(METRICS.SIDE_W, 3, to) - .001 do
        cols = cols - 1
    end
    return widthFor(side, cols, to)
end

-- Saves are measured at p.tileSize (nil before this setting, which was the Medium tile). Every
-- size refits from one window: p.tileAnchor, the width last given by hand and the tile size it had.
-- So a drag along the slider and back returns the same window, whichever steps it passed. A saved
-- width that is no longer the anchor's refit was resized since, and becomes the new anchor.
local function syncTileSize()
    local option = EditMode.GetOption and EditMode.GetOption("catalogueTileSize")
    local size = Panel.TileSize(option)
    local p = pdb()
    local from = p and finite(p.tileSize, nil) or Panel.TILE_BASE
    if p and from ~= size then
        local width = finite(p.width, widthFor(METRICS.SIDE_W, 3, from))
        local anchor = type(p.tileAnchor) == "table" and p.tileAnchor or {}
        local anchorWidth, anchorSize = finite(anchor.width, nil), finite(anchor.size, nil)
        if not (anchorWidth and anchorSize and anchorSize > 0)
            or math.abs(Panel.RefitWidth(anchorWidth, anchorSize, from) - width) > .5 then
            anchorWidth, anchorSize = width, from
            p.tileAnchor = { width = width, size = from }
        end
        p.width = Panel.RefitWidth(anchorWidth, anchorSize, size)
        p.tileWidths = nil -- each named size's own width, from before the slider
    end
    if p and (p.tileSize or size ~= Panel.TILE_BASE) then p.tileSize = size end
    if size ~= METRICS.CELL_SIZE then setCellSize(size); return true end
    return false
end

local function gridChromeHeight()
    -- SidePanel anchors include the responsive category header.
    -- Read those offsets after Layout instead of assuming the default 222px chrome.
    local top, bottom
    if container then
        local points = container:GetNumPoints()
        for i = 1, tonumber(points) or 0 do
            local point, relative, relativePoint, _, y = container:GetPoint(i)
            if relative == panel then
                if point == "TOPLEFT" and relativePoint == "TOPLEFT" then top = -(tonumber(y) or 0)
                elseif point == "BOTTOMRIGHT" and relativePoint == "BOTTOMRIGHT" then bottom = tonumber(y) or 0 end
            end
        end
    end
    if top and bottom then return top + bottom end
    local grid = peer("Grid")
    local viewport = grid and grid.GetScrollBox and grid.GetScrollBox() or container
    if panel and viewport then
        local measured = panel:GetHeight() - viewport:GetHeight()
        if measured > 0 then return measured end
    end
    return METRICS.CONT_TOP + METRICS.CONT_BOTTOM
end

function Panel.SnapHeight(height, maximum)
    local grid = peer("Grid")
    local extent, gap = METRICS.CELL_SIZE, METRICS.CELL_GAP
    if grid and grid.GetRowMetrics then extent, gap = grid.GetRowMetrics() end
    local pitch, chrome = extent + gap, gridChromeHeight()
    maximum = math.max(1, finite(maximum, math.huge))
    height = math.max(1, math.min(maximum, finite(height, METRICS.H)))
    -- A small epsilon only counters floating-point measurements at an exact row
    -- boundary. The viewport remains N * extent + (N - 1) * gap, with no extra pixel.
    local last = math.floor((maximum - chrome + gap + .001) / pitch)
    if last < 1 then return height, 0 end
    -- Stay close to the 320px minimum without rounding it into an extra row.
    local first = math.max(1, math.floor((320 - chrome + gap) / pitch + .5))
    local rows = math.max(math.min(first, last), math.min(last, math.floor((height - chrome + gap + .001) / pitch)))
    return chrome + rows * pitch - gap, rows
end

local function standaloneHeightLimit(f)
    local ratio = UIParent:GetEffectiveScale() / f:GetEffectiveScale()
    local screen = UIParent:GetHeight() * ratio
    local point = f:GetPoint() or "CENTER"
    local anchor = point:find("TOP") and 1 or point:find("BOTTOM") and 0 or .5
    -- A frame the client has not laid out yet has no edges to measure.
    local bottom = f:GetBottom()
    if not bottom then return math.max(1, screen) end
    local at = bottom + f:GetHeight() * anchor
    local limit = screen
    if anchor > 0 then limit = math.min(limit, at / anchor) end
    if anchor < 1 then limit = math.min(limit, (screen - at) / (1 - anchor)) end
    return math.max(1, limit)
end

-- Editor offsets live in the scaled frames parent's units. A layout refresh may move
-- the default dock, but must not reset a window the player has dragged or resized.
-- Layout insets choose the initial placement and size, not the drag boundaries.
local function editorBounds()
    local parent = editorLayout and editorLayout.parent or UIParent
    return parent, tonumber(editorLayout and editorLayout.width) or parent:GetWidth(),
        tonumber(editorLayout and editorLayout.height) or parent:GetHeight(),
        math.max(12, tonumber(editorLayout and editorLayout.top) or 12),
        math.max(12, tonumber(editorLayout and editorLayout.bottom) or 12)
end
-- fittingRows stops a fit from re-entering itself. An error inside a fit must not leave it set:
-- every later fit would return at once until a reload, and a window entering Edit Mode would keep
-- its standalone anchors.
local reportedFitErrors = {}
local function reportFitError(err)
    local key = tostring(err)
    if reportedFitErrors[key] then return end
    reportedFitErrors[key] = true
    geterrorhandler()(err)
end
local function fit(work)
    fittingRows = true
    xpcall(work, reportFitError)
    fittingRows = nil
end

function Panel.ClampToEditorBounds()
    if not (panel and editorLayout) or fittingRows or resizing or held then return end
    fit(function()
        local parent, width, height, top, bottom = editorBounds()
        local p = pdb()
        local wantedHeight = finite(p and p.height, height - top - bottom)
        local w = math.min(panel:GetWidth(), math.max(1, width))
        if w < panel:GetWidth() then local snapped = Panel.SnapWidth(w); w = math.min(w, snapped) end
        local x = math.max(0, math.min(tonumber(p and p.editorX) or 12, math.max(0, width - w)))
        local y = math.max(0, math.min(tonumber(p and p.editorY) or top, math.max(0, height - math.min(320, wantedHeight))))
        panel:SetWidth(w)
        local side = peer("SidePanel"); if side and side.Layout then side.Layout() end
        local maximum = math.max(1, height - y)
        local h = side and Panel.SnapHeight(wantedHeight, maximum) or math.max(1, math.min(wantedHeight, maximum))
        panel:SetHeight(h)
        panel:ClearAllPoints(); panel:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
        if side and side.Layout then side.Layout() end
    end)
end

function Panel.FitRows()
    if not panel or not peer("SidePanel") or fittingRows or resizing or held then return end
    if editorLayout then Panel.ClampToEditorBounds(); return end
    fit(function()
        local side = peer("SidePanel"); if side.Layout then side.Layout() end
        local p = pdb()
        local height = Panel.SnapHeight(p and p.height, standaloneHeightLimit(panel))
        panel:SetHeight(height)
    end)
end

local function queueRowFit()
    if resizing or held or fittingRows or rowFitPending or not peer("SidePanel") then return end
    rowFitPending = true
    C_Timer.After(0, function() rowFitPending = nil; Panel.FitRows() end)
end

-- The tiles at their new size, in the window that fits them. A held window stays as it is.
local function relayTiles()
    local grid, side, p = peer("Grid"), peer("SidePanel"), pdb()
    if grid and grid.ApplyMetrics then grid.ApplyMetrics() end
    if held then held.relaid = true else panel:SetWidth(Panel.SnapWidth(p and p.width)) end
    if side.Layout then side.Layout() end
    Panel.FitRows()
    if grid and grid.ReflowMetrics then grid.ReflowMetrics() end
end

-- The setting changed. Before the window exists there is nothing to move: Create reads the option.
function Panel.ApplyTileSize()
    if not panel or not peer("SidePanel") then return false end
    if resizing then tileSizePending = true; return false end
    tileSizePending = nil
    if not syncTileSize() then return false end
    relayTiles()
    return true
end

-- The Catalogue's own tile size slider sits at the window's bottom right, and both edges move with
-- the tile size. While its handle is held the window keeps its size and its sidebar or rail, and
-- only the tiles change. Letting go fits the window once. It also takes the last value, which may
-- still be waiting in Core.lua; that re-layout then finds nothing to change.
function Panel.HoldWindow()
    if not panel or held then return end
    held = { defaultWidth = METRICS.DEFAULT_W, snappedWidth = Panel.SnapWidth(panel:GetWidth()) }
end
function Panel.ReleaseWindow()
    if not held then return end
    local changed = syncTileSize() or held.relaid
    held = nil
    -- A row fit asked for during the hold was dropped.
    if changed then relayTiles() else Panel.FitRows() end
end
function Panel.IsHeld() return held ~= nil end

-- The title grip is a child above the body click blocker. Mouse-enabled children do not
-- bubble OnDragStart to their parent on 9.2.7, so a root-frame drag script is insufficient.
function Panel.AttachTitleDrag(f, grip)
    local drag
    grip:EnableMouse(true); grip:RegisterForDrag("LeftButton")
    local function stop()
        if not drag then return end
        drag = nil; grip:SetScript("OnUpdate", nil)
        if editorLayout then Panel.ClampToEditorBounds()
        else
            f:StopMovingOrSizing()
            local pt, _, rp, x, y = f:GetPoint(); local p = pdb()
            if p then p.point, p.relPoint, p.x, p.y = pt, rp, x, y end
        end
    end
    grip:SetScript("OnDragStart", function()
        if not editorLayout then drag = {}; f:StartMoving(); return end
        local x, y = GetCursorPosition()
        local parent, width, height, top = editorBounds()
        local p = pdb()
        local point, relative, relativePoint, px, py = f:GetPoint()
        local startLeft, startTop = tonumber(px) or 12, -(tonumber(py) or -top)
        -- Offsets only mean this below while the window hangs from the editor's corner. Read as
        -- such, a standalone anchor's height above the screen's bottom is a distance far above the
        -- top: the window stuck to that edge and only slid along it.
        if point ~= "TOPLEFT" or relative ~= parent or relativePoint ~= "TOPLEFT" then
            local own, outer = f:GetEffectiveScale(), parent:GetEffectiveScale()
            local frameLeft, frameTop, parentLeft, parentTop = f:GetLeft(), f:GetTop(), parent:GetLeft(), parent:GetTop()
            if frameLeft and frameTop and parentLeft and parentTop then
                startLeft = (frameLeft * own - parentLeft * outer) / own
                startTop = (parentTop * outer - frameTop * own) / own
            end
        end
        drag = { x = x, y = y, left = startLeft, top = startTop }
        grip:SetScript("OnUpdate", function()
            if not IsMouseButtonDown("LeftButton") then stop(); return end
            local cx, cy = GetCursorPosition(); local scale = f:GetEffectiveScale()
            local left = math.max(0, math.min(drag.left + (cx - drag.x) / scale, math.max(0, width - f:GetWidth())))
            local above = math.max(0, math.min(drag.top - (cy - drag.y) / scale, math.max(0, height - f:GetHeight())))
            if p then p.editorX, p.editorY = left, above end
            f:ClearAllPoints(); f:SetPoint("TOPLEFT", parent, "TOPLEFT", left, -above)
        end)
        GameTooltip:Hide()
    end)
    grip:SetScript("OnDragStop", stop); grip:SetScript("OnHide", stop)
    grip:SetScript("OnMouseUp", stop)
end
function Panel.SetEditorLayout(spec)
    local nextLayout = type(spec) == "table" and spec or nil
    -- The closed editor refreshes this every tick. Only leaving an owned layout
    -- should restore standalone anchors; repeating it interrupts StartMoving.
    if not nextLayout and not editorLayout then return end
    editorLayout = nextLayout
    if not panel then return end
    panel:SetParent(editorLayout and editorLayout.parent or UIParent)
    panel:SetScale(editorLayout and (tonumber(editorLayout.scale) or 1) or Panel.WindowScale(pdb() and pdb().scale))
    -- Layout ownership must not remove the catalogue's drawer control.
    if collapseBtn then collapseBtn:Show() end
    if editorLayout then Panel.ClampToEditorBounds() else restorePosition(panel); Panel.FitRows() end
    -- A new parent sets the window's own level. Its children with levels of their own keep
    -- theirs, so put every input layer back in order now, as opening the window does.
    if panel:IsShown() then Panel.RepairInputLayers() end
end
function Panel.GetEditorLayout() return editorLayout end
-- The window's size is not settled: its handle is being dragged, or the tile size slider holds it.
function Panel.IsResizing() return resizing == true or held ~= nil end
function Panel.ResetEditorPosition()
    local p = pdb(); if p then p.editorX, p.editorY = nil, nil end
    Panel.ClampToEditorBounds()
end

function Panel.AddResizeHandle(f)
    if peer("SidePanel") then
        local handle = CreateFrame("Button", nil, f)
        f.ResizeDragger = handle
        -- Inside the rounded rim's 12-unit corner.
        handle:SetSize(16, 16); handle:SetPoint("BOTTOMRIGHT", -5, 5); handle:SetFrameLevel(f:GetFrameLevel() + 11)
        SheetButton(handle, "Normal", media() .. "layout-resize.tga")
        SheetButton(handle, "Pushed", media() .. "layout-resize.tga")
        SheetButton(handle, "Highlight", media() .. "layout-resize.tga", "ADD")
        local grip = handle.GetNormalTexture and handle:GetNormalTexture()
        if grip then grip:SetAlpha(.7) end
        local drag
        -- A held size moves in whole screen pixels from its size at mouse-down. The bottom and
        -- right edges then keep their place within a pixel, so what the scroll containers clip
        -- does not re-round every frame. A range too small to hold a pixel step stays as clamped.
        local function wholePixels(value, start, low, high, scale)
            local screenHeight = GetPhysicalScreenSize and select(2, GetPhysicalScreenSize())
            if type(screenHeight) ~= "number" or screenHeight <= 0 or scale <= 0 then return value end
            local px = 768 / screenHeight / scale
            local first, last = math.ceil((low - start) / px - 1e-6), math.floor((high - start) / px + 1e-6)
            if first > last then return value end
            return start + math.max(first, math.min(last, math.floor((value - start) / px + .5))) * px
        end
        local function stop()
            if not drag then return end
            drag = nil; resizing = nil
            fit(function()
                -- Width can change the number of header lines. Settle it first, then
                -- fit the height to the actual grid with the drag's top-left retained.
                local width = Panel.SnapWidth(f:GetWidth())
                f:SetWidth(math.min(f:GetWidth(), width))
                local side = peer("SidePanel"); if side and side.Layout then side.Layout() end
                local maximum = standaloneHeightLimit(f)
                if editorLayout then
                    local _, _, screenH, top = editorBounds()
                    local p = pdb(); top = tonumber(p and p.editorY) or top
                    maximum = math.max(1, screenH - top)
                end
                local height = Panel.SnapHeight(f:GetHeight(), maximum)
                f:SetHeight(height)
                local p = pdb(); if p then
                    p.width, p.height = f:GetWidth(), f:GetHeight()
                    if not editorLayout then
                        local point, _, relativePoint, x, y = f:GetPoint()
                        p.point, p.relPoint, p.x, p.y = point, relativePoint, x, y
                    end
                end
            end)
            Panel.ClampToEditorBounds()
            if tileSizePending then Panel.ApplyTileSize() end
        end
        handle:SetScript("OnMouseDown", function(_, button)
            if button == "LeftButton" then
                resizing = true
                if not editorLayout then
                    -- LEFT/CENTER anchors resize about their midpoint. Pin the
                    -- visible top-left before dragging the opposite corner.
                    local left, top = f:GetLeft(), f:GetTop()
                    f:ClearAllPoints(); f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
                end
                local x, y = GetCursorPosition(); drag = { x = x, y = y, width = f:GetWidth(), height = f:GetHeight() }
            elseif button == "RightButton" then
                local p = pdb(); if p then p.width, p.height = METRICS.DEFAULT_W, nil end
                drag = nil; resizing = nil
                f:SetSize(METRICS.DEFAULT_W, METRICS.H); Panel.FitRows()
                if tileSizePending then Panel.ApplyTileSize() end
            end
        end)
        handle:SetScript("OnMouseUp", stop); handle:SetScript("OnHide", stop)
        handle:SetScript("OnUpdate", function()
            if not drag then return end
            if not IsMouseButtonDown("LeftButton") then stop(); return end
            local x, y = GetCursorPosition(); local scale = f:GetEffectiveScale()
            local width = math.max(METRICS.MIN_W, math.min(METRICS.MAX_W, drag.width + (x - drag.x) / scale))
            local height = drag.height - (y - drag.y) / scale
            local maximum = standaloneHeightLimit(f)
            local widest = METRICS.MAX_W
            if editorLayout then
                local _, screenW, screenH, top = editorBounds()
                local p = pdb(); local left = tonumber(p and p.editorX) or 12
                top = tonumber(p and p.editorY) or top
                width = math.min(width, math.max(1, screenW - left))
                widest = math.min(widest, math.max(1, screenW - left))
                maximum = math.max(1, screenH - top)
            end
            width = wholePixels(width, drag.width, METRICS.MIN_W, widest, scale)
            -- Width can wrap the header. Measure the row minimum only after
            -- settling that layout, then keep a complete row throughout the drag.
            if width ~= f:GetWidth() then
                f:SetWidth(width)
                local side = peer("SidePanel"); if side and side.Layout then side.Layout() end
            end
            local minimum = Panel.SnapHeight(320, maximum)
            f:SetHeight(wholePixels(math.max(minimum, math.min(height, maximum)), drag.height, minimum, maximum, scale))
        end)
        return handle
    end
    local handle = CreateFrame("Button", nil, f)
    f.ResizeDragger = handle
    handle:SetSize(16, 16); handle:SetPoint("BOTTOMRIGHT", -2, 2)
    -- Remain inside the catalogue's reserved 12-level band below the editor.
    handle:SetFrameLevel(f:GetFrameLevel() + 11)
    handle:SetNormalTexture("Interface/ChatFrame/UI-ChatIM-SizeGrabber-Up")
    handle:SetPushedTexture("Interface/ChatFrame/UI-ChatIM-SizeGrabber-Down")
    handle:SetHighlightTexture("Interface/ChatFrame/UI-ChatIM-SizeGrabber-Highlight")
    local drag
    local function Save()
        local p = pdb()
        if not p then return end
        local point, _, relativePoint, x, y = f:GetPoint()
        p.scale, p.point, p.relPoint, p.x, p.y = f:GetScale(), point, relativePoint, x, y
    end
    local function Scale(value)
        local scale, previous = Panel.WindowScale(value), f:GetScale()
        if scale == previous then return end
        local x, y = f:GetLeft(), f:GetBottom()
        if not x or not y then return end
        f:ClearAllPoints(); f:SetScale(scale)
        f:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x * previous / scale, y * previous / scale)
    end
    local function Stop()
        if not drag then return end
        drag = nil; Save()
    end
    handle:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" then
            drag = {x=GetCursorPosition(), scale=f:GetScale(), width=f:GetWidth()*f:GetEffectiveScale()}
            GameTooltip:Hide()
        elseif button == "RightButton" then
            drag = nil; Scale(1); Save()
        end
    end)
    handle:SetScript("OnMouseUp", function(_, button) if button == "LeftButton" then Stop() end end)
    handle:SetScript("OnHide", Stop)
    handle:SetScript("OnUpdate", function()
        if not drag then return end
        if not IsMouseButtonDown("LeftButton") then Stop(); return end
        if drag.width > 0 then Scale(drag.scale*(1+(GetCursorPosition()-drag.x)/drag.width)) end
    end)
    handle:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT"); GameTooltip:SetText("Catalogue Size")
        GameTooltip:AddLine("Drag to resize (50% to 200%). Right-click to reset.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    handle:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return handle
end

local function savePosition()
    local pt, _, rp, x, y = panel:GetPoint()
    local p = pdb()
    if p then p.point, p.relPoint, p.x, p.y = pt, rp, x, y end
end

-- The drawer tab sits on one screen edge, its flat side against it, at an offset from that edge's
-- middle: drawerEdge and drawerY (LEFT, RIGHT) or drawerX (TOP, BOTTOM) in saved variables. A save
-- with no drawerEdge came from when the tab only sat on the left. The tab's art has the chest and
-- arrow in it, so the top and bottom tabs have their own art with the chest kept upright.
local DRAWER_ART = {
    LEFT = { file = "drawer-open.tga", width = 64, height = 72, coords = { 0, 1, 0, 1 }, tooltip = "ANCHOR_RIGHT" },
    RIGHT = { file = "drawer-open.tga", width = 64, height = 72, coords = { 1, 0, 0, 1 }, tooltip = "ANCHOR_LEFT" },
    TOP = { file = "drawer-open-top.tga", width = 72, height = 64, coords = { 0, 1, 0, 1 }, tooltip = "ANCHOR_BOTTOM" },
    BOTTOM = { file = "drawer-open-bottom.tga", width = 72, height = 64, coords = { 0, 1, 0, 1 }, tooltip = "ANCHOR_TOP" },
}

local function drawerAlongHeight(edge) return edge == "LEFT" or edge == "RIGHT" end

local function setDrawerPosition(f, edge, offset)
    local art = DRAWER_ART[edge] or DRAWER_ART.LEFT
    edge = DRAWER_ART[edge] and edge or "LEFT"
    if f.drawerEdge ~= edge then
        f:SetSize(art.width, art.height)
        for _, texture in ipairs({ f.DrawerArt, f:GetHighlightTexture() }) do
            SheetTexture(texture, media() .. art.file)
            SheetCoord(texture, unpack(art.coords))
        end
    end
    local vertical = drawerAlongHeight(edge)
    local room = vertical and UIParent:GetHeight() - art.height or UIParent:GetWidth() - art.width
    local limit = math.max(0, (tonumber(room) or 0) * 0.5)
    offset = math.max(-limit, math.min(limit, tonumber(offset) or 0))
    f.drawerEdge, f.drawerOffset = edge, offset
    f:ClearAllPoints()
    f:SetPoint(edge, UIParent, edge, vertical and 0 or offset, vertical and offset or 0)
end

local function restoreDrawerPosition(f)
    local p = pdb()
    local edge = p and DRAWER_ART[p.drawerEdge] and p.drawerEdge or "LEFT"
    local offset
    if p then if drawerAlongHeight(edge) then offset = p.drawerY else offset = p.drawerX end end
    setDrawerPosition(f, edge, offset)
end

local function saveDrawerPosition(f)
    local p = pdb()
    if not p then return end
    p.drawerEdge = f.drawerEdge
    if drawerAlongHeight(f.drawerEdge) then p.drawerY = f.drawerOffset else p.drawerX = f.drawerOffset end
end

-- UIParent units. The tab joins whichever edge the pointer is nearest and slides along it.
local function drawerFollowCursor(f, x, y)
    local width, height = UIParent:GetWidth(), UIParent:GetHeight()
    local edge, nearest = "LEFT", x
    if width - x < nearest then edge, nearest = "RIGHT", width - x end
    if y < nearest then edge, nearest = "BOTTOM", y end
    if height - y < nearest then edge = "TOP" end
    if drawerAlongHeight(edge) then setDrawerPosition(f, edge, y - height * 0.5)
    else setDrawerPosition(f, edge, x - width * 0.5) end
end
Panel.DrawerFollowCursor = drawerFollowCursor

local function isCollapsed()
    local p = pdb()
    return (p and p.collapsed) and true or false
end

local function setCollapsed(v)
    local p = pdb()
    if p then p.collapsed = v and true or false end
end

-- Same HIGH strata as the edit bar, so only the frame level keeps the catalogue from drawing
-- over the tool bar it belongs to -- but frame levels compare GLOBALLY inside a strata, and the
-- panel's own children ride above its root: container +1, ScrollBox +2, rows +3, cells +4,
-- Cell.lua's Fx layer at cell+5, the text overlay at +10. Flooring only the root therefore
-- guarantees nothing; at the bar's natural level (a plain UIParent child sits at ~2) every cell,
-- ModelScene and rail button still draws over it. The cap only works with real headroom above
-- the whole subtree, and the only place that headroom can come from is the bar, so the bar is
-- lifted to a level that leaves room before the panel is floored under it. Nothing in HIGH
-- strata is displaced by that: Edit Mode's other HIGH frames are SetToplevel and raise
-- themselves past any fixed level when clicked, and the bar frame itself takes no mouse input.
local PANEL_STACK   = 12    -- levels reserved above the panel root for its own subtree
local OVERLAY_LEVEL = 10    -- text overlay -- top of that band, clear of the cells' Fx at +9
local BAR_MIN_LEVEL = PANEL_STACK + 4
local syncedPanelLevel

-- The overlay carries an explicit level, so it does not re-base with its parent and has to be
-- re-derived whenever the panel is re-levelled.
local function syncOverlayLevel()
    if not panel then return end
    local base = panel:GetFrameLevel()
    -- The body's click blocker stays under every other child.
    if blocker and blocker:GetFrameLevel() ~= 1 then blocker:SetFrameLevel(1) end
    if overlay then overlay:SetFrameLevel(base + OVERLAY_LEVEL) end
    if panel.ResizeDragger then panel.ResizeDragger:SetFrameLevel(base + 11) end
    if panel.TitleGrip then panel.TitleGrip:SetFrameLevel(base + 2) end
    if container and type(container.PreviewWheelScope) == "table" then
        container.PreviewWheelScope:SetFrameLevel(base + OVERLAY_LEVEL)
    end
    local c = peer("Categories")
    if c and type(c.SyncFrameLevels) == "function" then c.SyncFrameLevels() end
    local b = peer("CollectionBar")
    if b and type(b.SyncFrameLevels) == "function" then b.SyncFrameLevels() end
    local w = peer("Workspace")
    if w and type(w.SyncFrameLevels) == "function" then w.SyncFrameLevels() end
    for _, name in ipairs({ "Filters", "Grid", "SidePanel" }) do
        local module = peer(name)
        if module and type(module.SyncFrameLevels) == "function" then module.SyncFrameLevels() end
    end
    syncedPanelLevel = base
end

-- Re-asserted on every show because the bar's own level can change, and because re-levelling
-- the panel re-bases every child that has no explicit level of its own.
local function capFrameLevel()
    local bar = _G.EpsilonEditModeEditBar
    if bar and bar.GetFrameLevel then
        if bar:GetFrameLevel() < BAR_MIN_LEVEL then bar:SetFrameLevel(BAR_MIN_LEVEL) end
        local lvl = math.max(1, bar:GetFrameLevel() - PANEL_STACK)
        panel:SetFrameLevel(lvl)
        if collapseBtn then collapseBtn:SetFrameLevel(math.max(0, lvl - 1)) end
        if drawer then drawer:SetFrameLevel(lvl) end   -- own top-level frame, same strata
    end
    syncOverlayLevel()
end
function Panel.RepairInputLayers()
    if panel then capFrameLevel() end
end

-- Latched only on evidence the build actually took. A Data that came up degraded -- still a
-- stub, GODI unavailable, harvest aborted, zero records -- must leave the latch clear so the
-- next show retries EnsureBuilt (documented idempotent), instead of pinning the panel to an
-- empty index for the rest of the session.
local function dataLatchable()
    local d = peer("Data")
    if not d then return false end
    if type(d.IsBuilding) == "function" then
        local ok, b = pcall(d.IsBuilding)
        if ok and b then return true end
    end
    if type(d.IsReady) ~= "function" or type(d.GetCount) ~= "function" then return false end
    local ok, r = pcall(d.IsReady)
    if not (ok and r) then return false end
    local okn, n = pcall(d.GetCount)
    return okn and (tonumber(n) or 0) > 0
end

local function ensureData()
    if ensuredData then return end
    local d = peer("Data")
    if not d or type(d.EnsureBuilt) ~= "function" then return end
    d.EnsureBuilt()
    ensuredData = dataLatchable()
end

-- ==========================================================================================
-- Chrome construction
-- ==========================================================================================
-- Every builder takes the frame under construction (f) and a scratch widget set (w) instead of
-- reading the file-locals: nothing this file exposes may name a half-built panel, so the
-- builders cannot depend on the publication that only happens once they have all returned.
local function buildChrome(f, w)
    -- The layouts catalogue wears the Edit Mode inspector's rounded window. Its centre fill is
    -- the body that native WMO preview holes open in; the masked corners and edge strips stay.
    local shell = peer("SidePanel") and peer("Style").InspectorWindow(f) or peer("Style").Window(f, {
        legacy = not peer("SidePanel"), bodyTiled = BODY_TILED,
        headerTop = METRICS.HEADER_A, headerBottom = METRICS.HEADER_TOTAL,
    })
    w.body = shell.body
    f.Chrome = shell


    -- Keep the tree and catalogue visually separated without ornamental frame art.
    local dv = f:CreateTexture(nil, "BORDER", nil, 0)
    dv:SetColorTexture(0, 0, 0, 0.55)
    dv:SetWidth(1)
    dv:SetPoint("TOP", f, "TOPLEFT", METRICS.DIVIDER_CX, -METRICS.HEADER_TOTAL)
    dv:SetPoint("BOTTOM", f, "BOTTOMLEFT", METRICS.DIVIDER_CX, 2)
    dv:SetShown(not peer("SidePanel"))

    -- Eats world clicks that land on the panel body. Level 1 puts it under every other child,
    -- so it never steals input from the pane, the grid or the buttons.
    local bl = CreateFrame("Button", nil, f)
    bl:SetAllPoints(f)
    bl:SetFrameLevel(1)
    bl:RegisterForClicks("AnyUp")
    bl:SetScript("OnClick", function() end)
    w.blocker = bl

    -- Drag: the PANEL itself is the grip (retail's storage frame has no grip at all; a
    -- transparent Button over the header strip sat above the search box and filter button
    -- and ate their clicks). Interactive children sit above the panel's own level, so
    -- widgets win the mouse and any empty chrome drags -- the 6px outer margin, band A's
    -- gaps and band B's bare wood between buttons.
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function() if not editorLayout then f:StartMoving() end end)
    f:SetScript("OnDragStop", function()
        f:StopMovingOrSizing()
        savePosition()
    end)
end

local function buildContainer(f, w)
    local c = CreateFrame("Frame", nil, f)
    c:SetPoint("TOPLEFT", f, "TOPLEFT", METRICS.CONT_LEFT, -METRICS.CONT_TOP)
    c:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -METRICS.CONT_RIGHT, METRICS.CONT_BOTTOM)
    f.OptionsContainer = c
    w.container = c

    -- Status text rides its own frame, not the container: the container is also the ScrollBox's
    -- parent, and every grid row / cell / ModelScene under it sits at a HIGHER level than the
    -- container's own OVERLAY layer, so text drawn on the container is occluded by whatever row
    -- happens to lie under it. This frame is a sibling of the grid at the top of the panel's
    -- reserved level band, mouse-disabled so it never intercepts a cell click, and pinned to the
    -- container's rect so every anchor below is the container geometry to the pixel.
    local ov = CreateFrame("Frame", nil, f)
    ov:SetAllPoints(c)
    ov:EnableMouse(false)
    ov:SetFrameLevel(f:GetFrameLevel() + OVERLAY_LEVEL)
    w.overlay = ov

    local ct = c:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    ct:SetPoint("TOPLEFT", c, "TOPLEFT", 0, -1)
    w.catText = ct

    local tot = c:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    tot:SetPoint("TOPRIGHT", c, "TOPRIGHT", -32, -1)
    tot:SetTextColor(GOLD_R, GOLD_G, GOLD_B)
    w.catTotal = tot

    local et = ov:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    et:SetPoint("CENTER", ov, "CENTER", 0, 0)
    et:SetPoint("LEFT", ov, "LEFT", 12, 0); et:SetPoint("RIGHT", ov, "RIGHT", -22, 0)
    et:SetWordWrap(true)
    if peer("Style") then peer("Style").Font(et, 12, "muted") end
    et:Hide()
    w.emptyText = et

    local pf = CreateFrame("Frame", nil, ov)
    pf:SetHeight(68); pf:SetPoint("LEFT", ov, "LEFT", 10, 0); pf:SetPoint("RIGHT", ov, "RIGHT", -20, 0)
    pf:SetPoint("CENTER", ov, "CENTER", 0, 0)
    pf:EnableMouse(false)
    pf:Hide()
    w.progressFrame = pf

    local pt = pf:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    pt:SetPoint("TOP", pf, "TOP", 0, -1)
    pt:SetJustifyH("CENTER")
    pt:SetText(PROGRESS_LABEL)
    w.progressText = pt

    local barHeight = 16
    local bar = CreateFrame("StatusBar", nil, pf)
    bar:SetHeight(barHeight); bar:SetPoint("LEFT", pf, "LEFT", 4, 0); bar:SetPoint("RIGHT", pf, "RIGHT", -4, 0)
    bar:SetPoint("CENTER", pf, "CENTER", 0, -1)
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(0)
    -- These are standalone, client-safe TGA conversions of the exact Dragonflight 2x atlas
    -- members. Do not feed the current-retail UICastingBar BLP sheet to a 9.2.7 StatusBar:
    -- its internal fill cropping can expose other atlas regions, and the newer sheet encoding
    -- is not a safe runtime contract for this client. The StatusBar holds only the value; its
    -- fill is drawn as three slices (layoutProgressFill) so the ends are not stretched.
    local fill = { cap = castbarCapWidth(barHeight) }
    for i = 1, 3 do
        fill[i] = bar:CreateTexture(nil, "ARTWORK", nil, 0)
        fill[i]:SetTexture(media() .. "castbar-fill.tga")
        fill[i]:Hide()
    end
    fill[1]:SetPoint("TOPLEFT", bar, "TOPLEFT"); fill[1]:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT")
    fill[2]:SetPoint("TOPLEFT", bar, "TOPLEFT", fill.cap, 0)
    fill[2]:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", fill.cap, 0)
    fill[3]:SetPoint("TOPLEFT", bar, "TOPRIGHT", -fill.cap, 0)
    fill[3]:SetPoint("BOTTOMLEFT", bar, "BOTTOMRIGHT", -fill.cap, 0)
    bar.egFill = fill
    bar:SetScript("OnValueChanged", layoutProgressFill)
    bar:SetScript("OnSizeChanged", function(self) layoutProgressFill(self, self:GetValue()) end)

    castbarSlices(bar, "BACKGROUND", 1, media() .. "castbar-background.tga", barHeight, 0)

    local glow = castbarSlices(bar, "ARTWORK", 1, media() .. "castbar-glow.tga", barHeight, 2)
    for _, t in ipairs(glow) do
        t:SetBlendMode("ADD")
        t:SetAlpha(0.38)
    end

    castbarSlices(bar, "ARTWORK", 2, media() .. "castbar-frame.tga", barHeight, 2)

    local spark = bar:CreateTexture(nil, "OVERLAY", nil, 2)
    spark:SetSize(8, 24)
    spark:SetTexture(media() .. "castbar-pip.tga")
    spark:SetBlendMode("ADD")
    spark:SetPoint("CENTER", bar, "LEFT", 0, 0)

    -- One pulse per glow slice; they start and stop together, so they stay in step.
    local pulses = {}
    for i, t in ipairs(glow) do
        local pulse = t:CreateAnimationGroup()
        pulse:SetLooping("REPEAT")
        local brighten = pulse:CreateAnimation("Alpha")
        brighten:SetFromAlpha(0.38); brighten:SetToAlpha(0.72)
        brighten:SetDuration(0.55); brighten:SetOrder(1)
        local soften = pulse:CreateAnimation("Alpha")
        soften:SetFromAlpha(0.72); soften:SetToAlpha(0.38)
        soften:SetDuration(0.55); soften:SetOrder(2)
        pulses[i] = pulse
    end
    pf:SetScript("OnShow", function()
        for _, pulse in ipairs(pulses) do
            if not pulse:IsPlaying() then pulse:Play() end
        end
    end)
    pf:SetScript("OnHide", function()
        for i, pulse in ipairs(pulses) do
            if pulse:IsPlaying() then pulse:Stop() end
            glow[i]:SetAlpha(0.38)
        end
    end)
    -- Glide toward the stage's target; never back. Chunk-sized reports still look fluid.
    bar:SetScript("OnUpdate", function(self, elapsed)
        elapsed = math.max(0, tonumber(elapsed) or 0)
        if self.egIndeterminate then
            self.egStageElapsed = (tonumber(self.egStageElapsed) or 0) + elapsed
        end
        local target = progressStageTarget(self)
        self.egTarget = target
        local value = tonumber(self.egDisplay) or 0
        if target > value then
            value = value + (target - value) * math.min(1, elapsed * 10)
            if target - value < 0.0002 then value = target end
        end
        self.egDisplay = value
        self:SetValue(value)
        positionProgressSpark(value)
    end)
    w.progressBar, w.progressSpark, w.progressGlow = bar, spark, glow

    local pc = pf:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    pc:SetPoint("BOTTOM", pf, "BOTTOM", 0, 1)
    pc:SetJustifyH("CENTER")
    pc:SetTextColor(0.75, 0.72, 0.67)
    w.progressCount = pc

end

local function buildDrawerPair(f, w)
    local M = media()

    local cb = CreateFrame("Button", nil, f)
    cb:SetSize(32, 72)
    -- The rounded window's fill is translucent, so a tab tucked under its edge would show
    -- through inside the frame: it sits flush with the edge instead.
    cb:SetPoint("LEFT", f, "RIGHT", peer("SidePanel") and 0 or -3, 0)
    -- Sink any overlap beneath the catalogue chrome while leaving the exposed portion clickable.
    cb:SetFrameLevel(math.max(0, f:GetFrameLevel() - 1))
    local ci = cb:CreateTexture(nil, "ARTWORK")
    SheetTexture(ci, M .. "drawer-close.tga")
    ci:SetAllPoints(cb)
    addHover(cb, M .. "drawer-close.tga")
    w.collapseBtn = cb

    -- The drawer tab lives on UIParent (a child of the hidden panel would not render). Keep its
    -- opener on a screen edge so dragging the catalogue never drags the affordance with it; the
    -- catalogue itself remains independently movable and persisted.
    local dw = CreateFrame("Button", "EpsilonEditModeCatalogueDrawer", UIParent)
    dw:SetFrameStrata("HIGH")
    dw:SetClampedToScreen(true)
    dw:SetMovable(true)
    local di = dw:CreateTexture(nil, "ARTWORK")
    di:SetAllPoints(dw)
    dw.DrawerArt = di
    addHover(dw, M .. "drawer-open.tga")
    restoreDrawerPosition(dw)
    dw:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    dw:RegisterForDrag("LeftButton")
    dw:SetScript("OnMouseDown", function(s, button)
        if button == "LeftButton" then s.drawerDragged = false end
    end)
    dw:SetScript("OnDragStart", function(s)
        s.drawerDragged = true
        local scale = UIParent:GetEffectiveScale()
        s:SetScript("OnUpdate", function(self)
            local x, y = GetCursorPosition()
            if not (x and y) then return end
            drawerFollowCursor(self, x / scale, y / scale)
        end)
        GameTooltip:Hide()
    end)
    dw:SetScript("OnDragStop", function(s)
        s:SetScript("OnUpdate", nil)
        saveDrawerPosition(s)
    end)
    dw:SetScript("OnEnter", function(s)
        GameTooltip:SetOwner(s, (DRAWER_ART[s.drawerEdge] or DRAWER_ART.LEFT).tooltip)
        GameTooltip:SetText("Open Catalogue", 1, 1, 1)
        GameTooltip:AddLine("Right-click: Open Edit Mode.", 1, 1, 1)
        GameTooltip:Show()
    end)
    dw:SetScript("OnLeave", function() GameTooltip:Hide() end)
    dw:Hide()
    w.drawer = dw

    attachFade(f)
    attachFade(dw)
end

-- ==========================================================================================
-- Show / hide
-- ==========================================================================================
function Panel.IsOpen()
    return ((panel and panel:IsShown()) or (drawer and drawer:IsShown())) and true or false
end

local function notifyOpenChanged()
    local open = Panel.IsOpen()
    local p = pdb()
    if p then p.open = open end
    EditMode.Cat.Fire("CATALOGUE_OPEN_CHANGED", open)
end

local function showPanel()
    drawer:Hide()
    capFrameLevel()
    showFaded(panel)
    ensureData()
    EditMode.Cat.Fire("PANEL_SHOWN")   -- Grid re-binds cells whose scenes were released on hide
    notifyOpenChanged()
end

local function showDrawer()
    panel:Hide()
    capFrameLevel()
    showFaded(drawer)
    notifyOpenChanged()
end

-- Tile input check -------------------------------------------------------------------------
-- Twice the tiles stopped showing tooltips and taking clicks until
-- the window was collapsed and opened again. Neither case was reproduced. A tile under the
-- pointer must have the mouse: when one of the window's own layers has it instead, the layers
-- are repaired, and reopened if that does not take. An invisible frame found holding the mouse
-- over a tile is recorded once a session, by name, in the Edit Mode logs; a menu or dialog the
-- player can see over the grid is expected and left alone.
-- While the mouse moves fast the client can fall behind on mouse messages, and its mouse focus
-- then trails the pointer by up to half a second. A tile counts as covered only
-- once the pointer has rested on it that long with the focus still elsewhere.
local INPUT_CHECK_INTERVAL, INPUT_REOPEN_LIMIT = 0.15, 2
local INPUT_REST_SECONDS, INPUT_REST_DISTANCE = 0.5, 3
local inputCheckAt, inputRepairedAt, inputReopenedAt, inputReopens = 0, nil, nil, 0
local restTile, restX, restY, restSince
local inputNotes = {}

local function tileOf(frame)
    for _ = 1, 4 do
        if not frame then return nil end
        if frame.egCatalogueTile then return frame end
        frame = frame.GetParent and frame:GetParent()
    end
end

local function describeFrame(frame)
    local name
    if frame.GetDebugName then
        local ok, value = pcall(frame.GetDebugName, frame)
        if ok and type(value) == "string" and value ~= "" then name = value end
    end
    if not name and frame.GetName then name = frame:GetName() end
    local width, height = frame:GetSize()
    local alpha = frame.GetEffectiveAlpha and frame:GetEffectiveAlpha()
    return ("%s (%s level %s, alpha %s, %sx%s)"):format(tostring(name or "an unnamed frame"),
        tostring(frame:GetFrameStrata()), tostring(frame:GetFrameLevel()),
        alpha and ("%.2f"):format(alpha) or "?", tostring(math.floor((width or 0) + .5)),
        tostring(math.floor((height or 0) + .5)))
end

local function recordInput(key, text)
    if inputNotes[key] then return end
    inputNotes[key] = true
    local native = _G.EpsilonEditMode_FrameDiagnostics
    if type(native) == "function" then pcall(native, 1, "catalogue", text) end
    local editor = EditMode.GetEditor and EditMode.GetEditor()
    local log = editor and editor.OperationLog
    if log and type(log.Add) == "function" then pcall(log.Add, "warning", "Catalogue", text) end
end

-- The window's own frames that sit under its tiles: the body and its blocker, the text and
-- wheel layers, and the tile's own ancestors (container, scroll box, scroll target, row).
local function ownLayer(frame, tile)
    if frame == panel or frame == blocker or frame == overlay then return true end
    if container and frame == container.PreviewWheelScope then return true end
    local parent = tile:GetParent()
    while parent and parent ~= panel do
        if parent == frame then return true end
        parent = parent:GetParent()
    end
    return false
end

-- True once the pointer has stayed on this tile, within a few pixels, for INPUT_REST_SECONDS.
local function restingOn(tile, now)
    local x, y
    if GetCursorPosition then x, y = GetCursorPosition() end
    x, y = tonumber(x) or 0, tonumber(y) or 0
    if tile ~= restTile or math.abs(x - restX) > INPUT_REST_DISTANCE or math.abs(y - restY) > INPUT_REST_DISTANCE then
        restTile, restX, restY, restSince = tile, x, y, now
        return false
    end
    return now - restSince >= INPUT_REST_SECONDS
end

local function visibleAlpha(frame)
    local alpha = frame.GetEffectiveAlpha and frame:GetEffectiveAlpha()
    return type(alpha) ~= "number" or alpha >= .05
end

function Panel.CheckTileInput()
    if not (panel and panel:IsVisible()) or resizing or not GetMouseFocus then restTile = nil; return end
    local focus = GetMouseFocus()
    -- A forbidden frame, such as the Shop's, refuses the method calls below.
    if focus and focus.IsForbidden and focus:IsForbidden() then restTile = nil; return end
    if tileOf(focus) then restTile = nil; return end
    local now = GetTime()
    if now < inputCheckAt then return end
    inputCheckAt = now + INPUT_CHECK_INTERVAL
    -- A held button belongs to the press that started it, and mouselook has no pointer.
    if (IsMouseButtonDown and (IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton")))
        or (IsMouselooking and IsMouselooking()) then restTile = nil; return end
    local grid = peer("Grid")
    local tile = grid and grid.TileUnderCursor and grid.TileUnderCursor()
    if not tile then restTile = nil; return end
    if not restingOn(tile, now) then return end
    local what = focus and describeFrame(focus) or "no frame"
    if focus and focus ~= WorldFrame and not ownLayer(focus, tile) then
        -- A menu, dialog or tooltip the player can see over the grid is expected. An invisible
        -- one is named once for each named window, not once for every row of a menu.
        if visibleAlpha(focus) then return end
        local owner = focus
        for _ = 1, 8 do
            if owner:GetName() or not owner:GetParent() then break end
            owner = owner:GetParent()
        end
        recordInput(owner, "A tile under the pointer did not have the mouse: " .. what .. " had it.")
        return
    end
    -- One of the window's own layers, or nothing at all, took the mouse from the tile.
    local detail = ("A tile under the pointer did not have the mouse: %s had it, and the tile was %s.")
        :format(what, describeFrame(tile))
    if inputRepairedAt and now - inputRepairedAt < 2 then
        -- Give the repair a moment to take, and never reopen in a loop.
        if now - inputRepairedAt < .3 or inputReopens >= INPUT_REOPEN_LIMIT
            or (inputReopenedAt and now - inputReopenedAt < 10) then return end
        -- The level repair did not take. Reopen the window, as collapsing and opening it does.
        inputReopenedAt, inputReopens = now, inputReopens + 1
        recordInput("reopen", detail .. " Repairing its levels did not help, so the Catalogue was reopened.")
        panel:Hide()
        EditMode.Cat.Fire("PANEL_HIDDEN")
        showPanel()
        return
    end
    inputRepairedAt = now
    capFrameLevel()
    recordInput("repair:" .. tostring(focus), detail .. " The Catalogue's levels were repaired.")
end

-- The panel reference is published only after the whole chrome exists. Every other entry point
-- in this file -- and every peer reaching in through GetFrame / panel.OptionsContainer -- treats
-- a non-nil `panel` as "fully built", so an error part-way through construction must leave the
-- file-locals untouched: Create then still reports unbuilt and a later show retries, instead of
-- latching a half-built panel that can never be repaired.
function Panel.Create()
    if panel then return panel end
    if peer("SidePanel") then
        METRICS.W, METRICS.HEADER_A, METRICS.HEADER_TOTAL = METRICS.DEFAULT_W, 36, 36
        METRICS.CONT_TOP, METRICS.CONT_LEFT, METRICS.CONT_RIGHT, METRICS.CONT_BOTTOM = 108, METRICS.SIDE_W + METRICS.SIDE_LANE + 17, 12, 110
        -- The grid's wheel scope starts just right of the sidebar's scrollbar lane.
        METRICS.DIVIDER_CX = METRICS.SIDE_W + METRICS.SIDE_LANE + 8
    end
    local f = CreateFrame("Frame", "EpsilonEditModeCatalogue", UIParent)
    f:SetSize(METRICS.W, METRICS.H)
    f:SetFrameStrata("HIGH")   -- deliberately NOT SetToplevel: it would raise the panel
                               -- over EpsilonEditModeEditBar on every click
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:Hide()
    restorePosition(f)

    local w = {}
    buildChrome(f, w)
    buildContainer(f, w)
    buildDrawerPair(f, w)
    Panel.AddResizeHandle(f)

    w.collapseBtn:SetScript("OnClick", function()
        if EditMode.UISound then EditMode.UISound("catalogueCollapse", 857) elseif PlaySound then PlaySound(857) end
        setCollapsed(true)
        panel:Hide()
        EditMode.Cat.Fire("PANEL_HIDDEN")   -- collapsed == invisible grid: release the scenes
        showDrawer()
    end)
    w.drawer:SetScript("OnClick", function(s, mouseButton)
        if mouseButton == "RightButton" then
            local editor = EditMode.GetEditor()
            if editor and type(editor.SetEditMode) == "function" then
                editor.SetEditMode(true)
            else
                EditMode.Feedback.Info("Enable Epsilon Edit Mode to use this shortcut.")
            end
            return
        end
        if s.drawerDragged then return end
        if EditMode.UISound then EditMode.UISound("catalogueExpand", 856) elseif PlaySound then PlaySound(856) end
        setCollapsed(false)
        showPanel()
    end)

    container, blocker, overlay         = w.container, w.blocker, w.overlay
    body                               = w.body
    drawer, collapseBtn                 = w.drawer, w.collapseBtn
    catText, catTotal                   = w.catText, w.catTotal
    emptyText, progressFrame, progressText = w.emptyText, w.progressFrame, w.progressText
    progressCount, progressBar = w.progressCount, w.progressBar
    progressSpark, progressGlow = w.progressSpark, w.progressGlow
    panel = f                           -- published last, once all of the above is real
    -- Other UI can raise a parent while this window stays open. Repair explicit
    -- child levels before they leave controls underneath the mouse-enabled body.
    -- A stable window performs only one level comparison per frame.
    f:HookScript("OnUpdate", function()
        if f:GetFrameLevel() ~= syncedPanelLevel then syncOverlayLevel() end
        Panel.CheckTileInput()
    end)

    if peer("SidePanel") then
        local p = pdb()
        syncTileSize()
        f:SetSize(Panel.SnapWidth(p and p.width), tonumber(p and p.height) or METRICS.H)
        f:HookScript("OnSizeChanged", function() local side = peer("SidePanel"); if side and side.Layout then side.Layout() end end)
        container:HookScript("OnSizeChanged", queueRowFit)
        f:HookScript("OnShow", queueRowFit)
        queueRowFit()
    end
    Panel.SetEditorLayout(editorLayout)
    Panel.UpdateHeader()
    return panel
end

function Panel.ShowForEditMode()
    Panel.Create()
    if isCollapsed() then showDrawer() else showPanel() end
end

function Panel.HideAll()
    if not panel then return end
    local wasShown = panel:IsShown()
    if CloseDropDownMenus then CloseDropDownMenus() end
    panel:Hide()
    drawer:Hide()
    if wasShown then EditMode.Cat.Fire("PANEL_HIDDEN") end
    notifyOpenChanged()
end

-- Opening needs DirectX 11 (GraphicsApi.lua); the offer to switch takes the place of the window.
local function needsDirectX11()
    return type(EditMode.OfferDirectX11) == "function" and EditMode.OfferDirectX11("catalogue")
end

function Panel.Toggle()
    if not Panel.IsOpen() and needsDirectX11() then return end
    Panel.Create()
    if Panel.IsOpen() then Panel.HideAll() else Panel.ShowForEditMode() end
end

-- A dock click requests the catalogue contents, even when its saved state is a
-- collapsed drawer. The standalone tray keeps Toggle's original behavior.
function Panel.ToggleExpanded()
    if not Panel.IsShown() and needsDirectX11() then return end
    Panel.Create()
    if panel:IsShown() then Panel.HideAll()
    else setCollapsed(false);showPanel() end
end

function Panel.IsShown()
    return (panel and panel:IsShown()) and true or false
end

function Panel.GetFrame() return panel end
function Panel.GetCollapseButton() return collapseBtn end

function Panel.AnchorPreviewWheelScope(scope)
    if not panel then return end
    -- Include the header and outer padding, stopping at the folder divider and
    -- category strip so their own scrolling remains independent.
    scope:ClearAllPoints()
    scope:SetPoint("TOPLEFT", panel, "TOPLEFT", METRICS.DIVIDER_CX + CHROME_INSET, -METRICS.HEADER_TOTAL)
    scope:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -CHROME_INSET, peer("SidePanel") and METRICS.CONT_BOTTOM or CHROME_INSET)
end



-- ==========================================================================================
-- Header / empty state / progress
-- ==========================================================================================
-- A query table is recognised by its named fields; anything else table-shaped is treated as a
-- results array, so Wiring may route RESULTS_UPDATED(results, generation) straight in. Passing
-- both explicitly is the fixture path -- UpdateHeader never needs a live Searcher.
local function isQuery(t)
    return type(t) == "table" and (t.text ~= nil or t.cat ~= nil or t.sub ~= nil
        or t.sort ~= nil or t.favoritesOnly ~= nil or t.mode ~= nil
        or t.workspace ~= nil or t.collectionId ~= nil)
end

local function emptyMessage(q)
    local blankText = (q.text == nil or q.text == "")
    if q.mode == "collections" then
        if not blankText or q.favoritesOnly then return "No results" end
        if q.collectionId then return "This collection is empty" end
        return "No collected objects"
    end
    local allFocus  = (q.cat == nil or q.cat == allId())
    if q.favoritesOnly and blankText and allFocus then return "No favorites yet" end
    return "No results"
end

-- Scope suffix. The tree pane is the primary "where am I"; this line is the secondary, and it
-- shares its row with the count, so anything deeper than two segments is elided to the tail --
-- the leaf and its parent are the only part that is ever read. ASCII dots, never an ellipsis
-- glyph. Folders' pathless bucket carries a sentinel path that must never reach the screen.
local UNFILED_SCOPE = "\1unfiled/"
local function scopeLabel(scope)
    if scope:sub(1, #UNFILED_SCOPE) == UNFILED_SCOPE then
        local tail = scope:sub(#UNFILED_SCOPE + 1)
        return tail == "" and "Epsilon" or ("Epsilon/" .. tail)
    end
    local segs = {}
    for s in scope:gmatch("[^/]+") do segs[#segs + 1] = s end
    local n = #segs
    if n > 2 then return ".../" .. segs[n - 1] .. "/" .. segs[n] .. "/" end
    return scope
end

-- The loading bar explains an empty page and nothing else. Tiles already on screen, including
-- tiles whose previews are still loading, keep the normal header: the bar never covers them.
-- A report waits briefly before the bar appears, so a quick search never flashes it.
local PROGRESS_SHOW_DELAY = 0.25
local pendingProgress
-- A wait begins with the first report over an empty page and ends when the report is cleared
-- or tiles arrive. A build reports on every frame, so the delay counts from the start of the
-- wait, never from the latest report.
local progressWaiting = false
local progressWait = 0
local progressTimerQueued = false

local function hideProgressBar()
    if not building then return end
    building = false
    progressFrame:Hide()
    catText:Show()
    catTotal:Show()
    setGridHeaderShown(not peer("SidePanel"))
end

local function paintProgress(done, total, label)
    local bar = progressBar
    local counted = total > 0
    local fraction = counted and math.max(0, math.min(1, done / total)) or 0
    -- A bar that appears starts empty. While it stays up it never moves back: a new stage (a new
    -- label, a switch between counted and uncounted, or a count that starts again) begins
    -- where the bar already is and takes a share of the room left (progressStageTarget).
    if not building then
        bar.egDisplay = 0
        bar.egStageLabel = nil
        bar:SetValue(0)
        positionProgressSpark(0)
    end
    local stageLabel = label or PROGRESS_LABEL
    if not building or bar.egStageLabel ~= stageLabel or bar.egIndeterminate ~= not counted
        or (counted and fraction < (tonumber(bar.egStageFraction) or 0)) then
        bar.egStageBase = tonumber(bar.egDisplay) or 0
        bar.egStageElapsed = 0
        bar.egStageLabel = stageLabel
    end
    -- A native worker does not expose a row count while binding views or building search
    -- postings; such a stage creeps forward instead of showing a made-up count.
    bar.egIndeterminate = not counted
    bar.egStageFraction = fraction
    bar.egTotal = total
    bar.egTarget = progressStageTarget(bar)
    progressText:SetText(label or PROGRESS_LABEL)
    progressCount:SetText(total > 0 and (fmtCount(done) .. " / " .. fmtCount(total)) or "Please wait...")
    building = true
    progressFrame:Show()
    emptyText:Hide()
    catText:Hide()
    catTotal:Hide()
    setGridHeaderShown(false)
end

-- Tiles on screen are the grid's published results, which can trail the latest search.
local function tileCount()
    local g = peer("Grid")
    if g and type(g.GetResults) == "function" then
        local ok, r = pcall(g.GetResults)
        if ok and type(r) == "table" then
            local R = peer("QueryResults")
            return R and R.Count(r) or #r
        end
    end
    return resultCount() or 0
end

-- One timer at a time, never restarted by a newer report. When it fires it shows the latest
-- report, unless a new wait began after it was queued: that wait gets a full delay of its own.
local function queueProgressShow()
    if progressTimerQueued then return end
    progressTimerQueued = true
    local wait = progressWait
    C_Timer.After(PROGRESS_SHOW_DELAY, function()
        progressTimerQueued = false
        local current = pendingProgress
        if not current or not progressWaiting or building or not Panel.IsShown()
            or tileCount() > 0 then return end
        if wait ~= progressWait then queueProgressShow(); return end
        paintProgress(current[1], current[2], current[3])
    end)
end

local function endProgressWait()
    progressWaiting = false
    hideProgressBar()
end

local function refreshProgress()
    local report = pendingProgress
    if not report or tileCount() > 0 then endProgressWait(); return end
    if building then paintProgress(report[1], report[2], report[3]); return end
    if not progressWaiting then
        progressWaiting = true
        progressWait = progressWait + 1
    end
    queueProgressShow()
end

function Panel.UpdateHeader(a, b)
    if not panel then return end

    local q, count
    if isQuery(a) then
        q, count = a, tonumber(b)
    elseif type(a) == "table" then
        local R = peer("QueryResults")
        count = R and R.Count(a) or #a
    elseif a ~= nil then
        count = tonumber(a)
    end
    q = q or query() or {}
    count = count or resultCount() or 0
    if pendingProgress then refreshProgress() end

    local cat = q.cat
    local text = q.favoritesOnly and "Favorites" or q.mode == "collections" and collectionPath(q.collectionId)
        or pathString(cat, q.sub)
    local scope = scopePath()
    if scope ~= "" then
        text = text .. " |cffa8a8a8in " .. scopeLabel(scope) .. "|r"
    end
    catText:SetText(text)
    catText:SetTextColor(GOLD_R, GOLD_G, GOLD_B)
    if not building then catText:Show() end

    catTotal:SetText(SheetEscape(media() .. "chest-icon.tga", 16, 16) .. " " .. fmtCount(count))
    catTotal:SetTextColor(GOLD_R, GOLD_G, GOLD_B)
    if peer("SidePanel") then catText:Hide(); catTotal:Hide(); setGridHeaderShown(false) end

    -- An empty grid is indistinguishable from a broken one without this line -- but it must
    -- never accuse an index that simply has not finished building.
    if building or pendingProgress or count > 0 or not dataReady() then
        emptyText:Hide()
    else
        emptyText:SetText(emptyMessage(q))
        emptyText:Show()
    end
end

function Panel.SetProgress(done, total, label)
    if not panel then return end
    if done == nil or total == nil then
        pendingProgress = nil
        endProgressWait()
        Panel.UpdateHeader()
        setGridHeaderShown(not peer("SidePanel"))
        return
    end
    pendingProgress = { tonumber(done) or 0, tonumber(total) or 0, label }
    refreshProgress()
    if not building then emptyText:Hide() end
end

function Panel.SetPreparationError(reason)
    if not panel then return end
    Panel.SetProgress(nil, nil)
    emptyText:SetText("The Catalogue couldn't load. Close it and open it again.")
    emptyText:Show()
end

-- Wiring routes SPAWN_* here. Only failures need user-facing feedback; sent and unconfirmed
-- events retain their existing cell styling and diagnostic-log behavior.
function Panel.SpawnFeedback(kind, msg)
    if kind == "FAILED" then
        local feedback = EditMode and EditMode.Feedback
        if feedback and type(feedback.Error) == "function" then
            if type(msg) == "string" and msg ~= "" and EditMode.PlainReason then
                msg = EditMode.PlainReason(msg, { action = "Create" })
            end
            feedback.Error((type(msg) == "string" and msg ~= "" and msg) or "Couldn't spawn that object.")
        end
    end
end

EditMode.Cat.Panel = Panel
