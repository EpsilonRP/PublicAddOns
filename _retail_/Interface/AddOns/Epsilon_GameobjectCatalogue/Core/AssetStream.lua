local ADDON, EditMode = ...

-- Reusable pacing and presentation for FileDataID-backed UI textures.
--
-- SetTexture(FileDataID) enters the client's native asynchronous texture path,
-- while Texture:IsObjectLoaded() is the 9.2.7 FrameXML readiness contract.  The
-- queue deliberately admits only one new texture per frame and per short
-- wall-clock interval, with a small in-flight ceiling, so a virtualized grid
-- cannot turn one scroll event into a burst of cold asset work.
local AssetStream = {}
EditMode.AssetStream = AssetStream

AssetStream.State = {
    Empty = "empty",
    Queued = "queued",
    Loading = "loading",
    Ready = "ready",
    Failed = "failed",
}

local MAX_JOBS = 128
local MAX_LOADING = 4
local ASSIGNMENTS_PER_FRAME = 1
local ADMISSION_INTERVAL = 0.05
local LOAD_TIMEOUT = 120
local POLL_INTERVAL = 0.05

-- These weak keys do not release anything on their own. Each job refers to its texture and
-- owner, and Lua 5.1 has no ephemeron tables, so an abandoned job keeps both alive and its
-- slot taken. Callers must call ReleaseOwner or ReleaseTexture when they are done; do not
-- make the jobs weak instead, which could collect pending work.
local jobsByTexture = setmetatable({}, { __mode = "k" })
local jobsByOwner = setmetatable({}, { __mode = "k" })
local sequence = 0
local pollElapsed = 0
local nextAdmissionAt = 0
-- The OnUpdate driver runs only while a job exists (see Pump and BindFileTexture).
local driver

local function Now()
    return GetTime and GetTime() or 0
end

local function ValidFileDataID(value)
    value = tonumber(value)
    if not value or value ~= math.floor(value) or value <= 0 or
        value > 4294967295 then
        return nil
    end
    return value
end

local function SafeSetTexture(texture, value, hWrapMode, vWrapMode)
    if not texture or type(texture.SetTexture) ~= "function" then return false end
    local ok
    if value ~= nil and (hWrapMode or vWrapMode) then
        ok = pcall(texture.SetTexture, texture, value,
            hWrapMode or "CLAMP", vWrapMode or "CLAMP")
    else
        ok = pcall(texture.SetTexture, texture, value)
    end
    return ok
end

local function ValidWrapMode(value)
    if value == nil then return nil end
    value = tostring(value):upper()
    if value == "CLAMP" or value == "REPEAT" then return value end
    return nil
end

local function IsTextureLoaded(texture)
    if not texture or type(texture.IsObjectLoaded) ~= "function" then
        -- Exact 9.2.7 provides this contract. Missing readiness must fail
        -- closed so an unverified asset can never become applicable.
        return nil
    end
    local ok, loaded = pcall(texture.IsObjectLoaded, texture)
    if not ok then return nil end
    return loaded and true or false
end

local function SetIndicatorState(indicator, state)
    if indicator and type(indicator.SetStreamState) == "function" then
        indicator:SetStreamState(state)
    end
end

function AssetStream.CreateIndicator(parent, size, showLabel)
    if not parent or type(CreateFrame) ~= "function" then return nil end
    size = math.max(18, tonumber(size) or 38)

    local overlay = CreateFrame("Frame", nil, parent)
    overlay:SetAllPoints(parent)
    if overlay.SetFrameLevel and parent.GetFrameLevel then
        overlay:SetFrameLevel(parent:GetFrameLevel() + 5)
    end

    local shade = overlay:CreateTexture(nil, "BACKGROUND")
    shade:SetAllPoints()
    shade:SetColorTexture(0.015, 0.025, 0.045, 0.72)

    local spinner = CreateFrame("Frame", nil, overlay, "LoadingSpinnerTemplate")
    spinner:SetSize(size, size)
    spinner:SetPoint("CENTER", 0, showLabel == false and 0 or 5)
    if spinner.BackgroundFrame and spinner.BackgroundFrame.Background then
        spinner.BackgroundFrame.Background:SetVertexColor(0.30, 0.92, 0.88)
    end
    if spinner.AnimFrame and spinner.AnimFrame.Circle then
        spinner.AnimFrame.Circle:SetVertexColor(0.30, 0.92, 0.88)
    end

    local label
    if showLabel ~= false then
        label = overlay:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("TOP", spinner, "BOTTOM", 0, 3)
        label:SetTextColor(0.70, 0.88, 0.94)
    end

    local failure = overlay:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    failure:SetPoint("CENTER", 0, showLabel == false and 0 or 4)
    failure:SetText("!")
    failure:SetTextColor(1, 0.42, 0.28)
    failure:Hide()

    overlay.spinner, overlay.label, overlay.failure = spinner, label, failure
    overlay.shade = shade
    -- Other native asset pipelines can reuse the visual without joining this
    -- texture queue. Their observed stage may differ from texture downloading.
    function overlay:SetStreamState(state, statusLabel)
        if state == AssetStream.State.Empty or state == AssetStream.State.Ready then
            self:Hide()
            return
        end
        self:Show()
        local failed = state == AssetStream.State.Failed
        self.spinner:SetShown(not failed)
        self.failure:SetShown(failed)
        if self.label then
            self.label:SetText(statusLabel or (failed and "Unavailable" or
                state == AssetStream.State.Queued and "Queued" or "Downloading"))
        end
    end
    overlay:SetStreamState(AssetStream.State.Empty)
    return overlay
end

local function RemoveFromOwner(job)
    local owned = job and jobsByOwner[job.owner]
    if not owned then return end
    owned[job.texture] = nil
    if not next(owned) then jobsByOwner[job.owner] = nil end
end

local function RemoveJob(job, clearTexture)
    if not job or jobsByTexture[job.texture] ~= job then return end
    jobsByTexture[job.texture] = nil
    RemoveFromOwner(job)
    if clearTexture then SafeSetTexture(job.texture, nil) end
    SetIndicatorState(job.indicator, AssetStream.State.Empty)
end

local function Notify(job, state)
    if not job or jobsByTexture[job.texture] ~= job then return end
    job.state = state
    SetIndicatorState(job.indicator, state)
    if job.callback then
        pcall(job.callback, state, job.fileDataID, job.texture)
    end
end

local function JobCount()
    local count = 0
    for _ in pairs(jobsByTexture) do count = count + 1 end
    return count
end

local function EvictionRank(state)
    if state == AssetStream.State.Failed then return 0 end
    if state == AssetStream.State.Queued then return 1 end
    return nil
end

local function MakeRoom(priority)
    if JobCount() < MAX_JOBS then return true end
    local victim
    for _, job in pairs(jobsByTexture) do
        local rank = EvictionRank(job.state)
        if rank and
            (not victim or rank < EvictionRank(victim.state) or
                (rank == EvictionRank(victim.state) and
                    (job.priority < victim.priority or
                        job.priority == victim.priority and
                        job.sequence < victim.sequence))) then
            victim = job
        end
    end
    if not victim or (victim.state ~= AssetStream.State.Failed and
            victim.priority > priority) then return false end
    RemoveJob(victim, true)
    return true
end

local function AddToOwner(job)
    local owned = jobsByOwner[job.owner]
    if not owned then owned = {}; jobsByOwner[job.owner] = owned end
    owned[job.texture] = true
end

function AssetStream.BindFileTexture(texture, fileDataID, indicator, options)
    options = options or {}
    fileDataID = ValidFileDataID(fileDataID)
    if not texture or not fileDataID then
        AssetStream.ReleaseTexture(texture)
        SetIndicatorState(indicator, AssetStream.State.Empty)
        return AssetStream.State.Empty
    end

    local owner = options.owner or texture
    local priority = math.max(0, math.min(3, tonumber(options.priority) or 1))
    local hWrapMode = ValidWrapMode(options.hWrapMode)
    local vWrapMode = ValidWrapMode(options.vWrapMode)
    local current = jobsByTexture[texture]
    if current and current.fileDataID == fileDataID and
        current.hWrapMode == hWrapMode and current.vWrapMode == vWrapMode then
        local ownerChanged = current.owner ~= owner
        if ownerChanged then
            RemoveFromOwner(current)
            current.owner = owner
            AddToOwner(current)
        end
        if indicator and current.indicator ~= indicator then
            SetIndicatorState(current.indicator, AssetStream.State.Empty)
            current.indicator = indicator
        elseif ownerChanged and not indicator and current.indicator then
            SetIndicatorState(current.indicator, AssetStream.State.Empty)
            current.indicator = nil
        end
        current.priority = priority
        if ownerChanged then
            current.callback = options.onState
        elseif options.onState then
            current.callback = options.onState
        end
        SetIndicatorState(current.indicator, current.state)
        return current.state
    end

    if current then RemoveJob(current, false) end
    SafeSetTexture(texture, nil)
    if not MakeRoom(priority) then
        SetIndicatorState(indicator, AssetStream.State.Failed)
        if options.onState then
            pcall(options.onState, AssetStream.State.Failed, fileDataID, texture)
        end
        return AssetStream.State.Failed
    end

    sequence = sequence + 1
    local job = {
        texture = texture,
        fileDataID = fileDataID,
        indicator = indicator,
        owner = owner,
        priority = priority,
        sequence = sequence,
        state = AssetStream.State.Queued,
        callback = options.onState,
        hWrapMode = hWrapMode,
        vWrapMode = vWrapMode,
    }
    jobsByTexture[texture] = job
    AddToOwner(job)
    if driver then driver:Show() end
    Notify(job, AssetStream.State.Queued)
    return job.state
end

function AssetStream.ReleaseTexture(texture)
    if not texture then return end
    local job = jobsByTexture[texture]
    if job then
        RemoveJob(job, true)
    elseif type(texture.SetTexture) == "function" then
        SafeSetTexture(texture, nil)
    end
end

function AssetStream.ReleaseOwner(owner)
    local owned = owner and jobsByOwner[owner]
    if not owned then return end
    local textures = {}
    for texture in pairs(owned) do textures[#textures + 1] = texture end
    for _, texture in ipairs(textures) do AssetStream.ReleaseTexture(texture) end
end

function AssetStream.GetState(texture)
    local job = texture and jobsByTexture[texture]
    return job and job.state or AssetStream.State.Empty
end

function AssetStream.Pump(elapsed)
    -- No queued, loading or retained texture: park the driver until the next bind.
    if not next(jobsByTexture) then
        if driver then driver:Hide() end
        return
    end
    pollElapsed = pollElapsed + (tonumber(elapsed) or 0)
    local now = Now()
    if pollElapsed >= POLL_INTERVAL then
        pollElapsed = 0
        for _, job in pairs(jobsByTexture) do
            if job.state == AssetStream.State.Loading then
                local loaded = IsTextureLoaded(job.texture)
                if loaded == nil then
                    SafeSetTexture(job.texture, nil)
                    Notify(job, AssetStream.State.Failed)
                elseif loaded then
                    Notify(job, AssetStream.State.Ready)
                elseif now - (job.startedAt or now) >= LOAD_TIMEOUT then
                    SafeSetTexture(job.texture, nil)
                    Notify(job, AssetStream.State.Failed)
                end
            end
        end
    end

    local loading = 0
    for _, job in pairs(jobsByTexture) do
        if job.state == AssetStream.State.Loading then loading = loading + 1 end
    end
    if loading >= MAX_LOADING or now < nextAdmissionAt then return end

    for _ = 1, ASSIGNMENTS_PER_FRAME do
        local selected
        for _, job in pairs(jobsByTexture) do
            if job.state == AssetStream.State.Queued and
                (not selected or job.priority > selected.priority or
                    job.priority == selected.priority and
                    job.sequence < selected.sequence) then
                selected = job
            end
        end
        if not selected then break end
        selected.startedAt = now
        nextAdmissionAt = now + ADMISSION_INTERVAL
        if SafeSetTexture(selected.texture, selected.fileDataID,
                selected.hWrapMode, selected.vWrapMode) then
            Notify(selected, AssetStream.State.Loading)
            local loaded = IsTextureLoaded(selected.texture)
            if loaded == nil then
                SafeSetTexture(selected.texture, nil)
                Notify(selected, AssetStream.State.Failed)
            elseif loaded then
                Notify(selected, AssetStream.State.Ready)
            end
        else
            Notify(selected, AssetStream.State.Failed)
        end
    end
end

function AssetStream.GetStats()
    local stats = { total = 0, queued = 0, loading = 0, ready = 0, failed = 0 }
    for _, job in pairs(jobsByTexture) do
        stats.total = stats.total + 1
        stats[job.state] = (stats[job.state] or 0) + 1
    end
    return stats
end

driver = CreateFrame("Frame")
driver:SetScript("OnUpdate", function(_, elapsed)
    AssetStream.Pump(elapsed)
end)
driver:Hide()
