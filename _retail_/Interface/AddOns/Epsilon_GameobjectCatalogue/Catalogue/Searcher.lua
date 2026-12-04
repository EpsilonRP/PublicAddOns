local ADDON, EditMode = ...
-- Catalogue search: query state -> ordered Data record indices or a paged native handle.
--
-- The 0.25s debounce coalesces typing into scans, including one-character queries.
-- NAME sorting walks Data's persisted name
-- permutation, so the result array is born sorted and no ~41k string sort runs at query time.
-- Every scan carries a generation token: a newer scan orphans the in-flight one mid-chunk.
--
-- Peer modules are reached through EditMode.Cat at CALL time and are all nil-guarded -- this file is
-- correct whether or not Taxonomy / Categories / Filters / Data / Folders have loaded yet.

local Searcher = {}

Searcher.MIN_CHARS = 1
Searcher.DEBOUNCE  = 0.25
local CHUNK_BG, CHUNK_FG = 2000, 8000

local function workBudget()
    local D = EditMode.Cat.Data
    return (D and D.WorkBudget and D.WorkBudget(CHUNK_BG, CHUNK_FG)) or CHUNK_FG
end

local function schedule(callback)
    local D = EditMode.Cat.Data
    if D and D.ScheduleWork and D.ScheduleWork(callback) then return end
    C_Timer.After(0, callback)
end

-- Taxonomy owns the ALL sentinel; the literal is its documented value and only ever used as the
-- pre-load fallback (and as q.cat's seed, healed by the first SetFocus).
local function ALLID()
    local T = EditMode.Cat.Taxonomy
    return (T and T.ALL) or "ALL"
end

-- { [catId] = true } for every category ALL leaves out. Rebuilt per scan from Taxonomy (cheap:
-- a handful of categories) so a taxonomy edit needs no change here, and nil when nothing is
-- hidden so the scan can skip the test entirely.
local function HiddenSet()
    local T = EditMode.Cat.Taxonomy
    if not (T and T.Categories and T.IsHiddenFromAll) then return nil end
    local F = EditMode.Cat.Filters
    local isHidden = F and F.IsHiddenFromCatalogue or T.IsHiddenFromAll
    local set
    for _, e in ipairs(T.Categories()) do
        if e.id and isHidden(e.id) then
            set = set or {}
            set[e.id] = true
        end
    end
    return set
end

-- Utf8toWStr rejects the entire input on malformed UTF-8. A valid prefix of an
-- invalid name must not match; overlong encodings and surrogate values fail too.
local function validUtf8(text)
    local i, size = 1, #text
    while i <= size do
        local a, b, c, d = text:byte(i, i + 3)
        if a < 128 then i = i + 1
        elseif a >= 194 and a <= 223 and b and b >= 128 and b <= 191 then
            i = i + 2
        elseif a >= 224 and a <= 239 and b and c
            and b >= (a == 224 and 160 or 128) and b <= (a == 237 and 159 or 191)
            and c >= 128 and c <= 191 then
            i = i + 3
        elseif a >= 240 and a <= 244 and b and c and d
            and b >= (a == 240 and 144 or 128) and b <= (a == 244 and 143 or 191)
            and c >= 128 and c <= 191 and d >= 128 and d <= 191 then
            i = i + 4
        else return false end
    end
    return true
end

-- Match EpsilonCore Util.h::wcharToLower exactly, without Unicode normalization
-- or extra case mappings supplied by the host locale.
local function lowerName(value)
    local text = tostring(value or "")
    if not text:find("[\128-\255]") then return text:lower() end
    if not validUtf8(text) then return nil end
    -- Lua 5.1 string.lower can apply the host locale to individual UTF-8 bytes.
    text = text:gsub("[A-Z]", function(c) return string.char(c:byte() + 32) end)
    text = text:gsub("\225\186\158", "\195\159")
    return (text:gsub("[\194-\223][\128-\191]", function(character)
        local first, second = character:byte(1, 2)
        local code = (first - 192) * 64 + second - 128
        if (code >= 0xC0 and code <= 0xD6) or (code >= 0xD8 and code <= 0xDE)
            or (code >= 0x410 and code <= 0x42F) then code = code + 32
        elseif code >= 0x100 and code <= 0x12E and code % 2 == 0 then code = code + 1
        elseif code == 0x401 then code = 0x451
        elseif code == 0x152 then code = 0x153
        elseif code == 0x178 then code = 0xFF
        else return character end
        return string.char(192 + math.floor(code / 64), 128 + code % 64)
    end))
end

-- .lookup object splits only on ASCII spaces and ANDs literal substrings. Empty
-- pieces are harmless and can be omitted. Quotes, signs and underscores are literal.
local function parseExpression(raw)
    raw = tostring(raw or "")
    local positives, key = {}, {}
    local lowered = lowerName(raw)
    for token in (lowered or ""):gmatch("[^ ]+") do
        positives[#positives + 1] = token
        key[#key + 1] = tostring(#token) .. ":" .. token
    end
    return {
        positives = positives,
        negatives = {},
        key = lowered and table.concat(key) or ("invalid:" .. raw),
        source = raw:match("^ *(.-) *$"),
        valid = lowered ~= nil,
    }
end

-- Focused public surface for fixtures and any future catalogue bar. Callers receive a fresh
-- table, so the active query cannot be mutated through this diagnostic API.
function Searcher.ParseExpression(raw)
    local parsed = parseExpression(raw)
    local positives, negatives = {}, {}
    for i = 1, #parsed.positives do positives[i] = parsed.positives[i] end
    for i = 1, #parsed.negatives do negatives[i] = parsed.negatives[i] end
    return { positives = positives, negatives = negatives, valid = parsed.valid }
end

local EMPTY_EXPRESSION = parseExpression("")

-- Normalizing 170k names for every keystroke would overwhelm the scan. Cache by record index,
-- while retaining the raw source string as a guard so a rebuilt catalogue cannot reuse stale
-- fields even if it happens to have the same record count.
local fieldSource, fieldName = {}, {}
local function searchName(Data, record, knownRawName)
    local rawName = knownRawName
    if Data.GetLookupName then
        rawName = Data.GetLookupName(record)
    elseif rawName == nil then
        local _, _, name = Data.Get(record)
        rawName = name
    end
    rawName = tostring(rawName or "")
    if fieldSource[record] ~= rawName or fieldName[record] == nil then
        fieldSource[record] = rawName
        local name = lowerName(rawName)
        -- ObjectMgr never inserts these names into the lookup name store.
        if name == "" or (name and (name:find("eps_secret", 1, true)
            or name:find("secret_eps", 1, true))) then name = nil end
        fieldName[record] = name or false
    end
    return fieldName[record]
end

-- The Catalogue shows a Blizzard model by its listfile file name, but the native index knows
-- only object list names, which are sometimes friendly ("Table" for 8gn_gnome_table01.m2) or
-- placeholders. The listfile table marks the models whose file name some object list name leaves
-- out (Listfile.SearchNames), so a search matches every word in the object list name or every
-- word in the file name. One pass over those few thousand names per expression: a whole-corpus
-- scan and every sidebar row reuse the same answer.
local function hasWords(text, words)
    for i = 1, #words do
        if not text:find(words[i], 1, true) then return false end
    end
    return true
end

local fileMatch = {}
local function fileNameMatches(expression)
    local L = EditMode.Cat.Listfile
    local fids, names
    if L and L.SearchNames then fids, names = L.SearchNames() end
    if fileMatch.key ~= expression.key or fileMatch.names ~= names then
        local set, list, words = {}, {}, expression.positives
        if names and expression.valid and #words > 0 then
            for at = 1, #names do
                local fileid = fids[at]
                if not set[fileid] and hasWords(names[at], words) then
                    set[fileid] = true
                    list[#list + 1] = fileid
                end
            end
        end
        fileMatch = { key = expression.key, names = names, set = set, list = list }
    end
    return fileMatch
end

-- ========================================================================================
-- Query state
-- ========================================================================================
-- q.folder is a PURE SCOPE and is ALWAYS a string: "" = the whole corpus (root), and
-- "world/azeroth/" = that subtree. There is no nil "folder mode" state any more -- the tree
-- pane owns the scope and only ever hands over a path, so nothing here has to distinguish
-- "browsing" from "searching". The scope COMPOSES with the category focus and the text, so a
-- scoped search is "this subtree AND this category AND this text AND (favourites)"; the
-- category header stays live because a scope change never touches cat/sub/text/fav/sort.
local q = {
    text = "", cat = "ALL", sub = nil, favoritesOnly = false, sort = "NAME", folder = "",
    mode = "catalogue", workspace = "catalogue", collectionId = nil,
    expression = EMPTY_EXPRESSION,
}

local results    = {}
local resultsLens           -- the lens id (Interactable) whose listing `results` holds, else nil
local generation = 0        -- bumped per RunSearch; Grid scrolls to top when it changes
local scanGen    = 0        -- the only generation whose chunks may still commit
local scanActive = false    -- generation equality alone is also true while chunks are in flight
local activeCtx, patchRecords, interactScan
local publishedCtx          -- exact predicate snapshots behind the currently published results
local nativeInitialized = false
local warmTicket, warmIdentity
local indexReadyIdentity     -- the data identity whose native index last answered a query
local function releaseResult(value)
    local R = EditMode.Cat.QueryResults
    if R then R.Release(value) end
end
local function clockMs()
    if type(debugprofilestop) == "function" then return debugprofilestop() end
    return type(GetTime) == "function" and GetTime() * 1000 or 0
end
local function cancelNative(ctx)
    if ctx and ctx.nativeTicket then
        pcall(EpsilonEditMode_CatalogueQueryCancel, ctx.nativeTicket)
        ctx.nativeTicket = nil
    end
end

-- The resident DLL keeps only a completed result array. Its key must describe every query lens
-- without relying on separators that user/source strings could imitate. Length-prefixed fields
-- make tuples such as ("ab", "c") and ("a", "bc") unambiguously different while remaining
-- cheap enough to construct on the one warm-start lookup.
local function keyField(value)
    if value == nil then return "n0:" end
    local kind = type(value) == "boolean" and "b" or "s"
    local text = type(value) == "boolean" and (value and "1" or "0") or tostring(value)
    return kind .. tostring(#text) .. ":" .. text
end

local function appendKey(parts, value)
    parts[#parts + 1] = keyField(value)
end

local function favoriteFingerprint()
    if not q.favoritesOnly then return nil end
    local catalogue = EditMode.db and EditMode.db.catalogue
    local favorites = catalogue and catalogue.favorites
    if type(favorites) ~= "table" then return "" end
    local keys = {}
    for id, enabled in pairs(favorites) do
        if enabled then keys[#keys + 1] = tostring(id) end
    end
    table.sort(keys)
    local parts = {}
    for i = 1, #keys do appendKey(parts, keys[i]) end
    return table.concat(parts)
end

local function semanticKey(hiddenCategories, collectionRevision)
    local parts = {}
    appendKey(parts, "EEM-search-v8-listfile")
    local Listfile = EditMode.Cat.Listfile
    appendKey(parts, Listfile and Listfile.Fingerprint and Listfile.Fingerprint())
    appendKey(parts, q.expression and q.expression.key or "")
    appendKey(parts, q.cat)
    appendKey(parts, q.sub)
    appendKey(parts, q.favoritesOnly)
    appendKey(parts, favoriteFingerprint())
    appendKey(parts, q.sort)
    appendKey(parts, q.folder)
    appendKey(parts, q.mode)
    appendKey(parts, q.workspace)
    appendKey(parts, q.collectionId)
    local hidden = {}
    for id in pairs(hiddenCategories or {}) do hidden[#hidden + 1] = id end
    table.sort(hidden)
    for i = 1, #hidden do appendKey(parts, hidden[i]) end
    local F = EditMode.Cat.Filters
    appendKey(parts, F and F.IsFavoritesHidden and F.IsFavoritesHidden())
    local Expansions = EditMode.Cat.Expansions
    appendKey(parts, Expansions and Expansions.Key() or "")
    appendKey(parts, nil)
    local Skins = EditMode.Cat.Skins
    appendKey(parts, Skins and Skins.Key() or "")
    local Collections = EditMode.Cat.Collections
    local revision = collectionRevision
    if revision == nil and Collections and type(Collections.GetRevision) == "function" then
        local ok, value = pcall(Collections.GetRevision)
        if ok then revision = value end
    end
    appendKey(parts, revision)
    -- A rebuilt or reclassified catalogue can map the same query to different rows.
    local Data = EditMode.Cat.Data
    appendKey(parts, Data and Data.GetGeneration and Data.GetGeneration())
    appendKey(parts, Data and Data.GetClassificationRevision and Data.GetClassificationRevision())
    appendKey(parts, Data and Data.GetAvailabilityKey and Data.GetAvailabilityKey())
    return table.concat(parts)
end

local function forgetNativeRecall()
    local forget = rawget(_G, "EpsilonEditMode_CatalogueSearchForget")
    if type(forget) == "function" then pcall(forget) end
end

local function rememberNativeRecall(key, out)
    if out.nativeQuery or #out > 2048 then return end
    local remember = rawget(_G, "EpsilonEditMode_CatalogueSearchRemember")
    if type(remember) == "function" then pcall(remember, key, #out, out) end
end

-- ========================================================================================
-- Scan (chunked; predicate order is cheapest-first so most records exit on the class test)
-- ========================================================================================
-- The Interactable lens lists the one record per model Interactables picks. Search and counting
-- contexts both read it here, so the grid and the sidebar total agree.
local function interactRecords(ctx)
    local set = ctx.interactRecords
    if set == nil then
        local I = EditMode.Cat.Interactables
        local records
        -- Not `I and I.Records(...)`: a logical expression keeps only the first return value.
        if I and I.Records then
            local _
            _, records = I.Records(ctx.Data)
        end
        set = records or false
        ctx.interactRecords = set
    end
    return set
end

local function isInteractLens(ctx)
    local I = EditMode.Cat.Interactables
    return I and I.IsLensContext and I.IsLensContext(ctx) or false
end

local function recordPasses(ctx, r)
    local Data, keys = ctx.Data, ctx.keys
    local qcat, qsub, expression, favs = ctx.cat, ctx.sub, ctx.expression, ctx.favs
    local taxonomyHidden = ctx.taxonomyHidden
    local unspawnableDisplayIDs = ctx.unspawnableDisplayIDs
    local isRecordUnspawnable = ctx.isRecordUnspawnable
    local collectionMode = ctx.mode == "collections"
    local inspectInteract = not collectionMode and isInteractLens(ctx)
    local collectionId = ctx.collectionId
    local collectionSet = ctx.collectionSet
    local allCollected = ctx.allCollected
    local hiddenFiles = ctx.hiddenFiles
    local qfolder = ctx.folder or ""
    local flen = #qfolder
    local pass = true
    local fid, did, rawName

    if flen > 0 then
        local FD = EditMode.Cat.Folders
        local p = FD and FD.PathOf and FD.PathOf(r)
        pass = (p ~= nil) and (p:sub(1, flen) == qfolder)
    end
    if pass and collectionMode then
        fid, did, rawName = Data.Get(r)
        if collectionId then
            pass = fid ~= nil and collectionSet and collectionSet[fid] and true or false
        else
            pass = fid ~= nil and allCollected and allCollected[fid] and true or false
            if pass and hiddenFiles and hiddenFiles[fid] then pass = false end
        end
    elseif pass then
        if inspectInteract then
            local set = interactRecords(ctx)
            pass = set and set[r] and true or false
        elseif ctx.wantAll then
            if taxonomyHidden then
                local c = Data.GetClass(r)
                if taxonomyHidden[c] then pass = false end
            end
        else
            local c, s = Data.GetClass(r)
            pass = c == qcat and (qsub == nil or s == qsub)
        end
        if pass and hiddenFiles then
            fid, did, rawName = Data.Get(r)
            if fid and hiddenFiles[fid] then pass = false end
        end
    end
    if pass and ctx.hiddenFavorites then
        if did == nil then fid, did, rawName = Data.Get(r) end
        if ctx.hiddenFavorites[did] then pass = false end
    end
    if pass and ctx.hiddenLens then
        if did == nil then fid, did, rawName = Data.Get(r) end
        if did and ctx.hiddenLens[math.abs(did)] then pass = false end
    end
    if pass and ctx.expansionHidden then
        if fid == nil then fid, did, rawName = Data.Get(r) end
        if ctx.expansionHidden(fid, rawName) then pass = false end
    end
    if pass and (isRecordUnspawnable or unspawnableDisplayIDs) then
        if did == nil then fid, did, rawName = Data.Get(r) end
        if did and ((isRecordUnspawnable and isRecordUnspawnable(r, did))
            or (unspawnableDisplayIDs and unspawnableDisplayIDs[math.abs(did)])) then
            pass = false
        end
    end
    if pass and expression ~= EMPTY_EXPRESSION then
        local name = searchName(Data, r, rawName)
        pass = expression.valid and name and true or false
        if pass and not hasWords(name, expression.positives) then
            local files = fileNameMatches(expression).set
            pass = false
            if next(files) then
                if fid == nil then fid, did, rawName = Data.Get(r) end
                pass = files[fid] and true or false
            end
        end
    end
    if pass and ctx.needDid then
        if did == nil then fid, did, rawName = Data.Get(r) end
        if favs and not favs[did] then pass = false end
        if pass and keys then keys[r] = math.abs(did or 0) end
    end
    return pass
end

local function finish(gen, out, keys, recallKey)
    if gen ~= scanGen then return end
    if activeCtx and activeCtx.changedRecords then
        local original = out
        out = patchRecords(activeCtx, out, activeCtx.changedRecords)
        if not out then Searcher.RunSearch(); return end
        if original ~= out and original ~= results then releaseResult(original) end
        activeCtx.out = out
        activeCtx.changedRecords = nil
    end
    if activeCtx then recallKey = activeCtx.recallKey end
    local Work = EditMode.Cat.Work
    if keys and not out.nativeQuery and Work then
        Work.Sort(out, function(a, b) return keys[a] < keys[b] end, schedule,
            function() return gen == scanGen end, function(sorted) finish(gen, sorted, nil, recallKey) end)
        return
    end
    -- The published context must name the array that is published. Work.Sort returns a new
    -- array, and its ID keys (one entry per surviving record) are not read once sorting ends.
    if activeCtx then activeCtx.out, activeCtx.keys = out, nil end
    activeCtx = nil
    -- keys is non-nil only for the ID sort: a NUMERIC comparator over the display id MAGNITUDES
    -- of the records that survived the scan (see step: Data stores the ids pre-negated for
    -- `gobject spawn`). Equal keys compare false both ways, which is a valid order.
    if keys and not out.nativeQuery then table.sort(out, function(a, b) return keys[a] < keys[b] end) end
    rememberNativeRecall(recallKey, out)
    local previous = results
    results = out
    resultsLens = isInteractLens(publishedCtx) and publishedCtx.cat or nil
    scanActive = false
    EditMode.Cat.Fire("RESULTS_UPDATED", results, gen)
    if previous ~= results then releaseResult(previous) end
end

local function step(gen, from, ctx)
    if gen ~= scanGen then return end
    local Data, ord, orderedIndex, out = ctx.Data, ctx.ord, ctx.orderedIndex, ctx.out
    local n = ctx.n
    local Work = EditMode.Cat.Work
    local deadline, stop = Work and Work.Deadline() or clockMs() + 2, from - 1
    local maximum = math.min(n, from + workBudget() - 1)
    repeat
        local last = math.min(maximum, stop + 32)
        if type(Data.PrepareReadBatch) == "function" then
            Data.PrepareReadBatch(stop + 1, last - stop, orderedIndex ~= nil)
        end
        for i = stop + 1, last do
            local r = orderedIndex and orderedIndex(i) or (ord and ord[i] or i)
            if recordPasses(ctx, r) then out[#out + 1] = r end
        end
        stop = last
    until stop >= maximum or (Work and Work.Expired(deadline)) or (not Work and clockMs() >= deadline)

    EditMode.Cat.Fire("SEARCH_PROGRESS", stop, n)
    if stop < n then
        schedule(function() step(gen, stop + 1, ctx) end)
    else
        publishedCtx = ctx
        finish(gen, out, ctx.keys, ctx.recallKey)
    end
end

-- The native index knows stored names only, so its answers leave out records only a file name
-- finds. Visit those that ctx admits, a slice per frame; calls done at once when there are none.
-- The records resolved stay on the expression's match for the next sidebar row.
local function walkFileNames(ctx, isCurrent, visit, done)
    local Data, expression = ctx.Data, ctx.expression
    local match = fileNameMatches(expression)
    if #match.list == 0 or not Data.GetFileIndices then return done() end
    local dataGeneration = Data.GetGeneration and Data.GetGeneration()
    if match.dataGeneration ~= dataGeneration or not match.records then
        match.dataGeneration, match.records, match.resolved = dataGeneration, {}, 0
    end
    local Work = EditMode.Cat.Work
    local position = 1
    local function slice()
        if not isCurrent() then return end
        local deadline = Work and Work.Deadline() or clockMs() + 2
        repeat
            if match.resolved < #match.list then
                match.resolved = match.resolved + 1
                local rows = Data.GetFileIndices(match.list[match.resolved]) or {}
                for at = 1, #rows do
                    local name = searchName(Data, rows[at])
                    if name and not hasWords(name, expression.positives) then
                        match.records[#match.records + 1] = rows[at]
                    end
                end
            elseif position <= #match.records then
                local record = match.records[position]
                position = position + 1
                if recordPasses(ctx, record) then visit(record) end
            else
                return done()
            end
        until (Work and Work.Expired(deadline)) or (not Work and clockMs() >= deadline)
        schedule(slice)
    end
    slice()
end

local function nativeQueryReady()
    for _, name in ipairs({ "Begin", "Append", "Commit", "Poll", "Read", "Patch", "Cancel", "Release", "Reset" }) do
        if type(rawget(_G, "EpsilonEditMode_CatalogueQuery" .. name)) ~= "function" then return false end
    end
    if not nativeInitialized then
        if not pcall(EpsilonEditMode_CatalogueQueryReset) then return false end
        nativeInitialized = true
    end
    return true
end

local function cancelWarmup()
    if not warmTicket then return end
    pcall(EpsilonEditMode_CatalogueQueryCancel, warmTicket)
    pcall(EpsilonEditMode_CatalogueQueryRelease, warmTicket)
    warmTicket = nil
end

-- Prepare the existing worker's immutable name index during hidden startup.
-- An empty favorites scope produces no rows, metadata reads, or preview loads.
-- The worker retains its index even when a visible query supersedes this ticket.
function Searcher.PrepareNativeIndex()
    local Data = EditMode.Cat.Data
    if scanActive or not Data or not Data.IsReady or not Data.IsReady()
        or not Data.CanUseNativeSearch or not Data.CanUseNativeSearch()
        or not Data.GetGeneration or not Data.GetClassificationRevision
        or (Data.GetCount and Data.GetCount() == 0) or not nativeQueryReady() then return false end
    local identity = tostring(Data.GetGeneration()) .. ":" .. tostring(Data.GetClassificationRevision())
    if identity == warmIdentity then return true end
    cancelWarmup()
    local ok, ticket = pcall(EpsilonEditMode_CatalogueQueryBegin,
        "catalogue-warmup-v1", "", ALLID(), "", "", 9, {}, 0)
    if not ok or type(ticket) ~= "number" or ticket <= 0 then return false end
    warmTicket = ticket
    local committed, accepted = pcall(EpsilonEditMode_CatalogueQueryCommit, ticket)
    if not committed or accepted ~= 1 then cancelWarmup(); return false end
    warmIdentity = identity
    local function poll()
        if warmTicket ~= ticket then return end
        if not Data.IsReady() or identity ~= tostring(Data.GetGeneration()) .. ":" .. tostring(Data.GetClassificationRevision()) then
            cancelWarmup(); return
        end
        local success, state = pcall(EpsilonEditMode_CatalogueQueryPoll, ticket)
        if success and state == 0 then C_Timer.After(0.1, poll); return end
        if success and state == 1 then indexReadyIdentity = identity end
        cancelWarmup()
    end
    C_Timer.After(0.1, poll)
    return true
end

-- Whether the native index has answered for the current data. A listing that starts before it
-- has waits for the worker to build the index, which the loading bar names.
function Searcher.IsNativeIndexReady()
    local Data = EditMode.Cat.Data
    if not (Data and Data.GetGeneration and Data.GetClassificationRevision) then return false end
    return indexReadyIdentity == tostring(Data.GetGeneration()) .. ":"
        .. tostring(Data.GetClassificationRevision())
end

function Searcher.IsScanning() return scanActive end

local function nativeSearch(gen, ctx)
    local Data, R = ctx.Data, EditMode.Cat.QueryResults
    if not R or not Data.CanUseNativeSearch or not Data.CanUseNativeSearch() then return false end
    if not nativeQueryReady() then return false end
    cancelWarmup()
    if ctx.folder ~= "" then
        local FD = EditMode.Cat.Folders
        if not FD or not FD.IsReady or not FD.IsReady() then return false end
    end
    if ctx.expansionChunks == false then return false end
    local hidden = {}
    for category in pairs(ctx.taxonomyHidden or {}) do hidden[#hidden + 1] = category end
    local flags = (ctx.wantAll and 1 or 0) + (ctx.mode == "collections" and 2 or 0)
        + (ctx.favs and 8 or 0) + (q.sort == "ID" and 16 or 0) + (ctx.sub ~= nil and 32 or 0)
    local ok, ticket = pcall(EpsilonEditMode_CatalogueQueryBegin, "lookup-v1", ctx.expression.source,
        ctx.cat, ctx.sub or "", ctx.folder, flags, hidden, #hidden)
    if not ok or type(ticket) ~= "number" or ticket <= 0 then return false end
    ctx.nativeTicket = ticket
    local dataGeneration = Data.GetGeneration and Data.GetGeneration()
    local classification = Data.GetClassificationRevision and Data.GetClassificationRevision()
    local excludedDisplays = {}
    local excludedSource = Data.GetNativeExcludedDisplayIDSet or Data.GetUnspawnableDisplayIDSet
    for did in pairs(excludedSource and excludedSource() or {}) do excludedDisplays[did] = true end
    for did in pairs(ctx.hiddenFavorites or {}) do excludedDisplays[math.abs(did)] = true end
    for did in pairs(ctx.hiddenLens or {}) do excludedDisplays[did] = true end
    local scopes = { ctx.collectionSet or ctx.allCollected or {}, ctx.hiddenFiles or {}, excludedDisplays, ctx.favs or {} }
    local field, cursor = 1, nil
    local chunks, chunk = ctx.expansionChunks or {}, 1
    local function fallback()
        cancelNative(ctx)
        if gen == scanGen then schedule(function() step(gen, 1, ctx) end) end
    end
    local function current()
        return gen == scanGen and (not Data.GetGeneration or Data.GetGeneration() == dataGeneration)
            and (not Data.GetClassificationRevision or Data.GetClassificationRevision() == classification)
    end
    local function stale()
        cancelNative(ctx)
        if gen == scanGen then Searcher.RunSearch() end
    end
    local function poll()
        if not current() then stale(); return end
        local success, state, count, examined, elapsed, recalled = pcall(EpsilonEditMode_CatalogueQueryPoll, ticket)
        if not success or state == 2 or state == 3 then fallback(); return end
        if state == 0 then C_Timer.After(0.01, poll); return end
        if state ~= 1 or type(count) ~= "number" or count < 0 or count > ctx.n or count ~= math.floor(count) then fallback(); return end
        Searcher.stats = { native = true, examined = examined, queryMs = elapsed, recalled = recalled == 1 }
        indexReadyIdentity = tostring(dataGeneration) .. ":" .. tostring(classification)
        local out = R.Native(ticket, count)
        ctx.nativeTicket = nil
        local function stillCurrent()
            if current() then return true end
            R.Release(out)
            stale()
            return false
        end
        local function publish()
            ctx.out = out
            publishedCtx = ctx
            finish(gen, out, nil, ctx.recallKey)
        end
        -- Patch keeps the result's order natively and takes 512 rows a call, so a one-letter
        -- search spreads its file name matches over a few frames.
        local extras, first = {}, 1
        local function patchNext()
            if not stillCurrent() then return end
            local batch = {}
            for at = first, math.min(#extras, first + 511) do batch[#batch + 1] = extras[at] end
            first = first + #batch
            local patched = R.Patch(out, {}, batch)
            R.Release(out)
            if not patched then fallback(); return end
            out = patched
            if first > #extras then publish() else schedule(patchNext) end
        end
        walkFileNames(ctx, stillCurrent, function(record) extras[#extras + 1] = record end, function()
            if #extras == 0 then publish() else patchNext() end
        end)
    end
    local function upload()
        if not current() then stale(); return end
        local Work = EditMode.Cat.Work
        local deadline = Work and Work.Deadline() or clockMs() + 2
        -- A slice that ran out during the expansion chunks resumes after the scopes.
        while field <= 4 do
            local batch = {}
            for i = 1, 128 do
                local enabled
                cursor, enabled = next(scopes[field], cursor)
                if cursor == nil then break end
                -- Predicate table membership uses numeric keys, including signed favorites.
                if enabled and type(cursor) == "number" then batch[#batch + 1] = cursor end
            end
            if #batch > 0 then
                local success, stored = pcall(EpsilonEditMode_CatalogueQueryAppend, ticket, field, batch, #batch)
                if not success or stored ~= 1 then fallback(); return end
            end
            if cursor == nil then field = field + 1 end
            if (Work and Work.Expired(deadline)) or (not Work and clockMs() >= deadline) then break end
        end
        if field <= 4 then schedule(upload); return end
        -- Models of hidden expansions join the hidden files, already in transfer-sized chunks.
        while chunk <= #chunks and not ((Work and Work.Expired(deadline)) or (not Work and clockMs() >= deadline)) do
            local success, stored = pcall(EpsilonEditMode_CatalogueQueryAppend, ticket, 2, chunks[chunk], #chunks[chunk])
            if not success or stored ~= 1 then fallback(); return end
            chunk = chunk + 1
        end
        if chunk <= #chunks then schedule(upload); return end
        local success, committed = pcall(EpsilonEditMode_CatalogueQueryCommit, ticket)
        if not success or committed ~= 1 then fallback(); return end
        C_Timer.After(0.01, poll)
    end
    schedule(upload)
    return true
end

function Searcher.RunSearch(options)
    -- The native service has one active query. Give the visible listing priority,
    -- retaining completed sidebar totals until RESULTS_UPDATED resumes that pass.
    local counts = EditMode.Cat.SideCounts
    if counts and type(counts.Cancel) == "function" then counts.Cancel() end
    cancelNative(activeCtx)
    generation = generation + 1
    local gen = generation
    scanGen = gen
    scanActive = true
    publishedCtx = nil
    activeCtx = nil

    local Data = EditMode.Cat.Data
    if type(Data) ~= "table" or type(Data.IsReady) ~= "function" or not Data.IsReady() then
        -- Not an error: a build in progress is a completed scan of nothing. Panel suppresses the
        -- empty-state text while building, so an empty fire here reads as "still working".
        local previous = results
        results, resultsLens = {}, nil
        scanActive = false
        EditMode.Cat.Fire("RESULTS_UPDATED", results, gen)
        releaseResult(previous)
        return
    end

    local n = (Data.GetCount and Data.GetCount()) or 0
    local taxonomyHidden = q.workspace == "catalogue" and HiddenSet() or nil
    local recallKey = semanticKey(taxonomyHidden)
    local favs
    if q.favoritesOnly then
        local c = EditMode.db and EditMode.db.catalogue
        favs = (c and c.favorites) or {}
    end

    local ord, orderedIndex
    if q.sort ~= "ID" then
        if type(Data.GetOrderedIndex) == "function" then
            orderedIndex = Data.GetOrderedIndex
        elseif Data.GetNameOrder then
            local o = Data.GetNameOrder()
            -- A permutation that doesn't cover the corpus would drop or duplicate records;
            -- natural order (unsorted results) is the safe degrade for older mocks.
            if type(o) == "table" and #o == n then ord = o end
        end
    end

    local Collections = EditMode.Cat.Collections
    local collectionMode = q.mode == "collections"
    local collectionSet, allCollected, hiddenFiles
    if collectionMode then
        if q.collectionId then
            if Collections and type(Collections.GetEffectiveFileSet) == "function" then
                collectionSet = Collections.GetEffectiveFileSet(q.collectionId)
            else
                collectionSet = {}
            end
        else
            if Collections and type(Collections.GetAllCollectedFileSet) == "function" then
                allCollected = Collections.GetAllCollectedFileSet()
            else
                allCollected = {}
            end
            if Collections and type(Collections.GetHiddenFileSet) == "function" then
                hiddenFiles = Collections.GetHiddenFileSet()
                if not next(hiddenFiles) then hiddenFiles = nil end
            end
        end
    elseif not q.favoritesOnly and Collections and type(Collections.HasHidden) == "function" and Collections.HasHidden()
        and type(Collections.GetHiddenFileSet) == "function" then
        hiddenFiles = Collections.GetHiddenFileSet()
        if not next(hiddenFiles) then hiddenFiles = nil end
    end

    local F, Expansions, Skins = EditMode.Cat.Filters, EditMode.Cat.Expansions, EditMode.Cat.Skins
    local I = EditMode.Cat.Interactables
    local expansionChunks
    if Expansions then expansionChunks = Expansions.HiddenChunks() end
    -- Multi-skin models join the expansion filter's hidden files and Lua test (Skins.lua).
    local expansionHidden = Expansions and Expansions.HiddenTest() or nil
    if Skins then
        expansionChunks = Skins.WithChunks(expansionChunks)
        expansionHidden = Skins.WithTest(expansionHidden)
    end
    if Data.WithAvailabilityChunks then expansionChunks = Data.WithAvailabilityChunks(expansionChunks) end
    if Data.WithAvailabilityTest then expansionHidden = Data.WithAvailabilityTest(expansionHidden) end
    -- An active expansion filter needs its file chunks before the native query can apply it.
    -- Until then show an empty page with the sorting's progress rather than an unfiltered or
    -- stale one; the scan stays open and EXPANSION_INDEX_READY runs the search again. The
    -- Interactable lens never asks the native query: its Lua test applies the filter at once.
    local lens = isInteractLens({ mode = q.mode, cat = q.cat })
    if expansionChunks == false and not lens
        and type(Data.CanUseNativeSearch) == "function" and Data.CanUseNativeSearch() then
        local previous = results
        results, resultsLens = {}, nil
        EditMode.Cat.Fire("RESULTS_UPDATED", results, gen)
        releaseResult(previous)
        EditMode.Cat.Fire("EXPANSION_INDEX_WAIT", Expansions.IndexProgress())
        return
    end
    local ctx = {
        hiddenFavorites = q.cat == ALLID() and not collectionMode and not q.favoritesOnly
            and F and F.IsFavoritesHidden and F.IsFavoritesHidden()
            and EditMode.db and EditMode.db.catalogue and EditMode.db.catalogue.favorites or nil,
        -- A hidden Interactable leaves its models out of All (taxonomyHidden exists only there).
        hiddenLens = q.cat == ALLID() and not collectionMode and taxonomyHidden
            and I and I.LENS and taxonomyHidden[I.LENS] and I.Displays(Data) or nil,
        Data    = Data,
        n       = n,
        ord     = ord,
        orderedIndex = orderedIndex,
        out     = {},
        keys    = (q.sort == "ID") and {} or nil,
        cat     = q.cat,
        sub     = q.sub,
        expression = q.expression,
        folder  = q.folder,
        favs    = favs,
        mode    = q.mode,
        collectionId = q.collectionId,
        collectionSet = collectionSet,
        allCollected = allCollected,
        hiddenFiles = hiddenFiles,
        hideCollectionMembers = (collectionMode and not collectionSet) or (not collectionMode and not q.favoritesOnly),
        isRecordUnspawnable = type(Data.IsRecordUnspawnable) == "function"
            and Data.IsRecordUnspawnable or nil,
        unspawnableDisplayIDs = type(Data.IsRecordUnspawnable) ~= "function"
            and Data.GetUnspawnableDisplayIDSet and Data.GetUnspawnableDisplayIDSet() or nil,
        wantAll = (q.cat == ALLID()),
        needDid = (q.favoritesOnly or q.sort == "ID"),
        expansionHidden = expansionHidden,
        -- nil when the filter is off; false until its chunks exist, when the scan runs in Lua.
        expansionChunks = expansionChunks,
        -- Built once per scan, not per record: the set of categories ALL hides.
        taxonomyHidden = taxonomyHidden,
        recallKey = recallKey,
    }
    local allowRecall = type(options) == "table" and options.allowNativeRecall
    -- Ordinary UI changes invalidate the resident snapshot immediately, including searches the
    -- native index answers. If the replacement is later orphaned, a future reload must not
    -- recall the superseded query.
    if not allowRecall then forgetNativeRecall() end
    activeCtx = ctx
    -- The native index knows nothing of the Interactable lens: list it from its own records.
    if lens then return interactScan(gen, ctx) end
    if n > 0 and nativeSearch(gen, ctx) then return end
    if allowRecall then
        local recall = rawget(_G, "EpsilonEditMode_CatalogueSearchRecall")
        if type(recall) == "function" then
            local recalled = {}
            local ok, recalledCount = pcall(recall, recallKey, recalled)
            recalledCount = ok and tonumber(recalledCount) or -1
            local valid = recalledCount and recalledCount >= 0
                and recalledCount == math.floor(recalledCount) and recalledCount <= n
            if valid then
                local published = {}
                for i = 1, recalledCount do
                    local record = tonumber(recalled[i])
                    if not record or record ~= math.floor(record) or record < 1 or record > n then
                        valid = false
                        break
                    end
                    published[i] = record
                end
                if valid then
                    local previous = results
                    results, resultsLens = published, nil
                    publishedCtx = ctx
                    scanActive = false
                    activeCtx = nil
                    EditMode.Cat.Fire("RESULTS_UPDATED", results, gen)
                    if previous ~= results then releaseResult(previous) end
                    return
                end
            end
            if recalledCount and recalledCount >= 0 then forgetNativeRecall() end
        end
    end
    if n <= 0 or (collectionMode and not next(collectionSet or allCollected or {})) then
        publishedCtx = ctx
        return finish(gen, ctx.out, nil, recallKey)
    end
    step(gen, 1, ctx)
end

local function recordLess(Data, a, b)
    if q.sort == "ID" then
        local ignoredFA, displayA = Data.Get(a)
        local ignoredFB, displayB = Data.Get(b)
        local keyA, keyB = math.abs(tonumber(displayA) or 0), math.abs(tonumber(displayB) or 0)
        if keyA == keyB then return false end
        return keyA < keyB
    end
    if type(Data.CompareNameOrder) == "function" then
        local before = Data.CompareNameOrder(a, b)
        if before ~= nil then return before and true or false end
    end
    -- Compatibility for older Data facades and focused tests. Production Data provides the raw
    -- point comparator above, because GetSearchName may intentionally carry a friendly overlay.
    local nameA = Data.GetSearchName and Data.GetSearchName(a)
    local nameB = Data.GetSearchName and Data.GetSearchName(b)
    local ignoredFA, displayA, rawA = Data.Get(a)
    local ignoredFB, displayB, rawB = Data.Get(b)
    nameA, nameB = tostring(nameA or rawA or ""):lower(), tostring(nameB or rawB or ""):lower()
    if nameA == nameB then
        displayA, displayB = tonumber(displayA) or 0, tonumber(displayB) or 0
        if displayA == displayB then return false end
        return displayA < displayB
    end
    return nameA < nameB
end

-- Sort a lens listing in the current order. The names and displays are read once per record,
-- the same fields CompareNameOrder compares, so this matches recordLess and patching.
local function sortLensRecords(Data, out)
    if q.sort == "ID" then
        local keys = {}
        for i = 1, #out do
            local _, displayid = Data.Get(out[i])
            keys[out[i]] = math.abs(tonumber(displayid) or 0)
        end
        table.sort(out, function(a, b)
            if keys[a] ~= keys[b] then return keys[a] < keys[b] end
            return a < b
        end)
        return
    end
    if type(Data.CompareNameOrder) == "function" and type(Data.GetStoredSearchName) == "function" then
        local names, displays = {}, {}
        for i = 1, #out do
            local record = out[i]
            local _, displayid = Data.Get(record)
            local name = Data.GetStoredSearchName(record)
            if type(name) ~= "string" or not tonumber(displayid) then names = nil; break end
            names[record], displays[record] = name, tonumber(displayid)
        end
        if names then
            table.sort(out, function(a, b)
                if names[a] == names[b] then return displays[a] < displays[b] end
                return names[a] < names[b]
            end)
            return
        end
    end
    table.sort(out, function(a, b) return recordLess(Data, a, b) end)
end

-- The Interactable lens: test each of its records (one per model) with the ordinary predicate,
-- so the folder scope, search text, favourites, hidden collections, the expansion and skin
-- filters and the spawnability rules all narrow it as they narrow any category.
interactScan = function(gen, ctx)
    local I = EditMode.Cat.Interactables
    local records, set = {}, false
    if I and I.Records then records, set = I.Records(ctx.Data) end
    ctx.interactRecords = set or false
    local out = ctx.out
    for i = 1, #records do
        if recordPasses(ctx, records[i]) then out[#out + 1] = records[i] end
    end
    sortLensRecords(ctx.Data, out)
    EditMode.Cat.Fire("SEARCH_PROGRESS", #records, #records)
    publishedCtx = ctx
    finish(gen, out, nil, ctx.recallKey)
end

local function insertSorted(out, record, less)
    local lo, hi = 1, #out + 1
    while lo < hi do
        local mid = math.floor((lo + hi) / 2)
        if less(out[mid], record) then lo = mid + 1 else hi = mid end
    end
    table.insert(out, lo, record)
end

patchRecords = function(ctx, previous, affected)
    if previous.nativeQuery then
        local remove, add = {}, {}
        for record in pairs(affected) do
            remove[#remove + 1] = record
            if recordPasses(ctx, record) then add[#add + 1] = record end
        end
        return EditMode.Cat.QueryResults.Patch(previous, remove, add)
    end
    local updated = {}
    for i = 1, #previous do
        local record = previous[i]
        if not affected[record] then updated[#updated + 1] = record end
    end
    local function less(a, b) return recordLess(ctx.Data, a, b) end
    for record in pairs(affected) do
        if recordPasses(ctx, record) then insertSorted(updated, record, less) end
    end
    return updated
end

-- A collection event carries the previous and next state of one FileID. Patch the coherent
-- query snapshot before testing its aliases. During a scan, recheck those aliases at publication
-- so records visited before the edit cannot retain stale membership or visibility.
function Searcher.RefreshCollectionChange(fileid, details, indices)
    if type(details) ~= "table" or details.beforeRevision == nil or details.revision == nil then
        return false
    end
    local ctx = activeCtx or publishedCtx
    if not ctx then return details.membershipUnchanged and true or false end
    local Data = EditMode.Cat.Data
    local hidden = q.workspace == "catalogue" and HiddenSet() or nil
    if ctx.Data ~= Data or not Data.IsReady()
        or ctx.recallKey ~= semanticKey(hidden, details.beforeRevision) then return false end
    local C = EditMode.Cat.Collections
    if not C or C.GetRevision() ~= details.revision then return false end

    local affected = {}
    local before, after = details.beforeFile, details.afterFile
    if not details.membershipUnchanged then
        if not fileid or type(before) ~= "table" or type(after) ~= "table" then return false end
        local changesResults
        if ctx.mode == "collections" then
            if ctx.collectionId then
                changesResults = (before.collections[ctx.collectionId] and true or false)
                    ~= (after.collections[ctx.collectionId] and true or false)
            else
                changesResults = (before.collected and not before.hidden)
                    ~= (after.collected and not after.hidden)
            end
        else
            changesResults = ctx.hideCollectionMembers and before.hidden ~= after.hidden
        end
        if changesResults then
            if type(indices) ~= "table" then return false end
            for i = 1, #indices do
                local record = tonumber(indices[i])
                if not record or record < 1 or record > ctx.n or record ~= math.floor(record)
                    or Data.Get(record) ~= fileid then return false end
                affected[record] = true
            end
        end
        if ctx.collectionSet then
            ctx.collectionSet[fileid] = after.collections[ctx.collectionId] and true or nil
        end
        if ctx.allCollected then ctx.allCollected[fileid] = after.collected and true or nil end
        if ctx.hideCollectionMembers then
            ctx.hiddenFiles = ctx.hiddenFiles or {}
            ctx.hiddenFiles[fileid] = after.hidden and true or nil
        end
    end
    ctx.recallKey = semanticKey(hidden, details.revision)
    forgetNativeRecall()
    if not next(affected) then return true end
    if ctx.nativeTicket then
        local G = EditMode.Cat.Grid
        if G and G.PreserveScrollOnNextResults then G.PreserveScrollOnNextResults() end
        Searcher.RunSearch()
        return true
    end
    if scanActive then
        ctx.changedRecords = ctx.changedRecords or {}
        for record in pairs(affected) do ctx.changedRecords[record] = true end
        return true
    end
    local updated = patchRecords(ctx, results, affected)
    if not updated then return false end
    local changed = results.nativeQuery or #updated ~= #results
    if not changed then
        for i = 1, #updated do
            if updated[i] ~= results[i] then changed = true; break end
        end
    end
    if changed then
        local previous = results
        results, ctx.out = updated, updated
        rememberNativeRecall(ctx.recallKey, results)
        EditMode.Cat.Fire("RESULTS_UPDATED", results, generation)
        releaseResult(previous)
    end
    return true
end

-- Patch one assignment into the last coherent query snapshot. This is intentionally synchronous:
-- assigning an object to a blocked category removes it from the visible grid before the click
-- returns, while generation remains stable so Grid keeps the same scroll identity.
function Searcher.RefreshFileID(fileid, indices)
    local Data = EditMode.Cat.Data
    local fid = tonumber(fileid)
    if scanActive or not publishedCtx or type(Data) ~= "table" or publishedCtx.Data ~= Data
        or type(indices) ~= "table" or not fid
        or type(Data.IsReady) ~= "function" or not Data.IsReady()
        or publishedCtx.recallKey ~= semanticKey(q.workspace == "catalogue" and HiddenSet() or nil) then
        return false
    end

    local remove, affected = {}, {}
    local count = tonumber(Data.GetCount and Data.GetCount()) or 0
    for at = 1, #indices do
        local record = tonumber(indices[at])
        if not record or record ~= math.floor(record) or record < 1 or record > count then
            return false
        end
        if not remove[record] then
            local recordFileID = Data.Get(record)
            if tonumber(recordFileID) ~= fid then return false end
            remove[record] = true
            affected[#affected + 1] = record
        end
    end

    local updated
    if results.nativeQuery then
        updated = patchRecords(publishedCtx, results, remove)
        if not updated then return false end
    else
    updated = {}
    for at = 1, #results do
        local record = results[at]
        if not remove[record] then updated[#updated + 1] = record end
    end
    local function less(a, b) return recordLess(Data, a, b) end
    for at = 1, #affected do
        local record = affected[at]
        if recordPasses(publishedCtx, record) then insertSorted(updated, record, less) end
    end
    end
    local previous = results
    results = updated
    publishedCtx.out = updated
    forgetNativeRecall()
    rememberNativeRecall(publishedCtx.recallKey, updated)
    EditMode.Cat.Fire("RESULTS_UPDATED", results, generation)
    releaseResult(previous)
    return true
end

-- ========================================================================================
-- Text entry: min-char gate + debounce, then commit
-- ========================================================================================
local debounceToken = 0
local requestedText = ""    -- canonical effective expression handed to the debounce

local function effectiveExpression(raw)
    local parsed = parseExpression(raw)
    if not parsed.valid then return parsed end
    local len = 0
    for i = 1, #parsed.positives do
        len = len + ((strlenutf8 and strlenutf8(parsed.positives[i])) or #parsed.positives[i])
    end
    return (len >= Searcher.MIN_CHARS) and parsed or EMPTY_EXPRESSION
end

-- USER CONTRACT (deliberately differs from retail): search is SCOPED to the current
-- category focus. Retail resets every non-empty search to the full corpus; against a 170k
-- corpus, searching inside the selected bucket is strictly more useful. The rail is left
-- untouched and the header keeps naming the focused bucket over the filtered count.
-- An empty box is never a special case: it is the scoped listing (every record under the scope
-- that passes the category lens), which is the same scan with one predicate switched off.
local function commit(expression)
    q.text = expression.source
    q.expression = expression
    Searcher.RunSearch()
end

function Searcher.SetSearchText(raw)
    local expression = effectiveExpression(raw)
    if expression.key == requestedText then return end -- equivalent expressions need no rescan
    requestedText = expression.key
    Searcher.CancelScan()
    debounceToken = debounceToken + 1
    local tok = debounceToken
    C_Timer.After(Searcher.DEBOUNCE, function()
        if tok ~= debounceToken then return end  -- a later keystroke (or a focus click) won
        commit(expression)
    end)
end

-- Atomic workspace restore: cancel any pending debounce, replace the four navigation fields,
-- and issue one scan. Sort and favourites are shared user preferences and intentionally survive
-- unchanged across both tabs.
function Searcher.ApplyWorkspaceQuery(rawText, cat, sub, folder, workspace, collectionId)
    if type(rawText) == "table" then
        local spec = rawText
        rawText = spec.text or spec.searchText
        cat, sub, folder = spec.cat or spec.category, spec.sub or spec.subcategory, spec.folder
        workspace = spec.workspace
        collectionId = spec.collectionId or spec.collection
        if spec.favoritesOnly ~= nil then q.favoritesOnly = spec.favoritesOnly and true or false end
    end
    local all = ALLID()
    cat = cat or all
    if cat == all then sub = nil end
    workspace = workspace == "tiles" and "tiles" or workspace == "misc" and "misc"
        or workspace == "collections" and "collections" or "catalogue"
    local expression = effectiveExpression(rawText)
    debounceToken = debounceToken + 1
    requestedText = expression.key
    q.text, q.expression, q.cat, q.sub, q.folder = expression.source, expression,
        cat, sub, tostring(folder or "")
    q.workspace = workspace
    q.mode = workspace == "collections" and "collections" or "catalogue"
    q.collectionId = q.mode == "collections" and collectionId or nil
    Searcher.RunSearch()
end

-- ========================================================================================
-- Focus / sort / favourites
-- ========================================================================================
function Searcher.SetFocus(cat, sub)
    local all = ALLID()
    cat = cat or all
    if cat == all then sub = nil end
    local changed = (cat ~= q.cat) or (sub ~= q.sub) or q.mode ~= "catalogue"
    -- Scoped-search contract: the search text SURVIVES focus changes -- clicking a category
    -- re-runs the active search inside the new bucket. (A debounce commit in flight is equally
    -- compatible: it lands as text within whatever focus is current by then.)
    q.cat, q.sub, q.mode, q.collectionId = cat, sub, "catalogue", nil
    if not changed then return end
    -- A focus change ALWAYS re-scans now, scoped or not: the grid only ever shows records, so
    -- there is no listing here that a chunked scan could land on top of.
    Searcher.RunSearch()
end

-- Collection focus is owned by Workspace.  `deferRun` is used while a deleted persisted
-- selection is healed inside a structure-change transaction; Wiring starts the one settled scan
-- after every consumer has seen the replacement ID.
function Searcher.SetCollectionFocus(collectionId, deferRun)
    local changed = q.mode ~= "collections" or q.collectionId ~= collectionId
    q.mode, q.workspace, q.collectionId = "collections", "collections", collectionId
    q.cat, q.sub = ALLID(), nil
    if changed and not deferRun then Searcher.RunSearch() end
end

-- Orphans any in-flight chunked scan: the next commit wins outright. No caller today (every
-- listing flows through RunSearch's ascending generation), kept because it is the only way to
-- retire a scan without starting one.
function Searcher.CancelScan()
    cancelNative(activeCtx)
    activeCtx = nil
    scanGen = scanGen + 1
    if generation < scanGen then generation = scanGen end
    scanActive = false
    publishedCtx = nil
end

-- Stores only, and coerces: the scope is a string forever after (nil/false read as root), so no
-- consumer downstream has to test for a mode. The tree sets the scope BEFORE deciding whether
-- this change re-runs the search at all -- the mid-session data rebuild resets the scope with
-- no scan of its own -- so an auto-run here would be a redundant full pass of the corpus.
function Searcher.SetFolderPrefix(p)
    q.folder = tostring(p or "")
end

function Searcher.SetSort(mode)
    mode = (mode == "ID") and "ID" or "NAME"
    if mode == q.sort then return end
    q.sort = mode
    local c = EditMode.db and EditMode.db.catalogue
    if c and c.view then c.view.sort = mode end
    Searcher.RunSearch()    -- iteration order differs per mode, so this is a full re-scan
end

function Searcher.SetFavoritesOnly(on)
    on = on and true or false
    if on == q.favoritesOnly then return end
    q.favoritesOnly = on
    Searcher.RunSearch()
end

-- ========================================================================================
-- Readers
-- ========================================================================================
-- The array is swapped whole on every scan and never mutated in place, so handing out the live
-- reference is safe (Grid holds it across refreshes).
function Searcher.GetResults() return results end
function Searcher.GetGeneration() return generation end
-- The lens whose listing the published results are ("interact"), or nil for any other view.
-- A pick reads this, not the query, so a tile still shown from the previous view spawns as it
-- was listed.
function Searcher.GetResultsLens() return resultsLens end

function Searcher.GetQuery()
    return { text = q.text, cat = q.cat, sub = q.sub, favoritesOnly = q.favoritesOnly,
             sort = q.sort, folder = q.folder, mode = q.mode, workspace = q.workspace,
             collectionId = q.collectionId }
end

Searcher.CountExpression = effectiveExpression
Searcher.MatchCountRecord = recordPasses
Searcher.WalkFileNames = walkFileNames
EditMode.Cat.Searcher = Searcher
