local ADDON, Catalogue = ...
local WmoScene = {}
local jobs = {}

local function Finite(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

function WmoScene.GetCameraScale(scene)
    if not scene or type(scene.GetScale) ~= "function" or type(scene.GetEffectiveScale) ~= "function"
        or type(GetScreenWidth) ~= "function" or type(GetScreenHeight) ~= "function" then
        error("WMO preview frame scale is unavailable.")
    end
    local width, height = GetScreenWidth(), GetScreenHeight()
    local scale, effectiveScale = scene:GetScale(), scene:GetEffectiveScale()
    if not (Finite(width) and width > 0 and Finite(height) and height > 0
        and Finite(scale) and scale > 0 and Finite(effectiveScale) and effectiveScale > 0) then
        error("Invalid WMO preview frame scale.")
    end
    -- Exact 45745 recurring renderer: native camera position uses this factor,
    -- while managed WMO vertices and clipping distances stay in raw scene units.
    local aspect = width / height
    local factor = effectiveScale * scale * (5 / 3) / math.sqrt(1 + aspect * aspect)
    if not (Finite(aspect) and Finite(factor) and factor > 0) then
        error("Invalid WMO preview camera scale.")
    end
    return math.max(factor, 0.01)
end

-- Rotated eight-corner perspective fit
-- and canonical three-quarter direction into the ordinary scene. The original
-- 97% fill was for a larger capture aperture; an 80-pixel tile needs room for
-- raster edges and geometry extending slightly past the authored root bounds.
local MAX_FILL, EDGE_PAD, VIEW_PITCH, VIEW_YAW = 0.970, 6, 0.28, -2.262133121
local WATER_PITCH, WATER_EDGE_PAD = math.rad(88), 3
function WmoScene.FrameActor(actor, profile)
    -- Cell resolves the category. A Watertiles assignment changes only this
    -- preview camera, leaving the actor horizontal and world placement alone.
    local pitch, yaw, edgePad = VIEW_PITCH, VIEW_YAW, EDGE_PAD
    if profile == "water" then pitch, yaw, edgePad = WATER_PITCH, 0, WATER_EDGE_PAD end
    local scene = actor.egScene
    local camera = scene and scene.egCamera
    if not camera then error("WMO preview camera is unavailable.") end
    local cameraScale = 1
    if type(actor.GetModelType) == "function" and actor:GetModelType() == "wmo" then
        cameraScale = WmoScene.GetCameraScale(scene)
    end
    local x1, y1, z1, x2, y2, z2 = actor:GetActiveBoundingBox()
    if not (Finite(x1) and Finite(y1) and Finite(z1) and Finite(x2) and Finite(y2) and Finite(z2))
        or x2 < x1 or y2 < y1 or z2 < z1 then error("Invalid WMO preview bounds.") end
    local hx, hy, hz = (x2 - x1) / 2, (y2 - y1) / 2, (z2 - z1) / 2
    local radius = math.sqrt(hx * hx + hy * hy + hz * hz)
    local width, height = scene:GetWidth(), scene:GetHeight()
    local fov = scene:GetCameraFieldOfView()
    if not Finite(radius) or radius <= 0 or not Finite(fov) or fov <= 0.01 or fov >= math.pi
        or not Finite(width) or width <= 2 * edgePad
        or not Finite(height) or height <= 2 * edgePad then
        error("Invalid WMO preview projection.")
    end
    -- ModelScene's native projection (29B1A70 -> 64A860) derives the vertical
    -- angle from its diagonal FOV and width/height. The old world-camera 0.6
    -- multiplier is not the ModelScene projection contract.
    local aspect = width / height
    local tanY = math.tan(fov / (2 * math.sqrt(1 + aspect * aspect)))
    local tanX = tanY * aspect
    -- Water uses the larger cell aperture with a smaller gutter. Retain
    -- the complete authored Z volume so category reassignment stays bounded.
    local fillX = math.min(MAX_FILL, 1 - 2 * edgePad / width)
    local fillY = math.min(MAX_FILL, 1 - 2 * edgePad / height)
    local c, s = math.cos(yaw), math.sin(yaw)
    local cp, sp = math.cos(pitch), math.sin(pitch)
    local nearClip = math.max(0.001, radius * 0.01)
    local distance = nearClip
    for ix = -1, 1, 2 do
        for iy = -1, 1, 2 do
            for iz = -1, 1, 2 do
                local x, y, z = ix * hx, iy * hy, iz * hz
                local rx, ry = c * x - s * y, s * x + c * y
                -- OrbitCamera yaw=0: forward=(cp,0,-sp),
                -- right=(0,-1,0), up=(sp,0,cp), from the 9.2.7 camera mixin.
                local horizontal, vertical, depth = -ry, sp * rx + cp * z, cp * rx - sp * z
                distance = math.max(distance, math.abs(horizontal) / (fillX * tanX) - depth,
                    math.abs(vertical) / (fillY * tanY) - depth, nearClip - depth)
            end
        end
    end
    if not Finite(distance) then error("Nonfinite WMO preview distance.") end
    distance = distance * 1.000001 -- Small float-rounding headroom at the tightest corner.
    scene:SetCameraNearClip(nearClip)
    local farClip = math.max(10, distance + radius * 2)
    scene:SetCameraFarClip(farClip)
    camera:SetTarget(0, 0, 0)
    camera:SetPitch(pitch)
    camera:SetYaw(0)
    camera:SetRoll(0)
    -- M2 actors already share the native camera factor. Only managed WMOs
    -- need their raw fit converted back to a requested camera distance.
    local requestedDistance = distance / cameraScale
    camera:SetMinZoomDistance(requestedDistance * 0.5)
    camera:SetMaxZoomDistance(requestedDistance * 2)
    camera:SetZoomDistance(requestedDistance)
    if camera.SnapAllInterpolatedValues then camera:SnapAllInterpolatedValues() end
    actor:SetPitch(0)
    actor:SetRoll(0)
    actor:SetYaw(yaw)
    actor:SetPosition(0, 0, 0)
    return distance, farClip
end

-- Framing is catalogue policy. The reusable SDK owns model loading, shared
-- native scene resources, actor transforms and asynchronous retirement.
-- Managed actors come from EpsilonLib.ModelScene.
local function ModelScene() return _G.EpsilonLib and _G.EpsilonLib.ModelScene end

function WmoScene.IsAvailable()
    local sdk = ModelScene()
    return type(sdk) == "table" and sdk.IsAvailable()
end
function WmoScene.Owns(scene) return jobs[scene] ~= nil end

-- Lighter tiles. Both default on; set the global to false (or 0) to compare.
-- The catalogue reads them whenever a WMO tile starts loading (scroll or page)
-- and then updates every live tile, so no reload is needed.
-- EPSILON_EDIT_MODE_CATALOGUE_PREVIEW_LOD: tiles draw each group at authored
--   LOD band 1 when the WMO has one, else at LOD0. Catalogue tiles only.
-- EPSILON_EDIT_MODE_PREVIEW_DRY_LIQUID_SKIP: WMO previews without water skip
--   the liquid render pass (native, all ModelScene WMOs).
local TILE_PREVIEW_LOD = 1
local appliedLod, appliedDrySkip
local function Enabled(value) return value ~= false and value ~= 0 end
function WmoScene.PreviewLod()
    return Enabled(_G.EPSILON_EDIT_MODE_CATALOGUE_PREVIEW_LOD) and TILE_PREVIEW_LOD or 0
end
function WmoScene.SyncTuning()
    local lod = WmoScene.PreviewLod()
    if lod ~= appliedLod then
        appliedLod = lod
        for scene, job in pairs(jobs) do
            local actor = scene.egActor
            if job.phase ~= "retiring" and actor and type(actor.SetPreviewLod) == "function"
                and actor:GetModelType() == "wmo" then actor:SetPreviewLod(lod) end
        end
    end
    local drySkip = Enabled(_G.EPSILON_EDIT_MODE_PREVIEW_DRY_LIQUID_SKIP)
    local sdk = ModelScene()
    if drySkip ~= appliedDrySkip and type(sdk) == "table" and type(sdk.SetDryLiquidSkip) == "function"
        and sdk.SetDryLiquidSkip(drySkip) then appliedDrySkip = drySkip end
    return lod
end
function WmoScene.IsLoading(scene)
    local job = jobs[scene]
    return job and job.phase ~= "ready"
end

local function DropProof(job)
    local waiter = job.proof
    job.proof = nil
    local families = Catalogue.Cat.AssetFamily
    if waiter and type(families) == "table" and type(families.Drop) == "function" then families.Drop(waiter) end
end

-- kind: ModelScene's errorKind ("timeout", "asset", "runtime"...), "lifetime" when the native actor
-- can't be retired, "sdk" without EpsilonLib's ModelScene, "busy" for a scene still in use.
local function Fail(job, reason, retryable, kind)
    if job.phase == "retiring" or job.phase == "failed" then return end
    job.phase = "failed"
    DropProof(job)
    local callback = job.failed
    job.failed, job.ready, job.frame = nil, nil, nil
    if callback then callback(reason or "Preview unavailable.", retryable == true, kind) end
end

-- The runtime admits a WMO root by the object list's file name, so a root the object list gives a
-- friendly name ("Tower") or a group file's name (11xt_rockbridge_003.wmo) is refused although it
-- places fine. AssetFamily has the runtime read the file, and a file whose bytes are a WMO root is
-- admitted from then on. Load it once more on that answer; any other answer, or none, fails with
-- the refusal. One proof per job.
local ROOT_INDEX_REFUSAL = "file ID is not in the WMO root index"
local function Families(fileID, reason)
    if reason ~= ROOT_INDEX_REFUSAL then return nil end
    local families = Catalogue.Cat.AssetFamily
    if type(families) ~= "table" or type(families.Resolve) ~= "function"
        or type(families.Get) ~= "function" or families.Get(fileID) ~= nil then return nil end
    return families
end

-- The same proof for other WMO previews (compact slots, nearby objects). retry runs when the file
-- is a WMO root, fail on any other answer or none, each on a later frame. Returns a handle for
-- AssetFamily.Drop, or nil when reason is another refusal or nothing can read the file.
function WmoScene.ProveRefusedRoot(fileID, reason, retry, fail)
    local families = Families(fileID, reason)
    if not families then return nil end
    return families.Resolve(fileID, function(family)
        if family == 1 then retry() else fail() end
    end)
end

local function ProveRoot(job, actor, reason)
    if job.proved then return false end
    local families = Families(job.fileID, reason)
    if not families then return false end
    job.proved, job.phase = true, "proving"
    local waiter = families.Resolve(job.fileID, function(family)
        if jobs[job.scene] ~= job or job.phase ~= "proving" then return end
        job.proof = nil
        if family ~= 1 then return Fail(job, reason, false, "asset") end
        job.phase = "loading"
        local accepted, refused = actor:SetModelByFileID(job.fileID,
            { modelType = "wmo", previewLod = appliedLod or 0 })
        if not accepted then Fail(job, refused, false, "asset") end
    end)
    if not waiter then return false end
    if job.phase == "proving" then job.proof = waiter end
    return true
end

-- Cell's ordinary loaded callback enters here for both model kinds. At this
-- point the SDK has native root bounds, even if camera fitting is still needed
-- before the renderer can finish preparing the preview.
function WmoScene.AnchorLoaded(scene)
    local job = jobs[scene]
    if not job or job.phase ~= "loading" then return end
    local ok, reason = pcall(job.frame, scene.egActor)
    if not ok then Fail(job, reason) else job.phase = "framing" end
end

function WmoScene.Start(scene, fileID, frameActor, ready, failed)
    if jobs[scene] then return false, "Scene is still owned by another WMO.", false, "busy" end
    local actor = scene.egActor
    if not actor or type(actor.SetOnModelReadyCallback) ~= "function" then
        return false, "Previews aren't available. Make sure EpsilonLib is enabled.", true, "sdk"
    end
    local previewLod = WmoScene.SyncTuning()
    local job = { scene = scene, fileID = fileID, frame = frameActor, ready = ready, failed = failed,
        phase = "loading" }
    jobs[scene] = job
    actor.egWmo = true
    scene:SetAlpha(0.001)
    actor:SetOnModelReadyCallback(function()
        if jobs[scene] ~= job or job.phase ~= "framing" then return end
        -- Low scene alpha still leaves the native WMO eligible for draws. Keep it
        -- hidden until its loaded callback has fitted the camera and its pose
        -- has been acknowledged. The tiny stock anchor keeps loading active.
        actor:SetShown(true)
        if jobs[scene] ~= job or job.phase ~= "framing" then return end
        job.phase = "ready"
        local callback = job.ready
        -- Native lifetime/render errors can still arrive after the first ready
        -- notification. Keep their handler until the scene is released.
        job.ready, job.frame = nil, nil
        if callback then callback() end
    end)
    actor:SetOnModelErrorCallback(function(owner, reason)
        local status = owner:GetStatus()
        if status.retirementBlocked then
            -- A tile owns its entire scene. Quarantine can hide this frame but
            -- must never clear its anchor or return it to the reusable pool.
            scene:Hide()
        end
        local kind = status.errorKind
        if kind == "asset" and not status.retirementBlocked and job.phase == "loading"
            and ProveRoot(job, owner, reason) then return end
        Fail(job, reason, not status.retirementBlocked and
            (kind == "unavailable" or kind == "timeout" or kind == "capacity"),
            status.retirementBlocked and "lifetime" or kind)
    end)
    actor:SetShown(false)
    actor:SetUseCenterForOrigin(true, true, true)
    actor:SetPosition(0, 0, 0)
    actor:SetScale(1)
    actor:SetAlpha(1)
    local accepted, reason = actor:SetModelByFileID(fileID, { modelType = "wmo", previewLod = previewLod })
    if not accepted then Fail(job, reason, false, "asset") end
    return accepted, reason
end

local function ClearScene(scene, retired)
    scene.egActor:ClearModel(function(actor)
        jobs[scene] = nil
        actor.egWmo = nil
        -- ClearModel preserves managed visibility. Restore it only after the
        -- native owner has retired so pooled M2 and WMO loads start normally.
        actor:SetShown(true)
        actor:SetOnModelReadyCallback(nil)
        actor:SetOnModelErrorCallback(nil)
        if retired then retired() end
    end)
end

-- A page change or closing the Catalogue releases every loaded WMO preview at once, often
-- in the frame the next page starts loading. Loaded previews are therefore hidden at once
-- and cleared RELEASES_PER_FRAME at a time. One still loading is cleared at once, which
-- stops its stream.
local RELEASES_PER_FRAME = 2
local releaseQueue, releaser, draining = {}, nil, false
local function DrainReleases()
    for _ = 1, RELEASES_PER_FRAME do
        local entry = table.remove(releaseQueue, 1)
        if not entry then break end
        ClearScene(entry.scene, entry.retired)
    end
    if #releaseQueue == 0 then
        draining = false
        releaser:SetScript("OnUpdate", nil)
    end
end

function WmoScene.Release(scene, retired)
    local job = jobs[scene]
    if not job then return false end
    if job.phase == "retiring" then return true end
    local loaded = job.phase == "ready"
    job.phase = "retiring"
    DropProof(job)
    job.ready, job.failed, job.frame = nil, nil, nil
    -- This catalogue scene belongs to one tile. Hide it immediately so a
    -- recycled cell cannot show its previous asset while native work drains.
    scene:Hide()
    if not loaded then
        ClearScene(scene, retired)
        return true
    end
    releaseQueue[#releaseQueue + 1] = { scene = scene, retired = retired }
    if not draining then
        draining = true
        releaser = releaser or CreateFrame("Frame")
        releaser:SetScript("OnUpdate", DrainReleases)
    end
    return true
end

Catalogue.Cat = Catalogue.Cat or {}
Catalogue.Cat.WmoScene = WmoScene
