local ADDON, EditMode = ...
-- Object index over the Edit Mode runtime's resident catalogue. The runtime harvests Epsilon's
-- client-side GameObjectDisplayInfo table (GODI) into its native object cache; this module binds
-- to that snapshot, classifies it into the native view (persisted across FrameXML reloads) and
-- serves rows to the Catalogue. The Catalogue needs the runtime: without its catalogue API the
-- index publishes empty.
--
-- GODI is 0-INDEXED and returns one table per record with named keys (fileid/displayid/name,
-- as Epsilon_Viewer reads them); catalogue rows are 1-indexed. displayid arrives already
-- negated, which is exactly what `gobject spawn` wants, so its sign is never touched here.
--
-- Nothing persisted is phase-dependent -- fileid/displayid/name/order only, no guids, no
-- coordinates -- so the cache needs no phase stamping and survives hops untouched. Patch
-- metadata revisions invalidate derived classification; friendly replacement names remain
-- small read-time overlays below.

local Data = {}

Data.VERSION = 4          -- native binary schema; v4 adds the durable native folder placement
local CATALOGUE_SOURCE_FDID = 23200000

local Classifier = assert(EditMode.Cat.Classifier, "Classifier must load before Data")
Data.FLAG_WMO, Data.FLAG_BLACKLIST, Data.FLAG_M2 =
    Classifier.FLAG_WMO, Classifier.FLAG_BLACKLIST, Classifier.FLAG_M2

-- Work owns the shared frame budget. The old cadence remains a compatibility fallback
-- when this module is loaded without Work; row limits are only secondary safety caps.
local BACKGROUND_DELAY = 0.03
local PERSIST_BG,  PERSIST_FG  = 2000, 8000
local CLASSIFY_BG, CLASSIFY_FG = 700,  4000   -- 8000 measured 37-43ms: never use it

-- State -----------------------------------------------------------------------------------
local ORDER = {}                            -- GetNameOrder's lazy copy of the native name order
local CAT, SUB, FLG = {}, {}, {}            -- edited rows not yet published to the native view
-- Shown names (patch labels, then listfile file names) remain a read-time overlay on the
-- native GODI corpus.
local shownName = Classifier.DisplayName
local count, ready, building, degraded = 0, false, false, false
local nativeBacked = false                  -- native snapshot remains authoritative across /reload
local sourceKey                             -- the native object index's descriptor, as text
local topologyHash
local viewToken, persistToken = 0, 0
local dirtyViewIndices = {}
local restartSplitView
local writePollToken = 0
local nativeDerivedDirty = false            -- assignment edits retire native CAT/SUB/folder counts
-- Session-only visibility, never part of classification, topology or disk cache identity.
local unavailableFiles, unavailableChunks, availabilityKey = {}, {}, "legacy"
local classificationRevision = 0            -- invalidates off-side derived-count passes on edits
local nativeMemoIndex, nativeMemo = nil, nil
local B_ORDER, B_F, B_D, B_N, B_SN, B_CAT, B_SUB, B_FLG, B_BLOCK, B_PATH =
    {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
local B_RECORDS = {}
local token = 0                             -- bumped per pass; stale chunk callbacks no-op
local foreground = false
-- Only remember rows already read by catalogue consumers. Reuse a fixed-size ring so a search
-- cannot recreate the resident native corpus in Lua or allocate a new record for every match.
-- Keep the ring well below a power of two: Lua 5.1 never reuses an evicted key's node, so 512
-- live keys in a 512-node hash part rehash the table on almost every new row of a corpus walk.
local SPAWN_MODEL_MEMO_LIMIT = 384
local spawnModelMemo, spawnModelSlots, spawnModelNext = {}, {}, 1
local spawnModelGeneration = token

local function resetSpawnModelMemo()
    spawnModelMemo, spawnModelSlots, spawnModelNext = {}, {}, 1
    spawnModelGeneration = token
end

local function rememberSpawnModel(i, fileid, displayid, rawName)
    if not ready or not displayid or displayid >= 0 or displayid < -2147483648
        or displayid ~= math.floor(displayid) or not fileid or fileid <= 0
        or fileid > 4294967295 or fileid ~= math.floor(fileid) then return end
    if spawnModelGeneration ~= token then resetSpawnModelMemo() end
    local row = spawnModelMemo[displayid]
    if row then
        if row.index ~= i or row.fileid ~= fileid or row.name ~= rawName then
            row.ambiguous = true
        end
        return
    end
    row = spawnModelSlots[spawnModelNext]
    if row then spawnModelMemo[row.displayid] = nil
    else row = {}; spawnModelSlots[spawnModelNext] = row end
    row.index, row.fileid, row.displayid, row.name, row.ambiguous =
        i, fileid, displayid, rawName, false
    spawnModelMemo[displayid] = row
    spawnModelNext = spawnModelNext % SPAWN_MODEL_MEMO_LIMIT + 1
end

-- Distribution-time denylist. Paste tested IDs here as positive GameObjectDisplayInfo IDs.
local HARDCODED_UNSPAWNABLE_DISPLAY_IDS = {
    -- [44036] = true,
    -- Epsilon's emptywmo_9hu_human_house01: its record is disabled on live, so our copy (419443) is the one listed.
    [329000] = true,
    -- Our second rows for files Epsilon already lists (its display in brackets), dropped from the live content.
    [400000] = true,    -- 10xp_collision01 (243860)
    [400001] = true,    -- 10xp_collision02 (243862)
    [400002] = true,    -- 10xp_collision03 (243861)
    [400619] = true,    -- 10hu_tradingpoststable01 (243864)
    [400645] = true,    -- 10or_tradingpoststable01 (243863)
}

local function displayIDKey(value)
    local id = tonumber(value)
    if not id or id == 0 then return nil end
    return math.floor(math.abs(id))
end

local function budget(background, active)
    return foreground and active or background
end

local function schedule(callback, background)
    local Work = EditMode.Cat.Work
    if Work and Work.Schedule then Work.Schedule(callback, background); return end
    C_Timer.After((foreground and not background) and 0 or BACKGROUND_DELAY, callback)
end

-- Build statistics: was this login a cache hit, and what did the build cost. Read-only, never
-- persisted.
Data.stats = { cacheHit = false, buildMs = 0, sortMs = 0, cacheReason = "" }

-- Per-STEP cost. debugprofilestop is the right clock for "how long did this chunk take", but it
-- is a shared profiler: anything (Blizzard code, another addon) may call debugprofilestart and
-- rebase it, so it must never be used across frames.
local function now()
    if type(debugprofilestop) == "function" then return debugprofilestop() end
    return GetTime() * 1000
end

-- WALL clock, for durations that span frames. The build reported -228.6ms in a real dump: it
-- measured t0 with the shared profiler and finished after something else had reset it. GetTime
-- is monotonic for the session, and the clamp keeps a nonsense value out of the instrument even
-- if it ever stops being.
local function wall()
    return (GetTime() or 0) * 1000
end

-- Powers of two only: cheaper than pulling in a bit library and reads the same.
local function hasFlag(v, f) return v ~= nil and (v % (f + f)) >= f end

-- GODI access -----------------------------------------------------------------------------
local function godiReady()
    return C_Epsilon and type(C_Epsilon.GODI_Count) == "function"
        and type(C_Epsilon.GODI_Get) == "function"
end

local function godiCount()
    local ok, n = pcall(C_Epsilon.GODI_Count)
    return (ok and tonumber(n)) or 0
end

-- GODI_Get raises a Lua error (it does not return nil) on an out-of-range index, so every
-- read is pcall'd. A failed record still consumes its slot: the arrays must stay the same
-- length and the same alignment or every downstream lookup silently reads a neighbour.
local function godiRow(i)
    local ok, r = pcall(C_Epsilon.GODI_Get, i)
    if not ok or type(r) ~= "table" then return 0, 0, "" end
    return tonumber(r.fileid or r[1]) or 0,
           tonumber(r.displayid or r[2]) or 0,
           tostring(r.name or r[3] or "")
end

-- Cache validation ------------------------------------------------------------------------
-- Content fingerprint: fileid+displayid of GODI records 0, floor(N/2), N-1, re-read live.
local function makeProbe(n)
    local f0, d0 = godiRow(0)
    local f1, d1 = godiRow(math.floor(n / 2))
    local f2, d2 = godiRow(n - 1)
    return { f0, d0, f1, d1, f2, d2 }
end

-- The runtime registers its whole catalogue API together, so one function stands for all of it.
local function nativeApiReady()
    return type(EpsilonEditMode_CatalogueObjectsInfo) == "function"
end

local function descriptorArgs(desc)
    return desc.schema, desc.count, desc.clientBuild, desc.interface,
        desc.nameSourceSize, desc.nameSourceHash,
        desc.godiSourceSize, desc.godiSourceHash,
        desc.classifierHash,
        desc.probe[1], desc.probe[2], desc.probe[3],
        desc.probe[4], desc.probe[5], desc.probe[6]
end

-- Keep the runtime descriptor separate from the semantic identity implementation.
local function classifierSignature()
    local hash
    hash, topologyHash = EditMode.Cat.CacheIdentity.Signature()
    return hash
end

-- FDID 23200000 is the effective FileDataID-to-name source already consumed by Epsilon's GODI
-- provider; FDID 1266277 is GameObjectDisplayInfo. Their resolved payload digests are the exact
-- identity of the two file-backed inputs, so equal-size edits cannot silently reuse stale data.
-- Count plus three live ordinal tuples remain a cheap independent guard. Patch packages and
-- replacement-model manifests are intentionally not inspected.
local function makeDescriptor(n)
    local viewHash = classifierSignature()
    if not viewHash then return nil, "classifier identity unavailable" end
    local ok, nameBytes, nameHash, godiBytes, godiHash =
        pcall(EpsilonEditMode_CatalogueSourceIdentity, CATALOGUE_SOURCE_FDID, 1266277)
    nameBytes, godiBytes = tonumber(nameBytes), tonumber(godiBytes)
    if not ok or not nameBytes or nameBytes <= 0 or type(nameHash) ~= "string" or #nameHash ~= 64
        or not godiBytes or godiBytes <= 0 or type(godiHash) ~= "string" or #godiHash ~= 64 then
        return nil, "source identity unavailable"
    end
    local clientBuild, interface = "", 0
    if type(GetBuildInfo) == "function" then
        local buildOk, _, build, _, toc = pcall(GetBuildInfo)
        if buildOk then clientBuild, interface = tonumber(build) or 0, tonumber(toc) or 0 end
    end
    local desc = {
        schema = Data.VERSION,
        count = n,
        clientBuild = clientBuild,
        interface = interface,
        nameSourceSize = nameBytes,
        nameSourceHash = nameHash,
        godiSourceSize = godiBytes,
        godiSourceHash = godiHash,
        classifierHash = viewHash,
        probe = makeProbe(n),
    }
    Data.stats.sourceSize = nameBytes
    Data.stats.godiSourceSize = godiBytes
    return desc
end

-- The native object cache remains resident in the DLL when FrameXML reloads. Keep only one row
-- in Lua so the public facade can service Cell/Spawn/Searcher without recreating 170k parallel
-- arrays. Consecutive getters for the same row share this memoized bridge call.
local function storedRow(i)
    if not nativeBacked then return nil end
    if B_F[i] ~= nil then
        local sub = B_SUB[i]
        if sub == "" then sub = nil end
        return B_F[i], B_D[i], B_N[i], B_SN[i], B_CAT[i], sub, B_FLG[i], B_PATH[i]
    end
    if nativeMemoIndex == i then
        local r = nativeMemo
        return r[1], r[2], r[3], r[4], r[5], r[6] or nil, r[7], r[8]
    end
    local ok, fileid, displayid, rawName, searchName, cat, sub, flags, folderPath =
        pcall(EpsilonEditMode_CatalogueCacheRead, i)
    if not ok or not tonumber(fileid) or not tonumber(displayid)
        or type(rawName) ~= "string" or type(searchName) ~= "string"
        or type(cat) ~= "string" or type(sub) ~= "string"
        or not tonumber(flags) or type(folderPath) ~= "string" then
        Data.stats.cacheReason = "native point read failed"
        return nil
    end
    if sub == "" then sub = nil end
    nativeMemoIndex = i
    nativeMemo = { tonumber(fileid), tonumber(displayid), rawName, searchName,
        cat, sub or false, tonumber(flags), folderPath }
    local r = nativeMemo
    return r[1], r[2], r[3], r[4], r[5], r[6] or nil, r[7], r[8]
end

local function clearBatch()
    for position in pairs(B_ORDER) do B_ORDER[position] = nil end
    for n = 1, #B_RECORDS do
        local i = B_RECORDS[n]
        B_F[i], B_D[i], B_N[i], B_SN[i], B_CAT[i], B_SUB[i], B_FLG[i], B_BLOCK[i], B_PATH[i] =
            nil, nil, nil, nil, nil, nil, nil, nil, nil
    end
    B_RECORDS = {}
end

-- Classification --------------------------------------------------------------------------
local function classifyOne(i, A, outCat, outSub, outFlags)
    outCat, outSub, outFlags = outCat or CAT, outSub or SUB, outFlags or FLG
    local fileid, _, _, searchName = storedRow(i)
    outCat[i], outSub[i], outFlags[i] = Classifier.Classify(fileid, searchName, A)
end

-- Model availability ----------------------------------------------------------------------
-- Which rows' model files the game can load: a patch or the CDN lists them. Checking means a
-- walk over every row, so the result is saved with the Catalogue (availability) under the object
-- index's identity and the patch revision. A login or /reload with a saved result publishes it at
-- once and checks again in the background; only a different answer republishes the listing.
-- availabilityKey names the set of unavailable files itself, so what is derived from it (search
-- recall, the saved expansion sort) stays valid across game starts while that set is unchanged.
local AVAILABILITY_SAVED = "availability-saved-v1"
local AVAILABILITY_RETRIES = 3
-- A background check takes its slices only while no other Catalogue work is queued, so it never
-- slows a listing that is still loading; past this many seconds of waiting it stops waiting.
local AVAILABILITY_IDLE_POLL, AVAILABILITY_IDLE_LIMIT = 0.25, 120
local GAP_DIGITS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_"
local GAP_DIGIT, GAP_VALUE = {}, {}
for at = 1, #GAP_DIGITS do
    GAP_DIGIT[at - 1] = GAP_DIGITS:sub(at, at)
    GAP_VALUE[GAP_DIGITS:byte(at)] = at - 1
end

-- Sorted FileDataIDs as the gaps between them in base-64 digits, five bits each, lowest first,
-- with digits from 32 up continuing the number (as Expansions saves its sort).
local function encodeFiles(missing)
    local ids = {}
    for fid in pairs(missing) do ids[#ids + 1] = fid end
    table.sort(ids)
    local out, last = {}, 0
    for at = 1, #ids do
        local gap = ids[at] - last
        last = ids[at]
        repeat
            local low = gap % 32
            gap = (gap - low) / 32
            out[#out + 1] = GAP_DIGIT[gap > 0 and low + 32 or low]
        until gap == 0
    end
    return table.concat(out), #ids
end

local function decodeFiles(text, expected)
    local files, chunks, chunk, n = {}, {}, nil, 0
    local value, scale, last = 0, 1, 0
    local byte = string.byte
    for i = 1, #text do
        local digit = GAP_VALUE[byte(text, i)]
        if not digit then return nil end
        if digit >= 32 then
            value, scale = value + (digit - 32) * scale, scale * 32
        else
            last, value, scale = last + value + digit * scale, 0, 1
            if files[last] then return nil end
            files[last], n = true, n + 1
            if not chunk or #chunk >= 128 then chunk = {}; chunks[#chunks + 1] = chunk end
            chunk[#chunk + 1] = last
        end
    end
    if scale ~= 1 or n ~= expected then return nil end
    return files, chunks
end

local function availabilityDigest(encoded, files)
    local ok, hash = pcall(EpsilonEditMode_CatalogueCacheHashView, "catalogue-availability-v2\n" .. encoded)
    if not ok or type(hash) ~= "string" or #hash ~= 64 then return nil end
    return "availability-v2:" .. tostring(files) .. ":" .. hash
end

local function savedAvailabilityKey()
    if not sourceKey then return nil end
    local patch = EditMode.Cat.PatchData
    return AVAILABILITY_SAVED .. "\n" .. sourceKey .. "\n" .. tostring(patch and patch.GetRevision and patch.GetRevision())
end

local function readSavedAvailability()
    local db = EditMode.db
    local saved = type(db) == "table" and db.availability
    local key = savedAvailabilityKey()
    if type(saved) ~= "table" or not key or saved.key ~= key or type(saved.files) ~= "string"
        or type(saved.count) ~= "number" or type(saved.rows) ~= "number"
        or type(saved.digest) ~= "string" then return nil end
    local files, chunks = decodeFiles(saved.files, saved.count)
    if not files or availabilityDigest(saved.files, saved.count) ~= saved.digest then return nil end
    return { files = files, chunks = chunks, count = saved.count, rows = saved.rows, digest = saved.digest }
end

local function saveAvailability(encoded, files, rows, digest)
    local db = EditMode.db
    if type(db) ~= "table" then return end
    local key = savedAvailabilityKey()
    if not key or not digest then db.availability = nil; return end
    db.availability = { key = key, digest = digest, files = encoded, count = files, rows = rows }
end

-- Walks every row in Work slices and hands done() the unavailable files. A background check never
-- shows progress and yields to the listing's own work.
local function checkAvailability(myToken, background, done, failed)
    local query = C_Epsilon and C_Epsilon.PatchCatalogue_GetFileAvailability
    local at, generation, missing, chunks, rows, files = 1, nil, {}, {}, 0, 0
    local started = wall()
    local step
    local function queueStep()
        local Work = EditMode.Cat.Work
        if not (background and Work and Work.Pending) then schedule(step, background); return end
        local function try()
            if myToken ~= token then return end
            if Work.Pending() > 0 and wall() - started < AVAILABILITY_IDLE_LIMIT * 1000 then
                C_Timer.After(AVAILABILITY_IDLE_POLL, try)
                return
            end
            schedule(step, true)
        end
        try()
    end
    step = function()
        if myToken ~= token then return end
        local Work = EditMode.Cat.Work
        local deadline = Work and Work.Deadline()
        local limit = background and PERSIST_BG or budget(PERSIST_BG, PERSIST_FG)
        local maximum = math.min(at + limit - 1, count)
        repeat
            local last = math.min(at + 127, maximum)
            if not Data.PrepareReadBatch(at, last - at + 1, false) then
                failed("cached object read failed"); return
            end
            local ids = {}
            for i = at, last do
                local fid = storedRow(i)
                ids[#ids + 1] = fid or 0
            end
            local ok, available, revision = pcall(query, ids, #ids)
            if not ok or type(available) ~= "table" or type(revision) ~= "string" or revision == "" then
                failed("native availability unavailable"); return
            end
            if generation and generation ~= revision then failed("file registration changed"); return end
            generation = revision
            for j = 1, #ids do
                if type(available[j]) ~= "boolean" then failed("invalid availability batch"); return end
                local fid = ids[j]
                if not available[j] then
                    rows = rows + 1
                    if not missing[fid] then
                        missing[fid], files = true, files + 1
                        local chunk = chunks[#chunks]
                        if not chunk or #chunk >= 128 then chunk = {}; chunks[#chunks + 1] = chunk end
                        chunk[#chunk + 1] = fid
                    end
                end
            end
            at = last + 1
        until at > maximum or (Work and Work.Expired(deadline))
        if not background then EditMode.Cat.Fire("DATA_PROGRESS", at - 1, count) end
        if at <= count then queueStep(); return end
        clearBatch()
        Data.stats.availabilityWallMs = math.max(0, wall() - started)
        local encoded = encodeFiles(missing)
        -- Without a digest, fall back to this registration's generation and save nothing.
        local digest = availabilityDigest(encoded, files)
        done({ files = missing, chunks = chunks, count = files, rows = rows, encoded = encoded,
            digest = digest, key = digest or ("availability-v1:" .. tostring(generation)) })
    end
    queueStep()
end

local function applyAvailability(result)
    unavailableFiles, unavailableChunks, availabilityKey = result.files, result.chunks, result.key
    Data.stats.unavailableRows, Data.stats.unavailableFiles = result.rows, result.count
    saveAvailability(result.encoded, result.count, result.rows, result.digest)
end

-- Checks again behind a published saved result. The same answer changes nothing; a different one
-- (a patch or CDN file came or went since the save) is published as a new generation, once no
-- classification build or edit write could be cut short by it.
local function recheckAvailability(myToken, attempt)
    Data.stats.availability = "saved; checking again"
    checkAvailability(myToken, true, function(result)
        if result.key == availabilityKey then
            Data.stats.unavailableRows = result.rows
            saveAvailability(result.encoded, result.count, result.rows, result.digest)
            Data.stats.availability = "checked"
            return
        end
        local function publishChanged()
            if myToken ~= token then return end
            if building or next(dirtyViewIndices) ~= nil then C_Timer.After(1, publishChanged); return end
            applyAvailability(result)
            Data.stats.availability = "checked; changed since the saved check"
            token = token + 1
            EditMode.Cat.Fire("DATA_READY", count)
        end
        publishChanged()
    end, function(reason)
        if myToken ~= token then return end
        clearBatch()
        Data.stats.availability = "saved; check again failed: " .. reason
        if reason == "file registration changed" and (attempt or 1) < AVAILABILITY_RETRIES then
            C_Timer.After(2, function()
                if myToken == token then recheckAvailability(myToken, (attempt or 1) + 1) end
            end)
        end
    end)
end

-- Build pipeline --------------------------------------------------------------------------
local function finish(myToken, cacheHit, t0)
    if myToken ~= token then return end
    unavailableFiles, unavailableChunks, availabilityKey = {}, {}, "legacy"
    Data.stats.unavailableRows, Data.stats.unavailableFiles = 0, 0
    local function publish()
        clearBatch()
        building, ready, degraded = false, true, false
        Data.stats.stage = "ready"
        Data.stats.cacheHit = cacheHit
        Data.stats.buildMs = math.max(0, wall() - t0)
        EditMode.Cat.Fire("DATA_READY", count)
    end
    local query = C_Epsilon and C_Epsilon.PatchCatalogue_GetFileAvailability
    if type(query) ~= "function" then publish(); return end
    local saved = readSavedAvailability()
    if saved then
        unavailableFiles, unavailableChunks, availabilityKey = saved.files, saved.chunks, saved.digest
        Data.stats.unavailableRows, Data.stats.unavailableFiles = saved.rows, saved.count
        publish()
        recheckAvailability(myToken)
        return
    end
    building, ready = true, false
    Data.stats.stage, Data.stats.availability = "checking model availability", "checking"
    checkAvailability(myToken, false, function(result)
        applyAvailability(result)
        Data.stats.availability = "checked"
        publish()
    end, function(reason)
        building, ready, degraded = false, false, true
        clearBatch()
        Data.stats.availability = reason
        EditMode.Cat.Fire("DATA_ERROR", "The Catalogue couldn't finish loading. Close it and open it again.")
    end)
end

local function resetArrays()
    ORDER, CAT, SUB, FLG = {}, {}, {}, {}
    nativeBacked, nativeDerivedDirty, nativeMemoIndex, nativeMemo = false, false, nil, nil
    sourceKey = nil
    clearBatch()
    resetSpawnModelMemo()
end

local function clearViewOverlays()
    CAT, SUB, FLG = {}, {}, {}
    nativeMemoIndex, nativeMemo = nil, nil
    clearBatch()
    dirtyViewIndices = {}
    nativeDerivedDirty = false
end

local function trackViewWrite(result)
    writePollToken = writePollToken + 1
    local mine = writePollToken
    if tonumber(result) ~= -1 then
        Data.stats.cacheWrite = tonumber(result) == 1 and "view committed" or "view write failed"
        return
    end
    Data.stats.cacheWrite = "view write pending"
    local function poll()
        if mine ~= writePollToken then return end
        local ok, state = pcall(EpsilonEditMode_CatalogueViewWriteStatus)
        state = ok and tonumber(state) or 2
        if state == 0 then C_Timer.After(0.1, poll); return end
        Data.stats.cacheWrite = state == 1 and "view committed" or "view write failed"
    end
    C_Timer.After(0.1, poll)
end

local function buildSplitView(myToken, t0, initial, indices)
    viewToken, persistToken = viewToken + 1, persistToken + 1
    local myView = viewToken
    local hash = classifierSignature()
    local cats, subs, flags = {}, {}, {}
    local total = indices and #indices or count
    local began, accepted = pcall(EpsilonEditMode_CatalogueViewBegin, hash, indices and 1 or 0)
    if not hash or not began or tonumber(accepted) ~= 1 then
        building, ready, degraded = false, false, true
        Data.stats.viewReason = "classification begin failed"
        EditMode.Cat.Fire("DATA_ERROR", Data.stats.viewReason)
        return
    end
    building, ready = true, false
    EditMode.Cat.Fire("DATA_PROGRESS", 0, 0, "Preparing category rules\226\128\166")
    Data.stats.stage, Data.stats.viewHit = "classification", false
    Data.stats.viewReason = "classification changed or not cached"
    local classificationStart = wall()
    Data.stats.classificationWorkMs, Data.stats.classificationSlices = 0, 0
    Data.stats.classificationMaxSliceMs, Data.stats.classificationWallMs = 0, 0
    local i = 0
    local function commit()
        if myToken ~= token or myView ~= viewToken then return end
        if classifierSignature() ~= hash then buildSplitView(myToken, t0, initial); return end
        local started = now()
        local committed, written, published = pcall(EpsilonEditMode_CatalogueViewCommit)
        Data.stats.classificationCommitMs = math.max(0, now() - started)
        Data.stats.classificationWallMs = math.max(0, wall() - classificationStart)
        trackViewWrite(committed and written or 0)
        if not committed or tonumber(published) ~= 1 then
            building, ready, degraded = false, false, true
            EditMode.Cat.Fire("DATA_ERROR", "classification publication failed")
            return
        end
        clearViewOverlays()
        classificationRevision = classificationRevision + 1
        Data.stats.stage = "ready"
        restartSplitView = nil
        if initial then finish(myToken, Data.stats.objectHit, t0) else
            building, ready, degraded = false, true, false
            EditMode.Cat.Fire("CLASSIFICATION_READY", count)
        end
    end
    local function step()
        if myToken ~= token or myView ~= viewToken then return end
        local started = now()
        local Work = EditMode.Cat.Work
        local deadline = Work and Work.Deadline()
        local first, maximum, limit = i + 1, math.min(budget(CLASSIFY_BG, CLASSIFY_FG), total - i), 0
        local A = EditMode.Cat.Assignments
        repeat
            local batch = math.min(Work and 16 or maximum, maximum - limit)
            if not indices and not Data.PrepareReadBatch(first + limit, batch, false) then
                pcall(EpsilonEditMode_CatalogueViewAbort)
                building, ready, degraded = false, false, true
                Data.stats.viewReason = "cached object read failed"
                EditMode.Cat.Fire("DATA_ERROR", Data.stats.viewReason)
                return
            end
            for position = first + limit, first + limit + batch - 1 do
                classifyOne(indices and indices[position] or position, A, cats, subs, flags)
            end
            if myToken ~= token or myView ~= viewToken then return end
            local ok, stored = pcall(EpsilonEditMode_CatalogueViewStore,
                first + limit, batch, cats, subs, flags, indices)
            if not ok or tonumber(stored) ~= batch then
                pcall(EpsilonEditMode_CatalogueViewAbort)
                building, ready, degraded = false, false, true
                Data.stats.viewReason = "classification copy failed"
                EditMode.Cat.Fire("DATA_ERROR", Data.stats.viewReason)
                return
            end
            -- The native bridge cost belongs inside this deadline, not after the
            -- last classification chunk has already exhausted the frame budget.
            limit = limit + batch
        until limit >= maximum or (Work and Work.Expired(deadline))
        if myToken ~= token or myView ~= viewToken then return end
        i = i + limit
        Data.stats.classifiedRows = (Data.stats.classifiedRows or 0) + limit
        EditMode.Cat.Fire("DATA_PROGRESS", i, total, "Updating categories\226\128\166")
        local elapsed = math.max(0, now() - started)
        Data.stats.classificationWorkMs = Data.stats.classificationWorkMs + elapsed
        Data.stats.classificationSlices = Data.stats.classificationSlices + 1
        Data.stats.classificationMaxSliceMs = math.max(Data.stats.classificationMaxSliceMs, elapsed)
        Data.stats.classificationWallMs = math.max(0, wall() - classificationStart)
        if myToken ~= token or myView ~= viewToken then return end
        if i < total then schedule(step); return end
        schedule(commit)
    end
    restartSplitView = function() buildSplitView(myToken, t0, initial) end
    local A = EditMode.Cat.Assignments
    if A and A.PrepareLookupCaches then
        A.PrepareLookupCaches(schedule, function() return myToken == token and myView == viewToken end,
            function() schedule(step) end)
    else schedule(step) end
end

local function ensureSplitObjects(myToken, t0)
    building, ready, degraded = true, false, false
    local desc
    local function step()
        if myToken ~= token then return end
        local n = godiReady() and godiCount() or 0
        if n <= 0 then
            Data.stats.stage = "waiting for sources"
            EditMode.Cat.Fire("DATA_PROGRESS", 0, 0, "Waiting for catalogue data\226\128\166")
            C_Timer.After(0.25, step)
            return
        end
        if not desc or desc.count ~= n then
            local why
            desc, why = makeDescriptor(n)
            if not desc then
                Data.stats.cacheReason = why
                if why == "classifier identity unavailable" then
                    building, ready, degraded = false, false, true
                    EditMode.Cat.Fire("DATA_ERROR", why)
                    return
                end
                EditMode.Cat.Fire("DATA_PROGRESS", 0, 0, "Waiting for catalogue data\226\128\166")
                C_Timer.After(0.25, step)
                return
            end
        else
            desc.probe = makeProbe(n)
        end
        local ok, state, reason, nativeCount, harvested, hit, elapsed =
            pcall(EpsilonEditMode_CatalogueObjectsInfo, descriptorArgs(desc))
        state = ok and tonumber(state) or 5
        Data.stats.objectReason = tostring(reason or "native preparation unavailable")
        Data.stats.harvestedRows = tonumber(harvested) or 0
        Data.stats.nativePrepareMs = tonumber(elapsed) or 0
        if state == 5 or not state then
            building, ready, degraded = false, false, true
            Data.stats.stage = "preparation failed"
            EditMode.Cat.Fire("DATA_ERROR", Data.stats.objectReason)
            return
        end
        if state ~= 1 then
            Data.stats.stage = state == 3 and "harvesting" or state == 4 and "publishing objects" or "loading objects"
            EditMode.Cat.Fire("DATA_PROGRESS", tonumber(harvested) or 0, state == 3 and n or 0,
                state == 3 and "Building object index\226\128\166"
                or state == 4 and "Saving object index\226\128\166" or "Loading catalogue\226\128\166")
            schedule(step)
            return
        end
        if tonumber(nativeCount) ~= n then desc = nil; schedule(step); return end
        count, nativeBacked = n, true
        local parts = { desc.schema, desc.count, desc.clientBuild, desc.interface, desc.nameSourceSize,
            desc.nameSourceHash, desc.godiSourceSize, desc.godiSourceHash }
        for at = 1, 6 do parts[#parts + 1] = desc.probe[at] end
        for at = 1, #parts do parts[at] = tostring(parts[at]) end
        sourceKey = table.concat(parts, ":")
        Data.stats.objectHit = tonumber(hit) == 1
        Data.stats.cacheReason = Data.stats.objectReason
        Data.stats.sortMs = 0
        ORDER = {}
        clearViewOverlays()
        local viewHash = classifierSignature()
        local bound, prepared, viewHit, folderHit =
            pcall(EpsilonEditMode_CatalogueViewPrepare, viewHash, topologyHash)
        if bound and tonumber(prepared) == 0 then
            Data.stats.stage = "loading catalogue views"
            EditMode.Cat.Fire("DATA_PROGRESS", 0, 0, "Loading catalogue views\226\128\166")
            C_Timer.After(0.01, step)
            return
        end
        Data.stats.viewHit = bound and tonumber(viewHit) == 1
        Data.stats.folderHit = bound and tonumber(folderHit) == 1
        if Data.stats.viewHit then
            Data.stats.stage, Data.stats.viewReason = "ready", "hit"
            finish(myToken, Data.stats.objectHit, t0)
        else buildSplitView(myToken, t0, true) end
    end
    step()
end

local function persistSplitEdits()
    persistToken = persistToken + 1
    local myPersist, myToken = persistToken, token
    C_Timer.After(0.35, function()
        if myPersist ~= persistToken or myToken ~= token or building or not nativeBacked then return end
        local indices = {}
        for index in pairs(dirtyViewIndices) do indices[#indices + 1] = index end
        if #indices == 0 then return end
        table.sort(indices)
        local hash = classifierSignature()
        local ok, accepted = pcall(EpsilonEditMode_CatalogueViewBegin, hash, 1)
        if not hash or not ok or tonumber(accepted) ~= 1 then return end
        local i = 0
        local function step()
            if myPersist ~= persistToken or myToken ~= token then return end
            local limit = math.min(CLASSIFY_BG, #indices - i)
            local copied, stored = pcall(EpsilonEditMode_CatalogueViewStore,
                i + 1, limit, CAT, SUB, FLG, indices)
            if not copied or tonumber(stored) ~= limit then
                pcall(EpsilonEditMode_CatalogueViewAbort)
                Data.stats.cacheWrite = "view copy failed"
                return
            end
            i = i + limit
            if i < #indices then schedule(step); return end
            local committed, written, published = pcall(EpsilonEditMode_CatalogueViewCommit)
            trackViewWrite(committed and written or 0)
            if committed and tonumber(published) == 1 then clearViewOverlays() end
        end
        step()
    end)
end

-- The runtime publishes its catalogue API from its first world update, which a heavy world load
-- can delay by seconds past ADDON_LOADED. Wait for the API until NATIVE_API_GRACE seconds after
-- entering the world, and NATIVE_API_LIMIT at most, before giving up on this session's attempt.
local NATIVE_API_GRACE, NATIVE_API_LIMIT, NATIVE_API_POLL = 20, 120, 0.25
local enteredWorldAt, nativeWaitStarted, nativeWaitQueued
if type(CreateFrame) == "function" then
    local ok, watcher = pcall(CreateFrame, "Frame")
    if ok and type(watcher) == "table" and watcher.RegisterEvent and watcher.SetScript then
        pcall(watcher.RegisterEvent, watcher, "PLAYER_ENTERING_WORLD")
        pcall(watcher.SetScript, watcher, "OnEvent", function()
            if type(GetTime) == "function" then enteredWorldAt = GetTime() end
        end)
    end
end

local function awaitingNativeApi()
    if type(IsLoggedIn) ~= "function" or type(GetTime) ~= "function" then return false end
    local now = GetTime()
    nativeWaitStarted = nativeWaitStarted or now
    if now - nativeWaitStarted >= NATIVE_API_LIMIT then return false end
    return not enteredWorldAt or now - enteredWorldAt < NATIVE_API_GRACE
end

-- Public API ------------------------------------------------------------------------------
function Data.EnsureBuilt()
    if building then return end
    if ready and not degraded then return end
    if nativeApiReady() then
        token = token + 1
        ensureSplitObjects(token, wall())
        return
    end
    if awaitingNativeApi() then
        Data.stats.stage = "waiting for the runtime"
        if not nativeWaitQueued then
            nativeWaitQueued = true
            C_Timer.After(NATIVE_API_POLL, function()
                nativeWaitQueued = false
                Data.EnsureBuilt()
            end)
        end
        return
    end
    -- No runtime catalogue API (the client DLL is not loaded): report an empty but READY index so
    -- the panel shows its empty state instead of a progress line that never finishes, and let the
    -- next EnsureBuilt (panel first-show) retry.
    token = token + 1
    resetArrays()
    count, ready, building, degraded = 0, true, false, true
    Data.stats.stage = "runtime unavailable"
    EditMode.Cat.Fire("DATA_READY", 0)
end

function Data.ForceRebuild()
    token, viewToken, persistToken = token + 1, viewToken + 1, persistToken + 1
    restartSplitView = nil
    pcall(EpsilonEditMode_CatalogueObjectsInvalidate)
    resetArrays()
    count, ready, building, degraded = 0, false, false, false
    Data.EnsureBuilt()
end

function Data.IsReady()    return ready end
function Data.IsBuilding() return building end
function Data.GetCount()   return ready and count or 0 end

-- Shared pacing surface for the post-index scans (search, folder placement, collection-folder
-- resolution).  They are part of the same catalogue warm-up and must not revert to an 8k-per-
-- frame sprint the instant DATA_READY lands while the UI is still hidden.
function Data.SetForeground(on)
    foreground = on and true or false
    local Work = EditMode.Cat.Work
    if Work and Work.SetForeground then Work.SetForeground(foreground) end
end
function Data.IsForeground() return foreground end
function Data.WorkBudget(background, active) return budget(background, active) end
function Data.ScheduleWork(callback)
    if type(callback) ~= "function" then return false end
    schedule(callback)
    return true
end

-- Whole-corpus view products scan in bounded chunks. Prefetching one chunk crosses the native/Lua
-- boundary once and is discarded before the next, avoiding hundreds of thousands of point calls
-- without ever recreating the complete Lua index.
function Data.PrepareReadBatch(first, maximum, nameOrdered)
    if not nativeBacked then return false end
    first, maximum = tonumber(first), tonumber(maximum)
    if not first or not maximum or first < 1 or maximum < 1 then return false end
    clearBatch()
    local ok, copied = pcall(EpsilonEditMode_CatalogueCacheBatch,
        first, maximum, nameOrdered and 1 or 0,
        B_ORDER, B_F, B_D, B_N, B_SN, B_CAT, B_SUB, B_FLG, B_BLOCK, B_PATH)
    copied = ok and tonumber(copied) or 0
    if copied ~= maximum then
        clearBatch()
        Data.stats.cacheReason = "native batch read failed"
        return false
    end
    for position = first, first + copied - 1 do
        B_RECORDS[#B_RECORDS + 1] = B_ORDER[position]
    end
    return true
end

function Data.Get(i)
    i = tonumber(i)
    if not i or i < 1 or i > count then return nil end
    local fileid, displayid, rawName = storedRow(i)
    if not fileid then return nil end
    rememberSpawnModel(i, fileid, displayid, rawName)
    return fileid, displayid, shownName(fileid) or rawName
end

-- Lookup matches the stored name, before presentation overlays or the derived
-- sort key remove paths/tags.
function Data.GetLookupName(i)
    i = tonumber(i)
    if not i or i < 1 or i > count then return nil end
    local _, _, rawName = storedRow(i)
    return rawName
end

-- A typeless record (no .wmo/.m2 in its name, in neither the listfile nor patch data, so neither
-- flag) can still be proven by its file's bytes: AssetFamily asks the DLL and remembers the answer.
-- Returns 1 (WMO), 2 (M2) or nil. Flagged records never consult it.
local function provenFamily(index, flags)
    if hasFlag(flags, Data.FLAG_WMO) or hasFlag(flags, Data.FLAG_M2) then return nil end
    local families = EditMode.Cat.AssetFamily
    if not (families and families.HasProven()) or not index or index < 1 or index > count then return nil end
    local fileid = storedRow(index)
    return fileid and families.Get(fileid) or nil
end

-- Optional Spawn with Grab classification, never a display-ID alias resolver. Unknown IDs use
-- normal server spawning. Even a known row is re-read live before supplying hidden-preview
-- metadata; a same-count hotfix may have changed an ordinal outside the startup cache probes.
function Data.ResolveSpawnModel(signedDisplayID)
    local id = tonumber(signedDisplayID)
    if not ready or not id or id >= 0 or id < -2147483648 or id ~= math.floor(id)
        or spawnModelGeneration ~= token then return nil end
    local row = spawnModelMemo[id]
    if not row or row.ambiguous or not godiReady() then return nil end
    if unavailableFiles[row.fileid] then return nil end
    local flags = Data.GetFlags(row.index)
    local wmo, m2 = hasFlag(flags, Data.FLAG_WMO), hasFlag(flags, Data.FLAG_M2)
    if not wmo and not m2 then
        local family = provenFamily(row.index, flags)
        wmo, m2 = family == 1, family == 2
    end
    if wmo == m2 then return nil end
    local liveFileID, liveDisplayID, liveName = godiRow(row.index - 1)
    if godiCount() ~= count or liveFileID ~= row.fileid or liveDisplayID ~= id
        or liveName ~= row.name then
        Data.stats.cacheReason = "live spawn model row changed"
        Data.ForceRebuild()
        return nil
    end
    return wmo and 1 or 2, row.fileid
end

function Data.GetGeneration() return token end
function Data.GetClassificationRevision() return classificationRevision end

function Data.GetAvailabilityKey() return availabilityKey end
-- The object index's identity (object list, display table, row count, probe rows), for caches
-- of what is derived from its rows across sessions. Nil until the index is ready.
function Data.GetSourceKey() return ready and sourceKey or nil end
function Data.IsFileAvailable(fileid) return not unavailableFiles[fileid] end
function Data.HasUnavailableFiles() return next(unavailableFiles) ~= nil end
function Data.WithAvailabilityChunks(chunks)
    if chunks == false or #unavailableChunks == 0 then return chunks end
    local out = {}
    for _, chunk in ipairs(chunks or {}) do out[#out + 1] = chunk end
    for _, chunk in ipairs(unavailableChunks) do out[#out + 1] = chunk end
    return out
end
function Data.WithAvailabilityTest(test)
    if not next(unavailableFiles) then return test end
    local missing = unavailableFiles
    return function(fid, name) return missing[fid] or (test and test(fid, name)) or false end
end

function Data.CanUseNativeSearch()
    return ready and nativeBacked and not nativeDerivedDirty and not building
end

-- Whether the resident native view holds every row's category, so the selection filter can match
-- its rules there in one call. Rows edited since the last view publication are Lua overlays,
-- listed by GetClassOverlayIndices; the caller classifies those itself.
function Data.CanUseNativePickFilter()
    return ready and nativeBacked and not building
        and type(EpsilonEditMode_CatalogueCachePickFilter) == "function"
end

function Data.GetClassOverlayIndices()
    local indices = {}
    if not nativeBacked then return indices end
    for index in pairs(CAT) do indices[#indices + 1] = index end
    table.sort(indices)
    return indices
end

function Data.CanUseNativeFolderIndex()
    -- Assignment edits change category/subcategory counters, never a model's immutable folder
    -- placement. Keep the durable topology available so an edit does not force another 170k-row
    -- path walk; consumers that need persisted base counts use the stricter predicate below.
    return nativeBacked
end

function Data.CanUseNativeFolderCounts()
    return nativeBacked and not nativeDerivedDirty
end

function Data.GetFolderPath(i)
    i = tonumber(i)
    if not i or i < 1 or i > count then return nil end
    if B_PATH[i] ~= nil then return B_PATH[i] ~= "" and B_PATH[i] or nil end
    local _, _, _, _, _, _, _, path = storedRow(i)
    return type(path) == "string" and path ~= "" and path or nil
end

function Data.HasUnspawnableOverlays()
    for _, blocked in pairs(HARDCODED_UNSPAWNABLE_DISPLAY_IDS) do
        if blocked then return true end
    end
    return false
end

-- A cache is never spawn authority. Realm hotfixes can change a live GODI row without changing
-- either source file or one of the sampled cache probes, so the one selected ordinal is re-read at
-- the point of consequence. On mismatch, fail closed and start a rebuild; the user can retry once
-- DATA_READY republishes the new generation.
function Data.ValidateLiveRow(i, expectedFileID, expectedDisplayID, expectedGeneration)
    i = tonumber(i)
    if not ready or not i or i < 1 or i > count then return false, "The Catalogue is still loading. Try again in a moment." end
    if expectedGeneration ~= nil and tonumber(expectedGeneration) ~= token then
        return false, "The Catalogue changed. Try again."
    end
    local storedFileID, storedDisplayID = storedRow(i)
    if unavailableFiles[storedFileID] then return false, "This model isn't in your game files." end
    local cachedFileID = tonumber(expectedFileID) or storedFileID
    local cachedDisplayID = tonumber(expectedDisplayID) or storedDisplayID
    if not cachedFileID or not cachedDisplayID then
        return false, "Couldn't spawn this object. Try again."
    end
    if not godiReady() then return false, "The Catalogue is still loading. Try again in a moment." end
    local liveCount = godiCount()
    local liveFileID, liveDisplayID = godiRow(i - 1)
    if liveCount ~= count or liveFileID ~= cachedFileID or liveDisplayID ~= cachedDisplayID then
        Data.stats.cacheReason = "live row changed"
        Data.ForceRebuild()
        return false, "The Catalogue changed. Try again."
    end
    -- A redundant stock row spawns through a generated alias at another ordinal. Validate that
    -- target too: checking only the selected stock tuple could otherwise approve a stale alias
    -- after a runtime GODI hotfix changed or moved the generated row.
    local ok, resolved, target = pcall(EpsilonEditMode_CatalogueCacheSpawnDisplay, i)
    if not ok or not tonumber(resolved) or tonumber(target) == nil then
        Data.stats.cacheReason = "native alias lookup failed"
        Data.ForceRebuild()
        return false, "Couldn't spawn this object. Try again."
    end
    local aliasIndex = tonumber(target)
    if aliasIndex > 0 then
        local aliasFileID, aliasDisplayID = storedRow(aliasIndex)
        local liveAliasFileID, liveAliasDisplayID = godiRow(aliasIndex - 1)
        if not aliasFileID or not aliasDisplayID or liveAliasFileID ~= aliasFileID
            or liveAliasDisplayID ~= aliasDisplayID or aliasFileID ~= cachedFileID then
            Data.stats.cacheReason = "live alias row changed"
            Data.ForceRebuild()
            return false, "The Catalogue changed. Try again."
        end
    end
    return true
end

-- Return the server-facing display ID for a catalogue row. Normal searches hide heuristic source
-- rows, but favorites and stale results may still request one; redirect
-- those paths to the generated row carrying the exact same FileDataID.
function Data.GetSpawnDisplayID(i)
    i = tonumber(i)
    if not i or i < 1 or i > count then return nil end
    local fileid, displayid, rawName = storedRow(i)
    if unavailableFiles[fileid] then return nil end
    rememberSpawnModel(i, fileid, displayid, rawName)
    local ok, resolved, target = pcall(EpsilonEditMode_CatalogueCacheSpawnDisplay, i)
    resolved = ok and tonumber(resolved) or nil
    if not resolved then
        Data.stats.cacheReason = "native alias lookup failed"
        Data.ForceRebuild()
        return nil
    end
    target = tonumber(target)
    if target and target > 0 and target <= count and target == math.floor(target) then
        local aliasFileID, aliasDisplayID, aliasName = storedRow(target)
        if aliasFileID == fileid and aliasDisplayID == resolved then
            rememberSpawnModel(target, aliasFileID, aliasDisplayID, aliasName)
        end
    end
    return resolved
end

-- Server-template availability is not directly part of GODI. The duplicate-FileDataID rule marks
-- the known redundant stock band, and the source denylist above any others. Searcher takes one
-- merged snapshot per scan so every lens excludes the same rows.
function Data.GetUnspawnableDisplayIDSet()
    local out = {}
    if nativeBacked then pcall(EpsilonEditMode_CatalogueCacheFillHeuristicBlocked, out) end
    for id, blocked in pairs(HARDCODED_UNSPAWNABLE_DISPLAY_IDS) do
        local key = blocked and displayIDKey(id)
        if key then out[key] = true end
    end
    return next(out) and out or nil
end

function Data.IsRecordUnspawnable(i, displayid)
    local key = displayIDKey(displayid)
    if not key then return false end
    local heuristic
    if i and B_BLOCK[i] ~= nil then
        heuristic = tonumber(B_BLOCK[i]) == 1
    elseif nativeBacked then
        local ok, blocked = pcall(EpsilonEditMode_CatalogueCacheIsHeuristicBlocked, key)
        heuristic = ok and tonumber(blocked) == 1
    end
    return (heuristic or HARDCODED_UNSPAWNABLE_DISPLAY_IDS[key]) and true or false
end

-- The source denylist, excluding the duplicate-display alias heuristic.
function Data.GetMissingDisplayIDSet()
    local out = {}
    for id, blocked in pairs(HARDCODED_UNSPAWNABLE_DISPLAY_IDS) do
        local key = blocked and displayIDKey(id)
        if key then out[key] = true end
    end
    return out
end

-- Display IDs a native catalogue query must still be told to exclude. The native index flags each
-- duplicate-FileDataID source row itself (row.blocked), from the same heuristic set this module
-- reads and at the same search revision, so only the source denylist is uploaded.
function Data.GetNativeExcludedDisplayIDSet()
    return Data.GetMissingDisplayIDSet()
end

-- The object list (GODI) name of a model, before the shown-name overlay. Classification inputs
-- and the Broken exemption read this one.
function Data.GetObjectListNameByFileID(fileid)
    fileid = tonumber(fileid)
    if not (nativeBacked and fileid) then return nil end
    local ok, index = pcall(EpsilonEditMode_CatalogueCacheFindFile, fileid)
    index = ok and tonumber(index) or nil
    local ignoredFileID, ignoredDisplayID, rawName
    if index then ignoredFileID, ignoredDisplayID, rawName = storedRow(index) end
    return rawName
end

-- The name the Catalogue shows for a model: its patch label, its listfile file name, else its
-- object list name. The world hover label reads this.
function Data.GetNameByFileID(fileid)
    fileid = tonumber(fileid)
    local shown = fileid and shownName(fileid)
    if shown then return shown end
    return Data.GetObjectListNameByFileID(fileid)
end

-- Exact O(1) lookup of any row, hidden or not. For describing an object already in the world,
-- which loads whatever the client has even when the Catalogue hides it. The returned row remains
-- read-only and is valid only after the catalogue index finishes building.
function Data.GetStoredIndexByFileID(fileid)
    if not ready then return nil end
    fileid = tonumber(fileid)
    if not (nativeBacked and fileid) then return nil end
    local ok, index = pcall(EpsilonEditMode_CatalogueCacheFindFile, fileid)
    return ok and tonumber(index) or nil
end

-- The row to offer the player: nil for a hidden object, such as one whose optional patch is off.
function Data.GetIndexByFileID(fileid)
    if unavailableFiles[tonumber(fileid)] then return nil end
    return Data.GetStoredIndexByFileID(fileid)
end

function Data.GetSearchName(i)
    local index = tonumber(i)
    local fileid, ignoredDisplayID, ignoredRawName, searchName
    if index then fileid, ignoredDisplayID, ignoredRawName, searchName = storedRow(index) end
    return Classifier.SearchName(fileid, searchName)
end

-- The stored, normalized object-list name, before GetSearchName's shown-name overlay. Folder
-- placement reads this one: the object list keeps a patch file's path, its label does not.
function Data.GetStoredSearchName(i)
    local index = tonumber(i)
    if not index then return nil end
    local ignoredFileID, ignoredDisplayID, ignoredRawName, searchName = storedRow(index)
    return searchName
end

-- Return every GODI record carrying one FileDataID.  Assignment overrides are keyed by FileID,
-- so a targeted consumer must update all aliases together or duplicate display rows can retain a
-- stale category/picker decision.  The resident cache owns this reverse lookup.
function Data.GetFileIndices(fileid)
    local fid = tonumber(fileid)
    if not fid or not ready or count <= 0 then return nil end
    local indices = {}
    local ok, n = pcall(EpsilonEditMode_CatalogueCacheFillFileIndices, fid, indices)
    n = ok and tonumber(n) or nil
    if not n or n < 0 or n > count or n ~= math.floor(n) then return nil end
    for at = 1, n do
        local index = tonumber(indices[at])
        if not index or index ~= math.floor(index) or index < 1 or index > count then
            return nil
        end
        indices[at] = index
    end
    for at = n + 1, #indices do indices[at] = nil end
    return indices
end

function Data.GetClass(i)
    local index = tonumber(i)
    if not index then return nil end
    if CAT[index] ~= nil then return CAT[index], SUB[index] end
    local _, _, _, _, cat, sub = storedRow(index)
    return cat, sub
end
function Data.GetFlags(i)
    local index = tonumber(i)
    if not index then return 0 end
    if FLG[index] ~= nil then return FLG[index] end
    local _, _, _, _, _, _, flags = storedRow(index)
    return flags or 0
end

function Data.IsWMO(i)
    local flags = Data.GetFlags(i)
    if hasFlag(flags, Data.FLAG_WMO) then return true end
    return provenFamily(tonumber(i), flags) == 1
end
function Data.IsM2(i)
    local flags = Data.GetFlags(i)
    if hasFlag(flags, Data.FLAG_M2) then return true end
    return provenFamily(tonumber(i), flags) == 2
end
function Data.IsBlacklisted(i) return hasFlag(Data.GetFlags(i), Data.FLAG_BLACKLIST) end

-- Asks the DLL which loader a typeless, previewable record's file needs. True while that
-- question is pending; ASSET_FAMILY_RESOLVED follows the answer.
function Data.RequestAssetFamily(i)
    local index = tonumber(i)
    local families = EditMode.Cat.AssetFamily
    if not (families and index and index >= 1 and index <= count) then return false end
    local flags = Data.GetFlags(index)
    if hasFlag(flags, Data.FLAG_WMO) or hasFlag(flags, Data.FLAG_M2)
        or hasFlag(flags, Data.FLAG_BLACKLIST) then return false end
    local fileid = storedRow(index)
    return fileid ~= nil and families.Request(fileid) == true
end

function Data.GetOrderedIndex(position)
    position = tonumber(position)
    if not position or position < 1 or position > count then return nil end
    if B_ORDER[position] ~= nil then return B_ORDER[position] end
    local ok, index = pcall(EpsilonEditMode_CatalogueCacheOrder, position)
    return ok and tonumber(index) or nil
end

-- Point comparator for consumers patching a completed name-ordered result.  It deliberately uses
-- the persisted raw search name rather than GetSearchName's friendly display-name overlay, so a
-- binary insertion obeys exactly the same contract as the native name order without walking
-- that 170k-entry permutation to discover one rank.
function Data.CompareNameOrder(a, b)
    a, b = tonumber(a), tonumber(b)
    if not a or not b or a < 1 or b < 1 or a > count or b > count then return nil end
    local ignoredFA, displayA, ignoredNA, searchA = storedRow(a)
    local ignoredFB, displayB, ignoredNB, searchB = storedRow(b)
    if type(searchA) ~= "string" or type(searchB) ~= "string"
        or not tonumber(displayA) or not tonumber(displayB) then return nil end
    if searchA == searchB then return displayA < displayB end
    return searchA < searchB
end

-- Compatibility only. Automatic whole-corpus consumers use GetOrderedIndex so a warm hit never
-- recreates this 170k-entry table. External callers that explicitly request the legacy table pay
-- for one lazy materialization.
function Data.GetNameOrder()
    if #ORDER == count then return ORDER end
    for position = 1, count do ORDER[position] = Data.GetOrderedIndex(position) end
    return ORDER
end

-- Refresh classification after an override edit. Single-fileid is synchronous (the caller
-- re-runs the search straight after); the bulk pass republishes the native view in slices and
-- fires CLASSIFICATION_READY when it lands, because a routed RunSearch would otherwise scan the
-- old classes.
function Data.Reclassify(fileidOrNil, folderPath)
    -- An assignment can be mutated by import/slash code while the initial cache publication is
    -- still running. Restart that cold pass against the new view rather than letting a mixed
    -- classifier snapshot commit under the old descriptor.
    if building then
        if restartSplitView then restartSplitView() end
        return
    end
    if not ready or count == 0 then return end
    local fid = tonumber(fileidOrNil)
    if not fid then
        local indices
        if type(folderPath) == "string" then
            local fids = {}
            local ok, n = pcall(EpsilonEditMode_CatalogueCacheFolderFillSubtreeFileIDs, folderPath, fids)
            if ok and tonumber(n) then
                local seen = {}
                for index in pairs(dirtyViewIndices) do seen[index] = true end
                indices = {}
                for _, subtreeFid in ipairs(fids) do
                    local rows = Data.GetFileIndices(subtreeFid)
                    if not rows then indices = nil; break end
                    for _, index in ipairs(rows) do seen[index] = true end
                end
                if indices then
                    for index in pairs(seen) do indices[#indices + 1] = index end
                    table.sort(indices)
                end
            end
        end
        buildSplitView(token, wall(), false, indices)
        return
    end
    -- Overrides are keyed by fileid and several displayids share one file, so every record
    -- carrying that fileid is refreshed -- not just the first hit.
    local indices = Data.GetFileIndices(fid)
    if not indices then Data.ForceRebuild(); return nil end
    local A = EditMode.Cat.Assignments
    local oldCat, oldSub, oldFlags = {}, {}, {}
    for at = 1, #indices do
        local index = indices[at]
        oldCat[at], oldSub[at] = Data.GetClass(index)
        oldFlags[at] = Data.GetFlags(index)
    end
    local classChanged, flagsChanged = false, false
    for at = 1, #indices do
        local index = indices[at]
        classifyOne(index, A)
        local cat, sub = Data.GetClass(index)
        if cat ~= oldCat[at] or sub ~= oldSub[at] then classChanged = true end
        if Data.GetFlags(index) ~= oldFlags[at] then flagsChanged = true end
        dirtyViewIndices[index] = true
    end
    if classChanged then
        classificationRevision = classificationRevision + 1
        nativeDerivedDirty = true
    end
    Data.stats.classifiedRows = (Data.stats.classifiedRows or 0) + #indices
    persistSplitEdits()
    return indices, classChanged, flagsChanged
end

EditMode.Cat.Data = Data

-- Retail Housing presents the hovered decor name in a single-line GameTooltip anchored to
-- the cursor. Keep this tooltip private so an unrelated UI tooltip cannot be hidden by the
-- world-hover driver when the cursor crosses from WorldFrame onto an addon frame.
local hoverTooltip = CreateFrame("GameTooltip", "EpsilonEditModeHoverTooltip", UIParent, "GameTooltipTemplate")
hoverTooltip:SetFrameStrata("TOOLTIP")
hoverTooltip:Hide()

local HOVER_TOOLTIP_MAX_TEXT_WIDTH = 360
local hoverTextMeasure = UIParent:CreateFontString(nil, "ARTWORK", "GameTooltipText")
hoverTextMeasure:Hide()

local shownFileID, shownName, shownHideBrackets, shownGeneration, shownDoodad
local function HideHoverTooltip()
    shownFileID, shownName, shownHideBrackets, shownGeneration, shownDoodad = nil, nil, nil, nil, nil
    hoverTooltip:Hide()
end

-- Clean Up's doodad mode names the map doodad or building under the pointer instead of a gameobject:
-- the runtime publishes its model's FileDataID. The object list names it as it names gameobjects of
-- that model; otherwise the listfile's file name does.
local function DoodadModelName(fileid)
    local name = Data.GetNameByFileID(fileid)
    if type(name) == "string" and name ~= "" then return name end
    local listfile = EditMode.Cat and EditMode.Cat.Listfile
    if listfile and listfile.Name then
        local ok, value = pcall(listfile.Name, fileid)
        if ok and type(value) == "string" and value ~= "" then return value end
    end
end

local hoverDriver = CreateFrame("Frame")
hoverDriver:SetScript("OnUpdate", function()
    -- In doodad mode no gameobject is named, only the map doodad under the pointer.
    local doodadMode = (tonumber(EPSILON_EDIT_MODE_DOODADMODE) or 0) ~= 0
    local fileid
    if doodadMode then fileid = tonumber(EPSILON_EDIT_MODE_DOODADHOVERFDID) or 0
    else fileid = tonumber(EPSILON_EDIT_MODE_HOVERFID) or 0 end
    local tooltipEnabled = EPSILON_EDIT_MODE_HOVERTOOLTIP == 1
        or EPSILON_EDIT_MODE_HOVERTOOLTIP == true
    -- Select from the Gizmo Dial names the object under the pointer outside Edit Mode too.
    local editor = EditMode.GetEditor and EditMode.GetEditor()
    local pick = editor and editor.SelectPick
    local picking = pick ~= nil and type(pick.Armed) == "function" and pick.Armed() == true
    local shouldShow = (EPSILON_EDIT_MODE_EDITMODE == 1 or picking)
        and tooltipEnabled
        -- HOVERFID is a native presentation lease. HOVERABLE is strict click
        -- authority and intentionally drops while a replacement ray is pending.
        -- Requiring it here defeated the lease and blinked the tooltip on motion.
        and EPSILON_EDIT_MODE_CARRYACTIVE ~= 1
        and EPSILON_EDIT_MODE_PREVIEWACTIVE ~= 1
        and fileid > 0
    if shouldShow then
        local focus
        if GetMouseFocus then focus = GetMouseFocus()
        elseif GetMouseFoci then local f = GetMouseFoci(); focus = f and f[1] end
        shouldShow = focus == nil or focus == WorldFrame
    end
    -- Holding the vertex snap key, the pointer is choosing a snap point the name would cover.
    if shouldShow then
        local held = editor and editor.VertexSnapKeyDown
        if held and held() then shouldShow = false end
    end
    if not shouldShow then
        if hoverTooltip:IsShown() then HideHoverTooltip() end
        return
    end

    local hideBracketedText = EPSILON_EDIT_MODE_HOVERTOOLTIP_HIDE_BRACKETS == 1
        or EPSILON_EDIT_MODE_HOVERTOOLTIP_HIDE_BRACKETS == true
    -- The shown text depends only on this file's name, the bracket preference and the data
    -- generation. Skip the lookup and formatting while the same tooltip is already up.
    if shownFileID == fileid and shownHideBrackets == hideBracketedText
        and shownGeneration == token and shownDoodad == doodadMode and hoverTooltip:IsShown() then
        return
    end
    local name
    if doodadMode then name = DoodadModelName(fileid) else name = Data.GetNameByFileID(fileid) end
    if not name or name == "" then
        if hoverTooltip:IsShown() then HideHoverTooltip() end
        return
    end
    local shortName = EditMode.Cat.Cell.ShortName(name)
    if not hideBracketedText then
        for bracketedText in name:gmatch("%b[]") do
            shortName = shortName .. (shortName == "" and "" or " ") .. bracketedText
        end
    end
    local displayName = shortName:gsub("[\r\n]+", " ")
    displayName = displayName:gsub("|[nN]", " "):gsub("\\[rRnN]", " ")
    if displayName == "" then
        if hoverTooltip:IsShown() then HideHoverTooltip() end
        return
    end
    shownHideBrackets, shownGeneration, shownDoodad = hideBracketedText, token, doodadMode
    if shownFileID == fileid and shownName == displayName and hoverTooltip:IsShown() then
        return
    end

    shownFileID, shownName = fileid, displayName
    hoverTooltip:SetOwner(UIParent, "ANCHOR_CURSOR")
    hoverTooltip:ClearLines()
    hoverTextMeasure:SetText(displayName)
    local textWidth = math.max(1, math.min(HOVER_TOOLTIP_MAX_TEXT_WIDTH,
        math.ceil(hoverTextMeasure:GetStringWidth()) + 1))
    -- SetMinimumWidth is the content width; GameTooltipTemplate adds its own border padding.
    hoverTooltip:SetMinimumWidth(textWidth)
    if GameTooltip_AddHighlightLine then
        GameTooltip_AddHighlightLine(hoverTooltip, displayName, true)
    else
        hoverTooltip:SetText(displayName, 1, 1, 1, true)
    end
    local nameLine = hoverTooltip.TextLeft1 or _G[hoverTooltip:GetName() .. "TextLeft1"]
    if nameLine then
        nameLine:SetFontObject(GameTooltipText)
        nameLine:SetWordWrap(true)
        nameLine:SetNonSpaceWrap(true)
        nameLine:SetWidth(textWidth)
    end
    hoverTooltip:Show()
end)
-- The tooltip can only show while Edit Mode is on or Select waits, so the driver runs only then.
-- The registered editor starts it on Edit Mode entry, before that first frame, and stops it on
-- exit after hiding the tooltip; Select starts and stops it the same way outside Edit Mode.
-- Without an editor Edit Mode is never on and the driver stays parked.
hoverDriver:Hide()
function Data.SetWorldHoverActive(active)
    if active then
        hoverDriver:Show()
        return
    end
    if hoverTooltip:IsShown() then HideHoverTooltip() end
    hoverDriver:Hide()
end
