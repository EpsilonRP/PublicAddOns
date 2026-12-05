local ADDON, EditMode = ...
-- Packed images are drawn from their sprite sheet (Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = EditMode.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
-- Catalogue grid: a WowScrollBoxList linear view whose elements are ROWS of cells.
--
-- 9.2.7 has no grid view (CreateScrollBoxListGridView does not exist) and no 2-argument
-- SetElementInitializer, so the only working shape is a linear list where each element
-- describes one row -- { first = k } meaning results[k .. k+cols-1] -- and the row
-- initializer lays out `cols` pooled cells across it.
--
-- The construction below is the recipe proven on this client, copied from
-- Epsilon_Map\Features\FeatureMixin.lua:396-441 and EpsilonLib\Modules\GossipEditor.lua:240-422:
-- "Frame"/"WowScrollBoxList", CreateScrollBoxListLinearView, 3-arg SetElementInitializer,
-- SetView AFTER the initializer, CreateDataProvider, and -- the one that would hard-error if
-- guessed -- CreateFrame("EventFrame", ..., "MinimalScrollBar"). Every method NOT exercised by
-- those two files is probed with type(x) == "function" before use and has a fallback.

local Grid = {}
local FrozenTiles = EditMode.Cat and EditMode.Cat.FrozenTiles

-- Metrics (spec rows 23-25) ----------------------------------------------------------------
local EXTENT     = 97     -- row height
local SPACING    = 10     -- + extent = the retail 107 row pitch
local ROW_PITCH  = EXTENT + SPACING
local CELL_PITCH = 102    -- legacy cell 97 + 5 gutter
local COLUMN_GAP = 5
local CELL_SCALE = 1
local BAR_LANE   = 23     -- container width reserved for the scroll bar
local BAR_GAP    = 5
local HEADER_OFF = -28    -- top offset while the header texts are shown

local container, scrollBox, scrollView, scrollBar, dataProvider
local cols = 5
local rows = {}                       -- every row frame the view has ever initialized
local currentResults, currentGeneration = {}, nil
local headerShown = true
local probes = {}
local resizePending
local preserveNextResults = false
local metricsFirstRecord
local gridDriver
local catalogueVisible
function Grid.GetCols() return cols end
function Grid.GetRowMetrics() return EXTENT, SPACING end
function Grid.GetViewportHeight()
    local h = scrollBox and scrollBox:GetHeight() or 0
    if not h or h <= 0 then h = 540 end
    return h
end
function Grid.GetScrollBox() return scrollBox end

local function ComputeCols()
    local w = scrollBox and scrollBox:GetWidth() or 0
    if not w or w <= 0 then w = ((container and container:GetWidth()) or 533) - BAR_LANE end
    return math.max(1, math.floor((w + COLUMN_GAP + .001) / CELL_PITCH))
end

-- The viewport is sized to WHOLE ROWS. N rows occupy N*97 + (N-1)*10 = N*ROW_PITCH - SPACING;
-- at the panel's natural 540px that is 525 for five rows, and the leftover 15px was parking a
-- sliver of row six against the bottom edge. Trimming the box to the exact fit removes the
-- sliver outright rather than hiding it.
local function ApplyAnchors()
    if not scrollBox then return end
    local topOff = headerShown and HEADER_OFF or 0
    local avail = (container and container:GetHeight() or 0) + topOff   -- topOff is negative
    local height = avail
    if EditMode.Cat.SidePanel then
        local P = EditMode.Cat.Panel
        if P and P.IsResizing and P.IsResizing() and avail >= EXTENT then
            -- Preview the same complete rows that the window will retain on
            -- release. Leave the discarded space empty while the handle moves.
            local n = math.max(1, math.floor((avail + SPACING + .001) / ROW_PITCH))
            height = n * ROW_PITCH - SPACING
        end
    elseif avail > ROW_PITCH then
        local n = math.max(1, math.floor((avail + SPACING) / ROW_PITCH))
        height = n * ROW_PITCH - SPACING
    end
    -- Update stable corners in place. Clearing an anchor-sized viewport first
    -- can momentarily collapse its range and retire otherwise visible rows.
    scrollBox:SetPoint("TOPLEFT", container, "TOPLEFT", 0, topOff)
    scrollBox:SetPoint("TOPRIGHT", container, "TOPRIGHT", -BAR_LANE, topOff)
    scrollBox:SetHeight(math.max(0, height))
    if scrollBar then
        scrollBar:ClearAllPoints()
        scrollBar:SetPoint("TOPLEFT", scrollBox, "TOPRIGHT", BAR_GAP, 0)
        scrollBar:SetPoint("BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", BAR_GAP, 0)
    end
end

function Grid.RefreshLayout() ApplyAnchors() end

-- ========================================================================================
-- Row element: cells acquired on first init, rebound on every later init
-- ========================================================================================
local function ReleaseRowCells(row)
    local C = EditMode.Cat and EditMode.Cat.Cell
    if not (row.egCells and C) then return end
    for j = #row.egCells, 1, -1 do
        C.Release(row.egCells[j])
        row.egCells[j] = nil
    end
end

-- Resize and result updates can retire rows before their replacements bind.
-- Keep a short lease on their exact cells so surviving objects move with the
-- layout without clearing loaded actors or pending model loads.
local reflowCells
local function FinishReflow()
    local saved = reflowCells
    reflowCells = nil
    if not saved then return end
    local C = EditMode.Cat.Cell
    for _, list in pairs(saved.records) do
        for _, cell in ipairs(list) do C.Release(cell) end
    end
end
local function RetainLayoutCells()
    if not reflowCells then reflowCells = { records = {}, bound = true } end
    return reflowCells
end
local function ParkRowCells(row)
    local saved = RetainLayoutCells()
    local C = EditMode.Cat.Cell
    for _, cell in ipairs(row.egCells or {}) do
        if cell.recordIdx then
            local list = saved.records[cell.recordIdx] or {}
            saved.records[cell.recordIdx] = list
            list[#list + 1] = cell
            cell:Hide()
            cell:SetParent(scrollBox)
            cell:ClearAllPoints()
        else C.Release(cell) end
    end
    row.egCells = {}
end
local function BeginReflow()
    local saved = RetainLayoutCells()
    saved.bound = false
    for _, row in ipairs(rows) do ParkRowCells(row) end
    return saved
end
local function TakeReflowCell(record)
    local list = reflowCells and reflowCells.records[record]
    return list and table.remove(list)
end
local function FinishReflowAfterLayout(saved)
    if not saved or saved.cleanupPending then return end
    saved.cleanupPending = true
    local tries = 0
    local function finish()
        if reflowCells ~= saved then return end
        tries = tries + 1
        -- Range callbacks can run halfway through replacing anchors. Wait for
        -- the deferred column update as well, with bounded cleanup if the view
        -- never binds again or closes. Only unclaimed cells are released.
        if not scrollBox:IsVisible() or tries >= 8 or not resizePending and saved.bound then
            FinishReflow()
        else C_Timer.After(0, finish) end
    end
    C_Timer.After(0, finish)
end

local function InitRow(row, elementData)
    local C = EditMode.Cat and EditMode.Cat.Cell
    if not C then return end
    if not row.egRegistered then
        row.egRegistered = true
        rows[#rows + 1] = row
    end
    row.egData  = elementData
    if reflowCells then reflowCells.bound = true end
    row.egCells = row.egCells or {}

    local first = (elementData and elementData.first) or 1
    for j = 1, cols do
        -- Folder entries are tables; object entries are exact record indices,
        -- so display aliases of the same FileID retain distinct cells.
        local it = currentResults and currentResults[first + j - 1]
        local cell = row.egCells[j]
        if not cell then
            cell = (type(it) == "number" and TakeReflowCell(it)) or C.Acquire(row)
            -- A grid tile's pick follows the grid's view (Interactables.ForCell).
            cell.egGridCell = true
            cell:SetParent(row)
            cell:SetScale(CELL_SCALE)
            cell:ClearAllPoints()
            cell:SetPoint("LEFT", row, "LEFT", (j - 1) * CELL_PITCH / CELL_SCALE, 0)
            row.egCells[j] = cell
        end
        if type(it) == "table" then
            cell:Show()
            C.SetFolder(cell, it)
        elseif it then
            cell:Show()
            C.SetRecord(cell, it)
        else
            C.SetRecord(cell, nil)      -- short last row: blank AND release the scene
            cell:Hide()
        end
    end
    -- column count shrank: hand the surplus cells back
    for j = #row.egCells, cols + 1, -1 do
        C.Release(row.egCells[j])
        row.egCells[j] = nil
    end
end

local function ResetRow(row)
    if reflowCells then ParkRowCells(row) else ReleaseRowCells(row) end
    row.egData = nil
end

-- A row frame the view retired back into its pool keeps holding cells (and therefore
-- ModelScenes) unless the view supports a resetter. Sweeping the hidden rows after every
-- provider swap is what keeps the scene budget honest on the builds where it does not.
local function ReleaseHiddenRows()
    if probes.elementResetter then return end
    for i = 1, #rows do
        local row = rows[i]
        if not row:IsShown() then ReleaseRowCells(row) end
    end
end

-- Run once now and once next frame: the box may defer its layout pass, in which case the rows
-- it is about to retire are still shown at the moment SetDataProvider returns.
local function SweepHiddenRows()
    if probes.elementResetter then return end
    ReleaseHiddenRows()
    C_Timer.After(0, ReleaseHiddenRows)
end

-- ========================================================================================
-- Scroll position (retain across a same-generation rebuild)
-- ========================================================================================
-- ========================================================================================
-- Scene clipping
--   SetClipsChildren keeps TEXTURES inside the viewport but does NOT clip ModelScene: 3D
--   rendering bypasses the scissor rect on this client, so the partially-scrolled row at the
--   top/bottom edge draws its models straight through the panel border (and over the world).
--   Nothing can clip them, so a scene that is not FULLY inside the viewport is hidden -- the
--   cell keeps its background, and the model reappears the moment the row scrolls clear.
-- ========================================================================================
-- ========================================================================================
-- Row snapping
--   The wheel handler moves in exact ROW_PITCH steps, but dragging the scroll bar scrolls
--   CONTINUOUSLY: rows come to rest at fractional offsets, so cells sit half in and half out
--   of the viewport (which is also what put models over the frame edge). Snapping the box back
--   to the nearest whole row after any un-aligned scroll gives the bar the wheel's behaviour --
--   the rows shown change, the cells never come to rest off-grid.
-- ========================================================================================
-- WHY THIS IS NOT JUST ScrollToOffset: the wheel is quantized by SetPanExtent, which the box
-- applies to WHEEL input only, so the bar (drag, track click, step buttons) kept scrolling
-- continuously and parked rows at fractional offsets. Snapping has to work on whatever scroll
-- API this client actually exposes, so it runs in two tiers -- offsets when the box has them,
-- otherwise percentages converted through the content/viewport span -- and it is checked EVERY
-- frame while the panel is up, not on a throttle, because a fractional rest position is visible
-- for exactly as long as it is allowed to exist.
local snapGuard, snapTried
local function SnapSpan()
    -- Scrollable span in pixels: total content height minus the viewport. Derived from the row
    -- count rather than asked for, because the range getters are the very APIs in doubt here.
    local n = dataProvider and dataProvider.GetSize and dataProvider:GetSize()
    if not n then n = math.ceil(#(currentResults or {}) / math.max(1, cols)) end
    local content = n * ROW_PITCH - SPACING
    local view = scrollBox:GetHeight() or 0
    local span = content - view
    if not span or span <= 0 then return nil end
    return span
end

local function SnapToRow()
    if snapGuard then return end
    if not scrollBox then return end

    -- Tier 1: real pixel offsets.
    if probes.derivedOffset and probes.scrollToOffset then
        local off = scrollBox:GetDerivedScrollOffset()
        if not off then return end
        local target = math.floor(off / ROW_PITCH + 0.5) * ROW_PITCH
        if target < 0 then target = 0 end
        if math.abs(off - target) <= 0.5 then snapTried = nil; return end
        -- The end of the list is not necessarily row-aligned: once the box has clamped a target
        -- it cannot reach, re-issuing it every tick would fight the user's drag forever.
        if snapTried == target then return end
        snapTried = target
        snapGuard = true
        pcall(scrollBox.ScrollToOffset, scrollBox, target, EXTENT, 0, true)
        snapGuard = false
        return
    end

    -- Tier 2: percentage only. Convert to pixels through the span, quantize, convert back.
    if probes.scrollPercentage then
        local span = SnapSpan()
        if not span then return end
        local ok, pct = pcall(scrollBox.GetScrollPercentage, scrollBox)
        if not ok or not pct then return end
        local off = pct * span
        local target = math.floor(off / ROW_PITCH + 0.5) * ROW_PITCH
        if target < 0 then target = 0 end
        if target > span then target = span end
        if math.abs(off - target) <= 0.5 then snapTried = nil; return end
        local tp = target / span
        if snapTried == tp then return end
        snapTried = tp
        snapGuard = true
        pcall(scrollBox.SetScrollPercentage, scrollBox, tp)
        snapGuard = false
    end
end

-- ========================================================================================
-- Scroll quantizer (the actual fix for the scroll BAR)
--   Snapping AFTER the fact cannot win a drag: while the thumb is held the bar re-sets the
--   position every frame, so a reactive snap lands and is immediately overwritten -- the rows
--   just wobble around the grid line and the user sees permanently partial cells. The bar has
--   to be quantized AT THE SOURCE, so the box is never given an off-grid value in the first
--   place: every scroll setter on the instance is wrapped, the requested position is rounded to
--   a whole row, and the original is called with that. Wheel, thumb drag, track click and the
--   step buttons all funnel through these setters, so all four inherit the wheel's behaviour.
-- ========================================================================================
local quantGuard = false

local function QuantizePct(pct)
    local span = SnapSpan()
    if not (span and span > 0) or type(pct) ~= "number" then return pct end
    local target = math.floor((pct * span) / ROW_PITCH + 0.5) * ROW_PITCH
    if target < 0 then target = 0 elseif target > span then target = span end
    return target / span
end

local function QuantizeOffset(off)
    if type(off) ~= "number" then return off end
    local target = math.floor(off / ROW_PITCH + 0.5) * ROW_PITCH
    if target < 0 then target = 0 end
    local span = SnapSpan()
    if span and target > span then target = span end
    return target
end

local function InstallQuantizer()
    if not scrollBox or scrollBox.egQuantized then return end
    scrollBox.egQuantized = true
    -- Wrapped on the INSTANCE, never on the shared mixin: another addon's scroll boxes must be
    -- left alone. The guard stops a setter that internally calls its sibling from re-rounding.
    local names = { "SetScrollPercentage", "ScrollToOffset", "SetScrollTargetOffset" }
    for _, name in ipairs(names) do
        local orig = scrollBox[name]
        if type(orig) == "function" then
            scrollBox[name] = function(self, v, ...)
                if quantGuard then return orig(self, v, ...) end
                quantGuard = true
                local q = (name == "SetScrollPercentage") and QuantizePct(v) or QuantizeOffset(v)
                quantGuard = false
                return orig(self, q, ...)
            end
            probes.quantized = (probes.quantized and (probes.quantized .. "+") or "") .. name
        end
    end
end

-- Frame coordinates are expressed in each frame's effective scale. Compare in
-- physical pixels so a scaled cell cannot be admitted using another frame's units.
local function FinitePreviewCoordinate(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function PreviewBounds(frame)
    local scale = frame:GetEffectiveScale()
    local left, right = frame:GetLeft(), frame:GetRight()
    local top, bottom = frame:GetTop(), frame:GetBottom()
    if not (FinitePreviewCoordinate(scale) and scale > 0) then return end
    -- FrameXML temporarily clears row anchors inside its size handler. Missing
    -- positions differ from invalid/nonfinite geometry and can use our row layout.
    if left == nil or right == nil or top == nil or bottom == nil then
        if (left == nil or FinitePreviewCoordinate(left)) and (right == nil or FinitePreviewCoordinate(right))
            and (top == nil or FinitePreviewCoordinate(top)) and (bottom == nil or FinitePreviewCoordinate(bottom)) then
            return nil, nil, nil, nil, true
        end
        return
    end
    if not (FinitePreviewCoordinate(left) and FinitePreviewCoordinate(right)
        and FinitePreviewCoordinate(top) and FinitePreviewCoordinate(bottom)
        and right > left and top > bottom) then return end
    return left * scale, right * scale, top * scale, bottom * scale
end

local function LayoutPreviewBounds(row, column, cell, left, top)
    -- Only the active layout lease may substitute coordinates. Use the current
    -- viewport, scroll offset and exact row membership, never a stale screen rect.
    if not reflowCells or not probes.derivedOffset then return end
    local first = row.egData and row.egData.first
    if not (FinitePreviewCoordinate(first) and first >= 1 and (first - 1) % cols == 0
        and column <= cols and cell.recordIdx and currentResults[first + column - 1] == cell.recordIdx) then return end
    local offset, scale = scrollBox:GetDerivedScrollOffset(), scrollBox:GetEffectiveScale()
    local cellScale, width, height = cell:GetEffectiveScale(), cell:GetWidth(), cell:GetHeight()
    if not (FinitePreviewCoordinate(offset) and offset >= 0 and FinitePreviewCoordinate(scale) and scale > 0
        and FinitePreviewCoordinate(cellScale) and cellScale > 0 and FinitePreviewCoordinate(width) and width > 0
        and FinitePreviewCoordinate(height) and height > 0) then return end
    -- InitRow anchors cells by LEFT, centered vertically in the fixed-height row.
    local cl = left + (column - 1) * CELL_PITCH * scale
    local ct = top + (offset - (first - 1) / cols * ROW_PITCH) * scale
        - (EXTENT * scale - height * cellScale) / 2
    return cl, cl + width * cellScale, ct, ct - height * cellScale
end

local function ClipScenes()
    if not scrollBox then return end
    local left, right, top, bottom = PreviewBounds(scrollBox)
    local viewportVisible = catalogueVisible ~= false and scrollBox:IsVisible() and left ~= nil
    for i = 1, #rows do
        local row = rows[i]
        if row.egCells then
            for j = 1, #row.egCells do
                local cell = row.egCells[j]
                local scene = cell and cell.scene
                if scene then
                    local cl, cr, ct, cb, unresolved = PreviewBounds(cell)
                    if unresolved and viewportVisible then
                        cl, cr, ct, cb = LayoutPreviewBounds(row, j, cell, left, top)
                    end
                    -- ModelScene does not inherit the ScrollBox's texture scissor.
                    -- Unproven geometry still fails closed; complete retained rows
                    -- stay shown while FrameXML replaces their anchors. Never revive
                    -- another backend's scene or a newly clipped edge row/column.
                    local inside = viewportVisible and cell:IsVisible() and cl ~= nil
                        and not (FrozenTiles and FrozenTiles.HidesScene(cell))
                        and cl >= left - 0.5 and cr <= right + 0.5
                        and ct <= top + 0.5 and cb >= bottom - 0.5
                    if inside then
                        if not scene:IsShown() then scene:Show() end
                    elseif scene:IsShown() then
                        scene:Hide()
                    end
                end
            end
        end
    end
end

function Grid.ClipScenes() ClipScenes() end

-- Count only the current, fully visible page. Recycled rows, Recent tiles and
-- clipped buffer cells must not keep a startup loading bar alive.
function Grid.GetVisiblePreviewProgress()
    if not scrollBox then return end
    local left, right, top, bottom = PreviewBounds(scrollBox)
    if catalogueVisible == false or not scrollBox:IsVisible() or not left then return end
    local Cell = EditMode.Cat.Cell
    if not Cell or type(Cell.IsPreviewLoading) ~= "function" then return end
    local done, total = 0, 0
    for i = 1, #rows do
        for _, cell in ipairs(rows[i].egCells or {}) do
            if cell.recordIdx and cell:IsVisible() then
                local cl, cr, ct, cb = PreviewBounds(cell)
                if cl and cl >= left - 0.5 and cr <= right + 0.5
                    and ct <= top + 0.5 and cb >= bottom - 0.5 then
                    total = total + 1
                    if not Cell.IsPreviewLoading(cell) then done = done + 1 end
                end
            end
        end
    end
    return done, total
end

local function CatalogueShown()
    if not scrollBox or not scrollBox:IsShown() then return false end
    local P = EditMode.Cat and EditMode.Cat.Panel
    if P and type(P.IsShown) == "function" then return P.IsShown() end
    return scrollBox:IsVisible()
end

function Grid.SetCatalogueVisible(shown)
    shown = shown and true or false
    if gridDriver then
        if shown then gridDriver:Show() else gridDriver:Hide() end
    end
    if catalogueVisible == shown then return end
    catalogueVisible = shown
    if Grid.ClipScenes then Grid.ClipScenes() end
end

local function CaptureScroll()
    if not scrollBox then return nil end
    if probes.derivedOffset and probes.scrollToOffset then
        return { mode = "offset", v = scrollBox:GetDerivedScrollOffset() or 0 }
    end
    if probes.scrollPercentage then
        return { mode = "pct", v = scrollBox:GetScrollPercentage() or 0 }
    end
    return nil
end

local function RestoreScroll(saved)
    if not (saved and scrollBox) then return end
    if saved.mode == "offset" then
        -- 9.2.7 signature: offset, frameExtent, alignment, noInterpolation. This is an exact
        -- derived offset, so it must use begin alignment (0); SPACING here was clamped to end
        -- alignment (1) and subtracted nearly a full viewport from every restore.
        pcall(scrollBox.ScrollToOffset, scrollBox, saved.v, EXTENT, 0, true)
    elseif saved.mode == "pct" then
        pcall(scrollBox.SetScrollPercentage, scrollBox, saved.v)
    end
end

-- Workspace tabs change search generation, so SetResults correctly treats them as a new listing
-- and starts at the top. These explicit bridges let Workspace restore the saved tab's position
-- after that new provider has laid itself out.
function Grid.CaptureWorkspaceScroll()
    local saved = CaptureScroll()
    if saved and saved.mode == "offset" then
        saved.firstRecord = metricsFirstRecord or math.floor(saved.v / ROW_PITCH + .5) * cols + 1
        saved.rowPitch, saved.cols = ROW_PITCH, cols
        if metricsFirstRecord then saved.v = math.floor((metricsFirstRecord - 1) / cols) * ROW_PITCH end
    end
    return saved
end

local workspaceRestoreToken = 0
function Grid.RestoreWorkspaceScroll(saved)
    if not (saved and scrollBox) then return end
    if saved.mode == "offset" and saved.firstRecord and (saved.rowPitch ~= ROW_PITCH or saved.cols ~= cols) then
        saved = { mode = "offset", v = math.floor((saved.firstRecord - 1) / cols) * ROW_PITCH }
    end
    workspaceRestoreToken = workspaceRestoreToken + 1
    local mine, tries = workspaceRestoreToken, 0
    local tolerance = saved.mode == "pct" and 0.001 or 1
    local function attempt()
        if mine ~= workspaceRestoreToken or not scrollBox then return end
        RestoreScroll(saved)
        tries = tries + 1
        local current = CaptureScroll()
        local restored = current and current.mode == saved.mode
            and math.abs((current.v or 0) - (saved.v or 0)) <= tolerance
        if not restored and tries < 8 then C_Timer.After(0, attempt) end
    end
    attempt()
end

-- ========================================================================================
-- Placing glow
--   While a catalogue object is on the cursor for placement, its cell glows: the cell's own
--   rim blurred into a soft gold bloom (media/catalogue/placing-glow.tga: the 128-texel cell
--   plus 24 texels of padding on each side), drawn additively over the cell's frame on a layer
--   outside the grid's clipping so its edges are never cut. Only a cell shown whole glows.
-- ========================================================================================
local GLOW_PAD = 24
local placingGlow, glowCell

local function PlacingCell(idx)
    for i = 1, #rows do
        local row = rows[i]
        if row:IsShown() and row.egCells then
            for j = 1, #row.egCells do
                local cell = row.egCells[j]
                if cell and cell:IsShown() and cell.recordIdx == idx then return cell end
            end
        end
    end
end

local function ShownWhole(cell)
    local top, bottom = cell:GetTop(), cell:GetBottom()
    local viewTop, viewBottom = scrollBox:GetTop(), scrollBox:GetBottom()
    if not (top and bottom and viewTop and viewBottom) then return false end
    local cs, vs = cell:GetEffectiveScale(), scrollBox:GetEffectiveScale()
    return top * cs <= viewTop * vs + .5 and bottom * cs >= viewBottom * vs - .5
end

function Grid.SyncPlacingGlow()
    if not (placingGlow and scrollBox) then return end
    local S = EditMode.Cat and EditMode.Cat.Spawn
    local idx = S and S.GetPlacementRecord and S.GetPlacementRecord()
    local cell = idx and scrollBox:IsVisible() and PlacingCell(idx) or nil
    if cell and not ShownWhole(cell) then cell = nil end
    if cell == glowCell then return end
    glowCell = cell
    placingGlow:ClearAllPoints()
    if cell then
        -- The cell's displayed size in the glow's own units sets the padding.
        local size = cell:GetWidth() * cell:GetEffectiveScale() / placingGlow:GetEffectiveScale()
        local pad = GLOW_PAD * size / 128
        placingGlow:SetPoint("TOPLEFT", cell, "TOPLEFT", -pad, pad)
        placingGlow:SetPoint("BOTTOMRIGHT", cell, "BOTTOMRIGHT", pad, -pad)
    end
    placingGlow:SetShown(cell ~= nil)
end

function Grid.UpdatePreviewVisibility()
    SnapToRow()
    ClipScenes()
    Grid.SyncPlacingGlow()
end

-- ========================================================================================
-- Construction
-- ========================================================================================
function Grid.InstallWheelScope(parent, box)
    -- Mouse-wheel hit testing is independent of clicks. This transparent scope
    -- covers preview gaps and padding without stealing any cell or scrollbar click.
    local scope = CreateFrame("Frame", nil, parent)
    scope:SetAllPoints(parent)
    local panel = EditMode.Cat.Panel
    if panel and panel.AnchorPreviewWheelScope then panel.AnchorPreviewWheelScope(scope) end
    -- Container is root +1, cells end at root +9, editor starts at root +12.
    scope:SetFrameLevel(parent:GetFrameLevel() + 9)
    scope:EnableMouse(false)
    scope:EnableMouseWheel(true)
    scope:SetScript("OnMouseWheel", function(_, delta)
        local handler = box:GetScript("OnMouseWheel")
        if handler then handler(box, delta) end
    end)
    parent.PreviewWheelScope = scope
    return scope
end

local function InstallWheel()
    -- One wheel notch = one row. SetPanExtent is the clean route; without it the box's own
    -- handler is replaced by explicit offset stepping.
    if probes.panExtent then
        pcall(scrollBox.SetPanExtent, scrollBox, ROW_PITCH)
    elseif probes.derivedOffset and probes.scrollToOffset then
        scrollBox:EnableMouseWheel(true)
        scrollBox:SetScript("OnMouseWheel", function(self, delta)
            local off = (self:GetDerivedScrollOffset() or 0) - (delta or 0) * ROW_PITCH
            if off < 0 then off = 0 end
            pcall(self.ScrollToOffset, self, off, EXTENT, 0, true)
        end)
    end
    Grid.InstallWheelScope(container, scrollBox)
end

function Grid.SyncFrameLevels()
    if not (container and scrollBox) then return end
    local base = container:GetFrameLevel()
    local function level(frame, offset)
        if frame and frame:GetFrameLevel() ~= base + offset then frame:SetFrameLevel(base + offset) end
    end
    level(scrollBox, 1)
    level(scrollBox.ScrollTarget or (scrollBox.GetScrollTarget and scrollBox:GetScrollTarget()), 2)
    local C = EditMode.Cat.Cell
    for _, row in ipairs(rows) do
        if row:IsShown() then
            -- The native ScrollBox layout pins pooled rows to an explicit level.
            -- Reset that layer without rebuilding results or loading previews.
            level(row, 2)
            for _, cell in ipairs(row.egCells or {}) do
                level(cell, 3)
                if C and C.SyncFrameLevels then C.SyncFrameLevels(cell) end
            end
        end
    end
    level(scrollBar, 3)
    if scrollBar then
        local track = scrollBar.Track
        level(track, 5); level(track and track.Thumb, 6)
        level(scrollBar.Back, 6); level(scrollBar.Forward, 6)
    end
    level(placingGlow, 9)
end

local function ReadMetrics()
    if EditMode.Cat.SidePanel then
        local P = EditMode.Cat.Panel
        local m = P and P.METRICS
        EXTENT, SPACING, BAR_LANE = m and m.CELL_SIZE or 108, m and m.CELL_GAP or 6, 10
        COLUMN_GAP, ROW_PITCH, CELL_PITCH = SPACING, EXTENT + SPACING, EXTENT + SPACING
        CELL_SCALE = EXTENT / (EditMode.Cat.Cell and EditMode.Cat.Cell.SIZE or 97)
    end
end

-- The Tile size setting, in two steps around the window's own resize. The first gives the view its
-- new row size; the second rebuilds the rows at the new columns, with the same object at the top.
function Grid.ApplyMetrics()
    local offset = scrollBox and probes.derivedOffset and scrollBox:GetDerivedScrollOffset()
    metricsFirstRecord = metricsFirstRecord or (offset and math.floor(offset / ROW_PITCH + .5) * cols + 1 or nil)
    ReadMetrics()
    if not scrollBox then return end
    if probes.extent == "SetElementExtent" then scrollView:SetElementExtent(EXTENT) end
    if probes.panExtent then pcall(scrollBox.SetPanExtent, scrollBox, ROW_PITCH) end
    snapTried, glowCell = nil, nil
    if placingGlow then placingGlow:Hide(); placingGlow:ClearAllPoints() end
    ApplyAnchors()
end

local function RestoreMetricsScroll()
    if not metricsFirstRecord then return end
    local first = metricsFirstRecord
    -- A held slider passes many sizes, and each returns to the object at the top when it was held.
    -- Taking each size's own top row instead would drift up the list.
    local P = EditMode.Cat.Panel
    if not (P and P.IsHeld and P.IsHeld()) then metricsFirstRecord = nil end
    Grid.RestoreWorkspaceScroll({ mode = "offset", v = math.floor((first - 1) / cols) * ROW_PITCH })
end

function Grid.ReflowMetrics()
    if not scrollBox then return end
    cols = ComputeCols()
    -- Anything hidden loses its cells now and binds at the new scale when the Catalogue next opens.
    if not CatalogueShown() then
        for _, row in ipairs(rows) do ReleaseRowCells(row) end
        return
    end
    Grid.SetResults(currentResults, currentGeneration, true)
    RestoreMetricsScroll()
    -- A frozen picture holds the old size's pixels, and a hidden scene has no update to refit it.
    if FrozenTiles then FrozenTiles.InvalidateAll() end
end

function Grid.Init(cont)
    ReadMetrics()
    if scrollBox then return scrollBox end
    if not cont then return nil end
    container = cont

    scrollBox = CreateFrame("Frame", nil, container, "WowScrollBoxList")
    -- ModelScene children render outside the viewport without an explicit clip (observed:
    -- bottom-row models hanging below the panel). Clip on the box AND its scroll target --
    -- whichever one this build's template honors.
    scrollBox:SetClipsChildren(true)
    local tgt = scrollBox.ScrollTarget or (scrollBox.GetScrollTarget and scrollBox:GetScrollTarget())
    if tgt and tgt.SetClipsChildren then tgt:SetClipsChildren(true) end
    ApplyAnchors()

    scrollView = CreateScrollBoxListLinearView()
    if type(scrollView.SetPadding) == "function" then
        scrollView:SetPadding(0, 0, 0, 0, SPACING)          -- Epsilon_Map's route
        probes.padding = "SetPadding"
    else
        scrollView = CreateScrollBoxListLinearView(0, 0, 0, 0, SPACING)   -- GossipEditor's route
        probes.padding = "constructor"
    end

    if type(scrollView.SetElementExtent) == "function" then
        scrollView:SetElementExtent(EXTENT)
        probes.extent = "SetElementExtent"
    elseif type(scrollView.SetElementExtentCalculator) == "function" then
        scrollView:SetElementExtentCalculator(function() return EXTENT end)
        probes.extent = "SetElementExtentCalculator"
    else
        probes.extent = "none"
    end

    scrollView:SetElementInitializer("Frame", nil, InitRow)   -- 3-arg form: the only one here
    probes.elementResetter = type(scrollView.SetElementResetter) == "function"
    if probes.elementResetter then scrollView:SetElementResetter(ResetRow) end

    scrollBox:SetView(scrollView)                             -- AFTER the initializer
    dataProvider = CreateDataProvider()
    scrollBox:SetDataProvider(dataProvider)

    -- "EventFrame" is not a guess: both proven call sites on this client use it, and a wrong
    -- frame-type string is a hard error that would brick the whole panel.
    local ok, bar = pcall(CreateFrame, "EventFrame", nil, container, "MinimalScrollBar")
    if not ok or not bar then
        ok, bar = pcall(CreateFrame, "Frame", nil, container, "MinimalScrollBar")
    end
    scrollBar = ok and bar or nil
    probes.scrollBar = scrollBar and true or false
    if scrollBar then
        ApplyAnchors()
        if scrollBar.Back then scrollBar.Back:SetPoint("TOP", scrollBar, "TOP", 0, -4) end
        if scrollBar.Forward then scrollBar.Forward:SetPoint("BOTTOM", scrollBar, "BOTTOM", 0, 4) end
        if ScrollUtil and ScrollUtil.InitScrollBoxListWithScrollBar then
            ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, scrollBar, scrollView)
        end
        if EditMode.Cat.SidePanel and EditMode.Cat.Style then EditMode.Cat.Style.ScrollBar(scrollBar) end
    end

    if EditMode.Cat.SidePanel then
        -- Above the cells' adornments (container +8) and the wheel scope; it takes no mouse input.
        placingGlow = CreateFrame("Frame", nil, container)
        placingGlow:SetFrameLevel(container:GetFrameLevel() + 9); placingGlow:EnableMouse(false); placingGlow:Hide()
        local glow = placingGlow:CreateTexture(nil, "ARTWORK"); glow:SetAllPoints(placingGlow)
        SheetTexture(glow, (EditMode.MEDIA or "Interface/AddOns/Epsilon_GameobjectCatalogue/media/") .. "catalogue/placing-glow.tga")
        glow:SetBlendMode("ADD")
    end

    probes.panExtent        = type(scrollBox.SetPanExtent) == "function"
    probes.derivedOffset    = type(scrollBox.GetDerivedScrollOffset) == "function"
    probes.scrollToOffset   = type(scrollBox.ScrollToOffset) == "function"
    probes.scrollPercentage = type(scrollBox.GetScrollPercentage) == "function"
        and type(scrollBox.SetScrollPercentage) == "function"
    probes.retain = (probes.derivedOffset and probes.scrollToOffset and "offset")
        or (probes.scrollPercentage and "percentage") or "none"
    InstallWheel()
    InstallQuantizer()

    -- 9.2.7 FullUpdate installs and clears its own one-shot OnUpdate. Keep
    -- presentation safety off that script: cached/async scenes can attach after
    -- it has stopped running. The persistent driver below owns the fallback.
    if type(scrollBox.RegisterCallback) == "function" then
        local layoutEvent = BaseScrollBoxEvents and BaseScrollBoxEvents.OnLayout
        local scrollEvent = BaseScrollBoxEvents and BaseScrollBoxEvents.OnScroll
        local rangeEvent = ScrollBoxListMixin and ScrollBoxListMixin.Event.OnDataRangeChanged
        if scrollEvent then scrollBox:RegisterCallback(scrollEvent, ClipScenes, Grid) end
        if layoutEvent then scrollBox:RegisterCallback(layoutEvent, Grid.SyncFrameLevels, Grid) end
        if rangeEvent then
            -- CallbackRegistry keeps one callback per event/owner on 9.2.7.
            scrollBox:RegisterCallback(rangeEvent, ClipScenes, Grid)
        end
    end
    scrollBox:HookScript("OnHide", function()
        if Grid.ClipScenes then Grid.ClipScenes() end
        if not CatalogueShown() then
            FinishReflow()
            Grid.SetCatalogueVisible(false)
        end
    end)
    scrollBox:HookScript("OnShow", function()
        Grid.SyncFrameLevels()
        if CatalogueShown() then Grid.SetCatalogueVisible(true) end
        if Grid.ClipScenes then Grid.ClipScenes() end
    end)

    gridDriver = gridDriver or CreateFrame("Frame")
    gridDriver:Hide()
    gridDriver:SetScript("OnUpdate", function(_, elapsed)
        if not catalogueVisible then return end
        if not CatalogueShown() then
            Grid.SetCatalogueVisible(false)
            return
        end
        -- Keep clipping current after ScrollBox clears its one-shot update.
        if Grid.UpdatePreviewVisibility then Grid.UpdatePreviewVisibility() end
    end)
    Grid.SetCatalogueVisible(CatalogueShown())
    cols = ComputeCols()
    -- Init runs during login composition, before the panel has been through a layout pass, so
    -- the container may still measure 0. One deferred re-apply pins the whole-row height once
    -- the real geometry exists.
    C_Timer.After(0, ApplyAnchors)

    -- Preserve cells before the template updates its range. HookScript runs
    -- afterwards, by which time ResetRow may already have cleared the actors.
    -- This wraps only our own frame and still runs the original size handler.
    container:HookScript("OnSizeChanged", ApplyAnchors)
    local onSizeChanged = scrollBox:GetScript("OnSizeChanged")
    scrollBox:SetScript("OnSizeChanged", function(self, ...)
        local saved = RetainLayoutCells()
        if onSizeChanged then onSizeChanged(self, ...) end
        ClipScenes()
        if not resizePending then
            resizePending = true
            C_Timer.After(0, function()
                resizePending = nil
                local n = ComputeCols()
                if n ~= cols then
                    cols = n
                    Grid.SetResults(currentResults, currentGeneration, true)
                end
            end)
        end
        FinishReflowAfterLayout(saved)
    end)

    return scrollBox
end

-- ========================================================================================
-- Public surface
-- ========================================================================================
function Grid.SetResults(results, generation, reflow)
    if not scrollBox then return end
    currentResults = results or {}
    local sameGen = (generation ~= nil and generation == currentGeneration)
    currentGeneration = generation

    -- A new search starts at the top; a reflow / refresh / PANEL_SHOWN re-bind keeps the
    -- user's place. A one-record curation change is also a retained refresh even though its
    -- reclassification necessarily produced a new search generation.
    local retain = sameGen or preserveNextResults
    if not retain and not reflow then metricsFirstRecord = nil end
    -- Membership edits shift row slots without changing object identity. Use
    -- the resize lease for this refresh, including consecutive deferred swaps;
    -- a new navigation still releases the previous listing before it binds.
    if not reflow and not retain then FinishReflow() end
    preserveNextResults = false
    local saved = retain and CaptureScroll() or nil

    local R = EditMode.Cat.QueryResults
    local n = R and R.Count(currentResults) or #currentResults
    local dp
    if R then dp = R.Provider(n, cols) else
        dp = CreateDataProvider()
        for first = 1, n, cols do dp:Insert({ first = first }) end
    end
    dataProvider = dp
    local savedCells = (reflow or retain) and BeginReflow() or nil
    -- This exact 9.2.7 API accepts a retainScrollPosition boolean. Keep the old range active
    -- through retained refreshes, then let the retry below reconcile against the new range.
    scrollBox:SetDataProvider(dp, saved and true or false)

    if saved then
        -- New providers can finish laying out a few frames after SetDataProvider. The workspace
        -- restorer already retries until the requested position sticks, and is equally valid
        -- for this one-shot cross-generation refresh.
        Grid.RestoreWorkspaceScroll(saved)
    end
    FinishReflowAfterLayout(savedCells)
    SweepHiddenRows()
    -- Immediately, not just on the next OnUpdate tick: a rebuild that lands a half-row at the
    -- edge would otherwise flash its models outside the panel for a frame.
    ClipScenes()
end

function Grid.GetResults() return currentResults, currentGeneration end

-- The shown object or folder tile under the pointer, inside the grid's viewport. The panel's
-- tile input check compares it with the frame that has the mouse.
function Grid.TileUnderCursor()
    if not (scrollBox and scrollBox:IsVisible() and scrollBox:IsMouseOver()) then return nil end
    for i = 1, #rows do
        local row = rows[i]
        if row:IsShown() and row.egCells then
            for j = 1, #row.egCells do
                local cell = row.egCells[j]
                if cell:IsShown() and (cell.recordIdx or cell.folderEntry) and cell:IsMouseOver() then
                    return cell
                end
            end
        end
    end
end

-- A single-record assignment or preview override change starts a new
-- search generation because that record may enter or leave the active category. That is a
-- refresh of the current listing, not new navigation, so Wiring arms this one-shot before the
-- search. Capture at RESULTS_UPDATED time rather than when the menu is clicked: if the scan
-- spans several frames and the user keeps scrolling, we preserve their latest position.
function Grid.PreserveScrollOnNextResults()
    preserveNextResults = true
end

-- PANEL_SHOWN entry point. Cell released every scene on hide, so the visible cells must be
-- re-bound or every reopen (i.e. every edit-mode entry) shows empty 80x80 holes until the
-- user scrolls a full page. Same generation, so the scroll position is kept.
function Grid.Rebind()
    Grid.SetResults(currentResults, currentGeneration)
    RestoreMetricsScroll()
end

function Grid.Refresh()
    if not scrollBox then return end
    for i = 1, #rows do
        local row = rows[i]
        if row:IsShown() and row.egData then InitRow(row, row.egData) end
    end
end

-- kind: "success" | "fail" | "pending" | "clear". Off-screen records are a no-op by design --
-- the flash is feedback on a cell the user can see, not state worth persisting.
function Grid.FlashRecord(idx, kind)
    local C = EditMode.Cat and EditMode.Cat.Cell
    if not (C and idx) then return false end
    for i = 1, #rows do
        local row = rows[i]
        if row:IsShown() and row.egCells then
            for j = 1, #row.egCells do
                local cell = row.egCells[j]
                if cell and cell.recordIdx == idx then
                    if kind == "success" then C.FlashSuccess(cell)
                    elseif kind == "fail" then C.FlashFail(cell)
                    elseif kind == "pending" then C.SetPending(cell, true)
                    else C.SetPending(cell, false) end
                    return true
                end
            end
        end
    end
    return false
end

function Grid.SetHeaderShown(on)
    on = on and true or false
    if on == headerShown then return end
    headerShown = on
    ApplyAnchors()
end

EditMode.Cat.Grid = Grid
