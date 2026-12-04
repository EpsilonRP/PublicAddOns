local _, EditMode = ...
local Preview = {}
EditMode.NearbyPreviews = Preview
-- Retain one primary actor per result, including rows outside the scroll view.
-- The nearby query is capped at 100; streaming concurrency stays separate.
local GRID_SIZE, TOOLTIP_SIZE, SCENE_LIMIT, SCAN_CHUNK = 48, 128, 100, 2000
local LOOKUP_LIMIT, BACKGROUND_LOADS, MAX_LOADS, STARTS_PER_PUMP = 256, 3, 4, 2
local TOOLTIP_SCENE_LIMIT = 2

local function PositiveID(value)
    value = tonumber(value)
    if value and value > 0 and value <= 4294967295 and value == math.floor(value) then return value end
end

local function RowKey(row)
    if type(row.key) == "string" and row.key ~= "" then return row.key end
    if type(row.clientKey) == "string" and row.clientKey ~= "" then return row.clientKey end
    if type(row.guid) ~= "table" or #row.guid ~= 4 then return nil end
    local words = {}
    for i = 1, 4 do
        local value = row.guid[i]
        if type(value) ~= "number" or value < 0 or value > 4294967295 or value ~= math.floor(value) then return nil end
        words[i] = ("%08x"):format(value)
    end
    return tostring(row.world or row.context or "")..":"..table.concat(words, ":")
end

local function ModelIdentity(row)
    local fileID, display = PositiveID(row.fileID), PositiveID(row.displayId)
    local kind = row.type or row.kind
    if kind ~= "m2" and kind ~= "wmo" then kind = nil end
    -- The resident file is the model being drawn. A display from the local
    -- catalogue is only a lookup hint, never a placed object's server identity.
    return fileID and "file:"..fileID or display, fileID, display, kind
end

local function Services()
    local catalogue = _G.EpsilonGameobjectCatalogue
    local cat = catalogue and catalogue.Cat
    return cat and cat.Data, cat and cat.WmoScene, _G.EpsilonLib and _G.EpsilonLib.ModelScene
end

-- The catalogue's byte check for files whose type their name doesn't prove.
local function Families()
    local catalogue = _G.EpsilonGameobjectCatalogue
    return catalogue and catalogue.Cat and catalogue.Cat.AssetFamily
end

local function Host(parent, size)
    local host = CreateFrame("Frame", nil, parent)
    host:SetSize(size, size)
    host:EnableMouse(false); host:EnableMouseWheel(false)
    host.Label = host:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    host.Label:SetPoint("CENTER"); host.Label:SetWidth(size - 4)
    return host
end

function Preview.Create(scroll)
    local self = { jobs = {}, cache = {}, rows = {}, models = {}, missing = {}, fastTried = {}, pool = {},
        tooltipPool = {}, tooltipAllocated = 0,
        modelCount = 0, allocated = 0, epoch = 0, elapsed = 0, clock = 0 }
    local holder = CreateFrame("Frame", nil, UIParent)
    holder:Hide()
    -- Stock actors need a shown scene to finish loading their anchor. Warm a
    -- bounded batch on an imperceptible surface, then hide it while retained.
    local warmer = CreateFrame("Frame", nil, scroll)
    warmer:SetSize(TOOLTIP_SIZE, TOOLTIP_SIZE); warmer:SetPoint("TOPLEFT")
    warmer:SetAlpha(0.001); warmer:EnableMouse(false); warmer:EnableMouseWheel(false)

    local function Current(job)
        return self.cache[job.key] == (job.owner or job) and job.epoch == self.epoch
            and (not job.owner or self.tooltipJob == job)
            and EditMode.ContextMatches(job.row.context)
            and (not EditMode.ClientObjects or not EditMode.ClientObjects.Current
                or EditMode.ClientObjects.Current(job.row))
    end

    local function InViewport(job)
        local button = job.button
        if not button or not button:IsVisible() then return false end
        local top, bottom = button:GetTop(), button:GetBottom()
        local viewTop, viewBottom = scroll:GetTop(), scroll:GetBottom()
        return top and bottom and viewTop and viewBottom and top <= viewTop + 0.5 and bottom >= viewBottom - 0.5
    end

    local function Mark(job)
        self.clock = self.clock + 1
        job.used = self.clock
    end

    local function ReleaseScene(job)
        local scene = job.scene
        if not scene then return end
        job.scene, job.target, job.visible, job.drawn = nil, nil, nil, nil
        job.loadSerial = (job.loadSerial or 0) + 1
        scene:Hide()
        local actor = scene.egActor
        local pool = job.owner and self.tooltipPool or self.pool
        actor:SetOnModelLoadedCallback(nil); actor:SetOnModelReadyCallback(nil)
        actor:SetOnModelErrorCallback(nil); actor:Hide()
        -- Neither resize nor reparent a native WMO until retirement completes.
        -- A quarantined actor never invokes this callback or reenters the pool.
        actor:ClearModel(function()
            scene:ClearAllPoints(); scene:SetParent(holder)
            pool[#pool + 1] = scene
        end)
    end

    local function Present(job)
        local hovered = self.hover and self.hover.job == (job.owner or job) and GameTooltip:IsOwned(self.hover.button)
        local tooltip = hovered and (job.owner and job.owner.grid or not job.owner and not job.grid)
        local gridHost = job.grid and job.button and job.button.Preview
        local target = tooltip and self.tooltipHost or (gridHost and InViewport(job) and gridHost)
        if gridHost then
            gridHost.Label:SetText(job.state == "unavailable" and "?" or "...")
            gridHost.Label:SetShown(job.state ~= "ready")
        end
        if tooltip then
            self.tooltipHost.Label:SetText(job.state == "unavailable" and "Preview unavailable" or "Loading preview...")
            self.tooltipHost.Label:SetShown(job.state ~= "ready")
        end
        local scene = job.scene
        if not scene then return end
        target = target or (job.state == "loading" and warmer)
        local visible = target and Current(job) or false
        -- A grid host may ask for a larger thumbnail (the layouts tiles); others use GRID_SIZE.
        local size = target and (target == gridHost and (gridHost.previewSize or GRID_SIZE) or TOOLTIP_SIZE)
        if visible and (job.target ~= target or job.targetSize ~= size) then
            scene:SetParent(target); scene:ClearAllPoints(); scene:SetPoint("CENTER")
            scene:SetSize(size, size)
            scene:SetFrameLevel(target:GetFrameLevel() + 1)
            job.target, job.targetSize = target, size
        end
        scene:SetAlpha(job.state == "ready" and 1 or 0.001)
        if job.visible ~= visible then
            job.visible = visible
            scene:SetShown(visible)
        end
        -- Scene alpha does not stop a native WMO from drawing, so a loading WMO
        -- would flash unframed on the warm-up surface. Its stock anchor still
        -- loads in the shown scene (as Catalogue/WmoScene.lua relies on).
        local drawn = visible and (job.state == "ready" or not (job.model and job.model.kind == "wmo"))
        if job.drawn ~= drawn then
            job.drawn = drawn
            scene.egActor:SetShown(drawn)
        end
    end

    local function Fail(job)
        if not Current(job) then return end
        job.state = "unavailable"
        ReleaseScene(job); Present(job)
    end

    function self:HideTooltip(button)
        if not self.hover or (button and self.hover.button ~= button) then return end
        local job = self.hover.job
        self.hover = nil
        self.tooltipHost:Hide()
        Present(job)
        if self.tooltipJob then Present(self.tooltipJob) end
    end

    function self:ShowTooltip(button)
        local job = self.jobs[button]
        if not job or not Current(job) then return end
        self:HideTooltip()
        if not self.tooltipHost then
            self.tooltipHost = Host(GameTooltip, TOOLTIP_SIZE)
            GameTooltip:HookScript("OnHide", function() self:HideTooltip() end)
            GameTooltip:HookScript("OnTooltipCleared", function() self:HideTooltip() end)
        end
        self.hover = {button = button, job = job}
        if job.grid then
            -- A scene cannot render in both places. Retain the grid actor and
            -- reuse its local model lookup for a separately bounded tooltip actor.
            if self.tooltipJob and self.tooltipJob.owner ~= job then
                ReleaseScene(self.tooltipJob); self.tooltipJob = nil
            end
            if not self.tooltipJob then
                self.tooltipJob = {owner = job, row = job.row, key = job.key, epoch = self.epoch,
                    lookupKey = job.lookupKey, fileID = job.fileID, display = job.display, kind = job.kind,
                    state = job.lookupKey and "resolve" or "unavailable", used = 0}
            end
            Mark(self.tooltipJob)
        end
        self.elapsed = 0.05
        Mark(job)
        GameTooltip:SetMinimumWidth(TOOLTIP_SIZE + 20)
        GameTooltip_InsertFrame(GameTooltip, self.tooltipHost, 8)
        self.tooltipHost:ClearAllPoints()
        self.tooltipHost:SetPoint("BOTTOM", GameTooltip, "BOTTOM", 0, 12)
        Present(job) -- List mode can reuse its scene; grid mode keeps it in the cell.
        if job.grid then Present(self.tooltipJob) end
    end

    function self:Release(button)
        local job = self.jobs[button]
        if not job then return end
        self:HideTooltip(button)
        self.jobs[button] = nil
        if job.button == button then job.button, job.grid = nil, nil end
        if button.Preview then button.Preview:Hide() end
        Present(job) -- Keep the model resident for scrolling back or changing views.
    end

    function self:Clear()
        local owner = self.hover and self.hover.button
        self:HideTooltip()
        if owner and GameTooltip:IsOwned(owner) then GameTooltip:Hide() end
        self.epoch = self.epoch + 1
        for button in pairs(self.jobs) do self:Release(button) end
        for _, job in pairs(self.cache) do ReleaseScene(job) end
        if self.tooltipJob then ReleaseScene(self.tooltipJob); self.tooltipJob = nil end
        -- Failed lookups belong to this snapshot. Validated local model lookups
        -- survive closure until the catalogue changes.
        self.cache, self.rows, self.missing, self.fastTried, self.scan = {}, {}, {}, {}, nil
        self.preloadAll = false
    end

    local function UpdateJob(row, index)
        local key = RowKey(row)
        if not key then return nil end
        local lookupKey, fileID, display, kind = ModelIdentity(row)
        local job = self.cache[key]
        if not job then
            job = {key = key, epoch = self.epoch, state = lookupKey and "resolve" or "unavailable", used = 0}
            self.cache[key] = job
        elseif job.lookupKey ~= lookupKey or job.kind ~= kind or job.row.context ~= row.context then
            -- A refreshed client row can keep its GUID while changing model.
            -- Retire the old actor before admitting the new local model.
            ReleaseScene(job)
            job.model, job.state = nil, lookupKey and "resolve" or "unavailable"
            if self.tooltipJob and self.tooltipJob.owner == job then
                ReleaseScene(self.tooltipJob)
                self.tooltipJob.model, self.tooltipJob.state = nil, lookupKey and "resolve" or "unavailable"
            end
        end
        job.row, job.index = row, index or job.index
        job.lookupKey, job.fileID, job.display, job.kind = lookupKey, fileID, display, kind
        if self.tooltipJob and self.tooltipJob.owner == job then
            local tooltipJob = self.tooltipJob
            tooltipJob.row, tooltipJob.lookupKey = row, lookupKey
            tooltipJob.fileID, tooltipJob.display, tooltipJob.kind = fileID, display, kind
        end
        return job
    end

    function self:SetRows(rows, preloadAll)
        self.rows = rows
        self.preloadAll = preloadAll == true
        local retained, lookups = {}, {}
        for index, row in ipairs(rows) do
            local job = UpdateJob(row, index)
            if job then
                retained[job.key] = true
                if job.lookupKey then lookups[job.lookupKey] = true end
            end
        end
        for key, job in pairs(self.cache) do
            if not retained[key] then
                self.cache[key] = nil -- Revoke model callbacks before retirement.
                if self.hover and self.hover.job == job then
                    local owner = self.hover.button
                    self:HideTooltip(owner)
                    if GameTooltip:IsOwned(owner) then GameTooltip:Hide() end
                end
                if job.button then self:Release(job.button) end
                ReleaseScene(job)
                if self.tooltipJob and self.tooltipJob.owner == job then
                    ReleaseScene(self.tooltipJob); self.tooltipJob = nil
                end
            end
        end
        if self.scan then
            for key in pairs(self.scan.wanted) do
                if not lookups[key] then self.scan.wanted[key] = nil end
            end
            if not next(self.scan.wanted) then self.scan = nil end
        end
    end

    -- size: the grid thumbnail's side (default GRID_SIZE); the host keeps the caller's anchor.
    function self:Bind(button, row, grid, size)
        self:Release(button)
        local job = UpdateJob(row)
        if not job then return end
        if job.button and job.button ~= button then self:Release(job.button) end
        job.button, job.grid = button, grid == true
        self.jobs[button] = job
        Mark(job)
        if grid then
            if not button.Preview then
                button.Preview = Host(button, GRID_SIZE)
                button.Preview:SetPoint("CENTER")
            end
            size = size or GRID_SIZE
            if (button.Preview.previewSize or GRID_SIZE) ~= size then
                button.Preview:SetSize(size, size); button.Preview.Label:SetWidth(size - 4)
            end
            button.Preview.previewSize = size
            button.Preview:Show()
        elseif button.Preview then button.Preview:Hide() end
        Present(job)
    end

    local function ModelAllowed(data, model)
        if model.generation ~= data.GetGeneration() or model.index > data.GetCount() or data.IsBlacklisted(model.index) then
            return false
        end
        local m2, wmo = data.IsM2(model.index), data.IsWMO(model.index)
        return m2 ~= wmo and model.kind == (wmo and "wmo" or "m2")
    end

    -- typelessFile: the miss is a typeless row whose file type is being read; Tick retries the
    -- lookup once that proves WMO or M2.
    local function RememberModel(key, model, typelessFile)
        if not model then self.missing[key] = typelessFile or true; return end
        if not self.models[key] then
            if self.modelCount >= LOOKUP_LIMIT then
                local oldest
                for candidate, cached in pairs(self.models) do
                    if not oldest or cached.used < self.models[oldest].used then oldest = candidate end
                end
                if oldest then self.models[oldest] = nil; self.modelCount = self.modelCount - 1 end
            end
            self.modelCount = self.modelCount + 1
        end
        Mark(model)
        self.models[key] = model
    end

    local function ModelAt(data, index, fileID, signedDisplay)
        local m2, wmo = data.IsM2(index), data.IsWMO(index)
        if not PositiveID(fileID) or not tonumber(signedDisplay) or m2 == wmo
            or data.IsBlacklisted(index) then
            -- A row whose type is unproven asks the catalogue to read its file.
            if not m2 and not wmo and PositiveID(fileID) and type(data.RequestAssetFamily) == "function"
                and data.RequestAssetFamily(index) then return nil, fileID end
            return nil
        end
        return {fileID = fileID, signedDisplay = tonumber(signedDisplay), kind = wmo and "wmo" or "m2",
            index = index, generation = data.GetGeneration()}
    end

    local function SeekModel(data, job)
        if not job.display then return end
        -- The observed GODI snapshot is ordered by positive display ID. Treat
        -- binary lookup as a hint, not an ordering contract: only an exact hit
        -- is accepted, and misses still get the bounded complete scan below.
        local first, last = 1, data.GetCount()
        for step = 1, 32 do
            if first > last then return end
            local index = math.floor((first + last) / 2)
            local fileID, signedDisplay = data.Get(index)
            local display = PositiveID(tonumber(signedDisplay) and -signedDisplay)
            if not display then return end
            if display == job.display then
                if job.fileID and fileID ~= job.fileID then return end
                RememberModel(job.lookupKey, ModelAt(data, index, fileID, signedDisplay))
                return self.models[job.lookupKey] or false
            elseif display < job.display then first = index + 1
            else last = index - 1 end
        end
    end

    local function FindModel(data, job)
        local key = job.lookupKey
        local model = self.models[key]
        if model then
            if ModelAllowed(data, model) then Mark(model); return model end
            self.models[key] = nil; self.modelCount = self.modelCount - 1
        end
        if self.missing[key] then return false end
        if not self.fastTried[key] then
            self.fastTried[key] = true
            -- A file read from the resident object takes precedence over display
            -- aliases. Every hint still has to match a gated catalogue row.
            local fileID = job.fileID
            if not fileID and type(data.ResolveSpawnModel) == "function" then
                local ok, family, resolved = pcall(data.ResolveSpawnModel, -job.display)
                if ok and (family == 1 or family == 2) then fileID = PositiveID(resolved) end
            end
            if fileID and type(data.GetIndexByFileID) == "function" then
                local found, index = pcall(data.GetStoredIndexByFileID or data.GetIndexByFileID, fileID)
                if found and PositiveID(index) and index <= data.GetCount() then
                    local candidateFile, signedDisplay = data.Get(index)
                    if candidateFile == fileID and (job.fileID or signedDisplay == -job.display) then
                        RememberModel(key, ModelAt(data, index, fileID, signedDisplay))
                        return self.models[key] or false
                    end
                end
            end
            return SeekModel(data, job)
        end
    end

    local function Scan(data)
        local scan = self.scan
        if not scan then
            scan = {wanted = {}, index = self.scanCursor or 1, count = data.GetCount(), generation = data.GetGeneration()}
        end
        if scan.generation ~= data.GetGeneration() or scan.count ~= data.GetCount() then
            self.scan, self.scanCursor = nil, nil
            return false
        end
        -- Newly visible rows join the current cursor and wrap once, without
        -- restarting a pass or delaying another row's local lookup.
        for key in pairs(scan.wanted) do
            if self.models[key] or self.missing[key] then scan.wanted[key] = nil end
        end
        for _, job in pairs(self.cache) do
            local key = job.lookupKey
            if Current(job) and job.wanted and job.state == "resolve" and not self.models[key]
                and not self.missing[key] and not scan.wanted[key] then
                scan.wanted[key] = scan.count
            end
        end
        if not next(scan.wanted) then self.scan = nil; return false end
        self.scan = scan
        local last = math.min(scan.count, scan.index + SCAN_CHUNK - 1)
        if data.PrepareReadBatch then data.PrepareReadBatch(scan.index, last - scan.index + 1, false) end
        for i = scan.index, last do
            local fileID, signedDisplay = data.Get(i)
            local display = tonumber(signedDisplay) and -signedDisplay
            local fileKey = PositiveID(fileID) and "file:"..fileID
            if fileKey and scan.wanted[fileKey] then
                RememberModel(fileKey, ModelAt(data, i, fileID, signedDisplay))
                scan.wanted[fileKey] = nil
            end
            if display and scan.wanted[display] then
                RememberModel(display, ModelAt(data, i, fileID, signedDisplay))
                scan.wanted[display] = nil
            end
        end
        local processed = last - scan.index + 1
        for key, remaining in pairs(scan.wanted) do
            remaining = remaining - processed
            if remaining <= 0 then
                self.missing[key] = true; scan.wanted[key] = nil
            else scan.wanted[key] = remaining end
        end
        scan.index = last < scan.count and last + 1 or 1
        self.scanCursor = scan.index
        if not next(scan.wanted) then self.scan = nil end
        return true
    end

    local function Load(job, model, framing, sdk)
        local native = _G.C_Epsilon
        local ok, live = false, nil
        if native and type(native.GODI_Get) == "function" then ok, live = pcall(native.GODI_Get, model.index - 1) end
        if not ok or type(live) ~= "table" or tonumber(live.fileid) ~= model.fileID
            or tonumber(live.displayid) ~= model.signedDisplay then
            if self.models[job.lookupKey] == model then
                self.models[job.lookupKey] = nil; self.modelCount = self.modelCount - 1
            end
            Fail(job); return
        end
        local pool = job.owner and self.tooltipPool or self.pool
        local counter = job.owner and "tooltipAllocated" or "allocated"
        local limit = job.owner and TOOLTIP_SCENE_LIMIT or SCENE_LIMIT
        if not job.owner and #pool == 0 and self[counter] >= limit then
            local oldest
            for _, cached in pairs(self.cache) do
                if cached.scene and not cached.wanted and (not oldest or cached.used < oldest.used) then oldest = cached end
            end
            if oldest then
                ReleaseScene(oldest)
                oldest.state = "resolve"
            end
        end
        local scene = table.remove(pool)
        if not scene then
            if self[counter] >= limit then return end
            scene = CreateFrame("ModelScene", nil, holder, "ModelSceneMixinTemplate")
            self[counter] = self[counter] + 1
            scene:EnableMouse(false); scene:EnableMouseWheel(false)
            scene:SetCameraNearClip(0.01); scene:SetCameraFarClip(10000)
            scene.egCamera = scene:CreateCameraFromScene(114)
            scene.egActor = sdk.CreateActor(scene, nil, "ModelSceneActorTemplate")
            scene.egActor.egScene = scene
        end
        job.scene, job.model, job.state = scene, model, "loading"
        job.loadSerial = (job.loadSerial or 0) + 1
        local loadSerial = job.loadSerial
        job.started, job.timeout, job.visible, job.drawn = GetTime(), model.kind == "wmo" and 36 or 5, nil, nil
        Mark(job)
        Present(job)
        local actor = scene.egActor
        actor:SetAlpha(1); actor:SetScale(1); actor:SetUseCenterForOrigin(true, true, true)
        actor:SetOnModelLoadedCallback(function()
            if not Current(job) or job.scene ~= scene or job.loadSerial ~= loadSerial then return end
            -- Models hidden in Stand show in the animation the catalogue previews them in.
            local catalogue = _G.EpsilonGameobjectCatalogue
            local animations = catalogue and catalogue.Cat and catalogue.Cat.Animations
            if animations and model.kind ~= "wmo" then pcall(animations.Apply, actor, model.fileID) end
            local fitted = pcall(framing.FrameActor, actor)
            if not fitted then Fail(job) end
        end)
        actor:SetOnModelReadyCallback(function()
            if not Current(job) or job.scene ~= scene or job.loadSerial ~= loadSerial then return end
            job.state = "ready"; Present(job)
        end)
        local proved
        actor:SetOnModelErrorCallback(function(owner, reason)
            if job.scene ~= scene or job.loadSerial ~= loadSerial then return end
            -- A WMO root the runtime has not read yet, such as one the object list gives a
            -- friendly name: have the Catalogue's runtime read the file and load once more.
            local status = owner and owner.GetStatus and owner:GetStatus()
            if model.kind == "wmo" and not proved and framing.ProveRefusedRoot
                and not (status and status.retirementBlocked) then
                local function current() return job.scene == scene and job.loadSerial == loadSerial end
                proved = framing.ProveRefusedRoot(model.fileID, reason, function()
                    if not current() then return end
                    local loaded, accepted = pcall(actor.SetModelByFileID, actor, model.fileID, {modelType = model.kind})
                    if not loaded or not accepted then Fail(job) end
                end, function()
                    if current() then Fail(job) end
                end)
                if proved then return end
            end
            Fail(job)
        end)
        local accepted
        ok, accepted = pcall(actor.SetModelByFileID, actor, model.fileID, {modelType = model.kind})
        if not ok or not accepted then Fail(job) end
    end

    function self:Tick(elapsed)
        local data, framing, sdk = Services()
        local available = data and framing and sdk and type(sdk.CreateActor) == "function"
        if data and data.IsReady() and (self.lookupData ~= data or self.lookupGeneration ~= data.GetGeneration()) then
            self.lookupData, self.lookupGeneration = data, data.GetGeneration()
            self.models, self.modelCount, self.missing, self.fastTried, self.scan, self.scanCursor = {}, 0, {}, {}, nil, nil
        end
        local families = Families()
        local familyRevision = families and families.Revision()
        if familyRevision ~= self.familyRevision then
            -- Retry only the typeless misses whose file is now proven; "neither" stays a miss.
            self.familyRevision = familyRevision
            local retry
            for key, file in pairs(self.missing) do
                local family = type(file) == "number" and families and families.Get(file)
                if family == false then self.missing[key] = true
                elseif family then
                    self.missing[key], self.fastTried[key] = nil, nil
                    retry = retry or {}
                    retry[key] = true
                end
            end
            if retry then
                for _, job in pairs(self.cache) do
                    if retry[job.lookupKey] and job.state == "unavailable" then job.state = "resolve" end
                end
                local tip = self.tooltipJob
                if tip and retry[tip.lookupKey] and tip.state == "unavailable" then tip.state = "resolve" end
            end
        end
        if self.hover and not GameTooltip:IsOwned(self.hover.button) then self:HideTooltip() end
        local first, last
        for _, job in pairs(self.cache) do
            if not Current(job) then self:Clear(); return end
            local visible = InViewport(job)
            job.wanted = self.preloadAll or visible or (self.hover and self.hover.job == job) or false
            job.priority = self.hover and self.hover.job == job and 0 or visible and 1 or 3
            if visible and job.index then
                first, last = math.min(first or job.index, job.index), math.max(last or job.index, job.index)
            end
            Present(job) -- Hide partially clipped grid previews immediately.
        end
        if last then
            for index = math.max(1, first - 1), math.min(#self.rows, last + 3) do
                local job = self.cache[RowKey(self.rows[index])]
                if job then
                    job.wanted = true
                    job.priority = math.min(job.priority, 2)
                end
            end
        end
        local tooltipJob = self.tooltipJob
        if tooltipJob then
            if not Current(tooltipJob) then
                ReleaseScene(tooltipJob); self.tooltipJob = nil; tooltipJob = nil
            else
                tooltipJob.wanted = self.hover and self.hover.job == tooltipJob.owner and tooltipJob.owner.grid or false
                tooltipJob.priority = 0
                Present(tooltipJob)
            end
        end
        local scanned = available and self.scan and data.IsReady() and Scan(data)
        self.elapsed = self.elapsed + (elapsed or 0)
        if self.elapsed < 0.05 then return end
        self.elapsed = 0
        local loads, loading = {}, 0
        local function Before(a, b)
            return not b or a.priority < b.priority or (a.priority == b.priority and (a.index or a.used) < (b.index or b.used))
        end
        local function Schedule(job)
            if not available then
                if job.state ~= "unavailable" then Fail(job) end
            elseif job.owner and job.owner.state == "unavailable" then
                if job.state ~= "unavailable" then Fail(job) end
            elseif job.scene and not ModelAllowed(data, job.model) then
                Fail(job)
            elseif job.state == "loading" then
                if GetTime() - job.started > job.timeout then Fail(job) else loading = loading + 1 end
            elseif job.wanted then
                if job.state == "resolve" and data.IsReady() then
                    local model = FindModel(data, job)
                    if model == false or (model and job.kind and model.kind ~= job.kind) then Fail(job)
                    elseif model then loads[#loads + 1] = {job = job, model = model} end
                end
            end
        end
        for _, job in pairs(self.cache) do Schedule(job) end
        if tooltipJob then Schedule(tooltipJob) end
        if not available or not next(self.cache) then return end
        if not data.IsReady() and self.ensured ~= data then
            self.ensured = data
            if data.EnsureBuilt then data.EnsureBuilt() end
        end
        table.sort(loads, function(a, b) return Before(a.job, b.job) end)
        local starts = 0
        for _, candidate in ipairs(loads) do
            if starts >= STARTS_PER_PUMP then break end
            local job = candidate.job
            local limit = self.hover and self.hover.job == (job.owner or job) and MAX_LOADS or BACKGROUND_LOADS
            if loading < limit and data.IsReady() and ModelAllowed(data, candidate.model) then
                starts = starts + 1
                local ok = pcall(Load, job, candidate.model, framing, sdk)
                if not ok then Fail(job) end
                if job.state == "loading" then loading = loading + 1 end
            end
        end
        -- Never spend a second local catalogue scan chunk in this frame.
        if not scanned and data.IsReady() then Scan(data) end
    end

    return self
end
