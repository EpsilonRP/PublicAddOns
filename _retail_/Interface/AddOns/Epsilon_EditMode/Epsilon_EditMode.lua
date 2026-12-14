local ADDON, EditMode = ...
-- Packed images are drawn from their sprite sheet (the Catalogue's Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = EditMode.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetCoord(texture, ...) local s = EditMode.Sheets; if s then return s.TexCoord(texture, ...) end return texture:SetTexCoord(...) end
local function SheetButton(button, kind, file, blend) local s = EditMode.Sheets; if s then return s.Button(button, kind, file, blend) end if blend ~= nil then return button["Set" .. kind .. "Texture"](button, file, blend) end return button["Set" .. kind .. "Texture"](button, file) end
-- Epsilon Edit Mode: a toggleable world-editing layer for Epsilon.
-- It owns edit-mode state, dedicated bindings, selection, placement integration,
-- and object-manipulation tools. The native transform gizmo is one component.
--
--   EDIT MODE MENU: shared selected-object controls, available inside or outside
--     world Edit Mode. Existing internal Lite names preserve compatibility.
--   WORLD EDIT MODE: adds world picking, highlights, modal tools and shortcuts.
--     Its state is independent of the menu window.
--
-- The toolbar follows the housing editor's layout (editor button 68x68 at TOP y=-30, etc.).
--
-- The runtime draws the gizmo on the selected object and, on release, publishes the
-- transform (EPSILON_EDIT_MODE_SEQ + fields), which the object service sends to the server.
--
-- Epsilon_GameobjectCatalogue owns browsing, its data, and its module bus. The explicit
-- CatalogueIntegration adapter connects this editor's transport and spawn-adoption handoff.

-- State the DLL reads --------------------------------------------------------------------
EPSILON_EDIT_MODE_ACTIVE   = 0
EPSILON_EDIT_MODE_LITEACTIVE = 0 -- Lite tools; RefreshActivity owns it once Edit Mode wakes
EPSILON_EDIT_MODE_MODE     = 1   -- 1=Move 2=Rotate 3=Scale
EPSILON_EDIT_MODE_EDITMODE = 0   -- 1 while housing edit mode is active (enables world-pick/hover)
EPSILON_EDIT_MODE_UIHOVER  = 0   -- 1 when Lua UI or the inactive-hover option blocks world pointer feedback
EPSILON_EDIT_MODE_KEYBOARD_FOCUS = EPSILON_EDIT_MODE_KEYBOARD_FOCUS or 0 -- 1 while text/capture owns keyboard input
EPSILON_EDIT_MODE_PLAYER_FACING = 0 -- GetPlayerFacing(), radians; sampled for character-relative arrows
EPSILON_EDIT_MODE_SPACE    = 1   -- gizmo pivot orientation: 0=world/global 1=local ("P" toggles)
EPSILON_EDIT_MODE_CLROVR_ADOPT = 0 -- qualifies CLROVR: 1=catalogue adoption, 0=ordinary clear/failure
-- Each state color drives both its native outline and flat body highlight.
EPSILON_EDIT_MODE_OUTLINE_R = 168 / 255
EPSILON_EDIT_MODE_OUTLINE_G = 82 / 255
EPSILON_EDIT_MODE_OUTLINE_B = 1
EPSILON_EDIT_MODE_SELECTED_OUTLINE_R = 0x34 / 255
EPSILON_EDIT_MODE_SELECTED_OUTLINE_G = 0xE4 / 255
EPSILON_EDIT_MODE_SELECTED_OUTLINE_B = 0xED / 255
EPSILON_EDIT_MODE_NATIVE_GLOW_OUTLINE_ALPHA = 1.0
EPSILON_EDIT_MODE_NATIVE_GLOW_BODY_INTENSITY = 0.02
-- Snapping. G controls persistent snapping; held Ctrl temporarily inverts it. Held V does
-- vertex snapping. The runtime clamps every value again.
EPSILON_EDIT_MODE_SNAP      = 0    -- persistent master switch (G); Ctrl temporarily inverts
EPSILON_EDIT_MODE_SNAPMOVE  = 1    -- move snap mode: 1 = fixed grid, 2 = object dimensions
EPSILON_EDIT_MODE_SNAPGRID  = 1.0  -- grid size in world units (grid mode)
EPSILON_EDIT_MODE_SNAPMULT  = 1.0  -- step multiplier: 0.25 / 0.5 / 1 / 2 / 4
EPSILON_EDIT_MODE_SNAPROT   = 15   -- rotation increment in degrees
EPSILON_EDIT_MODE_SNAPSCALE = 0.1  -- snapped scale step; LiteControls publishes Precision's
EPSILON_EDIT_MODE_TARGET_ALIGN_SNAP_90 = 1 -- Rotate+T keeps the nearest target-relative quarter-turn
EPSILON_EDIT_MODE_VSNAP     = 1    -- vertex snapping (hold V) enabled
EPSILON_EDIT_MODE_VSNAPRAD  = 22   -- vertex snap acquire radius, pixels
-- Explicit edit-target identity. TARGETGEN is the DLL's real-click generation; TARGETSPAWN_LO/HI are
-- nonzero only after that click has resolved to a server spawnId. Every transform carries both back
-- and is rejected if either changed, so coordinates can never leak onto the previous selection.
EPSILON_EDIT_MODE_SELGEN           = 0
EPSILON_EDIT_MODE_TARGETGEN        = 0
EPSILON_EDIT_MODE_TARGETSPAWN_LO   = 0
EPSILON_EDIT_MODE_TARGETSPAWN_HI   = 0
EPSILON_EDIT_MODE_COMMITTARGETGEN  = 0
EPSILON_EDIT_MODE_COMMITTARGETSPAWN_LO = 0
EPSILON_EDIT_MODE_COMMITTARGETSPAWN_HI = 0
-- Local selection and identity mailboxes use four uint32 words for exact 128-bit GUIDs.
-- Server identification uses ObjectService QUERY after HELLO.
EPSILON_EDIT_MODE_GUIDRESSEQ    = 0
EPSILON_EDIT_MODE_GUIDRESREQID  = 0
EPSILON_EDIT_MODE_GUIDRESSTATUS = 0
EPSILON_EDIT_MODE_GUIDRESSPAWN_LO, EPSILON_EDIT_MODE_GUIDRESSPAWN_HI = 0, 0
EPSILON_EDIT_MODE_GUIDRES_LOW_LO,  EPSILON_EDIT_MODE_GUIDRES_LOW_HI  = 0, 0
EPSILON_EDIT_MODE_GUIDRES_HIGH_LO, EPSILON_EDIT_MODE_GUIDRES_HIGH_HI = 0, 0
-- Delete-request result. Selection deletes normally reuse the resolved target spawn; Cleanup-tool
-- mouseovers resolve without replacing the editor's current selection. DELSEQ is published last.
EPSILON_EDIT_MODE_DELSTATUS = 1
EPSILON_EDIT_MODE_DELSPAWN_LO, EPSILON_EDIT_MODE_DELSPAWN_HI = 0, 0
-- Ctrl-C mouseover fallback. Native snapshots the authoritative hover GUID when Lua explicitly
-- requests it, then publishes the tuple for the same server-compatible resolver used by Cleanup.
EPSILON_EDIT_MODE_COPYHOVERSTATUS = 1
EPSILON_EDIT_MODE_COPYHOVERREQID = 0
EPSILON_EDIT_MODE_COPYHOVERSEQ = 0
-- Ctrl-C's protected Lua binding bumps this only when there is no selection. Native snapshots the
-- authoritative hover on the next Pump and answers through the COPYHOVER payload above.
EPSILON_EDIT_MODE_COPYHOVERREQSEQ = 0
-- Feature batch: grab polish + placement + tint + grid + vertex. Every value re-clamped DLL-side.
EPSILON_EDIT_MODE_GRABROT    = 15   -- free scroll-rotate deg/notch in grab
EPSILON_EDIT_MODE_GRABSCALE  = 1.1  -- Alt+scroll uniform-scale factor/notch
EPSILON_EDIT_MODE_SMOOTH_MOVE_SPEED = 4.0 -- free Arrow/Page movement speed in yards per second
EPSILON_EDIT_MODE_ARROW_DIRECTION_SOURCE = 0 -- Nudge key reference: 0 camera, 1 character, 2 model
EPSILON_EDIT_MODE_WMOPIVOT   = 1    -- rest WMOs by pivot (1) vs lowest mesh point (0)
EPSILON_EDIT_MODE_PLACEMENT_BASE = 2 -- 0 origin, 1 bounding box, 2 visible mesh
EPSILON_EDIT_MODE_SNAPGRIDVIZ= 1    -- draw the active snap grid overlay
EPSILON_EDIT_MODE_VPIVOT     = 1    -- hold-V click in Rotate/Scale to pivot about a vertex
EPSILON_EDIT_MODE_GRABVSNAP  = 1    -- hold V in grab for vertex snapping
EPSILON_EDIT_MODE_ORIGINSELECT = 1  -- O: origin circles for hard-to-click gameobjects
EPSILON_EDIT_MODE_ORIGIN_SCOPE = 0  -- 0 objects without a collision mesh (or visible mesh), 1 all objects
EPSILON_EDIT_MODE_GIZMO_READOUT = 0 -- 1 shows how far a gizmo drag moved, turned or scaled (Settings; Options.lua)
-- Origin selector visibility bridge. Character falloff is full opacity through START, fades to
-- invisible/unselectable at END (0..249 / 1..250 yd, always at least a one-yard interval).
EPSILON_EDIT_MODE_ORIGIN_DISTANCE_FADE = 1
EPSILON_EDIT_MODE_ORIGIN_FADE_START = 12
EPSILON_EDIT_MODE_ORIGIN_FADE_END = 68
-- Cursor fade is independent of character-distance fading. Base alpha is 20..60 percent and
-- the radius is screen-space pixels; touching an origin point reaches full opacity.
EPSILON_EDIT_MODE_ORIGIN_CURSOR_FADE = 1
EPSILON_EDIT_MODE_ORIGIN_CURSOR_BASE_ALPHA = 0.20
EPSILON_EDIT_MODE_ORIGIN_CURSOR_RADIUS = 140
EPSILON_EDIT_MODE_GRABSPAWN  = 0    -- bumped by AdoptSpawn: DLL auto-carries the fresh catalogue spawn
EPSILON_EDIT_MODE_TINTMODE   = 0    -- tint mode active (Shift-2)
EPSILON_EDIT_MODE_DELETEMODE = 0    -- cleanup/delete mode active (configurable binding)
EPSILON_EDIT_MODE_EYEDROP    = 0    -- eyedropper armed
EPSILON_EDIT_MODE_EYEDROPSEQ = 0    -- DLL publishes an exact source GUID
EPSILON_EDIT_MODE_EYEDROP_REQUEST = 0
-- Client-local tint/overlay preview bridge. Native uses the exact one-field object update for tint
-- and a stable selected-M2 additive material path for overlay; only mouse-up/typed commits issue an
-- authoritative command.
EPSILON_EDIT_MODE_TINTPREVIEW   = 0
EPSILON_EDIT_MODE_TINTPREVIEW_R = 100
EPSILON_EDIT_MODE_TINTPREVIEW_G = 100
EPSILON_EDIT_MODE_TINTPREVIEW_B = 100
EPSILON_EDIT_MODE_TINTPREVIEW_S = 100
EPSILON_EDIT_MODE_TINTPREVIEW_T = 0
EPSILON_EDIT_MODE_TINTPREVIEW_MODE = 1
EPSILON_EDIT_MODE_TINTPREVIEW_KEEP = 0
EPSILON_EDIT_MODE_MAPID = 0
-- Persistent tint metadata retained by the picker. Mode is 0 for an untinted object, 1 for tint,
-- and 2 for overlay; BASE_SPELL covers an untinted object that already has `.gob spell`.
EPSILON_EDIT_MODE_TINTBASE_MODE  = 0
EPSILON_EDIT_MODE_TINTBASE_R     = 100
EPSILON_EDIT_MODE_TINTBASE_G     = 100
EPSILON_EDIT_MODE_TINTBASE_B     = 100
EPSILON_EDIT_MODE_TINTBASE_S     = 100
EPSILON_EDIT_MODE_TINTBASE_T     = 0
EPSILON_EDIT_MODE_TINTBASE_SPELL = 0
-- Catalogue pure-visual placement. A catalogue click publishes fileid + begin edge. The DLL returns
-- a final transform only after the user clicks a surface; the real server spawn happens afterward.
EPSILON_EDIT_MODE_PLACEFID       = 0
EPSILON_EDIT_MODE_PLACEDISPLAYID = 0    -- absolute GameObjectDisplayInfo row used by native M2 owner
EPSILON_EDIT_MODE_PLACEGHOST     = 1    -- 0 = WMO visual, 1 = standalone in-world M2 ghost
EPSILON_EDIT_MODE_PLACEBEGINSEQ  = 0
EPSILON_EDIT_MODE_PLACEACKSEQ    = 0    -- native echoes PLACEBEGINSEQ after attempting ghost creation
EPSILON_EDIT_MODE_PLACEACKOK     = 0    -- 1 only when the requested in-world preview was created
EPSILON_EDIT_MODE_PLACESEQ       = 0
EPSILON_EDIT_MODE_PLACECANCELSEQ = 0
EPSILON_EDIT_MODE_PLACEREPEAT    = 0    -- 1 = Shift-click spawned one copy; keep preview active
EPSILON_EDIT_MODE_PLACEX, EPSILON_EDIT_MODE_PLACEY, EPSILON_EDIT_MODE_PLACEZ = 0, 0, 0
EPSILON_EDIT_MODE_PLACEYAW, EPSILON_EDIT_MODE_PLACESCALE = 0, 1
-- A catalogue record whose name proves neither WMO nor M2 asks the DLL which preview its file
-- needs. The DLL answers in ASSETFAMILY (1 WMO, 2 M2, 0 neither), echoes the sequence in
-- ASSETFAMILY_ACK and advertises ASSETFAMILY_CAP; Lua writes only these two.
EPSILON_EDIT_MODE_ASSETFAMILY_FDID = 0
EPSILON_EDIT_MODE_ASSETFAMILY_SEQ  = 0
-- Collision placement (grab mode). RAYFLAGS is the DLL's surface preset. Edit Mode always uses
-- 1 (all solid: decor rests on decor); the old Lands on choices (0, 2, 3) were removed.
EPSILON_EDIT_MODE_GRABMODE   = 0   -- 1 = carrying the selection on the cursor (toolbar / Shift-1)
EPSILON_EDIT_MODE_RAYFLAGS   = 1   -- collision filter preset (1 = all solid: decor rests on decor)
-- Written by the DLL every pump. These are level signals (not delayed edge sequences) so cursor
-- feedback follows the native world picker and pure-visual carry/placement state immediately.
EPSILON_EDIT_MODE_HOVERABLE  = 0
EPSILON_EDIT_MODE_HOVERFID   = 0 -- hovered M2/WMO FileDataID, published by the native picker
EPSILON_EDIT_MODE_HOVERTOOLTIP = 1
EPSILON_EDIT_MODE_HOVERTOOLTIP_HIDE_BRACKETS = 1
EPSILON_EDIT_MODE_CARRYACTIVE = 0
EPSILON_EDIT_MODE_PREVIEWACTIVE = 0

-- ========================================================================================
-- Addon contract: callback registries, verb table, module bus
--   Every registry iterates inside pcall and routes failures to geterrorhandler(), so a
--   broken module can never abort an edit-mode transition or a login restore.
-- ========================================================================================
EditMode.CHAT_SENTINEL = "|cff4594c1[Epsilon Edit Mode]|r"
local Feedback = EditMode.Feedback or _G.EpsilonFeedback
-- A code in plain words (EditMode.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if EditMode.ReasonText then return EditMode.ReasonText(reason, context, rest) end
    return reason
end

local function safecall(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then geterrorhandler()(err) end
end

local editModeCallbacks = {}
function EditMode.RegisterEditModeCallback(onEnter, onExit)
    editModeCallbacks[#editModeCallbacks + 1] = { onEnter, onExit }
end
local function FireEditMode(entering)
    for i = 1, #editModeCallbacks do
        local fn = editModeCallbacks[i][entering and 1 or 2]
        if fn then safecall(fn) end
    end
end

local loginCallbacks, loginFired = {}, false
function EditMode.RegisterLoginCallback(fn)
    if type(fn) ~= "function" then return end
    loginCallbacks[#loginCallbacks + 1] = fn
    if loginFired then safecall(fn) end   -- late registration (LoD/reload) still runs
end
local function FireLogin()
    loginFired = true
    for i = 1, #loginCallbacks do safecall(loginCallbacks[i]) end
end

EditMode.slash = {}   -- verb -> function(rest); seeded at the bottom of this file

-- Full Edit Mode requires the catalogue addon. Publish its existing services before the
-- selection filter loads; CatalogueIntegration registers the host later.
local Catalogue = _G.EpsilonGameobjectCatalogue
EditMode.Cat = Catalogue and Catalogue.Cat

-- Server command transport. All operations share one selection-dependent lane.
EditMode.transportEpoch = 1
function EditMode.ContextMatches(context) return context == EditMode.GetOperationContext() end
function EditMode.GetSelectionToken()
    return tonumber(EPSILON_EDIT_MODE_FOREGROUNDGEN) or 0
end
local rawSend
if EpsilonLib and EpsilonLib.AddonCommands and EpsilonLib.AddonCommands.Register then
    local registered = { pcall(EpsilonLib.AddonCommands.Register, "EpsilonEditMode") }
    if registered[1] and type(registered[2]) == "function" then rawSend = registered[2] end
end
EditMode.sendIsFallback = not rawSend
EditMode.Transactions = EditMode.TransactionCoordinator.New({
    send = rawSend, after = function(delay, fn) C_Timer.After(delay, fn) end,
    now = GetTime, context = EditMode.GetOperationContext,
    onStatus = function(op, status)
        -- Warn once while the reply is late. A final "unknown" is reported by the operation's
        -- owner, which knows what the player should check.
        if status == "unknown" and not op.identificationResolved and not op.finished
            and not op.pendingNoticeShown then
            op.pendingNoticeShown = true
            Feedback.Warning("Still waiting for the server.")
        end
    end,
})
function EditMode.ExtractCreatedSpawnId(rows)
    return EditMode.TransactionCoordinator.ParseCreatedSpawn(rows)
end
function EditMode.SubmitCommands(commands, cb, override, options, single)
    options = options or {}
    local op, reason = EditMode.Transactions:Submit({
        commands = commands, steps = options.steps, single = single, callback = cb,
        kind = options.kind or "command", target = options.target,
        context = options.context or EditMode.GetOperationContext(), override = override,
        timeout = options.timeout, onStatus = options.onStatus, onStep = options.onStep,
    })
    if not op then
        if EditMode.OperationLog then pcall(EditMode.OperationLog.Add, "error", "Command", reason or "Command unavailable") end
        if type(cb) == "function" then cb(false, { tostring(reason or "Command unavailable") },
            { status = "rejected", reason = reason })
        else Feedback.Error(plainReason(reason or "unavailable")) end
    end
    return op, reason
end
local function send(command, cb, override, options)
    return EditMode.SubmitCommands({command}, cb, override, options, true)
end
EditMode.send = send
function EditMode.sendChain(commands, cb, override, options)
    return EditMode.SubmitCommands(commands, cb, override, options, false)
end

local function fnum(n)
    n = tonumber(n) or 0
    if math.floor(n) == n then return tostring(n) end
    return (("%.14f"):format(n):gsub("%.?0+$", ""))
end
EditMode.fnum = fnum

-- Spawn IDs are uint64 in EpsilonCore, while Lua 5.1 numbers retain integer precision only through
-- 2^53. Keep every native boundary as two exact uint32 words and every addon/server boundary as a
-- decimal string. The arithmetic below never exceeds ~4.3e10, safely inside Lua's exact range.
local U32 = 4294967296
local function u32Word(v)
    v = tonumber(v)
    if not v or v < 0 or v >= U32 or v ~= math.floor(v) then return nil end
    return v
end

local function u64WordsToDecimal(lo, hi)
    lo, hi = u32Word(lo), u32Word(hi)
    if not (lo and hi) then return nil end
    local src = tostring(hi)
    local out, carry = {}, lo
    for i = #src, 1, -1 do
        local v = tonumber(src:sub(i, i)) * U32 + carry
        out[#out + 1] = tostring(v % 10)
        carry = math.floor(v / 10)
    end
    while carry > 0 do
        out[#out + 1] = tostring(carry % 10)
        carry = math.floor(carry / 10)
    end
    if #out == 0 then return "0" end
    local s = {}
    for i = #out, 1, -1 do s[#s + 1] = out[i] end
    return table.concat(s)
end

EditMode.U64WordsToDecimal = u64WordsToDecimal

local function decimalToU64Words(value)
    local s = tostring(value or "")
    if not s:match("^%d+$") then return nil end
    s = s:gsub("^0+", "")
    if s == "" then return 0, 0 end
    local limb = { 0, 0, 0, 0 } -- little-endian base-65536
    for p = 1, #s do
        local carry = tonumber(s:sub(p, p))
        for i = 1, 4 do
            local v = limb[i] * 10 + carry
            limb[i] = v % 65536
            carry = math.floor(v / 65536)
        end
        if carry ~= 0 then return nil end
    end
    return limb[1] + limb[2] * 65536, limb[3] + limb[4] * 65536
end

-- Preview rotation accumulates freely in either direction, while the atomic spawn command's
-- `turn` option accepts one canonical revolution only. Normalize at the Lua/server boundary.
local function normalizeDegrees(n)
    n = tonumber(n) or 0
    if n ~= n or n == math.huge or n == -math.huge then return 0 end
    n = n % 360
    if n < 0 then n = n + 360 end
    return n
end

local function e2q(x, y, z)
    local xr, yr, zr = math.rad(x), math.rad(y), math.rad(z)
    local cx, sx = math.cos(xr*0.5), math.sin(xr*0.5)
    local cy, sy = math.cos(yr*0.5), math.sin(yr*0.5)
    local cz, sz = math.cos(zr*0.5), math.sin(zr*0.5)
    local w = cz*cy*cx + sz*sy*sx
    local X = cz*cy*sx - sz*sy*cx
    local Y = cz*sy*cx + sz*cy*sx
    local Z = sz*cy*cx - cz*sy*sx
    local l = math.sqrt(w*w + X*X + Y*Y + Z*Z)
    w, X, Y, Z = w/l, X/l, Y/l, Z/l
    if w < 0 then w, X, Y, Z = -w, -X, -Y, -Z end
    return X, Y, Z, w
end
EditMode.e2q = e2q

-- Edit Mode bindings --------------------------------------------------------------------
-- One saved map drives both Lua override bindings and the native DLL's physical-key polling.
-- Native/gesture actions intentionally accept one physical key rather than a chord: Windows gives
-- the DLL key state, while WoW's override layer protects the same key from gameplay bindings.
do
local BINDING_DEFAULTS = {
    enterEditMode = "CTRL-TAB", gizmoDial = "TAB", selectPick = "",
    move = "SHIFT-1", rotate = "SHIFT-2", scale = "SHIFT-3", pivot = "SHIFT-P",
    cycleMousewheelRotation = "R",
    vertexSnap = "V", targetAlign = "T", boxSelect = "B",
    selectToggle = "1", grab = "2", cleanup = "4", paint = "3", catalogue = "K", lasso = "C", nearby = "N",
    snapToggle = "G", origins = "O",
    copy = "CTRL-C", paste = "CTRL-V",
    selectGroup = "", selectGroupClick = "ALT", addGroups = "", disbandGroup = "",
    undo = "CTRL-Z", redo = "CTRL-Y",
    nudgeTurnLeft = ",", nudgeTurnRight = ".", nudgeScaleDown = "[", nudgeScaleUp = "]",
    delete = "DELETE",
    nudgeForward = "UP", nudgeBack = "DOWN", nudgeLeft = "LEFT", nudgeRight = "RIGHT",
    nudgeUp = "PAGEUP", nudgeDown = "PAGEDOWN",
    duplicate = "SHIFT", tempSnap = "CTRL", grabScale = "ALT",
}

EditMode.bindingDefinitions = {
    -- The Inspector's Select group button, for the selected object's group (LayoutsInspector.SelectGroupKey).
    {id="selectGroup",label="Select group",group="Selecting",button="EpsilonEditModeBindSelectGroup",optional=true},
    -- Held while clicking an object in Select: its saved group is selected (InspectorActions.WatchSelection).
    -- One key, Alt by default, that it may share with the modifier gestures; never Shift (Shift-click adds).
    -- The runtime reads it too: in Grab a click with it held selects the object, and its group is picked up.
    {id="selectGroupClick",label="Select group (hold + click)",group="Selecting",clickGesture=true,modifierGesture=true,
        nativeGlobal="EPSILON_EDIT_MODE_KEY_SELECT_GROUP_CLICK"},
    -- The Inspector "..." menu's Add groups to selection (InspectorActions.AddGroupsKey).
    {id="addGroups",label="Add groups to selection",group="Selecting",button="EpsilonEditModeBindAddGroups",optional=true},
    {id="disbandGroup",label="Select members",group="Selecting",button="EpsilonEditModeBindDisbandGroup",optional=true},
    { id = "enterEditMode", label = "Toggle Edit Mode", group = "General", button = "EpsilonEditModeBindEnter", optional = true },
    -- Held for the Gizmo Dial, in and out of Edit Mode (GizmoDial.lua binds it while Edit Mode is closed).
    { id = "gizmoDial", label = "Gizmo Dial (hold)", group = "General", button = "EpsilonEditModeBindGizmoDial", optional = true },
    -- Select from the Gizmo Dial, in and out of Edit Mode: the next object clicked becomes the one
    -- selected with .gob select (SelectPick.lua; GizmoDial.lua binds it while Edit Mode is closed).
    { id = "selectPick", label = "Select an object (then click)", group = "General", button = "EpsilonEditModeBindSelectPick", optional = true },
    { id = "move",         label = "Move",                 group = "Tools", button = "EpsilonEditModeBindMove", optional = true },
    { id = "rotate",       label = "Rotate",               group = "Tools", button = "EpsilonEditModeBindRotate", optional = true },
    { id = "scale",        label = "Scale",                group = "Tools", button = "EpsilonEditModeBindScale", optional = true },
    { id = "pivot",        label = "Toggle Pivot",         group = "Tools", button = "EpsilonEditModeBindPivot", optional = true },
    -- withCopyHeld: the key also works while the Copy gesture (Shift) is held, as in a Shift-click
    -- Grab copy (ApplyEditModeBindings).
    { id = "cycleMousewheelRotation", label = "Toggle Precise / Standard", group = "Placement", button = "EpsilonEditModeBindMousewheelRotation", optional = true, withCopyHeld = true },
    { id = "selectToggle", label = "Select behavior", group = "Modes", button = "EpsilonEditModeBindSelect", optional = true },
    { id = "grab",         label = "Grab behavior", group = "Modes", button = "EpsilonEditModeBindGrab", optional = true },
    { id = "cleanup",      label = "Clean Up behavior", group = "Modes", button = "EpsilonEditModeBindDeleteMode", optional = true },
    { id = "paint",        label = "Paint behavior", group = "Modes", button = "EpsilonEditModeBindPaint", optional = true },
    { id = "catalogue", label = "Catalogue", group = "General", button = "EpsilonEditModeBindCatalogue", optional = true },
    { id = "lasso", label = "Lasso Select (hold)", group = "Native", nativeGlobal = "EPSILON_EDIT_MODE_KEY_LASSO", modifierFamily = "lasso", optional = true },
    { id = "nearby", label = "Nearby objects", group = "General", button = "EpsilonEditModeBindNearby", optional = true },
    { id = "snapToggle",   label = "Toggle Snap",          group = "Snapping", button = "EpsilonEditModeBindSnapToggle" },
    { id = "origins",      label = "Origin Selectors",     group = "Snapping", button = "EpsilonEditModeBindOrigins" },
    { id = "copy",         label = "Copy Selection",       group = "Clipboard", button = "EpsilonEditModeBindCopy" },
    { id = "paste",        label = "Paste & Place",        group = "Clipboard", button = "EpsilonEditModeBindPaste" },
    { id = "undo", label = "Undo", group = "History", button = "EpsilonEditModeBindUndo", optional = true },
    { id = "redo", label = "Redo", group = "History", button = "EpsilonEditModeBindRedo", optional = true },
    { id = "nudgeTurnLeft", label = "Turn Left", group = "Movement", button = "EpsilonEditModeBindTurnLeft", optional = true },
    { id = "nudgeTurnRight", label = "Turn Right", group = "Movement", button = "EpsilonEditModeBindTurnRight", optional = true },
    { id = "nudgeScaleDown", label = "Scale Down", group = "Movement", button = "EpsilonEditModeBindScaleDown", optional = true },
    { id = "nudgeScaleUp", label = "Scale Up", group = "Movement", button = "EpsilonEditModeBindScaleUp", optional = true },

    -- Vertex snap is held together with the Shift, Ctrl and Alt gestures, so its modified chords
    -- are kept from gameplay bindings too (Shift-V would otherwise toggle friendly nameplates).
    { id = "vertexSnap",   label = "Vertex Snap (hold)",   group = "Native", nativeGlobal = "EPSILON_EDIT_MODE_KEY_VSNAP", blockModifiedChords = true },
    { id = "targetAlign",  label = "Copy From Object (then click)", group = "Native", nativeGlobal = "EPSILON_EDIT_MODE_KEY_TARGET_ALIGN" },
    { id = "boxSelect",    label = "Box Select (hold)",    group = "Native", nativeGlobal = "EPSILON_EDIT_MODE_KEY_BOX_SELECT", modifierFamily = true },
    { id = "delete",       label = "Delete Selection",     group = "Native", nativeGlobal = "EPSILON_EDIT_MODE_KEY_DELETE" },
    { id = "nudgeForward", label = "Nudge Forward",        group = "Movement", nativeGlobal = "EPSILON_EDIT_MODE_KEY_NUDGE_FORWARD" },
    { id = "nudgeBack",    label = "Nudge Back",           group = "Movement", nativeGlobal = "EPSILON_EDIT_MODE_KEY_NUDGE_BACK" },
    { id = "nudgeLeft",    label = "Nudge Left",           group = "Movement", nativeGlobal = "EPSILON_EDIT_MODE_KEY_NUDGE_LEFT" },
    { id = "nudgeRight",   label = "Nudge Right",          group = "Movement", nativeGlobal = "EPSILON_EDIT_MODE_KEY_NUDGE_RIGHT" },
    { id = "nudgeUp",      label = "Nudge Up",             group = "Movement", nativeGlobal = "EPSILON_EDIT_MODE_KEY_NUDGE_UP" },
    { id = "nudgeDown",    label = "Nudge Down",           group = "Movement", nativeGlobal = "EPSILON_EDIT_MODE_KEY_NUDGE_DOWN" },
    -- The three modifier gestures and the Select group click are the only actions a bare Shift, Ctrl
    -- or Alt may hold.
    { id = "duplicate",    label = "Duplicate / Repeat",   group = "Gestures", nativeGlobal = "EPSILON_EDIT_MODE_KEY_DUPLICATE", modifierGesture = true },
    { id = "tempSnap",     label = "Temporarily Invert Snap", group = "Gestures", nativeGlobal = "EPSILON_EDIT_MODE_KEY_TEMP_SNAP", modifierGesture = true },
    { id = "grabScale",    label = "Grab Scroll Scale",    group = "Gestures", nativeGlobal = "EPSILON_EDIT_MODE_KEY_GRAB_SCALE", modifierGesture = true },
}

function EditMode.BindingDefinitionEnabled(definition)
    return true
end

local BINDING_BY_ID = {}
for slot = 1, 10 do
    local id = "hotbar" .. slot
    BINDING_DEFAULTS[id] = "CTRL-" .. (slot % 10)
    EditMode.bindingDefinitions[#EditMode.bindingDefinitions+1] = {id=id,
        label="Object slot " .. slot, group="Object hotbar", button="EpsilonEditModeBindHotbar" .. slot, optional=true}
end
for i = 1, #EditMode.bindingDefinitions do
    local definition = EditMode.bindingDefinitions[i]
    BINDING_BY_ID[definition.id] = definition
    definition.default = BINDING_DEFAULTS[definition.id]
    -- The Select group click is one held key, read by Lua and, in Grab, by the DLL.
    definition.native = definition.nativeGlobal ~= nil or definition.clickGesture == true
end

local VK = {
    SHIFT = 0x10, CTRL = 0x11, ALT = 0x12, SPACE = 0x20,
    PAGEUP = 0x21, PAGEDOWN = 0x22, END = 0x23, HOME = 0x24,
    LEFT = 0x25, UP = 0x26, RIGHT = 0x27, DOWN = 0x28,
    INSERT = 0x2D, DELETE = 0x2E, BACKSPACE = 0x08, TAB = 0x09,
    NUMPAD0 = 0x60, NUMPAD1 = 0x61, NUMPAD2 = 0x62, NUMPAD3 = 0x63, NUMPAD4 = 0x64,
    NUMPAD5 = 0x65, NUMPAD6 = 0x66, NUMPAD7 = 0x67, NUMPAD8 = 0x68, NUMPAD9 = 0x69,
    NUMPADMULTIPLY = 0x6A, NUMPADPLUS = 0x6B, NUMPADMINUS = 0x6D,
    NUMPADDECIMAL = 0x6E, NUMPADDIVIDE = 0x6F,
    [";"] = 0xBA, ["="] = 0xBB, [","] = 0xBC, ["-"] = 0xBD, ["."] = 0xBE,
    ["/"] = 0xBF, ["`"] = 0xC0, ["["] = 0xDB, ["\\"] = 0xDC,
    ["]"] = 0xDD, ["'"] = 0xDE,
}
for code = string.byte("A"), string.byte("Z") do VK[string.char(code)] = code end
for code = string.byte("0"), string.byte("9") do VK[string.char(code)] = code end
for i = 1, 12 do VK["F" .. i] = 0x6F + i end

local RAW_KEY_ALIASES = {
    LSHIFT = "SHIFT", RSHIFT = "SHIFT", LCTRL = "CTRL", RCTRL = "CTRL",
    LALT = "ALT", RALT = "ALT", ESCAPE = "ESCAPE", DEL = "DELETE",
    PGUP = "PAGEUP", PGDOWN = "PAGEDOWN",
}
local BARE_MODIFIER = { SHIFT = true, CTRL = true, ALT = true }
function EditMode.IsBareModifier(key) return BARE_MODIFIER[key] == true end

-- A held box key owns its modifier variants because Shift adds and Alt subtracts.
local BOX_KEY_PREFIXES = { "", "SHIFT-", "ALT-", "ALT-SHIFT-", "CTRL-", "CTRL-SHIFT-", "ALT-CTRL-", "ALT-CTRL-SHIFT-" }
function EditMode.BindingKeys(definition, key)
    if not key or key == "" then return {} end
    if not definition.modifierFamily then return { key } end
    local keys = {}
    for i = 1, #BOX_KEY_PREFIXES do
        local prefix = BOX_KEY_PREFIXES[i]
        -- Ctrl-C remains Copy while Shift/Alt alter the lasso selection.
        if definition.modifierFamily ~= "lasso" or not prefix:find("CTRL",1,true) then keys[#keys+1] = prefix .. key end
    end
    return keys
end

-- Every modifier variant of one key, including the key itself.
function EditMode.ModifierChords(key)
    local chords = {}
    for i = 1, #BOX_KEY_PREFIXES do chords[i] = BOX_KEY_PREFIXES[i] .. key end
    return chords
end

-- The chord WoW reports for a key pressed with one more modifier held, in its ALT, CTRL, SHIFT
-- order: R with Shift is SHIFT-R, CTRL-R with Shift is CTRL-SHIFT-R. nil when the key already
-- has that modifier.
local CHORD_ORDER = { "ALT", "CTRL", "SHIFT" }
function EditMode.AddModifier(key, modifier)
    local held, rest = {}, key
    while true do
        -- Stops at a punctuation key such as '-', so SHIFT-- is Shift with the minus key.
        local prefix, tail = rest:match("^(%u+)%-(.+)$")
        if prefix ~= "ALT" and prefix ~= "CTRL" and prefix ~= "SHIFT" then break end
        held[prefix] = true
        rest = tail
    end
    if held[modifier] then return nil end
    held[modifier] = true
    local chord = ""
    for i = 1, #CHORD_ORDER do
        if held[CHORD_ORDER[i]] then chord = chord .. CHORD_ORDER[i] .. "-" end
    end
    return chord .. rest
end

local function BindingDB()
    EpsilonEditModeDB = EpsilonEditModeDB or {}
    -- A damaged saved value (not a table) starts the keys afresh instead of stopping the load.
    if type(EpsilonEditModeDB.bindings) ~= "table" then EpsilonEditModeDB.bindings = {} end
    return EpsilonEditModeDB.bindings
end

local KEY_NAMES = {
    CTRL = "Ctrl", SHIFT = "Shift", ALT = "Alt", DELETE = "Del", TAB = "Tab",
    PAGEUP = "PgUp", PAGEDOWN = "PgDn", BACKSPACE = "Backspace", SPACE = "Space",
    LEFT = "Left", RIGHT = "Right", UP = "Up", DOWN = "Down",
}
local KEY_MODIFIERS = { "ALT", "CTRL", "SHIFT" }
-- The bar, hotbar and hints format the same few keys on every refresh. A label depends only
-- on its key string, so each one is formatted once.
local formattedKeys, formattedKeyCount = {}, 0
function EditMode.FormatBindingKey(key)
    key = tostring(key or "")
    local formatted = formattedKeys[key]
    if formatted then return formatted end
    local rest, parts = key, {}
    for _, modifier in ipairs(KEY_MODIFIERS) do
        local prefix = modifier .. "-"
        if rest:sub(1, #prefix) == prefix then
            parts[#parts + 1] = KEY_NAMES[modifier]
            rest = rest:sub(#prefix + 1)
        end
    end
    parts[#parts + 1] = KEY_NAMES[rest] or rest
    formatted = table.concat(parts, "-")
    if formattedKeyCount >= 256 then formattedKeys, formattedKeyCount = {}, 0 end
    formattedKeys[key], formattedKeyCount = formatted, formattedKeyCount + 1
    return formatted
end

local function NativeVirtualKey(key)
    return VK[key]
end

local function BindingKeyValidFor(definition, key)
    if definition.optional and key == "" then return true end
    if type(key) ~= "string" or key == "" then return false end
    -- A bare modifier anywhere else would fire with every chord that uses it.
    if BARE_MODIFIER[key] and not definition.modifierGesture then return false end
    if definition.clickGesture and key == "SHIFT" then return false end
    if definition.native then return NativeVirtualKey(key) ~= nil end
    return true
end

function EditMode.NormalizeCapturedBinding(rawKey, bindingId)
    local definition = BINDING_BY_ID[bindingId]
    if not definition or type(rawKey) ~= "string" then return nil, "Unknown binding." end
    local raw = RAW_KEY_ALIASES[rawKey:upper()] or rawKey:upper()
    if raw == "ESCAPE" then return nil, "cancel" end
    if not VK[raw] then return nil, "That key is not supported by Edit Mode." end

    -- A modifier pressed first starts a chord, as in the game's Key Bindings: keep waiting for
    -- the key itself. Only the modifier gestures take a bare modifier.
    if BARE_MODIFIER[raw] and not definition.modifierGesture then return nil, "wait" end
    if definition.native then return raw end
    local prefix = ""
    if IsAltKeyDown() then prefix = prefix .. "ALT-" end
    if IsControlKeyDown() then prefix = prefix .. "CTRL-" end
    if IsShiftKeyDown() then prefix = prefix .. "SHIFT-" end
    return prefix .. raw
end

function EditMode.GetBinding(bindingId)
    return BindingDB()[bindingId] or BINDING_DEFAULTS[bindingId]
end

-- Key labels (DockState.Key) are kept until this generation changes. Every binding change
-- publishes: BootstrapBindings, SetBinding (and SetModifierBinding through it), ResetBindings
-- and the UPDATE_BINDINGS handler that follows game binding changes for the menu labels.
EditMode.bindingGeneration = 0
function EditMode.PublishBindingGlobals()
    EditMode.bindingGeneration = EditMode.bindingGeneration + 1
    for i = 1, #EditMode.bindingDefinitions do
        local definition = EditMode.bindingDefinitions[i]
        if definition.nativeGlobal then
            local key = EditMode.GetBinding(definition.id)
            _G[definition.nativeGlobal] = definition.optional and key == "" and 0 or NativeVirtualKey(key) or NativeVirtualKey(definition.default)
        end
    end
    if EditMode.ModifierBindingsChanged then EditMode.ModifierBindingsChanged() end
    -- A tooltip on screen names keys in its title, so it is drawn again with the new ones.
    if EditMode.DockSkin and EditMode.DockSkin.RefreshTooltip then EditMode.DockSkin.RefreshTooltip() end
end

-- A new optional shortcut takes its default only when no other action already uses that key,
-- including the box key's chords. A saved key or a saved unbinding is kept.
local function ClaimDefault(definition, bindings)
    if not definition.optional or BindingKeyValidFor(definition, bindings[definition.id]) then return end
    local candidate, occupied = definition.default, false
    for _, other in ipairs(EditMode.bindingDefinitions) do
        if other.id ~= definition.id then
            for _, key in ipairs(EditMode.BindingKeys(other, bindings[other.id] or "")) do
                if key == candidate then occupied = true end
            end
        end
    end
    bindings[definition.id] = occupied and "" or candidate
end

local bootstrapped = false
function EditMode.BootstrapBindings()
    local bindings = BindingDB()
    -- Customize is opened from the inspector; retire its former mode shortcut.
    bindings.customize = nil
    -- Retire the standalone Duplicate action, including custom saved shortcuts.
    bindings.duplicateSelection = nil
    -- Retire the Cycle Snap Mode key (H by default), including custom saved keys.
    bindings.snapMode = nil
    -- Swap the former Paint/Clean Up defaults once without moving custom keys.
    if EpsilonEditModeDB.paintCleanupBindingSchema ~= 1 then
        if bindings.cleanup == "3" then bindings.cleanup = nil end
        if bindings.paint == "4" then bindings.paint = nil end
        EpsilonEditModeDB.paintCleanupBindingSchema = 1
    end
    -- Give the former default pivot key to wheel precision once. Custom keys
    -- and explicit unbinding still go through the normal conflict checks.
    if EpsilonEditModeDB.wheelBindingSchema ~= 1 then
        if bindings.pivot == "P" then bindings.pivot = nil end
        EpsilonEditModeDB.wheelBindingSchema = 1
    end
    if EpsilonEditModeDB.precisionBindingSchema ~= 1 then
        -- Move the former default only when R is free; retain other assignments
        -- and explicit unbinding through the normal conflict checks.
        if bindings.cycleMousewheelRotation == "P" then
            local occupied = false
            for id, key in pairs(bindings) do
                if id ~= "cycleMousewheelRotation" and key == "R" then occupied = true end
            end
            if not occupied then bindings.cycleMousewheelRotation = "R" end
        end
        EpsilonEditModeDB.precisionBindingSchema = 1
    end
    for id, defaultKey in pairs(BINDING_DEFAULTS) do
        local value = bindings[id]
        if not BINDING_BY_ID[id].optional and not BindingKeyValidFor(BINDING_BY_ID[id], value) then
            bindings[id] = defaultKey
            -- A bare modifier assigned here by an older version swapped a modifier gesture onto this
            -- action's key; that gesture gets its own default back.
            for _, other in ipairs(EditMode.bindingDefinitions) do
                if BARE_MODIFIER[value] and other.id ~= id and other.modifierGesture and bindings[other.id] == defaultKey then
                    bindings[other.id] = other.default
                end
            end
        end
    end
    -- New shortcuts never displace an existing assignment, including box-key chords.
    for _, definition in ipairs(EditMode.bindingDefinitions) do ClaimDefault(definition, bindings) end
    bootstrapped = true
    EditMode.PublishBindingGlobals()
end

-- The Select group click acts on a click in Select, the modifier gestures while placing or dragging,
-- so they share a key instead of swapping it.
local function SharedGestureKey(a, b)
    return (a.clickGesture or b.clickGesture) and a.modifierGesture and b.modifierGesture or false
end

function EditMode.SetBinding(bindingId, key)
    local definition = BINDING_BY_ID[bindingId]
    if not definition or type(key) ~= "string" or (key == "" and not definition.optional) then return false, "Invalid binding." end
    if InCombatLockdown() then
        return false, "You can't change Edit Mode keys in combat."
    end
    if definition.clickGesture and key == "SHIFT" then return false, "Shift-click already adds to the selection. Use another key." end
    if definition.native and not (definition.optional and key == "") and not NativeVirtualKey(key) then return false, "This action needs one supported physical key." end
    if not BindingKeyValidFor(definition, key) then return false, "Shift, Ctrl or Alt alone only works for the modifier gestures. Use another key." end
    local bindings = BindingDB()
    local oldKey = EditMode.GetBinding(bindingId)
    -- Do not let a toolbar chord and a held box gesture dispatch together.
    for i = 1, #EditMode.bindingDefinitions do
        local other = EditMode.bindingDefinitions[i]
        if other.id ~= bindingId and (definition.modifierFamily or other.modifierFamily) then
            for _, candidate in ipairs(EditMode.BindingKeys(definition, key)) do
                for _, occupied in ipairs(EditMode.BindingKeys(other, EditMode.GetBinding(other.id))) do
                    if candidate == occupied then
                        return false, "That key overlaps " .. other.label .. ". Rebind that action first."
                    end
                end
            end
        end
    end
    for i = 1, #EditMode.bindingDefinitions do
        local other = EditMode.bindingDefinitions[i]
        if key ~= "" and other.id ~= bindingId and EditMode.GetBinding(other.id) == key
            and not SharedGestureKey(definition, other) then
            if not BindingKeyValidFor(other, oldKey) then
                return false, "That key belongs to " .. other.label ..
                    ". Rebind that action first because these two keys cannot be swapped."
            end
            bindings[other.id] = oldKey -- swap, so every editing action remains reachable
            -- An action without a key gives none back: say so instead of unbinding it silently.
            if oldKey == "" and EditMode.Feedback then EditMode.Feedback.Info(other.label .. " is now unbound.") end
            break
        end
    end
    bindings[bindingId] = key
    EditMode.PublishBindingGlobals()
    if EditMode.RefreshEditModeBindings then EditMode.RefreshEditModeBindings() end
    if EditMode.UpdateBindingDisplays then EditMode.UpdateBindingDisplays() end
    if EditMode.RefreshOptions then EditMode.RefreshOptions() end
    return true
end

function EditMode.ResetBindings()
    if InCombatLockdown() then
        if Feedback then Feedback.Warning("You can't change Edit Mode keys in combat.") end
        return false
    end
    local bindings = BindingDB()
    for id, key in pairs(BINDING_DEFAULTS) do bindings[id] = not BINDING_BY_ID[id].optional and key or nil end
    -- Optional keys take their defaults in list order, so two registered keys never share one.
    for _, definition in ipairs(EditMode.bindingDefinitions) do ClaimDefault(definition, bindings) end
    EditMode.PublishBindingGlobals()
    if EditMode.RefreshEditModeBindings then EditMode.RefreshEditModeBindings() end
    if EditMode.UpdateBindingDisplays then EditMode.UpdateBindingDisplays() end
    if EditMode.RefreshOptions then EditMode.RefreshOptions() end
    return true
end

-- One call adds an Edit Mode key: its row on the key settings page, its saved key, the swap and
-- overlap rules, and a handler that runs as the other Edit Mode keys do (never while typing).
--   EditMode.RegisterBinding{id="myAction", label="My action", group="Selecting", run=MyAction}
-- default: the key a profile starts with, "" or nil for none. It never takes another action's key.
-- before: the id of an action this one is listed ahead of. Otherwise it is listed last.
-- withCopyHeld: the key also works while the Copy gesture (Shift) is held.
-- Every registered action may be unbound. A held key the DLL polls still needs its native global
-- in the table above. Other addons reach this as EpsilonEditModeAPI.RegisterBinding.
function EditMode.RegisterBinding(spec)
    assert(type(spec) == "table" and type(spec.id) == "string" and spec.id ~= "", "RegisterBinding needs an id")
    assert(not BINDING_BY_ID[spec.id], "Edit Mode key " .. tostring(spec.id) .. " is already registered")
    assert(type(spec.run) == "function", "RegisterBinding needs a run function")
    local name = spec.button or ("EpsilonEditModeBind" .. spec.id:gsub("^%l", string.upper))
    local proxy = _G[name] or CreateFrame("Button", name, UIParent)
    EditMode.SetProtectedBindingHandler(proxy, spec.run)
    local definition = { id = spec.id, label = spec.label or spec.id, group = spec.group or "General",
        button = name, optional = true, withCopyHeld = spec.withCopyHeld and true or nil,
        default = spec.default or "", native = false }
    local position = #EditMode.bindingDefinitions + 1
    for i, other in ipairs(EditMode.bindingDefinitions) do
        if spec.before ~= nil and other.id == spec.before then position = i; break end
    end
    table.insert(EditMode.bindingDefinitions, position, definition)
    BINDING_DEFAULTS[definition.id], BINDING_BY_ID[definition.id] = definition.default, definition
    -- A key registered after the saved keys were read (another addon's) is settled at once.
    if bootstrapped then
        ClaimDefault(definition, BindingDB())
        EditMode.PublishBindingGlobals()
        if EditMode.RefreshEditModeBindings then EditMode.RefreshEditModeBindings() end
        if EditMode.UpdateBindingDisplays then EditMode.UpdateBindingDisplays() end
        if EditMode.RefreshOptions then EditMode.RefreshOptions() end
    end
    return definition
end
end

-- Tools -----------------------------------------------------------------------------------
local MEDIA = EditMode.MEDIA

local MODES, toolButtons = EditMode.Tools.modes, EditMode.Tools.buttons
local SetTool, RefreshToolVisuals = EditMode.Tools.SetTool, EditMode.Tools.Refresh
local MakeToolButton = EditMode.Tools.MakeButton
local SetHousingControlsTexture = EditMode.SetHousingControlsTexture

-- ========================================================================================
-- Shared selected-object controls and compatibility handles
-- ========================================================================================
local liteButton, SetLiteMode
local SetPivotSpace = EditMode.SetPivotSpace
local TogglePivotSpace = EditMode.Tools.TogglePivot
local light, SetLiteControlsEnabled = EditMode.LiteUI.CreatePanel()

-- ========================================================================================
-- EDIT MODE: housing-style ability bar (real bookends + bg) + house+pencil toggle button
-- ========================================================================================
local editMode = false
EditMode.IsEditMode = function() return editMode end
EditMode.IsLiteMode = EditMode.IsEditMode -- Compatibility name, one editor state.

-- Ability bar. Layout mirrors the retail decor bar: ornate corner bookends framing a
-- background strip, with the tool buttons in a centered row.
-- Keep the existing shelf/background dimensions while making the controls occupy more of it.
-- The 72px tools fit inside the same 420px shelf by tightening their gaps from 10px to 6px.
local BAR_H, BAR_W, BOOK, TBTN, GAP = 96, 420, 96, 72, 6
EditMode.ModeButtonSize = math.floor(TBTN * 0.62 + 0.5)
local ROW_Y = math.floor(BOOK * 0.054 + 0.5)   -- row sits slightly above centre (retail quirk)
local bottom = CreateFrame("Frame", "EpsilonEditModeEditBar", UIParent)
-- The modal Shift row sits above the 96px shelf. Keep it inside the owning frame so its fourth
-- button has the same mouse/binding footprint as Shift-1..3 instead of hanging outside a short frame.
bottom:SetHeight(BAR_H + EditMode.ModeButtonSize + 4)
bottom:SetPoint("BOTTOM", UIParent, "BOTTOM", 0, 10)
bottom:SetFrameStrata("HIGH")

-- Bar body. The bookend art is an L-bracket: a vertical post spanning 70%-94% of its width,
-- with a curved base under it. At the old 34px inset the strip started well OUTSIDE the post
-- and showed as a dark slab sticking past the ornate frame; starting it at the post's outer
-- edge tucks it behind the wood, so the posts read as the bar's ends.
-- Insets measured from the DEPLOYED TGAs, per COLUMN -- the post is not a rectangle. Its top
-- edge runs diagonally: at x=52 the wood does not begin until 30px down, at x=56 12px, and it
-- only reaches full height (4.6px) from x=64 inward. An inset chosen from the art's bounding
-- box therefore left the strip's top corner sitting in empty space beside the diagonal, which
-- is what kept spilling. x=64 is the first column where the wood is full height top AND bottom
-- (bottom coverage starts receding again by x=66), so the strip starts there and its top/bottom
-- edges sit ~2px inside the solid wood. The strip appears to begin at the post's inner face
-- (69.4px) because the bookends draw on ARTWORK, above the strip's BACKGROUND layer.
-- Expressed as FRACTIONS of BOOK (measured at BOOK=74: 64/74 and 7/74) so the strip keeps its
-- alignment with the wood if the bar is ever resized again -- hardcoded px silently break it.
local BAR_BG_X   = math.floor(BOOK * 0.865 + 0.5)
local BAR_BG_TOP = math.floor(BOOK * 0.095 + 0.5)
local BAR_BG_BOT = BAR_BG_TOP
local barBg = bottom:CreateTexture(nil, "BACKGROUND")
barBg:SetTexture(MEDIA .. "bar-bg-solid.tga", "REPEAT", "REPEAT")
barBg:SetHorizTile(true)
barBg:SetVertTile(true)
-- The owner is taller than the shelf so the Shift mode row remains inside its mouse footprint.
-- Anchor the fill to the fixed bottom shelf, not the owner's expanded top edge.
barBg:SetPoint("TOPLEFT", bottom, "BOTTOMLEFT", BAR_BG_X, BAR_H - BAR_BG_TOP)
barBg:SetPoint("BOTTOMRIGHT", bottom, "BOTTOMRIGHT", -BAR_BG_X, BAR_BG_BOT)

-- Subtle edges: a dark 1px outline top and bottom plus a faint inner highlight, so the strip
-- reads as a recessed panel between the posts rather than a flat rectangle.
do
    local function BarLine(r, g, b, a, yOff, anchor)
        local t = bottom:CreateTexture(nil, "BORDER")
        t:SetColorTexture(r, g, b, a)
        t:SetHeight(1)
        t:SetPoint(anchor .. "LEFT", barBg, anchor .. "LEFT", 0, yOff)
        t:SetPoint(anchor .. "RIGHT", barBg, anchor .. "RIGHT", 0, yOff)
        return t
    end
    BarLine(0, 0, 0, 0.55, 0, "TOP")
    BarLine(0, 0, 0, 0.55, 0, "BOTTOM")
    BarLine(1, 1, 1, 0.06, -1, "TOP")
end

local bookL = bottom:CreateTexture(nil, "ARTWORK")
SheetTexture(bookL, MEDIA .. "bar-bookend-left.tga"); bookL:SetSize(BOOK, BOOK)
bookL:SetPoint("BOTTOMLEFT", 0, 0)
local bookR = bottom:CreateTexture(nil, "ARTWORK")
SheetTexture(bookR, MEDIA .. "bar-bookend-right.tga"); bookR:SetSize(BOOK, BOOK)
bookR:SetPoint("BOTTOMRIGHT", 0, 0)

local grabButton   -- forward ref: the grab toggle perched above the Move tool
do
    -- center the tool row inside the bar body
    local row = CreateFrame("Frame", nil, bottom)
    row:SetSize(TBTN*3 + GAP*2, TBTN)
    row:SetPoint("BOTTOM", bottom, "BOTTOM", 0, math.floor((BAR_H - TBTN) * 0.5 + ROW_Y + 0.5))
    local prev, moveBtn
    for i, m in ipairs(MODES) do
        local b = MakeToolButton(row, m, TBTN, true)
        if i == 1 then b:SetPoint("LEFT", 0, 0); moveBtn = b
        else b:SetPoint("LEFT", prev, "RIGHT", GAP, 0) end
        prev = b
    end
    bottom:SetWidth(BAR_W)

    -- Grab toggle: the retail grabby-hand icon, deliberately smaller than a tool button and sat
    -- just above Move. It is a MODE, not a tool, so it does not join the checked tool group.
    local GB = EditMode.ModeButtonSize
    grabButton = CreateFrame("CheckButton", "EpsilonEditModeGrabButton", bottom)
    grabButton:SetSize(GB, GB)
    grabButton:SetPoint("BOTTOM", moveBtn, "TOP", 0, 4)
    SheetButton(grabButton, "Normal", MEDIA .. "grab-default.tga")
    SheetButton(grabButton, "Pushed", MEDIA .. "grab-pressed.tga")
    SheetButton(grabButton, "Checked", MEDIA .. "grab-active.tga")
    grabButton:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    local tag = grabButton:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
    tag:SetPoint("BOTTOMRIGHT", -1, 2)
    tag:SetText(EditMode.FormatBindingKey(EditMode.GetBinding("grab")))
    grabButton.bindingTag = tag
    grabButton.bindingId = "grab"
end
bottom:Hide()

-- Keybind proxy buttons (SetOverrideBindingClick needs named Buttons)
local function MakeBindProxy(name, tool)
    local p = CreateFrame("Button", name, UIParent)
    EditMode.SetProtectedBindingHandler(p, function() SetTool(tool) end)
    return p
end
MakeBindProxy("EpsilonEditModeBindMove", 1)
MakeBindProxy("EpsilonEditModeBindRotate", 2)
MakeBindProxy("EpsilonEditModeBindScale", 3)

-- No-op binding target used while Edit Mode owns keyboard input. The settings panel can allow
-- selected number-row modifier kinds through, but every blocked chord lands here rather than on
-- the player's normal gameplay binding.
CreateFrame("Button", "EpsilonEditModeBindNumberRowBlock", UIParent)
EpsilonEditModeBindNumberRowBlock:SetScript("OnClick", function() end)

-- Clipboard shortcuts use WoW's override-binding layer. This suppresses gameplay bindings while
-- Edit Mode is active, and focused EditBoxes retain WoW's native text copy/paste handling.
local disbandProxy = CreateFrame("Button", "EpsilonEditModeBindDisbandGroup", UIParent)
EditMode.SetProtectedBindingHandler(disbandProxy, function()
    if EditMode.InspectorActions then EditMode.InspectorActions.Disband() end
end)
local selectGroupProxy = CreateFrame("Button", "EpsilonEditModeBindSelectGroup", UIParent)
EditMode.SetProtectedBindingHandler(selectGroupProxy, function()
    if EditMode.LayoutsInspector then EditMode.LayoutsInspector.SelectGroupKey() end
end)
local addGroupsProxy = CreateFrame("Button", "EpsilonEditModeBindAddGroups", UIParent)
EditMode.SetProtectedBindingHandler(addGroupsProxy, function()
    if EditMode.InspectorActions then EditMode.InspectorActions.AddGroupsKey() end
end)
CreateFrame("Button", "EpsilonEditModeBindCopy", UIParent)
EditMode.SetProtectedBindingHandler(EpsilonEditModeBindCopy, function()
    if EditMode.CopySelection then EditMode.CopySelection() end
end)
CreateFrame("Button", "EpsilonEditModeBindPaste", UIParent)
EditMode.SetProtectedBindingHandler(EpsilonEditModeBindPaste, function()
    if EditMode.PasteClipboard then EditMode.PasteClipboard() end
end)

-- Pivot orientation toggle: world/global axes <-> the object's local axes.
local UpdateInstructions   -- forward ref (instructions panel below)
local pivotProxy = CreateFrame("Button", "EpsilonEditModeBindPivot", UIParent)
EditMode.SetProtectedBindingHandler(pivotProxy, TogglePivotSpace)

local wheelProxy = CreateFrame("Button", "EpsilonEditModeBindMousewheelRotation", UIParent)
EditMode.SetProtectedBindingHandler(wheelProxy, function()
    if not EditMode.IsEditMode() or InCombatLockdown() then return end
    EditMode.LiteControls.CycleMousewheelRotation()
    if EditMode.DockUI then EditMode.DockUI.Refresh() end
end)

-- V and T are bound to a no-op so their normal WoW bindings do not fire while Edit Mode uses them.
-- The DLL reads their HELD state with GetAsyncKeyState, not from this binding (override bindings
-- fire on key-down and carry no held state), so the handler intentionally does nothing.
local nativeHeldKeyProxy = CreateFrame("Button", "EpsilonEditModeBindVSnap", UIParent)
nativeHeldKeyProxy:SetScript("OnClick", function() end)

-- O toggles origin-circle selectors. EPSILON_EDIT_MODE_ORIGIN_SCOPE picks which objects get one:
-- models without a collision mesh (the default) or every object. The DLL classifies and picks them;
-- Lua only owns the edit-mode binding/state.
local function ToggleOriginSelectors()
    EPSILON_EDIT_MODE_ORIGINSELECT = (EPSILON_EDIT_MODE_ORIGINSELECT == 1) and 0 or 1
    if EditMode.SaveOption then EditMode.SaveOption("origins", EPSILON_EDIT_MODE_ORIGINSELECT) end
    if EditMode.HousingSounds then EditMode.HousingSounds.Legacy(856) elseif PlaySound then PlaySound(856) end
    if UpdateInstructions then UpdateInstructions() end
end
local originProxy = CreateFrame("Button", "EpsilonEditModeBindOrigins", UIParent)
EditMode.SetProtectedBindingHandler(originProxy, ToggleOriginSelectors)

-- Shift-1 toggles GRAB mode. It is a MODE: while it is on, clicking an object picks it up on the
-- cursor (resting on world collision) instead of just selecting it; clicking again puts it down and
-- leaves the mode armed for the next pickup.
local ToggleGrabMode = function()
    if EPSILON_EDIT_MODE_GRABMODE ~= 1 and EditMode.SelectionClipboard and EditMode.SelectionClipboard.IsAssembly() then
        return EditMode.SelectionClipboard.Grab()
    end
    if EPSILON_EDIT_MODE_GRABMODE ~= 1 and EditMode.GroupEditing and EditMode.GroupEditing.BlockSingleObjectAction() then return end
    EPSILON_EDIT_MODE_GRABMODE = (EPSILON_EDIT_MODE_GRABMODE == 1) and 0 or 1
    if EPSILON_EDIT_MODE_GRABMODE == 1 then
        EPSILON_EDIT_MODE_TINTMODE = 0
        EPSILON_EDIT_MODE_DELETEMODE = 0
        local tb = _G["EpsilonEditModeTintButton"]; if tb then tb:SetChecked(false) end
        local db = _G["EpsilonEditModeDeleteButton"]; if db then db:SetChecked(false) end
        if EditMode.HideTintPanel then EditMode.HideTintPanel() end
    end
    if EditMode.HousingSounds then EditMode.HousingSounds.Legacy(856) elseif PlaySound then PlaySound(856) end
    if grabButton then grabButton:SetChecked(EPSILON_EDIT_MODE_GRABMODE == 1) end
    RefreshToolVisuals()
    if UpdateInstructions then UpdateInstructions() end
end
local grabProxy = CreateFrame("Button", "EpsilonEditModeBindGrab", UIParent)
EditMode.SetProtectedBindingHandler(grabProxy, ToggleGrabMode)
grabButton:SetScript("OnClick", function(self)
    ToggleGrabMode()
    self:SetChecked(EPSILON_EDIT_MODE_GRABMODE == 1)
end)
grabButton:SetScript("OnEnter", function(s)
    GameTooltip:SetOwner(s, "ANCHOR_TOP")
    GameTooltip:SetText("Grab", 1, 1, 1)
    GameTooltip:AddLine(EditMode.FormatBindingKey(EditMode.GetBinding("grab")) .. ". Click an object to pick it up,", 0.8, 0.8, 0.8, true)
    GameTooltip:AddLine("scroll to spin it, click again to place.", 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
end)
grabButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- ========================================================================================
-- TINT MODE: a color selector, mutually exclusive with the tools and grab. Like ObjectMover, it
-- coalesces picker changes and applies the real server tint/overlay while the control is moving.
-- Commands are `.gobject <tint|overlay> r g b saturation transparency`, all 0-100, POST-SELECT.
-- Neutral = 100 100 100 100 0. Read-back: [12]=mode (1 tint, 2 overlay), [13-15]=rgb,
-- [16]=transparency, [21]=saturation.
-- Palette is the integer 0-100 lattice (matches WoWBuilder2's server gamut).
-- ========================================================================================
local function clampCh(n) n = math.floor((tonumber(n) or 0) + 0.5); if n < 0 then n = 0 elseif n > 100 then n = 100 end; return n end
local function snapTintStep(n,lo)
    n=clampCh(n); return math.max(lo,math.min(100,lo+math.floor(((n-lo)/20)+0.5)*20))
end
local function byteToCh(b) return clampCh(b / 255 * 100) end
local Tint = {
    r=100, g=100, b=100, s=100, t=0, h=0, hsvS=0, v=1,
    mode="tint", drag=nil, suppress=false,
    pendingApply=nil, activeApply=nil, applyTimer=nil, applyInFlight=false, lastApplyAt=0,
    APPLY_INTERVAL=0.10,
}
local tintPanel, tintButton

function Tint.HSVtoRGB(h, s, v)
    h = (h or 0) % 360; s = math.max(0, math.min(1, s or 0)); v = math.max(0, math.min(1, v or 0))
    local c, x, m = v * s, v * s * (1 - math.abs(((h / 60) % 2) - 1)), v - v * s
    local r, g, b
    if h < 60 then r,g,b=c,x,0 elseif h < 120 then r,g,b=x,c,0 elseif h < 180 then r,g,b=0,c,x
    elseif h < 240 then r,g,b=0,x,c elseif h < 300 then r,g,b=x,0,c else r,g,b=c,0,x end
    return clampCh((r+m)*100), clampCh((g+m)*100), clampCh((b+m)*100)
end
function Tint.RGBtoHSV(r, g, b)
    r,g,b=(r or 0)/100,(g or 0)/100,(b or 0)/100
    local mx,mn=math.max(r,g,b),math.min(r,g,b); local d=mx-mn; local h=Tint.h or 0
    if d > 0 then
        if mx == r then h=60*(((g-b)/d)%6) elseif mx == g then h=60*(((b-r)/d)+2) else h=60*(((r-g)/d)+4) end
    end
    return h, mx == 0 and 0 or d/mx, mx
end
function Tint.Hex()
    return ("#%02x%02x%02x"):format(math.floor(Tint.r*2.55+0.5), math.floor(Tint.g*2.55+0.5), math.floor(Tint.b*2.55+0.5))
end
function Tint.StopPreview(keepVisual)
    local wasActive=EPSILON_EDIT_MODE_TINTPREVIEW==1
    EPSILON_EDIT_MODE_TINTPREVIEW_KEEP=keepVisual and 1 or 0
    EPSILON_EDIT_MODE_TINTPREVIEW=0
    return wasActive
end

function Tint.MatchesApply(apply)
    return apply and Tint.mode==apply.mode and Tint.r==apply.r and Tint.g==apply.g
        and Tint.b==apply.b and Tint.s==apply.s and Tint.t==apply.t
end

function Tint.AdoptAppliedBase(apply)
    EPSILON_EDIT_MODE_TINTBASE_MODE=apply.mode=="overlay" and 2 or 1
    EPSILON_EDIT_MODE_TINTBASE_R=apply.r
    EPSILON_EDIT_MODE_TINTBASE_G=apply.g
    EPSILON_EDIT_MODE_TINTBASE_B=apply.b
    EPSILON_EDIT_MODE_TINTBASE_S=apply.s
    EPSILON_EDIT_MODE_TINTBASE_T=apply.t
    EPSILON_EDIT_MODE_TINTBASE_SPELL=0
end

function Tint.FinishApply(apply,success,operation)
    if apply.finished then return end
    apply.operation=operation or apply.operation
    local unconfirmed=operation and operation.status=="unknown"
    if unconfirmed then
        apply.status="unknown"
        -- An interim "unknown" keeps waiting; a final one releases the apply without assuming
        -- either outcome (the preview is dropped, the server color is not adopted as the base).
        if not operation.finished then return end
        Feedback.Warning("The color change could not be confirmed. Check the object in the world.")
    end
    apply.finished=true
    apply.status=unconfirmed and "unknown" or success and "confirmed" or "rejected"
    local ownsPreview=Tint.activeApply==apply and Tint.ApplyStillTargets(apply)
        and apply.previewEpoch==(Tint.previewEpoch or 0) and EPSILON_EDIT_MODE_TINTMODE==1
    if Tint.activeApply==apply then Tint.applyInFlight=false; Tint.activeApply=nil end
    local superseded=Tint.drag or Tint.pendingApply or not Tint.MatchesApply(apply)
    if ownsPreview and not superseded then
        if success then Tint.AdoptAppliedBase(apply); Tint.StopPreview(true)
        else Tint.StopPreview(false) end
    end
end

function Tint.ApplyStillTargets(apply)
    return apply
        and (EditMode.GetCurrentSpawn and EditMode.GetCurrentSpawn()) == apply.spawn
        and EditMode.ContextMatches(apply.context)
        and EditMode.GetSelectionToken()==apply.ownerToken
        and not (EditMode.IsResolving and EditMode.IsResolving())
end

function Tint.CancelPendingApply()
    -- Closing a picker cancels its presentation, not a released server operation.
    Tint.previewEpoch=(Tint.previewEpoch or 0)+1
    Tint.drag=nil
    if Tint.applyTimer then Tint.applyTimer:Cancel(); Tint.applyTimer=nil end
    Tint.StopPreview()
end

function Tint.DispatchApply()
    if not Tint.pendingApply then return end
    local apply=Tint.pendingApply
    Tint.pendingApply=nil
    if not EditMode.ContextMatches(apply.context) then return end
    Tint.lastApplyAt=GetTime()
    -- Pointer updates remain local. Released values enter the common queue immediately, so
    -- changing selection cannot overwrite an older object's private delayed apply slot.
    Tint.applyInFlight=true
    Tint.activeApply=apply
    local function onStatus(operation,status)
        if status=="unknown" then Tint.FinishApply(apply,false,operation)
        elseif status=="confirmed" then Tint.FinishApply(apply,true,operation)
        elseif status=="rejected" or status=="cancelled" then Tint.FinishApply(apply,false,operation) end
    end
    local operation,reason=EditMode.ObjectEditing.Edit({targets={{spawn=apply.spawn}}},
        {action="Patch",fields=apply.mode=="overlay" and 32 or 16,
         values={{color={apply.r,apply.g,apply.b,apply.s,apply.t}}}},onStatus)
    apply.operation=operation or apply.operation
    if not operation and not apply.finished then
        Tint.FinishApply(apply,false)
        Feedback.Error(plainReason(reason or "unavailable"))
    end
end

function Tint.QueueServerApply()
    local sp=EditMode.GetCurrentSpawn and EditMode.GetCurrentSpawn()
    if not sp or (EditMode.IsResolving and EditMode.IsResolving()) then return end
    Tint.pendingApply={spawn=sp,mode=Tint.mode,r=Tint.r,g=Tint.g,b=Tint.b,s=Tint.s,t=Tint.t,
        context=EditMode.GetOperationContext(),ownerToken=EditMode.GetSelectionToken(),
        previewEpoch=Tint.previewEpoch or 0}
    Tint.DispatchApply()
end
function Tint.Publish()
    local sp=EditMode.GetCurrentSpawn and EditMode.GetCurrentSpawn()
    if not sp or (EditMode.IsResolving and EditMode.IsResolving()) then Tint.StopPreview(); return end
    EPSILON_EDIT_MODE_TINTPREVIEW_R=Tint.r
    EPSILON_EDIT_MODE_TINTPREVIEW_G=Tint.g
    EPSILON_EDIT_MODE_TINTPREVIEW_B=Tint.b
    EPSILON_EDIT_MODE_TINTPREVIEW_S=Tint.s
    EPSILON_EDIT_MODE_TINTPREVIEW_T=Tint.t
    EPSILON_EDIT_MODE_TINTPREVIEW_MODE=Tint.mode=="overlay" and 2 or 1
    EPSILON_EDIT_MODE_TINTPREVIEW_KEEP=0
    EPSILON_EDIT_MODE_TINTPREVIEW=1
end
function Tint.ServerCommit() Tint.QueueServerApply() end
EditMode.CustomizeController = Tint
function Tint.SetEyedropper(value)
    local picker=EditMode.TintEyedropper
    if value then
        local request=(EPSILON_EDIT_MODE_EYEDROP_REQUEST or 0)+1
        value=picker and picker.Begin(request) or false
        if value then EPSILON_EDIT_MODE_EYEDROP_REQUEST=request end
    elseif picker then picker.Cancel() end
    EPSILON_EDIT_MODE_EYEDROP=value and 1 or 0
    if tintPanel and tintPanel.eye then
        tintPanel.eye:SetChecked(value)
        if tintPanel.eye.SetSelected then tintPanel.eye:SetSelected(value)
        else EditMode.DockSkin.SetSelected(tintPanel.eye,value) end
    end
end
function Tint.SetMode(mode,apply)
    if mode~="tint" and mode~="overlay" then return end
    Tint.mode=mode
    if Tint.Refresh then Tint.Refresh() end
    if apply then Tint.ServerCommit() end
end
function Tint.PrefillFromRecord(record)
    if not record or not EditMode.ApplyTintPrefill then return end
    local hasTint=tonumber(record[12])
    local baseSpell=tonumber(record[17]) or 0
    if hasTint==1 or hasTint==2 then
        EditMode.ApplyTintPrefill(tonumber(record[13]),tonumber(record[14]),tonumber(record[15]),
            tonumber(record[16]),tonumber(record[21]),hasTint==2 and "overlay" or "tint",hasTint,baseSpell)
    elseif hasTint==0 then
        EditMode.ApplyTintPrefill(100,100,100,0,100,nil,0,baseSpell)
    end
end
function Tint.SetRGB(r,g,b,preview)
    Tint.r,Tint.g,Tint.b=clampCh(r),clampCh(g),clampCh(b)
    Tint.h,Tint.hsvS,Tint.v=Tint.RGBtoHSV(Tint.r,Tint.g,Tint.b)
    if Tint.Refresh then Tint.Refresh() end
    if preview then Tint.Publish() end
end
function Tint.Pointer(frame, kind)
    -- Cursor pixels and region bounds must share the picker's inherited window scale.
    local scale=frame:GetEffectiveScale(); local cx,cy=GetCursorPosition(); cx,cy=cx/scale,cy/scale
    local x=math.max(0,math.min(frame:GetWidth(),cx-frame:GetLeft()))
    local y=math.max(0,math.min(frame:GetHeight(),cy-frame:GetBottom()))
    if kind=="sv" then
        Tint.hsvS=x/frame:GetWidth(); Tint.v=y/frame:GetHeight()
        Tint.r,Tint.g,Tint.b=Tint.HSVtoRGB(Tint.h,Tint.hsvS,Tint.v)
    else
        Tint.h=(x/frame:GetWidth())*360
        Tint.r,Tint.g,Tint.b=Tint.HSVtoRGB(Tint.h,Tint.hsvS,Tint.v)
    end
    Tint.Refresh(); Tint.Publish()
end
function Tint.BeginDrag(frame,kind)
    Tint.drag={frame=frame,kind=kind}; Tint.Pointer(frame,kind)
end
function Tint.EndDrag()
    local drag=Tint.drag
    if not drag then return end
    Tint.drag=nil
    Tint.Pointer(drag.frame,drag.kind)
    Tint.ServerCommit()
end

local function MakeTintPanel()
    local layouts=EditMode.LayoutFrames and EditMode.LayoutFrames.Active()
    local p=CreateFrame("Frame","EpsilonEditModeTintPanel",UIParent,"BackdropTemplate")
    p:SetSize(268,400); p:SetPoint("RIGHT",UIParent,"RIGHT",-104,-45)
    p:SetFrameStrata("HIGH"); p:EnableMouse(true); p:SetMovable(true); p:SetClampedToScreen(true); p:Hide()

    local body
    local updateTintViewport
    if layouts then
        p.Chrome=EditMode.DockSkin.RoundedWindow(p,{cornerPrefix="tint",resize=true})
        p.header=p:CreateTexture(nil,"BACKGROUND",nil,3);p.header:SetPoint("TOPLEFT",1,-1);p.header:SetSize(266,32)
        SheetTexture(p.header,MEDIA.."layouts/tint-header.tga");SheetCoord(p.header,0,266/512,0,1)
    else
        -- Keep the legacy housing surface and its optional viewport effect.
        body=p:CreateTexture(nil,"BACKGROUND",nil,0); body:SetAllPoints()
        body:SetTexture(MEDIA.."catalogue/panel-bg-tile.tga","REPEAT","REPEAT"); body:SetHorizTile(true); body:SetVertTile(true)
        body:SetVertexColor(.45,.45,.45); body:SetAlpha(.75)
        local top=p:CreateTexture(nil,"BORDER"); top:SetColorTexture(0.72,0.48,0.16,0.9); top:SetHeight(1); top:SetPoint("TOPLEFT",2,-1); top:SetPoint("TOPRIGHT",-2,-1)
        local bottom=p:CreateTexture(nil,"BORDER"); bottom:SetColorTexture(0.32,0.20,0.07,0.95); bottom:SetHeight(2); bottom:SetPoint("BOTTOMLEFT",2,1); bottom:SetPoint("BOTTOMRIGHT",-2,1)
        local left=p:CreateTexture(nil,"BORDER"); left:SetColorTexture(0.40,0.26,0.09,0.95); left:SetWidth(2); left:SetPoint("TOPLEFT",1,-2); left:SetPoint("BOTTOMLEFT",1,2)
        local right=p:CreateTexture(nil,"BORDER"); right:SetColorTexture(0.40,0.26,0.09,0.95); right:SetWidth(2); right:SetPoint("TOPRIGHT",-1,-2); right:SetPoint("BOTTOMRIGHT",-1,2)
    end
    local headerRule=p:CreateTexture(nil,"BORDER"); headerRule:SetColorTexture(.84,.70,.38,.22); headerRule:SetHeight(1); headerRule:SetPoint("TOPLEFT",2,-32); headerRule:SetPoint("TOPRIGHT",-2,-32);headerRule:SetShown(not not layouts)
    local title=EditMode.DockSkin.Text(p,"Tint",18,layouts and -13 or -16,16,220);p.title=title
    if layouts then
        title:SetFont(MEDIA.."layouts/inspector-font.ttf",13,"");title:SetHeight(16);title:SetWordWrap(false)
        title:ClearAllPoints();title:SetPoint("TOPLEFT",14,-8.5);title:SetWidth(216)
    end
    -- Only the header registers a window drag. Color gestures must never reach
    -- a movable ancestor that registered the same mouse button.
    local drag=CreateFrame("Button",nil,p);p.dragHandle=drag
    drag:SetPoint("TOPLEFT",6,-2);drag:SetPoint("TOPRIGHT",-32,-2);drag:SetHeight(28)
    drag:SetFrameLevel(p:GetFrameLevel()+2);drag:RegisterForDrag("LeftButton")
    local function finishMove()
        if not p.moving then return end
        p:StopMovingOrSizing();p.moving=nil
    end
    drag:SetScript("OnDragStart",function()
        if InCombatLockdown() or Tint.drag then return end
        p.moving=true;p:StartMoving()
    end)
    drag:SetScript("OnDragStop",finishMove)
    drag:SetScript("OnMouseUp",function(_,button) if button=="LeftButton" then finishMove() end end)
    p:HookScript("OnHide",finishMove)

    local svWell=CreateFrame("Frame",nil,p,"BackdropTemplate"); svWell:SetPoint("TOPLEFT",24,-42); svWell:SetSize(220,112)
    svWell:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8",edgeFile="Interface\\Buttons\\WHITE8X8",edgeSize=1,insets={left=1,right=1,top=1,bottom=1}}); svWell:SetBackdropColor(0.015,0.018,0.03,1); svWell:SetBackdropBorderColor(0.58,0.40,0.16,0.95)
    local sv=CreateFrame("Frame",nil,svWell); sv:SetPoint("TOPLEFT",2,-2); sv:SetSize(216,108); sv:EnableMouse(true)
    local hueBase=sv:CreateTexture(nil,"BACKGROUND"); hueBase:SetAllPoints(); p.hueBase=hueBase
    local white=sv:CreateTexture(nil,"ARTWORK",1); white:SetAllPoints(); white:SetTexture("Interface\\Buttons\\WHITE8X8"); white:SetGradientAlpha("HORIZONTAL",1,1,1,1,1,1,1,0)
    local black=sv:CreateTexture(nil,"ARTWORK",2); black:SetAllPoints(); black:SetTexture("Interface\\Buttons\\WHITE8X8"); black:SetGradientAlpha("VERTICAL",0,0,0,1,0,0,0,0)
    local svMark=sv:CreateTexture(nil,"OVERLAY"); svMark:SetTexture("Interface\\Buttons\\UI-ColorPicker-Buttons"); svMark:SetTexCoord(0,0.15625,0,0.625); svMark:SetSize(12,12); p.svMark=svMark
    sv:SetScript("OnMouseDown",function(self,b) if b=="LeftButton" then Tint.BeginDrag(self,"sv") end end)
    sv:SetScript("OnMouseUp",function(_,b) if b=="LeftButton" then Tint.EndDrag() end end)

    local hueWell=CreateFrame("Frame",nil,p,"BackdropTemplate"); hueWell:SetPoint("TOPLEFT",24,-162); hueWell:SetSize(220,20)
    hueWell:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8",edgeFile="Interface\\Buttons\\WHITE8X8",edgeSize=1,insets={left=1,right=1,top=1,bottom=1}}); hueWell:SetBackdropColor(0.015,0.018,0.03,1); hueWell:SetBackdropBorderColor(0.58,0.40,0.16,0.95)
    local hue=CreateFrame("Frame",nil,hueWell); hue:SetPoint("TOPLEFT",2,-2); hue:SetSize(216,16); hue:EnableMouse(true)
    local stops={{1,0,0,1,1,0},{1,1,0,0,1,0},{0,1,0,0,1,1},{0,1,1,0,0,1},{0,0,1,1,0,1},{1,0,1,1,0,0}}
    for i,c in ipairs(stops) do
        local tx=hue:CreateTexture(nil,"ARTWORK"); tx:SetPoint("TOPLEFT",(i-1)*36,0); tx:SetSize(36,16); tx:SetTexture("Interface\\Buttons\\WHITE8X8")
        tx:SetGradientAlpha("HORIZONTAL",c[1],c[2],c[3],1,c[4],c[5],c[6],1)
    end
    local hueMark=hue:CreateTexture(nil,"OVERLAY"); hueMark:SetColorTexture(1,1,1,1); hueMark:SetSize(2,20); p.hueMark=hueMark
    hue:SetScript("OnMouseDown",function(self,b) if b=="LeftButton" then Tint.BeginDrag(self,"hue") end end)
    hue:SetScript("OnMouseUp",function(_,b) if b=="LeftButton" then Tint.EndDrag() end end)
    p.sv,p.hue=sv,hue

    local hexLab=p:CreateFontString(nil,"OVERLAY","GameFontNormalSmall"); hexLab:SetPoint("TOPLEFT",18,layouts and -226 or -228); hexLab:SetText("Hex"); p.hexLab=hexLab
    if layouts then EditMode.DockSkin.LayoutsFont(hexLab,10,"heading") end
    local hex=CreateFrame("EditBox",nil,p,"InputBoxTemplate"); hex:SetSize(92,20); hex:SetPoint("TOPLEFT",44,-222); hex:SetAutoFocus(false); hex:SetMaxLetters(7);EditMode.LiteButtonSkin.Font(hex,11);hex:SetTextColor(1,1,1);p.hex=hex
    if layouts then EditMode.DockSkin.PlainField(hex,{fontSize=11,inset=5}) end
    hex:SetScript("OnEnterPressed",function(self)
        local q=self:GetText() or ""; local a,b,c=q:match("^#?(%x%x)(%x%x)(%x%x)$")
        if not a then local x,y,z=q:match("^#?(%x)(%x)(%x)$"); if x then a,b,c=x..x,y..y,z..z end end
        if a then Tint.SetRGB(byteToCh(tonumber(a,16)),byteToCh(tonumber(b,16)),byteToCh(tonumber(c,16)),false); Tint.ServerCommit() else Tint.Refresh() end
        self:ClearFocus()
    end)
    hex:SetScript("OnEscapePressed",function(self) self:ClearFocus(); Tint.Refresh() end)
    local eye
    if layouts then
        eye=EditMode.BarChips.Button(p,"",151,-217,26,function() Tint.SetEyedropper(EPSILON_EDIT_MODE_EYEDROP~=1) end,
            {name="EpsilonEditModeTintEyedropper",height=26,kind="tint-eye",glyph="eyedropper",glyphSize=18})
        eye.Glyph:ClearAllPoints();eye.Glyph:SetPoint("CENTER")
        function eye:SetChecked(value) self.checked=value end
        function eye:GetChecked() return self.checked end
    else
        eye=EditMode.DockSkin.Icon(p,"EpsilonEditModeTintEyedropper","eyedropper","",151,-217,26,
            function(self) Tint.SetEyedropper(self:GetChecked()) end,"CheckButton")
    end
    p.eye=eye
    EditMode.DockSkin.Tooltip(eye,"Eyedropper","Copy another object's tint: click here, then click the object.")
    p.clear=EditMode.BarChips.Button(p,"Clear",198,-220,52,function() EditMode.DockCustomize.Clear() end,{height=layouts and 24 or 22,fontSize=11,center=true,kind=layouts and "plate" or "chip"})

    local labels={"R","G","B"}; p.rgb={}; p.rgbLabels={}
    for i,k in ipairs(labels) do
        local lab=p:CreateFontString(nil,"OVERLAY","GameFontNormalSmall"); lab:SetPoint("TOPLEFT",18+(i-1)*73,-261); lab:SetText(k); p.rgbLabels[i]=lab
        if layouts then EditMode.DockSkin.LayoutsFont(lab,10,"heading") end
        local eb=CreateFrame("EditBox",nil,p,"InputBoxTemplate"); eb:SetSize(48,20); eb:SetPoint("TOPLEFT",32+(i-1)*73,-256); eb:SetAutoFocus(false); eb:SetNumeric(true); eb:SetMaxLetters(3);EditMode.LiteButtonSkin.Font(eb,11);eb:SetTextColor(1,1,1);p.rgb[i]=eb
        if layouts then EditMode.DockSkin.PlainField(eb,{fontSize=11,inset=5}) end
        eb:SetScript("OnEnterPressed",function(self)
            local v=byteToCh(math.max(0,math.min(255,self:GetNumber()))); if i==1 then Tint.r=v elseif i==2 then Tint.g=v else Tint.b=v end
            Tint.SetRGB(Tint.r,Tint.g,Tint.b,false); Tint.ServerCommit(); self:ClearFocus()
        end)
        eb:SetScript("OnEscapePressed",function(self) self:ClearFocus(); Tint.Refresh() end)
    end

    local function slider(label,y,lo,default,field)
        local step=20
        local group=CreateFrame("Frame",nil,p); group:SetPoint("TOPLEFT",18,y); group:SetSize(232,39)
        local caption=group:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall"); caption:SetPoint("TOPLEFT",8,0); caption:SetText(label)
        if layouts then EditMode.DockSkin.LayoutsFont(caption,10,"body") end
        local value=group:CreateFontString(nil,"OVERLAY","GameFontNormal"); value:SetPoint("TOPRIGHT",-2,0); value:SetJustifyH("RIGHT")
        value:SetTextColor(1,0.82,0,1)
        if layouts then
            EditMode.DockSkin.LayoutsFont(value,12,"heading")
            value:ClearAllPoints();value:SetPoint("TOPRIGHT",-2,2)
        end

        local s=CreateFrame("Slider",nil,group); s:SetOrientation("HORIZONTAL"); s:SetPoint("TOPLEFT",30,-15); s:SetSize(172,19)
        s:SetMinMaxValues(lo,100); s:SetValueStep(step); s:SetObeyStepOnDrag(true)
        local sliderAtlas=MEDIA.."catalogue/options-slider-atlas.tga"
        local function atlas(tex,l,r,t,b) tex:SetTexture(sliderAtlas); tex:SetTexCoord(l/32,r/32,t/128,b/128) end
        local capL=s:CreateTexture(nil,"BACKGROUND"); atlas(capL,14,25,41,58); capL:SetSize(11,17); capL:SetPoint("LEFT",s,"LEFT",0,0)
        local capR=s:CreateTexture(nil,"BACKGROUND"); atlas(capR,1,12,62,79); capR:SetSize(11,17); capR:SetPoint("RIGHT",s,"RIGHT",0,0)
        local middle=s:CreateTexture(nil,"BACKGROUND"); atlas(middle,0,1,1,18); middle:SetPoint("TOPLEFT",capL,"TOPRIGHT",-1,0); middle:SetPoint("BOTTOMRIGHT",capR,"BOTTOMLEFT",1,0)
        if layouts then
            capL:Hide();capR:Hide();middle:Hide()
            local track=s:CreateTexture(nil,"BACKGROUND");track:SetAllPoints()
            EditMode.LayoutsArt.Set(track,"tint-track-default")
        end
        local intervals=(100-lo)/step
        for i=1,intervals-1 do
            local shadow=s:CreateTexture(nil,"ARTWORK",nil,1); shadow:SetColorTexture(0,0,0,0.95); shadow:SetSize(3,11); shadow:SetPoint("CENTER",s,"LEFT",172*i/intervals,0)
            local notch=s:CreateTexture(nil,"ARTWORK",nil,2); notch:SetColorTexture(0.42,0.43,0.44,1); notch:SetSize(1,9); notch:SetPoint("CENTER",s,"LEFT",172*i/intervals,0)
        end
        s:SetThumbTexture(sliderAtlas)
        local thumb=s:GetThumbTexture(); thumb:SetTexCoord(1/32,21/32,20/128,39/128); thumb:SetSize(20,19)
        if layouts then EditMode.LayoutsArt.Set(thumb,"tint-thumb-default") end

        local function arrow(l,r,top,bottom,iconW,iconH,point,x,delta)
            local button=CreateFrame("Button",nil,group); button:SetSize(22,24); button:SetPoint(point,group,point,x,-12)
            local icon=button:CreateTexture(nil,"ARTWORK"); atlas(icon,l,r,top,bottom); icon:SetSize(iconW,iconH); icon:SetPoint("CENTER"); button.Icon=icon
            local artName=delta<0 and "tint-arrow-left" or "tint-arrow-right"
            if layouts then icon:SetSize(22,24);EditMode.LayoutsArt.Set(icon,artName.."-default") end
            button:SetScript("OnEnter",function(self)
                if self:IsEnabled() then
                    if layouts then EditMode.LayoutsArt.Set(self.Icon,artName.."-hover")
                    else self.Icon:SetVertexColor(1,0.9,0.55,1) end
                end
            end)
            button:SetScript("OnLeave",function(self)
                if layouts then EditMode.LayoutsArt.Set(self.Icon,artName.."-default") end
                self.Icon:SetVertexColor(self:IsEnabled() and 1 or 0.35,self:IsEnabled() and 1 or 0.35,self:IsEnabled() and 1 or 0.35,1)
            end)
            button:SetScript("OnEnable",function(self) self.Icon:SetVertexColor(1,1,1,1) end)
            button:SetScript("OnDisable",function(self) self.Icon:SetVertexColor(0.35,0.35,0.35,1) end)
            button:SetScript("OnClick",function()
                local old=s:GetValue(); local nextValue=math.max(lo,math.min(100,old+delta))
                if nextValue~=old then s:SetValue(nextValue); Tint.ServerCommit() end
            end)
            return button
        end
        local left=arrow(1,12,41,60,11,19,"TOPLEFT",0,-step)
        local right=arrow(1,10,81,99,9,18,"TOPRIGHT",0,step)
        s.LeftArrow,s.RightArrow,s.ValueText=left,right,value

        local function paint(v)
            v=clampCh(v)
            value:SetFormattedText("%d%%",v); left:SetEnabled(v>lo); right:SetEnabled(v<100)
        end
        s:SetScript("OnValueChanged",function(_,v)
            local snapped=snapTintStep(v,lo)
            if math.abs(v-snapped)>0.01 then s:SetValue(snapped); return end
            v=snapped
            paint(v)
            if Tint.suppress then return end
            Tint[field]=clampCh(v)
            if Tint.Refresh then Tint.Refresh() end
            Tint.Publish()
        end)
        s:SetScript("OnMouseDown",function() s:GetThumbTexture():SetVertexColor(1,0.9,0.55,1) end)
        s:SetScript("OnMouseUp",function() s:GetThumbTexture():SetVertexColor(1,1,1,1); Tint.ServerCommit() end)
        s:SetScript("OnHide",function() s:GetThumbTexture():SetVertexColor(1,1,1,1) end)
        -- SetValue fires OnValueChanged immediately. During panel construction Tint.Refresh is
        -- not installed yet, and initialization must not publish a preview or schedule a commit.
        local wasSuppress=Tint.suppress
        Tint.suppress=true; s:SetValue(default); Tint.suppress=wasSuppress
        paint(default); s.Group=group; return s
    end
    p.satS=slider("Saturation",-286,20,100,"s")
    p.transS=slider("Transparency",-335,0,0,"t")

    local tabRule=p:CreateTexture(nil,"BORDER");tabRule:SetColorTexture(.72,.54,.24,.36)
    tabRule:SetHeight(1);tabRule:SetPoint("BOTTOMLEFT",18,51);tabRule:SetPoint("BOTTOMRIGHT",-18,51)
    p.modeTabs={}
    p.PaintModeTabs=function()
        for id,b in pairs(p.modeTabs) do EditMode.BarChips.SetSelected(b,id==(EditMode.DockCustomize and EditMode.DockCustomize.mode or Tint.mode)) end
    end
    for i,def in ipairs({{"tint","Tint"},{"overlay","Overlay"},{"spell","Spell"}}) do
        local tab=EditMode.BarChips.Button(p,def[2],0,0,74,function() EditMode.DockCustomize.Select(def[1],true) end,{height=26,fontSize=layouts and 11.5 or 12,center=true,kind=layouts and "tint-tab" or "chip"})
        tab:ClearAllPoints();tab:SetPoint("BOTTOMLEFT",18+(i-1)*79,16);tab.available=true;tab.modeId=def[1]
        p.modeTabs[def[1]]=tab
    end
    p.PaintModeTabs()

    p:SetScript("OnUpdate",function()
        -- The tint panel already needs a per-frame driver, so advance its viewport texture here
        -- as well instead of relying exclusively on a second hooked OnUpdate chain.
        if updateTintViewport then updateTintViewport() end
        if Tint.drag then if IsMouseButtonDown("LeftButton") then Tint.Pointer(Tint.drag.frame,Tint.drag.kind) else Tint.EndDrag() end end
    end)

    -- Attach the viewport updater only after the tint driver's OnUpdate is installed. Calling
    -- the helper earlier lets this SetScript replace its per-frame texture-coordinate update on
    -- this client, leaving MainBg visually locked to the window instead of to the viewport.
    local epsilonNineSlice=EpsilonLib and EpsilonLib.Utils and EpsilonLib.Utils.NineSlice
    if not layouts and epsilonNineSlice and type(epsilonNineSlice.SetBackgroundAsViewport)=="function" then
        epsilonNineSlice.SetBackgroundAsViewport(p,body); body:SetVertexColor(.45,.45,.45); body:SetAlpha(.75)

        -- SetBackgroundAsViewport owns this same calculation internally. Mirror it in the tint
        -- driver's established OnUpdate so this panel cannot lose the effect to script-handler
        -- ordering. The cached geometry keeps the added work to four comparisons while stationary.
        local lastLeft,lastTop,lastWidth,lastHeight
        updateTintViewport=function()
            local left,top=p:GetLeft(),p:GetTop()
            local width,height=p:GetWidth(),p:GetHeight()
            if not left or not top then return end
            if left==lastLeft and top==lastTop and width==lastWidth and height==lastHeight then return end
            lastLeft,lastTop,lastWidth,lastHeight=left,top,width,height

            local screenHeight=UIParent:GetHeight()
            local textureSize=1024
            local u1=(left%textureSize)/textureSize
            local v1=((screenHeight-top)%textureSize)/textureSize
            local u2=((left+width)%textureSize)/textureSize
            local v2=((screenHeight-(top-height))%textureSize)/textureSize
            if u2<u1 then u2=u2+1 end
            if v2<v1 then v2=v2+1 end
            body:SetTexCoord(u1,u2,v1,v2)
        end
        updateTintViewport()
    end

    Tint.Refresh=function()
        if not tintPanel then return end
        local rr,gg,bb=Tint.HSVtoRGB(Tint.h,1,1); tintPanel.hueBase:SetColorTexture(rr/100,gg/100,bb/100,1)
        tintPanel.svMark:ClearAllPoints(); tintPanel.svMark:SetPoint("CENTER",tintPanel.sv,"BOTTOMLEFT",Tint.hsvS*tintPanel.sv:GetWidth(),Tint.v*tintPanel.sv:GetHeight())
        tintPanel.hueMark:ClearAllPoints(); tintPanel.hueMark:SetPoint("CENTER",tintPanel.hue,"LEFT",(Tint.h%360)/360*tintPanel.hue:GetWidth(),0)
        if not tintPanel.hex:HasFocus() then tintPanel.hex:SetText(Tint.Hex()) end
        for i,v in ipairs({Tint.r,Tint.g,Tint.b}) do if not tintPanel.rgb[i]:HasFocus() then tintPanel.rgb[i]:SetText(tostring(math.floor(v*255/100+.5))) end end
        Tint.suppress=true; tintPanel.satS:SetValue(Tint.s); tintPanel.transS:SetValue(Tint.t); Tint.suppress=false
        tintPanel.PaintModeTabs()
        tintPanel.title:SetText((EditMode.DockCustomize and EditMode.DockCustomize.mode=="spell") and "Spell" or Tint.mode=="overlay" and "Overlay" or "Tint")
    end
    tintPanel=p
    if EditMode.DockCustomize then EditMode.DockCustomize.Attach(p) end
    p:HookScript("OnShow",function()
        if EditMode.SetCustomizationBodyHighlightHidden then EditMode.SetCustomizationBodyHighlightHidden(true) end
    end)
    p:HookScript("OnHide",function()
        if EditMode.SetCustomizationBodyHighlightHidden then EditMode.SetCustomizationBodyHighlightHidden(false) end
    end)
    Tint.Refresh(); return p
end

EditMode.EnsureTintPanel=function() return tintPanel or MakeTintPanel() end

-- Toggle tint mode. Mutually exclusive with the tools and grab.
local function ToggleTintMode()
    if EditMode.GroupEditing and EditMode.GroupEditing.BlockSingleObjectAction() then return end
    EPSILON_EDIT_MODE_TINTMODE = (EPSILON_EDIT_MODE_TINTMODE == 1) and 0 or 1
    if EPSILON_EDIT_MODE_TINTMODE == 1 then
        EPSILON_EDIT_MODE_GRABMODE = 0
        EPSILON_EDIT_MODE_DELETEMODE = 0
        if grabButton then grabButton:SetChecked(false) end
        if EpsilonEditModeDeleteButton then EpsilonEditModeDeleteButton:SetChecked(false) end
        if not tintPanel then tintPanel = MakeTintPanel() end
        tintPanel:Show()
        local selected=OPLastSelectedObjectData
        local spawn=EditMode.GetCurrentSpawn and EditMode.GetCurrentSpawn()
        if selected and spawn and tostring(selected[1])==spawn then Tint.PrefillFromRecord(selected) end
    else
        Tint.CancelPendingApply()
        if tintPanel then tintPanel:Hide() end
    end
    if tintButton then tintButton:SetChecked(EPSILON_EDIT_MODE_TINTMODE == 1) end
    if EditMode.HousingSounds then EditMode.HousingSounds.Cue("mode", 856, { minGap = 0.1 }) elseif PlaySound then PlaySound(856) end
    RefreshToolVisuals()
    if UpdateInstructions then UpdateInstructions() end
end
EditMode.HideTintPanel = function()
    Tint.SetEyedropper(false)
    Tint.CancelPendingApply()
    if tintPanel then tintPanel:Hide() end
    EPSILON_EDIT_MODE_TINTMODE=0
    if tintButton then tintButton:SetChecked(false) end
end
EditMode.ApplyTintPrefill = function(r,g,b,t,s,mode,baseMode,baseSpell)
    Tint.r,Tint.g,Tint.b,Tint.t,Tint.s=clampCh(r or 100),clampCh(g or 100),clampCh(b or 100),snapTintStep(t or 0,0),snapTintStep(s or 100,20)
    if mode=="tint" or mode=="overlay" then Tint.mode=mode end
    EPSILON_EDIT_MODE_TINTBASE_MODE=tonumber(baseMode) or 0
    EPSILON_EDIT_MODE_TINTBASE_R=Tint.r
    EPSILON_EDIT_MODE_TINTBASE_G=Tint.g
    EPSILON_EDIT_MODE_TINTBASE_B=Tint.b
    EPSILON_EDIT_MODE_TINTBASE_S=Tint.s
    EPSILON_EDIT_MODE_TINTBASE_T=Tint.t
    EPSILON_EDIT_MODE_TINTBASE_SPELL=tonumber(baseSpell) or 0
    Tint.h,Tint.hsvS,Tint.v=Tint.RGBtoHSV(Tint.r,Tint.g,Tint.b); if Tint.Refresh then Tint.Refresh() end
end

function EditMode.ShowCustomization(mode)
    if mode and mode ~= "tint" and mode ~= "overlay" and not (mode=="spell" and EditMode.DockCustomize) then return false end
    if EPSILON_EDIT_MODE_TINTMODE ~= 1 then ToggleTintMode() end
    if EditMode.DockCustomize then EditMode.DockCustomize.Select(mode or "tint",false)
    elseif mode then Tint.SetMode(mode, false) end
    return EPSILON_EDIT_MODE_TINTMODE == 1
end

tintButton = CreateFrame("CheckButton", "EpsilonEditModeTintButton", bottom)
do
    local GB2 = math.floor(TBTN * 0.62 + 0.5)
    tintButton:SetSize(GB2, GB2)
    tintButton:SetPoint("LEFT", _G["EpsilonEditModeGrabButton"] or bottom, "RIGHT", 4, 0)
    -- Retail Customize mode uses the alterations icon triplet.
    SheetButton(tintButton, "Normal", MEDIA .. "customize-default.tga")
    SheetButton(tintButton, "Pushed", MEDIA .. "customize-pressed.tga")
    SheetButton(tintButton, "Checked", MEDIA .. "customize-active.tga")
    tintButton:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    tintButton:SetScript("OnClick", function(self) ToggleTintMode(); self:SetChecked(EPSILON_EDIT_MODE_TINTMODE == 1) end)
    tintButton:SetScript("OnEnter", function(s)
        GameTooltip:SetOwner(s, "ANCHOR_TOP"); GameTooltip:SetText("Customize", 1, 1, 1)
        GameTooltip:AddLine("Customize the selected object.", 0.8, 0.8, 0.8, true); GameTooltip:Show()
    end)
    tintButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- Cleanup mode mirrors retail housing's removal tool: stay armed, highlight the exact native hover
-- target in red, and let the DLL hand clicks to the same identity-safe resolver used by Delete.
function EditMode.ToggleDeleteMode()
    if EditMode.GroupEditing and EditMode.GroupEditing.BlockSingleObjectAction() then return end
    EPSILON_EDIT_MODE_DELETEMODE = (EPSILON_EDIT_MODE_DELETEMODE == 1) and 0 or 1
    if EPSILON_EDIT_MODE_DELETEMODE == 1 then
        EPSILON_EDIT_MODE_GRABMODE = 0
        EPSILON_EDIT_MODE_TINTMODE = 0
        if grabButton then grabButton:SetChecked(false) end
        if EditMode.HideTintPanel then EditMode.HideTintPanel() end
    end
    if EpsilonEditModeDeleteButton then EpsilonEditModeDeleteButton:SetChecked(EPSILON_EDIT_MODE_DELETEMODE == 1) end
    if EditMode.HousingSounds then EditMode.HousingSounds.Legacy(856) elseif PlaySound then PlaySound(856) end
    RefreshToolVisuals()
    if UpdateInstructions then UpdateInstructions() end
end

CreateFrame("Button", "EpsilonEditModeBindDeleteMode", UIParent)
EditMode.SetProtectedBindingHandler(EpsilonEditModeBindDeleteMode, EditMode.ToggleDeleteMode)
CreateFrame("CheckButton", "EpsilonEditModeDeleteButton", bottom)
do
    local deleteButton = EpsilonEditModeDeleteButton
    local GB3 = math.floor(TBTN * 0.62 + 0.5)
    deleteButton:SetSize(GB3, GB3)
    deleteButton:SetPoint("LEFT", tintButton, "RIGHT", 4, 0)
    SheetButton(deleteButton, "Normal", MEDIA .. "cleanup-default.tga")
    SheetButton(deleteButton, "Pushed", MEDIA .. "cleanup-pressed.tga")
    SheetButton(deleteButton, "Checked", MEDIA .. "cleanup-active.tga")
    deleteButton:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    local tag = deleteButton:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
    tag:SetPoint("BOTTOMRIGHT", -1, 2); tag:SetText(EditMode.FormatBindingKey(EditMode.GetBinding("cleanup")))
    deleteButton.bindingTag = tag
    deleteButton.bindingId = "cleanup"
    deleteButton:SetScript("OnClick", function(self)
        EditMode.ToggleDeleteMode()
        self:SetChecked(EPSILON_EDIT_MODE_DELETEMODE == 1)
    end)
    deleteButton:SetScript("OnEnter", function(s)
        GameTooltip:SetOwner(s, "ANCHOR_TOP"); GameTooltip:SetText("Delete", 1, 1, 1)
        GameTooltip:AddLine(EditMode.FormatBindingKey(EditMode.GetBinding("cleanup")) ..
            ". Click objects to delete them.", 0.8, 0.8, 0.8, true); GameTooltip:Show()
    end)
    deleteButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

CreateFrame("Button", "EpsilonEditModeBindSnapToggle", UIParent)
EditMode.SetProtectedBindingHandler(EpsilonEditModeBindSnapToggle, function()
    if EditMode.slash.snap then EditMode.slash.snap() end
end)

-- ========================================================================================
-- Edit-mode hotkey instructions (right side of screen, retail housing styling):
-- rows of [right-justified label][key chip]. Chip = housing-hotkey-icon-key-9slice art
-- (54x40) with the key name centered in Number16Font, exactly like retail's
-- HouseEditorInstructionTemplate; the container mirrors retail's RIGHT x=-30 anchor.
-- ========================================================================================
local instr = CreateFrame("Frame", "EpsilonEditModeInstructions", UIParent)
instr:SetPoint("RIGHT", UIParent, "RIGHT", -30, 0)
instr:SetSize(260, 10)   -- height grows per row
instr:Hide()

local instrRows = {}
instr.layoutHeight = 0
function instr:UpdateRowKey(row)
    local binding = row.bindingId and EditMode.GetBinding(row.bindingId) or ""
    if row.modifier then
        binding = row.modifier .. (binding ~= "" and "-" .. binding or "")
    end
    row.key:SetText(EditMode.FormatBindingKey(binding))
    row.chip:SetWidth(math.max(54, row.key:GetStringWidth() + 18))
end
local function MakeInstructionRow(labelText, bindingId, modifier, mouse)
    local row = CreateFrame("Frame", nil, instr)
    row:SetSize(260, 45)   -- retail minimumHeight 45
    local chip = row:CreateTexture(nil, "BACKGROUND")
    SheetTexture(chip, MEDIA .. "hotkey-chip.tga")
    chip:SetSize(54, 40)
    chip:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    local key = row:CreateFontString(nil, "ARTWORK", "Number16Font")
    key:SetPoint("CENTER", chip, "CENTER", 0, 0)
    key:SetTextColor(HIGHLIGHT_FONT_COLOR.r, HIGHLIGHT_FONT_COLOR.g, HIGHLIGHT_FONT_COLOR.b)
    local labelAnchor = chip
    if mouse then
        local icon = row:CreateTexture(nil, "ARTWORK")
        -- Retail housing-hotkey-icon-leftclick, bundled for the 9.2.7 client.
        icon:SetTexture(MEDIA .. "housing-hotkeys.blp")
        icon:SetTexCoord(35/256, 67/256, 35/128, 67/128)
        icon:SetSize(32, 32)
        icon:SetPoint("RIGHT", row, "RIGHT", -11, 0)
        if modifier then
            chip:ClearAllPoints()
            chip:SetPoint("RIGHT", icon, "LEFT", -16, 0)
            local plus = row:CreateFontString(nil, "ARTWORK", "Number16Font")
            plus:SetPoint("RIGHT", icon, "LEFT", -4, 0)
            plus:SetText("+")
        else
            chip:Hide()
            key:Hide()
            labelAnchor = icon
        end
    end
    local label = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightLarge")
    label:SetPoint("RIGHT", labelAnchor, "LEFT", -10, 0)   -- retail spacing 10
    label:SetJustifyH("RIGHT")
    label:SetText(labelText)
    row.label = label
    row.key = key
    row.chip = chip
    row.bindingId = bindingId
    row.modifier = modifier
    instr:UpdateRowKey(row)
    instrRows[#instrRows + 1] = row
    row:SetPoint("TOPRIGHT", instr, "TOPRIGHT", 0, -instr.layoutHeight)
    instr.layoutHeight = instr.layoutHeight + 45
    instr:SetHeight(instr.layoutHeight)
    return row
end
function instr:MakeSection(labelText)
    local section = CreateFrame("Frame", nil, instr)
    section:SetSize(260, 28)
    section:SetPoint("TOPRIGHT", instr, "TOPRIGHT", 0, -instr.layoutHeight)

    local line = section:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(0.45, 0.45, 0.45, 0.45)
    line:SetHeight(1)
    line:SetPoint("LEFT", section, "LEFT", 0, 0)
    line:SetPoint("RIGHT", section, "RIGHT", -105, 0)

    local label = section:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    label:SetPoint("RIGHT", section, "RIGHT", 0, 0)
    label:SetJustifyH("RIGHT")
    label:SetText(labelText)

    instr.layoutHeight = instr.layoutHeight + 28
    instr:SetHeight(instr.layoutHeight)
    return section
end
local pivotRow = MakeInstructionRow("Pivot: Local", "pivot")
local snapRow  = MakeInstructionRow("Toggle Snap: Grid 1.00", "snapToggle")
MakeInstructionRow("Copy From Object (then click)", "targetAlign")
local originRow = MakeInstructionRow("Origin Selectors", "origins")
MakeInstructionRow("Delete Selection", "delete")
instr:MakeSection("Select")
MakeInstructionRow("Select Object", nil, nil, true)
MakeInstructionRow("Add / Remove Object", nil, "SHIFT", true)
MakeInstructionRow("Box Select (hold + drag)", "boxSelect")
MakeInstructionRow("Add Box (hold + drag)", "boxSelect", "SHIFT")
MakeInstructionRow("Subtract Box (hold + drag)", "boxSelect", "ALT")
instr:MakeSection("Clipboard")
MakeInstructionRow("Copy Selection", "copy")
MakeInstructionRow("Paste & Place", "paste")
instr:MakeSection("Gesture Keys")
MakeInstructionRow("Duplicate Drag", "duplicate")
instr.snapInvertRow = MakeInstructionRow("Temp Snap", "tempSnap")
local vsnapRow = MakeInstructionRow("Vertex Snap", "vertexSnap")
MakeInstructionRow("Grab Scroll Scale", "grabScale")

-- Keep the expanded legend inside the viewport at smaller resolutions/UI scales.
function instr:FitToViewport()
    self:SetScale(math.min(1, math.max(1, UIParent:GetHeight() - 60) / self.layoutHeight))
end
instr:SetScript("OnShow", instr.FitToViewport)
instr:SetScript("OnEvent", instr.FitToViewport)
EditMode.WhenAwake(function()
    instr:RegisterEvent("DISPLAY_SIZE_CHANGED")
    instr:RegisterEvent("UI_SCALE_CHANGED")
end)

function EditMode.UpdateBindingDisplays()
    for i = 1, #instrRows do
        local row = instrRows[i]
        instr:UpdateRowKey(row)
    end
    for i = 1, #toolButtons do
        local button = toolButtons[i]
        if button.bindingTag then
            button.bindingTag:SetText(EditMode.FormatBindingKey(EditMode.GetBinding(button.bindingId)))
        end
    end
    local modalButtons = { grabButton, tintButton, EpsilonEditModeDeleteButton }
    for i = 1, #modalButtons do
        local button = modalButtons[i]
        if button and button.bindingTag then
            button.bindingTag:SetText(EditMode.FormatBindingKey(EditMode.GetBinding(button.bindingId)))
        end
    end
end

-- Snapping.lua owns the Selection-style toolbar submenu. Keep this bridge because the hotkey and
-- slash-command paths already call RefreshGridPanel after changing a setting.
local function RefreshGridPanel()
    if EditMode.RefreshSnappingPanel then EditMode.RefreshSnappingPanel() end
end
EditMode.RefreshGridPanel = RefreshGridPanel

UpdateInstructions = function()
    EditMode.UpdateBindingDisplays()
    pivotRow.label:SetText(EPSILON_EDIT_MODE_SPACE == 1 and "Pivot: Local" or "Pivot: Global")
    if EPSILON_EDIT_MODE_LITESNAPMODE == 0 then
        snapRow.label:SetText("Toggle Snap: Off")
    elseif EPSILON_EDIT_MODE_LITESIZEMODE == 2 then
        snapRow.label:SetText("Toggle Snap: Object Size")
    else
        snapRow.label:SetText(EPSILON_EDIT_MODE_LITESNAPTYPE == 0 and "Toggle Snap: Incremental" or "Toggle Snap: Grid")
    end
    instr.snapInvertRow.label:SetText("Temp Snap")
    vsnapRow.label:SetText(EPSILON_EDIT_MODE_VSNAP == 1 and "Vertex Snap" or "Vertex Snap: Off")
    if grabButton then grabButton:SetChecked(EPSILON_EDIT_MODE_GRABMODE == 1) end
    originRow.label:SetText(EPSILON_EDIT_MODE_ORIGINSELECT == 1 and "Origin Selectors: On" or "Origin Selectors")
    if tintButton then tintButton:SetChecked(EPSILON_EDIT_MODE_TINTMODE == 1) end
    if EpsilonEditModeDeleteButton then EpsilonEditModeDeleteButton:SetChecked(EPSILON_EDIT_MODE_DELETEMODE == 1) end
    RefreshGridPanel()
end
EditMode.UpdateInstructions = UpdateInstructions

local editButton  -- forward ref

-- Hide the default action bars while editing (alpha+mouse, not :Hide(), to dodge Blizzard's
-- re-show churn and combat protection).
local BARS = {
    "MainMenuBar", "MainMenuBarArtFrame", "MultiBarBottomLeft", "MultiBarBottomRight",
    "MultiBarRight", "MultiBarLeft", "StanceBarFrame", "PetActionBarFrame", "PossessBarFrame",
    "MicroButtonAndBagsBar", "StatusTrackingBarManager", "MainMenuBarVehicleLeaveButton",
}
local savedAlpha = {}
local function SetBarsHidden(hide)
    for _, n in ipairs(BARS) do
        local f = _G[n]
        if f then
            if hide then
                if savedAlpha[n] == nil then savedAlpha[n] = f:GetAlpha() end
                f:SetAlpha(0)
                if f.EnableMouse then pcall(f.EnableMouse, f, false) end
            elseif savedAlpha[n] ~= nil then
                f:SetAlpha(savedAlpha[n])
                if f.EnableMouse then pcall(f.EnableMouse, f, true) end
                savedAlpha[n] = nil
            end
        end
    end
end

-- Optional clean edit view. Each group preserves its pre-edit shown state independently, so
-- changing one option while editing never reveals UI that another addon or the player had hidden.
local HIDE_ELEMENT_DEFAULTS = {
    actionBars = true,
    playerFrame = false,
    targetFrame = false,
    minimap = false,
    auras = false,
    chat = false,
    addonFrames = false,
    trpToolbar = false,
    arcanumBooks = false,
}
local savedEditUIGroups = {}
local editUIHideActive = false

local function HideElementEnabled(key)
    EpsilonEditModeDB = EpsilonEditModeDB or {}
    EpsilonEditModeDB.hideEditUIElements = EpsilonEditModeDB.hideEditUIElements or {}
    local values = EpsilonEditModeDB.hideEditUIElements
    if values[key] == nil then values[key] = HIDE_ELEMENT_DEFAULTS[key] and true or false end
    return values[key] == true
end

local function StaticFrames(...)
    local frames = {}
    for i = 1, select("#", ...) do
        local f = select(i, ...)
        if f then frames[#frames + 1] = f end
    end
    return frames
end

local function ChatFrames()
    local frames = StaticFrames(
        _G.GeneralDockManager, _G.ChatFrameMenuButton, _G.ChatFrameChannelButton,
        _G.QuickJoinToastButton, _G.ChatFrameToggleVoiceDeafenButton,
        _G.ChatFrameToggleVoiceMuteButton)
    for i = 1, (NUM_CHAT_WINDOWS or 10) do frames[#frames + 1] = _G["ChatFrame" .. i] end
    return frames
end

local BASE_SPECIAL_FRAMES = {
    ItemRefTooltip = true,
    ColorPickerFrame = true,
    FloatingPetBattleAbilityTooltip = true,
    FloatingGarrisonFollowerTooltip = true,
    FloatingGarrisonShipyardFollowerTooltip = true,
}
local function OtherAddonFrames()
    local frames = {}
    for _, name in ipairs(UISpecialFrames or {}) do
        local f = type(name) == "string" and _G[name] or nil
        local visibility = EditMode.AddonVisibility
        if f and not BASE_SPECIAL_FRAMES[name] and not name:find("^EpsilonEditMode")
            and not (visibility and (not visibility.Hideable(f) or visibility.OwnsFrame(f))) then
            frames[#frames + 1] = f
        end
    end
    return frames
end

local EDIT_UI_GROUPS = {
    playerFrame = function() return StaticFrames(_G.PlayerFrame) end,
    targetFrame = function() return StaticFrames(_G.TargetFrame) end,
    minimap = function() return StaticFrames(_G.MinimapCluster or _G.Minimap) end,
    -- BuffFrame owns the normal 9.2.7 buff and debuff collections. DebuffFrame remains a fallback
    -- for aura replacement addons that publish their own top-level debuff container.
    auras = function() return StaticFrames(_G.BuffFrame, _G.DebuffFrame) end,
    chat = ChatFrames,
    addonFrames = OtherAddonFrames,
}

-- Unit frames are protected: Hide/Show from insecure code is blocked in combat, so a group with a
-- protected member keeps its current state until PLAYER_REGEN_ENABLED refreshes it.
local editUIRefreshAfterCombat = false
local function CombatBlocks(f)
    if not (f and f.IsProtected and InCombatLockdown and InCombatLockdown()) then return false end
    return f:IsProtected() and true or false
end

-- TargetFrame can be shown again by UNIT_TARGET after edit mode has already hidden it. Keep the
-- user's visibility choice authoritative for the full edit-mode session.
EditMode.WhenAwake(function()
    if not _G.TargetFrame then return end
    _G.TargetFrame:HookScript("OnShow", function(self)
        if editUIHideActive and HideElementEnabled("targetFrame") then
            if CombatBlocks(self) then editUIRefreshAfterCombat = true else self:Hide() end
        end
    end)
end)

local function SetFrameGroupHidden(key, hide)
    local saved = savedEditUIGroups[key]
    if hide then
        if saved then return end
        local frames = EDIT_UI_GROUPS[key] and EDIT_UI_GROUPS[key]() or {}
        for i = 1, #frames do
            if CombatBlocks(frames[i]) then editUIRefreshAfterCombat = true; return end
        end
        saved = {}
        savedEditUIGroups[key] = saved
        for i = 1, #frames do
            local f = frames[i]
            if f then
                saved[#saved + 1] = { frame = f, shown = f:IsShown() and true or false }
                f:Hide()
            end
        end
        return
    end
    if not saved then return end
    for i = 1, #saved do
        if CombatBlocks(saved[i].frame) then editUIRefreshAfterCombat = true; return end
    end
    for i = 1, #saved do
        local state = saved[i]
        if state.shown and state.frame then state.frame:Show() end
    end
    savedEditUIGroups[key] = nil
end

-- A WorldFrame font string cannot keep UIParent anchors when Blizzard adds its
-- managed BOTTOM anchor. Repair the observed foreign anchor before UI restoration
-- can trigger the position manager; leave custom ownership and WorldFrame alone.
local function RestoreFramerateAnchorFamily()
    local label = _G.FramerateLabel
    if not label or not _G.WorldFrame or label:GetParent() ~= _G.WorldFrame
        or label.ignoreFramePositionManager or type(UIParent_ManageFramePositions) ~= "function" then
        return
    end
    for i = 1, label:GetNumPoints() do
        local _, relative = label:GetPoint(i)
        if relative == UIParent or relative == "UIParent" then
            label:ClearAllPoints()
            UIParent_ManageFramePositions()
            return
        end
    end
end

local function RefreshEditUIHidden()
    -- The bars' EnableMouse and the frame position manager are blocked in combat too, so the
    -- whole refresh waits for PLAYER_REGEN_ENABLED.
    if InCombatLockdown and InCombatLockdown() then editUIRefreshAfterCombat = true; return end
    RestoreFramerateAnchorFamily()
    if EditMode.AddonVisibility then EditMode.AddonVisibility.SetActive(editUIHideActive) end
    SetBarsHidden(editUIHideActive and HideElementEnabled("actionBars"))
    for key in pairs(EDIT_UI_GROUPS) do
        SetFrameGroupHidden(key, editUIHideActive and HideElementEnabled(key))
    end
end

local function SetEditUIHidden(hide)
    editUIHideActive = hide and true or false
    RefreshEditUIHidden()
end

-- Apply what combat deferred, including a TargetFrame that UNIT_TARGET showed again meanwhile.
local function RefreshEditUIAfterCombat()
    if not editUIRefreshAfterCombat then return end
    editUIRefreshAfterCombat = false
    RefreshEditUIHidden()
    local target = _G.TargetFrame
    if target and editUIHideActive and HideElementEnabled("targetFrame") and savedEditUIGroups.targetFrame
        and target:IsShown() and not CombatBlocks(target) then target:Hide() end
end

local function HideEditUIEnabled()
    return EpsilonEditModeDB and EpsilonEditModeDB.hideEditUI == true
end

-- Public options bridge. The options module uses this so changing the setting while edit mode is
-- already active takes effect immediately instead of waiting for the next edit-mode transition.
EditMode.SetHideEditUI = function(enabled)
    EpsilonEditModeDB = EpsilonEditModeDB or {}
    EpsilonEditModeDB.hideEditUI = enabled and true or false
    SetEditUIHidden(editMode and enabled)
end

EditMode.SetHideEditUIElement = function(key, enabled)
    if HIDE_ELEMENT_DEFAULTS[key] == nil then return end
    EpsilonEditModeDB = EpsilonEditModeDB or {}
    EpsilonEditModeDB.hideEditUIElements = EpsilonEditModeDB.hideEditUIElements or {}
    EpsilonEditModeDB.hideEditUIElements[key] = enabled and true or false
    if editUIHideActive then RefreshEditUIHidden() end
end

-- SetOverrideBinding* calls are protected: a transition attempted in combat is deferred whole
-- rather than half-applied (nil = nothing queued, true = enter, false = exit).
local queuedEdit = nil

-- Edit Mode's keys (and its blocks on the number row) belong to a secure owner: insecure code
-- cannot clear override bindings in combat, but this owner's state driver can. When combat starts
-- they all go back to the game, the runtime's own keys stop too (a keyboard capture), and the
-- bindings return when the fight ends if Edit Mode is still open.
local bindingOwner = CreateFrame("Frame", "EpsilonEditModeBindingOwner", UIParent, "SecureHandlerStateTemplate")
bindingOwner:SetAttribute("_onstate-combat", [[ if newstate == "1" then self:ClearBindings() end ]])
EditMode.WhenAwake(function()
    if RegisterStateDriver then RegisterStateDriver(bindingOwner, "combat", "[combat] 1; 0") end
end)

-- These letter keys remain available for player movement while the configured temporary-snap
-- modifier is held. The modifier prefix follows the saved binding instead of being fixed to Ctrl.
EditMode.movementPassThroughKeys = { "W", "A", "S", "D" }

EditMode.numberRowKeys = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "=" }

-- WoW 9.2.7 canonicalizes modifiers in ALT, CTRL, SHIFT order (UIParent.GetBindingFromClick).
-- A combined chord is allowed only when every modifier it contains is enabled. This keeps four
-- simple settings exhaustive across all eight ordinary modifier combinations.
EditMode.numberRowModifierKinds = {
    { prefix = "" },
    { prefix = "SHIFT-", options = { "numberRowAllowShift" } },
    { prefix = "CTRL-", options = { "numberRowAllowCtrl" } },
    { prefix = "ALT-", options = { "numberRowAllowAlt" } },
    { prefix = "CTRL-SHIFT-", options = { "numberRowAllowCtrl", "numberRowAllowShift" } },
    { prefix = "ALT-SHIFT-", options = { "numberRowAllowAlt", "numberRowAllowShift" } },
    { prefix = "ALT-CTRL-", options = { "numberRowAllowAlt", "numberRowAllowCtrl" } },
    { prefix = "ALT-CTRL-SHIFT-", options = { "numberRowAllowAlt", "numberRowAllowCtrl", "numberRowAllowShift" } },
}

function EditMode.NumberRowKindAllowed(kind)
    local options = EpsilonEditModeDB and EpsilonEditModeDB.options or nil
    if not options then return false end
    if not kind.options then return options.numberRowAllowNone == true end
    for i = 1, #kind.options do
        if options[kind.options[i]] ~= true then return false end
    end
    return true
end

function EditMode.ApplyEditModeBindings()
    ClearOverrideBindings(bindingOwner)

    local reserved = {}
    for i = 1, #EditMode.bindingDefinitions do
        local definition = EditMode.bindingDefinitions[i]
        if EditMode.BindingDefinitionEnabled(definition) then
            local key = EditMode.GetBinding(definition.id)
            if not EditMode.IsBareModifier(key) then reserved[key] = true end
        end
    end
    for i = 1, #EditMode.numberRowModifierKinds do
        local kind = EditMode.numberRowModifierKinds[i]
        if not EditMode.NumberRowKindAllowed(kind) then
            for j = 1, #EditMode.numberRowKeys do
                local key = kind.prefix .. EditMode.numberRowKeys[j]
                if not reserved[key] then
                    SetOverrideBindingClick(bindingOwner, true, key, "EpsilonEditModeBindNumberRowBlock")
                end
            end
        end
    end

    -- The DLL reads a held native key whatever modifier is down. Its modified chords land on the
    -- no-op proxy; Edit Mode's own chords such as Ctrl-V (Paste) are installed last and still win.
    for i = 1, #EditMode.bindingDefinitions do
        local definition = EditMode.bindingDefinitions[i]
        local key = EditMode.GetBinding(definition.id)
        if definition.blockModifiedChords and key ~= "" and not EditMode.IsBareModifier(key) then
            for _, chord in ipairs(EditMode.ModifierChords(key)) do
                SetOverrideBindingClick(bindingOwner, true, chord, "EpsilonEditModeBindNumberRowBlock")
            end
        end
    end

    local tempSnap = EditMode.GetBinding("tempSnap")
    if EditMode.IsBareModifier(tempSnap) then
        for i = 1, #EditMode.movementPassThroughKeys do
            local key = EditMode.movementPassThroughKeys[i]
            local action = GetBindingAction(key, true)
            if type(action) == "string" and action ~= "" then
                SetOverrideBinding(bindingOwner, true, tempSnap .. "-" .. key, action)
            else
                -- An unbound base key should remain inert even if the player has a separate
                -- modified chord configured; the no-op proxy preserves that behavior.
                SetOverrideBindingClick(bindingOwner, true, tempSnap .. "-" .. key,
                    "EpsilonEditModeBindNumberRowBlock")
            end
        end
    end

    -- Holding the Copy gesture (Shift unless changed) turns R into SHIFT-R, which WoW looks up as
    -- its own key, so R did nothing during a Shift-click Grab copy. The keys marked withCopyHeld
    -- also take that chord. An Edit Mode key set on the same chord is applied below and wins.
    local copyModifier = EditMode.GetBinding("duplicate")
    if EditMode.IsBareModifier(copyModifier) then
        for i = 1, #EditMode.bindingDefinitions do
            local definition = EditMode.bindingDefinitions[i]
            local key = EditMode.GetBinding(definition.id)
            if definition.withCopyHeld and definition.button and key ~= ""
                and EditMode.BindingDefinitionEnabled(definition) and not EditMode.IsBareModifier(key) then
                local chord = EditMode.AddModifier(key, copyModifier)
                if chord then SetOverrideBindingClick(bindingOwner, true, chord, definition.button) end
            end
        end
    end

    -- Apply every configured key last. Native actions land on the no-op proxy: this keeps WoW's
    -- gameplay binding from firing while the DLL reads the very same physical key state.
    for i = 1, #EditMode.bindingDefinitions do
        local definition = EditMode.bindingDefinitions[i]
        local key = EditMode.GetBinding(definition.id)
        if key ~= "" and EditMode.BindingDefinitionEnabled(definition) and not EditMode.IsBareModifier(key) then
            if definition.button then
                local proxy = _G[definition.button]
                if not proxy or proxy.epsilonEditModeProtectedBinding ~= true then
                    error("Edit Mode binding proxy " .. definition.button ..
                        " must use EditMode.SetProtectedBindingHandler")
                end
            end
            for _, chord in ipairs(EditMode.BindingKeys(definition, key)) do
                SetOverrideBindingClick(bindingOwner, true, chord,
                    definition.button or "EpsilonEditModeBindNumberRowBlock")
            end
        end
    end
    EditMode.bindingsRefreshQueued = false
end

EditMode.RefreshEditModeBindings = function()
    if InCombatLockdown() then
        EditMode.bindingsRefreshQueued = true
        return
    end
    EditMode.bindingsRefreshQueued = false
    EditMode.RefreshEntryBinding()
    if editMode then EditMode.ApplyEditModeBindings() end
end

-- The object selected outside Edit Mode when it opened (EditMode.OutsideSelectionSnapshot).
local outsideSelection = nil
-- Select (SelectPick.lua) made a .gob select inside Edit Mode: that object is now the one selected
-- outside it, so it is the one that comes back when Edit Mode closes.
function EditMode.KeepOutsideSelection(snapshot)
    if editMode and type(snapshot) == "table" and type(snapshot.raw) == "table" then outsideSelection = snapshot end
end
-- The operation context in which this open Edit Mode last checked build rights.
local rightsContext = nil
local function UncheckEditToggles()
    if editButton then editButton:SetChecked(false) end
    if liteButton then liteButton:SetChecked(false) end
end
local combatf
local function EnterEditMode(allowed)
    if editMode then queuedEdit=nil; return end
    if InCombatLockdown() then
        queuedEdit = true
        -- Still asleep, nothing listens for the end of the fight yet.
        if combatf then combatf:RegisterEvent("PLAYER_REGEN_ENABLED") end
        if editButton then editButton:SetChecked(false) end   -- keep the toggle honest
        if liteButton then liteButton:SetChecked(false) end
        return
    end
    -- Edit Mode's native side needs DirectX 11. Under DirectX 12 the offer to switch (the
    -- Catalogue's GraphicsApi.lua) takes the place of Edit Mode.
    local catalogue = _G.EpsilonGameobjectCatalogue
    if catalogue and type(catalogue.OfferDirectX11) == "function" and catalogue.OfferDirectX11("editmode") then
        UncheckEditToggles()
        return
    end
    -- Edit Mode woke at login unless the game ran DirectX 12 (Dormancy.lua); the build-rights check
    -- below needs it awake.
    EditMode.Dormancy.Wake()
    -- Opens only where this character can build. When the phase data says no, the server is
    -- asked first, and Edit Mode opens once it says otherwise.
    local permission = EditMode.BuildPermission
    if allowed ~= true and permission then
        local now = permission.Check(function(answer)
            if answer then EnterEditMode(true)
            elseif not editMode and EditMode.Feedback then EditMode.Feedback.Warning(permission.REFUSED) end
        end)
        if now ~= true then
            UncheckEditToggles()
            if now == false and EditMode.Feedback then EditMode.Feedback.Warning(permission.REFUSED) end
            return
        end
    end
    rightsContext = EditMode.GetOperationContext()
    outsideSelection = EditMode.OutsideSelectionSnapshot and EditMode.OutsideSelectionSnapshot()
    editMode = true
    EPSILON_EDIT_MODE_EDITMODE = 1
    if EditMode.ReleaseLiteNudges then EditMode.ReleaseLiteNudges(true) end
    EditMode.LiteMode.RefreshActivity()
    if EditMode.LiteNoclip then EditMode.LiteNoclip.RefreshActivity() end
    EditMode.LiteUI.SetMenuShown(editMode)
    SetEditUIHidden(HideEditUIEnabled())
    bottom:Show()
    RefreshToolVisuals()
    EditMode.RefreshEditModeBindings()
    if UpdateInstructions then UpdateInstructions() end
    instr:SetShown(not (EditMode.DockState and EditMode.DockState.Enabled()))
    if editButton then editButton:SetChecked(true) end
    if liteButton then liteButton:SetChecked(true) end
    FireEditMode(true)
end
local function ExitEditMode()
    if not editMode then queuedEdit=nil; return end
    if InCombatLockdown() then
        queuedEdit = false
        if editButton then editButton:SetChecked(true) end
        if liteButton then liteButton:SetChecked(true) end
        return
    end
    -- Frames unlocked for arranging lock first, as Escape locks them, so Edit Mode next opens on
    -- the ordinary bar and not on the Layout window. Every way out comes through here, and a switch
    -- of look does not. Locking lays the frames out again, so it comes before the layer closes and
    -- releases the Catalogue. A layout that fails to apply is reported and never keeps Edit Mode
    -- open.
    local layouts = EditMode.LayoutFrames and EditMode.LayoutFrames.Preferences()
    if layouts and not layouts.locked then safecall(EditMode.LayoutFrames.SetLocked, true) end
    -- Closing always retires the editing selection. With Keep gizmos and keys on, the object
    -- selected outside Edit Mode before it opened is selected again once that retirement
    -- lands, as after a .gob select made outside; selections made inside are not carried out.
    local outside = outsideSelection
    outsideSelection = nil
    local kept = EditMode.LiteMode.KeepWhenClosed("tools") and EditMode.OutsideSelectionRecord
        and EditMode.OutsideSelectionRecord(outside)
    if EditMode.DropSelection then EditMode.DropSelection("Edit Mode closed.") end
    if kept and EditMode.KeepSelectionAfterClose then EditMode.KeepSelectionAfterClose(kept) end
    editMode = false
    EPSILON_EDIT_MODE_EDITMODE = 0
    EditMode.LiteMode.RefreshActivity()
    if EditMode.LiteNoclip then EditMode.LiteNoclip.RefreshActivity() end
    bottom:Hide()
    instr:Hide()
    EPSILON_EDIT_MODE_GRABMODE = 0   -- never leave edit mode still carrying something
    EPSILON_EDIT_MODE_DELETEMODE = 0 -- nor cleanup mode armed
    -- Respect explicit keep-when-closed preferences while world picking exits.
    if not EditMode.LiteMode.IsToolsActive() then
        if EditMode.HideTintPanel then EditMode.HideTintPanel() end
        if EditMode.CancelClipboardPaste then EditMode.CancelClipboardPaste(true) end
    end
    if EditMode.Clipboard then EditMode.Clipboard.hoverRequestPending = nil end
    SetEditUIHidden(false)
    ClearOverrideBindings(bindingOwner)
    EditMode.RefreshEditModeBindings()
    if editButton then editButton:SetChecked(false) end
    if liteButton then liteButton:SetChecked(false) end
    EditMode.LiteUI.SetMenuShown(false)
    FireEditMode(false)
end
-- Edit Mode closes when the character moves somewhere it can't build. Checked again only after
-- the phase or map changes, since the phase data that answers is sent on entering a phase.
local rightsAsking = nil -- {context, at} while the server is asked
local function CheckBuildRights()
    local permission = EditMode.BuildPermission
    if not editMode or not permission then return end
    local context = EditMode.GetOperationContext()
    if context == rightsContext then return end
    if rightsAsking and rightsAsking.context == context and GetTime() - rightsAsking.at < 5 then return end
    local function settle(allowed)
        if rightsAsking and rightsAsking.context == context then rightsAsking = nil end
        if not editMode or EditMode.GetOperationContext() ~= context then return end
        rightsContext = context
        if allowed then return end
        ExitEditMode() -- in combat, it closes once combat ends
        if not editMode and EditMode.Feedback then EditMode.Feedback.Warning(permission.CLOSED) end
    end
    local now = permission.Check(settle)
    if now == nil then rightsAsking = { context = context, at = GetTime() } else settle(now) end
end
EditMode.CheckBuildRights = CheckBuildRights
local function ToggleEditMode() if editMode then ExitEditMode() else EnterEditMode() end end
EditMode.ToggleEditMode = ToggleEditMode
EditMode.SetEditMode = function(enabled) if enabled then EnterEditMode() else ExitEditMode() end end

do
-- Entry is available while the editor is closed; other editing keys stay modal. Under DirectX 12,
-- where nothing else of Edit Mode runs, it offers the switch to DirectX 11.
local entry = CreateFrame("Button", "EpsilonEditModeBindEnter", UIParent)
EditMode.SetProtectedBindingHandler(entry, function()
    if not InCombatLockdown() then ToggleEditMode() end
end)
function EditMode.RefreshEntryBinding()
    ClearOverrideBindings(entry)
    if editMode then return end
    local key = EditMode.GetBinding("enterEditMode")
    if key and key ~= "" then
        SetOverrideBindingClick(entry, true, key, "EpsilonEditModeBindEnter")
    end
end
end

SetLiteMode = EditMode.LiteMode.New({
    setMode=EditMode.SetEditMode,
    onDisabled=function()
        if EditMode.HideTintPanel then EditMode.HideTintPanel() end
        if EditMode.CancelClipboardPaste then EditMode.CancelClipboardPaste(true) end
    end,
})
EditMode.SetLiteMode = SetLiteMode
EditMode.SetMenuOpen = SetLiteMode
EditMode.IsMenuOpen = EditMode.IsEditMode

combatf = CreateFrame("Frame")
EditMode.WhenAwake(function()
    combatf:RegisterEvent("PLAYER_REGEN_DISABLED")
    combatf:RegisterEvent("PLAYER_REGEN_ENABLED")
end)
combatf:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_REGEN_DISABLED" then
        -- The secure owner has just handed every Edit Mode key back to the game.
        if editMode then
            EditMode.SetKeyboardCapture(combatf, true)
            if EditMode.Feedback then EditMode.Feedback.Warning("Edit Mode's keys are off until combat ends.") end
        end
        return
    end
    EditMode.SetKeyboardCapture(combatf, false)
    if queuedEdit ~= nil then
        local want = queuedEdit; queuedEdit = nil
        if want then EnterEditMode() else ExitEditMode() end
    end
    if EditMode.bindingsRefreshQueued or editMode then
        EditMode.RefreshEditModeBindings()
    end
    RefreshEditUIAfterCombat()
end)

-- Retail owner-control rail: a 310x39 line/background behind a centered 68x68 editor button.
-- Lite and Options use the native 36px housing controls on either side of the main toggle.
local topControls = CreateFrame("Frame", "EpsilonEditModeTopControls", UIParent)
topControls:SetSize(150, 50)
topControls:SetPoint("TOP", UIParent, "TOP", 0, -30)
topControls:SetMovable(true)
topControls:SetClampedToScreen(true)
topControls:SetToplevel(true)
topControls:SetFrameStrata("HIGH")

local topControlsBackground = topControls:CreateTexture(nil, "BACKGROUND")
topControlsBackground:SetSize(310, 39)
topControlsBackground:SetPoint("CENTER")
SetHousingControlsTexture(topControlsBackground, 1, 6, 311, 45) -- controls-frame

-- House+pencil toggle button. Retail size and relative placement. Shift-drag moves the whole rail.
editButton = CreateFrame("CheckButton", "EpsilonEditModeEditButton", topControls)
editButton:SetSize(68, 68)
editButton:SetPoint("CENTER", topControls, "CENTER", 0, -12)
editButton:EnableMouse(true)
editButton:RegisterForDrag("LeftButton")
SheetButton(editButton, "Normal", MEDIA .. "editbtn-default.tga")
SheetButton(editButton, "Pushed", MEDIA .. "editbtn-pressed.tga")
SheetButton(editButton, "Checked", MEDIA .. "editbtn-active.tga")
SheetButton(editButton, "Highlight", MEDIA .. "editbtn-active.tga", "ADD")
editButton:SetScript("OnDragStart", function() if IsShiftKeyDown() then topControls:StartMoving() end end)
editButton:SetScript("OnDragStop", function()
    topControls:StopMovingOrSizing()
    local p,_,rp,x,y = topControls:GetPoint()
    EpsilonEditModeDB = EpsilonEditModeDB or {}; EpsilonEditModeDB.editBtnPos = { p, rp, x, y }
end)
editButton:SetScript("OnClick", function(self)
    if IsShiftKeyDown() then self:SetChecked(editMode); return end
    ToggleEditMode()
end)
editButton:SetScript("OnEnter", function(s)
    GameTooltip:SetOwner(s, "ANCHOR_BOTTOM")
    GameTooltip:SetText("Edit Mode", 1, 1, 1)
    GameTooltip:AddLine("Shift-drag to move", 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
end)
editButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- The tray adopts this compatibility-named button. The floating Full toggle
-- remains the sole entry point until a launcher is available.
liteButton = EditMode.LiteUI.CreateToggle(topControls)
liteButton:Hide()

-- ========================================================================================
-- Object identity and selected-object observation
-- Exact GUID reads resolve new intent. Confirmed selections and spawns populate
-- the shared GUID identity cache; coordinate observations support existing edit bookkeeping.
-- ========================================================================================
EPSILON_EDIT_MODE_SELSEQ = 0

local US = string.char(31)

local function curPhase()
    return (C_Epsilon and C_Epsilon.GetPhaseId and tonumber(C_Epsilon.GetPhaseId())) or 0
end

local currentSpawn = nil     -- resolved spawnId of the edit-mode clicked object (nil = unknown)
local currentTargetGen = tonumber(EPSILON_EDIT_MODE_TARGETGEN) or 0
local function publishTarget(spawn, generation)
    if generation ~= nil then currentTargetGen = tonumber(generation) or currentTargetGen end
    currentSpawn = spawn and tostring(spawn) or nil
    local lo, hi = decimalToU64Words(currentSpawn)
    EPSILON_EDIT_MODE_TARGETGEN = currentTargetGen
    EPSILON_EDIT_MODE_TARGETSPAWN_LO = lo or 0
    EPSILON_EDIT_MODE_TARGETSPAWN_HI = hi or 0
end
local pendingAdoption = false   -- foreground-owned creation awaiting exact adoption
local pendingAdoptionOwner = nil
EditMode.Clipboard = {
    source = nil,       -- exact source spawn remembered by Ctrl-C (valid only in its phase)
    pendingCopyGen = nil,
    paste = nil,        -- select/copy transaction waiting to adopt its new EPSILON_OBJ_SEL
    pasteTimeout = 4,
    copyProximity = 2,
    lastHoverSeq = 0,
    hoverRequestPending = nil,
}

-- Delete history mirrors the catalogue's assignment/collection feedback: a session-scoped,
-- bounded one-shot chat link owns a frozen restore record. The record is captured from the exact
-- EPSILON_OBJ payload before deletion, never inferred later from entry/position proximity.
-- Shared deletion and Undo are loaded by DeleteUndo.lua.

local selection = EditMode.SelectionLifecycle.New(function(target, generation)
    publishTarget(target and target.spawn, generation)
end)
function EditMode.KeepSelectionAfterClose(raw) selection:KeepAfterClose(raw) end

EditMode.IsResolving = function()
    return EditMode.GetSelectionToken()>0 and not EditMode.IsReleasingSelection() and currentSpawn==nil
end
EditMode.GetCurrentSpawn = function() return currentSpawn end

-- Snapshot the authoritative source identity, not the mutable server selection. Position is only a
-- corroborator for the later copy event; the spawnId + phase remain the clipboard's real identity.
-- Clipboard record and transaction methods are shared in Clipboard.lua.

function EditMode.RequestHoveredCopy()
    if not editMode then return false end
    if EditMode.Clipboard.hoverRequestPending then return true end
    EPSILON_EDIT_MODE_COPYHOVERREQSEQ = (EPSILON_EDIT_MODE_COPYHOVERREQSEQ or 0) + 1
    local request = EPSILON_EDIT_MODE_COPYHOVERREQSEQ
    EditMode.Clipboard.hoverRequestPending = request
    -- Only the world host can inspect hover. Selected-object copy lives in Clipboard.lua.
    C_Timer.After(1.0, function()
        if EditMode.Clipboard.hoverRequestPending ~= request then return end
        EditMode.Clipboard.hoverRequestPending = nil
        Feedback.Error("Couldn't read that object. Select it and copy again.")
    end)
    return true
end

-- Paste and its exact adoption handoff are shared in Clipboard.lua.

-- Spawn adoption: the catalogue spawns an object, the server selects it, and its guid arrives
-- on EPSILON_OBJ_SEL. That IS the handoff -- no `gobject select` is ever re-sent.
function EditMode.SetPendingAdoption(active, ownerToken)
    ownerToken = ownerToken == nil and EditMode.GetSelectionToken() or ownerToken
    if not active and pendingAdoptionOwner ~= ownerToken then return false end
    if active and ownerToken ~= EditMode.GetSelectionToken() then return false end
    pendingAdoption = active and true or false
    pendingAdoptionOwner = active and ownerToken or nil
    return true
end
function EditMode.HasPendingAdoption() return pendingAdoption end

-- created: a creation's own handoff, whose placing click belongs to its Undo step. Grabbing an
-- object that already exists is an edit of its own.
function EditMode.AdoptSpawn(guid, entry, x, y, z, placedTarget, cursorCarry, ownerToken, record, created)
    if guid == nil then return false end
    ownerToken = ownerToken == nil and EditMode.GetSelectionToken() or ownerToken
    if ownerToken ~= EditMode.GetSelectionToken() then return false end
    if not record or not record.guid or not EditMode.ContextMatches(record.context) then return false end
    local carry = cursorCarry or (cursorCarry == nil and editMode and not placedTarget)
    EditMode.Session:SendEvent("ADOPT", { OWNERGEN=ownerToken,
        WORLD=tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0, spawn=tostring(guid), guid=record.guid,
        CARRY=carry and 1 or 0 })
    if carry and created and EditMode.History and EditMode.History.MarkCarried then
        EditMode.History:MarkCarried({ { spawn = tostring(guid) } })
    end
    EditMode.SetPendingAdoption(false, ownerToken)
    return true
end

-- A phase hop invalidates every guid we hold. EpsilonLib fires EPSILON_PHASE_CHANGE
-- (Utils\EventManager.lua:130-137) but only off SCENARIO_UPDATE / PLAYER_ENTERING_WORLD, which
-- a same-map hop need not raise -- so the 1s ticker is the guarantee and the event is just the
-- fast path. Both funnel through the same id comparison, so a double-fire wipes once.
-- The copy on the clipboard stays: PasteClipboard decides where it can be pasted.
local lastPhase = curPhase()
local function CheckPhase()
    local p = curPhase()
    if p == lastPhase then return end
    lastPhase = p
    EditMode.Clipboard.paste = nil
    pendingAdoption = false
    EditMode.Clipboard.pendingCopyGen = nil
    EditMode.Clipboard.hoverRequestPending = nil
    publishTarget(nil)
end
EditMode.WhenAwake(function()
    lastPhase = curPhase()
    if EpsilonLib and EpsilonLib.EventManager and EpsilonLib.EventManager.Register then
        pcall(EpsilonLib.EventManager.Register, EpsilonLib.EventManager, "EPSILON_PHASE_CHANGE",
            function() CheckPhase(); CheckBuildRights() end)
    end
    C_Timer.NewTicker(1, function() CheckPhase(); CheckBuildRights() end)
end)

-- Harvest every server object record; during a resolve, early-exit on the first coord match.
local objf = CreateFrame("Frame")
EditMode.WhenAwake(function()
    objf:RegisterEvent("CHAT_MSG_ADDON")
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        C_ChatInfo.RegisterAddonMessagePrefix("EPSILON_OBJ_INFO")
        C_ChatInfo.RegisterAddonMessagePrefix("EPSILON_OBJ_SEL")
    end
end)
objf:SetScript("OnEvent", function(_, _, prefix, msg, channel, sender)
    if prefix ~= "EPSILON_OBJ_SEL" and prefix ~= "EPSILON_OBJ_INFO" then return end
    local name,realm=UnitFullName("player")
    local fullName=name and (name.."-"..((realm and realm~="") and realm or GetRealmName()))
    if not EditMode.ObjectRecords.TrustedSender(channel,sender,name,fullName) then return end
    local record=EditMode.ObjectRecords.Parse(prefix,msg,EditMode.GetOperationContext(),GetTime())
    if not record then return end
    if EditMode.OperationLog then pcall(EditMode.OperationLog.ObjectRecord, record) end
    EditMode.Transactions:Observe(record)
    if EditMode.Session then EditMode.Session:Observe(record) end
    if EditMode.GroupEditing then EditMode.GroupEditing.Observe(record) end
    local spawnModule=EditMode.Cat and EditMode.Cat.Spawn
    if spawnModule and spawnModule.ObserveRecord then spawnModule.ObserveRecord(record) end
    if EditMode.ObserveClipboardRecord then EditMode.ObserveClipboardRecord(record) end
    local p = record.raw
    local spawn, entry = p[1], p[2]
    local x, y, z = tonumber(p[5]), tonumber(p[6]), tonumber(p[7])
    if not (spawn and entry and x and y and z) then return end
    EditMode.DeleteUndo:Remember(p)

    -- Tint read-back: EPSILON_OBJ_SEL/INFO carry the object's mode ([12]=1 tint, 2 overlay), RGB,
    -- transparency, and saturation. Do not let the select half of an in-flight color chain replace
    -- the picker values with the object's previous server state while the user is still editing.
    if EPSILON_EDIT_MODE_TINTMODE == 1 and spawn == currentSpawn then
        local pendingThisSpawn=Tint.pendingApply and Tint.pendingApply.spawn==spawn
        local applyingThisSpawn=Tint.activeApply and Tint.activeApply.spawn==spawn
        if not Tint.drag and not pendingThisSpawn and not applyingThisSpawn then Tint.PrefillFromRecord(p) end
    end
end)

-- Hover and selection intent share the exact-GUID object-service read.
-- deleting holds each object a Clean Up click is deleting, by exact GUID, from the click until a
-- moment after the server confirms. Another click on it meanwhile (a double click, or a click while
-- it is still on screen) is the same delete: it is not identified or deleted again.
EditMode.ExactHover = { requests = {}, maximum = 8, lifetime = 30, deleting = {}, settle = 3 }
function EditMode.ExactHover.Prune()
    local now = GetTime()
    for key, hold in pairs(EditMode.ExactHover.deleting) do
        if now >= hold.expiresAt then EditMode.ExactHover.deleting[key] = nil end
    end
    for request in pairs(EditMode.ExactHover.requests) do
        local current = EditMode.ContextMatches(request.context) and
            request.world == tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD)
        if request.closed or now >= request.expiresAt or not current then
            EditMode.ExactHover.requests[request] = nil
            if not request.closed then
                request.closed = true
                if request.query then request.query.cancelled = true end
                if current then Feedback.Error("Edit Mode couldn't find the object. Try again.") end
            end
        end
    end
end
EditMode.WhenAwake(function() C_Timer.NewTicker(1, EditMode.ExactHover.Prune) end)

function EditMode.StartExactHoverResolve(words, world, purpose, onResolved)
    if type(words) ~= "table" or #words ~= 4 or world ~= tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD)
        or (purpose ~= "delete" and purpose ~= "copy" and purpose ~= "select")
        or (purpose == "select" and type(onResolved) ~= "function") then return false end
    local exact, any = {}, false
    for i = 1, 4 do
        local word = words[i]
        if type(word) ~= "number" or word ~= word or word < 0 or word >= 4294967296
            or word ~= math.floor(word) then return false end
        exact[i], any = word, any or word ~= 0
    end
    if not any or not EditMode.ObjectEditing or not EditMode.ObjectService then return false end
    EditMode.ExactHover.Prune()
    local context = EditMode.GetOperationContext()
    local deleting, holdKey, hold = EditMode.ExactHover.deleting, nil, nil
    if purpose == "delete" then
        holdKey = tostring(context) .. "|" .. tostring(world) .. "|" .. table.concat(exact, ":")
        local held = deleting[holdKey]
        -- An identification that ended without an answer (cancelled) holds nothing.
        if held and not held.deleting and not EditMode.ExactHover.requests[held.request] then
            deleting[holdKey], held = nil, nil
        end
        if held then return true, held.request end
    end
    local count = 0
    for _ in pairs(EditMode.ExactHover.requests) do count = count + 1 end
    if count >= EditMode.ExactHover.maximum then
        if purpose ~= "select" then Feedback.Error("Too many objects are still loading. Wait a moment.") end
        return false
    end
    local target = { guid=exact, world=world, context=context }
    if holdKey then
        hold = { expiresAt = GetTime() + EditMode.ExactHover.lifetime }
        deleting[holdKey] = hold
    end
    -- after: keep holding for that many seconds; nil lets the next click try again at once.
    local function release(after)
        if not hold or deleting[holdKey] ~= hold then return end
        if after then hold.expiresAt = GetTime() + after else deleting[holdKey] = nil end
    end
    local request
    request = EditMode.ObjectEditing.Identify(target, function(record)
        if request then EditMode.ExactHover.requests[request] = nil end
        if purpose == "select" then onResolved(record)
        elseif purpose == "delete" then
            if hold then hold.deleting = true end
            local answered = false
            local started = EditMode.DeleteSpawn(record.spawn, record.raw, function(success)
                answered = true
                release(success and EditMode.ExactHover.settle or nil)
            end)
            -- Already being deleted another way: that delete answers for it.
            if not started and not answered then release(EditMode.ExactHover.settle) end
        else EditMode.Clipboard:Save(record.spawn, record.raw, "the hovered object") end
    end, function(_, _, retry)
        if request then EditMode.ExactHover.requests[request] = nil end
        release()
        if EditMode.ContextMatches(target.context) and world == tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD)
            and (purpose ~= "select" or not retry) then
            Feedback.Error("Edit Mode couldn't find the object. Try again.")
        end
    end)
    if not request then release(); return false end
    if hold then hold.request = request end
    if not request.closed then
        request.context, request.world, request.expiresAt = target.context, world, GetTime()+EditMode.ExactHover.lifetime
        EditMode.ExactHover.requests[request] = true
    end
    return true, request
end

function EditMode.CompleteSessionIdentification(request)
    request.closed = true
    EditMode.ExactHover.requests[request] = nil
end

function EditMode.CancelSessionIdentification(request)
    request.closed = true
    if request.query then request.query.cancelled = true end
    EditMode.ExactHover.requests[request] = nil
end

-- ========================================================================================
-- Driver: publish ACTIVE from the selected mode, manage Lite, resolve clicks, commit transforms
-- ========================================================================================
local shownLight, shownLiteControls = nil, nil
local lastDelSeq, lastUnselSeq, lastGroupLeftSeq = 0, 0, 0
-- Delete on new objects still on, or on their way to, the cursor (a paste's copies, a Spawn with
-- Grab object) removes them as a cancel does: history stays as it was before they were made.
-- A saved group's Delete asks the same in GroupEditing.Delete.
local function DiscardCarriedCreation(status, spawn, revision)
    local clip = EditMode.SelectionClipboard
    if clip and clip.DiscardOnDelete and clip.DiscardOnDelete(status, spawn, revision) then return true end
    local spawnGrab = EditMode.SpawnWithGrab
    return status == 0 and spawnGrab and spawnGrab.DiscardOnDelete and spawnGrab.DiscardOnDelete(spawn) or false
end
local lastGrabOffSeq = 0
local lastEyedropSeq = 0
local lastPlaceSeq, lastPlaceCancelSeq = 0, 0
-- Drop every trace of the current selection so nothing (gizmo, resolver, ObjectMover) keeps
-- chasing an object that's gone. Called after a delete or a DLL-signalled auto-unselect.
function EditMode.DropSelection(reason, nativeCutoff)
    if EditMode.InteractionLifecycle and EditMode.InteractionLifecycle.interrupting then return false end
    if EditMode.InteractionLifecycle then EditMode.InteractionLifecycle.Interrupt(reason,nativeCutoff) end
    if nativeCutoff then selection:Reset() else selection:Drop() end
    EditMode.Clipboard.pendingCopyGen = nil
    pendingAdoption, pendingAdoptionOwner = false, nil
    if not nativeCutoff then
        EPSILON_EDIT_MODE_CLROVR_ADOPT = 0
        EPSILON_EDIT_MODE_CLROVR = (EPSILON_EDIT_MODE_CLROVR or 0) + 1
    end
end

-- The object selected outside Edit Mode (with .gob select, or a click while gizmos are kept) as
-- Edit Mode opens. With Keep gizmos and keys on, closing Edit Mode selects it again; objects
-- selected inside Edit Mode are not carried out of it. A saved group gives nil.
function EditMode.OutsideSelectionSnapshot()
    local raw = OPLastSelectedObjectData
    if type(raw) ~= "table" or raw[1] == nil then return end
    local session = EditMode.Session
    local target = session and session.targets and session.targets[EditMode.GetSelectionToken()]
    if target and target.isGroup then return end
    return {raw=raw, spawn=tostring(raw[1]), context=EditMode.GetOperationContext()}
end
-- That object's newest record when Edit Mode closes: an edit made in Edit Mode may have given
-- it a new GUID, so a fresher record of the same spawn is preferred.
function EditMode.OutsideSelectionRecord(snapshot)
    if type(snapshot) ~= "table" or not EditMode.ContextMatches(snapshot.context) then return end
    local session = EditMode.Session
    local observed = session and session.observations and session.observations[snapshot.spawn]
    local raw = observed and observed.context == snapshot.context and observed.raw
    if type(raw) == "table" and tostring(raw[1]) == snapshot.spawn and raw[22] and raw[23] then return raw end
    return snapshot.raw
end

-- A refused multi-object edit finishes every member with the same status. Each notice shows
-- once per commit batch, as FinishUnknown shows one per frame; an edit outside a batch keeps
-- all of its notices, and the message text is unchanged.
do
    local noticeBatch, noticeShown = nil, {}
    local function notice(op, kind, message)
        local batch = op.batch
        if batch ~= nil then
            if noticeBatch ~= batch then noticeBatch, noticeShown = batch, {} end
            local key = kind .. ":" .. tostring(message)
            if noticeShown[key] then return end
            noticeShown[key] = true
        end
        Feedback[kind](message)
    end
    function EditMode.SessionStatusNotice(op, status)
        if op.reason and (status=="rejected" or status=="recovering" or status=="waiting_observation") then
            if not op.failureNoticeShown then
                op.failureNoticeShown=true
                notice(op, "Error", plainReason(op.reason, op.reasonContext or { group = op.isGroup }))
            end
        elseif status=="rejected" then notice(op, "Error", op.isGroup and "The server didn't accept that group change." or "The server didn't accept that change. The object went back.")
        elseif status=="recovering" then notice(op, "Warning", "That change didn't go through. The object went back.")
        elseif status=="cancelled" and op.rejectedWhileRecovering then notice(op, "Warning", "Still waiting on your last change, so this one was dropped.")
        elseif status=="unknown" and op.commandCompletesEdit then notice(op, "Warning", "The server hasn't answered yet. The object went back and later changes to it were dropped.")
        elseif status=="unknown" then notice(op, "Info", "Waiting for the server to confirm that change.") end
    end
end

EditMode.Session = EditMode.EditSession.New({
    context=EditMode.GetOperationContext, now=GetTime, spawn=u64WordsToDecimal,
    identityCache=EditMode.IdentityCache,
    resetNative=true,
    commandCompletesEdit=function() return EditMode.LiteMode.IsNativeActive() end,
    canRefreshSelection=EditMode.CanRefreshSelectedObject,
    onObjectRefresh=function(op,record) EditMode.RefreshSelectedObject(op,record) end,
    completeIdentification=EditMode.CompleteSessionIdentification,
    cancelIdentification=EditMode.CancelSessionIdentification,
    readback=function(op,onStatus) return EditMode.ObjectEditing.Read(op,onStatus) end,
    cancel=function(tx)
        if tx.objectService then EditMode.ObjectEditing.Cancel(tx)
        else EditMode.Transactions:Cancel(tx,"Editing context changed.") end
    end,
    onReset=function()
        if EditMode.InteractionLifecycle then EditMode.InteractionLifecycle.Interrupt("Editing context changed.") end
        if EditMode.InspectorActions then EditMode.InspectorActions.ResetContext() end
        selection:Reset()
        if EditMode.Clipboard.paste then
            local paste=EditMode.Clipboard.paste
            paste.detached=true
            EditMode.Clipboard.paste=nil
            if paste.operation then
                if paste.operation.objectService then EditMode.ObjectEditing.Cancel(paste.operation)
                else EditMode.Transactions:Cancel(paste.operation,"Editing context changed.") end
            end
        end
        pendingAdoption=false; pendingAdoptionOwner=nil
        EditMode.Clipboard.pendingCopyGen=nil
        OPLastSelectedObjectData=nil
    end,
    onInterrupt=function(cutoff) EditMode.DropSelection("Selection cleared.",cutoff) end,
    onForeground=function(target,generation)
        target, generation = selection:Foreground(target, generation)
        if target and target.spawn and EditMode.Clipboard.pendingCopyGen==generation then
            EditMode.Clipboard.pendingCopyGen=nil
            EditMode.Clipboard:Save(target.spawn)
        end
    end,
    onIdentityFailure=function(target)
        if EditMode.GetSelectionToken()==target.generation then EditMode.DropSelection() end
        Feedback.Error("Edit Mode couldn't find that object, so your changes to it weren't sent.")
    end,
    onIdentityPending=function(target)
        if not EditMode.Session.identityPendingNotice then
            EditMode.Session.identityPendingNotice=true
            Feedback.Info("Waiting for the server. Your changes will go through when it answers.")
        end
    end,
    onStatus=EditMode.SessionStatusNotice,
})

local driver = EditMode.DriverFrame()
driver:SetScript("OnUpdate", function()
    -- Every frame, so the operation log's millisecond timestamps line up with the native logs.
    local log = EditMode.OperationLog
    if log and log.Calibrate then pcall(log.Calibrate) end
    EditMode.LiteMode.RefreshActivity()
    local sessionV2=EditMode.Session:Poll()
    selection:Poll()
    if EditMode.MultiSelection then EditMode.MultiSelection.Tick() end
    EditMode.Transactions:Pump()
    EditMode.UpdatePendingEditNotice(sessionV2 and (editMode or EditMode.LiteMode.IsToolsActive()) and EPSILON_EDIT_MODE_QUEUEFULL==1)
    if pendingAdoptionOwner and pendingAdoptionOwner~=EditMode.GetSelectionToken() then
        pendingAdoption=false; pendingAdoptionOwner=nil
    end
    local d = OPLastSelectedObjectData
    local hasSel = d ~= nil and d[1] ~= nil
    -- No gizmo where it could move nothing: a phase where this character can't build, or while the
    -- object service is unavailable (LiteMode.GizmoAllowed).
    EPSILON_EDIT_MODE_ACTIVE = not EditMode.IsReleasingSelection() and hasSel and (editMode or EditMode.LiteMode.IsSelectionActive(d))
        and EditMode.LiteMode.GizmoAllowed(d[1]) and 1 or 0

    -- While resolving (or adopting) the server selection churns through candidate selects, so the DLL
    -- holds the gizmo on its own click-pick; when idle the server selection is authoritative and the
    -- gizmo visual == the edit target (currentSpawn). Keeps edits from hitting a non-shown object.
    EPSILON_EDIT_MODE_RESOLVING = (sessionV2 and EditMode.IsResolving()
        or pendingAdoption) and 1 or 0

    -- Keep this block: the runtime reads EPSILON_EDIT_MODE_UIHOVER to stop world clicks and hover
    -- under UI frames.
    if EditMode.LayoutsRuntime and EditMode.LayoutsRuntime.SuppressInactiveHover() then
        -- The no-behavior toolbox can suppress hover without clearing the selection,
        -- changing tooltip preferences, or re-enabling native world clicks.
        EPSILON_EDIT_MODE_UIHOVER = 1
    else
        local focus
        if GetMouseFocus then focus = GetMouseFocus()
        elseif GetMouseFoci then local f = GetMouseFoci(); focus = f and f[1] end
        EPSILON_EDIT_MODE_UIHOVER = (focus ~= nil and focus ~= WorldFrame) and 1 or 0
    end
    EditMode.RefreshKeyboardInputProtection()
    local playerFacing = GetPlayerFacing and GetPlayerFacing()
    if playerFacing then EPSILON_EDIT_MODE_PLAYER_FACING = playerFacing end

    -- Pure-visual catalogue placement. The DLL publishes one of these edges after click/cancel;
    -- spawning remains addon-owned so identity adoption and server persistence stay serialized.
    local placeSeq = EPSILON_EDIT_MODE_PLACESEQ
    if placeSeq and placeSeq ~= lastPlaceSeq then
        lastPlaceSeq = placeSeq
        local S = EditMode.Cat and EditMode.Cat.Spawn
        if S and S.CommitPlacement then
            S.CommitPlacement(EPSILON_EDIT_MODE_PLACEX, EPSILON_EDIT_MODE_PLACEY, EPSILON_EDIT_MODE_PLACEZ,
                              normalizeDegrees(EPSILON_EDIT_MODE_PLACEYAW), EPSILON_EDIT_MODE_PLACESCALE,
                              EPSILON_EDIT_MODE_PLACEREPEAT == 1)
        end
    end
    local placeCancel = EPSILON_EDIT_MODE_PLACECANCELSEQ
    if placeCancel and placeCancel ~= lastPlaceCancelSeq then
        lastPlaceCancelSeq = placeCancel
        local S = EditMode.Cat and EditMode.Cat.Spawn
        if S and S.CancelPlacement then S.CancelPlacement() end
    end

    local wantLight = editMode
    if wantLight ~= shownLight then
        shownLight = wantLight
        EditMode.LiteUI.SetMenuShown(wantLight)
    end
    local enableLiteControls = wantLight and hasSel
    if enableLiteControls ~= shownLiteControls then
        shownLiteControls = enableLiteControls
        SetLiteControlsEnabled(enableLiteControls)
    end

    -- Ctrl-C mouseover fallback (from the DLL). Selection-first copy stays entirely in Lua; native
    -- publishes this edge only in response to the explicit no-selection request above.
    local copyHoverSeq = EPSILON_EDIT_MODE_COPYHOVERSEQ
    if copyHoverSeq and copyHoverSeq ~= EditMode.Clipboard.lastHoverSeq then
        EditMode.Clipboard.lastHoverSeq = copyHoverSeq
        local expectedRequest = EditMode.Clipboard.hoverRequestPending
        if expectedRequest and tonumber(EPSILON_EDIT_MODE_COPYHOVERREQID) == tonumber(expectedRequest) then
            EditMode.Clipboard.hoverRequestPending = nil
            if editMode and tonumber(EPSILON_EDIT_MODE_COPYHOVERSTATUS) == 2 then
                local started=EditMode.StartExactHoverResolve({ EPSILON_EDIT_MODE_COPYHOVERGUID_LOW_LO,
                    EPSILON_EDIT_MODE_COPYHOVERGUID_LOW_HI, EPSILON_EDIT_MODE_COPYHOVERGUID_HIGH_LO,
                    EPSILON_EDIT_MODE_COPYHOVERGUID_HIGH_HI }, EPSILON_EDIT_MODE_COPYHOVERWORLD,
                    "copy")
                if not started then
                    Feedback.Error("Couldn't copy that object. Select it and try again.")
                end
            elseif editMode then
                Feedback.Warning("Select or hover an object before pressing Ctrl-C.")
            end
        end
    end

    -- Delete requests (from the DLL): the selected target usually arrives as an exact spawn; a
    -- Cleanup-tool mouseover supplies the exact loaded object GUID for an identity read.
    -- Neither path disarms the active tool.
    local delSeq = EPSILON_EDIT_MODE_DELSEQ
    if delSeq and delSeq ~= lastDelSeq then
        lastDelSeq = delSeq
        local deleteSpawn = u64WordsToDecimal(EPSILON_EDIT_MODE_DELSPAWN_LO,
                                              EPSILON_EDIT_MODE_DELSPAWN_HI)
        local deleteStatus = tonumber(EPSILON_EDIT_MODE_DELSTATUS)
        if deleteStatus == 4 then
            -- Acknowledge first: native holds its multi-delete latch until this sequence arrives,
            -- so an error inside Delete must not be able to skip it.
            EPSILON_EDIT_MODE_DELMULTIACK = delSeq
            if editMode and DiscardCarriedCreation(4, nil, tonumber(EPSILON_EDIT_MODE_DELMULTIREVISION)) then
                -- Removed as a cancelled paste.
            elseif editMode and EditMode.MultiSelection then
                EditMode.MultiSelection.Delete(tonumber(EPSILON_EDIT_MODE_DELOWNERGEN),
                    tonumber(EPSILON_EDIT_MODE_DELWORLD), tonumber(EPSILON_EDIT_MODE_DELMULTIREVISION))
            end
        elseif editMode and deleteStatus == 3 and EditMode.GroupEditing then
            EditMode.GroupEditing.Delete(deleteSpawn, tonumber(EPSILON_EDIT_MODE_DELOWNERGEN),
                tonumber(EPSILON_EDIT_MODE_DELWORLD))
        elseif editMode and deleteStatus == 0 and deleteSpawn and deleteSpawn ~= "0"
            and DiscardCarriedCreation(0, deleteSpawn) then
            -- Removed as a cancelled paste or spawn.
        elseif editMode and deleteStatus == 0 and deleteSpawn and deleteSpawn ~= "0" then
            local selectedDelete = currentSpawn and tostring(currentSpawn) == deleteSpawn
            local deleteOwner, deleteContext = EditMode.GetSelectionToken(), EditMode.GetOperationContext()
            EditMode.DeleteSpawn(deleteSpawn, d, function(success)
                -- Clearing selection cancels unsent work, including this delete's identity read.
                -- Wait for confirmation and never clear a newer selection on a delayed reply.
                if success and selectedDelete and EditMode.ContextMatches(deleteContext) and
                    EditMode.GetSelectionToken() == deleteOwner and currentSpawn and
                    tostring(currentSpawn) == deleteSpawn then EditMode.DropSelection() end
            end)
        elseif editMode and deleteStatus == 2 then
            local started=EditMode.StartExactHoverResolve({ EPSILON_EDIT_MODE_DELGUID_LOW_LO,
                EPSILON_EDIT_MODE_DELGUID_LOW_HI, EPSILON_EDIT_MODE_DELGUID_HIGH_LO,
                EPSILON_EDIT_MODE_DELGUID_HIGH_HI }, EPSILON_EDIT_MODE_DELWORLD,
                "delete")
            if not started then
                Feedback.Error("Couldn't delete that object. Select it and try again.")
            end
        end
    end

    -- The DLL can ask us to drop out of grab mode (it no longer does so after a normal placement --
    -- the mode stays armed for the next pickup -- but the channel is kept for error paths).
    local grabOff = EPSILON_EDIT_MODE_GRABOFFSEQ
    if grabOff and grabOff ~= lastGrabOffSeq then
        lastGrabOffSeq = grabOff
        EPSILON_EDIT_MODE_GRABMODE = 0
        if UpdateInstructions then UpdateInstructions() end
    end

    -- Auto-unselect (from the DLL): the selected object could no longer be resolved. The server's
    -- command selection is never used. With the editor and its tools closed the selection belongs
    -- to ObjectMover, so the edge is consumed without acting on it.
    local unselSeq = EPSILON_EDIT_MODE_UNSELSEQ
    if unselSeq and unselSeq ~= lastUnselSeq then
        lastUnselSeq = unselSeq
        if editMode or EditMode.LiteMode.IsToolsActive() then
            EditMode.DropSelection()
        end
    end

    -- A selected saved group whose objects left the client with no edit of ours out (the DLL's
    -- GROUPLEFTSEQ): a .gob group command respawned them under new GUIDs and sent nothing to follow.
    local groupLeftSeq = EPSILON_EDIT_MODE_GROUPLEFTSEQ
    if groupLeftSeq and groupLeftSeq ~= lastGroupLeftSeq then
        lastGroupLeftSeq = groupLeftSeq
        if (editMode or EditMode.LiteMode.IsToolsActive()) and EditMode.GroupEditing then
            EditMode.GroupEditing.ReselectLeft(tonumber(EPSILON_EDIT_MODE_GROUPLEFTGEN) or 0)
        end
    end

    -- The native picker supplies identity only. Read the stored color through the object service.
    if EditMode.TintEyedropper then EditMode.TintEyedropper.Tick() end
    local eyeSeq = EPSILON_EDIT_MODE_EYEDROPSEQ
    if eyeSeq and eyeSeq ~= lastEyedropSeq then
        lastEyedropSeq = eyeSeq
        if EditMode.TintEyedropper then
            EditMode.TintEyedropper.Receive(EPSILON_EDIT_MODE_EYEDROP_PICKREQUEST,
                EPSILON_EDIT_MODE_EYEDROP_WORLD, {EPSILON_EDIT_MODE_EYEDROP_LOW_LO,
                EPSILON_EDIT_MODE_EYEDROP_LOW_HI, EPSILON_EDIT_MODE_EYEDROP_HIGH_LO,
                EPSILON_EDIT_MODE_EYEDROP_HIGH_HI})
        end
    end
end)

-- SavedVariables bootstrap + login restore -------------------------------------------------
local function bootstrapDB()
    EpsilonEditModeDB = EpsilonEditModeDB or {}
    local oldSchema = tonumber(EpsilonEditModeDB.schema) or 0
    local elements = type(EpsilonEditModeDB.hideEditUIElements) == "table" and
        EpsilonEditModeDB.hideEditUIElements or {}
    EpsilonEditModeDB.hideEditUIElements = elements
    -- Options.lua fills in a missing options table with its defaults; a damaged one goes the same way.
    if type(EpsilonEditModeDB.options) ~= "table" then EpsilonEditModeDB.options = nil end

    -- Schema 6 changes the untouched visibility defaults to an enabled, action-bars-only clean
    -- view. Preserve any customized configuration, but migrate the exact former default set.
    if oldSchema < 6 then
        local options = EpsilonEditModeDB.options
        local missingVisibilitySettings = type(EpsilonEditModeDB.hideEditUI) ~= "boolean"
        local formerDefaults = EpsilonEditModeDB.hideEditUI == false
            and elements.actionBars == true
            and elements.playerFrame == true
            and elements.minimap == true
            and elements.auras == true
            and elements.chat == false
            and elements.addonFrames == false
        if missingVisibilitySettings or formerDefaults then
            EpsilonEditModeDB.hideEditUI = true
            elements.actionBars = true
            elements.playerFrame = false
            elements.targetFrame = false
            elements.minimap = false
            elements.auras = false
            elements.chat = false
            elements.addonFrames = false
            if type(options) == "table" then
                options.hideUI = true
                options.hideActionBars = true
                options.hidePlayerFrame = false
                options.hideTargetFrame = false
                options.hideMinimap = false
                options.hideAuras = false
                options.hideChat = false
                options.hideAddonFrames = false
            end
        end
    end
    -- Schema 7 adds local-only visual recipes.  These are semantic edit intents, not
    -- renderer resources: each object/material lane owns one final value, so repeatedly
    -- changing a texture does not grow an operation-history log.
    EpsilonEditModeDB.localVisuals = type(EpsilonEditModeDB.localVisuals) == "table" and
        EpsilonEditModeDB.localVisuals or {}
    EpsilonEditModeDB.localVisuals.schema = math.max(
        tonumber(EpsilonEditModeDB.localVisuals.schema) or 0, 1)
    EpsilonEditModeDB.localVisuals.wmo =
        type(EpsilonEditModeDB.localVisuals.wmo) == "table" and
        EpsilonEditModeDB.localVisuals.wmo or {}
    EpsilonEditModeDB.localVisuals.m2 =
        type(EpsilonEditModeDB.localVisuals.m2) == "table" and
        EpsilonEditModeDB.localVisuals.m2 or {}
    if type(EpsilonEditModeDB.hideEditUI) ~= "boolean" then EpsilonEditModeDB.hideEditUI = true end
    -- A new profile starts on a Fixed grid with Static 1 yard steps (MigrateLayoutsSettings below).
    EpsilonEditModeDB.snap = type(EpsilonEditModeDB.snap) == "table" and EpsilonEditModeDB.snap or
        { on = 0, move = 1, grid = 1.0, mult = 1.0, rot = 15, vsnap = 1, vrad = 22, rayflags = 1 }
    -- Schema 8 adds target-relative quarter-turn alignment. Missing or invalid values opt into the
    -- new default; an explicit zero remains the user's toggle choice.
    local align90 = tonumber(EpsilonEditModeDB.snap.targetAlignSnap90)
    EpsilonEditModeDB.snap.targetAlignSnap90 = align90 == 0 and 0 or 1
    EpsilonEditModeDB.schema = math.max(oldSchema, 9)
    EditMode.db = EpsilonEditModeDB
    -- A reload or logout closes Edit Mode without ExitEditMode, so frames saved unlocked lock here.
    EditMode.MigrateLayoutsSettings(EditMode.db).locked = true
    EditMode.MigrateLayoutsBindings(EditMode.db)
    EditMode.BootstrapBindings()
end

-- Push the saved snap settings into the globals the DLL reads (and refresh the hotkey panel).
local function ApplySnapSettings()
    local s = EpsilonEditModeDB and EpsilonEditModeDB.snap
    if not s then return end
    EPSILON_EDIT_MODE_SNAP      = s.on or 1
    EPSILON_EDIT_MODE_SNAPMOVE  = s.move or 1
    EPSILON_EDIT_MODE_SNAPGRID  = s.grid or 1.0
    EPSILON_EDIT_MODE_SNAPMULT  = s.mult or 1.0
    EPSILON_EDIT_MODE_SNAPROT   = s.rot or 15
    EPSILON_EDIT_MODE_TARGET_ALIGN_SNAP_90 = tonumber(s.targetAlignSnap90) == 0 and 0 or 1
    EPSILON_EDIT_MODE_VSNAP     = s.vsnap or 1
    EPSILON_EDIT_MODE_VSNAPRAD  = s.vrad or 22
    EPSILON_EDIT_MODE_RAYFLAGS   = 1
    if UpdateInstructions then UpdateInstructions() end
end

-- Positions saved by a drag: {point, relativePoint, x, y}. A damaged value is dropped unapplied.
local ANCHORS = {TOPLEFT=true, TOP=true, TOPRIGHT=true, LEFT=true, CENTER=true, RIGHT=true,
    BOTTOMLEFT=true, BOTTOM=true, BOTTOMRIGHT=true}
local function RestorePoint(frame, key)
    local p = EpsilonEditModeDB[key]
    if p == nil then return end
    local x = type(p) == "table" and tonumber(p[3])
    local y = type(p) == "table" and tonumber(p[4])
    if x and y and math.abs(x) < math.huge and math.abs(y) < math.huge and ANCHORS[p[1]] and ANCHORS[p[2]] then
        frame:ClearAllPoints(); frame:SetPoint(p[1], UIParent, p[2], x, y)
    else
        EpsilonEditModeDB[key] = nil
    end
end

local init = CreateFrame("Frame")
init:RegisterEvent("ADDON_LOADED")
init:RegisterEvent("PLAYER_LOGIN")
EditMode.WhenAwake(function()
    EPSILON_EDIT_MODE_MAPID = tonumber((select(8, GetInstanceInfo()))) or 0
    init:RegisterEvent("PLAYER_ENTERING_WORLD")
end)
init:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
        safecall(bootstrapDB)               -- before PLAYER_LOGIN, so login callbacks see EditMode.db
        self:UnregisterEvent("ADDON_LOADED")
        return
    end
    if event == "PLAYER_ENTERING_WORLD" then
        EPSILON_EDIT_MODE_MAPID = tonumber((select(8, GetInstanceInfo()))) or 0
        return
    end
    -- Damaged saved settings are reported; they never keep the login callbacks from running.
    safecall(bootstrapDB)
    safecall(EditMode.RefreshEditModeBindings)
    -- A cosmetic restore that fails is reported; it never keeps the login callbacks from running.
    safecall(RestorePoint, light, "pos")
    safecall(RestorePoint, topControls, "editBtnPos")
    ApplySnapSettings()
    RefreshToolVisuals()
    -- Under DirectX 12 Edit Mode can't start, so nothing of it runs; the tray button and the Enter
    -- Edit Mode key offer the switch to DirectX 11 instead.
    if not (EditMode.RunsDirectX12 and EditMode.RunsDirectX12()) then EditMode.Dormancy.Wake(true) end
    FireLogin()
end)

-- Slash -----------------------------------------------------------------------------------
-- Table-driven so modules can add verbs (EditMode.slash.cat = ...); the first word is the verb, the
-- rest is handed over verbatim -- verbs take arguments.
EditMode.slash.edit   = function() ToggleEditMode() end
EditMode.slash.on     = EnterEditMode
EditMode.slash.off    = ExitEditMode
EditMode.slash.menu   = EnterEditMode -- Existing macros enter the same editor.
EditMode.slash.lite   = EnterEditMode
EditMode.slash.move   = function() SetTool(1) end
EditMode.slash.rotate = function() SetTool(2) end
EditMode.slash.scale  = function() SetTool(3) end
EditMode.slash.pivot  = function() TogglePivotSpace() end
EditMode.slash.tint   = function() ToggleTintMode() end
EditMode.slash.customize = function() ToggleTintMode() end
EditMode.slash.grab   = function() if ToggleGrabMode then ToggleGrabMode() end end
EditMode.slash.origins = function() ToggleOriginSelectors() end
-- The gizmo outside Edit Mode, the same switch as the Gizmo Dial's Gizmo option and Settings > Gizmo and
-- snapping. "on" or "off" sets it; no word flips it. Like the dial, it changes nothing in combat.
EditMode.slash.gizmo  = function(rest)
    local word = tostring(rest or ""):match("^%s*(.-)%s*$"):lower()
    if word ~= "" and word ~= "on" and word ~= "off" then
        return print(EditMode.CHAT_SENTINEL .. " /editmode gizmo [on|off] shows or hides the gizmo outside Edit Mode.")
    end
    if InCombatLockdown() then return EditMode.Feedback.Info("Edit Mode is unavailable in combat.") end
    local mode = EditMode.LiteMode
    local show = word == "on" or (word == "" and not mode.KeepWhenClosed("tools"))
    mode.SetKeepWhenClosed("tools", show)
    local settings = EditMode.DockSettings
    if settings and settings.frame and settings.frame:IsShown() and settings.Refresh then settings.Refresh() end
    EditMode.Feedback.Info(show and "The gizmo shows outside Edit Mode." or "The gizmo is hidden outside Edit Mode.")
end
EditMode.slash.hideui = function(rest)
    rest = tostring(rest or ""):match("^%s*(.-)%s*$"):lower()
    local enabled
    if rest == "" or rest == "toggle" then
        enabled = not HideEditUIEnabled()
    elseif rest == "on" or rest == "1" or rest == "true" then
        enabled = true
    elseif rest == "off" or rest == "0" or rest == "false" then
        enabled = false
    else
        print(EditMode.CHAT_SENTINEL .. " usage: /editmode hideui [on|off]")
        return
    end
    if EditMode.SetHideEditUI then EditMode.SetHideEditUI(enabled) end
    if EditMode.SaveOption then EditMode.SaveOption("hideUI", enabled) end
    print(EditMode.CHAT_SENTINEL .. " hide configured interface elements in edit mode " ..
        (enabled and "|cff33ff33ON|r" or "|cffff5555OFF|r"))
end
local function snapSet(field, global, value)
    EpsilonEditModeDB = EpsilonEditModeDB or {}
    EpsilonEditModeDB.snap = EpsilonEditModeDB.snap or {}
    EpsilonEditModeDB.snap[field] = value
    _G[global] = value
    if UpdateInstructions then UpdateInstructions() end
end
EditMode.SetSnapSetting = snapSet
SLASH_EPSILONEDITMODE1 = "/editmode"
-- Verbs that open or close Edit Mode themselves. While Edit Mode sleeps (DirectX 12), every other
-- verb tries to enter it first, which offers the switch to DirectX 11.
local ENTRY_VERBS = { edit = true, on = true, off = true, menu = true, lite = true, cat = true, catalogue = true }
SlashCmdList.EPSILONEDITMODE = function(msg)
    local verb, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    if verb == "" then return EnterEditMode() end
    verb = (verb or ""):lower()
    if not ENTRY_VERBS[verb] and not EditMode.IsAwake() then
        EnterEditMode()
        if not EditMode.IsAwake() then return end
    end
    local fn = EditMode.slash[verb]
    if fn then return fn(rest or "") end
    print(EditMode.CHAT_SENTINEL .. " /editmode enters Edit Mode; /editmode off exits. move|rotate|scale switch tool; pivot flips world/local.")
    print(EditMode.CHAT_SENTINEL .. " /editmode log opens the operation log (Copy/Live, Clear).")
    print(EditMode.CHAT_SENTINEL .. " /editmode gizmo [on|off] shows or hides the gizmo outside Edit Mode.")
    print(EditMode.CHAT_SENTINEL .. " Options: /editmode options opens settings for rendering, selection, snapping, and placement.")
    print(EditMode.CHAT_SENTINEL .. " Edit UI: /editmode hideui [on|off] hides the player frame, minimap/buttons, buffs, and debuffs while editing.")
    print(EditMode.CHAT_SENTINEL .. " Snapping: " ..
        EditMode.FormatBindingKey(EditMode.GetBinding("snapToggle")) .. " toggles, hold " ..
        EditMode.FormatBindingKey(EditMode.GetBinding("tempSnap")) .. " to invert, hold " ..
        EditMode.FormatBindingKey(EditMode.GetBinding("vertexSnap")) ..
        " for vertex snapping. Verbs: snap, snapmode, snapgrid <n>, snapmult <0.25|0.5|1|2|4>, snaprot <deg>, vsnap, vsnaprad <px>.")
end

-- Public API for other addons ----------------------------------------------------------
--
-- Other addons reach Edit Mode as EpsilonEditModeAPI. Version 2 adds spawning, Grab placement and
-- the snapping grid:
--
--   if EpsilonEditModeAPI and (EpsilonEditModeAPI.API_VERSION or 0) >= 2 then
--       EpsilonEditModeAPI.SpawnObject({entry=123456, x=x, y=y, z=z, yaw=90}, function(ok, result)
--           if ok then print("Spawned", result) else print(result) end
--       end)
--   end
--
-- Each call returns true, or false and a reason in plain words; bad input never raises an error.
-- A callback runs once, when the outcome is known, and only after a call that returned true.
--
-- SpawnObject(spec, callback): spawns one object through Edit Mode's object service.
--   spec.entry: a gameobject template entry, or spec.displayID: a display ID (either sign).
--   spec.x, spec.y, spec.z: where, all three or none (none: at your character).
--   spec.yaw, spec.pitch, spec.roll: degrees (yaw defaults to your facing, the others to 0).
--   spec.scale: above 0, at most 50. spec.select = true: the new object becomes the selection.
--   Outside Edit Mode the server selects it; inside it, Edit Mode does, as for a Catalogue spawn,
--   unless the selection changed or another object is being placed meanwhile.
--   callback(true, spawnID) once it exists (spawnID is a string, nil if the server named none),
--   or callback(false, reason). At most 32 spawns from other addons wait for the server at once.
-- PlaceWithGrab(spec, callback): spawns spec.entry or spec.displayID (spec.scale optional) and
--   hands it to Grab, so the player places it with the mouse, as a Catalogue spawn with Grab new
--   spawns on. It works whether or not the player turned that setting on. The player's Spawn turn
--   and scale settings apply. A newer placement replaces one not yet placed, which is removed.
--   callback(true, spawnID) once the object exists, or callback(false, reason). Without a
--   callback, Grab tells the player what went wrong. Then exactly one of these runs, after the
--   callback: spec.onPlaced(spawnID) once the player's click placed it, or spec.onCancelled(reason)
--   when the placement ended any other way (cancelled, replaced, removed, the phase changed, or
--   the spawn failed).
-- GrabSelected(): picks up the selection with Grab, as the Grab key does.
-- GetGridSettings(): a copy of the snapping settings (nil and a reason before they load):
--   enabled (Snap on), type ("fixed" or "incremental"), stepMode ("static": steps you set, or
--   "dynamic": steps follow the selection's size), stepScale (0.25, 0.5 or 1 of that size),
--   perAxis (static: a step for each axis), step ({x, y, z} yards in use now), rotationStep
--   (degrees), gridPosition ({x, y, z}) and gridRotation ({x, y, z} degrees) of the fixed grid.
-- SetGridSettings(changes): changes only the fields given, with the same names. step is one
--   number for every axis or {x, y, z}, from 0 to 50000; giving it makes the steps static unless
--   stepMode = "dynamic" is given too. rotationStep is 0.1 to 180. gridPosition and gridRotation
--   take {x, y, z} or {x = x, y = y, z = z}; leave an axis nil to keep it. Nothing changes if any
--   field is invalid, or in combat. These are the player's own saved settings, as the Snapping menu
--   sets them.
-- ResetGridAlignment(): puts the fixed grid's position and rotation back to the world's.
do
    local MAX_SPAWNS_WAITING = 32
    local spawnsWaiting = 0
    local function finite(value, limit)
        return type(value) == "number" and value == value and value >= -limit and value <= limit
    end
    -- The signed ID Edit Mode spawns: a template entry as it is, a display ID negative.
    local function spawnID(spec)
        if type(spec) ~= "table" then return nil, "Give a table with entry or displayID." end
        local entry, display = spec.entry, spec.displayID
        if (entry == nil) == (display == nil) then return nil, "Give either entry or displayID." end
        local id = tonumber(entry or display)
        if entry ~= nil then
            if not id or id ~= math.floor(id) or id < 1 or id > 4294967295 then
                return nil, "entry must be a whole number from 1 to 4294967295."
            end
            return id
        end
        id = id and math.abs(id)
        if not id or id ~= math.floor(id) or id < 1 or id > 2147483648 then
            return nil, "displayID must be a whole number from -2147483648 to 2147483648, other than 0."
        end
        return -id
    end
    local function spawnScale(spec)
        if spec.scale == nil then return true end
        local scale = spec.scale
        if not finite(scale, 1e6) or scale <= 0 or scale > EditMode.ObjectServiceWire.MaxScale then
            return nil, "scale must be above 0 and at most " .. EditMode.ObjectServiceWire.MaxScale .. "."
        end
        return scale
    end
    -- Whether Edit Mode can spawn for another addon now.
    local function spawnReady(callback)
        if callback ~= nil and type(callback) ~= "function" then return false, "callback must be a function." end
        if not EditMode.IsAwake() then
            if EditMode.RunsDirectX12 and EditMode.RunsDirectX12() then
                return false, "Edit Mode doesn't run under DirectX 12."
            end
            return false, "Edit Mode hasn't started yet."
        end
        if not EditMode.RuntimeRunning() then
            return false, EditMode.RuntimeMissingText() or "Edit Mode is still starting. Try again in a moment."
        end
        local permission = EditMode.BuildPermission
        if permission and not permission.CanBuildHere() then
            return false, "You need to be a member, officer or owner of this phase to spawn objects."
        end
        return true
    end
    local function report(callback, success, value)
        if not callback then return end
        local ok, err = pcall(callback, success, value)
        if not ok then geterrorhandler()(err) end
    end
    -- Inside Edit Mode a creation asked to be selected becomes the selection the way the Catalogue's
    -- do, without the cursor: while Edit Mode is still open, the selection is the one it was asked
    -- from, and no other creation or placement is being handed over.
    local function adoptCreated(op, owner)
        local record = op and op.observation
        if not (record and record.guid and record.spawn and EditMode.AdoptSpawn and EditMode.IsEditMode()) then return end
        if EditMode.GetSelectionToken() ~= owner or (EditMode.HasPendingAdoption and EditMode.HasPendingAdoption())
            or EPSILON_EDIT_MODE_CARRYACTIVE == 1 or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 then return end
        local ok, err = pcall(EditMode.AdoptSpawn, record.spawn, record.entry, record.x, record.y, record.z,
            true, false, owner, record, true)
        if not ok then geterrorhandler()(err) end
    end
    local function createdSpawn(op, rows)
        local spawn = op and op.createdSpawn or EditMode.ExtractCreatedSpawnId(rows)
        return spawn ~= nil and tostring(spawn) or nil
    end
    local function failureText(op, rows, state)
        if state == "unknown" then return "The server didn't confirm the spawn. Check the world before spawning again." end
        -- Grab's own lines follow "Spawn with Grab: " and start in lower case.
        if type(rows) == "table" and type(rows[1]) == "string" and rows[1] ~= "" then return (rows[1]:gsub("^%l", string.upper)) end
        local reason = op and op.reason
        if reason == nil or reason == "cancelled" then
            return state == "cancelled" and "The spawn was cancelled before it was sent." or "Couldn't spawn that object."
        end
        return EditMode.ReasonText(reason, op.reasonContext or { action = "Create" })
    end

    function EditMode.SpawnObject(spec, callback)
        local id, reason = spawnID(spec)
        if not id then return false, reason end
        local scale
        scale, reason = spawnScale(spec)
        if not scale then return false, reason end
        local placement = { scale = spec.scale }
        local x, y, z = spec.x, spec.y, spec.z
        if x ~= nil or y ~= nil or z ~= nil then
            if not (finite(x, 1e6) and finite(y, 1e6) and finite(z, 1e6)) then
                return false, "x, y and z must be given together, as numbers."
            end
            placement.x, placement.y, placement.z = x, y, z
        end
        -- As the Catalogue sends a placement: X is roll, Y is pitch and Z is yaw. Create turns a
        -- missing yaw to the character's facing and a missing pitch or roll to 0.
        for key, name in pairs({ rx = "roll", ry = "pitch", rz = "yaw" }) do
            local angle = spec[name]
            if angle ~= nil then
                if not finite(angle, 1e6) then return false, name .. " must be a number of degrees." end
                placement[key] = angle
            end
        end
        local ready
        ready, reason = spawnReady(callback)
        if not ready then return false, reason end
        if spawnsWaiting >= MAX_SPAWNS_WAITING then return false, "Too many objects are waiting to spawn. Give it a moment." end
        -- Outside Edit Mode the server selects it, as `.gob sel` would; inside it, Edit Mode does
        -- (adoptCreated), from the selection it was asked from.
        local inside = EditMode.IsEditMode()
        local selecting = spec.select == true and not inside
        local owner = spec.select == true and inside and EditMode.GetSelectionToken() or nil
        local finished = false
        local function status(op, state)
            if finished then return end
            local final = state == "confirmed" or state == "rejected" or state == "cancelled"
                or (state == "unknown" and op and op.finished)
            if not final then return end
            finished = true
            spawnsWaiting = spawnsWaiting - 1
            local rows = op and op.rows and op.rows[1]
            if state == "confirmed" then
                if owner then adoptCreated(op, owner) end
                report(callback, true, createdSpawn(op, rows))
            else report(callback, false, failureText(op, rows, state)) end
        end
        -- Counted first: the service can answer before Create returns.
        spawnsWaiting = spawnsWaiting + 1
        local ok, op, why = pcall(EditMode.ObjectEditing.Create, id, placement, status, selecting and { select = true } or nil)
        if ok and op then return true end
        if not ok then geterrorhandler()(op); why = "Edit Mode couldn't send the spawn." end
        if not finished then finished = true; spawnsWaiting = spawnsWaiting - 1 end
        return false, why or "Edit Mode couldn't send the spawn."
    end

    function EditMode.PlaceWithGrab(spec, callback)
        local id, reason = spawnID(spec)
        if not id then return false, reason end
        local scale
        scale, reason = spawnScale(spec)
        if not scale then return false, reason end
        local onPlaced, onCancelled = spec.onPlaced, spec.onCancelled
        if onPlaced ~= nil and type(onPlaced) ~= "function" then return false, "onPlaced must be a function." end
        if onCancelled ~= nil and type(onCancelled) ~= "function" then return false, "onCancelled must be a function." end
        local ready
        ready, reason = spawnReady(callback)
        if not ready then return false, reason end
        local spawn = EditMode.SpawnWithGrab
        if not spawn then return false, "Grab isn't available right now." end
        if (tonumber(EPSILON_EDIT_MODE_BRIDGE_VERSION) or 0) < 2 then
            return false, EditMode.ReasonText("runtime-too-old")
        end
        -- An answer that arrives before Request returns waits for it: a refused request has none.
        local accepted, early, finished
        local function result(success, value)
            if finished then return end
            if accepted == nil then early = { success, value }; return end
            finished = true
            report(callback, success, value)
        end
        -- How the placement ended, once, after the callback (Grab orders them). Grab's own line
        -- follows "Spawn with Grab: "; without one, the creation's outcome says why.
        local earlyEnd, endDone
        local function hook(fn, value)
            if not fn then return end
            local hooked, err = pcall(fn, value)
            if not hooked then geterrorhandler()(err) end
        end
        local function finish(placed, value, op)
            if endDone then return end
            if accepted == nil then earlyEnd = { placed, value, op }; return end
            endDone = true
            if placed then hook(onPlaced, tostring(value)); return end
            local why = type(value) == "string" and value ~= "" and (value:gsub("^%l", string.upper))
                or failureText(op, op and op.rows and op.rows[1], op and op.status)
            hook(onCancelled, why)
        end
        -- Without a callback, Grab tells the player what went wrong, as it does for a typed spawn.
        local request = { asked = true, creation = { entry = id, scale = spec.scale, select = true },
            onResult = callback and function(success, rows, op)
                if success then result(true, createdSpawn(op, rows))
                else result(false, failureText(op, rows, op and op.status)) end
            end or nil,
            onEnd = (onPlaced or onCancelled) and finish or nil }
        local ok, taken, why = pcall(spawn.Request, "gobject spawn " .. id, request)
        if not ok then geterrorhandler()(taken); taken, why = false, "Grab couldn't take the spawn." end
        accepted = taken and true or false
        if not accepted then return false, why or (early and early[2]) or "Grab couldn't take the spawn." end
        if early then result(early[1], early[2]) end
        if earlyEnd then finish(earlyEnd[1], earlyEnd[2], earlyEnd[3]) end
        return true
    end

    function EditMode.GrabSelected()
        if InCombatLockdown() then return false, "Edit Mode is unavailable in combat." end
        if not EditMode.IsAwake() then return false, "Edit Mode hasn't started yet." end
        if not EditMode.LiteMode.IsToolsActive() then
            return false, "Edit Mode's tools are off. Open Edit Mode, or keep its gizmo on outside it."
        end
        if not EditMode.LiteActions.Target() then return false, "Select an object first." end
        local ok, taken = pcall(EditMode.LiteControls.Grab, false)
        if not ok then geterrorhandler()(taken); return false, "Grab couldn't pick up the selection." end
        if not taken then return false, "Grab couldn't pick up the selection." end
        return true
    end

    local function snapSettings()
        local saved = EditMode.db and EditMode.db.liteSnap
        if type(saved) ~= "table" or not saved.layoutsSnapSchema or not EditMode.LayoutsSnapping or not EditMode.LiteControls then
            return nil, "Edit Mode's settings haven't loaded yet."
        end
        return saved
    end
    local function axes(values) return { values[1], values[2], values[3] } end

    function EditMode.GetGridSettings()
        local saved, reason = snapSettings()
        if not saved then return nil, reason end
        local snapshot = EditMode.LayoutsSnapping.Snapshot()
        if not snapshot then return nil, "Edit Mode's settings haven't loaded yet." end
        return {
            enabled = saved.enabled == true,
            type = saved.snapType == 0 and "incremental" or "fixed",
            stepMode = snapshot.mode == "dynamic" and "dynamic" or "static",
            stepScale = snapshot.scale,
            perAxis = snapshot.perAxis == true,
            step = axes(snapshot.steps),
            rotationStep = saved.rotationStep,
            gridPosition = axes(saved.positionAnchor),
            gridRotation = { saved.gridRotationX, saved.gridRotationY, saved.gridRotationZ },
        }
    end

    local GRID_FIELDS = { enabled = true, type = true, stepMode = true, stepScale = true, perAxis = true,
        step = true, rotationStep = true, gridPosition = true, gridRotation = true }
    local function moveStep(value) return finite(value, 50000) and value >= 0 end
    -- gridPosition or gridRotation as {x, y, z} or {x = x, y = y, z = z}: the three axes, nil where
    -- one is left out. Nil for a table in neither form, or in both at once.
    local function gridAxes(values)
        if type(values) ~= "table" then return nil end
        local listed = values[1] ~= nil or values[2] ~= nil or values[3] ~= nil
        local keyed = values.x ~= nil or values.y ~= nil or values.z ~= nil
        if listed == keyed then return nil end
        if keyed then return { values.x, values.y, values.z } end
        return { values[1], values[2], values[3] }
    end
    -- Nil when every given field is valid, else the reason.
    local function invalidGrid(changes)
        if type(changes) ~= "table" then return "Give a table of the settings to change." end
        for key in pairs(changes) do
            if not GRID_FIELDS[key] then return "There's no grid setting called " .. tostring(key) .. "." end
        end
        local c = changes
        if c.enabled ~= nil and type(c.enabled) ~= "boolean" then return "enabled must be true or false." end
        if c.type ~= nil and c.type ~= "fixed" and c.type ~= "incremental" then return 'type must be "fixed" or "incremental".' end
        if c.stepMode ~= nil and c.stepMode ~= "static" and c.stepMode ~= "dynamic" then
            return 'stepMode must be "static" or "dynamic".'
        end
        if c.stepScale ~= nil and c.stepScale ~= .25 and c.stepScale ~= .5 and c.stepScale ~= 1 then
            return "stepScale must be 0.25, 0.5 or 1."
        end
        if c.perAxis ~= nil and type(c.perAxis) ~= "boolean" then return "perAxis must be true or false." end
        if c.step ~= nil then
            local perAxis = type(c.step) == "table"
            if perAxis then
                for i = 1, 3 do
                    if not moveStep(c.step[i]) then return "step needs three numbers from 0 to 50000." end
                end
            elseif not moveStep(c.step) then return "step must be from 0 to 50000." end
            if c.perAxis ~= nil and c.perAxis ~= perAxis then
                return "perAxis doesn't match step: one number is for every axis, {x, y, z} for each axis."
            end
        end
        if c.rotationStep ~= nil and not (finite(c.rotationStep, 180) and c.rotationStep >= .1) then
            return "rotationStep must be from 0.1 to 180."
        end
        for _, key in ipairs({ "gridPosition", "gridRotation" }) do
            if c[key] ~= nil then
                local values = gridAxes(c[key])
                if not values then return key .. " must be {x, y, z}." end
                for i = 1, 3 do
                    if values[i] ~= nil and not finite(values[i], 1000000) then
                        return key .. " takes numbers from -1000000 to 1000000."
                    end
                end
            end
        end
    end

    function EditMode.SetGridSettings(changes)
        local saved, reason = snapSettings()
        if not saved then return false, reason end
        reason = invalidGrid(changes)
        if reason then return false, reason end
        if InCombatLockdown() then return false, "Snapping can't be changed in combat." end
        local Snap, Controls, c = EditMode.LayoutsSnapping, EditMode.LiteControls, changes
        local applied = true
        local function apply(result) applied = applied and result ~= false end
        if c.enabled ~= nil then apply(Snap.SetEnabled(c.enabled)) end
        if c.type ~= nil then apply(Snap.SetGridMode(c.type == "fixed" and 1 or 0)) end
        if type(c.step) == "table" then
            apply(Snap.SetPerAxis(true))
            for i = 1, 3 do apply(Snap.SetStep(i, c.step[i])) end
        elseif c.step ~= nil then apply(Snap.SetAllSteps(c.step))
        elseif c.perAxis ~= nil then apply(Snap.SetPerAxis(c.perAxis)) end
        if c.stepScale ~= nil then apply(Snap.SetScale(c.stepScale)) end
        if c.stepMode ~= nil then apply(Snap.SetMode(c.stepMode == "dynamic" and "dynamic" or "uniform")) end
        if c.rotationStep ~= nil then apply(Controls.SetRotationStep(c.rotationStep)) end
        for key, kind in pairs({ gridPosition = "offset", gridRotation = "rotation" }) do
            local values = c[key] ~= nil and gridAxes(c[key])
            if values then
                for i = 1, 3 do
                    if values[i] ~= nil then apply(Controls.SetNumber(kind, i, values[i])) end
                end
            end
        end
        -- As the Snapping menu does after each change: the runtime and open windows show it.
        Controls.Publish()
        if EditMode.DockSettings and EditMode.DockSettings.Refresh then EditMode.DockSettings.Refresh() end
        if not applied then return false, "Some of the settings couldn't be changed." end
        return true
    end

    function EditMode.ResetGridAlignment()
        local saved, reason = snapSettings()
        if not saved then return false, reason end
        if InCombatLockdown() then return false, "Snapping can't be changed in combat." end
        EditMode.LiteControls.ResetGrid()
        if EditMode.DockSettings and EditMode.DockSettings.Refresh then EditMode.DockSettings.Refresh() end
        return true
    end
end

EditMode.API_VERSION = 2
_G.EpsilonEditModeAPI = EditMode
