local _, EditMode = ...

-- Public transient-feedback API ----------------------------------------------------------
--
-- Other addons may feature-detect this service and use it without depending on Edit Mode's
-- internals:
--
--   if EpsilonFeedback then
--       EpsilonFeedback.Success("Object copied.")
--       EpsilonFeedback.Warning("Select an object first.")
--   end
--
-- Show(message, kind, options) accepts info/success/warning/error. Info and success use Blizzard's
-- yellow system-message styling; warning and error use its red error styling. Options may contain a custom
-- `color` ({ r, g, b } or a ColorMixin), `alpha`, `frame`, `soundKitID`, or
-- `vocalErrorSoundID`. The
-- convenience methods accept (message, options). Dot and colon calls are both supported.
--
-- This deliberately shares Blizzard's UIErrorsFrame instead of owning another MessageFrame. Its
-- insert/fade queue therefore composes with UI_ERROR_MESSAGE/UI_INFO_MESSAGE/SYSMSG traffic such
-- as range and cooldown errors. We never replace the frame's scripts, events, parent, or anchors.

local Feedback = rawget(_G, "EpsilonFeedback")
if type(Feedback) ~= "table" then
    Feedback = {}
    _G.EpsilonFeedback = Feedback
end

Feedback.API_VERSION = 1
Feedback.KIND = Feedback.KIND or {
    INFO = "info",
    SUCCESS = "success",
    WARNING = "warning",
    ERROR = "error",
}

local FALLBACK_COLORS = {
    info = { 1.00, 0.82, 0.00 },
    success = { 1.00, 0.82, 0.00 },
    warning = { 1.00, 0.10, 0.10 },
    error = { 1.00, 0.10, 0.10 },
}

local function colorRGB(color, fallback)
    if type(color) == "table" then
        if type(color.GetRGB) == "function" then
            local ok, r, g, b = pcall(color.GetRGB, color)
            if ok and tonumber(r) and tonumber(g) and tonumber(b) then
                return tonumber(r), tonumber(g), tonumber(b)
            end
        end
        local r, g, b = tonumber(color.r or color[1]), tonumber(color.g or color[2]),
            tonumber(color.b or color[3])
        if r and g and b then return r, g, b end
    end
    return fallback[1], fallback[2], fallback[3]
end

local function defaultColor(kind)
    if kind == "warning" or kind == "error" then
        return rawget(_G, "RED_FONT_COLOR") or FALLBACK_COLORS.error
    end
    return rawget(_G, "YELLOW_FONT_COLOR") or FALLBACK_COLORS.info
end

local function playOptionalSound(options)
    if type(options) ~= "table" then return end
    local vocal = tonumber(options.vocalErrorSoundID)
    local sound = tonumber(options.soundKitID)
    if vocal and type(PlayVocalErrorSoundID) == "function" then
        pcall(PlayVocalErrorSoundID, vocal)
    elseif sound and type(PlaySound) == "function" then
        pcall(PlaySound, sound)
    end
end

local function show(message, kind, options)
    if message == nil then return false, "message is required" end
    message = tostring(message)
    if message == "" then return false, "message is empty" end
    -- A bare code that reached the screen without its words.
    if EditMode and EditMode.KnownReasonText then message = EditMode.KnownReasonText(message) or message end

    kind = type(kind) == "string" and kind:lower() or "info"
    if not FALLBACK_COLORS[kind] then kind = "info" end
    options = type(options) == "table" and options or nil

    if EditMode and EditMode.OperationLog then pcall(EditMode.OperationLog.Add, kind, "Feedback", message) end

    local frame = options and options.frame or rawget(_G, "UIErrorsFrame")
    if not frame then return false, "UIErrorsFrame is unavailable" end

    -- Warning and error are both intentionally routed through Blizzard's red external-error helper.
    -- It provides the exact repeat-flash and suppression semantics used by the stock frame.
    if (kind == "warning" or kind == "error") and not (options and options.color) then
        local method = frame.AddExternalErrorMessage
        if type(method) == "function" then
            local ok = pcall(method, frame, message)
            if ok then
                playOptionalSound(options)
                return true
            end
        end
    end

    local r, g, b = colorRGB(options and options.color or defaultColor(kind), FALLBACK_COLORS[kind])
    local alpha = tonumber(options and options.alpha) or 1
    alpha = math.max(0, math.min(1, alpha))
    local messageType = rawget(_G, "LE_GAME_ERR_SYSTEM")

    -- Mirror UIErrorsMixin:AddExternal* for info/success/custom colors: identical repeated text
    -- flashes and refreshes in place, while distinct messages retain the MessageFrame's stack.
    if messageType ~= nil and type(frame.TryFlashingExistingMessage) == "function" then
        local ok, flashed = pcall(frame.TryFlashingExistingMessage, frame, messageType, message)
        if ok and flashed then
            playOptionalSound(options)
            return true
        end
    end

    local method = frame.CheckAddMessage or frame.AddMessage
    if type(method) ~= "function" then return false, "UIErrorsFrame cannot display messages" end
    local ok, err = pcall(method, frame, message, r, g, b, alpha, messageType)
    if not ok then return false, err end
    playOptionalSound(options)
    return true
end

function Feedback.Show(first, second, third, fourth)
    if first == Feedback then return show(second, third, fourth) end
    return show(first, second, third)
end

local function convenience(kind, first, second, third)
    if first == Feedback then return show(second, kind, third) end
    return show(first, kind, second)
end

function Feedback.Info(first, second, third)
    return convenience("info", first, second, third)
end

function Feedback.Success(first, second, third)
    return convenience("success", first, second, third)
end

function Feedback.Warning(first, second, third)
    return convenience("warning", first, second, third)
end

function Feedback.Error(first, second, third)
    return convenience("error", first, second, third)
end

if type(EditMode) == "table" then
    EditMode.Feedback = Feedback

    -- The words a player reads for the short codes the object service and Edit Mode pass around
    -- ("Missing", "Forbidden", "queue-full"). Logic keeps comparing the codes and the Operation Log
    -- keeps them; only what is shown changes. A reason that is already a sentence comes back as it is.
    local CHANGED = "The selection changed. Select the objects again."
    local AGAIN = "That didn't work. Try again."
    local REASON_TEXT = {
        Forbidden = "You don't have permission to change that here.",
        Limit = "That's too many objects at once. Try a smaller selection.",
        Busy = "The server is busy. Try again in a moment.",
        Stale = "That object changed. Select it again and retry.",
        stale = "That object changed. Select it again and retry.",
        Conflict = "That can't be done to these objects as they are now.",
        BadRequest = "The server didn't accept that change.",
        ContextChanged = "You changed phase or map, so nothing changed.",
        ["context-changed"] = "You changed phase or map, so nothing changed.",
        ReplayExpired = "The server lost track of that change. Check the world before trying again.",
        UnknownOperation = "The server lost track of that change. Check the world before trying again.",
        UnsupportedVersion = "Edit Mode needs an update to work on this realm.",
        ["queue-full"] = "Too many changes are waiting. Give it a moment.",
        ["transport-unavailable"] = "Edit Mode can't reach the server right now.",
        timeout = "The server didn't answer in time. Check the world before trying again.",
        ["invalid-request"] = "Edit Mode couldn't send that change.",
        unsupported = "Edit Mode can't change objects on this realm right now.",
        ["runtime-too-old"] = "This needs a newer version of Edit Mode.",
        ["server-too-old"] = "This realm doesn't support that yet.",
        ["invalid-guid"] = CHANGED, ["identity-changed"] = CHANGED, ["identity-mismatch"] = CHANGED,
        ["set-replaced"] = CHANGED, ["set-mismatch"] = CHANGED, ["result-expired"] = CHANGED,
        ["invalid-page"] = CHANGED, ["capacity-or-pending"] = CHANGED,
        ["command failed"] = AGAIN, unavailable = AGAIN, ["no reply"] = AGAIN, Unknown = AGAIN,
    }
    -- Missing has several causes; the request tells them apart.
    local MISSING = {
        object = "That object is gone or too far away.",
        create = "This object isn't available on this realm yet.",
        group = "That group is gone or too far away.",
        restore = "This deletion can't be undone any more.",
        nearest = "There's no object near you.",
    }
    -- context: an object-service operation (its reasonContext), or a table of action ("Create",
    -- "Restore"...), restore, byDisplay, group and nearest. rest: the reason follows a count of what
    -- did change ("Deleted 2 of 5 objects.").
    function EditMode.ReasonText(reason, context, rest)
        if reason == nil then return nil end
        local code = tostring(reason)
        if code == "Forbidden" and rest then return "You don't have permission to change the rest." end
        if code == "Missing" then
            local c = type(context) == "table" and (context.reasonContext or context) or {}
            if c.restore or c.action == "Restore" then return MISSING.restore end
            if c.action == "Create" or c.byDisplay then return MISSING.create end
            if c.nearest then return MISSING.nearest end
            if c.group then return MISSING.group end
            return MISSING.object
        end
        return REASON_TEXT[code] or code
    end
    -- A known code, in plain words; nil for anything else.
    function EditMode.KnownReasonText(reason, context, rest)
        if reason == nil then return nil end
        local code = tostring(reason)
        if code ~= "Missing" and not REASON_TEXT[code] then return nil end
        return EditMode.ReasonText(code, context, rest)
    end

    -- Per-host notice state stays private to this addon, outside the public feedback API.
    local pendingSince, pendingShown, pendingWorld
    function EditMode.UpdatePendingEditNotice(blocked)
        local world = EPSILON_EDIT_MODE_BRIDGEWORLD
        if not blocked or world ~= pendingWorld then
            pendingSince, pendingShown, pendingWorld = nil, nil, world
        end
        if not blocked then return end
        local now = GetTime()
        pendingSince = pendingSince or now
        if not pendingShown and now - pendingSince >= 1 then
            pendingShown = true
            Feedback.Info("Waiting for your earlier changes. Your latest one is kept.")
        end
    end
end
