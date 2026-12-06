local _, Catalogue = ...
-- Frozen tiles. A Catalogue WMO tile's ModelScene
-- is drawn live only until its model has loaded, been framed and settled. The
-- runtime then copies the tile's own pixels into an engine UI texture once, and
-- the tile shows that picture with its ModelScene hidden, so it costs nothing per
-- frame. The tile under the mouse goes live again; leaving it shows the picture.
-- Any failure keeps the tile live. M2 tiles never freeze, so their animations
-- keep playing.
--
-- The runtime copies a tile at the moment its scene is composited into the UI,
-- before its label or any window above it is drawn, so the picture holds the
-- well and the model and nothing else. When the runtime cannot do that (it did
-- not recognise the composite), it copies the finished frame instead, which holds whatever is on screen there; only then is a tile copied
-- only while nothing else is drawn over it (Covered, below).
--
-- EPSILON_EDIT_MODE_CATALOGUE_FROZEN_TILES: on unless false or 0 (not saved).
local Frozen = {}
Catalogue.Cat = Catalogue.Cat or {}
Catalogue.Cat.FrozenTiles = Frozen

-- Seconds: wait after the last framing before copying, then copy once more to
-- pick up textures that streamed in late (REFRESH after the tile was ready, counted
-- from its first picture plus SETTLE; a slow tile has more, below); retry a failed
-- tile after a while.
Frozen.SETTLE, Frozen.REFRESH, Frozen.RETRY = 1.5, 8, 15
-- Seconds after a tile was ready that its first copy may wait for the WMO's groups
-- to load, which can be a slow download; then it is copied as it is. The tile stays
-- live meanwhile: a hidden scene gets no updates.
Frozen.GROUPS = 120
-- A tile whose groups took longer than SLOW was downloading, and its textures may still
-- be (the client draws a dark grey one meanwhile), so it is also copied again LATE
-- seconds after its first picture.
Frozen.SLOW, Frozen.LATE = 3, { 30, 90 }
-- Ticks: copying polls every frame or so; settling, retries and the refresh
-- wait in half seconds; finished pictures only watch the global switch.
local POLL, IDLE, WATCH, SIDE = 0.05, 0.5, 1, 256
-- Seconds: how old a sweep may be for the look before a copy. The look at status 2
-- must have its own, and it catches any window newer than this.
local FIRST_LOOK = 0.25
-- Windows that come and go or move fastest, read by name on every poll of a copy.
-- Everything else drawn over a tile is found by the sweep.
Frozen.occluders = { "GameTooltip", "ItemRefTooltip", "ShoppingTooltip1", "ShoppingTooltip2",
    "DropDownList1", "DropDownList2", "EpsilonEditModeHoverTooltip", "EpsilonCatalogueDrag" }
-- The frame strata in draw order.
local STRATA = { BACKGROUND = 1, LOW = 2, MEDIUM = 3, HIGH = 4, DIALOG = 5, FULLSCREEN = 6,
    FULLSCREEN_DIALOG = 7, TOOLTIP = 8 }
-- A frame fainter than this counts as not drawn.
local VISIBLE_ALPHA = 0.01

local tiles = {}            -- cell -> state while its scene is ready
local slotOwners = {}       -- slot -> cell
local slotCount
local ticker, tickerInterval
local nextSequence, nextToken = 0, 0
local Tick, events

local function Enabled()
    local value = _G.EPSILON_EDIT_MODE_CATALOGUE_FROZEN_TILES
    return value ~= false and value ~= 0
end

local function Api()
    local api = _G.EpsilonEditMode_FrozenTile
    return type(api) == "function" and api or nil
end

-- Where the runtime takes its copies. At the tile's composite nothing drawn above the
-- tile can be in a picture, so nothing needs to be checked. The runtime can fall back
-- during a session, so every answer is read.
local composite = false
local function ReadPath(path)
    composite = path == 1
end

-- The runtime registers its functions in its first world pump, which can come
-- after the addon loads; only a real answer is remembered.
local function SlotCount()
    if slotCount == nil then
        local api = Api()
        local ok, count, path = false, nil, nil
        if api then ok, count, path = pcall(api, 2) end
        if not (ok and type(count) == "number" and count >= 1) then return 0 end
        slotCount = math.floor(count)
        ReadPath(path)
    end
    return slotCount
end

function Frozen.IsAvailable() return Enabled() and SlotCount() > 0 end

-- Seconds after its first picture that a frozen tile is copied again, or nil once it rests.
local function NextRefresh(state)
    if not state.refreshed then return Frozen.REFRESH - Frozen.SETTLE end
    return state.slow and Frozen.LATE[(state.late or 0) + 1] or nil
end

local function Schedule()
    local wanted
    for _, state in pairs(tiles) do
        if state.phase == "capturing" then wanted = POLL; break end
        if state.phase ~= "frozen" or NextRefresh(state) then wanted = IDLE
        elseif not wanted then wanted = WATCH end
    end
    if wanted == tickerInterval then return end
    if ticker then ticker:Cancel() end
    ticker, tickerInterval = nil, wanted
    if wanted then ticker = C_Timer.NewTicker(wanted, function() Tick() end) end
end

local function Holder(cell)
    local holder = cell.egFrozenHolder
    if not holder then
        holder = CreateFrame("Frame", nil, cell)
        holder:EnableMouse(false)
        local texture = holder:CreateTexture(nil, "ARTWORK")
        texture:SetAllPoints(holder)
        -- The copy already holds the well and everything under the model, as
        -- shown on screen; draw it opaque so nothing is blended twice.
        texture:SetBlendMode("DISABLE")
        texture:SetVertexColor(1, 1, 1, 1)
        holder.texture = texture
        holder:Hide()
        cell.egFrozenHolder = holder
    end
    return holder
end

local function FreeSlot(state, cell)
    local slot = state.slot
    if not slot then return end
    state.slot = nil
    if slotOwners[slot] == cell then slotOwners[slot] = nil end
    local api, holder = Api(), cell.egFrozenHolder
    if api and holder then pcall(api, holder.texture, 0, slot) end
end

local function NextSlot()
    for slot = 1, SlotCount() do
        if not slotOwners[slot] then return slot end
    end
end

-- Show the live scene again. The picture stays bound for a quick re-freeze.
local function ShowLive(cell, state)
    local holder = cell.egFrozenHolder
    if holder then holder:Hide() end
    state.shown = false
    -- Recent-strip tiles own their scene's visibility; grid rows are then
    -- clipped to the viewport again, which hides a partly visible scene.
    if cell.scene and not cell.scene:IsShown() then cell.scene:Show() end
    local grid = Catalogue.Cat.Grid
    if grid and grid.ClipScenes then grid.ClipScenes() end
end

local function ShowFrozen(cell, state)
    local scene, holder = cell.scene, cell.egFrozenHolder
    if not (scene and holder and state.width) then return end
    holder:ClearAllPoints()
    holder:SetAllPoints(scene)
    holder:SetFrameLevel(scene:GetFrameLevel())
    holder.texture:SetTexCoord(0, state.width / SIDE, 0, state.height / SIDE)
    holder:Show()
    scene:Hide()
    state.shown = true
end

function Frozen.HidesScene(cell)
    local state = tiles[cell]
    return state ~= nil and state.shown == true
end

-- The scene's view changed (framed, re-framed, ready, resized, dimmed, a badge
-- over it changed): show it live and copy it again once it has settled. This is
-- the one way into tiles, so only a WMO tile ever polls or takes a slot; an M2
-- tile stays live and holds no state.
function Frozen.Framed(cell)
    if not cell or not cell.scene then return end
    if cell.sceneKind == "wmo" then
        local state = tiles[cell]
        if not state then
            state = {}
            tiles[cell] = state
        end
        if state.shown then ShowLive(cell, state) end
        state.phase, state.readyAt, state.width, state.height = "settling", GetTime(), nil, nil
        state.refreshed, state.frozenAt, state.groupPolls = nil, nil, nil
        state.slow, state.late = nil, nil
    else
        Frozen.Release(cell)
    end
    -- Switched off or no runtime: the tile is remembered but nothing polls.
    if not Frozen.IsAvailable() then
        Frozen.paused = true
        return
    end
    -- A tile of either kind becoming ready also resumes the others after the
    -- global is back on.
    if Frozen.paused then
        Frozen.paused = nil
        for other, otherState in pairs(tiles) do
            if other ~= cell and otherState.phase == "settling" then otherState.readyAt = GetTime() end
        end
    end
    Schedule()
end

-- The tile lost its scene or its record: drop the picture and the slot.
function Frozen.Release(cell)
    local state = cell and tiles[cell]
    if not state then return end
    tiles[cell] = nil
    -- A rebind to the same model keeps its scene, which the picture had hidden.
    if state.shown then ShowLive(cell, state) end
    FreeSlot(state, cell)
    if cell.egFrozenHolder then cell.egFrozenHolder:Hide() end
    Schedule()
end

function Frozen.SetHover(cell, hovered)
    local state = cell and tiles[cell]
    if not state then return end
    local now = GetTime()
    if hovered and not state.hovered then state.hoveredAt = now end
    state.hovered = hovered and true or nil
    if hovered and state.shown then
        ShowLive(cell, state)
    elseif not hovered and state.phase == "frozen" and state.width and not state.shown and Enabled() then
        if state.hoveredAt and now - state.hoveredAt >= Frozen.SETTLE then
            -- The tile has drawn live for SETTLE, so it can be copied as it looks now. That
            -- replaces a picture taken before everything had loaded.
            state.phase, state.readyAt = "settling", now - Frozen.SETTLE
            Schedule()
        else
            ShowFrozen(cell, state)
        end
    end
end

function Frozen.InvalidateAll()
    local cells = {}
    for cell in pairs(tiles) do cells[#cells + 1] = cell end
    for _, cell in ipairs(cells) do Frozen.Framed(cell) end
end

local function Overlaps(frame, left, bottom, right, top)
    if not (frame and frame.IsShown and frame:IsShown()) then return false end
    local scale = frame:GetEffectiveScale()
    local l, b, w, h = frame:GetRect()
    if not (l and b and w and h) then return false end
    l, b = l * scale, b * scale
    return l < right and l + w * scale > left and b < top and b + h * scale > bottom
end

local function UnderOccluder(left, bottom, right, top)
    for _, name in ipairs(Frozen.occluders) do
        local frame = _G[name]
        if Overlaps(frame, left, bottom, right, top) then return frame end
    end
end

-- A texture with nothing set draws nothing. Whether GetTexture reports a
-- SetColorTexture on this client is not documented, so ask it once. If it does
-- not, an unset texture cannot be told from a colour one and counts as drawn: a
-- tile waits rather than copy a window's plain background.
local colourReadable
local function TextureDrawn(texture)
    if texture:GetTexture() or texture:GetAtlas() then return true end
    if colourReadable == nil then
        local probe = events:CreateTexture()
        probe:SetColorTexture(1, 1, 1, 1)
        colourReadable = probe:GetTexture() ~= nil
    end
    return not colourReadable
end

local function RegionDrawn(region)
    local kind = region:GetObjectType()
    if kind == "MaskTexture" then return false end
    -- The highlight layer draws only under the mouse.
    if region.GetDrawLayer and region:GetDrawLayer() == "HIGHLIGHT" then return false end
    if kind == "FontString" then
        local text = region:GetText()
        return text ~= nil and text ~= ""
    end
    return kind ~= "Texture" or TextureDrawn(region)
end

-- Everything drawn at or above the lowest tile, as flat runs of left, bottom,
-- right, top, strata rank, level and frame. Reused, so a sweep allocates nothing.
local drawn, drawnEnd, sweptAt = {}, 0, -math.huge

local function Record(n, frame, rank, level, scale, left, bottom, width, height)
    if not (left and bottom and width and height and width > 0 and height > 0) then return n end
    drawn[n + 1], drawn[n + 2] = left * scale, bottom * scale
    drawn[n + 3], drawn[n + 4] = (left + width) * scale, (bottom + height) * scale
    drawn[n + 5], drawn[n + 6], drawn[n + 7] = rank, level, frame
    return n + 7
end

-- A region can reach past its frame's rectangle, so each is recorded by its own.
local function RecordRegions(n, frame, rank, level, scale, ...)
    for i = 1, select("#", ...) do
        local region = select(i, ...)
        if region:IsShown() and region:GetAlpha() > 0 and RegionDrawn(region) then
            n = Record(n, frame, rank, level, scale, region:GetRect())
        end
    end
    return n
end

-- A ModelScene draws only its shown actors. The client's effect scenes are always shown
-- and empty between effects: GlobalFXDialogModelScene covers the whole screen in DIALOG,
-- above every Catalogue tile. A released actor is hidden and loses its model.
local function SceneDrawn(scene)
    for i = 1, scene:GetNumActors() do
        local actor = scene:GetActorAtIndex(i)
        if actor then
            if actor.IsShown then
                if actor:IsShown() then return true end
            elseif (actor:GetModelFileID() or 0) ~= 0 then
                return true
            end
        end
    end
    return false
end

-- A model draws itself, with no region to show for it. A scene that cannot be read counts
-- as drawn.
local function ModelDrawn(frame)
    if frame:IsObjectType("ModelScene") then
        local ok, drawn = pcall(SceneDrawn, frame)
        return not ok or drawn
    end
    return frame:IsObjectType("Model")
end

-- One pass over every frame. Only a tile due to copy asks for it, and every tile of
-- that Tick shares it.
local function Sweep()
    local floorRank, floorLevel = math.huge, math.huge
    for cell in pairs(tiles) do
        local scene = cell.scene
        if scene then
            local rank, level = STRATA[scene:GetFrameStrata()] or 0, scene:GetFrameLevel()
            if rank < floorRank or (rank == floorRank and level < floorLevel) then
                floorRank, floorLevel = rank, level
            end
        end
    end
    local n, frame = 0, EnumerateFrames()
    while frame do
        if not frame:IsForbidden() and frame:IsVisible() then
            local rank = STRATA[frame:GetFrameStrata()] or 0
            if rank >= floorRank then
                local level = frame:GetFrameLevel()
                if (rank > floorRank or level >= floorLevel) and frame:GetEffectiveAlpha() > VISIBLE_ALPHA then
                    local scale = frame:GetEffectiveScale()
                    if ModelDrawn(frame) then
                        n = Record(n, frame, rank, level, scale, frame:GetRect())
                    end
                    n = RecordRegions(n, frame, rank, level, scale, frame:GetRegions())
                end
            end
        end
        frame = EnumerateFrames(frame)
    end
    drawnEnd = n
end

-- What draws the tile itself: the frames its cell sits in and the cell's own
-- decorations (label, border, badges, highlight), which share the scene's strata.
-- A frame in a higher strata is a window of its own, whatever its parent.
local function PartOfTile(frame, cell, rank, sceneRank)
    local parent = frame
    while parent do
        if parent == cell then return rank == sceneRank end
        parent = parent:GetParent()
    end
    parent = cell:GetParent()
    while parent do
        if parent == frame then return true end
        parent = parent:GetParent()
    end
    return false
end

-- A clipping frame lets what it holds draw only inside its own rectangle.
local function ClippedOff(frame, left, bottom, right, top)
    while frame do
        if ((frame.DoesClipChildren and frame:DoesClipChildren()) or frame:IsObjectType("ScrollFrame"))
            and not Overlaps(frame, left, bottom, right, top) then return true end
        frame = frame:GetParent()
    end
    return false
end

-- The first frame drawn over the tile. A frame level tie counts as over it: the
-- client does not say which it draws last, and a wrong wait only keeps a tile live
-- for now, where a wrong copy keeps another window's pixels in the picture.
local function DrawnOver(cell, left, bottom, right, top)
    local scene = cell.scene
    local sceneRank, sceneLevel = STRATA[scene:GetFrameStrata()] or 0, scene:GetFrameLevel()
    for i = 1, drawnEnd, 7 do
        local rank = drawn[i + 4]
        if (rank > sceneRank or (rank == sceneRank and drawn[i + 5] >= sceneLevel))
            and drawn[i] < right and drawn[i + 2] > left and drawn[i + 1] < top and drawn[i + 3] > bottom then
            local frame = drawn[i + 6]
            if not PartOfTile(frame, cell, rank, sceneRank)
                and not ClippedOff(frame, left, bottom, right, top) then return frame end
        end
    end
end

-- What a tile waits under goes to the log, so an overlay that keeps tiles live can be
-- found: each frame (or a failing sweep) once a session.
local NOTE_LIMIT = 16
local noted, notes = {}, 0
local function NoteCovered(frame, now, failure)
    local key = failure and "sweep" or frame
    local first = not noted[key] and notes < NOTE_LIMIT
    if not first then return end
    local native = _G.EpsilonEditMode_FrameDiagnostics
    if type(native) ~= "function" then return end
    if first then noted[key], notes = true, notes + 1 end
    local text
    if failure then
        text = ("A frozen tile waits because the frame sweep failed: %s"):format(tostring(failure))
    else
        local ok, name = pcall(frame.GetDebugName or frame.GetName, frame)
        text = ("A frozen tile waits under %s (%s level %s)."):format(tostring(ok and name or "an unnamed frame"),
            tostring(frame:GetFrameStrata()), tostring(frame:GetFrameLevel()))
    end
    pcall(native, 1, "catalogue", text)
end

local function SweptOver(cell, now, maxAge, left, bottom, right, top)
    if now - sweptAt > maxAge then
        Sweep()
        sweptAt = now
    end
    return DrawnOver(cell, left, bottom, right, top)
end

-- Whether something else is drawn over the tile. A tile found covered looks again
-- only after IDLE, however fast another tile's copy keeps the ticker.
local function Covered(cell, state, now, maxAge, left, bottom, right, top)
    if state.coveredAt and now - state.coveredAt < IDLE - POLL then return true end
    local frame = UnderOccluder(left, bottom, right, top)
    if not frame then
        -- A frame the sweep cannot read is a failure, and any failure keeps the tile live.
        local ok, over = pcall(SweptOver, cell, now, maxAge, left, bottom, right, top)
        frame = over
        if not ok then
            frame = cell
            NoteCovered(cell, now, over)
        end
    end
    state.coveredAt = frame and now or nil
    if frame and frame ~= cell then NoteCovered(frame, now) end
    return frame ~= nil
end

local function SceneRect(scene)
    local scale = scene:GetEffectiveScale()
    local left, bottom, width, height = scene:GetRect()
    if not (left and bottom and width and height and width > 0 and height > 0) then return end
    left, bottom = left * scale, bottom * scale
    return left, bottom, left + width * scale, bottom + height * scale
end

-- The tile's managed WMO actor in the runtime, or 0. The runtime copies a tile only
-- from a pass that actor's own scene has just drawn.
local function ActorHandle(cell)
    local actor = cell.scene and cell.scene.egActor
    local handle = actor and actor.handle
    return type(handle) == "number" and handle > 0 and handle or 0
end

-- Whether the WMO's groups have loaded. The runtime's `ready`, which starts SETTLE,
-- means only that the root, instance and group list exist; the groups stream afterwards,
-- and a first copy taken before them held an empty well. The first copy
-- therefore waits for a full count seen on two polls in a row, at most GROUPS after the
-- tile was ready. A runtime that does not count groups keeps the SETTLE timing alone.
local function GroupsLoaded(cell, state, now)
    if (state.groupPolls or 0) >= 2 or now - state.readyAt >= Frozen.GROUPS then return true end
    local read = _G.C_Epsilon and _G.C_Epsilon.ModelScene_GetActorStatus
    local handle = ActorHandle(cell)
    if type(read) ~= "function" or handle == 0 then return true end
    local ok, status = pcall(read, handle)
    if not ok or type(status) ~= "table" or type(status.groupsLoaded) ~= "number"
        or type(status.groupCount) ~= "number" then return true end
    if status.groupCount > 0 and status.groupsLoaded >= status.groupCount then
        state.groupPolls = (state.groupPolls or 0) + 1
    else
        state.groupPolls = 0
    end
    return state.groupPolls >= 2
end

-- The tile's own screen rectangle in effective units, or nil while a copy would not
-- show the tile as it looks at rest. These hold for both kinds of copy: a hovered or
-- pressed tile has other art under its scene, a tile waiting for its spawn is dimmed,
-- a scene with any alpha is blended into the picture, and a scene the grid has clipped
-- is not drawn at all. The flash is drawn above the scene, so it can only enter a copy
-- of the finished frame; waiting it out costs about half a second after a spawn.
local function CaptureRect(cell, state)
    local scene = cell.scene
    if state.hovered or cell.pending or cell.pressed or not cell:IsVisible() or not scene
        or not scene:IsShown() or scene:GetAlpha() < 1 or scene:GetEffectiveAlpha() < 0.999 then return end
    if cell.FlashAnim and cell.FlashAnim:IsPlaying() then return end
    local left, bottom, right, top = SceneRect(scene)
    if not left then return end
    local uiScale = UIParent:GetEffectiveScale()
    return left, bottom, right, top, GetScreenWidth() * uiScale, GetScreenHeight() * uiScale
end

-- The tile changed or something covers it, and the copy may hold that: forget
-- it, give the slot back and wait, live, until the tile can be copied again.
local function DiscardCopy(cell, state)
    FreeSlot(state, cell)
    state.phase, state.width, state.height = "settling", nil, nil
end

local function Poll(cell, state, now, api)
    if state.phase == "settling" then
        if now - state.readyAt < Frozen.SETTLE then return end
        -- Only a tile that can be copied now takes a slot, so the grid's clipped
        -- buffer rows, hidden strips and covered tiles never hold one a visible tile
        -- needs. With no slot to take there is no copy due, so no sweep either.
        local left, bottom, right, top = CaptureRect(cell, state)
        if not left then return end
        -- The first picture waits for the WMO's groups; later ones have settled live.
        if not state.frozenAt and not GroupsLoaded(cell, state, now) then
            -- A short count, not a full one that still has to be seen a second time.
            if state.groupPolls == 0 and now - state.readyAt > Frozen.SLOW then state.slow = true end
            return
        end
        local slot = state.slot or NextSlot()
        if not slot then return end -- every slot is in use; stay live
        if not composite and Covered(cell, state, now, FIRST_LOOK, left, bottom, right, top) then return end
        state.slot, slotOwners[slot] = slot, cell
        nextSequence, nextToken = nextSequence + 1, nextToken + 1
        state.sequence, state.token, state.phase = nextSequence, nextToken, "capturing"
        Holder(cell)
    end
    if state.phase == "failed" then
        -- Back off: a tile the runtime refuses (too large, unsupported screen
        -- format) stays live and is asked again only rarely.
        local wait = math.min(Frozen.RETRY * 2 ^ ((state.failures or 1) - 1), 600)
        if now - state.failedAt >= wait then
            local failures = state.failures
            Frozen.Framed(cell)
            state.failures = failures
        end
        return
    end
    if state.phase == "frozen" then
        local due = NextRefresh(state)
        if due and state.frozenAt and now - state.frozenAt >= due and not state.hovered then
            -- A later copy picks up textures that finished streaming. Where the
            -- finished frame is copied, the tile keeps showing the picture it has
            -- until nothing covers it.
            if not composite and cell:IsVisible() and cell.scene then
                local left, bottom, right, top = SceneRect(cell.scene)
                if left and Covered(cell, state, now, FIRST_LOOK, left, bottom, right, top) then return end
            end
            -- The tile then draws live for SETTLE again before the copy, as at first. A scene
            -- that sat hidden behind its picture takes a few frames to draw its WMO again, and
            -- a copy taken sooner held an empty well, as did a first copy taken before the
            -- WMO's groups had loaded; such a tile stayed blank until hovered.
            if state.refreshed then state.late = (state.late or 0) + 1 end
            state.refreshed = true
            if state.shown then ShowLive(cell, state) end
            state.phase, state.readyAt = "settling", now
        end
        return
    end
    if state.phase ~= "capturing" then return end
    local left, bottom, right, top, screenWidth, screenHeight = CaptureRect(cell, state)
    if not left or (not composite and UnderOccluder(left, bottom, right, top)) then
        DiscardCopy(cell, state)
        return
    end
    local ok, status, reason, _, width, height, path = pcall(api, cell.egFrozenHolder.texture, 1, state.slot,
        cell.sceneFileID or 0, state.sequence, state.token, left, bottom, right, top, screenWidth, screenHeight,
        ActorHandle(cell))
    -- A runtime that gave up on the composite says so here, before its copy is used.
    if ok and path ~= nil then ReadPath(path) end
    if not ok or status == 3 then
        state.phase, state.failedAt, state.reason = "failed", now, ok and reason or status
        state.failures = (state.failures or 0) + 1
        FreeSlot(state, cell)
        return
    end
    if status == 2 and type(width) == "number" and width > 0 and type(height) == "number" and height > 0 then
        -- A copy of the finished frame ran at a Present after the request; a window may
        -- have opened since. A copy taken at the tile's composite cannot hold one.
        if not composite and Covered(cell, state, now, 0, left, bottom, right, top) then
            DiscardCopy(cell, state)
            return
        end
        state.phase, state.width, state.height = "frozen", width, height
        -- The refresh is timed from the first picture, so a first copy that waited under a
        -- window is not taken again a moment later.
        state.frozenAt = state.frozenAt or now
        if not state.hovered then ShowFrozen(cell, state) end
    end
end

Tick = function()
    local api = Api()
    if not api or not Enabled() then
        local cells = {}
        for cell in pairs(tiles) do cells[#cells + 1] = cell end
        for _, cell in ipairs(cells) do
            local state = tiles[cell]
            if state.shown then ShowLive(cell, state) end
            FreeSlot(state, cell)
            state.phase, state.readyAt, state.width, state.frozenAt = "settling", GetTime(), nil, nil
        end
        -- Switched off (or no runtime): tiles stay live and nothing polls.
        if ticker then ticker:Cancel() end
        ticker, tickerInterval = nil, nil
        Frozen.paused = true
        return
    end
    local now = GetTime()
    -- The path can change between copies; a tile about to ask must know the current one.
    local okPath, _, path = pcall(api, 2)
    if okPath then ReadPath(path) end
    local cells, showing = {}, false
    for cell in pairs(tiles) do cells[#cells + 1] = cell end
    for _, cell in ipairs(cells) do
        local state = tiles[cell]
        if state then Poll(cell, state, now, api) end
        showing = showing or (state and state.shown and cell:IsVisible())
    end
    -- Lets the runtime's 10 s evidence log run while a page sits frozen.
    if showing then pcall(api, 3) end
    Schedule()
end


events = CreateFrame("Frame")
events:SetScript("OnEvent", function() Frozen.InvalidateAll() end)
-- Listens only once the Catalogue wakes (Core.lua).
local function listen()
    events:RegisterEvent("UI_SCALE_CHANGED")
    events:RegisterEvent("DISPLAY_SIZE_CHANGED")
end
if Catalogue.RegisterLoginCallback then Catalogue.RegisterLoginCallback(listen) else listen() end
