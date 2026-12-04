local ADDON, Catalogue = ...
-- Row totals are independent asynchronous queries. Keep at most one count ticket alive,
-- release it immediately after Poll, and never materialize or replace the grid's results.
local Counts = {}
local generation, ticket, visibility = 0, nil, 0
local request
local function cancelTicket()
    if ticket then
        local id = ticket; ticket = nil
        local cancel, release = _G.EpsilonEditMode_CatalogueQueryCancel, _G.EpsilonEditMode_CatalogueQueryRelease
        if type(cancel) == "function" then pcall(cancel, id) end
        if type(release) == "function" then pcall(release, id) end
    end
end
function Counts.Cancel()
    generation = generation + 1; cancelTicket()
    if request then request.running, request.callback, request.activeSpec = false, nil, nil end
end
function Counts.Invalidate()
    Counts.Cancel()
    request = nil
end
-- Recount only the rows a change affects. Their previous totals stay on screen until the new
-- ones land; unrelated completed rows and an unrelated active native ticket stay intact.
local function refreshRows(affected)
    local work = request
    if not work then return end
    local dirty = false
    for _, spec in ipairs(work.specs) do
        if affected(spec) then
            dirty = true
            if work.values[spec.key] ~= nil then work.stale[spec.key] = true end
        end
    end
    if not dirty then return end
    work.complete = false
    if work.activeSpec and affected(work.activeSpec) then Counts.Cancel() end
end
-- Favorites only affect their own row and All when Favorites is hidden there.
function Counts.InvalidateFavorites()
    local F = Catalogue.Cat.Filters
    local hidden = F and F.IsFavoritesHidden and F.IsFavoritesHidden()
    refreshRows(function(spec) return spec.favoritesOnly or (spec.key == "all" and hidden) end)
end
-- Category, subtype and Favorites eyes only filter All (see Context). Category, Favorites and
-- collection rows count their own scope whatever is hidden from All, so they keep their totals.
local function readsVisibility(spec) return spec.key == "all" end
function Counts.InvalidateVisibility()
    visibility = visibility + 1
    refreshRows(readsVisibility)
end
-- All and category rows leave members of hidden collections out. Collection and Favorites rows
-- count their own scope whatever is hidden (see Context).
local function readsHiddenFiles(spec)
    return not spec.collectionId and not spec.favoritesOnly
end
local function schedule(fn)
    local W = Catalogue.Cat.Work
    if W and W.Schedule and W.Schedule(fn, true) then return end
    C_Timer.After(0, fn)
end
local function collectionRevision()
    local C = Catalogue.Cat.Collections
    return C and C.GetRevision and C.GetRevision()
end
local function requestKey(specs, query, D, revision)
    local parts = {}
    local function add(value)
        local text = value == nil and "" or tostring(value)
        parts[#parts + 1] = type(value):sub(1, 1) .. #text .. ":" .. text
    end
    add(D); add(D.GetGeneration and D.GetGeneration())
    add(D.GetClassificationRevision and D.GetClassificationRevision())
    add(D.GetAvailabilityKey and D.GetAvailabilityKey())
    add(revision == nil and collectionRevision() or revision); add(D.GetCount())
    add(query.text or ""); add(query.folder or "")
    -- The expansion and multi-skin filters hide models from every row.
    local Expansions, Skins = Catalogue.Cat.Expansions, Catalogue.Cat.Skins
    add(Expansions and Expansions.Key() or ""); add(Skins and Skins.Key() or "")
    -- Focus, sorting, row colors and expansion do not change sidebar totals.
    -- Each row already supplies its own category, collection and favorites scope.
    for _, spec in ipairs(specs) do
        add(spec.key); add(spec.cat or "ALL"); add(spec.sub)
        add(spec.collectionId); add(spec.favoritesOnly and true or false)
    end
    return table.concat(parts)
end
local function inputsReady(query)
    local W, C, F = Catalogue.Cat.Wiring, Catalogue.Cat.Collections, Catalogue.Cat.Folders
    if W and W.IsListingReady and not W.IsListingReady() then return false end
    if C and C.IsResolvingFolderMembership and C.IsResolvingFolderMembership() then return false end
    if (query.folder or "") ~= "" and not (F and F.IsReady and F.IsReady()) then return false end
    return true
end
local function readinessChanged()
    if not request then return end
    local D, S = Catalogue.Cat.Data, Catalogue.Cat.Searcher
    if not (D and D.IsReady and D.IsReady())
        or request.key ~= requestKey(request.specs, S.GetQuery(), D) then Counts.Invalidate() end
end
-- Display-ID sets change only with the data generation or classification revision (a learned
-- miss advances it), so build them once per revision instead of once per count row.
local displaySets = {}
local function displaySetsFor(D)
    local gen = D.GetGeneration and D.GetGeneration()
    local rev = D.GetClassificationRevision and D.GetClassificationRevision()
    if displaySets.data ~= D or displaySets.generation ~= gen or displaySets.revision ~= rev then
        local all = D.GetUnspawnableDisplayIDSet and D.GetUnspawnableDisplayIDSet() or {}
        displaySets = { data = D, generation = gen, revision = rev, all = all,
            native = D.GetNativeExcludedDisplayIDSet and D.GetNativeExcludedDisplayIDSet() or all }
    end
    return displaySets
end
-- `shared` carries the inputs every row of one pass reads. A patch context leaves collection and
-- hidden-file membership empty: CollectionChanged sets the one changed file before each match.
function Counts.Context(spec, query, shared, patch)
    local D, C, F, T = Catalogue.Cat.Data, Catalogue.Cat.Collections, Catalogue.Cat.Filters, Catalogue.Cat.Taxonomy
    local I = Catalogue.Cat.Interactables
    shared = shared or {}
    -- An eye toggled during a pass leaves later rows running; All rereads the newer choice.
    if not shared.hidden or shared.visibility ~= visibility then
        local hidden = {}
        for _, row in ipairs(T and T.Categories and T.Categories() or {}) do
            if F and F.IsHiddenFromCatalogue(row.id) then hidden[row.id] = true end
        end
        shared.hidden = hidden
        shared.visibility = visibility
    end
    local collectionSet, hiddenFiles
    if spec.collectionId then
        collectionSet = patch and {} or C.GetEffectiveFileSet(spec.collectionId)
    elseif readsHiddenFiles(spec) and C then
        if patch then hiddenFiles = {}
        else
            -- A collection edit can patch a running pass; later rows read the newer revision.
            local revision = collectionRevision()
            if not shared.hiddenFiles or shared.hiddenRevision ~= revision then
                shared.hiddenFiles, shared.hiddenRevision = C.GetHiddenFileSet(), revision
            end
            hiddenFiles = shared.hiddenFiles
        end
    end
    local sets, all = displaySetsFor(D), readsVisibility(spec)
    local Expansions, Skins = Catalogue.Cat.Expansions, Catalogue.Cat.Skins
    local hiddenKey = (Expansions and Expansions.Key() or "") .. "|" .. (Skins and Skins.Key() or "")
        .. "|" .. (D.GetAvailabilityKey and D.GetAvailabilityKey() or "")
    if shared.expansionKey ~= hiddenKey or shared.expansionChunks == false then
        shared.expansionKey = hiddenKey
        shared.expansionHidden = Expansions and Expansions.HiddenTest() or nil
        shared.expansionChunks = Expansions and Expansions.HiddenChunks() or nil
        -- Multi-skin models join the expansion filter's hidden files (Skins.lua).
        if Skins then
            shared.expansionHidden = Skins.WithTest(shared.expansionHidden)
            shared.expansionChunks = Skins.WithChunks(shared.expansionChunks)
        end
        if D.WithAvailabilityTest then shared.expansionHidden = D.WithAvailabilityTest(shared.expansionHidden) end
        if D.WithAvailabilityChunks then shared.expansionChunks = D.WithAvailabilityChunks(shared.expansionChunks) end
    end
    local ctx = { Data = D, cat = spec.cat or "ALL", sub = spec.sub,
        expression = Catalogue.Cat.Searcher.CountExpression(query.text or ""), folder = query.folder or "",
        mode = spec.collectionId and "collections" or "catalogue", collectionId = spec.collectionId,
        wantAll = (spec.cat or "ALL") == "ALL", needDid = spec.favoritesOnly,
        taxonomyHidden = all and shared.hidden or nil,
        collectionSet = collectionSet, hiddenFiles = hiddenFiles,
        favs = spec.favoritesOnly and Catalogue.db.catalogue.favorites or nil,
        hiddenFavorites = all and F and F.IsFavoritesHidden and F.IsFavoritesHidden()
            and Catalogue.db.catalogue.favorites or nil,
        -- A hidden Interactable leaves its models out of All.
        hiddenLens = all and I and I.LENS and shared.hidden[I.LENS] and I.Displays(D) or nil,
        isRecordUnspawnable = D.IsRecordUnspawnable,
        unspawnableDisplayIDs = sets.all, nativeExcludedDisplayIDs = sets.native,
        expansionHidden = shared.expansionHidden, expansionChunks = shared.expansionChunks }
    return ctx
end
-- A single dropped FileID changes only its effective collection ancestors and,
-- when hidden membership changes, its category/All rows. Patch completed totals
-- using every display alias; unrelated totals and in-flight tickets stay intact.
function Counts.CollectionChanged(reason, id, fileid, details)
    local work = request
    if not work then return end
    local D, S = Catalogue.Cat.Data, Catalogue.Cat.Searcher
    local q, revision = S.GetQuery(), collectionRevision()
    -- Showing or hiding a collection rebuilds the store without a revision delta. If nothing
    -- else changed since this pass was keyed, recount only All and categories; collection and
    -- Favorites totals stay, and every total stays on screen until its recount lands.
    if reason == "visibility" then
        if work.collectionsRevision == nil
            or requestKey(work.specs, q, D, work.collectionsRevision) ~= work.key then
            Counts.Invalidate(); return
        end
        refreshRows(readsHiddenFiles)
        work.key, work.collectionsRevision = requestKey(work.specs, q, D), revision
        return
    end
    if type(details) ~= "table" or details.revision ~= revision or
        requestKey(work.specs, q, D, details.beforeRevision or revision) ~= work.key then
        Counts.Invalidate(); return
    end
    local before, after = details.beforeFile, details.afterFile
    if not details.membershipUnchanged and (not fileid or type(before) ~= "table" or type(after) ~= "table"
        or type(before.collections) ~= "table" or type(after.collections) ~= "table") then
        Counts.Invalidate(); return
    end
    local function affected(spec)
        if details.membershipUnchanged then return false end
        if spec.collectionId then
            return not not before.collections[spec.collectionId] ~= not not after.collections[spec.collectionId]
        end
        return not spec.favoritesOnly and (not not before.hidden ~= not not after.hidden)
    end
    local indices = fileid and D.GetFileIndices and D.GetFileIndices(fileid)
    if type(indices) == "table" then
        local seen = {}
        for _, index in ipairs(indices) do
            if type(index) ~= "number" or index < 1 or index > D.GetCount() or index ~= math.floor(index)
                or seen[index] or D.Get(index) ~= fileid then indices = nil; break end
            seen[index] = true
        end
    else indices = nil end
    local cancel = work.activeSpec and affected(work.activeSpec)
    local shared = {}
    for _, spec in ipairs(work.specs) do
        -- A row already waiting for its recount reads the newer membership when it runs.
        if affected(spec) and not work.stale[spec.key] then
            local total = work.values[spec.key]
            if total ~= nil and indices then
                local ctx = Counts.Context(spec, q, shared, true)
                local function matches(snapshot, index)
                    if ctx.collectionSet then ctx.collectionSet[fileid] = snapshot.collections[spec.collectionId] and true or nil end
                    if ctx.hiddenFiles then ctx.hiddenFiles[fileid] = snapshot.hidden and true or nil end
                    return S.MatchCountRecord(ctx, index) and 1 or 0
                end
                for _, index in ipairs(indices) do total = total - matches(before, index) + matches(after, index) end
                work.values[spec.key] = total >= 0 and total <= D.GetCount() and total or nil
            else work.values[spec.key] = nil end
            if work.values[spec.key] == nil then work.complete = false end
        end
    end
    if cancel then Counts.Cancel() end
    work.key, work.collectionsRevision = requestKey(work.specs, q, D), revision
end
function Counts.Request(specs, callback)
    local D = Catalogue.Cat.Data
    if not (D and D.IsReady and D.IsReady()) then Counts.Invalidate(); return end
    local S, q = Catalogue.Cat.Searcher, Catalogue.Cat.Searcher.GetQuery()
    local key = requestKey(specs, q, D)
    if request and request.key ~= key then Counts.Invalidate() end
    -- Never turn unresolved folder paths or collection membership into a zero.
    -- Listing scans own the native worker; their result event resumes missing rows.
    if not inputsReady(q) or (S.IsScanning and S.IsScanning()) then Counts.Cancel(); return end
    -- Counting an active expansion filter in Lua would rescan the corpus for every row. Wait
    -- for its file chunks; EXPANSION_INDEX_READY refreshes the side panel, which asks again.
    local Expansions = Catalogue.Cat.Expansions
    if Expansions and Expansions.HiddenChunks() == false then Counts.Cancel(); return end
    if not request then request = { key = key, values = {}, stale = {} } end
    local work = request
    work.specs = specs
    local beforeCallback = generation
    work.callback = callback
    -- Subscribe to the existing pass instead of cancelling it on RESULTS_UPDATED.
    -- Keep completed rows across PANEL_HIDDEN so reopening resumes unfinished rows.
    if next(work.values) or work.complete then callback(work.values, work.complete == true) end
    if generation ~= beforeCallback or request ~= work or work.running or work.complete then return end
    work.running = true
    local gen = generation
    local dataGen = D.GetGeneration and D.GetGeneration()
    local classRev = D.GetClassificationRevision and D.GetClassificationRevision()
    work.collectionsRevision = collectionRevision()
    local n, values, shared = D.GetCount(), work.values, {}
    local function current()
        if gen ~= generation then return false end
        local latest = S.GetQuery()
        if D ~= Catalogue.Cat.Data or not D.IsReady() or (D.GetGeneration and D.GetGeneration() ~= dataGen)
            or (D.GetClassificationRevision and D.GetClassificationRevision() ~= classRev)
            or collectionRevision() ~= work.collectionsRevision
            or (latest.text or "") ~= (q.text or "") or (latest.folder or "") ~= (q.folder or "") then
            Counts.Invalidate(); return false
        end
        if not inputsReady(latest) or (S.IsScanning and S.IsScanning()) then Counts.Cancel(); return false end
        return true
    end
    local nextRow
    nextRow = function()
        if not current() then return end
        -- A favorite edit or an eye may dirty a row earlier in this pass. Pick the first
        -- missing or stale total without repeating any completed, unaffected rows.
        local spec
        for _, row in ipairs(work.specs) do
            if values[row.key] == nil or work.stale[row.key] then spec = row; break end
        end
        work.activeSpec = spec
        if not spec then
            work.running, work.complete = false, true
            work.callback(values, true); return
        end
        local ctx = Counts.Context(spec, q, shared)
        local function done(count)
            if not current() then return end
            values[spec.key], work.stale[spec.key], work.activeSpec = count, nil, nil
            work.callback(values, false)
            schedule(nextRow)
        end
        local function fallback()
            cancelTicket()
            local from, count = 1, 0
            local step
            step = function()
                if not current() then return end
                local W = Catalogue.Cat.Work
                local deadline = W and W.Deadline()
                local maximum = math.min(n, from + (W and 8000 or 256) - 1)
                -- Use the available background time, while checking the shared
                -- deadline between small native reads. A cheap count must not
                -- spend hundreds of frames yielding after only 256 records.
                repeat
                    local last = math.min(maximum, from + 31)
                    if D.PrepareReadBatch then D.PrepareReadBatch(from, last - from + 1, false) end
                    for r = from, last do if S.MatchCountRecord(ctx, r) then count = count + 1 end end
                    from = last + 1
                until from > maximum or (W and W.Expired(deadline))
                if from <= n then schedule(step) else done(count) end
            end
            schedule(step)
        end
        -- The native index knows nothing of the Interactable lens. Count its few records with
        -- the grid's own predicate, so the total always matches the listing.
        local I = Catalogue.Cat.Interactables
        if I and I.IsLensContext and I.IsLensContext(ctx) then
            cancelTicket()
            local count = 0
            for _, record in ipairs((I.Records(D))) do
                if S.MatchCountRecord(ctx, record) then count = count + 1 end
            end
            done(count)
            return
        end
        local native = D.CanUseNativeSearch and D.CanUseNativeSearch()
        for _, name in ipairs({ "Begin", "Append", "Commit", "Poll", "Cancel", "Release" }) do
            if type(_G["EpsilonEditMode_CatalogueQuery" .. name]) ~= "function" then native = false end
        end
        if not native then fallback(); return end
        local hidden = {}; for id in pairs(ctx.taxonomyHidden or {}) do hidden[#hidden + 1] = id end
        local flags = (ctx.wantAll and 1 or 0) + (ctx.collectionId and 2 or 0)
            + (ctx.favs and 8 or 0) + (ctx.sub and 32 or 0)
        local ok, id = pcall(EpsilonEditMode_CatalogueQueryBegin, "lookup-v1", q.text or "",
            ctx.cat, ctx.sub or "", ctx.folder, flags, hidden, #hidden)
        if not ok or type(id) ~= "number" or id <= 0 then fallback(); return end
        ticket = id
        local excluded = ctx.nativeExcludedDisplayIDs
        if ctx.hiddenFavorites or ctx.hiddenLens then
            excluded = {}; for did in pairs(ctx.nativeExcludedDisplayIDs) do excluded[did] = true end
            for did in pairs(ctx.hiddenFavorites or {}) do excluded[math.abs(did)] = true end
            for did in pairs(ctx.hiddenLens or {}) do excluded[did] = true end
        end
        local scopes = { ctx.collectionSet or {}, ctx.hiddenFiles or {}, excluded, ctx.favs or {} }
        local field, cursor = 1, nil
        local chunks, chunk = ctx.expansionChunks or {}, 1
        local function poll()
            if not current() then return end
            local success, status, count = pcall(EpsilonEditMode_CatalogueQueryPoll, id)
            if not success or status == 2 or status == 3 then fallback(); return end
            if status == 0 then C_Timer.After(0.02, poll); return end
            if status ~= 1 or type(count) ~= "number" or count < 0 or count > n
                or count ~= math.floor(count) then fallback(); return end
            ticket = nil; pcall(EpsilonEditMode_CatalogueQueryRelease, id)
            if not S.WalkFileNames then done(count); return end
            -- The native index knows stored names only; add the rows only a file name finds.
            local extra = 0
            S.WalkFileNames(ctx, current, function() extra = extra + 1 end, function() done(count + extra) end)
        end
        local upload
        upload = function()
            if not current() then return end
            local W = Catalogue.Cat.Work
            local deadline, visited = W and W.Deadline(), 0
            -- Keep the bridge's bounded transfer size, but do not add a frame
            -- of delay for every 128 members of every sidebar collection.
            -- A slice that ran out during the expansion chunks resumes after the scopes.
            while field <= 4 do
                local batch = {}
                for _ = 1, 128 do
                    local enabled; cursor, enabled = next(scopes[field], cursor)
                    if cursor == nil then break end
                    visited = visited + 1
                    if enabled and type(cursor) == "number" then batch[#batch + 1] = cursor end
                end
                if #batch > 0 then
                    local success, stored = pcall(EpsilonEditMode_CatalogueQueryAppend, id, field, batch, #batch)
                    if not success or stored ~= 1 then fallback(); return end
                end
                if cursor == nil then field = field + 1 end
                if visited >= 4096 or not W or W.Expired(deadline) then break end
            end
            if field <= 4 then schedule(upload); return end
            -- Models of hidden expansions join the hidden files, already in transfer-sized chunks.
            while chunk <= #chunks do
                local success, stored = pcall(EpsilonEditMode_CatalogueQueryAppend, id, 2, chunks[chunk], #chunks[chunk])
                if not success or stored ~= 1 then fallback(); return end
                chunk = chunk + 1
                if not W or W.Expired(deadline) then break end
            end
            if chunk <= #chunks then schedule(upload); return end
            local success, committed = pcall(EpsilonEditMode_CatalogueQueryCommit, id)
            if not success or committed ~= 1 then fallback(); return end
            C_Timer.After(0.02, poll)
        end
        schedule(upload)
    end
    schedule(nextRow)
end
Catalogue.Cat.SideCounts = Counts
-- These mutations affect membership or matching even if the visible query stays
-- the same. Ordinary result publication and category selection are not mutations.
for _, event in ipairs({ "ASSIGNMENTS_CHANGED", "BLOCKLIST_CHANGED" }) do
    Catalogue.Cat.On(event, Counts.Invalidate)
end
Catalogue.Cat.On("MISC_VISIBILITY_CHANGED", Counts.InvalidateVisibility)
Catalogue.Cat.On("EXPANSION_FILTER_CHANGED", Counts.Invalidate)
Catalogue.Cat.On("SKIN_FILTER_CHANGED", Counts.Invalidate)
-- Readiness may be announced again without changing any count input. Root totals
-- also do not depend on the later publication of folder topology.
for _, event in ipairs({ "DATA_READY", "CLASSIFICATION_READY", "FOLDERS_READY" }) do
    Catalogue.Cat.On(event, readinessChanged)
end
Catalogue.Cat.On("COLLECTIONS_CHANGED", Counts.CollectionChanged)
Catalogue.Cat.On("FAVORITES_CHANGED", Counts.InvalidateFavorites)
