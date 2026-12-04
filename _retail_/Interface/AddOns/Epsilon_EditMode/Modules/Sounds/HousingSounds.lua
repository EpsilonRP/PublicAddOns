local _, EditMode = ...
-- Retail player housing's editor sounds, mapped onto the same moments in Edit Mode.
--
-- The cues come from HousingSoundData.lua, generated from the 12.1.5 sound kits by
-- tools/build_housing_sounds.py. Each cue plays retail's own kit (the December client tables carry
-- them, and the files are on the CDN), so the game picks the file, varies it and applies the kit's
-- volume as retail does. Every cue plays through the Sound Effects channel, so the game's Sound
-- Effects switch and volume slider set how loud it is.
--
-- Each Edit Mode moment matches the Blizzard code that plays the
-- same kit. Most cues follow state the runtime publishes (carry, gizmo drag, hover, selection,
-- behavior and tool); a few are called where the action happens.
local Sounds = {}
EditMode.HousingSounds = Sounds

local P = "EPSILON_EDIT_MODE_"
-- Retail sorts decor into Small, Medium and Large for its pickup and place sounds. Edit Mode
-- sizes the selection by its longest side, in yards.
local SMALL_BELOW, LARGE_FROM = 1, 2.5
-- How long a pickup waits for the runtime to publish the selection's size before it plays the
-- medium sound.
local SIZE_WAIT = 0.15
-- A carry that ends with no commit within this window was cancelled.
local COMMIT_WAIT = 0.12

local function now() return (GetTime and GetTime()) or (os and os.clock and os.clock()) or 0 end
local function data() return EditMode.HousingSoundData end
local function number(name) return tonumber(_G[P .. name]) end
local function mouseDown()
    return type(IsMouseButtonDown) == "function" and IsMouseButtonDown("LeftButton") and true or false
end
local function editing() return EditMode.IsEditMode and EditMode.IsEditMode() and true or false end

-- Settings ----------------------------------------------------------------------------------------
local function store()
    local db = EditMode.db or rawget(_G, "EpsilonEditModeDB")
    if type(db) ~= "table" then return nil end
    local settings = db.housingSounds
    if type(settings) ~= "table" then settings = {}; db.housingSounds = settings end
    if settings.enabled == nil then settings.enabled = true end
    -- Edit Mode had its own volume until the game's Sound Effects volume took over.
    settings.volume = nil
    return settings
end
function Sounds.Enabled()
    local settings = store()
    return settings == nil or settings.enabled ~= false
end

function Sounds.SetEnabled(value)
    local settings = store()
    if not settings then return false end
    settings.enabled = value and true or false
    if not settings.enabled then Sounds.StopAll() end
    return true
end

-- Playback ----------------------------------------------------------------------------------------
-- anywhere: the cue may play while Edit Mode is closed (the Catalogue can stay open outside it,
-- and leaving Edit Mode plays its own sound).
function Sounds.Active(anywhere)
    return data() ~= nil and Sounds.Enabled() and (anywhere or editing())
end

-- Whether a housing kit has played this session. A client without the December sound tables
-- cannot play them, and until one plays, Cue keeps the plain click the control always made.
local heard = false
local function playKit(kit)
    if type(PlaySound) ~= "function" then return false end
    local ok, willPlay, handle = pcall(PlaySound, kit, "SFX")
    if ok and willPlay then
        heard = true
        return true, handle
    end
    return false
end

local lastPlayed = {}
-- options: anywhere (see Active), minGap (seconds since this cue last played). The game applies
-- each kit's own cooldown and delay. Retail also plays a kit's child kits (SoundKitChild) with it;
-- 9.2.7's table lacks them, so they are the cue's layers and play here, at the same moment.
function Sounds.Play(cue, options)
    local spec = data() and data().cues[cue]
    if not spec or not Sounds.Active(options and options.anywhere) then return false end
    local minGap, time = options and options.minGap, now()
    if minGap and lastPlayed[cue] and time - lastPlayed[cue] < minGap then return false end
    lastPlayed[cue] = time
    -- A layer never plays without its kit: a cooldown that holds the kit holds the whole cue.
    if not playKit(spec.kit) then return false end
    for _, layer in ipairs(spec.layers or {}) do playKit(layer) end
    return true
end
-- A housing cue where one applies, or the plain interface click the control made before housing
-- sounds existed. With housing sounds off, every control sounds exactly as it used to.
function Sounds.Cue(cue, fallbackKit, options)
    if Sounds.Active(options and options.anywhere) then
        local played = Sounds.Play(cue, options)
        if played or heard then return played end
    end
    if fallbackKit and type(PlaySound) == "function" then pcall(PlaySound, fallbackKit) end
    return false
end
-- The plain click for a moment a housing cue already covers through the state watcher below.
function Sounds.Legacy(kit)
    if Sounds.Active() then return end
    if type(PlaySound) == "function" then pcall(PlaySound, kit) end
end

-- Retail loops HOUSING_EXPERTMODE_WHILE_HOLDING_AXIS while a gizmo handle is held: the kit and its
-- layer loop by themselves until they are stopped.
local loops = {}
function Sounds.StartLoop(cue)
    local spec = data() and data().cues[cue]
    if loops[cue] or not spec or not Sounds.Active() then return false end
    local played, handle = playKit(spec.kit)
    if not played then return false end
    local token = { handles = { handle }, fadeOut = spec.fadeOut }
    loops[cue] = token
    for _, layer in ipairs(spec.layers or {}) do
        local _, layerHandle = playKit(layer)
        token.handles[#token.handles + 1] = layerHandle
    end
    return true
end
function Sounds.StopLoop(cue)
    local token = loops[cue]
    loops[cue] = nil
    if not token or type(StopSound) ~= "function" then return end
    for _, handle in pairs(token.handles) do
        if handle then pcall(StopSound, handle, math.floor((token.fadeOut or 0) * 1000)) end
    end
end
function Sounds.StopAll()
    for cue in pairs(loops) do Sounds.StopLoop(cue) end
end

-- Sizes ---------------------------------------------------------------------------------------------
local function sizeOf(longest)
    if not longest or longest <= 0 then return nil end
    if longest < SMALL_BELOW then return "Small" end
    if longest < LARGE_FROM then return "Medium" end
    return "Large"
end
-- The foreground selection's size, from the dimensions the runtime publishes for it.
function Sounds.SelectionSize()
    local session = EditMode.Session
    local target = session and session.targets and session.targets[session.foreground]
    if not target or number("LITEDIMGEN") ~= target.generation
        or number("LITEDIMWORLD") ~= number("BRIDGEWORLD") then return nil end
    local x, y, z = number("LITEDIMX"), number("LITEDIMY"), number("LITEDIMZ")
    if not (x and y and z) then return nil end
    return sizeOf(math.max(x, y, z))
end
Sounds.SizeOf = sizeOf

-- State watcher -------------------------------------------------------------------------------------
-- Everything below runs only while Edit Mode is open, comparing this frame's published state
-- with the last one. Entering Edit Mode takes a fresh baseline, so restored settings stay silent.
local state = {}
local pending = {}   -- delayed decisions: { at = time, run = function }
local function later(delay, run) pending[#pending + 1] = { at = now() + delay, run = run } end

local function behavior()
    local runtime = EditMode.LayoutsRuntime
    if runtime and type(runtime.Behavior) == "function" then
        local ok, value = pcall(runtime.Behavior)
        if ok then return value end
    end
    return (number("GRABMODE") == 1 and "grab") or (number("DELETEMODE") == 1 and "cleanup") or "select"
end
local function snapOn()
    local db = EditMode.db
    return db and type(db.liteSnap) == "table" and db.liteSnap.enabled and true or false
end
local function gridShown()
    local snapping = EditMode.LayoutsSnapping
    if snapping and type(snapping.GridShow) == "function" then
        local ok, value = pcall(snapping.GridShow)
        if ok then return value end
    end
    return nil
end
local function wheelMode()
    local controls = EditMode.LiteControls
    if controls and type(controls.GetWheelMode) == "function" then
        local ok, value = pcall(controls.GetWheelMode)
        if ok then return value end
    end
    return nil
end
-- Settings whose change is a sub-mode toggle in retail's terms, and the cue each plays.
local TOGGLES = {
    { "snap", snapOn, "toggle" },
    { "space", function() return number("SPACE") end, "toggle" },
    { "pivot", function() return number("LITEPIVOTPOINT") end, "toggle" },
    { "origins", function() return number("ORIGINSELECT") end, "toggle" },
    { "wheel", wheelMode, "toggle" },
    { "grid", gridShown, "grid" },
}

local function shortcut()
    -- Key bindings stamp the frame they ran in (InputGuard), mouse clicks do not.
    local at = EditMode.lastBindingAt
    return at and now() - at < 0.15
end

local function baseline()
    state.carry = number("CARRYACTIVE") == 1
    state.drag, state.gizmo = false, false
    state.hover = number("HOVERFID") or 0
    state.lastHover, state.hoverGoneAt = state.hover, nil
    state.gizmoHover, state.axisHoverAt = number("GIZMOHOVER"), nil
    state.wheel, state.snapStep = number("WHEELSEQ"), number("SNAPSTEPSEQ")
    state.foreground = EditMode.Session and EditMode.Session.foreground or 0
    state.lastForeground = state.foreground
    state.behavior = behavior()
    state.tool = number("MODE")
    state.adopt = number("ADOPTSEQ")
    state.toggles = {}
    for _, item in ipairs(TOGGLES) do state.toggles[item[1]] = item[2]() end
    state.mouse = mouseDown()
    state.mouseDownAt, state.mouseUpAt = nil, nil
    state.carryEndedAt, state.carryStartedAt, state.adoptAt, state.quietUntil = nil, nil, nil, nil
    state.placedAt, state.carrySize = nil, nil
    pending = {}
end
-- Whether a placement committed at or after time (allowing for the commit arriving a frame early).
local function placedSince(time)
    return state.placedAt ~= nil and state.placedAt >= time - COMMIT_WAIT
end

-- A pickup plays by size, so it waits briefly for the runtime's dimensions of the new selection.
local function pickup()
    local started = now()
    local function try()
        local size = Sounds.SelectionSize()
        if not size and now() - started < SIZE_WAIT then later(0.02, try); return end
        state.carrySize = size or state.carrySize
        Sounds.Play("pickup" .. (size or "Medium"))
    end
    try()
end

local function carryChanged(carry, time)
    if carry then
        -- A carry that resumes right after ending (a replacement or adoption handoff) is the
        -- same pickup: no second sound, and the end is not a cancel.
        local resumed = state.carryEndedAt and time - state.carryEndedAt < 0.25 and not placedSince(state.carryEndedAt)
        state.carryStartedAt, state.carryEndedAt = time, nil
        if not resumed then state.carrySize = nil; pickup() end
        return
    end
    state.carryEndedAt = time
    local ended = time
    later(COMMIT_WAIT, function()
        if state.carry or state.carryEndedAt ~= ended or placedSince(ended) then return end
        if state.quietUntil and now() < state.quietUntil then return end
        Sounds.Play("cancel")
    end)
end

-- Whether a gizmo handle is held, and the tool it belongs to. The press never reaches the game
-- (the runtime keeps world clicks), so Lua cannot see the mouse button: the runtime publishes
-- GIZMODRAG.
local function gizmoHeld()
    local mode = number("GIZMODRAG")
    if mode == nil then return false end
    return mode ~= 0, mode
end

local function dragChanged(time)
    local dragging = number("DRAGGING") == 1
    local gizmo, tool = gizmoHeld(time)
    if gizmo and not state.gizmo then
        state.gizmo, state.gizmoTool = true, tool
        -- Retail plays these for Translate and Rotate only, per its sound design.
        state.gizmoSounding = tool == 1 or tool == 2
        if state.gizmoSounding then
            Sounds.Play("axisDown")
            Sounds.StartLoop("axisHold")
        end
    elseif not gizmo and state.gizmo then
        state.gizmo = false
        Sounds.StopLoop("axisHold")
        if state.gizmoSounding then Sounds.Play("axisUp") end
        state.gizmoSounding = false
    end
    state.drag = dragging
end

local function selectionChanged(foreground, time)
    if foreground == 0 or foreground == state.lastForeground then return end
    state.lastForeground = foreground
    -- The runtime starts a new foreground generation only for a selection: a world click, box or
    -- lasso, a list, or an adoption. Adoptions that hand a new spawn or paste to the cursor have
    -- their own pickup and place sounds. (World clicks never reach the game, so the mouse
    -- button cannot tell a click apart.)
    if state.adoptAt and time - state.adoptAt < 1 then return end
    later(0.06, function()
        -- A Grab pickup has its own sound, and Clean Up and Paint clicks act rather than select.
        if state.carry or (state.carryStartedAt and now() - state.carryStartedAt < 0.3)
            or behavior() ~= "select" then return end
        Sounds.Play("select")
    end)
end

local function settingsChanged(time)
    local cue
    local value = behavior()
    if value ~= state.behavior then
        state.behavior = value
        state.quietUntil = time + 0.2   -- switching behavior retires a carry without a cancel sound
        cue = shortcut() and "modeShortcut" or "mode"
    end
    value = number("MODE")
    if value ~= state.tool then
        state.tool = value
        cue = "tool"                    -- retail plays only the sub-mode sound for a shortcut
    end
    for _, item in ipairs(TOGGLES) do
        value = item[2]()
        if value ~= state.toggles[item[1]] then
            state.toggles[item[1]] = value
            cue = cue or item[3]
        end
    end
    -- A control that already played this cue itself (the old Tint toggle) is not repeated.
    if cue then Sounds.Play(cue, { minGap = 0.1 }) end
end

local hookedList
local function hookList()
    local frame = rawget(_G, "EpsilonEditModeFind")
    if hookedList or not frame or type(frame.HookScript) ~= "function" then return end
    hookedList = true
    frame:HookScript("OnShow", function() Sounds.Play("listOpen") end)
    -- The window is made on first use and shown at once, a frame before this hook exists.
    if type(frame.IsShown) == "function" and frame:IsShown() then Sounds.Play("listOpen") end
    -- Closing Edit Mode hides the list with the bar; the exit sound covers that.
    frame:HookScript("OnHide", function() if editing() then Sounds.Play("listClose") end end)
end

local function tick()
    local time = now()
    if #pending > 0 then
        local due = pending
        pending = {}
        for _, item in ipairs(due) do
            if time >= item.at then pcall(item.run) else pending[#pending + 1] = item end
        end
    end
    local mouse = mouseDown()
    if mouse and not state.mouse then state.mouseDownAt = time
    elseif not mouse and state.mouse then state.mouseUpAt = time end
    state.mouse = mouse
    local adopt = number("ADOPTSEQ")
    if adopt ~= state.adopt then state.adopt, state.adoptAt = adopt, time end

    local carry = number("CARRYACTIVE") == 1
    if carry ~= state.carry then state.carry = carry; carryChanged(carry, time) end
    dragChanged(time)

    -- A gizmo part under the pointer (the runtime publishes it): retail's axis hover,
    -- held back while a handle is dragged and for a quarter second after the last one, as retail
    -- does for overlapping handle shapes.
    local handle = number("GIZMOHOVER")
    if handle ~= state.gizmoHover then
        state.gizmoHover = handle
        if handle and handle ~= 0 and not state.gizmo and not loops.axisHold
            and not (state.axisHoverAt and time - state.axisHoverAt < 0.25) then
            state.axisHoverAt = time
            Sounds.Play("axisHover")
        end
    end
    -- Wheel turns and scales of a carried, placed or plane-dragged object, and grid snaps of a
    -- carried or placed one. The runtime counts both only while they apply.
    local wheel = number("WHEELSEQ")
    if wheel and state.wheel and wheel ~= state.wheel then Sounds.Play("wheelTurn", { minGap = 0.04 }) end
    state.wheel = wheel
    local snapStep = number("SNAPSTEPSEQ")
    if snapStep and state.snapStep and snapStep ~= state.snapStep then Sounds.Play("gridStep", { minGap = 0.03 }) end
    state.snapStep = snapStep

    -- Retail's very quiet hover plays when the pointer reaches another object. The runtime's
    -- hover can drop for a frame on the same object, so a return to it within 0.4 s is not new.
    local hover = number("HOVERFID") or 0
    if hover ~= state.hover then
        if hover == 0 then state.hoverGoneAt = time end
        state.hover = hover
        local returned = hover == state.lastHover and state.hoverGoneAt and time - state.hoverGoneAt < 0.4
        if hover ~= 0 and not returned and not (handle and handle ~= 0) and not state.carry and not state.drag
            and not mouse and number("PREVIEWACTIVE") ~= 1 then
            Sounds.Play("hover", { minGap = 0.08 })
        end
        if hover ~= 0 then state.lastHover = hover end
    end

    local foreground = EditMode.Session and EditMode.Session.foreground or 0
    if foreground ~= state.foreground then
        state.foreground = foreground
        selectionChanged(foreground, time)
    end
    settingsChanged(time)
    hookList()
end

local watcher = CreateFrame and CreateFrame("Frame")
local function run(_, _)
    local ok, err = pcall(tick)
    if not ok and not Sounds.reported then
        Sounds.reported = true
        if geterrorhandler then geterrorhandler()(err) end
    end
end
local function startWatching()
    if not watcher then return end
    baseline()
    watcher:SetScript("OnUpdate", run)
end
local function stopWatching()
    if watcher then watcher:SetScript("OnUpdate", nil) end
    Sounds.StopAll()
end

-- Hooks called by the edit session, deletion and the Catalogue ------------------------------------
local placedBatch, placedBatchAt
-- Every commit the runtime releases passes here once. A Grab drop or Shift stamp commits the
-- full pose (tool 4) while the object is on the cursor, or just after it leaves.
local function commit(op)
    if not watcher or not editing() or type(op) ~= "table" or op.tool ~= 4 then return end
    local time = now()
    if not state.carry and not (state.carryEndedAt and time - state.carryEndedAt < 0.3) then return end
    if op.batch then
        -- A multi-object drop commits each member; it is one placement.
        if placedBatch == op.batch and placedBatchAt and time - placedBatchAt < 1 then return end
        placedBatch, placedBatchAt = op.batch, time
    end
    if not op.duplicate and state.placedAt and time - state.placedAt < 0.3 then return end
    state.placedAt = time
    Sounds.Play("place" .. (Sounds.SelectionSize() or state.carrySize or "Medium"))
end
-- The edit session calls these on its hot path: a sound fault must never reach it.
function Sounds.OnCommit(op) pcall(commit, op) end
-- The server refused an edit: retail's invalid placement sound.
function Sounds.OnFinish(_, status)
    if status ~= 2 or not editing() then return end
    pcall(Sounds.Play, "invalid", { minGap = 0.4 })
end
function Sounds.OnDeleted()
    Sounds.Play("erase", { minGap = 0.15 })
end

local placementCancelled
local function catalogueSize(idx)
    local cat = EditMode.Cat
    local wmo = cat and cat.Data and type(cat.Data.IsWMO) == "function" and idx and select(2, pcall(cat.Data.IsWMO, idx))
    return wmo == true and "Large" or "Medium"
end
local function watchCatalogue()
    local cat = EditMode.Cat
    if Sounds.catalogueWatched or not (cat and type(cat.On) == "function") then return end
    Sounds.catalogueWatched = true
    cat.On("PLACEMENT_PREVIEW", function(idx)
        placementCancelled = nil
        state.quietUntil = now() + 0.2   -- starting a placement drops any carry without a cancel
        Sounds.Play("pickup" .. catalogueSize(idx))
    end)
    cat.On("PLACEMENT_COMMITTED", function(idx)
        Sounds.Play("place" .. catalogueSize(idx))
    end)
    cat.On("PLACEMENT_CANCELLED", function()
        -- Picking another tile cancels the old preview first; only a real cancel sounds.
        local token = {}
        placementCancelled = token
        later(0.05, function()
            if placementCancelled == token and editing() then Sounds.Play("cancel") end
        end)
    end)
    cat.On("SPAWN_FAILED", function() Sounds.Play("invalid", { minGap = 0.4 }) end)
end

local function hookDeletions()
    local nearby = EditMode.NearbyObjects
    if Sounds.deletionsHooked or not nearby or type(hooksecurefunc) ~= "function" then return end
    Sounds.deletionsHooked = true
    -- Every confirmed deletion (single, multi, group and Redo) updates the Nearby list.
    for _, name in ipairs({ "OnDeleted", "OnDeletedMany" }) do
        if type(nearby[name]) == "function" then
            hooksecurefunc(nearby, name, function() pcall(Sounds.OnDeleted) end)
        end
    end
end

if EditMode.RegisterEditModeCallback then
    EditMode.RegisterEditModeCallback(function()
        Sounds.Play("enter")
        startWatching()
    end, function()
        stopWatching()
        Sounds.Play("exit", { anywhere = true })
    end)
end
local whenAwake = EditMode.WhenAwake or EditMode.RegisterLoginCallback
if whenAwake then
    whenAwake(function()
        store()
        watchCatalogue()
        hookDeletions()
    end)
end
