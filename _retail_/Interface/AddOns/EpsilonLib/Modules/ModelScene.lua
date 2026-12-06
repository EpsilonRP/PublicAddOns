-- EpsilonLib.ModelScene: managed M2 and WMO actors for stock ModelScene frames.
-- Actors share the stock scene camera, directional light and render target.
-- M2 actors need only stock client APIs. WMO actors also need native support,
-- which not every client has: check IsAvailable() or GetCapabilities(). Without
-- it, a WMO request reports through the actor's error callback. Loading this file
-- creates no frame or timer and prints nothing.
local loadedBy = ...
local API, Actor = {}, {}
local active, ticker = {}, nil
local quarantined = {} -- Strong owners retained until UI teardown after a native lifetime fault.
-- Seconds a WMO may wait on screen: for native support, and for its files, which may still be
-- downloading.
local ANCHOR_FILE, API_TIMEOUT, LOAD_TIMEOUT = 130738, 4, 120
local unpack = unpack
local required = { "BindActor", "SetWMO", "ReleaseActor", "GetActorStatus", "SetActorVisible" }
local THREAD_FAILURE = "ModelScene rendered on a different thread; restart required"

API.version = 1

local function Finite(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function HasRequiredMethods()
    local native = _G.C_Epsilon
    if type(native) ~= "table" then return false end
    for _, name in ipairs(required) do
        if type(native["ModelScene_" .. name]) ~= "function" then return false end
    end
    return true
end

local function Call(name, ...)
    local native = _G.C_Epsilon
    local method = type(native) == "table" and native["ModelScene_" .. name]
    if type(method) ~= "function" then return nil, "Model previews are unavailable." end
    local ok, result, reason = pcall(method, ...)
    if not ok then return nil, tostring(result) end
    return result, reason
end

function API.GetCapabilities()
    local status, reason = Call("GetActorStatus", 0)
    if type(status) ~= "table" then return nil, reason end
    -- Older native builds have no explicit runtime flag. Their exact thread
    -- failure is the only global fault; a rejected handle 0 is not one.
    local runtimeFailed = status.runtimeFailed == true or (status.runtimeFailed == nil
        and status.failed == true and status.state == "failed" and status.error == THREAD_FAILURE)
    return { apiVersion = status.apiVersion, initialized = status.initialized == true,
        runtimeFailed = runtimeFailed, failed = runtimeFailed,
        state = runtimeFailed and "failed" or (status.initialized == true and "ready" or "unavailable"),
        error = runtimeFailed and status.error or nil,
        supportsInteriors = status.supportsInteriors == true,
        supportsGameObjectSpellKits = status.supportsGameObjectSpellKits == true,
        supportsPreviewLod = status.supportsPreviewLod == true, dryLiquidSkip = status.dryLiquidSkip == true,
        maxActors = status.maxActors,
        maxScenes = status.maxScenes, maxActorsPerScene = status.maxActorsPerScene }
end

-- Global and unsaved: WMO scenes whose loaded groups are all dry skip the
-- liquid target and its prepass (native default on). Returns accepted, reason.
function API.SetDryLiquidSkip(enabled)
    if type(enabled) ~= "boolean" then return false, "SetDryLiquidSkip requires a boolean." end
    local native = _G.C_Epsilon
    if type(native) ~= "table" or type(native.ModelScene_SetDryLiquidSkip) ~= "function" then
        return false, "The dry liquid skip is unavailable in this runtime."
    end
    local accepted, reason = Call("SetDryLiquidSkip", enabled)
    return accepted == true, reason
end

local function Availability()
    local capabilities = API.GetCapabilities()
    return HasRequiredMethods() and capabilities ~= nil and capabilities.initialized
        and not capabilities.runtimeFailed, capabilities
end

function API.IsAvailable()
    local available = Availability()
    return available
end

-- Centralize classification of the existing native diagnostics. Unknown native
-- failures remain terminal; only known readiness failures permit caller retry.
local errorKinds = {
    [THREAD_FAILURE] = "runtime",
    ["Model previews are unavailable."] = "unavailable",
    ["ModelScene support is unavailable in this runtime"] = "unavailable",
    ["ModelScene ownership is unavailable or the actor limit was reached"] = "capacity",
    ["file ID is not in the WMO root index"] = "asset",
    ["WMO root or instance readiness timed out"] = "timeout",
    ["native WMO instance was not created"] = "timeout",
    ["native WMO instance ownership is unavailable"] = "timeout",
    ["native WMO root is unavailable"] = "timeout",
    ["native WMO root has not loaded"] = "timeout",
    ["native WMO reference is unavailable"] = "timeout",
    ["native WMO instance is not load-ready"] = "timeout",
    ["native WMO render groups are unavailable"] = "timeout",
    ["native WMO instance is not in its private map list"] = "timeout",
    ["native minimal map did not publish support and update twice"] = "timeout",
}

local Wake, Fail, BeginModel, FinishRetirement

local function Notify(self, field, ...)
    local callback = self[field]
    if not callback then return true end
    local ok, reason = pcall(callback, self, ...)
    if not ok then
        if field == "onModelErrorCallback" then
            if geterrorhandler then geterrorhandler()(reason) end
        else
            Fail(self, "ModelScene callback failed: " .. tostring(reason), "callback")
        end
    end
    return ok
end

Fail = function(self, reason, errorKind)
    if self.phase == "failed" or self.phase == "retiring" or self.released then return end
    self.phase, self.error = "failed", reason or "ModelScene actor unavailable."
    self.errorKind = errorKind or errorKinds[self.error] or "native"
    self.ready, self.dirty = false, nil
    active[self] = nil
    Notify(self, "onModelErrorCallback", self.error)
    -- Failed loads release their private native reference even when a caller
    -- only displays the error. A callback may already have cleared/replaced it.
    if self.phase == "failed" then
        self.loaded = false
        if self.handle then
            self.failureRetiring, self.nextPoll = true, 0
            self.releaseRequested = Call("ReleaseActor", self.handle) == true
            Wake(self)
        else self.stock:ClearModel() end
    end
end

local function Dirty(self)
    if self.modelType == "wmo" and self.phase ~= "retiring" and self.phase ~= "failed"
        and not self.quarantined and self.fileID then
        self.dirty = true
        Wake(self)
    end
end

local function SubmitPose(self)
    local x, y, z = self.x, self.y, self.z
    local bounds = self.bounds
    if bounds then
        local cx = self.centerX and (bounds[1] + bounds[4]) * 0.5 or 0
        local cy = self.centerY and (bounds[2] + bounds[5]) * 0.5 or 0
        local cz = self.centerZ and (bounds[3] + bounds[6]) * 0.5 or 0
        local c, s = math.cos(self.yaw), math.sin(self.yaw)
        local cp, sp = math.cos(self.pitch), math.sin(self.pitch)
        local cr, sr = math.cos(self.roll), math.sin(self.roll)
        x = x - self.scale * (c * cp * cx + (c * sp * sr - s * cr) * cy + (c * sp * cr + s * sr) * cz)
        y = y - self.scale * (s * cp * cx + (s * sp * sr + c * cr) * cy + (s * sp * cr - c * sr) * cz)
        z = z - self.scale * (-sp * cx + cp * sr * cy + cp * cr * cz)
    end
    local ok, reason = Call("SetWMO", self.handle, self.fileID, x, y, z,
        self.yaw, self.pitch, self.roll, self.scale, self.forceInteriors, self.previewLod or 0)
    if ok ~= true then Fail(self, reason); return false end
    self.dirty = nil
    return true
end

local function Bounds(state)
    if not state.boundsValid then return nil end
    local values = { state.minX, state.minY, state.minZ, state.maxX, state.maxY, state.maxZ }
    for i = 1, 6 do if not Finite(values[i]) then return nil end end
    if values[4] < values[1] or values[5] < values[2] or values[6] < values[3] then return nil end
    if values[4] == values[1] and values[5] == values[2] and values[6] == values[3] then return nil end
    return values
end

local function TickActor(self, now)
    if self.phase == "retiring" or self.failureRetiring then
        if not self.handle then FinishRetirement(self); return end
        if now < self.nextPoll then return end
        self.nextPoll = now + 0.1
        if not self.releaseRequested then self.releaseRequested = Call("ReleaseActor", self.handle) == true end
        local state = self.releaseRequested and Call("GetActorStatus", self.handle)
        -- The native status call services retirement at the scene work fence,
        -- including hidden frames. Never reparent or resize a caller's scene.
        if type(state) == "table" and state.retirementBlocked then
            self.phase, self.quarantined, self.failureRetiring = "quarantined", true, nil
            self.error = state.error or "Previews stopped working. Restart the game."
            self.errorKind = "lifetime"
            active[self], quarantined[self] = nil, true
            Notify(self, "onModelErrorCallback", self.error)
        elseif type(state) == "table" and not state.bound and not state.pending then FinishRetirement(self) end
        return
    end
    if self.phase == "failed" or self.released then active[self] = nil; return end
    -- A hidden scene doesn't update, so nothing in it can load. Time off screen doesn't count
    -- as waiting, and the status is only read again once the scene shows.
    local hidden = not self.scene:IsVisible()
    if hidden then self.started = self.started + now - self.ticked end
    self.ticked = now
    local waited = now - self.started
    if not self.handle then
        if hidden or now < self.nextPoll then return end
        self.nextPoll = now + 0.1
        local available, capabilities = Availability()
        if capabilities and capabilities.runtimeFailed then
            Fail(self, capabilities.error or "Previews stopped working. Restart the game.", "runtime")
            return
        end
        if available and self.anchorReady then
            local handle, reason = Call("BindActor", self.stock)
            if type(handle) ~= "number" or handle <= 0 then Fail(self, reason); return end
            self.handle = handle
            local ok, error = Call("SetActorVisible", handle, self.shown)
            if ok ~= true then Fail(self, error); return end
            self.dirty, self.phase = true, "loading"
        elseif waited > API_TIMEOUT then
            Fail(self, "Model previews or their stock anchor are unavailable.", "unavailable")
            return
        else return end
    end
    if self.dirty and not SubmitPose(self) then return end
    if hidden or now < self.nextPoll then return end
    self.nextPoll = now + 0.1
    local state, reason = Call("GetActorStatus", self.handle)
    if type(state) ~= "table" then Fail(self, reason); return end
    if state.failed then
        -- The native side stops waiting after 30 s but keeps the WMO, so a download carries on.
        -- Asking again waits for the same load instead of starting it over.
        if errorKinds[state.error] == "timeout" and not state.runtimeFailed
            and not state.retirementBlocked and waited <= LOAD_TIMEOUT then
            SubmitPose(self)
            return
        end
        Fail(self, state.error, state.runtimeFailed and "runtime" or (state.retirementBlocked and "lifetime" or nil))
        return
    end
    if not self.loaded and waited > LOAD_TIMEOUT then Fail(self, "ModelScene WMO loading timed out.", "timeout"); return end
    if state.bound and state.fileID == self.fileID then
        if not self.loaded then
            local bounds = Bounds(state)
            if bounds then
                self.bounds, self.loaded, self.phase = bounds, true, "loaded"
                self.dirty = true -- Centering now has authored root bounds.
                local generation = self.generation
                if not Notify(self, "onModelLoadedCallback") or self.generation ~= generation
                    or self.phase == "retiring" then return end
                if self.dirty and not SubmitPose(self) then return end
                -- The loaded callback may move both actor and camera. Wait for
                -- native acknowledgment of that pose before reporting ready.
                return
            elseif state.ready then Fail(self, "WMO root has no usable preview bounds.", "asset"); return end
        end
        if self.loaded and state.ready and not state.pending and not self.dirty then
            self.phase = "ready"
            active[self] = nil
            if not self.ready then
                self.ready = true
                Notify(self, "onModelReadyCallback")
            end
        end
    end
    if not self.ready and waited > LOAD_TIMEOUT then Fail(self, "ModelScene WMO loading timed out.", "timeout") end
end

local function Tick()
    local now = GetTime()
    for actor in pairs(active) do TickActor(actor, now) end
    if not next(active) and ticker then ticker:Cancel(); ticker = nil end
end

Wake = function(self)
    active[self] = true
    -- Transforms coalesce once per UI tick; status polling is throttled to 10Hz.
    -- No ticker survives once all actors have settled or retired.
    if not ticker then ticker = C_Timer.NewTicker(1 / 60, Tick) end
end

local function SetStockScale(stock, scale)
    -- The stock template defers scale work after OnModelLoaded. Keep its
    -- requested value aligned so that OnUpdate cannot undo the managed pose.
    if type(stock.SetRequestedScale) == "function" then stock:SetRequestedScale(scale) end
    stock:SetScale(scale)
end

local function ApplyStockPose(self)
    local stock = self.stock
    stock:SetUseCenterForOrigin(self.centerX, self.centerY, self.centerZ)
    stock:SetPosition(self.x, self.y, self.z)
    stock:SetYaw(self.yaw); stock:SetPitch(self.pitch); stock:SetRoll(self.roll)
    SetStockScale(stock, self.scale)
    stock:SetAlpha(self.shown and self.alpha or 0)
end

BeginModel = function(self, request)
    active[self] = nil
    self.dirty = nil
    self.modelType, self.fileID, self.forceInteriors = request.modelType, request.fileID, request.forceInteriors
    self.previewLod = request.previewLod
    self.started, self.nextPoll = GetTime(), 0
    self.ticked = self.started
    self.error, self.errorKind, self.bounds = nil, nil, nil
    self.loaded, self.ready, self.anchorReady = false, false, false
    if self.modelType == "m2" then
        self.phase = "loading"
        ApplyStockPose(self)
        self.stock:SetModelByFileID(self.fileID)
    else
        self.phase = "anchor"
        self.stock:SetPosition(0, 0, 0)
        SetStockScale(self.stock, 0.000001)
        self.stock:SetAlpha(0.001)
        Wake(self)
        self.stock:SetModelByFileID(ANCHOR_FILE)
    end
end

FinishRetirement = function(self)
    active[self] = nil
    local failure = self.failureRetiring
    self.failureRetiring = nil
    if not failure then self.error, self.errorKind = nil, nil end
    self.handle, self.releaseRequested = nil, nil
    self.stock:ClearModel()
    self.phase, self.fileID, self.bounds = failure and "failed" or "empty", nil, nil
    self.loaded, self.ready, self.dirty, self.anchorReady = false, false, nil, false
    local request, callback = self.nextModel, self.clearCallback
    self.nextModel, self.clearCallback = nil, nil
    local generation = self.generation
    if callback then
        local ok, reason = pcall(callback, self)
        if not ok and geterrorhandler then geterrorhandler()(reason) end
    end
    if self.released then self.onModelErrorCallback = nil end
    if request and not self.released and self.generation == generation then BeginModel(self, request) end
end

local function Retire(self, callback)
    self.failureRetiring = nil
    self.loaded, self.ready = false, false
    self.clearCallback = callback or self.clearCallback
    if self.phase ~= "retiring" then
        self.phase, self.dirty, self.nextPoll = "retiring", nil, 0
        if self.handle then self.releaseRequested = Call("ReleaseActor", self.handle) == true end
    end
    if not self.handle then FinishRetirement(self) else Wake(self) end
end

function Actor:SetModelByFileID(fileID, options)
    if self.quarantined then return false, self.error end
    if self.released then return false, "ModelScene actor has been released." end
    if not Finite(fileID) or fileID < 1 or fileID > 4294967295 or fileID ~= math.floor(fileID) then
        return false, "FileDataID must be a positive 32-bit integer."
    end
    if options ~= nil and type(options) ~= "table" then return false, "Model options must be a table." end
    options = options or {}
    local modelType = options.modelType or "m2"
    if modelType ~= "m2" and modelType ~= "wmo" then return false, "modelType must be m2 or wmo." end
    if options.forceInteriors ~= nil and type(options.forceInteriors) ~= "boolean" then
        return false, "forceInteriors must be a boolean."
    end
    if modelType ~= "wmo" and options.forceInteriors then return false, "forceInteriors requires modelType wmo." end
    local previewLod = options.previewLod or 0
    if not Finite(previewLod) or previewLod < 0 or previewLod > 3 or previewLod ~= math.floor(previewLod) then
        return false, "previewLod must be an integer from 0 to 3."
    end
    if modelType ~= "wmo" and previewLod ~= 0 then return false, "previewLod requires modelType wmo." end
    if modelType == "wmo" and self.alpha ~= 1 then
        return false, "WMO actor alpha is unsupported; set actor alpha to 1 before loading a WMO."
    end
    if modelType == "wmo" and self.scale > 1000 then
        return false, "WMO scale cannot exceed 1000."
    end
    local request = { fileID = fileID, modelType = modelType, forceInteriors = options.forceInteriors == true,
        previewLod = previewLod }
    self.generation = self.generation + 1
    if self.phase == "retiring" or self.failureRetiring then
        self.failureRetiring, self.phase, self.nextModel = nil, "retiring", request
        return true
    end
    if self.handle and modelType == "wmo" then
        local sameFile = self.fileID == fileID
        self.fileID, self.forceInteriors, self.previewLod = fileID, request.forceInteriors, request.previewLod
        self.started, self.nextPoll, self.phase = GetTime(), 0, "loading"
        self.ticked = self.started
        self.loaded, self.ready, self.bounds, self.error = false, false, sameFile and self.bounds or nil, nil
        self.errorKind = nil
        self.dirty = true; Wake(self)
    elseif self.handle then
        self.nextModel = request; Retire(self)
    else
        BeginModel(self, request)
    end
    return true
end

function Actor:ClearModel(callback)
    if self.quarantined then return false, self.error end
    self.generation = self.generation + 1
    self.nextModel = nil
    if self.phase == "empty" and not self.handle then
        if callback then
            local ok, reason = pcall(callback, self)
            if not ok and geterrorhandler then geterrorhandler()(reason) end
        end
        -- An empty actor has nothing to retire, so FinishRetirement never runs; a released one
        -- drops its error callback here instead, or the stock actor's callback keeps it alive.
        if self.released then self.onModelErrorCallback = nil end
        return
    end
    Retire(self, callback)
end

function Actor:Release(callback)
    if self.quarantined then return false, self.error end
    if self.released then return false end
    self.released = true
    self.onModelLoadedCallback, self.onModelReadyCallback = nil, nil
    self:ClearModel(callback)
    return true
end

-- Keep gameobject attachment fallback scoped to this ready M2 copy. Stock
-- positive-kit playback has different attachment rules and is not a fallback.
function Actor:SetGameObjectSpellVisualKit(kitID)
    if self.quarantined then return false, self.error or "ModelScene actor retirement is blocked." end
    if self.released then return false, "ModelScene actor has been released." end
    if self.modelType ~= "m2" then return false, "Gameobject spell previews require an M2 actor." end
    if self.phase ~= "ready" or not self.fileID or not self.loaded or not self.ready or self.failureRetiring then
        return false, "The preview model is not ready."
    end
    if not Finite(kitID) or kitID < 1 or kitID > 4294967295 or kitID ~= math.floor(kitID) then
        return false, "SpellVisualKitID must be a positive 32-bit integer."
    end
    local native = _G.C_Epsilon
    if type(native) ~= "table" or type(native.ModelScene_SetGameObjectSpellVisualKit) ~= "function" then
        return false, "Gameobject spell previews are unavailable in this runtime."
    end
    local generation = self.generation
    local accepted, reason = Call("SetGameObjectSpellVisualKit", self.stock, kitID)
    if accepted ~= true then
        return false, type(reason) == "string" and reason or "The gameobject spell preview was rejected."
    end
    if self.generation ~= generation or self.phase ~= "ready" or not self.ready
        or self.released or self.quarantined then
        return false, "The preview model changed during spell playback."
    end
    return true
end

function Actor:GetModelScene() return self.scene end
function Actor:GetModelType() return self.modelType end
function Actor:GetModelFileID() return self.fileID end
function Actor:GetNativeActor() return self.modelType == "m2" and self.stock or nil end
function Actor:IsLoaded() return self.loaded end
function Actor:IsReady() return self.ready end
function Actor:GetStatus()
    return { modelType = self.modelType, fileID = self.fileID, state = self.phase,
        loaded = self.loaded, ready = self.ready, failed = self.phase == "failed" or self.quarantined == true,
        error = self.error, errorKind = self.errorKind, released = self.released, forceInteriors = self.forceInteriors,
        previewLod = self.previewLod or 0,
        retirementBlocked = self.quarantined == true }
end
function Actor:GetActiveBoundingBox()
    if self.modelType == "wmo" then
        if self.bounds then return unpack(self.bounds) end
        return nil
    end
    return self.stock:GetActiveBoundingBox()
end
function Actor:SetOnModelLoadedCallback(callback) self.onModelLoadedCallback = callback end
function Actor:GetOnModelLoadedCallback() return self.onModelLoadedCallback end
function Actor:SetOnModelReadyCallback(callback) self.onModelReadyCallback = callback end
function Actor:SetOnModelErrorCallback(callback) self.onModelErrorCallback = callback end

function Actor:SetPosition(x, y, z)
    assert(Finite(x) and Finite(y) and Finite(z), "Position must be finite.")
    if self.x == x and self.y == y and self.z == z then return end
    self.x, self.y, self.z = x, y, z
    if self.modelType == "m2" and self.phase ~= "retiring" then self.stock:SetPosition(x, y, z) else Dirty(self) end
end
function Actor:GetPosition() return self.x, self.y, self.z end
local function Angle(self, key, method, value)
    assert(Finite(value), "Angle must be finite radians.")
    if self[key] == value then return end
    self[key] = value
    if self.modelType == "m2" and self.phase ~= "retiring" then self.stock[method](self.stock, value) else Dirty(self) end
end
function Actor:SetYaw(value) Angle(self, "yaw", "SetYaw", value) end
function Actor:SetPitch(value) Angle(self, "pitch", "SetPitch", value) end
function Actor:SetRoll(value) Angle(self, "roll", "SetRoll", value) end
function Actor:GetYaw() return self.yaw end
function Actor:GetPitch() return self.pitch end
function Actor:GetRoll() return self.roll end
function Actor:SetScale(value)
    assert(Finite(value) and value > 0, "Scale must be positive and finite.")
    assert(self.modelType ~= "wmo" or value <= 1000, "WMO scale cannot exceed 1000.")
    if self.scale == value then return end
    self.scale = value
    if self.modelType == "m2" and self.phase ~= "retiring" then SetStockScale(self.stock, value) else Dirty(self) end
end
function Actor:GetScale() return self.scale end
function Actor:SetUseCenterForOrigin(x, y, z)
    if self.centerX == (x == true) and self.centerY == (y == true) and self.centerZ == (z == true) then return end
    self.centerX, self.centerY, self.centerZ = x == true, y == true, z == true
    if self.modelType == "m2" and self.phase ~= "retiring" then
        self.stock:SetUseCenterForOrigin(self.centerX, self.centerY, self.centerZ)
    else Dirty(self) end
end
function Actor:SetForceInteriors(value)
    assert(type(value) == "boolean", "forceInteriors must be a boolean.")
    if self.modelType ~= "wmo" then return false, "forceInteriors requires a WMO actor." end
    if self.forceInteriors ~= value then self.forceInteriors = value; Dirty(self) end
    return true
end
-- WMO only: draw each group at this authored LOD band (0 to 3) when it is
-- loaded, else at the client's choice. 0 restores the client's choice. Takes
-- effect without reloading the model.
function Actor:SetPreviewLod(value)
    assert(Finite(value) and value >= 0 and value <= 3 and value == math.floor(value),
        "previewLod must be an integer from 0 to 3.")
    if self.modelType ~= "wmo" then return false, "previewLod requires a WMO actor." end
    if (self.previewLod or 0) ~= value then self.previewLod = value; Dirty(self) end
    return true
end
function Actor:SetShown(value)
    self.shown = value and true or false
    if self.modelType == "m2" and self.phase ~= "retiring" then self.stock:SetAlpha(self.shown and self.alpha or 0)
    elseif self.handle and self.phase ~= "retiring" and not self.quarantined then
        local ok, reason = Call("SetActorVisible", self.handle, self.shown)
        if ok ~= true then Fail(self, reason) end
    end
end
function Actor:Show() self:SetShown(true) end
function Actor:Hide() self:SetShown(false) end
function Actor:IsShown() return self.shown end
function Actor:SetAlpha(value)
    assert(Finite(value) and value >= 0 and value <= 1, "Alpha must be between zero and one.")
    if self.modelType == "wmo" and value ~= 1 then return false, "WMO actor alpha is unsupported; use scene:SetAlpha or actor:Hide()." end
    self.alpha = value
    if self.modelType == "m2" and self.phase ~= "retiring" then self.stock:SetAlpha(self.shown and value or 0) end
    return true
end
function Actor:GetAlpha() return self.alpha end

function API.CreateActor(scene, name, template)
    assert(scene and type(scene.CreateActor) == "function", "CreateActor requires a stock ModelScene frame.")
    local stock = scene:CreateActor(name, template or "ModelSceneActorTemplate")
    if type(stock.SetNormalizedScaleAggressiveness) == "function" then stock:SetNormalizedScaleAggressiveness(0) end
    local self = setmetatable({ scene = scene, stock = stock, phase = "empty", modelType = "m2",
        x = 0, y = 0, z = 0, yaw = 0, pitch = 0, roll = 0, scale = 1, alpha = 1,
        shown = true, generation = 0, loaded = false, ready = false, released = false,
        centerX = false, centerY = false, centerZ = false }, { __index = Actor })
    stock.onModelLoadedCallback = function()
        if self.phase == "retiring" or self.released then return end
        if self.modelType == "wmo" then self.anchorReady = true; Wake(self); return end
        local generation = self.generation
        self.loaded, self.ready, self.phase = true, true, "ready"
        if Notify(self, "onModelLoadedCallback") and self.generation == generation then Notify(self, "onModelReadyCallback") end
    end
    return self
end

-- EpsilonLib publishes first. A copy bundled with a matching native build loads
-- after it and replaces it before any actor exists, so that pairing always wins.
if type(_G.EpsilonLib) == "table" then _G.EpsilonLib.ModelScene = API end
-- A bundled copy also keeps the global name its existing consumers read.
if loadedBy ~= "EpsilonLib" then _G.EpsilonModelScene = API end
