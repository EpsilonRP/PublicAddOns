local _, EditMode = ...

-- Edit Mode is for phases where this character can build: a member, officer or owner of the
-- phase (game masters count as owners). The server's phase data (C_Epsilon) says so without a
-- round trip, but it is sent only when the character enters a phase, so a rank given since then
-- is missing from it. Before refusing, ask the object service: its greeting reports the live
-- rights it checks every edit against (no actions at all for a non-member).
local Permission = {}
EditMode.BuildPermission = Permission

Permission.REFUSED = "Edit Mode only opens in phases where you're a member, officer or owner."
Permission.CLOSED = "Edit Mode closed: you aren't a member, officer or owner of this phase."

local RANKS = { "IsOwner", "IsOfficer", "IsMember" }
-- The server check in flight, and the place where the server last allowed what the phase data refused.
local pending, allowedContext

local function Context()
    return EditMode.GetOperationContext and EditMode.GetOperationContext() or nil
end

-- true or false from the phase data, or nil when this client has none.
function Permission.PhaseData()
    local epsilon = C_Epsilon
    if type(epsilon) ~= "table" then return nil end
    local known = false
    for _, name in ipairs(RANKS) do
        local query = epsilon[name]
        if type(query) == "function" then
            known = true
            local ok, value = pcall(query)
            if ok and value == true then return true end
        end
    end
    if known then return false end
    return nil
end

local function Finish(request, allowed)
    if pending ~= request then return end
    pending = nil
    -- An answer for an earlier phase or map says nothing about this one; the next check asks again.
    if Context() ~= request.context then return end
    if allowed then allowedContext = request.context end
    for _, done in ipairs(request.waiters) do done(allowed) end
end

-- Sends one greeting beside the session's own. False when it could not be sent.
local function AskServer(request)
    local service, wire = EditMode.ObjectService, EditMode.ObjectServiceWire
    if type(service) ~= "table" or type(service.Send) ~= "function" or type(wire) ~= "table" then
        return false
    end
    -- Settle a phase or map change first, so that the reset it causes cannot cancel this request.
    if type(service.Tick) == "function" then pcall(service.Tick, service) end
    request.context = Context()
    local ok, sent = pcall(service.Send, service, 1, "Hello", wire.Zero, nil,
        function(reply, status)
            -- Cancelled: the phase or map changed while it waited. Nobody is told.
            if status == "cancelled" then
                if pending == request then pending = nil end
                return
            end
            -- No answer (timeout, busy, an older server) leaves the phase data's refusal standing.
            Finish(request, status == "confirmed" and type(reply) == "table" and
                (tonumber(reply.actions) or 0) ~= 0)
        end, "build rights")
    return ok and sent ~= nil
end

-- Whether this character can build here, from what the client already holds: the phase data, the
-- server's answer to a check in this place, or the session's own greeting here. Asks nothing, so
-- it can run every frame.
function Permission.CanBuildHere()
    if Permission.PhaseData() ~= false then return true end
    local context = Context()
    if allowedContext ~= nil then
        if allowedContext == context then return true end
        allowedContext = nil -- left that place; its answer may be stale on return
    end
    local service = EditMode.ObjectService
    local hello = type(service) == "table" and service.ready and service.capabilities
    return type(hello) == "table" and service.localContext == context and
        (tonumber(hello.actions) or 0) ~= 0
end

-- Whether the object service takes edits here: the server greeted this session in this place. Edit
-- Mode edits only through it, so without it a gizmo could move nothing.
function Permission.ServiceReady()
    local service = EditMode.ObjectService
    return type(service) == "table" and service.ready == true and service.localContext == Context()
end

-- The selection the failed greeting was last asked again for (see GizmoAllowed).
local retriedFor

-- Whether the transform gizmo may show: this character can build here and the object service is
-- ready. Asks nothing when the answer is yes, so it can run every frame. selected names the selection
-- that wants a gizmo: a greeting that failed is asked again once for each new selection, as often
-- as the service allows, since nothing else retries it while idle and the gizmo would otherwise
-- stay hidden for the rest of the visit.
function Permission.GizmoAllowed(selected)
    if Permission.ServiceReady() then return Permission.CanBuildHere() end
    local service = EditMode.ObjectService
    if selected ~= nil and type(service) == "table" and service.unavailable and type(service.Ensure) == "function" then
        local key = tostring(selected) .. "|" .. tostring(Context())
        if key ~= retriedFor then
            local ok, asked = pcall(service.Ensure, service, function() end)
            if ok and asked then retriedFor = key end
        end
    end
    return false
end

-- True when this character can build here now. Nil while the server is asked: done(allowed) then
-- runs with its answer, unless the phase or map changes first. False when the phase data refuses
-- and the server cannot be asked.
function Permission.Check(done)
    if Permission.CanBuildHere() then return true end
    local context = Context()
    if pending and pending.context == context then
        if done then pending.waiters[#pending.waiters + 1] = done end
        return nil
    end
    local request = { waiters = {} }
    if done then request.waiters[1] = done end
    pending = request
    if AskServer(request) and pending == request then return nil end
    if pending == request then pending = nil end
    return false
end
