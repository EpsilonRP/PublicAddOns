local ADDON, EditMode = ...

-- Personal cursor-picking exclusions. Rules stay small and readable in SavedVariables; the
-- native picker receives only a sorted binary uint32 FileDataID set through the two globals
-- below. Full rebuilds stay off-side; matching cursor targets can join the retained filter
-- first, without dropping an existing exclusion while the complete replacement is built.
local SelectionFilter = {}
EditMode.SelectionFilter = SelectionFilter

local STATUS_LOADING, STATUS_UPDATING = "loading", "updating"
local STATUS_READY, STATUS_ERROR, STATUS_RECOVERING = "ready", "error", "recovering"
local STATUS_BYPASSED = "bypassed"
local CHUNK = 1800
-- Rows read per catalogue batch in the fallback scan; each batch is classified within one slice.
local SCAN_BATCH = 256
local RETRY_DELAY = 2
local MAX_SAFE_INTEGER = 9007199254740991

if type(_G.EPSILON_EDIT_MODE_PICKFILTER_PAYLOAD) ~= "string" then
    _G.EPSILON_EDIT_MODE_PICKFILTER_PAYLOAD = ""
end
if type(_G.EPSILON_EDIT_MODE_PICKFILTER_REVISION) ~= "number" then
    _G.EPSILON_EDIT_MODE_PICKFILTER_REVISION = 0
end
local publishedRevision = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_REVISION)
if not publishedRevision or publishedRevision ~= publishedRevision or publishedRevision < 0
    or publishedRevision > MAX_SAFE_INTEGER then
    publishedRevision = 0
else
    publishedRevision = math.floor(publishedRevision)
end
local acceptedAtLoad = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_ACCEPTED_REVISION)
if acceptedAtLoad and acceptedAtLoad == acceptedAtLoad and acceptedAtLoad >= 0
    and acceptedAtLoad <= MAX_SAFE_INTEGER then
    publishedRevision = math.max(publishedRevision, math.floor(acceptedAtLoad))
end
_G.EPSILON_EDIT_MODE_PICKFILTER_REVISION = publishedRevision

local state = {
    status = STATUS_LOADING,
    ignored = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_NATIVE_STATUS) == 1
        and math.max(0, math.floor(tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_ACCEPTED_COUNT) or 0)) or 0,
    active = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_ACTIVE) == 1,
    token = 0,
    queued = false,
    recovering = false,
    -- Rows of the catalogue matched so far by the running build, and whether the loaded objects
    -- around the player already follow the new rules.
    scanned = 0,
    scanTotal = 0,
    sceneApplied = false,
}
local folderMembershipPending = false
local fullBuildActive = false
local incrementalReady = false
local incrementalQueued = false
local desiredPayload
local priorityPayload, priorityRules, prioritySeen
local lastPublishedPayload
local payloadCache, cacheOrder, cacheStamp = {}, {}, nil
local LAYOUT_COUNT_LIFETIME = 2
local layoutCount, layoutCountAt, layoutCountRoot
local function invalidateLayoutCount() layoutCount = nil end
local function savedRoot()
    return type(_G.EpsilonEditModeDB) == "table" and _G.EpsilonEditModeDB.selectionFilter or nil
end
local panel, button, content, statusText
local checkPool, labelPool = {}, {}

local function schedule(fn)
    local D = EditMode.Cat and EditMode.Cat.Data
    if D and type(D.ScheduleWork) == "function" and D.ScheduleWork(fn) then return end
    C_Timer.After(0, fn)
end

local function dbRoot()
    _G.EpsilonEditModeDB = type(_G.EpsilonEditModeDB) == "table" and _G.EpsilonEditModeDB or {}
    local root = _G.EpsilonEditModeDB.selectionFilter
    if type(root) ~= "table" then root = {}; _G.EpsilonEditModeDB.selectionFilter = root end
    root.schema = 1
    root.categories = type(root.categories) == "table" and root.categories or {}
    root.subcategories = type(root.subcategories) == "table" and root.subcategories or {}
    root.collections = type(root.collections) == "table" and root.collections or {}
    return root
end

local function collectionNode(id)
    local C = EditMode.Cat and EditMode.Cat.Collections
    if not (C and type(C.Get) == "function") then return nil end
    local ok, node = pcall(C.Get, id)
    return ok and type(node) == "table" and node or nil
end

-- A rejected or missing collection store keeps its saved data for recovery, so collection rules
-- are not healed against it. Catalogues without IsAvailable predate rejection.
local function collectionsAvailable()
    local C = EditMode.Cat and EditMode.Cat.Collections
    if not (C and type(C.Get) == "function") then return false end
    if type(C.IsAvailable) ~= "function" then return true end
    local ok, available = pcall(C.IsAvailable)
    return ok and available and true or false
end

-- Remove stale taxonomy paths and collection IDs, canonicalising collection keys as we go.
-- Every surviving leaf is literally true; false values are never retained as shadow rules.
local function healRules()
    local db, T = dbRoot(), EditMode.Cat and EditMode.Cat.Taxonomy
    local categories, subcategories, collections = {}, {}, {}
    if T and type(T.Get) == "function" then
        for id, enabled in pairs(db.categories) do
            local entry = enabled == true and T.Get(id) or nil
            if entry and id ~= T.ALL and entry.assignable ~= false then categories[id] = true end
        end
        for cat, values in pairs(db.subcategories) do
            local entry = T.Get(cat)
            if entry and cat ~= T.ALL and entry.assignable ~= false and type(values) == "table" then
                local kept = {}
                for sub, enabled in pairs(values) do
                    if enabled == true and T.GetSub(cat, sub) then kept[sub] = true end
                end
                if next(kept) then subcategories[cat] = kept end
            end
        end
    end
    if collectionsAvailable() then
        for id, enabled in pairs(db.collections) do
            local node = enabled == true and collectionNode(id) or nil
            if node and node.id ~= nil then collections[tostring(node.id)] = true end
        end
    else
        collections = db.collections
    end
    db.categories, db.subcategories, db.collections = categories, subcategories, collections
    return db
end

local function setStatus(kind, detail)
    state.status, state.detail = kind, detail
    if statusText then
        if kind == STATUS_LOADING then
            statusText:SetText("Loading catalogue\226\128\166  Previous pick filter remains active.")
        elseif kind == STATUS_UPDATING then
            local progress = SelectionFilter.GetProgress()
            statusText:SetText(progress and ("Updating ignored objects\226\128\166 %d%%"):format(
                math.floor(progress * 100)) or "Updating ignored objects\226\128\166")
        elseif kind == STATUS_RECOVERING then
            statusText:SetText("Recovering pick filter\226\128\166  Previous filter remains active.")
        elseif kind == STATUS_ERROR and state.permanentFailure then
            statusText:SetText("Couldn\226\128\153t update pick filter: too many objects. Previous filter remains active.")
        elseif kind == STATUS_ERROR then
            statusText:SetText("Couldn\226\128\153t update pick filter. Previous filter remains active; retrying\226\128\166")
        elseif kind == STATUS_BYPASSED then
            statusText:SetText("The pick filter isn't available right now.")
        else
            statusText:SetFormattedText("%d object%s ignored for picking.", state.ignored,
                state.ignored == 1 and "" or "s")
        end
    end
    if button then
        button:SetChecked(panel and panel:IsShown() or false)
        if button.ActiveFill then button.ActiveFill:SetShown(state.ignored > 0 and state.active) end
    end
end

local function littleEndian(value)
    local b1 = value % 256
    value = math.floor(value / 256)
    local b2 = value % 256
    value = math.floor(value / 256)
    local b3 = value % 256
    local b4 = math.floor(value / 256) % 256
    return string.char(b1, b2, b3, b4)
end

local function failBuild(token, err, permanent)
    if token ~= state.token then return end
    fullBuildActive = false
    incrementalReady = false
    desiredPayload = nil
    priorityPayload, priorityRules, prioritySeen = nil, nil, nil
    state.lastError = tostring(err or "unknown error")
    state.recovering = true
    state.permanentFailure = permanent == true
    setStatus(STATUS_ERROR, state.lastError)
    -- The same rules and catalogue would fail the same way: wait for a rule, collection or
    -- catalogue change (each requests its own rebuild) instead of rescanning every 2 s.
    if permanent then return end
    C_Timer.After(RETRY_DELAY, function()
        if token ~= state.token then return end
        SelectionFilter.RequestRebuild("recovery")
    end)
end

local function guarded(token, fn)
    if token ~= state.token then return end
    local ok, err = pcall(fn)
    if not ok then failBuild(token, err) end
end

local REJECT_REASON = {
    [1] = "invalid revision", [2] = "payload type", [3] = "torn publication",
    [4] = "payload too large", [5] = "invalid payload length", [6] = "zero FileDataID",
    [7] = "payload not sorted/unique", [8] = "native allocation failure",
    [9] = "stale revision", [10] = "revision payload conflict",
}

local function acceptedCount(fallback)
    local count = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_ACCEPTED_COUNT)
    if not count or count ~= count or count < 0 or count > MAX_SAFE_INTEGER then count = fallback or 0 end
    return math.floor(count)
end

local function reflectNativeStatus()
    local status = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_NATIVE_STATUS) or 0
    local accepted = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_ACCEPTED_REVISION) or 0
    if accepted ~= publishedRevision then return false end
    if status == 3 then
        state.ignored, state.active = acceptedCount(state.ignored), false
        setStatus(STATUS_BYPASSED)
        return true
    elseif status == 1 and (state.status == STATUS_READY or state.status == STATUS_BYPASSED) then
        state.ignored = acceptedCount(state.ignored)
        state.active = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_ACTIVE) == 1
        setStatus(STATUS_READY)
        return true
    end
    return false
end
SelectionFilter.RefreshNativeStatus = reflectNativeStatus

-- One line in the frame log for each completed rule change: how long it took to apply.
local function noteBuild(build)
    local native = _G.EpsilonEditMode_FrameDiagnostics
    if type(native) ~= "function" then return end
    local now = GetTime and GetTime() or 0
    pcall(native, 1, "pickfilter", ("Selection filter applied: %d objects unselectable %.1f s after the change"
        .. " (%s, %d catalogue rows%s)."):format(build.count or 0, math.max(0, now - (build.requested or now)),
        build.native and "runtime match" or "Lua scan", build.rows or 0,
        build.scene and ", nearby objects first" or ""))
end

-- The newest revision this module saw the runtime accept for a finished build.
local ackedRevision
local function awaitNativeAck(token, revision, expectedCount, attempts, payload, cacheKey)
    if token ~= state.token then return end
    local status = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_NATIVE_STATUS) or 0
    local accepted = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_ACCEPTED_REVISION) or 0
    local rejected = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_REJECTED_REVISION) or 0
    if (status == 1 or status == 3) and accepted == revision then
        ackedRevision = revision
        fullBuildActive = false
        incrementalReady = true
        desiredPayload = payload
        if cacheKey and not payloadCache[cacheKey] then
            payloadCache[cacheKey] = payload
            cacheOrder[#cacheOrder + 1] = cacheKey
            if #cacheOrder > 8 then payloadCache[table.remove(cacheOrder, 1)] = nil end
        end
        state.ignored = acceptedCount(expectedCount)
        state.active = status == 1 and tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_ACTIVE) == 1
        state.lastError = nil
        setStatus(status == 3 and STATUS_BYPASSED or STATUS_READY)
        local build = state.lastBuild
        state.lastBuild = nil
        if build then noteBuild(build) end
        return
    end
    if status == 2 and rejected == revision then
        local reason = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_REJECT_REASON) or 0
        failBuild(token, "native rejected revision " .. revision .. ": " ..
            (REJECT_REASON[reason] or ("reason " .. reason)), reason == 4)
        return
    end
    attempts = (attempts or 0) + 1
    if attempts >= 40 then failBuild(token, "native acknowledgement timed out"); return end
    C_Timer.After(0.05, function()
        awaitNativeAck(token, revision, expectedCount, attempts, payload, cacheKey)
    end)
end

local function publishPayload(token, payload, expectedCount, interim, cacheKey)
    guarded(token, function()
        local maxBytes = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_MAX_BYTES) or 1048576
        if #payload > maxBytes then
            failBuild(token, "pick filter exceeds native payload limit", true)
            return
        end
        local accepted = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_ACCEPTED_REVISION) or 0
        if accepted == accepted and accepted > publishedRevision then
            publishedRevision = math.floor(accepted)
        end
        -- The same set the runtime already holds is not published again: a new revision would
        -- end a box or lasso being drawn, and drop a release still being checked, on runtimes
        -- that take any newer revision as a change.
        local status = tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_NATIVE_STATUS) or 0
        if payload == lastPublishedPayload and ackedRevision == publishedRevision and accepted == publishedRevision
            and (status == 1 or status == 3) then
            if not interim then awaitNativeAck(token, publishedRevision, expectedCount, 0, payload, cacheKey) end
            return
        end
        if publishedRevision >= MAX_SAFE_INTEGER then
            failBuild(token, "pick filter revision space exhausted")
            return
        end
        publishedRevision = publishedRevision + 1
        -- Revision is the publication fence consumed by native code; payload must land first.
        lastPublishedPayload = payload
        _G.EPSILON_EDIT_MODE_PICKFILTER_PAYLOAD = payload
        _G.EPSILON_EDIT_MODE_PICKFILTER_REVISION = publishedRevision
        if not interim then awaitNativeAck(token, publishedRevision, expectedCount, 0, payload, cacheKey) end
    end)
end

local function ruleCacheKey(D, C, db, count)
    -- Cache only against explicit source generations, never just the row count.
    if not (D and type(D.GetGeneration) == "function" and type(D.GetClassificationRevision) == "function"
        and C and type(C.GetRevision) == "function") then
        return nil
    end
    local stamp = table.concat({ D.GetGeneration(), D.GetClassificationRevision(), C.GetRevision(), count }, ":")
    if stamp ~= cacheStamp then payloadCache, cacheOrder, cacheStamp = {}, {}, stamp end
    local keys = {}
    local function add(kind, id, sub)
        id = tostring(id)
        keys[#keys + 1] = kind .. #id .. ":" .. id .. (sub and (#sub .. ":" .. sub) or "")
    end
    for id in pairs(db.categories) do add("c", id) end
    for id, values in pairs(db.subcategories) do
        for sub in pairs(values) do add("s", id, tostring(sub)) end
    end
    for id in pairs(db.collections) do add("f", id) end
    table.sort(keys)
    return table.concat(keys, ";")
end

local function runBuildWork(token, task, done)
    local function start()
        local Work = EditMode.Cat and EditMode.Cat.Work
        if Work and type(Work.Run) == "function" then
            Work.Run(function(checkpoint)
                local worked = 0
                return task(function()
                    worked = worked + 1
                    if worked % 32 == 0 then checkpoint() end
                end, checkpoint)
            end, function(fn)
                schedule(function() guarded(token, fn) end)
            end, function() return token == state.token end, done)
            return
        end
        -- Older catalogue versions still get bounded, cancellable slices.
        local worked = 0
        local thread = coroutine.create(function()
            return task(function()
                worked = worked + 1
                if worked >= CHUNK then worked = 0; coroutine.yield() end
            end, function()
                worked = 0
                coroutine.yield()
            end)
        end)
        local function step()
            guarded(token, function()
                local ok, value = coroutine.resume(thread)
                if not ok then error(value) end
                if coroutine.status(thread) == "dead" then done(value) else schedule(step) end
            end)
        end
        step()
    end
    schedule(function() guarded(token, start) end)
end

local function validFileID(value)
    local fid = tonumber(value)
    if fid and fid > 0 and fid <= 4294967295 and fid % 1 == 0 then return fid end
end

local function ruleMatches(db, cat, sub)
    return db.categories[cat] == true or (sub ~= nil and db.subcategories[cat] ~= nil
        and db.subcategories[cat][sub] == true)
end

local function payloadValue(payload, position)
    local at = (position - 1) * 4 + 1
    local b1, b2, b3, b4 = payload:byte(at, at + 3)
    if not b4 then return nil end
    return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

local function payloadFind(payload, fileid)
    local lo, hi = 1, math.floor(#payload / 4)
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local value = payloadValue(payload, mid)
        if value == fileid then return true, mid end
        if value < fileid then lo = mid + 1 else hi = mid - 1 end
    end
    return false, lo
end

-- Apply { [fileid] = true (add) | false (remove) } to a sorted payload in one copy.
local function applyChanges(payload, changes)
    local edits = {}
    for fid, add in pairs(changes) do
        local present, position = payloadFind(payload, fid)
        if add ~= present then edits[#edits + 1] = { position, fid, add } end
    end
    if #edits == 0 then return payload, false end
    table.sort(edits, function(a, b)
        if a[1] ~= b[1] then return a[1] < b[1] end
        return a[2] < b[2]
    end)
    local parts, cursor = {}, 1
    for at = 1, #edits do
        local position, fid, add = edits[at][1], edits[at][2], edits[at][3]
        if position > cursor then parts[#parts + 1] = payload:sub((cursor - 1) * 4 + 1, (position - 1) * 4) end
        if add then
            parts[#parts + 1] = littleEndian(fid)
            cursor = position
        else
            cursor = position + 1
        end
    end
    parts[#parts + 1] = payload:sub((cursor - 1) * 4 + 1)
    return table.concat(parts), true
end

local function collectionMatches(db, fileid)
    local C = EditMode.Cat and EditMode.Cat.Collections
    if not next(db.collections) then return false end
    if not C then return nil end
    for id in pairs(db.collections) do
        if type(C.Contains) == "function" then
            local ok, contains = pcall(C.Contains, id, fileid)
            if not ok then return nil end
            if contains then return true end
        elseif type(C.GetEffectiveFileSet) == "function" then
            local ok, set = pcall(C.GetEffectiveFileSet, id)
            if not ok then return nil end
            if type(set) == "table" and set[fileid] then return true end
        else
            return nil
        end
    end
    return false
end

-- Whether db excludes one FileDataID, judged from every catalogue record carrying it and the
-- collection rules. nil when that cannot be answered now.
local function fileIDExcluded(db, fid)
    local D = EditMode.Cat and EditMode.Cat.Data
    if not (D and D.IsReady and D.IsReady() and type(D.GetFileIndices) == "function") then return nil end
    local matches = collectionMatches(db, fid)
    if matches == nil then return nil end
    local indices = D.GetFileIndices(fid)
    if type(indices) ~= "table" or #indices > 128 then return nil end
    local count = tonumber(D.GetCount and D.GetCount()) or 0
    for at = 1, #indices do
        local index = tonumber(indices[at])
        if not index or index ~= math.floor(index) or index < 1 or index > count
            or tonumber(D.Get(index)) ~= fid then return nil end
        local cat, sub = D.GetClass(index)
        if ruleMatches(db, cat, sub) then matches = true end
    end
    return matches
end

local function ruleList(db)
    local lines = {}
    local function safe(text) return type(text) == "string" and text ~= "" and not text:find("[%z\t\n]") end
    for cat in pairs(db.categories) do
        if not safe(cat) then return nil end
        lines[#lines + 1] = cat .. "\t\n"
    end
    for cat, values in pairs(db.subcategories) do
        for sub in pairs(values) do
            if not safe(cat) or not safe(sub) then return nil end
            lines[#lines + 1] = cat .. "\t" .. sub .. "\n"
        end
    end
    return table.concat(lines)
end

local beginPriority
local function beginBuild()
    local D = EditMode.Cat and EditMode.Cat.Data
    local C = EditMode.Cat and EditMode.Cat.Collections
    local db = healRules()
    local categories, subcategories = db.categories, db.subcategories
    local hasCategoryRules = next(categories) ~= nil
    if not hasCategoryRules then
        for _, values in pairs(subcategories) do
            if next(values) then hasCategoryRules = true; break end
        end
    end
    local dataReady = D and type(D.IsReady) == "function" and D.IsReady()
    if hasCategoryRules and not dataReady then setStatus(STATUS_LOADING); return end
    if next(db.collections) ~= nil and folderMembershipPending then setStatus(STATUS_LOADING); return end
    local dataCount = dataReady and tonumber(D.GetCount and D.GetCount()) or 0
    -- Degraded DLL/GODI readiness reports an empty corpus. Retain category exclusions
    -- until actual rows are available instead of publishing an empty category result.
    if hasCategoryRules and dataCount <= 0 then setStatus(STATUS_LOADING); return end

    state.token = state.token + 1
    local token = state.token
    fullBuildActive, incrementalReady, desiredPayload = true, false, nil
    local recovering = state.recovering
    state.recovering, state.permanentFailure = false, false
    state.scanned, state.scanTotal, state.sceneApplied = 0, hasCategoryRules and dataCount or 0, false
    setStatus(recovering and STATUS_RECOVERING or STATUS_UPDATING)

    local cacheKey = ruleCacheKey(D, C, db, dataCount)
    local cached = cacheKey and payloadCache[cacheKey]
    if cached then
        publishPayload(token, cached, #cached / 4, false, cacheKey)
        return
    end
    beginPriority(db)
    -- A runtime that matches the rules against its resident catalogue view does the whole corpus
    -- in one call; only rows edited since that view was published are classified here.
    local native = dataReady and type(D.CanUseNativePickFilter) == "function" and D.CanUseNativePickFilter()
        and type(D.GetClassOverlayIndices) == "function" and ruleList(db) ~= nil
    runBuildWork(token, function(checkpoint, boundary)
        local ignored, ids = {}, {}
        local function addID(value)
            local fid = validFileID(value)
            if fid and not ignored[fid] then
                ignored[fid] = true
                ids[#ids + 1] = fid
            end
        end
        -- Collections already include descendants and IDs absent from the catalogue.
        for id in pairs(db.collections) do
            if C and type(C.GetEffectiveFileSet) == "function" then
                local set = C.GetEffectiveFileSet(id)
                for fid in pairs(type(set) == "table" and set or {}) do addID(fid); checkpoint() end
            end
        end
        if native then
            -- Overlay rows and the native call share one slice, so an edit landing between them
            -- cannot be missed by both.
            boundary()
            native = D.CanUseNativePickFilter()
        end
        if native then
            local skip, extra = {}, {}
            if hasCategoryRules then
                for _, index in ipairs(D.GetClassOverlayIndices()) do
                    skip[#skip + 1] = littleEndian(index)
                    local cat, sub = D.GetClass(index)
                    if ruleMatches(db, cat, sub) then addID(D.Get(index)) end
                end
            end
            for at = 1, #ids do extra[#extra + 1] = littleEndian(ids[at]) end
            local ok, payload, count = pcall(EpsilonEditMode_CatalogueCachePickFilter,
                hasCategoryRules and ruleList(db) or "", table.concat(skip), table.concat(extra))
            count = ok and tonumber(count) or nil
            if ok and type(payload) == "string" and count and #payload == count * 4 then
                state.scanned = state.scanTotal
                return { payload = payload, count = count, native = true }
            end
            -- The runtime had no complete view after all: classify here instead.
        end
        if hasCategoryRules then
            -- Each read batch is used up inside one slice: other catalogue walkers share the batch
            -- and would turn the rest of a chunk into one native point read per row.
            for first = 1, dataCount, SCAN_BATCH do
                local last = math.min(dataCount, first + SCAN_BATCH - 1)
                if type(D.PrepareReadBatch) == "function" then D.PrepareReadBatch(first, last - first + 1, false) end
                for i = first, last do
                    local cat, sub = D.GetClass(i)
                    if ruleMatches(db, cat, sub) then addID(D.Get(i)) end
                end
                state.scanned = last
                boundary()
            end
        end
        -- Sort and encode in the same time-budgeted job. Small passes no longer spend
        -- a frame at every bucket, flatten and encoding boundary.
        for pass = 0, 3 do
            local buckets, divisor = {}, 256 ^ pass
            for at = 1, #ids do
                local bucket = math.floor(ids[at] / divisor) % 256 + 1
                local list = buckets[bucket]
                if not list then list = {}; buckets[bucket] = list end
                list[#list + 1] = ids[at]
                checkpoint()
            end
            ids = {}
            for bucket = 1, 256 do
                local list = buckets[bucket]
                for at = 1, list and #list or 0 do ids[#ids + 1] = list[at]; checkpoint() end
            end
        end
        local parts, batch, count = {}, {}, #ids
        for at = 1, count do
            batch[#batch + 1] = littleEndian(ids[at])
            if #batch >= CHUNK then parts[#parts + 1] = table.concat(batch); batch = {} end
            checkpoint()
        end
        if #batch > 0 then parts[#parts + 1] = table.concat(batch) end
        return { payload = table.concat(parts), count = count }
    end, function(result)
        if token ~= state.token then return end
        priorityPayload, priorityRules, prioritySeen = nil, nil, nil
        state.lastBuild = {
            native = result.native == true, count = result.count, rows = state.scanTotal,
            requested = state.requestedAt, scene = state.sceneApplied,
        }
        publishPayload(token, result.payload, result.count, false, cacheKey)
    end)
end

local function priorityBasePayload()
    if tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_ACCEPTED_REVISION) ~= publishedRevision then return nil end
    if lastPublishedPayload then return lastPublishedPayload end
    local payload = _G.EPSILON_EDIT_MODE_PICKFILTER_PAYLOAD
    -- A resident DLL can retain exclusions across /reload while Lua has no bytes.
    if type(payload) == "string" and #payload % 4 == 0 and acceptedCount(-1) * 4 == #payload then
        return payload
    end
end

local function maxPayloadBytes()
    return tonumber(_G.EPSILON_EDIT_MODE_PICKFILTER_MAX_BYTES) or 1048576
end

-- While a full build runs, objects the user can reach follow the new rules first: the loaded
-- objects nearest the character when the rules change, then each object the cursor meets. Each
-- is judged against every rule, so it joins or leaves the interim set straight away; everything
-- else keeps its previous state until the complete snapshot replaces the set.
local function prioritizeFileIDs(fileids)
    if priorityRules and not priorityPayload then priorityPayload = priorityBasePayload() end
    local D = EditMode.Cat and EditMode.Cat.Data
    if not fullBuildActive or state.queued or not priorityRules or not priorityPayload
        or folderMembershipPending
        or not (D and D.IsReady and D.IsReady() and type(D.GetFileIndices) == "function") then
        return false
    end
    local changes, any = {}, false
    for at = 1, #fileids do
        local fid = validFileID(fileids[at])
        if fid and not prioritySeen[fid] then
            local excluded = fileIDExcluded(priorityRules, fid)
            if excluded ~= nil then
                prioritySeen[fid] = true
                changes[fid], any = excluded, true
            end
        end
    end
    if not any then return false end
    local payload, changed = applyChanges(priorityPayload, changes)
    -- Old and new rules may be disjoint. A temporary union that exceeds the wire
    -- limit must not cancel a complete replacement that would fit on its own.
    if not changed or #payload > maxPayloadBytes() then return false end
    priorityPayload = payload
    publishPayload(state.token, priorityPayload, #priorityPayload / 4, true)
    return true
end

function SelectionFilter.PrioritizeFileID(fileid)
    return prioritizeFileIDs({ fileid })
end

local function prioritizeCursor()
    if not priorityRules then return end
    local ok, err = pcall(SelectionFilter.PrioritizeFileID, _G.EPSILON_EDIT_MODE_HOVERFID)
    if not ok then failBuild(state.token, err) end
end

-- The loaded objects the Nearby window would list first. Reading them retires the Nearby
-- window's own snapshot, so they are read only while that window is closed.
local function loadedFileIDs()
    local Client, Nearby = EditMode.ClientObjects, EditMode.NearbyObjects
    if not (Client and type(Client.LoadedFileIDs) == "function") or (Nearby and Nearby.open) then return nil end
    local ok, fileids = pcall(Client.LoadedFileIDs)
    return ok and type(fileids) == "table" and fileids or nil
end

local function prioritizeScene()
    if not priorityRules then return end
    local fileids = loadedFileIDs()
    if not fileids then return end
    local ok, err = pcall(prioritizeFileIDs, fileids)
    if not ok then failBuild(state.token, err); return end
    if fullBuildActive and priorityRules and priorityPayload then state.sceneApplied = true end
end

beginPriority = function(db)
    priorityRules = { categories = db.categories, subcategories = db.subcategories, collections = db.collections }
    prioritySeen = {}
    priorityPayload = priorityBasePayload()
    prioritizeCursor()
    prioritizeScene()
end

-- Re-evaluate one FileID against the latest desired native snapshot. The payload itself is the
-- sorted membership authority, so edits arriving before an earlier ACK splice on top of that
-- still-pending state instead of losing one another by reverting to the last accepted revision.
function SelectionFilter.RefreshFileID(fileid, indices)
    local D = EditMode.Cat and EditMode.Cat.Data
    local fid = tonumber(fileid)
    if not incrementalReady or fullBuildActive or state.queued or folderMembershipPending
        or type(desiredPayload) ~= "string"
        or type(indices) ~= "table" or not fid or fid <= 0 or fid > 4294967295
        or fid ~= math.floor(fid) or not (D and D.IsReady and D.IsReady()) then
        return false
    end

    payloadCache, cacheOrder, cacheStamp = {}, {}, nil
    local db = healRules()
    local matches = collectionMatches(db, fid)
    if matches == nil then return false end
    local count = tonumber(D.GetCount and D.GetCount()) or 0
    local seen = {}
    for at = 1, #indices do
        local record = tonumber(indices[at])
        if not record or record ~= math.floor(record) or record < 1 or record > count then
            return false
        end
        if not seen[record] then
            seen[record] = true
            local recordFileID = D.Get(record)
            if tonumber(recordFileID) ~= fid then return false end
            local cat, sub = D.GetClass(record)
            if db.categories[cat] == true
                or (sub ~= nil and db.subcategories[cat]
                    and db.subcategories[cat][sub] == true) then
                matches = true
            end
        end
    end

    local present, position = payloadFind(desiredPayload, fid)
    if present == matches then return true end
    local byte = (position - 1) * 4
    if matches then
        desiredPayload = desiredPayload:sub(1, byte) .. littleEndian(fid)
            .. desiredPayload:sub(byte + 1)
    else
        desiredPayload = desiredPayload:sub(1, byte) .. desiredPayload:sub(byte + 5)
    end

    state.token = state.token + 1
    setStatus(STATUS_UPDATING)
    if not incrementalQueued then
        incrementalQueued = true
        C_Timer.After(0, function()
            incrementalQueued = false
            if not incrementalReady or fullBuildActive or state.queued
                or type(desiredPayload) ~= "string" then return end
            local token = state.token
            publishPayload(token, desiredPayload, math.floor(#desiredPayload / 4))
        end)
    end
    return true
end

function SelectionFilter.RequestRebuild(reason)
    state.reason = reason
    -- A burst of changes is timed from its first one, until a complete snapshot is accepted.
    if not fullBuildActive and not state.queued then state.requestedAt = GetTime and GetTime() or 0 end
    -- Cancel immediately, including when readiness prevents the next build from starting.
    state.token = state.token + 1
    fullBuildActive = false
    priorityPayload, priorityRules, prioritySeen = nil, nil, nil
    if state.queued then return end
    incrementalReady = false
    state.queued = true
    C_Timer.After(0, function()
        state.queued = false
        local ok, err = pcall(beginBuild)
        if not ok then failBuild(state.token, err) end
    end)
end

local function mutate(fn)
    local db = healRules()
    fn(db)
    healRules()
    invalidateLayoutCount()
    setStatus(state.status)
    SelectionFilter.RefreshRows()
    SelectionFilter.RequestRebuild("rules")
end

local function setCategory(cat, on)
    mutate(function(db) db.categories[cat] = on and true or nil end)
end
local function setSubcategory(cat, sub, on)
    mutate(function(db)
        local values = db.subcategories[cat]
        if on then
            if type(values) ~= "table" then values = {}; db.subcategories[cat] = values end
            values[sub] = true
        elseif values then
            values[sub] = nil
            if not next(values) then db.subcategories[cat] = nil end
        end
    end)
end
local function setCollection(id, on)
    mutate(function(db) db.collections[tostring(id)] = on and true or nil end)
end

function SelectionFilter.IgnoreAll()
    mutate(function(db)
        local T, C = EditMode.Cat.Taxonomy, EditMode.Cat.Collections
        wipe(db.categories); wipe(db.subcategories); wipe(db.collections)
        for _, entry in ipairs(T and T.Categories and T.Categories() or {}) do
            if entry.id ~= T.ALL and entry.assignable ~= false then db.categories[entry.id] = true end
        end
        for _, row in ipairs(C and C.Flatten and C.Flatten() or {}) do
            if row.id ~= nil then db.collections[tostring(row.id)] = true end
        end
    end)
end

function SelectionFilter.ClearIgnored()
    mutate(function(db)
        wipe(db.categories); wipe(db.subcategories); wipe(db.collections)
    end)
end

local CHECKBOX_ART = EditMode.MEDIA .. "housing-options-checkbox.blp"

local function Crop(texture, file, sheetW, sheetH, left, top, right, bottom)
    texture:SetTexture(file)
    texture:SetTexCoord(left / sheetW, right / sheetW, top / sheetH, bottom / sheetH)
end

local function SetTooltipBackdrop(frame, r, g, b, a)
    frame:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    frame:SetBackdropColor(r, g, b, a)
    frame:SetBackdropBorderColor(0.55, 0.43, 0.23, 1)
end

-- Match the Options and Snapping window chrome: a tiled dark body beneath a compact
-- wood header, framed by the same inset gold and brown rules.
local function CreateOptionsChrome(parent)
    local body = parent:CreateTexture(nil, "BACKGROUND", nil, 0)
    body:SetAllPoints()
    body:SetTexture(EditMode.MEDIA .. "catalogue/panel-bg-tile.tga", "REPEAT", "REPEAT")
    body:SetHorizTile(true)
    body:SetVertTile(true)
    body:SetVertexColor(0.45, 0.45, 0.45)
    body:SetAlpha(0.75)

    local header = parent:CreateTexture(nil, "BACKGROUND", nil, 2)
    header:SetTexture(EditMode.MEDIA .. "catalogue/nav-bg-primary-h.tga", "REPEAT", "CLAMP")
    header:SetHorizTile(true)
    header:SetVertTile(false)
    header:SetPoint("TOPLEFT", 2, -2)
    header:SetPoint("TOPRIGHT", -2, -2)
    header:SetHeight(29)

    local top = parent:CreateTexture(nil, "BORDER")
    top:SetColorTexture(0.72, 0.48, 0.16, 0.9)
    top:SetHeight(1)
    top:SetPoint("TOPLEFT", 2, -1)
    top:SetPoint("TOPRIGHT", -2, -1)

    local bottom = parent:CreateTexture(nil, "BORDER")
    bottom:SetColorTexture(0.32, 0.20, 0.07, 0.95)
    bottom:SetHeight(2)
    bottom:SetPoint("BOTTOMLEFT", 2, 1)
    bottom:SetPoint("BOTTOMRIGHT", -2, 1)

    local left = parent:CreateTexture(nil, "BORDER")
    left:SetColorTexture(0.40, 0.26, 0.09, 0.95)
    left:SetWidth(2)
    left:SetPoint("TOPLEFT", 1, -2)
    left:SetPoint("BOTTOMLEFT", 1, 2)

    local right = parent:CreateTexture(nil, "BORDER")
    right:SetColorTexture(0.40, 0.26, 0.09, 0.95)
    right:SetWidth(2)
    right:SetPoint("TOPRIGHT", -1, -2)
    right:SetPoint("BOTTOMRIGHT", -1, 2)

    local headerRule = parent:CreateTexture(nil, "BORDER")
    headerRule:SetColorTexture(0, 0, 0, 0.7)
    headerRule:SetHeight(1)
    headerRule:SetPoint("TOPLEFT", 4, -31)
    headerRule:SetPoint("TOPRIGHT", -4, -31)
end

local function actionButton(parent, text, width)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 24)
    b:SetText(text)
    return b
end

local checkUsed, labelUsed = 0, 0
local function checkRow(parent, y, label, checked, depth, onClick, inherited)
    checkUsed = checkUsed + 1
    local row = checkPool[checkUsed]
    if not row then
        row = CreateFrame("CheckButton", nil, parent)
        row:SetSize(342, 29)
        row:SetNormalTexture(CHECKBOX_ART)
        local normal = row:GetNormalTexture()
        normal:ClearAllPoints(); normal:SetSize(30, 29); normal:SetPoint("LEFT")
        Crop(normal, CHECKBOX_ART, 64, 64, 1, 1, 31, 30)
        row:SetPushedTexture(CHECKBOX_ART)
        local pushed = row:GetPushedTexture()
        pushed:ClearAllPoints(); pushed:SetSize(30, 29); pushed:SetPoint("LEFT")
        Crop(pushed, CHECKBOX_ART, 64, 64, 1, 1, 31, 30)
        row:SetHighlightTexture(CHECKBOX_ART, "ADD")
        local highlight = row:GetHighlightTexture()
        highlight:ClearAllPoints(); highlight:SetSize(30, 29); highlight:SetPoint("LEFT")
        Crop(highlight, CHECKBOX_ART, 64, 64, 1, 1, 31, 30)
        highlight:SetAlpha(0.35)
        row:SetCheckedTexture(CHECKBOX_ART)
        local checkedTexture = row:GetCheckedTexture()
        checkedTexture:ClearAllPoints(); checkedTexture:SetSize(30, 29); checkedTexture:SetPoint("LEFT")
        Crop(checkedTexture, CHECKBOX_ART, 64, 64, 1, 32, 31, 61)

        local text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        text:SetPoint("LEFT", row, "LEFT", 34, 1); text:SetPoint("RIGHT", row, "RIGHT", -2, 1)
        text:SetJustifyH("LEFT")
        row.Label = text
        row:SetScript("OnClick", function(self)
            if self.OnSelectionFilterClick then self.OnSelectionFilterClick(self:GetChecked() and true or false) end
        end)
        checkPool[checkUsed] = row
    end
    row:SetWidth(math.max(120, 342 - depth * 18))
    row:ClearAllPoints(); row:SetPoint("TOPLEFT", 8 + depth * 18, y); row:Show()
    row:SetChecked(checked and true or false)
    if inherited then
        row:Disable()
        row:GetNormalTexture():SetVertexColor(0.55, 0.55, 0.55)
        row:GetPushedTexture():SetVertexColor(0.55, 0.55, 0.55)
        row:GetCheckedTexture():SetVertexColor(0.72, 0.72, 0.72)
        row.Label:SetText(tostring(label) .. " |cff888888(inherited)|r")
    else
        row:Enable()
        row:GetNormalTexture():SetVertexColor(1, 1, 1)
        row:GetPushedTexture():SetVertexColor(1, 1, 1)
        row:GetCheckedTexture():SetVertexColor(1, 1, 1)
        row.Label:SetText(label)
    end
    row.OnSelectionFilterClick = onClick
    return row
end

local function pooledLabel(parent, y, text, font)
    labelUsed = labelUsed + 1
    local label = labelPool[labelUsed]
    if not label then
        label = parent:CreateFontString(nil, "OVERLAY")
        local rule = parent:CreateTexture(nil, "ARTWORK")
        rule:SetColorTexture(0.72, 0.54, 0.24, 0.36)
        rule:SetHeight(1)
        label.Rule = rule
        labelPool[labelUsed] = label
    end
    label:ClearAllPoints(); label:SetPoint("TOPLEFT", 8, y)
    if font == GameFontNormal then
        label:SetFontObject(GameFontNormalLarge)
        label:SetTextColor(1, 0.82, 0)
        label.Rule:ClearAllPoints()
        label.Rule:SetPoint("LEFT", label, "RIGHT", 12, 0)
        label.Rule:SetPoint("RIGHT", parent, "RIGHT", -8, 0)
        label.Rule:Show()
    else
        label:SetFontObject(font)
        label.Rule:Hide()
    end
    label:SetText(text); label:Show()
end

function SelectionFilter.RefreshRows()
    if not content then return end
    for i = 1, #checkPool do checkPool[i]:Hide() end
    for i = 1, #labelPool do
        labelPool[i]:Hide()
        if labelPool[i].Rule then labelPool[i].Rule:Hide() end
    end
    checkUsed, labelUsed = 0, 0
    local db, T, C = healRules(), EditMode.Cat.Taxonomy, EditMode.Cat.Collections
    local y = -8
    pooledLabel(content, y, "Baseline categories", GameFontNormal); y = y - 25
    for _, entry in ipairs(T and T.Categories and T.Categories() or {}) do
        if entry.id ~= T.ALL and entry.assignable ~= false then
            local catID = entry.id
            checkRow(content, y, entry.name or catID, db.categories[catID], 0,
                function(on) setCategory(catID, on) end)
            y = y - 29
            for _, sub in ipairs(T.Subcategories and T.Subcategories(catID) or {}) do
                local subID = sub.id
                local inherited = db.categories[catID] == true
                checkRow(content, y, sub.name or sub.id,
                    inherited or (db.subcategories[catID] and db.subcategories[catID][subID]), 1,
                    function(on) setSubcategory(catID, subID, on) end, inherited)
                y = y - 29
            end
        end
    end
    y = y - 8; pooledLabel(content, y, "Collections", GameFontNormal); y = y - 25
    local collectionRows = C and C.Flatten and C.Flatten() or {}
    if #collectionRows == 0 then
        pooledLabel(content, y, "No collections yet", GameFontDisableSmall); y = y - 23
    else
        for _, item in ipairs(collectionRows) do
            local id = item.id
            local inherited = false
            if C and type(C.GetPath) == "function" then
                local ok, path = pcall(C.GetPath, id)
                if ok and type(path) == "table" then
                    for p = 1, #path - 1 do
                        if db.collections[tostring(path[p])] then inherited = true; break end
                    end
                end
            end
            checkRow(content, y, item.name or tostring(id),
                inherited or db.collections[tostring(id)], tonumber(item.depth) or 0,
                function(on) setCollection(id, on) end, inherited)
            y = y - 29
        end
    end
    content:SetHeight(math.max(1, -y + 8))
    setStatus(state.status, state.detail)
end

local function createUI()
    if panel then return end
    local bar = _G.EpsilonEditModeEditBar
    if not bar then return end

    button = CreateFrame("CheckButton", "EpsilonEditModeSelectionFilterButton", bar, "BackdropTemplate")
    button:SetSize(64, 38)
    -- The owner also contains the elevated Shift-mode row. Anchor to the centre of
    -- the visible 96px shelf instead of the taller owner's vertical midpoint.
    -- Keep the pair clear of the centered tool row, with Edit Group on Selection's left.
    local groupButton = _G.EpsilonEditModeGroupButton
    button:SetPoint("LEFT", bar, "BOTTOMLEFT", 8, 48)
    if groupButton then
        groupButton:ClearAllPoints()
        groupButton:SetPoint("RIGHT", button, "LEFT", -6, 0)
    end
    SetTooltipBackdrop(button, 0.055, 0.05, 0.04, 0.96)
    button:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    local active = button:CreateTexture(nil, "BACKGROUND")
    active:SetColorTexture(0.45, 0.28, 0.06, 0.62); active:SetPoint("TOPLEFT", 4, -4)
    active:SetPoint("BOTTOMRIGHT", -4, 4); active:Hide(); button.ActiveFill = active
    local label = button:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("CENTER"); label:SetText("Selection"); label:SetScale(0.8)
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Ignore for picking", 1, 1, 1)
        GameTooltip:AddLine("Choose catalogue categories or collections the world picker should pass through.",
            0.8, 0.8, 0.8, true)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)

    panel = CreateFrame("Frame", "EpsilonEditModeSelectionFilterPanel", UIParent, "BackdropTemplate")
    panel:SetSize(430, math.min(500, math.max(320, UIParent:GetHeight() - 120)))
    panel:SetPoint("BOTTOMRIGHT", button, "TOPLEFT", 0, 8)
    panel:SetClampedToScreen(true); panel:SetFrameStrata("DIALOG"); panel:EnableMouse(true)
    CreateOptionsChrome(panel)
    panel:Hide()

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    title:SetPoint("TOP", 0, -10); title:SetText("Ignore for Picking")
    local close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    close:SetSize(32, 32); close:SetPoint("TOPRIGHT", -1, 1)
    close:SetScript("OnClick", function() panel:Hide() end)

    local all = actionButton(panel, "Ignore all", 92); all:SetPoint("TOPLEFT", 22, -44)
    all:SetScript("OnClick", SelectionFilter.IgnoreAll)
    local clear = actionButton(panel, "Clear ignored", 104); clear:SetPoint("LEFT", all, "RIGHT", 8, 0)
    clear:SetScript("OnClick", SelectionFilter.ClearIgnored)
    statusText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    statusText:SetPoint("TOPLEFT", 22, -77); statusText:SetPoint("TOPRIGHT", -22, -77)
    statusText:SetJustifyH("LEFT")

    local scrollWell = CreateFrame("Frame", nil, panel, "BackdropTemplate")
    scrollWell:SetPoint("TOPLEFT", 16, -101); scrollWell:SetPoint("BOTTOMRIGHT", -16, 12)
    scrollWell:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    scrollWell:SetBackdropColor(0.025, 0.020, 0.016, 0.72)
    scrollWell:SetBackdropBorderColor(0.38, 0.30, 0.17, 0.85)

    local scroll = CreateFrame("ScrollFrame", nil, scrollWell, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 8, -7); scroll:SetPoint("BOTTOMRIGHT", -28, 7)
    content = CreateFrame("Frame", nil, scroll); content:SetWidth(354); content:SetHeight(1)
    scroll:SetScrollChild(content)
    panel:SetScript("OnShow", function()
        local snappingPanel = _G.EpsilonEditModeSnappingPanel
        if snappingPanel then snappingPanel:Hide() end
        button:SetChecked(true)
        SelectionFilter.RefreshRows()
    end)
    panel:SetScript("OnHide", function() button:SetChecked(false) end)
    button:SetScript("OnClick", function()
        if panel:IsShown() then panel:Hide() else panel:Show() end
    end)
    tinsert(UISpecialFrames, panel:GetName())
    SelectionFilter.RefreshRows()

    local watcher = CreateFrame("Frame")
    local elapsed, sceneElapsed = 0, 0
    watcher:SetScript("OnUpdate", function(_, delta)
        prioritizeCursor()
        elapsed = elapsed + (delta or 0)
        sceneElapsed = priorityRules and sceneElapsed + (delta or 0) or 0
        -- Objects that load in while a long build runs join it once a second.
        if sceneElapsed >= 1 then sceneElapsed = 0; prioritizeScene() end
        if elapsed < 0.25 then return end
        elapsed = 0
        reflectNativeStatus()
    end)
end

-- Share of the catalogue the running build has matched (0 to 0.99), or nil when none is running
-- or the runtime matches it in one step.
function SelectionFilter.GetProgress()
    if not fullBuildActive or (state.status ~= STATUS_UPDATING and state.status ~= STATUS_RECOVERING)
        or (state.scanTotal or 0) <= 0 or (state.scanned or 0) <= 0 then return nil end
    return math.max(0, math.min(0.99, state.scanned / state.scanTotal))
end

-- status, ignored count, last error, build progress, and whether the loaded objects nearest the
-- character already follow the rules being applied.
function SelectionFilter.GetState()
    return state.status, state.ignored, state.lastError, SelectionFilter.GetProgress(),
        fullBuildActive and state.sceneApplied or false
end
function SelectionFilter.GetRules() return healRules() end
function SelectionFilter.GetBlockUnselectable() return dbRoot().blockUnselectable == true end
function SelectionFilter.GetBlockWorld() return dbRoot().blockWorld == true end
local function publishOcclusion()
    local rules = dbRoot()
    _G.EPSILON_EDIT_MODE_PICKFILTER_BLOCK_UNSELECTABLE = rules.blockUnselectable == true and 1 or 0
    _G.EPSILON_EDIT_MODE_PICKFILTER_BLOCK_WORLD = rules.blockWorld == true and 1 or 0
end
function SelectionFilter.SetBlockUnselectable(value)
    dbRoot().blockUnselectable = value == true
    publishOcclusion()
end
function SelectionFilter.SetBlockWorld(value)
    dbRoot().blockWorld = value == true
    publishOcclusion()
end
function SelectionFilter.DockRows()
    healRules()
    local rows, T, C = {}, EditMode.Cat.Taxonomy, EditMode.Cat.Collections
    for _,entry in ipairs(T and T.Categories and T.Categories() or {}) do
        if entry.id~=T.ALL and entry.assignable~=false then
            local id=entry.id
            rows[#rows+1]={label=entry.name or id,get=function() return dbRoot().categories[id] end,
                set=function(value) setCategory(id,value) end}
            for _,sub in ipairs(T.Subcategories and T.Subcategories(id) or {}) do
                local sid=sub.id
                rows[#rows+1]={label="  "..(sub.name or sid),get=function()
                    local rules=dbRoot();return rules.categories[id] or (rules.subcategories[id] and rules.subcategories[id][sid])
                end,set=function(value) setSubcategory(id,sid,value) end}
            end
        end
    end
    for _,item in ipairs(C and C.Flatten and C.Flatten() or {}) do
        local id=item.id
        rows[#rows+1]={label="Collection: "..(item.name or tostring(id)),
            get=function()
                local rules=dbRoot()
                for _,ancestor in ipairs(C.GetPath and C.GetPath(id) or {id}) do
                    if rules.collections[tostring(ancestor)] then return true end
                end
                return rules.collections[tostring(id)]
            end,set=function(value) setCollection(id,value) end}
    end
    return rows
end

-- The layouts popover is a view of the existing skip rules, not a new filter policy.
function SelectionFilter.LayoutRows()
    healRules()
    local categories,collections={},{}
    local T,Side=EditMode.Cat.Taxonomy,EditMode.Cat.SidePanel
    for _,spec in ipairs(Side and Side.CategoryRows and Side.CategoryRows() or {}) do
        local cat,sub=spec.cat,spec.sub
        local entry=T and T.Get and T.Get(cat)
        if entry and cat~=T.ALL and entry.assignable~=false then
            categories[#categories+1]={id=spec.key,label=spec.name,icon=spec.icon,
                get=function()
                    local rules=dbRoot()
                    return rules.categories[cat] or (sub and (rules.subcategories[cat] or {})[sub])
                end,
                set=function(value)
                    if sub then
                        mutate(function(rules)
                            local values=rules.subcategories[cat] or {}
                            -- Editing a covered leaf expands a legacy parent rule without
                            -- changing the other leaves or rewriting rules merely on display.
                            if rules.categories[cat] and not value then
                                rules.categories[cat]=nil
                                for _,child in ipairs(T.Subcategories(cat)) do values[child.id]=true end
                            end
                            values[sub]=value and true or nil
                            rules.subcategories[cat]=next(values) and values or nil
                        end)
                    else setCategory(cat,value) end
                end}
        end
    end
    local C=EditMode.Cat and EditMode.Cat.Collections
    for _,item in ipairs(C and C.Flatten and C.Flatten() or {}) do
        local id=item.id
        local function covered()
            local path=C.GetPath and C.GetPath(id) or {id}
            for i=1,#(path or {})-1 do
                if dbRoot().collections[tostring(path[i])] then
                    local parent=C.Get and C.Get(path[i])
                    return parent and parent.name or tostring(path[i])
                end
            end
        end
        collections[#collections+1]={id=id,label=item.name or tostring(id),depth=tonumber(item.depth) or 0,
            expandable=item.expandable,patch=C.IsPatch and C.IsPatch(id) or false,covered=covered,
            get=function() return covered()~=nil or dbRoot().collections[tostring(id)]==true end,
            set=function(value) if not covered() then setCollection(id,value) end end}
    end
    return categories,collections
end
-- The bar chip asks for this count every refresh. Rebuilding every row to print one number is
-- reserved for rule, collection and catalogue changes; the lifetime bounds any unannounced change.
function SelectionFilter.LayoutCount(categories,collections)
    local now=GetTime and GetTime() or 0
    if not categories then
        if layoutCount and layoutCountRoot==savedRoot() and now-layoutCountAt<LAYOUT_COUNT_LIFETIME then return layoutCount end
        categories,collections=SelectionFilter.LayoutRows()
    end
    local count=0
    for _,row in ipairs(categories) do if row.get() then count=count+1 end end
    for _,row in ipairs(collections) do if row.get() and not row.covered() then count=count+1 end end
    layoutCount,layoutCountAt,layoutCountRoot=count,now,savedRoot()
    return count
end

local function finishPendingFolderMembership()
    if not folderMembershipPending then return end
    folderMembershipPending = false
    SelectionFilter.RequestRebuild("folder-membership-ready")
end

local function startPendingFolderMembership(C, action)
    if not (C and type(C.RebuildFolderMembership) == "function") then return false end
    local ok, started = pcall(C.RebuildFolderMembership, { action = action },
        finishPendingFolderMembership)
    return ok and started ~= false
end

local function nativeFolderSidecarPending()
    -- Without the runtime there is no hidden sidecar producer, so retain the paced Lua fallback.
    local status = rawget(_G, "EpsilonEditMode_CatalogueCacheFolderStatus")
    if type(status) ~= "function" then return false end
    local ok, value = pcall(status)
    return ok and tonumber(value) ~= 1
end

EditMode.Cat.On("DATA_READY", function()
    invalidateLayoutCount()
    local C = EditMode.Cat and EditMode.Cat.Collections
    local rules = healRules()
    local needsCollections = next(rules.collections) ~= nil
    if needsCollections and C and type(C.HasFolderRules) == "function" then
        local ok, pending = pcall(C.HasFolderRules)
        if ok and pending then
            folderMembershipPending = true
            -- While hidden, Wiring creates a missing native sidecar in one background walk. Wait
            -- for that topology instead of racing it with a second full Lua membership scan.
            if not nativeFolderSidecarPending() then
                startPendingFolderMembership(C, "selection-filter-data-ready")
            end
            return
        end
    end
    folderMembershipPending = false
    SelectionFilter.RequestRebuild("catalogue-ready")
end)
EditMode.Cat.On("FOLDERS_READY", function()
    invalidateLayoutCount()
    if not folderMembershipPending then return end
    local C = EditMode.Cat and EditMode.Cat.Collections
    local rules = healRules()
    if next(rules.collections) == nil or not C or type(C.HasFolderRules) ~= "function" then
        finishPendingFolderMembership()
        return
    end
    local ok, hasRules = pcall(C.HasFolderRules)
    if not ok or not hasRules then
        finishPendingFolderMembership()
        return
    end
    startPendingFolderMembership(C, "selection-filter-folders-ready")
end)
EditMode.Cat.On("COLLECTIONS_CHANGED", function(reason, _, _, details)
    invalidateLayoutCount()
    if reason == "folder-membership" then
        folderMembershipPending = false
    elseif reason == "structure" and type(details) == "table" and details.action == "import"
        and (tonumber(details.folders) or 0) > 0 then
        -- Import starts RebuildFolderMembership before announcing its new structure. Do not
        -- publish the bootstrap's direct-only effective set while folder rules are resolving.
        local D = EditMode.Cat and EditMode.Cat.Data
        local ready = D and D.IsReady and D.IsReady()
        local count = ready and D.GetCount and (tonumber(D.GetCount()) or 0) or 0
        if not ready or count > 0 then
            folderMembershipPending = true
            healRules(); SelectionFilter.RefreshRows()
            SelectionFilter.RequestRebuild("folder-membership-pending")
            return
        end
    end
    healRules(); SelectionFilter.RefreshRows(); SelectionFilter.RequestRebuild("collections")
end)
-- The category taxonomy settles with classification; the chip count follows it.
EditMode.Cat.On("CLASSIFICATION_READY", invalidateLayoutCount)
EditMode.RegisterEditModeCallback(nil, function()
    if panel then panel:Hide() end
end)
-- Specs that load this file alone give it only RegisterLoginCallback.
local whenAwake = EditMode.WhenAwake or EditMode.RegisterLoginCallback
whenAwake(function()
    invalidateLayoutCount()
    local rules = healRules()
    publishOcclusion()
    local C = EditMode.Cat and EditMode.Cat.Collections
    if next(rules.collections) ~= nil and C and type(C.HasFolderRules) == "function" then
        local ok, hasRules = pcall(C.HasFolderRules)
        folderMembershipPending = ok and hasRules and true or false
    end
    createUI()
    SelectionFilter.RequestRebuild("login")
end)
