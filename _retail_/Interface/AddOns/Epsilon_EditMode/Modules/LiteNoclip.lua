local ADDON, EditMode = ...

-- Both profiles publish movement only after current-phase permission and our Fly-on reply.
-- Noclip never switches Fly Mode off, including when closing Lite, logging out or reloading.
local CAMERA = "EPSILON_EDIT_MODE_CAMERA_NOCLIP"
local MOVEMENT = "EPSILON_EDIT_MODE_MOVEMENT_NOCLIP"
local WMO_INTERIORS = "EPSILON_EDIT_MODE_WMO_INTERIORS"
local EXTENDED_ZOOM = "EPSILON_EDIT_MODE_EXTENDED_ZOOM"
local EXTENDED_ZOOM_MULTIPLIER = "EPSILON_EDIT_MODE_EXTENDED_ZOOM_MULTIPLIER"
_G[CAMERA], _G[MOVEMENT], _G[WMO_INTERIORS], _G[EXTENDED_ZOOM] = 0, 0, 0, 0
_G[EXTENDED_ZOOM_MULTIPLIER] = 2.5

local controls = { camera = false, movement = false, wmoInteriors = false, extendedZoom = false,
    extendedZoomMultiplier = 2.5 }
local cameraFeatureKeys = { "camera", "movement", "wmoInteriors", "extendedZoom" }
local liteActive, loggingOut, inWorld = false, false, false
local session, phaseQuery, lastFailure, commandSend
-- When the character last came out of a loading screen, and how long after it a refusal of the
-- phase rights waits for them (see Reconcile).
local enteredWorldAt
local PHASE_RIGHTS_WAIT = 10
local processedRows = setmetatable({}, { __mode = "k" })
local Reconcile

local function Warn(message)
    if EditMode.Feedback and EditMode.Feedback.Warning then
        EditMode.Feedback.Warning(message)
    end
end

local function Refresh()
    if EditMode.RefreshLiteControls then EditMode.RefreshLiteControls() end
end

local function OtherPlayerTargeted()
    return UnitExists("target") and UnitIsPlayer("target") and
        not UnitIsUnit("target", "player")
end

local function Officer()
    if not C_Epsilon then return false end
    if type(C_Epsilon.IsOfficer) == "function" then
        local ok, value = pcall(C_Epsilon.IsOfficer)
        if ok and value == true then return true end
    end
    if type(C_Epsilon.IsOwner) == "function" then
        local ok, value = pcall(C_Epsilon.IsOwner)
        if ok and value == true then return true end
    end
    return false
end

local function ParseFlyResponse(rows)
    if type(rows) ~= "table" then return end
    local ownName = UnitNameUnmodified and UnitNameUnmodified("player")
    if not ownName then return end
    local state
    for _, row in ipairs(rows) do
        if type(row) == "string" then
            local plain = row:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
            local name, value = plain:match("^%[([^%]]+)%]'s Fly Mode has been set to (%a+)%.$")
            if name and name:lower() == ownName:lower() and (value == "on" or value == "off") then
                value = value == "on"
                if state ~= nil and state ~= value then return end
                state = value
            end
        end
    end
    return state
end

local function SetObservedFly(value)
    local cheat = EpsilonLib and EpsilonLib.Cheat
    if cheat and type(cheat.SetCheatStatus) == "function" then
        pcall(cheat.SetCheatStatus, "fly", value)
    end
end

local function FeatureActive(key)
    local mode = EditMode.LiteMode
    return not loggingOut and (liteActive or (EditMode.IsEditMode and EditMode.IsEditMode()) or
        (mode and mode.KeepWhenClosed and
        mode.KeepWhenClosed(key) == true))
end

-- Noclip movement is saved per character: liteCameraControls.movementByCharacter, keyed by the
-- character's GUID. The game knows it from login on; until then movement stays off.
local movementLoaded = false
local function CharacterKey()
    return type(UnitGUID) == "function" and UnitGUID("player") or nil
end
local function SaveMovement(value)
    local key, saved = CharacterKey(), EpsilonEditModeDB and EpsilonEditModeDB.liteCameraControls
    if not key or type(saved) ~= "table" then return end
    if type(saved.movementByCharacter) ~= "table" then
        if not value then return end
        saved.movementByCharacter = {}
    end
    saved.movementByCharacter[key] = value and true or nil
end
local function LoadMovement()
    if movementLoaded then return end
    local key, saved = CharacterKey(), EpsilonEditModeDB and EpsilonEditModeDB.liteCameraControls
    if not key or type(saved) ~= "table" then return end
    movementLoaded = true
    local choices = saved.movementByCharacter
    controls.movement = type(choices) == "table" and choices[key] == true
end

local function DesiredMovement()
    LoadMovement()
    return FeatureActive("movement") and controls.movement
end

local function Current(current)
    return current and session == current and inWorld and DesiredMovement() and
        EditMode.ContextMatches(current.context) and current.officer == Officer()
end

local function PermissionFresh(current)
    return current.permission and (current.officer or GetTime() < current.permissionUntil)
end

local function NativeState()
    _G[CAMERA] = FeatureActive("camera") and controls.camera and 1 or 0
    _G[MOVEMENT] = Current(session) and PermissionFresh(session) and
        session.knownOn == true and not session.pending and
        _G.EPSILON_EDIT_MODE_MOVEMENT_NOCLIP_READY == 1 and 1 or 0
    _G[WMO_INTERIORS] = FeatureActive("wmoInteriors") and controls.wmoInteriors and 1 or 0
    _G[EXTENDED_ZOOM] = FeatureActive("extendedZoom") and controls.extendedZoom and 1 or 0
    _G[EXTENDED_ZOOM_MULTIPLIER] = controls.extendedZoomMultiplier
end

local function ZoomMultiplier(value)
    value = tonumber(value)
    if not value or value ~= value or value == math.huge or value == -math.huge then return 2.5 end
    return math.floor(math.min(5, math.max(1, value)) * 4 + 0.5) / 4
end

-- Stops movement and clears the saved choice. When the server did not answer (unanswered),
-- the saved choice stays, so a reload or the next login tries again; an answer that refuses,
-- or a client that cannot do it, clears it so the player is not warned at every load.
local function StopMovement(message, unanswered)
    session = nil
    controls.movement = false
    if not unanswered then SaveMovement(false) end
    if message then lastFailure = message; Warn(message) end
    NativeState()
    Refresh()
end

local function FlyCommand(command)
    return type(command) == "string" and
        (command == "cheat fly" or command:match("^cheat fly%s"))
end

local function MarkPriorFlyResponses()
    local log = EpsilonLib and EpsilonLib.AddonCommands and EpsilonLib.AddonCommands._CommandLog
    if type(log) ~= "table" then return end
    -- Ignore completed old responses; a command still pending can turn flight off later.
    for i = 1, #log do
        local row = log[i]
        if row and FlyCommand(row.command) and (row.status == "o" or row.status == "f") then
            processedRows[row] = true
        end
    end
end

local function ObserveExternalFly(value)
    if value == false and Current(session) then
        SetObservedFly(false)
        StopMovement("Fly Mode was turned off. Noclip movement was disabled.")
    end
end

local function PollCommandLog()
    if not session then return end
    local log = EpsilonLib and EpsilonLib.AddonCommands and EpsilonLib.AddonCommands._CommandLog
    if type(log) ~= "table" then return end
    for i = math.max(1, #log - 127), #log do
        local row = log[i]
        if row and FlyCommand(row.command) and not processedRows[row] and
            (row.status == "o" or row.status == "f") then
            processedRows[row] = true
            if row.status == "o" and row.name ~= "EpsilonEditModeNoclip" and
                row.name ~= "EpsiLib_UPM" then
                ObserveExternalFly(ParseFlyResponse(row.returnMessages))
            end
        end
    end
end

local function SendFlyOn(current)
    current.pending = true
    NativeState()
    Refresh()
    local finished = false
    local function Complete(success, rows, unanswered)
        if finished then return end
        finished = true
        if not Current(current) then return end
        current.pending = nil
        if unanswered and not current.askedAgain then
            -- No reply at all, as when the command goes out while the character is still
            -- entering the world: the next Reconcile asks once more. A late reply to this
            -- request stays ignored.
            current.askedAgain = true
            NativeState()
            Refresh()
            return
        end
        if success ~= true or ParseFlyResponse(rows) ~= true then
            StopMovement("Fly Mode could not be confirmed. Noclip movement stayed off.", unanswered)
            return
        end
        current.knownOn = true
        SetObservedFly(true)
        NativeState()
        Refresh()
    end
    C_Timer.After(5, function() Complete(false, nil, true) end)
    local ok, accepted = pcall(commandSend, "cheat fly on", Complete, false)
    if not ok or accepted == false then Complete(false) end
end

local QUERY_TIMEOUT, QUERY_RETIRE = 5, 30
local function QueryFlightPermission(current)
    if phaseQuery then
        -- A lost reply must not block every later check: retire an expired query after a bound.
        if not (phaseQuery.expired and GetTime() - phaseQuery.sentAt >= QUERY_RETIRE) then return end
        phaseQuery = nil
    end
    local channel = GetChannelName and GetChannelName(EpsilonLib.channel or "xtensionxtooltip2")
    if not channel or channel == 0 or not C_ChatInfo or
        type(C_ChatInfo.SendAddonMessage) ~= "function" then return end
    local query = { session = current, sentAt = GetTime() }
    phaseQuery = query
    local function Timeout()
        if phaseQuery ~= query then return end
        query.expired = true
        if Current(current) then
            StopMovement("Phase flight permission could not be confirmed. Noclip movement stayed off.", true)
        end
        -- This legacy reply carries no phase/request ID. Keep the slot until it is drained or
        -- retired; a late reply must never be mistaken for permission in a new phase or session.
    end
    C_Timer.After(QUERY_TIMEOUT, Timeout)
    local ok = pcall(C_ChatInfo.SendAddonMessage, "EPSILON_G_TOGLS", "1", "CHANNEL", channel)
    if not ok then Timeout() end
end

local function ReceiveFlightPermission(prefix, message, channel, sender, target)
    if prefix ~= "EPSILON_TOGGLES" or not phaseQuery or channel ~= "WHISPER" or
        type(sender) ~= "string" or sender ~= target then return end
    local ownName = UnitNameUnmodified and UnitNameUnmodified("player")
    if not ownName or sender:match("^[^-]+"):lower() ~= ownName:lower() then return end
    -- Server Channel::AddonSay returns five toggle bits; flight is the fourth.
    local restricted = type(message) == "string" and
        message:match("^[01]\031[01]\031[01]\031([01])\031[01]\030$")
    if not restricted then return end
    local query = phaseQuery
    phaseQuery = nil
    local current = query.session
    -- Only a reply inside the latest request's own window can grant permission.
    if query.expired or GetTime() - query.sentAt > QUERY_TIMEOUT or not Current(current) then return end
    if restricted == "1" then
        StopMovement("Flight is restricted in this phase. Noclip movement stayed off.")
        return
    end
    current.permission = true
    current.nextCheck, current.permissionUntil = GetTime() + 5, GetTime() + 10
    Reconcile()
    Refresh()
end

Reconcile = function()
    if not DesiredMovement() or not inWorld then session = nil; NativeState(); return end
    if not Current(session) then
        MarkPriorFlyResponses()
        session = { context = EditMode.GetOperationContext(), officer = Officer(),
            started = GetTime() }
        session.permission = session.officer
    end
    local current = session
    NativeState()
    if _G.EPSILON_EDIT_MODE_MOVEMENT_NOCLIP_READY ~= 1 then
        if _G.EPSILON_EDIT_MODE_MOVEMENT_NOCLIP_READY == 0 then
            StopMovement("Noclip movement is unavailable in this client.")
        elseif GetTime() - current.started > 8 then
            StopMovement("Noclip isn't available right now. Try again after a /reload.")
        end
        return
    end
    -- The runtime checks the server's phase rights itself; say so instead of waiting. The server
    -- sends them when the character enters a phase, which at login comes after the world has
    -- loaded, so for a short while after a loading screen a refusal waits for them first.
    if _G.EPSILON_EDIT_MODE_MOVEMENT_NOCLIP_ALLOWED == 0 then
        if enteredWorldAt and GetTime() - enteredWorldAt <= PHASE_RIGHTS_WAIT then return end
        StopMovement("Noclip movement works only in phases where you can build.", true)
        return
    end
    if not commandSend then
        StopMovement("Noclip movement needs EpsilonLib to confirm Fly Mode.")
        return
    end
    if current.permission and not PermissionFresh(current) then
        StopMovement("Phase flight permission expired. Enable noclip to check again.", true)
        return
    end
    if not current.permission or (not current.officer and GetTime() >= current.nextCheck) then
        QueryFlightPermission(current)
        if not Current(current) then return end
    end
    if not current.permission then
        if GetTime() - current.started > 10 then
            StopMovement("Phase flight permission could not be confirmed. Noclip movement stayed off.", true)
        end
        return
    end
    if current.pending or current.knownOn then return end
    if OtherPlayerTargeted() then
        if not current.targetWarning then
            current.targetWarning = true
            Warn("Clear your player target before using noclip movement.")
        end
        return
    end
    current.targetWarning = false
    SendFlyOn(current)
end

local API = {}
EditMode.LiteNoclip = API

function API.RefreshActivity()
    NativeState()
    Reconcile()
    Refresh()
end

function API.SetLiteActive(value)
    liteActive = value and true or false
    API.RefreshActivity()
end

-- Compatibility for callers of the former camera-group checkbox. The shared Lite policy is
-- authoritative; this wrapper does not maintain a second saved persistence setting.
function API.SetKeepWhenClosed(value)
    local mode = EditMode.LiteMode
    if mode and mode.SetKeepWhenClosed then
        for _, key in ipairs(cameraFeatureKeys) do mode.SetKeepWhenClosed(key, value) end
    end
end

function API.SetCamera(value)
    controls.camera = value and true or false
    if EpsilonEditModeDB then EpsilonEditModeDB.liteCameraControls.camera = controls.camera end
    NativeState()
    Refresh()
end

function API.SetMovement(value)
    value = value and true or false
    if value and not commandSend then
        StopMovement("Noclip movement needs EpsilonLib to confirm Fly Mode.")
        return false
    end
    controls.movement, movementLoaded = value, true
    lastFailure = nil
    SaveMovement(value)
    Reconcile()
    Refresh()
    return true
end

function API.SetWmoInteriors(value)
    controls.wmoInteriors = value and true or false
    if EpsilonEditModeDB then
        EpsilonEditModeDB.liteCameraControls.wmoInteriors = controls.wmoInteriors
    end
    NativeState()
    Refresh()
end

function API.SetExtendedZoom(value)
    controls.extendedZoom = value and true or false
    if EpsilonEditModeDB then
        EpsilonEditModeDB.liteCameraControls.extendedZoom = controls.extendedZoom
    end
    NativeState()
    Refresh()
end

function API.SetExtendedZoomMultiplier(value)
    controls.extendedZoomMultiplier = ZoomMultiplier(value)
    if EpsilonEditModeDB then
        EpsilonEditModeDB.liteCameraControls.extendedZoomMultiplier = controls.extendedZoomMultiplier
    end
    NativeState()
    Refresh()
end

-- Whether a feature applies now: Edit Mode is open, or its Keep option keeps it on after closing.
function API.FeatureActive(key) return FeatureActive(key) == true end

function API.CameraEnabled() return controls.camera end
function API.MovementEnabled() LoadMovement(); return controls.movement end
function API.WmoInteriorsEnabled() return controls.wmoInteriors end
function API.ExtendedZoomEnabled() return controls.extendedZoom end
function API.ExtendedZoomMultiplier() return controls.extendedZoomMultiplier end
function API.KeepWhenClosed()
    local mode = EditMode.LiteMode
    if not (mode and mode.KeepWhenClosed) then return false end
    for _, key in ipairs(cameraFeatureKeys) do
        if not mode.KeepWhenClosed(key) then return false end
    end
    return true
end
function API.MovementAvailable() return commandSend ~= nil end
function API.StatusText()
    if lastFailure then return lastFailure end
    if DesiredMovement() then
        if _G.EPSILON_EDIT_MODE_MOVEMENT_NOCLIP_READY ~= 1 then
            return "Starting noclip..."
        end
        if not inWorld then return "Waiting for the world to load..." end
        if not session or not session.permission then return "Checking phase flight permission..." end
        if OtherPlayerTargeted() and (not session or session.knownOn ~= true) then
            return "Clear your player target to enable movement."
        end
        if session and session.pending then return "Enabling Fly Mode..." end
        if _G[MOVEMENT] ~= 1 then return "Waiting for Fly Mode confirmation..." end
    end
    if FeatureActive("camera") and controls.camera and _G.EPSILON_EDIT_MODE_CAMERA_NOCLIP_READY == 0 then
        return "Disabling camera collision is unavailable in this client."
    end
    if FeatureActive("wmoInteriors") and controls.wmoInteriors and _G.EPSILON_EDIT_MODE_WMO_INTERIORS_READY == 0 then
        return "WMO interior visibility is unavailable in this client."
    end
    if FeatureActive("extendedZoom") and controls.extendedZoom and _G.EPSILON_EDIT_MODE_EXTENDED_ZOOM_READY == 0 then
        return "Extended camera zoom is unavailable in this client."
    end
end

local events = (EditMode.DriverFrame or CreateFrame)("Frame")
events:RegisterEvent("ADDON_LOADED")
-- The rest waits for Edit Mode to wake (Dormancy.lua): at login, or later once in the world.
local whenAwake = EditMode.WhenAwake or function(fn) fn() end
whenAwake(function()
    for _, event in ipairs({ "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "PLAYER_LEAVING_WORLD", "PLAYER_LOGOUT",
        "PLAYER_TARGET_CHANGED", "CHAT_MSG_SYSTEM", "CHAT_MSG_ADDON" }) do events:RegisterEvent(event) end
    local dormancy = EditMode.Dormancy
    if dormancy and dormancy.awake and not dormancy.atLogin then
        inWorld = true
        Reconcile(); Refresh()
    end
end)
events:SetScript("OnEvent", function(_, event, value, ...)
    if event == "ADDON_LOADED" then
        if value ~= ADDON then return end
        EpsilonEditModeDB = type(EpsilonEditModeDB) == "table" and EpsilonEditModeDB or {}
        EpsilonEditModeDB.liteCameraControls =
            type(EpsilonEditModeDB.liteCameraControls) == "table" and
            EpsilonEditModeDB.liteCameraControls or {}
        -- Retire old per-character restoration markers without issuing Fly-off.
        EpsilonEditModeDB.liteNoclipFlyRestore = nil
        local saved = EpsilonEditModeDB.liteCameraControls
        controls.camera = saved.camera == true
        -- The former account-wide movement choice is retired; it is saved per character now.
        saved.movement = nil
        LoadMovement()
        controls.wmoInteriors = saved.wmoInteriors == true
        controls.extendedZoom = saved.extendedZoom == true
        controls.extendedZoomMultiplier = ZoomMultiplier(saved.extendedZoomMultiplier)
        saved.extendedZoomMultiplier = controls.extendedZoomMultiplier
        local lib = EpsilonLib and EpsilonLib.AddonCommands
        if lib and type(lib.Register) == "function" then
            local ok, sender = pcall(lib.Register, "EpsilonEditModeNoclip")
            if ok and type(sender) == "function" then commandSend = sender end
        end
        if C_ChatInfo and type(C_ChatInfo.RegisterAddonMessagePrefix) == "function" then
            C_ChatInfo.RegisterAddonMessagePrefix("EPSILON_TOGGLES")
        end
        NativeState(); Refresh()
        return
    end
    if event == "PLAYER_LOGIN" then
        loggingOut = false
        NativeState()
    elseif event == "PLAYER_ENTERING_WORLD" then
        inWorld, enteredWorldAt = true, GetTime()
        Reconcile(); Refresh()
    elseif event == "PLAYER_LEAVING_WORLD" or event == "PLAYER_LOGOUT" then
        inWorld, session = false, nil
        if event == "PLAYER_LOGOUT" then loggingOut = true end
        NativeState()
    elseif event == "PLAYER_TARGET_CHANGED" then
        if session then Reconcile(); Refresh() end
    elseif event == "CHAT_MSG_SYSTEM" then
        -- Only a live noclip session reacts to Fly Mode lines; skip parsing other system chat.
        if not session then return end
        ObserveExternalFly(ParseFlyResponse({ value }))
    elseif event == "CHAT_MSG_ADDON" then
        ReceiveFlightPermission(value, ...)
    end
end)

local elapsed = 0
events:SetScript("OnUpdate", function(_, dt)
    -- Withdraw immediately on context/role changes; the next tick obtains new permission.
    if session and (not Current(session) or not PermissionFresh(session)) then NativeState() end
    elapsed = elapsed + dt
    if elapsed < 0.2 then return end
    elapsed = 0
    PollCommandLog()
    if session or DesiredMovement() then Reconcile() end
end)
