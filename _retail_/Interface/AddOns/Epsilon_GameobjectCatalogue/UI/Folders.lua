local ADDON, EditMode = ...
-- Catalogue folder tree: the corpus re-indexed by the file PATHS inside the GODI names.
--
-- A cold catalogue walks the corpus once and publishes every record's final leaf path into the
-- same native snapshot as Data. Later FrameXML reloads bind to the resident native hierarchy
-- synchronously and materialize only folders the player opens. The chunked Lua builder remains
-- the cold/fallback path and carries a token so invalidation safely orphans unfinished work.
--
-- Records are walked in Data's NAME PERMUTATION wherever it exists, which is what makes every
-- node's direct-file array BORN sorted: no per-node string sort at browse time.
--
-- Peer modules resolve at call time and are nil-guarded; the build refuses to start at all
-- unless Data.IsReady() -- a half-built index would produce a tree missing whole branches
-- with no way to notice.

local Folders = {}
Folders.stats = {}
local Policy = assert(EditMode.Cat.FolderPolicy, "FolderPolicy must load before Folders")

local CHUNK_BG, CHUNK_FG = 2000, 8000
local NATIVE_DERIVED_CHUNK = 500
local NATIVE_DERIVED_DELAY = 0.03
local nativeBacked = false

local function workBudget()
    local D = EditMode.Cat.Data
    return (D and D.WorkBudget and D.WorkBudget(CHUNK_BG, CHUNK_FG)) or CHUNK_FG
end

local function schedule(callback)
    local D = EditMode.Cat.Data
    if D and D.ScheduleWork and D.ScheduleWork(callback) then return end
    C_Timer.After(0, callback)
end

-- Native topology binding is instant, but its collection/visibility overlay still crosses the
-- Lua boundary per record. Keep that derived-only pass on a small background cadence even while
-- the panel promotes cold Data/folder construction to foreground slices.
local function derivedBudget()
    return nativeBacked and NATIVE_DERIVED_CHUNK or workBudget()
end

local function scheduleDerived(callback)
    local Work = EditMode.Cat.Work
    if nativeBacked and Work and Work.Schedule then
        Work.Schedule(callback, true)
    elseif nativeBacked then
        C_Timer.After(NATIVE_DERIVED_DELAY, callback)
    else
        schedule(callback)
    end
end

-- The semantic resolver is also used by classification before a tree exists.
Folders.PathForFile = Policy.PathForFile
Folders.AssetTypeForFile = Policy.AssetTypeForFile
local DirForRecord = Policy.DirForRecord

-- Category lens keys. Folder mode composes with the category rail (user request: "see only
-- folders there's m2s in"), so every node counts its recursive files per category AND per
-- category|subcategory -- the two keys a rail focus can produce.
local function CatKey(cat, sub)
    if not cat then return nil end
    local T = EditMode.Cat.Taxonomy
    if cat == ((T and T.ALL) or "ALL") then return nil end
    if sub then return cat .. "|" .. sub end
    return cat
end

-- Effective directory prefix per record index, filled during the walk. The tree places records
-- by their LISTFILE path, so a scoped search cannot test the GODI name (mostly bare filenames)
-- -- it has to ask the tree where the record actually went. O(1) here beats re-deriving it.
local dirOfRecord = {}
local topology

local root, index, ready, building = nil, {}, false, false
local token = 0
local filesSorted = false     -- true when the walk ran in name order (see header)

-- Collection visibility changes do not change a record's directory.  Keep the immutable path
-- index above alive and rebuild only these derived counters/sets.  A recount writes into an
-- off-side scratch table and swaps all nodes in one commit, so readers never observe a tree in
-- which half the folders describe one Collections revision and half describe another.
local derivedToken, derivedRevision = 0, nil
local derivedReady, derivedBuilding, derivedPending = false, false, false
local derivedTargetRevision
local activeDerived, derivedClassRevision
-- With an untouched native baseline, derivedByPath stores sparse count deltas. A full recount
-- replaces it with absolute counts and clears this flag; unopened folders stay native/lazy.
local nativeDerivedBaseline = false
local derivedByPath = {}
local committedView
local committedBlockedDisplayIDs

local function hasFlag(value, flag)
    value = tonumber(value) or 0
    return value % (flag + flag) >= flag
end

local function nativeFolderAPIReady()
    return type(EpsilonEditMode_CatalogueCacheFolderStatus) == "function"
        and type(EpsilonEditMode_CatalogueCacheFolderInfo) == "function"
        and type(EpsilonEditMode_CatalogueCacheFolderFillChildren) == "function"
        and type(EpsilonEditMode_CatalogueCacheFolderFillFiles) == "function"
        and type(EpsilonEditMode_CatalogueCacheFolderCount) == "function"
        and type(EpsilonEditMode_CatalogueCacheFolderBegin) == "function"
        and type(EpsilonEditMode_CatalogueCacheFolderStore) == "function"
        and type(EpsilonEditMode_CatalogueCacheFolderCommit) == "function"
end

local function anySetValue(set)
    if type(set) ~= "table" then return false end
    for _, value in pairs(set) do if value then return true end end
    return false
end

local function blockedDisplayID(set, displayid)
    return set and displayid and set[math.abs(displayid)] and true or false
end

local function recordUnspawnable(Data, recordIndex, displayid, fallbackSet)
    if Data and type(Data.IsRecordUnspawnable) == "function" then
        return Data.IsRecordUnspawnable(recordIndex, displayid) and true or false
    end
    return blockedDisplayID(fallbackSet, displayid)
end

local function fileAvailable(Data, fileid)
    return not Data.IsFileAvailable or Data.IsFileAvailable(fileid)
end

local function collectionCall(method, ...)
    local C = EditMode.Cat.Collections
    local fn = C and C[method]
    if type(fn) ~= "function" then return nil, false end
    local ok, value = pcall(fn, ...)
    if not ok then return nil, false end
    return value, true
end

local function currentCollectionRevision()
    local revision, ok = collectionCall("GetRevision")
    if not ok then return nil end
    return tonumber(revision) or revision
end

-- The membership view contract, over copied sets. Older Collections services expose only these.
-- Describe returns a file's effective collection IDs (or nil), whether it is collected, and
-- whether a collection hides it; Patch applies a later single-file edit.
local function setView(allCollected, hiddenFiles, collectionSets, collectionsByFile)
    local view, patched = {}, {}
    function view.Describe(fid)
        local snapshot = patched[fid]
        if snapshot then
            return next(snapshot.collections) and snapshot.collections or nil, snapshot.collected, snapshot.hidden
        end
        return collectionsByFile[fid], allCollected[fid] and true or false, hiddenFiles[fid] and true or false
    end
    function view.Contains(id, fid)
        local snapshot = patched[fid]
        if snapshot then return snapshot.collections[id] and true or false end
        local set = collectionSets[id]
        return set and set[fid] and true or false
    end
    function view.IsCollected(fid)
        local snapshot = patched[fid]
        if snapshot then return snapshot.collected end
        return allCollected[fid] and true or false
    end
    function view.IsHidden(fid)
        local snapshot = patched[fid]
        if snapshot then return snapshot.hidden end
        return hiddenFiles[fid] and true or false
    end
    function view.Patch(fid, snapshot) patched[fid] = snapshot end
    function view.IsEmpty()
        if anySetValue(allCollected) or anySetValue(hiddenFiles) then return false end
        for _, set in pairs(collectionSets) do
            if anySetValue(set) then return false end
        end
        return true
    end
    return view
end
committedView = setView({}, {}, {}, {})

-- One coherent, read-only membership view for an initial build or recount. Collections shares
-- its resolved folder sets with the view and copies only explicit rows, so a recount never
-- materializes every collection's members. Older services fall back to copied sets, reversed
-- once here to keep the 170k-record walk at O(records + effective memberships).
local function collectionSnapshot()
    local revision, ok = collectionCall("GetRevision")
    if not ok then return { available = false, revision = nil, view = setView({}, {}, {}, {}) } end
    local view = collectionCall("GetMembershipView")
    if type(view) == "table" then
        return { available = true, revision = tonumber(revision) or revision, view = view }
    end

    local allCollected = collectionCall("GetAllCollectedFileSet")
    local hiddenFiles = collectionCall("GetHiddenFileSet")
    local flat = collectionCall("Flatten")
    if type(allCollected) ~= "table" then allCollected = {} end
    if type(hiddenFiles) ~= "table" then hiddenFiles = {} end
    if type(flat) ~= "table" then flat = {} end

    local collectionSets, collectionsByFile = {}, {}
    for i = 1, #flat do
        local row = flat[i]
        local id = type(row) == "table" and (row.id or (row.node and row.node.id)) or nil
        if id then
            local set = collectionCall("GetEffectiveFileSet", id)
            if type(set) ~= "table" then set = {} end
            collectionSets[id] = set
            for fid in pairs(set) do
                local ids = collectionsByFile[fid]
                if not ids then ids = {}; collectionsByFile[fid] = ids end
                ids[id] = true
            end
        end
    end

    return {
        available = true,
        revision = tonumber(revision) or revision,
        view = setView(allCollected, hiddenFiles, collectionSets, collectionsByFile),
    }
end

-- A reusable target for one record's collection IDs; cleared after each use.
local recordIDs = {}
local function releaseIDs(ids)
    if ids == recordIDs then
        for id in pairs(ids) do ids[id] = nil end
    end
end

local function ApplyDerived(node)
    local entry = derivedByPath[node.path]
    node.visibleTotal = entry and entry.visibleTotal or 0
    node.visibleCnt = entry and entry.visibleCnt or {}
    node.collectedVisible = entry and entry.collectedVisible or 0
    node.collectionCnt = entry and entry.collectionCnt or {}
end

local function NativeNode(path, suppliedName, suppliedTotal, suppliedFlags, suppliedParent)
    local cached = index[path]
    if cached then return cached end
    local name, total, flags, parentPath = suppliedName, suppliedTotal, suppliedFlags, suppliedParent
    if name == nil then
        local ok
        ok, name, total, flags, parentPath = pcall(EpsilonEditMode_CatalogueCacheFolderInfo, path)
        if not ok or type(name) ~= "string" or tonumber(total) == nil
            or tonumber(flags) == nil or type(parentPath) ~= "string" then return nil end
    end
    local parent
    if path ~= "" then parent = NativeNode(parentPath) end
    local node = {
        folder = true,
        name = name,
        path = path,
        parent = parent,
        subs = {},
        files = {},
        total = tonumber(total) or 0,
        cnt = {},
        native = true,
        unfiled = hasFlag(flags, 1) or nil,
        epsilonVirtual = hasFlag(flags, 2) or nil,
        misc = hasFlag(flags, 4) or nil,
    }
    ApplyDerived(node)
    index[path] = node
    return node
end

local function NativeChildren(node)
    if node.nativeChildren then return node.nativeChildren end
    local paths, names, totals, flags = {}, {}, {}, {}
    local ok, n = pcall(EpsilonEditMode_CatalogueCacheFolderFillChildren,
        node.path, paths, names, totals, flags)
    n = ok and tonumber(n) or nil
    if not n then return {} end
    local out = {}
    for i = 1, n do
        local child = NativeNode(paths[i], names[i], totals[i], flags[i], node.path)
        if child then out[#out + 1] = child end
    end
    node.nativeChildren = out
    return out
end

local function NativeFiles(node)
    if node.nativeFiles then return node.nativeFiles end
    local out = {}
    local ok, n = pcall(EpsilonEditMode_CatalogueCacheFolderFillFiles, node.path, out)
    n = ok and tonumber(n) or nil
    if not n then out = {} end
    node.nativeFiles = out
    return out
end

local function NativeBaseCount(node, key)
    local D = EditMode.Cat.Data
    if D and type(D.CanUseNativeFolderCounts) == "function"
        and not D.CanUseNativeFolderCounts() then
        return 0
    end
    local ok, value = pcall(EpsilonEditMode_CatalogueCacheFolderCount,
        node.path, key or "")
    return ok and tonumber(value) or 0
end

-- Prefixes represented by only a handful of objects add navigation cost without making the
-- catalogue easier to scan. Fold those leaves into Misc once all records have been counted.
-- The Epsilon parent already owns the recursive totals, so only the destination leaf and each
-- moved record's effective search path need to change.
local function FoldSmallEpsilonGroups(D, myToken, done)
    local Work = EditMode.Cat.Work
    local function current() return myToken == token end
    local function collect(yield)
        return Policy.FoldSmallGroups(topology, yield)
    end
    local function sorted(misc)
        if not misc then done(); return end
        local sn = D and D.GetSearchName
        if sn then
            local names = {}
            local function less(a, b)
                if names[a] == nil then names[a] = sn(a) or "" end
                if names[b] == nil then names[b] = sn(b) or "" end
                return names[a] < names[b]
            end
            if Work then
                Work.Sort(misc.files, less, schedule, current, function(files)
                    misc.files, misc.sorted = files, true
                    done()
                end)
            else table.sort(misc.files, less); misc.sorted = true; done() end
        else done() end
    end
    if Work then Work.Run(collect, schedule, current, sorted)
    else sorted(collect(function() end)) end
end

-- ========================================================================================
-- Build
-- ========================================================================================
local function publishNativeFolderView(myToken, n, onDone)
    local Work = EditMode.Cat.Work
    local started = Work and Work.Wall() or 0
    Folders.stats.stage = "publishing"
    Folders.stats.publishCalls, Folders.stats.publishSlices = 0, 0
    Folders.stats.publishWorkMs, Folders.stats.maxPublishSliceMs = 0, 0
    Folders.stats.publishWallMs, Folders.stats.publishRows = 0, 0
    local function done(ok)
        if myToken ~= token then return end
        Folders.stats.publishWallMs = Work and math.max(0, Work.Wall() - started) or 0
        Folders.stats.publishResult = ok and "committed" or "unavailable or failed"
        if type(onDone) == "function" then onDone(ok and true or false) end
    end
    if not nativeFolderAPIReady() or n <= 0 then done(false); return end
    -- Data without a bound native generation (it is rebuilding, or the runtime is missing) has no
    -- native topology identity: publishing would file this tree under an all-zero identity that
    -- no later session can find.
    local D = EditMode.Cat.Data
    if D and type(D.CanUseNativeFolderIndex) == "function" and not D.CanUseNativeFolderIndex() then
        done(false); return
    end
    local ok, began = pcall(EpsilonEditMode_CatalogueCacheFolderBegin)
    if not ok or tonumber(began) ~= 1 then done(false); return end
    local i = 0
    local function commit()
        if myToken ~= token then return end
        local before = Work and Work.Now() or 0
        local commitOk, committed = pcall(EpsilonEditMode_CatalogueCacheFolderCommit)
        Folders.stats.publishCommitMs = Work and math.max(0, Work.Now() - before) or 0
        done(commitOk and tonumber(committed) == 1)
    end
    local function step()
        if myToken ~= token then return end
        local before = Work and Work.Now() or 0
        local deadline = Work and Work.Deadline()
        local maximum = math.min(i + workBudget(), n)
        repeat
            local limit = math.min(Work and 128 or workBudget(), maximum - i)
            local storedOk, stored = pcall(EpsilonEditMode_CatalogueCacheFolderStore,
                i + 1, limit, dirOfRecord)
            Folders.stats.publishCalls = Folders.stats.publishCalls + 1
            stored = storedOk and tonumber(stored) or 0
            if stored ~= limit then done(false); return end
            i = i + stored
            if myToken ~= token then return end
            -- Keep each bridge transfer small, but pay for several in a frame
            -- when their measured native cost fits the shared catalogue deadline.
        until i >= maximum or (Work and Work.Expired(deadline))
        local elapsed = Work and math.max(0, Work.Now() - before) or 0
        Folders.stats.publishRows = i
        Folders.stats.publishSlices = Folders.stats.publishSlices + 1
        Folders.stats.publishWorkMs = Folders.stats.publishWorkMs + elapsed
        Folders.stats.maxPublishSliceMs = math.max(Folders.stats.maxPublishSliceMs, elapsed)
        if i < n then schedule(step); return end
        -- Native commit/serialization is independently measured. Do not append it
        -- to a transfer slice that may already have used its entire budget.
        schedule(commit)
    end
    schedule(step)
end

local function snapshotNeedsDerived(snapshot, D)
    if not snapshot.available then return true end
    if D.HasUnavailableFiles and D.HasUnavailableFiles() then return true end
    -- Assignment/classification edits leave the immutable native topology usable but invalidate
    -- its persisted taxonomy counters. In that state a derived recount is required even when no
    -- collection, hidden-file, or blocklist overlay is active.
    if type(D.CanUseNativeFolderCounts) == "function" and not D.CanUseNativeFolderCounts() then
        return true
    end
    if not snapshot.view.IsEmpty() then return true end
    return type(D.HasUnspawnableOverlays) == "function" and D.HasUnspawnableOverlays() or false
end

function Folders.EnsureBuilt()
    if ready or building then return end
    local D = EditMode.Cat.Data
    if type(D) ~= "table" or type(D.IsReady) ~= "function" or not D.IsReady() then return end
    if type(D.GetCount) ~= "function" or type(D.GetSearchName) ~= "function" then return end

    token = token + 1
    local myToken = token
    building = true
    local Work = EditMode.Cat.Work
    local buildStarted = Work and Work.Wall() or 0
    Folders.stats = { stage = "building", buildWallMs = 0, cacheHit = false }
    local function recordReady(cacheHit)
        Folders.stats.stage, Folders.stats.cacheHit = "ready", cacheHit and true or false
        Folders.stats.buildWallMs = Work and math.max(0, Work.Wall() - buildStarted) or 0
    end
    -- An initial tree build can populate the derived counters in the same path walk.  If a
    -- collection mutation lands before the walk finishes, the path tree is still valid and a
    -- derived-only recount is queued against the newer revision.
    local snapshot = collectionSnapshot()
    local buildClassRevision = type(D.GetClassificationRevision) == "function"
        and D.GetClassificationRevision() or nil
    derivedClassRevision = buildClassRevision
    local blocked = type(D.IsRecordUnspawnable) ~= "function"
        and type(D.GetUnspawnableDisplayIDSet) == "function"
        and D.GetUnspawnableDisplayIDSet() or nil
    derivedReady, derivedBuilding = false, false
    nativeDerivedBaseline = false
    derivedByPath = {}
    index = {}
    dirOfRecord, topology = {}, nil

    -- A validated native Data generation may also contain the immutable folder view. Binding it
    -- is constant-time: root is the only Lua node created here, and no progress/timer is emitted.
    local canUseNative = type(D.CanUseNativeFolderIndex) == "function"
        and D.CanUseNativeFolderIndex() and nativeFolderAPIReady()
    if canUseNative then
        local statusOk, nativeReady = pcall(EpsilonEditMode_CatalogueCacheFolderStatus)
        if statusOk and tonumber(nativeReady) == 1 then
            nativeBacked = true
            filesSorted = true
            root = NativeNode("")
            if root then
                building, ready = false, true
                recordReady(true)
                committedView = snapshot.view
                committedBlockedDisplayIDs = blocked
                local needsDerived = snapshotNeedsDerived(snapshot, D)
                local current = currentCollectionRevision()
                nativeDerivedBaseline = not needsDerived
                derivedReady = snapshot.available and not needsDerived and current == snapshot.revision
                derivedRevision = derivedReady and snapshot.revision or nil
                EditMode.Cat.Fire("FOLDERS_READY")
                if derivedReady then
                    derivedPending = false
                    EditMode.Cat.Fire("FOLDERS_DERIVED_READY", derivedRevision, derivedToken)
                else
                    derivedPending = true
                    Folders.RecountDerived()
                end
                return
            end
        end
    end

    nativeBacked = false
    topology = Policy.NewTree()
    root, index, dirOfRecord = topology.root, topology.index, topology.paths

    local n = D.GetCount() or 0
    local ord, orderedIndex
    if type(D.GetOrderedIndex) == "function" then
        orderedIndex = D.GetOrderedIndex
    elseif type(D.GetNameOrder) == "function" then
        local o = D.GetNameOrder()
        -- Same contract as Searcher's: a permutation that does not cover the corpus would drop
        -- or duplicate records, so natural order (plus a lazy sort per node) is the degrade.
        if type(o) == "table" and #o == n then ord = o end
    end
    filesSorted = (orderedIndex ~= nil or ord ~= nil)

    if n <= 0 then
        building, ready = false, true
        recordReady(false)
        committedView = snapshot.view
        committedBlockedDisplayIDs = blocked
        local current = currentCollectionRevision()
        derivedReady = snapshot.available and current == snapshot.revision
        derivedRevision = derivedReady and snapshot.revision or nil
        EditMode.Cat.Fire("FOLDERS_READY")
        if derivedReady then
            derivedPending = false
            EditMode.Cat.Fire("FOLDERS_DERIVED_READY", derivedRevision, derivedToken)
        else
            derivedPending = true
            schedule(function() Folders.RecountDerived() end)
        end
        return
    end

    local i = 0
    local function step()
        if myToken ~= token then return end
        local Work = EditMode.Cat.Work
        local deadline = Work and Work.Deadline()
        local maximum = math.min(i + workBudget(), n)
        local getClass = D.GetClass
        -- Folders come from the stored object-list name; GetSearchName's patch label has no path.
        local storedName = D.GetStoredSearchName or D.GetSearchName
        repeat
        local stop = Work and math.min(i + 32, maximum) or maximum
        if type(D.PrepareReadBatch) == "function" then
            D.PrepareReadBatch(i + 1, stop - i, orderedIndex ~= nil)
        end
        while i < stop do
            i = i + 1
            local r = orderedIndex and orderedIndex(i) or (ord and ord[i] or i)
            local fid, did = D.Get(r)
            -- Do not fold this call into `getClass and getClass(r)`: Lua adjusts a function
            -- call inside a logical expression to one value, which silently discards `sub`.
            local cat, sub
            local isBlocked = recordUnspawnable(D, r, did, blocked)
            if isBlocked then
                cat, sub = "blocked", nil
            elseif getClass then
                cat, sub = getClass(r)
            end
            local ids, collected, hidden = snapshot.view.Describe(fid, recordIDs)
            local available = fileAvailable(D, fid)
            local globallyVisible = available and not hidden
            local collectedVisible = not isBlocked and globallyVisible and collected
            Policy.Place(topology, r, D.GetSearchName(r), DirForRecord(fid, storedName(r)),
                CatKey(cat, nil), sub and CatKey(cat, sub) or nil,
                globallyVisible, collectedVisible,
                available and not isBlocked and ids or nil)
            releaseIDs(ids)
        end
        until i >= maximum or (Work and Work.Expired(deadline))
        EditMode.Cat.Fire("FOLDERS_PROGRESS", i, n)
        if i < n then
            schedule(step)
        else
            -- Exact assignments are synchronous even while the cold tree is walking. A mixed
            -- taxonomy tree cannot be repaired by the derived-only recount (its raw counters are
            -- immutable there), so retire this token and restart against one classification epoch.
            if buildClassRevision ~= nil and type(D.GetClassificationRevision) == "function"
                and D.GetClassificationRevision() ~= buildClassRevision then
                Folders.Invalidate()
                schedule(function() Folders.EnsureBuilt() end)
                return
            end
            FoldSmallEpsilonGroups(D, myToken, function()
            -- FOLDERS_READY is the publication fence just as DATA_READY is for the object index.
            -- If the native write fails, this already-built Lua tree still becomes usable; the
            -- next reload merely takes the safe fallback and tries publication again.
            publishNativeFolderView(myToken, n, function()
                if buildClassRevision ~= nil and type(D.GetClassificationRevision) == "function"
                    and D.GetClassificationRevision() ~= buildClassRevision then
                    Folders.Invalidate()
                    schedule(function() Folders.EnsureBuilt() end)
                    return
                end
                building, ready = false, true
                recordReady(false)
                committedView = snapshot.view
                committedBlockedDisplayIDs = blocked
                local current = currentCollectionRevision()
                derivedReady = snapshot.available and current == snapshot.revision
                derivedRevision = derivedReady and snapshot.revision or nil
                EditMode.Cat.Fire("FOLDERS_READY")
                if derivedReady then
                    derivedPending = false
                    EditMode.Cat.Fire("FOLDERS_DERIVED_READY", derivedRevision, derivedToken)
                else
                    derivedPending = true
                    schedule(function() Folders.RecountDerived() end)
                end
            end)
            end)
        end
    end
    schedule(step)
end

local function clearListingCaches()
    for _, node in pairs(index) do
        node.entriesByKey = nil
        node.foldersByKey = nil
    end
end

local function scratchFor(scratch, node)
    local entry = scratch[node]
    if not entry then
        entry = { visibleTotal = 0, visibleCnt = {}, collectedVisible = 0, collectionCnt = {} }
        scratch[node] = entry
    end
    return entry
end

local function bumpScratch(scratch, leaf, key1, key2, globallyVisible, collectedVisible,
        collectionIDs)
    local node = leaf
    while node do
        local entry = scratchFor(scratch, node)
        if globallyVisible then
            entry.visibleTotal = entry.visibleTotal + 1
            if key1 then entry.visibleCnt[key1] = (entry.visibleCnt[key1] or 0) + 1 end
            if key2 then entry.visibleCnt[key2] = (entry.visibleCnt[key2] or 0) + 1 end
        end
        if collectedVisible then entry.collectedVisible = entry.collectedVisible + 1 end
        if collectionIDs then
            for id in pairs(collectionIDs) do
                entry.collectionCnt[id] = (entry.collectionCnt[id] or 0) + 1
            end
        end
        node = node.parent
    end
end

local function scratchForPath(scratch, path)
    local entry = scratch[path]
    if not entry then
        entry = { visibleTotal = 0, visibleCnt = {}, collectedVisible = 0, collectionCnt = {} }
        scratch[path] = entry
    end
    return entry
end

local function bumpPathEntry(entry, key1, key2, globallyVisible, collectedVisible, collectionIDs)
    if globallyVisible then
        entry.visibleTotal = entry.visibleTotal + 1
        if key1 then entry.visibleCnt[key1] = (entry.visibleCnt[key1] or 0) + 1 end
        if key2 then entry.visibleCnt[key2] = (entry.visibleCnt[key2] or 0) + 1 end
    end
    if collectedVisible then entry.collectedVisible = entry.collectedVisible + 1 end
    if collectionIDs then
        for id in pairs(collectionIDs) do
            entry.collectionCnt[id] = (entry.collectionCnt[id] or 0) + 1
        end
    end
end

-- Native folder nodes are intentionally lazy, so a derived recount accumulates by canonical path
-- without materializing every leaf back into Lua. Every slash-terminated prefix is an ancestor.
local function bumpScratchPath(scratch, path, key1, key2, globallyVisible, collectedVisible,
        collectionIDs)
    bumpPathEntry(scratchForPath(scratch, ""), key1, key2,
        globallyVisible, collectedVisible, collectionIDs)
    if type(path) ~= "string" then return end
    local pos = 1
    while true do
        local slash = path:find("/", pos, true)
        if not slash then break end
        bumpPathEntry(scratchForPath(scratch, path:sub(1, slash)), key1, key2,
            globallyVisible, collectedVisible, collectionIDs)
        pos = slash + 1
    end
end

local function bumpDelta(entry, row, before, after)
    if row.unavailable then return end
    local visible = (after.hidden and 0 or 1) - (before.hidden and 0 or 1)
    entry.visibleTotal = (entry.visibleTotal or 0) + visible
    entry.visibleCnt = entry.visibleCnt or {}
    if row.key1 then entry.visibleCnt[row.key1] = (entry.visibleCnt[row.key1] or 0) + visible end
    if row.key2 then entry.visibleCnt[row.key2] = (entry.visibleCnt[row.key2] or 0) + visible end
    if not row.blocked then
        local collected = (after.collected and not after.hidden and 1 or 0)
            - (before.collected and not before.hidden and 1 or 0)
        entry.collectedVisible = (entry.collectedVisible or 0) + collected
        entry.collectionCnt = entry.collectionCnt or {}
        for id in pairs(before.collections) do
            if not after.collections[id] then
                entry.collectionCnt[id] = (entry.collectionCnt[id] or 0) - 1
            end
        end
        for id in pairs(after.collections) do
            if not before.collections[id] then
                entry.collectionCnt[id] = (entry.collectionCnt[id] or 0) + 1
            end
        end
    end
end

-- Every display alias contributes a row count. Materialize only these records and reuse their
-- immutable paths both for an immediate delta and for a delta queued behind a full recount.
local function deltaRows(D, fid, indices, blockedFiles)
    if type(indices) ~= "table" then return nil end
    local rows, seen = {}, {}
    for i = 1, #indices do
        local record = tonumber(indices[i])
        if not record or record < 1 or record > D.GetCount() or record ~= math.floor(record) then
            return nil
        end
        if not seen[record] then
            local actual, did = D.Get(record)
            if actual ~= fid then return nil end
            seen[record] = true
            local blocked = recordUnspawnable(D, record, did, blockedFiles)
            local cat, sub
            if blocked then cat = "blocked"
            elseif D.GetClass then cat, sub = D.GetClass(record) end
            rows[#rows + 1] = {
                path = nativeBacked and D.GetFolderPath and D.GetFolderPath(record) or dirOfRecord[record],
                key1 = CatKey(cat, nil), key2 = sub and CatKey(cat, sub) or nil, blocked = blocked,
                unavailable = not fileAvailable(D, fid),
            }
        end
    end
    return rows
end

local function applyDelta(rows, before, after, scratch)
    local function apply(path, node, row)
        local entry
        if nativeBacked then entry = scratchForPath(scratch or derivedByPath, path)
        elseif scratch then entry = scratchFor(scratch, node)
        else entry = node end
        bumpDelta(entry, row, before, after)
        if not scratch then
            node = node or index[path]
            if node then
                if nativeBacked then ApplyDerived(node) end
                node.entriesByKey, node.foldersByKey = nil, nil
            end
        end
    end
    for _, row in ipairs(rows) do
        if nativeBacked then
            apply("", nil, row)
            local path, pos = row.path or "", 1
            while true do
                local slash = path:find("/", pos, true)
                if not slash then break end
                apply(path:sub(1, slash), nil, row)
                pos = slash + 1
            end
        else
            local node = index[row.path] or root
            while node do
                apply(nil, node, row)
                node = node.parent
            end
        end
    end
end

function Folders.ApplyCollectionChange(fid, details, indices)
    if type(details) ~= "table" or details.beforeRevision == nil or details.revision == nil
        or currentCollectionRevision() ~= details.revision or not ready or building then return false end
    local D = EditMode.Cat.Data
    local classRevision = D.GetClassificationRevision and D.GetClassificationRevision() or nil
    local pending = derivedBuilding and activeDerived or nil
    if pending then
        if pending.revision ~= details.beforeRevision or pending.classRevision ~= classRevision then
            return false
        end
    elseif not derivedReady or derivedRevision ~= details.beforeRevision
        or derivedClassRevision ~= classRevision then return false end

    local before, after, rows = details.beforeFile, details.afterFile
    if not details.membershipUnchanged then
        if type(before) ~= "table" or type(after) ~= "table" then return false end
        rows = deltaRows(D, fid, indices, pending and pending.blocked or committedBlockedDisplayIDs)
        if not rows then return false end
    end
    if pending then
        if rows then
            local change = pending.files[fid]
            if change then change.after = after
            else pending.files[fid] = { before = before, after = after, rows = rows } end
        end
        pending.revision, derivedTargetRevision = details.revision, details.revision
        return true
    end
    if rows then
        applyDelta(rows, before, after)
        committedView.Patch(fid, after)
    end
    derivedRevision, derivedTargetRevision = details.revision, details.revision
    EditMode.Cat.Fire("FOLDERS_DERIVED_READY", derivedRevision, derivedToken)
    return true
end

-- Rebuild visibility/membership counts without touching root, index, dirOfRecord, file arrays,
-- expansion paths, or the raw taxonomy counters. Item/metadata deltas can join an active pass;
-- other newer revisions cancel its token and start a fresh scratch pass. While the base tree
-- is absent or being constructed, a single pending bit carries the request to EnsureBuilt's
-- completion path.
function Folders.RecountDerived(requestedRevision, force)
    local current = currentCollectionRevision()
    if current == nil then
        derivedPending = true
        return false
    end
    requestedRevision = tonumber(requestedRevision) or requestedRevision or current

    if not ready or not root or building then
        derivedPending = true
        derivedTargetRevision = current
        return false
    end
    if not force and derivedBuilding and derivedTargetRevision == current then return true end
    if not force and derivedReady and derivedRevision == current then
        derivedPending = false
        return true
    end

    local D = EditMode.Cat.Data
    if type(D) ~= "table" or type(D.IsReady) ~= "function" or not D.IsReady()
        or type(D.GetCount) ~= "function" or type(D.Get) ~= "function" then
        derivedPending = true
        return false
    end

    local snapshot = collectionSnapshot()
    if not snapshot.available then
        derivedPending = true
        return false
    end
    local blocked = type(D.IsRecordUnspawnable) ~= "function"
        and type(D.GetUnspawnableDisplayIDSet) == "function"
        and D.GetUnspawnableDisplayIDSet() or nil

    derivedToken = derivedToken + 1
    local mine, baseToken, baseRoot = derivedToken, token, root
    local classRevision = type(D.GetClassificationRevision) == "function"
        and D.GetClassificationRevision() or nil
    derivedTargetRevision = snapshot.revision
    derivedBuilding, derivedPending = true, false
    local pending = { revision = snapshot.revision, classRevision = classRevision, blocked = blocked, files = {} }
    activeDerived = pending

    local scratch, n, i = {}, D.GetCount() or 0, 0
    local function finish()
        if mine ~= derivedToken or baseToken ~= token or baseRoot ~= root then return end
        if classRevision ~= nil and type(D.GetClassificationRevision) == "function"
            and D.GetClassificationRevision() ~= classRevision then
            derivedBuilding, derivedPending = false, true
            scheduleDerived(function()
                if mine == derivedToken then Folders.RecountDerived(nil, true) end
            end)
            return
        end
        local latest = currentCollectionRevision()
        if latest ~= pending.revision then
            derivedBuilding, derivedPending = false, true
            scheduleDerived(function()
                if mine == derivedToken then Folders.RecountDerived(latest) end
            end)
            return
        end

        for fid, change in pairs(pending.files) do
            applyDelta(change.rows, change.before, change.after, scratch)
            snapshot.view.Patch(fid, change.after)
        end
        snapshot.revision = pending.revision

        -- Atomic publication: every node receives the same revision before any consumer event
        -- can run.  Nodes with no records still get explicit empty structures, so stale counts
        -- from the previous revision cannot survive a zero transition.
        if nativeBacked then
            derivedByPath = scratch
            for _, node in pairs(index) do ApplyDerived(node) end
        else
            for _, node in pairs(index) do
                local entry = scratch[node]
                node.visibleTotal = entry and entry.visibleTotal or 0
                node.visibleCnt = entry and entry.visibleCnt or {}
                node.collectedVisible = entry and entry.collectedVisible or 0
                node.collectionCnt = entry and entry.collectionCnt or {}
            end
        end
        committedView = snapshot.view
        committedBlockedDisplayIDs = blocked
        derivedRevision = snapshot.revision
        derivedClassRevision = classRevision
        activeDerived = nil
        derivedReady, derivedBuilding, derivedPending = true, false, false
        nativeDerivedBaseline = false
        clearListingCaches()
        EditMode.Cat.Fire("FOLDERS_DERIVED_READY", derivedRevision, mine)
    end

    local function step()
        if mine ~= derivedToken or baseToken ~= token or baseRoot ~= root then return end
        local Work = EditMode.Cat.Work
        local deadline = Work and Work.Deadline()
        local maximum = math.min(i + derivedBudget(), n)
        local getClass = D.GetClass
        repeat
            local stop = math.min(i + (Work and 32 or derivedBudget()), maximum)
            if type(D.PrepareReadBatch) == "function" then
                D.PrepareReadBatch(i + 1, stop - i, false)
            end
            while i < stop do
                i = i + 1
                local fid, did = D.Get(i)
                local path = nativeBacked and D.GetFolderPath and D.GetFolderPath(i) or dirOfRecord[i]
                local leaf = not nativeBacked and (index[path] or root) or nil
                local cat, sub
                local isBlocked = recordUnspawnable(D, i, did, blocked)
                if isBlocked then
                    cat, sub = "blocked", nil
                elseif getClass then
                    cat, sub = getClass(i)
                end
                local ids, collected, hidden = snapshot.view.Describe(fid, recordIDs)
                local available = fileAvailable(D, fid)
                local visible = available and not hidden
                local key1, key2 = CatKey(cat, nil), sub and CatKey(cat, sub) or nil
                if nativeBacked then
                    bumpScratchPath(scratch, path, key1, key2,
                        visible, not isBlocked and visible and collected,
                        available and not isBlocked and ids or nil)
                else
                    bumpScratch(scratch, leaf, key1, key2,
                        visible, not isBlocked and visible and collected,
                        available and not isBlocked and ids or nil)
                end
                releaseIDs(ids)
            end
        until i >= maximum or (Work and Work.Expired(deadline))
        if i < n then scheduleDerived(step) else finish() end
    end

    if n <= 0 then finish() else scheduleDerived(step) end
    return true
end

-- Data rebuilt underneath us: every record index in the tree is now meaningless. The token
-- bump is what stops an in-flight build from finishing into a tree that has been dropped.
function Folders.Invalidate()
    token = token + 1
    derivedToken = derivedToken + 1
    root, index, ready, building = nil, {}, false, false
    dirOfRecord, topology = {}, nil
    nativeBacked = false
    filesSorted = false
    derivedRevision, derivedTargetRevision = nil, nil
    activeDerived, derivedClassRevision = nil, nil
    derivedReady, derivedBuilding, derivedPending = false, false, false
    nativeDerivedBaseline = false
    derivedByPath = {}
    committedView = setView({}, {}, {}, {})
    committedBlockedDisplayIDs = nil
end

-- The directory prefix a record was actually filed under ("world/azeroth/", or the unfiled
-- sentinel). Searcher scopes by this, never by the GODI name -- see the note at the top.
function Folders.PathOf(i)
    if nativeBacked then
        local D = EditMode.Cat.Data
        return D and type(D.GetFolderPath) == "function" and D.GetFolderPath(i) or nil
    end
    return dirOfRecord[i]
end

function Folders.IsReady()    return ready and root ~= nil end
function Folders.IsBuilding() return building end
function Folders.IsNativeBacked() return nativeBacked and ready and root ~= nil end
function Folders.IsDerivedReady()
    if not (ready and root and derivedReady) then return false end
    local current = currentCollectionRevision()
    return current == nil or current == derivedRevision
end
function Folders.GetRoot()    return root end

function Folders.GetNode(path)
    if not root then return nil end
    if path == nil or path == "" then return root end
    if nativeBacked then return NativeNode(path) end
    return index[path]
end

-- ========================================================================================
-- Browse listing
-- ========================================================================================
-- Subfolders first, alphabetical, with the synthetic unfiled bucket pinned last -- it is not
-- a path and never sorts as one.
local function ByName(a, b)
    if (a.misc and true or false) ~= (b.misc and true or false) then
        return not a.misc
    end
    if (a.unfiled and true or false) ~= (b.unfiled and true or false) then
        return not a.unfiled
    end
    return (a.name or "") < (b.name or "")
end

local function IsCollectionLens(cat)
    return type(cat) == "table" and cat.mode == "collections"
end

local function IsHiddenFromCatalogue(id)
    local F, T = EditMode.Cat.Filters, EditMode.Cat.Taxonomy
    if F and F.IsHiddenFromCatalogue then return F.IsHiddenFromCatalogue(id) end
    return T and T.IsHiddenFromAll and T.IsHiddenFromAll(id) or false
end

-- Use the same independent category hides as Searcher.
local function HiddenCategoryKeys()
    local T, F, keys = EditMode.Cat.Taxonomy, EditMode.Cat.Filters, {}
    for _, e in ipairs(T and T.Categories and T.Categories() or {}) do
        if e.id and IsHiddenFromCatalogue(e.id) then
            keys[#keys + 1] = e.id
        end
    end
    table.sort(keys)
    return keys
end

local function LensCacheKey(cat, sub)
    if IsCollectionLens(cat) then
        return "@collections:" .. tostring(cat.collectionId or "*")
    end
    local key = CatKey(cat, sub)
    return "@taxonomy:" .. tostring(key or "*") .. ":" .. (not key and table.concat(HiddenCategoryKeys(), "|") or "")
end

-- All omits hidden categories. Focused categories still omit hidden collection
-- members, while a named collection exposes its full descendant membership.
local function VisibleTotal(node)
    local native = nativeBacked and (nativeDerivedBaseline or not derivedReady)
    local counts = type(node.visibleCnt) == "table" and node.visibleCnt or node.cnt
    local total
    if native then
        total = NativeBaseCount(node, nil) + (derivedReady and (node.visibleTotal or 0) or 0)
    else
        total = tonumber(node.visibleTotal) or node.total or 0
    end
    for _, key in ipairs(HiddenCategoryKeys()) do
        if native then
            total = total - NativeBaseCount(node, key) - (derivedReady and (counts[key] or 0) or 0)
        else
            total = total - (counts[key] or 0)
        end
    end
    return math.max(0, total)
end

-- The Interactable lens is not a classification, so no node counts it. Its records are few: count
-- them by folder path on demand, with the same visibility rules RecordMatches applies, and keep
-- the counts until the data, its visibility or the collections' recount changes. The second
-- table counts the ones All lists (their own category not hidden), which All drops while the
-- lens is hidden.
local function InteractLens()
    local I = EditMode.Cat.Interactables
    return I and I.IsLens and I or nil
end

local lensCounts
local RecordMatches
local function InteractCounts()
    local I, D = InteractLens(), EditMode.Cat.Data
    if not (I and type(D) == "table" and ready) then return {}, {} end
    local key = table.concat({ tostring(token), tostring(derivedToken), tostring(derivedRevision),
        tostring(D.GetGeneration and D.GetGeneration()),
        tostring(D.GetClassificationRevision and D.GetClassificationRevision()),
        tostring(D.GetAvailabilityKey and D.GetAvailabilityKey()),
        table.concat(HiddenCategoryKeys(), ",") }, "|")
    if lensCounts and lensCounts.key == key and lensCounts.view == committedView then
        return lensCounts.byPath, lensCounts.inAll
    end
    local byPath, inAll = {}, {}
    local function bump(counts, path) counts[path] = (counts[path] or 0) + 1 end
    for _, record in ipairs((I.Records(D))) do
        if RecordMatches(record, I.LENS) then
            local c = type(D.GetClass) == "function" and D.GetClass(record) or nil
            local listed = not (c and IsHiddenFromCatalogue(c))
            bump(byPath, "")
            if listed then bump(inAll, "") end
            local path, pos = Folders.PathOf(record), 1
            while type(path) == "string" do
                local slash = path:find("/", pos, true)
                if not slash then break end
                bump(byPath, path:sub(1, slash))
                if listed then bump(inAll, path:sub(1, slash)) end
                pos = slash + 1
            end
        end
    end
    lensCounts = { key = key, view = committedView, byPath = byPath, inAll = inAll }
    return byPath, inAll
end

local function CountValue(node, cat, sub)
    local I = InteractLens()
    if I and I.IsLens(cat) then return InteractCounts()[node.path or ""] or 0 end
    if IsCollectionLens(cat) then
        if nativeBacked and not derivedReady then return 0 end
        local id = cat.collectionId
        if id == nil or id == "" then return node.collectedVisible or 0 end
        local counts = node.collectionCnt
        return (type(counts) == "table" and counts[id]) or 0
    end
    local key = CatKey(cat, sub)
    if not key then
        if not (I and I.IsHidden and I.IsHidden()) then return VisibleTotal(node) end
        local _, inAll = InteractCounts()
        return math.max(0, VisibleTotal(node) - (inAll[node.path or ""] or 0))
    end
    if nativeBacked and (nativeDerivedBaseline or not derivedReady) then
        return NativeBaseCount(node, key) + (derivedReady and (node.visibleCnt[key] or 0) or 0)
    end
    local counts = type(node.visibleCnt) == "table" and node.visibleCnt or node.cnt
    return counts[key] or 0
end

RecordMatches = function(recordIndex, cat, sub)
    local D = EditMode.Cat.Data
    if type(D) ~= "table" or type(D.Get) ~= "function" then return false end
    local fid, did = D.Get(recordIndex)
    if not fileAvailable(D, fid) then return false end
    local isBlocked = recordUnspawnable(D, recordIndex, did, committedBlockedDisplayIDs)
    if IsCollectionLens(cat) then
        if isBlocked then return false end
        local id = cat.collectionId
        if id == nil or id == "" then
            return committedView.IsCollected(fid) and not committedView.IsHidden(fid) and true or false
        end
        return committedView.Contains(id, fid)
    end

    if committedView.IsHidden(fid) then return false end
    if cat == "blocked" then return isBlocked end
    if isBlocked then return false end
    local I = InteractLens()
    if I and I.IsLens(cat) then return I.IsRecord(D, recordIndex) end
    local c, s
    if type(D.GetClass) == "function" then c, s = D.GetClass(recordIndex) end
    local key = CatKey(cat, sub)
    if key then return c and CatKey(c, sub and s or nil) == key or false end
    if c and IsHiddenFromCatalogue(c) then return false end
    -- A hidden Interactable leaves its models out of All, by display as the grid does.
    if I and I.IsHidden and I.IsHidden() and did and I.Displays(D)[math.abs(did)] then return false end
    return true
end

-- Returns { <folder node>, ... , <record index>, ... }: Grid tells the two apart by type.
-- Old positional taxonomy callers remain valid; collection callers pass the structured lens
-- `{ mode = "collections", collectionId = idOrNil }` in the `cat` position.
function Folders.ListEntries(node, cat, sub)
    if type(node) ~= "table" then return {} end
    local ck = LensCacheKey(cat, sub)
    node.entriesByKey = node.entriesByKey or {}
    local cached = node.entriesByKey[ck]
    if cached then return cached end

    local out = {}
    local children = nativeBacked and node.native and NativeChildren(node) or node.subs or {}
    for _, child in pairs(children) do
        if CountValue(child, cat, sub) > 0 then out[#out + 1] = child end
    end
    table.sort(out, ByName)

    local files = nativeBacked and node.native and NativeFiles(node) or node.files
    if not (filesSorted or node.sorted) then
        local D = EditMode.Cat.Data
        local sn = (type(D) == "table") and D.GetSearchName or nil
        if sn then table.sort(files, function(a, b) return (sn(a) or "") < (sn(b) or "") end) end
        node.sorted = true
    end
    for i = 1, #files do
        local recordIndex = files[i]
        if RecordMatches(recordIndex, cat, sub) then out[#out + 1] = recordIndex end
    end

    node.entriesByKey[ck] = out
    return out
end

-- ========================================================================================
-- Tree listing
-- ========================================================================================
-- Subfolders only, filtered by the exact same CountValue contract as ListEntries.  The arrays
-- are cached by lens and cleared atomically whenever a derived recount commits.
function Folders.ListFolders(node, cat, sub)
    if type(node) ~= "table" then return {} end
    node.foldersByKey = node.foldersByKey or {}
    local ck = LensCacheKey(cat, sub)
    local cached = node.foldersByKey[ck]
    if cached then return cached end

    local out = {}
    local children = nativeBacked and node.native and NativeChildren(node) or node.subs or {}
    for _, child in pairs(children) do
        if CountValue(child, cat, sub) > 0 then out[#out + 1] = child end
    end
    table.sort(out, ByName)

    node.foldersByKey[ck] = out
    return out
end

-- Recursive count under a node for the focused category (header/count line).
function Folders.CountFor(node, cat, sub)
    if type(node) ~= "table" then return 0 end
    return CountValue(node, cat, sub)
end

EditMode.Cat.Folders = Folders
