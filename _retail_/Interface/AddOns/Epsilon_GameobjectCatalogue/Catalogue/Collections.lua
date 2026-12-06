local ADDON, EditMode = ...

-- User collections are deliberately a small data/service layer.  The catalogue data and
-- taxonomy are read-only peers: this file never adds a file to either of them.  SavedVariables
-- are bound at call time because EditMode.db is not guaranteed to exist while the TOC is loading.
local Collections = {}

local ROOT = "\001root"
local EMPTY = {}
local MAX_NAME = 48
local MAX_UNDO_ACTIONS = 100
-- Total changed files the undo history may hold. A bulk edit of 1,000 objects holds about
-- 0.66 MiB, so this caps the history near 13 MiB while 100 edits of 200 objects stay undoable.
local MAX_UNDO_FILES = 20000
local FOLDER_CHUNK_BG, FOLDER_CHUNK_FG = 2000, 8000
local INTERCHANGE_PREFIX = "EEMC1:"
local MAX_INTERCHANGE_ENCODED = 2 * 1024 * 1024
local MAX_INTERCHANGE_DECODED = 1536 * 1024
local MAX_IMPORT_NODES = 500
local MAX_IMPORT_FILE_ROWS = 200000
local MAX_IMPORT_FOLDER_ROWS = 10000
local MAX_STORED_NODES = 2000
local MAX_DEPTH = 32
local MAX_EXPANDED_WORK = 2000000
local MAX_ID = 2147483646
-- Keyword rules, Epsilon Viewer's include and exclude words: one rule per collection, resolved
-- by name beside the folder rules. Their resolved sets share the folder index under a key that
-- no folder path can take (paths never start with a control byte).
local MAX_KEYWORDS = 200
local MAX_KEYWORD_BYTES = 64
local KEYWORD_PREFIX = "\002"
-- Names Viewer leaves out of every keyword list; the Catalogue's lists leave them out too.
local KEYWORD_SKIP = { "[item]", "8anim", "8template" }
local AVAILABILITY_BATCH = 512

local function folderWorkBudget()
    local D = EditMode.Cat and EditMode.Cat.Data
    return (D and D.WorkBudget and D.WorkBudget(FOLDER_CHUNK_BG, FOLDER_CHUNK_FG))
        or FOLDER_CHUNK_FG
end

local function scheduleFolderWork(callback)
    local D = EditMode.Cat and EditMode.Cat.Data
    if D and D.ScheduleWork and D.ScheduleWork(callback) then return end
    C_Timer.After(0, callback)
end

-- Resolved folder rules: one shared FileID set per distinct path, the collections admitted to
-- own each path, and the reverse index from a FileID to its paths (one path string, or a list
-- for nested rule paths). A published value is never edited; membership views keep it.
local function emptyFolders()
    return { sets = {}, counts = {}, owners = {}, pathsOf = {}, files = {}, work = 0 }
end

local state = {
    ready = false,
    db = nil,
    nodes = {},
    children = {},
    roots = {},
    nodeRank = {},
    depth = {},
    parents = {},
    direct = {},
    base = {},
    reverse = {},
    subtreeEnd = {},
    exclusions = {},
    folderRules = {},
    keywordRules = {},
    patchIDs = {},
    folders = emptyFolders(),
    allCollected = {},
    hidden = {},
    inheritedHidden = {},
    hasHidden = {},
    hiddenFiles = {},
    managed = {},
    revision = 0,
}
local folderBuildToken, folderBuildPending = 0, nil
local folderBuildActiveKey, folderBuildPublishedKey = nil, nil
local folderBuildWaiters = {}

-- -----------------------------------------------------------------------------------------
-- Small, conservative helpers (Lua 5.1 / WoW 9.2.7)
-- -----------------------------------------------------------------------------------------

local function catalogue(create)
    local db = EditMode and EditMode.db
    if type(db) ~= "table" then
        db = rawget(_G, "EpsilonEditModeDB")
        if type(db) ~= "table" and create then
            db = {}
            _G.EpsilonEditModeDB = db
        end
        if type(db) == "table" and EditMode then EditMode.db = db end
    end
    if type(db) ~= "table" then return nil end
    local cat = db.catalogue
    if type(cat) ~= "table" then
        if not create then return nil end
        cat = {}
        db.catalogue = cat
    end
    return cat
end

-- At most maxBytes, never half a letter: a split Cyrillic letter is invalid UTF-8, which the
-- client's text and search functions reject whole.
local function cutUtf8(value, maxBytes)
    if #value <= maxBytes then return value end
    local cut = maxBytes
    while cut > 0 and value:byte(cut + 1) >= 128 and value:byte(cut + 1) < 192 do cut = cut - 1 end
    return value:sub(1, cut)
end

local function cleanName(value)
    if type(value) ~= "string" then return nil end
    -- Control bytes are not useful in a name and can corrupt chat links or a persisted table.
    -- WoW FontStrings and chat both interpret `|` as a markup introducer.  Collection names
    -- are plain labels, so strip it alongside control bytes instead of allowing a saved name to
    -- inject an invalid colour/texture escape into the header or tooltip.
    -- ASCII classes only: %c and %s follow the host locale, which can match the second byte of a
    -- Cyrillic letter and leave the first half behind.
    value = value:gsub("[%z\1-\31\127|]", "")
    value = value:gsub("^[ \t\n\r\f\v]+", ""):gsub("[ \t\n\r\f\v]+$", "")
    if value == "" then return nil end
    value = cutUtf8(value, MAX_NAME)
    return value ~= "" and value or nil
end

local function keyText(value)
    if value == nil then return "" end
    return tostring(value)
end

local function orderNumber(value)
    local n = tonumber(value)
    return n and n == n and n >= -MAX_ID and n <= MAX_ID and n or nil
end

local function idNumber(value)
    if type(value) == "number" then
        if value >= 1 and value <= MAX_ID and value == math.floor(value) then return value end
        return nil
    end
    if type(value) ~= "string" then return nil end
    local n = value:match("^[cC](%d+)$")
    n = n and tonumber(n) or nil
    if n and n >= 1 and n <= MAX_ID and n == math.floor(n) then return n end
    return nil
end

local function canonicalID(value)
    local n = idNumber(value)
    return n and ("c" .. tostring(n)) or nil
end

local function idSuffix(id)
    local n = idNumber(id)
    return n or 0
end

local function fileID(value)
    if type(value) == "boolean" or value == nil then return nil end
    local n = tonumber(value)
    if not n or n <= 0 or n > 4294967295 or n % 1 ~= 0 then return nil end
    return n
end

local function validCounter(value)
    value = tonumber(value)
    return value and value >= 1 and value <= MAX_ID + 1
        and value == math.floor(value) and value or nil
end

local function allocateID(nextID, occupied, reserved)
    nextID = validCounter(nextID) or 1
    -- At most one probe per admitted collection, plus the first free slot. Never wrap IDs.
    for _ = 1, MAX_STORED_NODES + 1 do
        if nextID > MAX_ID then return nil, nextID, "collection ID space exhausted" end
        local id = "c" .. tostring(nextID)
        nextID = nextID + 1
        if not occupied[id] and not (reserved and reserved[id]) then return id, nextID end
    end
    return nil, nextID, "too many collections"
end

local function lowerName(value)
    return (value or ""):lower()
end

local function normalizeFolderPath(path)
    if type(path) ~= "string" or path == "" then return nil end
    path = path:lower():gsub("\\", "/"):gsub("/+", "/"):gsub("^/", "")
    if path == "" or path:find("^[%z\1-\31]") then return nil end
    if path:sub(-1) ~= "/" then path = path .. "/" end
    return path
end

-- One collection's nested rules resolve to their outermost paths. In sorted order a covered path
-- always follows the retained path that covers it, so one comparison per path suffices.
local function prunedFolderPaths(paths)
    local sorted, retained = {}, {}
    for path in pairs(paths or EMPTY) do sorted[#sorted + 1] = path end
    table.sort(sorted)
    for i = 1, #sorted do
        local path, last = sorted[i], retained[#retained]
        if not (last and path:sub(1, #last) == last) then retained[#retained + 1] = path end
    end
    return retained
end

-- Words as Epsilon Viewer splits them: lower case, split on spaces and commas. Takes a string or a
-- list of words. Order stays, repeats go, and an over-long word or list is cut.
local function keywordWords(value)
    local out, seen = {}, {}
    local function add(text)
        for word in tostring(text):lower():gmatch("[^%s,]+") do
            if #out >= MAX_KEYWORDS then return end
            word = cutUtf8(word, MAX_KEYWORD_BYTES)
            if word ~= "" and not seen[word] then seen[word], out[#out + 1] = true, word end
        end
    end
    if type(value) == "string" then add(value)
    elseif type(value) == "table" then
        for i = 1, #value do
            if #out >= MAX_KEYWORDS then break end
            if type(value[i]) == "string" then add(value[i]) end
        end
    end
    return out
end

-- A rule needs one include word; without one there is no rule, and its exclude words go too.
local function keywordRule(include, exclude)
    include = keywordWords(include)
    if #include == 0 then return nil end
    exclude = keywordWords(exclude)
    return { include = include, exclude = exclude,
        key = KEYWORD_PREFIX .. table.concat(include, " ") .. "\003" .. table.concat(exclude, " ") }
end

local function copyList(list)
    local out = {}
    for i = 1, #(list or EMPTY) do out[i] = list[i] end
    return out
end

-- The saved shape, as Viewer stores its own: include words, and exclude words only when there are some.
local function storedKeywords(rule)
    return { include = copyList(rule.include), exclude = #rule.exclude > 0 and copyList(rule.exclude) or nil }
end

-- Viewer matches the object list name, lower-cased, by plain substring.
local function keywordName(D, index, shown)
    local name = type(D.GetLookupName) == "function" and D.GetLookupName(index) or shown
    return type(name) == "string" and name:lower() or nil
end

local function keywordSkipped(name)
    for i = 1, #KEYWORD_SKIP do
        if name:find(KEYWORD_SKIP[i], 1, true) then return true end
    end
    return false
end

local function keywordMatch(name, rule)
    local hit = false
    for i = 1, #rule.include do
        if name:find(rule.include[i], 1, true) then hit = true; break end
    end
    if not hit then return false end
    for i = 1, #rule.exclude do
        if name:find(rule.exclude[i], 1, true) then return false end
    end
    return true
end

local function groupedNumber(value)
    local digits = tostring(math.floor(tonumber(value) or 0))
    return (digits:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^(%-?),", "%1"))
end

local function folderLimitMessage(total)
    return ("folder rules exceed the collection limit (%s of %s object memberships)")
        :format(groupedNumber(total), groupedNumber(MAX_EXPANDED_WORK))
end

local function sortedKeys(tbl)
    local out = {}
    if type(tbl) ~= "table" then return out end
    for key in pairs(tbl) do out[#out + 1] = key end
    table.sort(out, function(a, b)
        local an, bn = idNumber(a), idNumber(b)
        if an and bn and an ~= bn then return an < bn end
        if an and not bn then return true end
        if bn and not an then return false end
        return keyText(a) < keyText(b)
    end)
    return out
end

local function copyNode(node)
    if type(node) ~= "table" then return nil end
    return { id = node.id, name = node.name, parent = node.parent, order = node.order, color = node.color }
end

local function event(reason, id, fid, details)
    local cat = EditMode and EditMode.Cat
    if cat and type(cat.Fire) == "function" then
        cat.Fire("COLLECTIONS_CHANGED", reason, id, fid, details)
    end
end

local function hiddenTable(cat, create)
    if type(cat) ~= "table" then return nil end
    local filters = cat.filters
    if type(filters) ~= "table" then
        if not create then return nil end
        filters = {}
        cat.filters = filters
    end
    if type(filters.hiddenCollections) ~= "table" then
        if not create then return nil end
        filters.hiddenCollections = {}
    end
    return filters.hiddenCollections
end

local function ensureRaw(create)
    local cat = catalogue(create)
    if not cat then return nil, nil end
    local raw = cat.collections
    if type(raw) ~= "table" then
        if not create then return cat, nil end
        raw = {}
        cat.collections = raw
    end
    return cat, raw
end

local function ensureReady()
    local cat, raw = ensureRaw(false)
    if not state.ready or not raw or (raw and raw ~= state.db) then
        Collections.Bootstrap()
    elseif not cat then
        Collections.Bootstrap()
    end
    return ensureRaw(false)
end

local function nameInSibling(nodes, id, parent, name)
    local want = lowerName(name)
    for otherID, other in pairs(nodes) do
        if otherID ~= id and other.parent == parent and lowerName(other.name) == want then
            return true, otherID
        end
    end
    return false, nil
end

-- The name itself when no other sibling under parent has it, else the next free "Name (2)",
-- "Name (3)"... A name already ending in "(n)" counts on from n. id never clashes with itself.
local function freeSiblingName(nodes, id, parent, name)
    local taken = {}
    for otherID, other in pairs(nodes) do
        if otherID ~= id and other.parent == parent then taken[lowerName(other.name)] = true end
    end
    if not taken[lowerName(name)] then return name end
    local base, number = name:match("^(.-) %((%d+)%)$")
    number = tonumber(number)
    if not (base and base ~= "" and number) then base, number = name, 1 end
    for n = number + 1, number + 999 do
        local suffix = " (" .. n .. ")"
        local stem = cutUtf8(base, math.max(0, MAX_NAME - #suffix)):gsub("[ \t]+$", "")
        local candidate = stem .. suffix
        if not taken[lowerName(candidate)] then return candidate end
    end
    return nil
end

local function parentOf(id)
    local node = state.nodes[id]
    return node and node.parent or nil
end

local function isDescendant(id, possibleAncestor)
    local seen = {}
    local cursor = id
    while cursor and not seen[cursor] do
        if cursor == possibleAncestor then return true end
        seen[cursor] = true
        cursor = parentOf(cursor)
    end
    return false
end

local function addSet(dst, src)
    for fid in pairs(src or EMPTY) do dst[fid] = true end
end

local function sortedIDs(set)
    local out = {}
    for id in pairs(set or EMPTY) do out[#out + 1] = id end
    table.sort(out, function(a, b)
        local ra, rb = state.nodeRank[a] or math.huge, state.nodeRank[b] or math.huge
        if ra ~= rb then return ra < rb end
        return idSuffix(a) < idSuffix(b)
    end)
    return out
end

local function copySet(set)
    local out = {}
    for key in pairs(set or EMPTY) do out[key] = true end
    return out
end

local function setsEqual(left, right)
    for key in pairs(left or EMPTY) do
        if not (right and right[key]) then return false end
    end
    for key in pairs(right or EMPTY) do
        if not (left and left[key]) then return false end
    end
    return true
end

local function rankNodes()
    state.nodeRank = {}
    state.subtreeEnd = {}
    state.inheritedHidden = {}
    state.depth = {}
    state.parents = {}
    local rank = 0
    local function walk(list, ancestorHidden, depth, parent)
        depth = depth or 1
        for i = 1, #(list or EMPTY) do
            local id = list[i]
            rank = rank + 1
            state.nodeRank[id] = rank
            state.depth[id] = depth
            state.parents[id] = parent
            state.inheritedHidden[id] = ancestorHidden or state.hidden[id] or nil
            walk(state.children[id], state.inheritedHidden[id], depth + 1, id)
            state.subtreeEnd[id] = rank
        end
    end
    walk(state.roots)
end

local function eachOwner(s, path, fid, visit)
    for id in pairs(s.folders.owners[path] or EMPTY) do
        local excluded = s.exclusions[id]
        if not (excluded and excluded[fid]) then
            local result = visit(id)
            if result then return result end
        end
    end
end

-- Visit each collection whose own rows include fid: its explicit (and patch) rows, then every
-- owner of a resolved folder path containing it, unless that owner excludes the file. `s` is the
-- live state or a frozen membership view. A truthy visit result stops the walk.
local function eachDirect(s, fid, visit)
    for id in pairs(s.reverse[fid] or EMPTY) do
        local result = visit(id)
        if result then return result end
    end
    local paths = s.folders.files[fid]
    if type(paths) == "string" then return eachOwner(s, paths, fid, visit) end
    for i = 1, #(paths or EMPTY) do
        local result = eachOwner(s, paths[i], fid, visit)
        if result then return result end
    end
end

-- Keep only direct memberships. Ancestor sets are small, transient query results, rather than a
-- second full copy of every descendant's files at every hierarchy level.
local function describeFile(s, fid, out)
    local hidden = false
    eachDirect(s, fid, function(id)
        if s.inheritedHidden[id] then hidden = true end
        while id and not out[id] do
            out[id] = true
            id = s.parents[id]
        end
    end)
    return out, hidden
end

local function fileContains(s, id, fid)
    local first, last = s.nodeRank[id], s.subtreeEnd[id]
    if not first then return false end
    return eachDirect(s, fid, function(directID)
        local rank = s.nodeRank[directID]
        return rank and rank >= first and rank <= last
    end) and true or false
end

local function folderOwns(id, fid)
    local paths, owners = state.folders.files[fid], state.folders.owners
    if type(paths) == "string" then return (owners[paths] or EMPTY)[id] and true or false end
    for i = 1, #(paths or EMPTY) do
        if (owners[paths[i]] or EMPTY)[id] then return true end
    end
    return false
end

local function effectiveCollections(fid)
    return (describeFile(state, fid, {}))
end

-- The explicit and patch part of a file's global hiding; folder members are added on read.
local function fileIsHidden(fid)
    for id in pairs(state.reverse[fid] or EMPTY) do
        if state.inheritedHidden[id] then return true end
    end
end

local function fileSnapshot(fid)
    local collections, hidden = describeFile(state, fid, {})
    return { collections = collections, collected = next(collections) ~= nil, hidden = hidden }
end

-- Personal persisted maps and runtime direct maps share ownership after Bootstrap. A validated
-- item edit only changes this FileID along the edited collection's ancestor chain. An exclusion
-- applies to folder members on read, so callers snapshot the file before editing its rows.
local function updateFile(id, fid, details)
    details.beforeRevision = state.revision
    local included = state.direct[id][fid] or (not state.exclusions[id][fid]
        and (state.managed[id] or EMPTY)[fid])
    state.base[id][fid] = included and true or nil
    -- Replace the reverse entry rather than editing it: membership views share the old one.
    local direct = copySet(state.reverse[fid])
    direct[id] = included and true or nil
    state.reverse[fid] = next(direct) and direct or nil
    state.allCollected[fid] = next(direct) and true or nil

    state.hiddenFiles[fid] = fileIsHidden(fid)
    state.revision = state.revision + 1
    details.revision = state.revision
    details.afterFile = fileSnapshot(fid)
    return details
end

-- Bootstrap keeps the shared resolved sets. Their owners follow the repaired store: a deleted or
-- patch collection, or a removed rule, loses its members until the next resolution, and the
-- current depths reprice the rest.
local function retainFolderOwners()
    local folders = state.folders
    local owners, pathsOf, work = {}, {}, 0
    for id, paths in pairs(folders.pathsOf or EMPTY) do
        local personal = state.nodes[id] and not (state.patchIDs or EMPTY)[id]
        local rules = personal and state.folderRules[id]
        local keywords = personal and state.keywordRules[id]
        for i = 1, #paths do
            local path = paths[i]
            if (rules and rules[path]) or (keywords and keywords.key == path) then
                owners[path] = owners[path] or {}
                owners[path][id] = true
                pathsOf[id] = pathsOf[id] or {}
                pathsOf[id][#pathsOf[id] + 1] = path
                work = work + (folders.counts[path] or 0) * (state.depth[id] or 1)
            end
        end
    end
    state.folders = { sets = folders.sets or {}, counts = folders.counts or {}, files = folders.files or {},
        owners = owners, pathsOf = pathsOf, work = work, source = folders.source }
end

-- Rebuild every explicit FileID index from the persisted memberships and patch snapshot. Folder
-- members stay in the shared resolved sets and are applied on read: a per-file exclusion is the
-- item-level override for an inherited folder membership; an explicit include always wins over it.
local function rebuildIndexes()
    state.nodeRank = {}
    state.base = {}
    state.reverse = {}
    state.allCollected = {}
    state.hasHidden = {}
    state.hiddenFiles = {}

    rankNodes()
    retainFolderOwners()

    for id in pairs(state.nodes) do
        local explicit = state.direct[id] or EMPTY
        local excluded = state.exclusions[id] or EMPTY
        local base = copySet(explicit)
        for fid in pairs(state.managed[id] or EMPTY) do
            if not excluded[fid] or explicit[fid] then base[fid] = true end
        end
        state.base[id] = base
        for fid in pairs(base) do
            local ids = state.reverse[fid]
            if not ids then ids = {}; state.reverse[fid] = ids end
            ids[id] = true
            state.allCollected[fid] = true
        end
    end

    local function buildHidden(id)
        local value = state.hidden[id] and true or false
        local childList = state.children[id]
        for i = 1, #(childList or EMPTY) do
            if buildHidden(childList[i]) then value = true end
        end
        state.hasHidden[id] = value
        return value
    end
    for i = 1, #state.roots do buildHidden(state.roots[i]) end
    for fid in pairs(state.reverse) do state.hiddenFiles[fid] = fileIsHidden(fid) end
end

-- -----------------------------------------------------------------------------------------
-- Bootstrap / repair
-- -----------------------------------------------------------------------------------------

local function boundedRows(map, maximum)
    local rows, groups = 0, 0
    for _, values in pairs(type(map) == "table" and map or EMPTY) do
        groups = groups + 1
        if groups > MAX_STORED_NODES then return false end
        if type(values) == "table" then
            for _ in pairs(values) do
                rows = rows + 1
                if rows > maximum then return false end
            end
        end
    end
    return true
end

local function boundedKeys(map, maximum)
    local count = 0
    for _ in pairs(type(map) == "table" and map or EMPTY) do
        count = count + 1
        if count > maximum then return false end
    end
    return true
end

-- `resolved` optionally maps a collection to its resolved folder members. They share the work
-- limit with stored rows, each charged at its collection's depth like an explicit row.
local function validateBudget(nodes, members, excluded, folders, resolved, tick)
    local count, rows, folderRows, work, folderWork = 0, 0, 0, 0, 0
    for id in pairs(nodes) do
        count = count + 1
        if count > MAX_STORED_NODES then return nil, "too many stored collections" end
        local depth, current = 0, id
        while current and nodes[current] do
            depth = depth + 1
            if depth > MAX_DEPTH then return nil, "collection hierarchy exceeds 32 levels" end
            current = nodes[current].parent
        end
        for _, map in ipairs({ members, excluded, folders }) do
            for _ in pairs(map[id] or EMPTY) do
                work = work + depth
                if map == folders then folderRows = folderRows + 1 else rows = rows + 1 end
                if tick and (rows + folderRows) % 1024 == 0 then tick() end
                if rows > MAX_IMPORT_FILE_ROWS then return nil, "too many stored FileIDs" end
                if folderRows > MAX_IMPORT_FOLDER_ROWS then return nil, "too many stored folder rules" end
                if work > MAX_EXPANDED_WORK then return nil, "collection hierarchy exceeds expanded work limit" end
            end
        end
        folderWork = folderWork + (resolved and resolved[id] or 0) * depth
    end
    if work + folderWork > MAX_EXPANDED_WORK then return nil, folderLimitMessage(work + folderWork) end
    return true, nil, { files = rows, folders = folderRows, work = work }
end

local function resolvedCounts()
    local out, folders = {}, state.folders
    for id, paths in pairs(folders.pathsOf) do
        local count = 0
        for i = 1, #paths do count = count + (folders.counts[paths[i]] or 0) end
        out[id] = count
    end
    return out
end

local function validateReparent(id, parent)
    local nodes = {}
    for key, node in pairs(state.nodes) do nodes[key] = node end
    nodes[id] = copyNode(nodes[id])
    nodes[id].parent = parent
    return validateBudget(nodes, state.direct, state.exclusions, state.folderRules, resolvedCounts())
end

local function reserveRows(id, fileDelta, folderDelta, folderWork)
    local files = state.storedRows.files + fileDelta
    local folders = state.storedRows.folders + folderDelta
    local work = state.storedRows.work + (fileDelta + folderDelta) * state.depth[id]
    if files > MAX_IMPORT_FILE_ROWS then return false, "too many stored FileIDs" end
    if folders > MAX_IMPORT_FOLDER_ROWS then return false, "too many stored folder rules" end
    if work > MAX_EXPANDED_WORK then return false, "collection hierarchy exceeds expanded work limit" end
    -- Resolved folder members share the limit; a removal never fails on it.
    folderWork = folderWork or 0
    local total = work + state.folders.work + folderWork
    if total > MAX_EXPANDED_WORK and (folderWork > 0 or fileDelta + folderDelta > 0) then
        if folderWork > 0 then return false, folderLimitMessage(total) end
        return false, "collection hierarchy exceeds expanded work limit"
    end
    state.storedRows = { files = files, folders = folders, work = work }
    return true
end

function Collections.Bootstrap(silent)
    -- Bootstrap is safe to call from a read path.  It repairs and rebuilds indexes without
    -- producing a UI refresh before listeners have had a chance to subscribe.  Callers that
    -- specifically want the bootstrap notification can pass false.
    if silent == nil then silent = true end
    local cat, raw = ensureRaw(true)
    if not raw then return false, "collections database unavailable" end
    local function reject(reason)
        -- Leave SavedVariables untouched for recovery. Reads expose an empty, blocked store
        -- rather than stale indexes from a previously loaded database.
        local report = state.db ~= raw or state.error ~= reason
        for key, value in pairs(state) do
            if type(value) == "table" then state[key] = {} end
        end
        state.db, state.ready, state.error = raw, true, reason
        state.folders, folderBuildPublishedKey = emptyFolders(), nil
        local frame = rawget(_G, "DEFAULT_CHAT_FRAME")
        if report and frame and type(frame.AddMessage) == "function" then
            frame:AddMessage("|cff4594c1[Epsilon Catalogue]|r Collections could not be loaded: "
                .. reason .. ". Saved collection data has been kept unchanged.")
        end
        return false, reason
    end
    local previousManaged = state.managed or EMPTY

    local rawNodes = type(raw.nodes) == "table" and raw.nodes or {}
    local nodeCount = 0
    for _ in pairs(rawNodes) do
        nodeCount = nodeCount + 1
        if nodeCount > MAX_STORED_NODES then return reject("too many stored collections") end
    end
    if not boundedRows(raw.members, MAX_IMPORT_FILE_ROWS)
        or not boundedRows(raw.excluded, MAX_IMPORT_FILE_ROWS)
        or not boundedRows(raw.folders, MAX_IMPORT_FOLDER_ROWS) then
        return reject("collection store exceeds row limits")
    end
    if not boundedKeys(raw.patchCollectionNodes, MAX_STORED_NODES)
        or not boundedKeys(raw.keywords, MAX_STORED_NODES)
        or not boundedKeys(hiddenTable(cat, false), MAX_STORED_NODES) then
        return reject("collection preferences exceed row limits")
    end
    local requestedNext = validCounter(raw.nextId) or 1

    -- First reserve every valid ID.  This means a malformed node cannot be assigned an ID that
    -- would displace a valid cN found later in the SavedVariables map.
    local candidates, reserved, maxSeen = {}, {}, 0
    local sourceKeys = sortedKeys(rawNodes)
    for i = 1, #sourceKeys do
        local sourceKey = sourceKeys[i]
        local sourceNode = rawNodes[sourceKey]
        if type(sourceNode) == "table" then
            local fromNode = canonicalID(sourceNode.id)
            local fromKey = canonicalID(sourceKey)
            local candidate = fromNode or fromKey
            local suffix = idSuffix(candidate)
            if suffix > maxSeen then maxSeen = suffix end
            candidates[#candidates + 1] = {
                source = sourceKey,
                sourceKey = keyText(sourceKey),
                node = sourceNode,
                candidate = candidate,
            }
        end
    end
    table.sort(candidates, function(a, b)
        local an, bn = idSuffix(a.candidate), idSuffix(b.candidate)
        if (an > 0) ~= (bn > 0) then return an > 0 end
        if an ~= bn then return an < bn end
        return a.sourceKey < b.sourceKey
    end)
    for i = 1, #candidates do
        local id = candidates[i].candidate
        if id then reserved[id] = true end
    end

    local nextID = requestedNext
    if nextID <= maxSeen then nextID = maxSeen + 1 end
    local nodes, aliases, idAliases = {}, {}, {}
    local function allocate()
        local id, after, err = allocateID(nextID, nodes, reserved)
        nextID = after
        if id then reserved[id] = true end
        return id, err
    end

    for i = 1, #candidates do
        local candidate = candidates[i]
        local id = candidate.candidate
        if not id or nodes[id] then
            local err
            id, err = allocate()
            if not id then return reject(err) end
        end
        local name = cleanName(candidate.node.name)
        -- Blank malformed rows are dropped.  Their valid IDs still remain in maxSeen, so a later
        -- create cannot recycle an ID that was already written to disk.
        if name then
            local order = orderNumber(candidate.node.order) or math.huge
            nodes[id] = {
                id = id,
                name = name,
                parent = nil,
                order = order,
                color = candidate.node.color,
            }
            if not aliases[keyText(candidate.source)] then
                aliases[keyText(candidate.source)] = id
            end
            local nodeAlias = canonicalID(candidate.node.id)
            if nodeAlias and not idAliases[nodeAlias] then idAliases[nodeAlias] = id end
        end
    end

    -- Persist patch identities and preferences, never their object or folder memberships.
    local patchIDs = {}
    local patchNodes = {}
    for source, previousID in pairs(type(raw.patchCollectionNodes) == "table" and raw.patchCollectionNodes or EMPTY) do
        patchNodes[source] = previousID
        local canonical = canonicalID(previousID)
        local id = canonical and (aliases[keyText(previousID)] or idAliases[canonical] or canonical)
        if id and nodes[id] then
            patchNodes[source] = id
            patchIDs[id] = true
        end
    end

    -- Parent IDs are resolved only after all IDs have been assigned.  Invalid references become
    -- roots; aliases cover maps written with a numeric key or with a node.id differing from its key.
    for i = 1, #candidates do
        local candidate = candidates[i]
        local sourceNode = candidate.node
        local id = aliases[keyText(candidate.source)]
        if id and nodes[id] then
            local parent = canonicalID(sourceNode.parent)
            parent = parent and (aliases[parent] or idAliases[parent] or parent) or nil
            -- Old user children become roots, retaining their members and preferences.
            if parent and nodes[parent] and parent ~= id and not patchIDs[id] and not patchIDs[parent] then
                nodes[id].parent = parent
            end
        end
    end

    -- A parent chain that loops is repaired at the loop itself.  Children pointing at one of those
    -- repaired nodes then become valid descendants of a root.
    local marks, stack, stackAt = {}, {}, {}
    local function visit(id)
        if marks[id] == 2 then return true end
        if marks[id] == 1 then
            local start = stackAt[id] or 1
            for j = start, #stack do
                nodes[stack[j]].parent = nil
                marks[stack[j]] = 2
            end
            return true
        end
        marks[id] = 1
        stack[#stack + 1] = id
        if #stack > MAX_DEPTH then return false end
        stackAt[id] = #stack
        local parent = nodes[id].parent
        if parent and nodes[parent] and not visit(parent) then return false end
        stackAt[id] = nil
        stack[#stack] = nil
        if marks[id] ~= 2 then marks[id] = 2 end
        return true
    end
    for id in pairs(nodes) do
        if not visit(id) then return reject("collection hierarchy exceeds 32 levels") end
    end

    -- Make sibling names deterministic and unique even when an older/corrupt SV has duplicate
    -- names.  Mutations reject duplicates; bootstrap repairs them without dropping user rows.
    local usedNames = {}
    local siblingIDs = {}
    for id, node in pairs(nodes) do
        local key = node.parent or ROOT
        local list = siblingIDs[key]
        if not list then list = {}; siblingIDs[key] = list end
        list[#list + 1] = id
    end
    for parent, list in pairs(siblingIDs) do
        table.sort(list, function(a, b) return idSuffix(a) < idSuffix(b) end)
        usedNames[parent] = {}
        for i = 1, #list do
            local id = list[i]
            local node = nodes[id]
            local base = node.name
            local candidateName, n = base, 1
            while usedNames[parent][lowerName(candidateName)] do
                n = n + 1
                local suffix = " (" .. tostring(n) .. ")"
                local room = MAX_NAME - #suffix
                local prefix = room > 0 and cutUtf8(base, room) or ""
                candidateName = prefix .. suffix
            end
            node.name = candidateName
            usedNames[parent][lowerName(candidateName)] = true
        end
    end

    -- Rebuild deterministic sibling order and persist a compact sequential order field.
    local children, roots = {}, {}
    for id, node in pairs(nodes) do
        local key = node.parent or ROOT
        local list = children[key]
        if not list then list = {}; children[key] = list end
        list[#list + 1] = id
    end
    local function sortChildren(list)
        table.sort(list, function(a, b)
            local na, nb = nodes[a], nodes[b]
            local oa, ob = na.order or math.huge, nb.order or math.huge
            if oa ~= ob then return oa < ob end
            local aa, bb = lowerName(na.name), lowerName(nb.name)
            if aa ~= bb then return aa < bb end
            return idSuffix(a) < idSuffix(b)
        end)
    end
    for key, list in pairs(children) do
        sortChildren(list)
        for i = 1, #list do nodes[list[i]].order = i end
        if key == ROOT then
            for i = 1, #list do roots[i] = list[i] end
        end
    end

    -- Normalize membership maps and discard rows whose collection was dropped or renamed away.
    local members = {}
    local rawMembers = type(raw.members) == "table" and raw.members or {}
    local memberKeys = sortedKeys(rawMembers)
    for i = 1, #memberKeys do
        local sourceCollection = memberKeys[i]
        local canonical = canonicalID(sourceCollection)
        local id = canonical and (aliases[keyText(sourceCollection)] or idAliases[canonical] or canonical) or nil
        if id and nodes[id] and not patchIDs[id] and type(rawMembers[sourceCollection]) == "table" then
            local set = {}
            for rawFileID, enabled in pairs(rawMembers[sourceCollection]) do
                local fid = fileID(rawFileID)
                if fid and enabled then set[fid] = true end
            end
            members[id] = set
        end
    end
    for id in pairs(nodes) do
        if not patchIDs[id] and not members[id] then members[id] = {} end
    end

    -- Explicit per-file exclusions let an item override membership inherited from a folder.
    -- They are harmless while no matching folder rule exists and therefore survive rule removal.
    local exclusions = {}
    local rawExcluded = type(raw.excluded) == "table" and raw.excluded or {}
    for _, sourceCollection in ipairs(sortedKeys(rawExcluded)) do
        local canonical = canonicalID(sourceCollection)
        local id = canonical and (aliases[keyText(sourceCollection)] or idAliases[canonical] or canonical) or nil
        if id and nodes[id] and not patchIDs[id] and type(rawExcluded[sourceCollection]) == "table" then
            local set = {}
            for rawFileID, enabled in pairs(rawExcluded[sourceCollection]) do
                local fid = fileID(rawFileID)
                if fid and enabled then set[fid] = true end
            end
            exclusions[id] = set
        end
    end

    -- Folder membership is stored as recursive path rules. Resolution to FileIDs is runtime
    -- data because the GODI corpus can change between sessions.
    local folderRules = {}
    local rawFolders = type(raw.folders) == "table" and raw.folders or {}
    for _, sourceCollection in ipairs(sortedKeys(rawFolders)) do
        local canonical = canonicalID(sourceCollection)
        local id = canonical and (aliases[keyText(sourceCollection)] or idAliases[canonical] or canonical) or nil
        if id and nodes[id] and not patchIDs[id] and type(rawFolders[sourceCollection]) == "table" then
            local set = {}
            for rawPath, enabled in pairs(rawFolders[sourceCollection]) do
                local path = enabled and normalizeFolderPath(rawPath) or nil
                if path then set[path] = true end
            end
            folderRules[id] = set
        end
    end
    for id in pairs(nodes) do
        if not patchIDs[id] then
            if not exclusions[id] then exclusions[id] = {} end
            if not folderRules[id] then folderRules[id] = {} end
        end
    end

    -- Keyword rules are words; like folder rules, they resolve to FileIDs at runtime.
    local keywordRules, keptKeywords = {}, {}
    local rawKeywords = type(raw.keywords) == "table" and raw.keywords or {}
    for _, sourceCollection in ipairs(sortedKeys(rawKeywords)) do
        local canonical = canonicalID(sourceCollection)
        local id = canonical and (aliases[keyText(sourceCollection)] or idAliases[canonical] or canonical) or nil
        local value = rawKeywords[sourceCollection]
        if id and nodes[id] and not patchIDs[id] and not keywordRules[id] and type(value) == "table" then
            local rule = keywordRule(value.include, value.exclude)
            if rule then keywordRules[id], keptKeywords[id] = rule, storedKeywords(rule) end
        end
    end

    local admitted, admissionError, storedRows = validateBudget(nodes, members, exclusions, folderRules)
    if not admitted then return reject(admissionError) end

    -- Hidden IDs live beside other catalogue filters, never in the collection node itself.
    local rawHidden = hiddenTable(cat, false)
    local hidden = {}
    if type(rawHidden) == "table" then
        for sourceID, enabled in pairs(rawHidden) do
            local canonical = canonicalID(sourceID)
            local id = canonical and (aliases[keyText(sourceID)] or idAliases[canonical] or canonical) or nil
            if id and nodes[id] and enabled then hidden[id] = true end
        end
    end
    local persistedHidden = hiddenTable(cat, true)
    for key in pairs(persistedHidden) do persistedHidden[key] = nil end
    for id in pairs(hidden) do persistedHidden[id] = true end

    if patchIDs[canonicalID(cat.lastItemCollection)] then cat.lastItemCollection = nil end

    raw.schema = 2
    raw.nextId = nextID
    raw.nodes = nodes
    raw.members = members
    raw.excluded = exclusions
    raw.folders = folderRules
    -- Absent until a collection has keywords, so a store without any keeps its saved shape.
    raw.keywords = next(keptKeywords) and keptKeywords or nil
    if raw.patchCollectionNodes ~= nil then raw.patchCollectionNodes = patchNodes end
    state.db = raw
    state.ready = true
    state.error = nil
    state.storedRows = storedRows

    -- Rebuild all runtime indexes from the repaired, persisted source.
    state.nodes = nodes
    state.children = children
    state.roots = roots
    state.nodeRank = {}
    state.direct = {}
    state.managed = {}
    for previousID, sourceMembers in pairs(previousManaged) do
        local canonical = canonicalID(previousID)
        local id = canonical and (aliases[keyText(previousID)] or idAliases[canonical] or canonical)
        if id and nodes[id] then state.managed[id] = copySet(sourceMembers) end
    end
    state.exclusions = {}
    state.folderRules = {}
    state.keywordRules = keywordRules
    state.patchIDs = patchIDs
    for id in pairs(nodes) do
        -- Personal maps share their persisted tables. Empty patch maps stay runtime-only.
        state.direct[id] = members[id] or {}
        state.exclusions[id] = exclusions[id] or {}
        state.folderRules[id] = folderRules[id] or {}
    end
    state.hidden = hidden
    rebuildIndexes()

    state.revision = state.revision + 1
    if not silent then
        event("bootstrap", nil, nil, { schema = 2, repaired = true, revision = state.revision })
    end
    return true, raw
end

-- -----------------------------------------------------------------------------------------
-- Read API
-- -----------------------------------------------------------------------------------------

function Collections.Get(id)
    ensureReady()
    local canonical = canonicalID(id)
    return canonical and copyNode(state.nodes[canonical]) or nil
end

-- A patch collection whose patch is not active, or with no object to offer, is dormant: it
-- stays saved (the patch may come back) but is not listed, unless the user gave it their own
-- members, folders or children. Before the first reconcile against the native snapshot
-- nothing is dormant.
local function isDormant(id)
    local active = state.activePatchNodes
    if not active or active[id] or not Collections.IsPatch(id) then return false end
    if next(state.direct[id] or EMPTY) or next(state.folderRules[id] or EMPTY) then return false end
    return #(state.children[id] or EMPTY) == 0
end

local function nodeList(ids)
    local out = {}
    for i = 1, #(ids or EMPTY) do
        if not isDormant(ids[i]) then out[#out + 1] = copyNode(state.nodes[ids[i]]) end
    end
    return out
end

function Collections.GetRoots()
    ensureReady()
    return nodeList(state.roots)
end

function Collections.GetChildren(parent)
    ensureReady()
    if parent == false or parent == "" then parent = nil end
    local key = parent and canonicalID(parent) or ROOT
    if parent and not (key and state.nodes[key]) then return {} end
    return nodeList(state.children[key] or EMPTY)
end

function Collections.GetPath(id)
    ensureReady()
    local current = canonicalID(id)
    if not (current and state.nodes[current]) then return nil end
    local out, seen = {}, {}
    while current and state.nodes[current] and not seen[current] do
        seen[current] = true
        out[#out + 1] = current
        current = state.nodes[current].parent
    end
    local reversed = {}
    for i = #out, 1, -1 do reversed[#reversed + 1] = out[i] end
    return reversed
end

function Collections.PathString(id, separator)
    local path = Collections.GetPath(id)
    if not path then return nil end
    separator = separator or " / "
    local names = {}
    for i = 1, #path do names[i] = state.nodes[path[i]].name end
    return table.concat(names, separator)
end

local function isMember(id, fid)
    if state.base[id] and state.base[id][fid] then return true end
    return folderOwns(id, fid) and not (state.exclusions[id] and state.exclusions[id][fid])
end

function Collections.IsDirectMember(id, fid)
    ensureReady()
    local canonical, file = canonicalID(id), fileID(fid)
    return canonical and file and isMember(canonical, file) and true or false
end

function Collections.IsExplicitMember(id, fid)
    ensureReady()
    local canonical, file = canonicalID(id), fileID(fid)
    return canonical and file and state.direct[canonical]
        and state.direct[canonical][file] and true or false
end

function Collections.GetMemberships(fid, includeAncestors)
    ensureReady()
    fid = fileID(fid)
    if not fid then return {} end
    local map = {}
    if includeAncestors then map = effectiveCollections(fid)
    else eachDirect(state, fid, function(id) map[id] = true end) end
    local out = sortedIDs(map)
    -- The ordered array is convenient for UI; keyed true values preserve set-style callers too.
    for i = 1, #out do out[out[i]] = true end
    return out
end

function Collections.Contains(id, fid)
    ensureReady()
    local canonical, file = canonicalID(id), fileID(fid)
    if not (canonical and file) then return false end
    return fileContains(state, canonical, file)
end

-- Read each shared resolved set once. `owners` maps a path to the owners that apply here; a
-- member is added unless every one of them excludes it.
local function addFolderMembers(out, owners)
    local sets = state.folders.sets
    for path, ids in pairs(owners) do
        for fid in pairs(sets[path] or EMPTY) do
            if not out[fid] then
                for id in pairs(ids) do
                    local excluded = state.exclusions[id]
                    if not (excluded and excluded[fid]) then out[fid] = true; break end
                end
            end
        end
    end
    return out
end

function Collections.GetEffectiveFileSet(id)
    ensureReady()
    local canonical = canonicalID(id)
    local out, owners = {}, {}
    local first, last = state.nodeRank[canonical], state.subtreeEnd[canonical]
    if first then
        for directID, rank in pairs(state.nodeRank) do
            if rank >= first and rank <= last then
                addSet(out, state.base[directID])
                for _, path in ipairs(state.folders.pathsOf[directID] or EMPTY) do
                    owners[path] = owners[path] or {}
                    owners[path][directID] = true
                end
            end
        end
    end
    return addFolderMembers(out, owners)
end

function Collections.GetAllCollectedFileSet()
    ensureReady()
    return addFolderMembers(copySet(state.allCollected), state.folders.owners)
end

function Collections.IsHidden(id)
    ensureReady()
    local canonical = canonicalID(id)
    return canonical and state.hidden[canonical] and true or false
end

function Collections.HasHidden(id)
    ensureReady()
    if id == nil then
        for hiddenID in pairs(state.hidden) do
            if state.nodes[hiddenID] then return true end
        end
        return false
    end
    local canonical = canonicalID(id)
    return canonical and state.hasHidden[canonical] and true or false
end

function Collections.IsFileHidden(fid)
    ensureReady()
    fid = fileID(fid)
    if not fid then return false end
    if state.hiddenFiles[fid] then return true end
    local _, hidden = describeFile(state, fid, {})
    return hidden
end

function Collections.GetEffectiveCollectionsForFile(fid)
    ensureReady()
    fid = fileID(fid)
    return fid and effectiveCollections(fid) or {}
end

function Collections.GetHiddenFileSet()
    ensureReady()
    local owners = {}
    for path, ids in pairs(state.folders.owners) do
        for id in pairs(ids) do
            if state.inheritedHidden[id] then
                owners[path] = owners[path] or {}
                owners[path][id] = true
            end
        end
    end
    return addFolderMembers(copySet(state.hiddenFiles), owners)
end

-- False while a saved store is rejected. Its data is kept for recovery, so consumers must not
-- heal their saved collection references against the empty runtime store.
function Collections.IsAvailable()
    ensureReady()
    return state.ready and state.error == nil or false
end

-- Corpus walkers read one coherent membership state across many frames. A view copies the
-- explicit reverse index and the exclusions of folder owners; folder members stay in the shared,
-- never-edited resolved sets. Patch(fid, snapshot) applies a later single-file edit to it.
function Collections.GetMembershipView()
    ensureReady()
    local view = {
        revision = state.revision, reverse = {}, exclusions = {}, folders = state.folders,
        parents = state.parents, inheritedHidden = state.inheritedHidden,
        nodeRank = state.nodeRank, subtreeEnd = state.subtreeEnd,
    }
    for fid, ids in pairs(state.reverse) do view.reverse[fid] = ids end
    for id in pairs(state.folders.pathsOf) do view.exclusions[id] = copySet(state.exclusions[id]) end
    local patched = {}
    -- Returns the file's effective collections (filled into `out`, or nil), collected, hidden.
    function view.Describe(fid, out)
        local snapshot = patched[fid]
        if snapshot then
            return next(snapshot.collections) and snapshot.collections or nil, snapshot.collected, snapshot.hidden
        end
        if not (view.reverse[fid] or view.folders.files[fid]) then return nil, false, false end
        local ids, hidden = describeFile(view, fid, out)
        if next(ids) then return ids, true, hidden end
        return nil, false, false
    end
    function view.Contains(id, fid)
        local snapshot = patched[fid]
        if snapshot then return snapshot.collections[id] and true or false end
        return fileContains(view, id, fid)
    end
    function view.IsCollected(fid)
        local snapshot = patched[fid]
        if snapshot then return snapshot.collected end
        return eachDirect(view, fid, function() return true end) and true or false
    end
    function view.IsHidden(fid)
        local snapshot = patched[fid]
        if snapshot then return snapshot.hidden end
        return eachDirect(view, fid, function(id) return view.inheritedHidden[id] end) and true or false
    end
    function view.Patch(fid, snapshot) patched[fid] = snapshot end
    function view.IsEmpty()
        for _, snapshot in pairs(patched) do if snapshot.collected then return false end end
        return next(view.reverse) == nil and next(view.folders.files) == nil
    end
    return view
end

-- Ctrl-click quick assignment repeats the last collection explicitly chosen for an OBJECT.
-- Folder rules do not update this pointer, matching category quick assignment's object-only
-- contract. The stable collection ID survives renames; a deleted/stale ID simply reads nil.
function Collections.GetLastItemCollection()
    ensureReady()
    if state.error then return nil end
    local cat = catalogue(false)
    local id = cat and canonicalID(cat.lastItemCollection) or nil
    if id and Collections.IsPatch(id) then cat.lastItemCollection = nil; return nil end
    return id and state.nodes[id] and id or nil
end

function Collections.ValidateSelection(collectionID, fid)
    if type(collectionID) == "table" then
        local selection = collectionID
        collectionID = selection.id or selection.collection or selection.collectionId
        fid = selection.fileid or selection.fileID or selection.file
    end
    ensureReady()
    local id = canonicalID(collectionID)
    if not (id and state.nodes[id]) then return false, "invalid collection", nil, nil end
    local normalized = fid ~= nil and fileID(fid) or nil
    if fid ~= nil and not normalized then return false, "invalid fileid", id, nil end
    return true, nil, id, normalized
end

function Collections.Flatten(rootID)
    ensureReady()
    local roots = state.roots
    if rootID ~= nil then
        local id = canonicalID(rootID)
        if not (id and state.nodes[id]) then return {} end
        roots = { id }
    end
    local out = {}
    local function walk(list, depth)
        for i = 1, #(list or EMPTY) do
            local id = list[i]
            -- Every list agrees with the sidebar: a dormant patch collection is left out.
            if not isDormant(id) then
                local node = copyNode(state.nodes[id])
                local row = {
                    node = node,
                    depth = depth,
                    expandable = #(state.children[id] or EMPTY) > 0,
                    id = node.id,
                    name = node.name,
                }
                out[#out + 1] = row
                walk(state.children[id], depth + 1)
            end
        end
    end
    walk(roots, 0)
    return out
end

function Collections.GetRevision()
    ensureReady()
    return state.revision
end

function Collections.IsResolvingFolderMembership()
    return folderBuildActiveKey ~= nil or folderBuildPending ~= nil
end

-- Resolved sets belong to one Data snapshot; another source resolves every path again.
local function dataSource(D)
    local generation, count = "", ""
    if D and type(D.GetGeneration) == "function" then
        local ok, value = pcall(D.GetGeneration)
        if ok then generation = tostring(value or "") end
    end
    if D and type(D.GetCount) == "function" then
        local ok, value = pcall(D.GetCount)
        if ok then count = tostring(value or "") end
    end
    return tostring(D) .. "|" .. generation .. "|" .. count
end

-- Members of one folder path: exact once resolved, otherwise the native or Lua folder tree's
-- record total, an upper bound. Nil while neither can count it; publication still admits it.
local function folderPathCount(path)
    local D, folders = EditMode.Cat and EditMode.Cat.Data, state.folders
    if not (D and type(D.IsReady) == "function" and D.IsReady()) then return nil end
    if folders.counts[path] and folders.source == dataSource(D) then return folders.counts[path] end
    local nativeCount = rawget(_G, "EpsilonEditMode_CatalogueCacheFolderCount")
    if type(D.CanUseNativeFolderIndex) == "function" and D.CanUseNativeFolderIndex()
        and type(rawget(_G, "EpsilonEditMode_CatalogueCacheFolderFillSubtreeFileIDs")) == "function"
        and type(nativeCount) == "function" then
        local ok, value = pcall(nativeCount, path, "")
        if ok and tonumber(value) then return tonumber(value) end
    end
    local F = EditMode.Cat.Folders
    if F and type(F.IsReady) == "function" and F.IsReady() and type(F.GetNode) == "function" then
        local ok, node = pcall(F.GetNode, path)
        return ok and type(node) == "table" and tonumber(node.total) or 0
    end
    return nil
end

-- Patch identities, read once per pass rather than once per rule.
local function patchSet()
    local out, nodes = {}, state.db and state.db.patchCollectionNodes
    for _, id in pairs(type(nodes) == "table" and nodes or EMPTY) do
        local canonical = canonicalID(id)
        if canonical then out[canonical] = true end
    end
    return out
end

local reportFolderRefusals -- assigned with the chat helpers below

-- Resolve every persisted folder rule against the current catalogue corpus. Each distinct path
-- resolves once into a set shared by every collection that owns it, and a set already resolved
-- for this Data snapshot is reused. The result is built off-side on the shared Work scheduler
-- and published once, so Searcher and Folders never observe a half-built membership set.
-- `Folders.PathOf` is the fast path while the navigator is built; PathForFile is the stable
-- fallback during login/data rebuilds.
function Collections.RebuildFolderMembership(details, onDone)
    ensureReady()
    if state.error then return false, state.error end
    details = type(details) == "table" and details or folderBuildPending or { action = "rebuild" }
    folderBuildPending = nil

    local rules, patch = {}, patchSet()
    for id, paths in pairs(state.folderRules) do
        if state.nodes[id] and not patch[id] then
            local retained = prunedFolderPaths(paths)
            for i = 1, #retained do rules[#rules + 1] = { id = id, path = retained[i] } end
        end
    end
    for id, rule in pairs(state.keywordRules) do
        if state.nodes[id] and not patch[id] then
            rules[#rules + 1] = { id = id, path = rule.key, keywords = rule }
        end
    end
    table.sort(rules, function(a, b)
        if a.id ~= b.id then return idSuffix(a.id) < idSuffix(b.id) end
        return a.path < b.path
    end)

    local D, F = EditMode.Cat.Data, EditMode.Cat.Folders
    local source = dataSource(D)
    -- The key deliberately describes the input, not state.revision: publishing membership bumps
    -- that revision itself. Length prefixes keep collection IDs and paths collision-free.
    local keyParts = { source, "|" }
    local nodeIDs = {}
    for id in pairs(state.nodes) do nodeIDs[#nodeIDs + 1] = id end
    table.sort(nodeIDs, function(a, b) return idSuffix(a) < idSuffix(b) end)
    for i = 1, #nodeIDs do
        local id, node = nodeIDs[i], state.nodes[nodeIDs[i]]
        local parent = node and node.parent or ""
        keyParts[#keyParts + 1] = #id .. ":" .. id .. #parent .. ":" .. parent .. ";"
    end
    keyParts[#keyParts + 1] = "|"
    for i = 1, #rules do
        local rule = rules[i]
        keyParts[#keyParts + 1] = #rule.id .. ":" .. rule.id
            .. #rule.path .. ":" .. rule.path .. ";"
    end
    local buildKey = table.concat(keyParts)

    -- DATA_READY has multiple independent consumers. If they ask for the same snapshot while a
    -- pass is active, attach their completion barriers instead of cancelling and rescanning it.
    if folderBuildActiveKey == buildKey then
        if type(onDone) == "function" then
            folderBuildWaiters[#folderBuildWaiters + 1] = onDone
        end
        return true
    end
    if not folderBuildActiveKey and folderBuildPublishedKey == buildKey then
        if type(onDone) == "function" then onDone() end
        return true
    end

    if #rules > 0 and not (D and type(D.IsReady) == "function" and D.IsReady()
        and type(D.GetCount) == "function" and type(D.Get) == "function") then
        folderBuildPending = details
        return false
    end

    local supersedesActiveBuild = folderBuildActiveKey ~= nil
        and folderBuildActiveKey ~= buildKey
    if supersedesActiveBuild then
        -- The final scratch represents every rule, including mutations from the pass being
        -- replaced. A collection-specific event for only the newest mutation could let Searcher
        -- incorrectly decide the older affected collection is irrelevant, so publish a
        -- conservative all-collections fence.
        local merged = {}
        for key, value in pairs(details) do merged[key] = value end
        merged.id = nil
        merged.superseded = true
        details = merged
    end

    -- A genuinely newer request supersedes the worker but inherits its waiters. Generation/nonce
    -- checks in callers make stale barriers harmless, while carrying them prevents a live catalogue
    -- activation from becoming permanently latched if rules change during its pass.
    folderBuildToken = folderBuildToken + 1
    local mine = folderBuildToken
    folderBuildActiveKey = buildKey
    folderBuildPublishedKey = nil
    if type(onDone) == "function" then
        folderBuildWaiters[#folderBuildWaiters + 1] = onDone
    end

    local completed = false
    local function complete()
        if completed or mine ~= folderBuildToken or folderBuildActiveKey ~= buildKey then return end
        completed = true
        folderBuildActiveKey = nil
        folderBuildPublishedKey = buildKey
        local waiters = folderBuildWaiters
        folderBuildWaiters = {}
        for i = 1, #waiters do
            local ok, err = pcall(waiters[i])
            if not ok and type(geterrorhandler) == "function" then geterrorhandler()(err) end
        end
    end

    if #rules == 0 then
        local changed = next(state.folders.pathsOf) ~= nil
        state.folders = emptyFolders()
        if changed then
            state.revision = state.revision + 1
            details.revision = state.revision
            event("folder-membership", details.id, nil, details)
        end
        complete()
        return true
    end

    local previous = state.folders
    -- missing: folder paths to resolve; matching: keyword rules to resolve by name.
    local sets, counts, missing, wanted, matching = {}, {}, {}, {}, {}
    for r = 1, #rules do
        local path = rules[r].path
        if not sets[path] then
            local reused = previous.source == source and previous.sets[path]
            if reused then
                sets[path], counts[path] = reused, previous.counts[path] or 0
            else
                sets[path], counts[path] = {}, 0
                if rules[r].keywords then
                    matching[#matching + 1] = { path = path, rule = rules[r].keywords }
                else
                    missing[#missing + 1], wanted[path] = path, true
                end
            end
        end
    end

    local owners, pathsOf, files, work, refused = {}, {}, {}, 0, {}
    local indexPaths, indexAt, indexKey = nil, 1, nil
    -- Resolved members share the stored rows' work limit, each charged at its owner's depth.
    -- Older collections are admitted first; a rule that no longer fits stays saved but inactive.
    local function admit()
        local available, current = MAX_EXPANDED_WORK - state.storedRows.work, patchSet()
        for r = 1, #rules do
            local id, path = rules[r].id, rules[r].path
            if state.nodes[id] and not current[id] then
                local cost = counts[path] * (state.depth[id] or 1)
                if work + cost > available then
                    refused[#refused + 1] = rules[r]
                else
                    work = work + cost
                    owners[path] = owners[path] or {}
                    owners[path][id] = true
                    pathsOf[id] = pathsOf[id] or {}
                    pathsOf[id][#pathsOf[id] + 1] = path
                end
            end
        end
        indexPaths = {}
        for path in pairs(sets) do
            if owners[path] then indexPaths[#indexPaths + 1] = path
            else sets[path], counts[path] = nil, nil end
        end
        table.sort(indexPaths)
    end

    local n, i = D.GetCount() or 0, 0
    local nativeResolver = rawget(_G, "EpsilonEditMode_CatalogueCacheFolderFillSubtreeFileIDs")
    local phase = type(D.CanUseNativeFolderIndex) == "function" and D.CanUseNativeFolderIndex()
        and type(nativeResolver) == "function" and "native" or "scan"
    -- The Lua scan resolves the folder paths only when the native index did not.
    local scanFolders = phase == "scan" and #missing > 0
    local nextPath = 1
    local function step()
        if mine ~= folderBuildToken or state.error then return end
        if (phase == "native" or phase == "scan")
            and not (D == EditMode.Cat.Data and D.IsReady() and dataSource(D) == source) then
            -- Leave attached barriers queued, but mark the worker inactive so the next DATA_READY
            -- call restarts it instead of coalescing onto a pass that can no longer advance.
            folderBuildActiveKey = nil
            folderBuildPublishedKey = nil
            folderBuildPending = details
            return
        end
        local Work = EditMode.Cat.Work
        local deadline = Work and Work.Deadline()
        if phase == "native" then
            -- A warm native folder topology resolves a recursive rule without crossing the Data
            -- facade for every catalogue row. Any absent/rejected call discards the partial native
            -- result and takes the unchanged chunked Lua path below.
            while nextPath <= #missing do
                local path = missing[nextPath]
                local ok, count = pcall(nativeResolver, path, sets[path])
                count = ok and tonumber(count) or -1
                if not count or count < 0 then
                    for j = 1, #missing do sets[missing[j]], counts[missing[j]] = {}, 0 end
                    phase, scanFolders = "scan", true
                    break
                end
                counts[path], nextPath = count, nextPath + 1
                if nextPath <= #missing and Work and Work.Expired(deadline) then
                    scheduleFolderWork(step)
                    return
                end
            end
            if #matching > 0 then phase = "scan" end
            if phase == "scan" then
                if n > 0 then scheduleFolderWork(step); return end
            end
            phase = "admit"
        elseif phase == "scan" then
            local maximum = math.min(i + folderWorkBudget(), n)
            repeat
            local stop = Work and math.min(i + 16, maximum) or maximum
            if type(D.PrepareReadBatch) == "function" then
                D.PrepareReadBatch(i + 1, stop - i, false)
            end
            while i < stop do
                i = i + 1
                local rawFileID, ignoredDisplayID, shownName = D.Get(i)
                local fid = fileID(rawFileID)
                if fid and #matching > 0 then
                    local name = keywordName(D, i, shownName)
                    if name and not keywordSkipped(name) then
                        for k = 1, #matching do
                            local entry = matching[k]
                            local set = sets[entry.path]
                            if not set[fid] and keywordMatch(name, entry.rule) then
                                set[fid], counts[entry.path] = true, counts[entry.path] + 1
                            end
                        end
                    end
                end
                if fid and scanFolders then
                    local path
                    if F and type(F.IsReady) == "function" and F.IsReady()
                        and type(F.PathOf) == "function" then
                        path = F.PathOf(i)
                    end
                    if not path and F and type(F.PathForFile) == "function" then
                        -- The stored object-list name keeps a patch file's path; its label does not.
                        local nameOf = D.GetStoredSearchName or D.GetSearchName
                        local searchName = type(nameOf) == "function" and nameOf(i) or nil
                        path = F.PathForFile(fid, searchName)
                    end
                    path = normalizeFolderPath(path)
                    -- Every slash-terminated prefix of the record's folder can name a rule.
                    local slash = path and path:find("/", 1, true)
                    while slash do
                        local prefix = path:sub(1, slash)
                        local set = wanted[prefix] and sets[prefix]
                        if set and not set[fid] then
                            set[fid], counts[prefix] = true, counts[prefix] + 1
                        end
                        slash = path:find("/", slash + 1, true)
                    end
                end
            end
            until i >= maximum or (Work and Work.Expired(deadline))
            if i < n then scheduleFolderWork(step); return end
            phase = "admit"
        end
        if phase == "admit" then admit(); phase = "index" end
        -- Reverse index: one path per FileID, or a list where nested rule paths share it. The
        -- complete sets are never edited, so `next` can resume a set on a later frame.
        local spent = 0
        while indexAt <= #indexPaths do
            local path = indexPaths[indexAt]
            local set = sets[path]
            local fid = next(set, indexKey)
            while fid ~= nil do
                local current = files[fid]
                if current == nil then files[fid] = path
                elseif type(current) == "string" then files[fid] = { current, path }
                else current[#current + 1] = path end
                indexKey, spent = fid, spent + 1
                if spent % 256 == 0 and Work and Work.Expired(deadline) then
                    scheduleFolderWork(step)
                    return
                end
                fid = next(set, indexKey)
            end
            indexAt, indexKey = indexAt + 1, nil
        end
        state.folders = { sets = sets, counts = counts, owners = owners, pathsOf = pathsOf,
            files = files, work = work, source = source }
        state.revision = state.revision + 1
        details.revision = state.revision
        event("folder-membership", details.id, nil, details)
        reportFolderRefusals(refused)
        complete()
    end

    if #missing == 0 then phase = #matching > 0 and "scan" or "admit" end
    if phase == "scan" and n <= 0 then phase = "admit" end
    if phase == "scan" then scheduleFolderWork(step) else step() end
    return true
end

-- Any rule that resolves at runtime: a folder rule or a keyword rule.
function Collections.HasFolderRules()
    ensureReady()
    for id, paths in pairs(state.folderRules) do
        if state.nodes[id] and next(paths or EMPTY) then return true end
    end
    for id in pairs(state.keywordRules) do
        if state.nodes[id] then return true end
    end
    return false
end

function Collections.IsFolderMember(id, path)
    ensureReady()
    id, path = canonicalID(id), normalizeFolderPath(path)
    return id and path and state.folderRules[id] and state.folderRules[id][path] and true or false
end

-- -----------------------------------------------------------------------------------------
-- Membership confirmation / one-shot undo
-- -----------------------------------------------------------------------------------------

local undoActions, undoOrder, undoSerial = {}, {}, 0
local undoHeldFiles = 0       -- changed files held across undoActions (see undoCost)
local membershipUndoHead, folderUndoHead = {}, {}
local undoSession = tostring(type(time) == "function" and time() or 0) .. "-"
    .. tostring(math.floor(((type(GetTime) == "function" and GetTime()) or 0) * 1000))

local function chatLabel(value)
    value = tostring(value or "")
    value = value:gsub("%[.-%]%s*", ""):gsub("[\r\n]+", " ")
        :gsub("[%c|]", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return value
end

local function collectionLabel(id)
    local path = Collections.PathString(id)
    return chatLabel(path or id)
end

local function fileLabel(fid)
    local data = EditMode and EditMode.Cat and EditMode.Cat.Data
    local name = data and type(data.GetNameByFileID) == "function"
        and data.GetNameByFileID(fid) or nil
    name = chatLabel(name)
    return name ~= "" and name or ("FileID " .. tostring(fid))
end

local function chat(message)
    local line = (EditMode and EditMode.CHAT_SENTINEL or "|cff4594c1[Epsilon Edit Mode]|r")
        .. " " .. tostring(message or "")
    local frame = rawget(_G, "DEFAULT_CHAT_FRAME")
    if frame and type(frame.AddMessage) == "function" then
        frame:AddMessage(line)
    elseif type(print) == "function" then
        print(line)
    end
end

-- Name refused folder rules once per distinct set, so later resolutions do not repeat it.
local reportedRefusals = ""
reportFolderRefusals = function(refused)
    local keys = {}
    for i = 1, #refused do keys[i] = refused[i].id .. "\t" .. refused[i].path end
    local key = table.concat(keys, "\n")
    if key == reportedRefusals then return end
    reportedRefusals = key
    if #refused == 0 then return end
    local first = ("folder |cffffffff%s|r in |cffffd100%s|r")
        :format(chatLabel(refused[1].path), collectionLabel(refused[1].id))
    if refused[1].keywords then
        first = ("keyword rule of |cffffd100%s|r"):format(collectionLabel(refused[1].id))
    end
    local limit = groupedNumber(MAX_EXPANDED_WORK)
    if #refused == 1 and refused[1].keywords then
        chat(("The %s is not applied: it would exceed the collection limit of %s object memberships."
            .. " Use fewer or longer words."):format(first, limit))
    elseif #refused == 1 then
        chat(("The %s is not applied: it would exceed the collection limit of %s object memberships."
            .. " Remove the rule or assign a narrower folder."):format(first, limit))
    else
        chat(("%d folder rules are not applied: they would exceed the collection limit of %s object"
            .. " memberships, starting with the %s. Remove folder rules or assign narrower folders.")
            :format(#refused, limit, first))
    end
end

-- Changed files one action holds: a bulk action keeps a change record and two override
-- snapshots for each of its files; every other action names one file or folder.
local function undoCost(action)
    return action.kind == "files" and #action.changes or 1
end

-- A head names the newest live undo for one membership or folder rule. It leaves with its
-- action, so the head maps stay as small as the history; a head left by another action is kept.
local function clearUndoHead(token, action)
    if action.kind == "folder" then
        if folderUndoHead[action.key] == token then folderUndoHead[action.key] = nil end
    elseif action.kind == "files" then
        for _, change in ipairs(action.changes) do
            if membershipUndoHead[change.key] == token then membershipUndoHead[change.key] = nil end
        end
    elseif membershipUndoHead[action.key] == token then
        membershipUndoHead[action.key] = nil
    end
end

-- Every action leaves the history here: consumed by its link, evicted, or discarded with its
-- collection. A token already gone is ignored, so each action is counted out once. A consumed
-- link still needs its heads while it validates, so it clears them itself afterwards.
local function takeUndo(token)
    local action = token and undoActions[token]
    if not action then return nil end
    undoActions[token] = nil
    undoHeldFiles = math.max(0, undoHeldFiles - undoCost(action))
    return action
end

local function dropUndo(token)
    local action = takeUndo(token)
    if action then clearUndoHead(token, action) end
    return action
end

-- The previous token becomes the head again only while its action can still be undone.
local function liveToken(token)
    if token ~= nil and undoActions[token] then return token end
    return nil
end

local function rememberUndo(action)
    undoSerial = undoSerial + 1
    local token = undoSession .. "-" .. tostring(undoSerial)
    undoActions[token] = action
    undoOrder[#undoOrder + 1] = token
    undoHeldFiles = undoHeldFiles + undoCost(action)
    -- Evict the oldest first. The newest action stays undoable even when it alone is over budget.
    while #undoOrder > MAX_UNDO_ACTIONS
        or (undoHeldFiles > MAX_UNDO_FILES and #undoOrder > 1) do
        dropUndo(table.remove(undoOrder, 1))
    end
    return token
end

-- Undo actions of a deleted collection can never apply again; drop them and their heads.
local function discardCollectionUndo(id)
    local kept = {}
    for i = 1, #undoOrder do
        local token = undoOrder[i]
        local action = undoActions[token]
        if action and action.id == id then
            dropUndo(token)
        elseif action then
            kept[#kept + 1] = token
        end
    end
    undoOrder = kept
end

local function undoLink(token)
    return ("|cff33ccff|Hepsiloneditmode_collection_undo:%s|h[Undo]|h|r"):format(token)
end

local function fileOverrideSnapshot(id, fid)
    return {
        included = state.direct[id] and state.direct[id][fid] and true or false,
        excluded = state.exclusions[id] and state.exclusions[id][fid] and true or false,
    }
end

local function overrideMatches(a, b)
    return type(a) == "table" and type(b) == "table"
        and (a.included and true or false) == (b.included and true or false)
        and (a.excluded and true or false) == (b.excluded and true or false)
end

local function reportMembership(id, fid, before, after, beforeOverride, afterOverride)
    local key = id .. ":" .. tostring(fid)
    local action = {
        kind = "file",
        id = id, fileid = fid, before = before and true or false, after = after and true or false,
        beforeOverride = beforeOverride, afterOverride = afterOverride,
        beforeToken = membershipUndoHead[key], key = key,
    }
    local token = rememberUndo(action)
    action.token = token
    membershipUndoHead[key] = token
    local verb = after and "Added" or "Removed"
    chat(("%s |cffffffff%s|r %s |cffffd100%s|r. %s")
        :format(verb, fileLabel(fid), after and "to" or "from", collectionLabel(id), undoLink(token)))
end

local function directState(id, fid)
    return isMember(id, fid) and true or false
end

local function mutateMember(id, fid, want, quiet)
    if Collections.IsPatch(id) then return false, "patch collection" end
    local set = state.direct[id]
    if not set then set = {}; state.direct[id] = set end
    local excluded = state.exclusions[id]
    if not excluded then excluded = {}; state.exclusions[id] = excluded end
    local before = directState(id, fid)
    if before == want then return false, "unchanged" end
    local beforeOverride = fileOverrideSnapshot(id, fid)
    local afterCount = (want or folderOwns(id, fid)) and 1 or 0
    local delta = afterCount - (beforeOverride.included and 1 or 0) - (beforeOverride.excluded and 1 or 0)
    local admitted, admissionError = reserveRows(id, delta, 0)
    if not admitted then return false, admissionError end
    local beforeFile = fileSnapshot(fid)
    if want then
        set[fid] = true
        excluded[fid] = nil
    else
        set[fid] = nil
        -- Persist a negative override only when a folder rule would otherwise put the file back.
        excluded[fid] = folderOwns(id, fid) or nil
    end
    local raw = state.db
    if not raw.members[id] then raw.members[id] = set end
    raw.excluded[id] = excluded
    local details = updateFile(id, fid, { before = before, beforeFile = beforeFile })
    local after = directState(id, fid)
    local afterOverride = fileOverrideSnapshot(id, fid)
    details.member = after
    event("membership", id, fid, details)
    if not quiet then reportMembership(id, fid, before, after, beforeOverride, afterOverride) end
    return true
end

function Collections.SetMember(id, fid, on)
    ensureReady()
    if state.error then return false, state.error end
    id, fid = canonicalID(id), fileID(fid)
    if not (id and state.nodes[id]) then return false, "invalid collection" end
    if not fid then return false, "invalid fileid" end
    local want = on and true or false
    local ok, err = mutateMember(id, fid, want, false)
    if ok and want then
        local cat = catalogue(true)
        if cat then cat.lastItemCollection = id end
    end
    return ok, err
end

function Collections.ToggleMember(id, fid)
    ensureReady()
    if state.error then return false, state.error end
    id, fid = canonicalID(id), fileID(fid)
    if not (id and state.nodes[id]) then return false, "invalid collection" end
    if not fid then return false, "invalid fileid" end
    local want = not directState(id, fid)
    local ok, err = mutateMember(id, fid, want, false)
    if ok and want then
        local cat = catalogue(true)
        if cat then cat.lastItemCollection = id end
    end
    return ok, err
end

-- Several objects join or leave one collection together (Edit Mode's Inspector assigns its whole
-- selection). One changed object reports as SetMember does; more share one chat line, whose Undo
-- restores all of them. Returns true, the error that stopped a partial batch, and the count changed.
function Collections.SetMembers(id, fids, on)
    ensureReady()
    if state.error then return false, state.error end
    id = canonicalID(id)
    if not (id and state.nodes[id]) then return false, "invalid collection" end
    if Collections.IsPatch(id) then return false, "patch collection" end
    local want, files, seen = on and true or false, {}, {}
    for _, value in ipairs(type(fids) == "table" and fids or EMPTY) do
        local fid = fileID(value)
        if fid and not seen[fid] then
            seen[fid] = true
            if directState(id, fid) ~= want then files[#files + 1] = fid end
        end
    end
    if #files == 0 then return false, next(seen) and "unchanged" or "invalid fileid" end
    if #files == 1 then
        local ok, err = Collections.SetMember(id, files[1], want)
        return ok, err, ok and 1 or 0
    end
    local changes, stopped = {}, nil
    for i = 1, #files do
        local fid = files[i]
        local beforeOverride = fileOverrideSnapshot(id, fid)
        local ok, err = mutateMember(id, fid, want, true)
        if not ok then stopped = err; break end
        changes[#changes + 1] = { fileid = fid, key = id .. ":" .. tostring(fid),
            beforeOverride = beforeOverride, afterOverride = fileOverrideSnapshot(id, fid) }
    end
    if #changes == 0 then return false, stopped end
    if want then
        local cat = catalogue(true)
        if cat then cat.lastItemCollection = id end
    end
    local action = { kind = "files", id = id, after = want, changes = changes }
    local token = rememberUndo(action)
    action.token = token
    for _, change in ipairs(changes) do
        change.beforeToken = membershipUndoHead[change.key]
        membershipUndoHead[change.key] = token
    end
    chat(("%s %d objects %s |cffffd100%s|r. %s"):format(want and "Added" or "Removed", #changes,
        want and "to" or "from", collectionLabel(id), undoLink(token)))
    return true, stopped, #changes
end

-- One explicit pick on or off, and nothing else: a folder or keyword rule that covers the file
-- keeps covering it, and removing a pick leaves nothing out. Adding one clears a leave-out,
-- since an explicit pick wins over it.
local function setPick(id, fid, want)
    local set = state.direct[id]
    if not set then set = {}; state.direct[id] = set end
    local excluded = state.exclusions[id]
    if not excluded then excluded = {}; state.exclusions[id] = excluded end
    if (set[fid] and true or false) == want then return false, "unchanged" end
    local before = directState(id, fid)
    local beforeOverride = fileOverrideSnapshot(id, fid)
    local delta = want and (1 - (beforeOverride.excluded and 1 or 0)) or -1
    local admitted, admissionError = reserveRows(id, delta, 0)
    if not admitted then return false, admissionError end
    local beforeFile = fileSnapshot(fid)
    if want then set[fid], excluded[fid] = true, nil else set[fid] = nil end
    local raw = state.db
    if not raw.members[id] then raw.members[id] = set end
    raw.excluded[id] = excluded
    local details = updateFile(id, fid, { before = before, beforeFile = beforeFile })
    details.member = directState(id, fid)
    event("membership", id, fid, details)
    return true
end

-- Sync with another addon (Epsilon Viewer): its picks are this collection's explicit picks. No
-- chat line or Undo, because the other addon's own edit is what the player made. Returns true,
-- the error that stopped a partial batch, and the count changed.
function Collections.SetMembersQuiet(id, fids, on)
    ensureReady()
    if state.error then return false, state.error, 0 end
    id = canonicalID(id)
    if not (id and state.nodes[id]) then return false, "invalid collection", 0 end
    if Collections.IsPatch(id) then return false, "patch collection", 0 end
    local want, changed, stopped, seen = on and true or false, 0, nil, {}
    for _, value in ipairs(type(fids) == "table" and fids or EMPTY) do
        local fid = fileID(value)
        if fid and not seen[fid] then
            seen[fid] = true
            local ok, err = setPick(id, fid, want)
            if ok then changed = changed + 1
            elseif err ~= "unchanged" then stopped = err; break end
        end
    end
    return changed > 0, stopped, changed
end

-- The files a collection names one by one: no folder members, no child collections.
function Collections.GetExplicitMembers(id)
    ensureReady()
    local out = {}
    local canonical = canonicalID(id)
    for fid in pairs(canonical and state.direct[canonical] or EMPTY) do out[fid] = true end
    return out
end

function Collections.AssignLastItemCollection(fid)
    ensureReady()
    if state.error then return false, state.error end
    fid = fileID(fid)
    local id = Collections.GetLastItemCollection()
    if not (id and fid) then return false, id, "missing" end
    -- An intended Ctrl-click is still handled when the object is already present; it must not
    -- fall through and spawn merely because there was no membership mutation to report.
    if directState(id, fid) then return true, id, "unchanged" end
    local ok, err = Collections.SetMember(id, fid, true)
    return ok, id, err
end

local function folderState(id, path)
    return state.folderRules[id] and state.folderRules[id][path] and true or false
end

local function reportFolderMembership(id, path, before, after)
    local key = id .. ":folder:" .. path
    local action = {
        kind = "folder", id = id, path = path, before = before, after = after,
        beforeToken = folderUndoHead[key], key = key,
    }
    local token = rememberUndo(action)
    action.token = token
    folderUndoHead[key] = token
    local verb = after and "Assigned" or "Removed"
    chat(("%s folder |cffffffff%s|r %s collection |cffffd100%s|r. %s")
        :format(verb, chatLabel(path), after and "to" or "from", collectionLabel(id), undoLink(token)))
end

-- Members a new rule adds to its collection: none under one of its rules, otherwise the path's
-- count less the resolved paths it absorbs. An uncounted path adds nothing here; publication
-- still admits it against the limit.
local function addedFolderWork(id, path)
    for other in pairs(state.folderRules[id] or EMPTY) do
        if path:sub(1, #other) == other then return 0 end
    end
    local count = folderPathCount(path)
    if not count then return 0 end
    for _, resolved in ipairs(state.folders.pathsOf[id] or EMPTY) do
        if resolved:sub(1, #path) == path then count = count - (state.folders.counts[resolved] or 0) end
    end
    return math.max(0, count) * (state.depth[id] or 1)
end

local function mutateFolder(id, path, want, quiet)
    if Collections.IsPatch(id) then return false, "patch collection" end
    local set = state.folderRules[id]
    if not set then set = {}; state.folderRules[id] = set end
    local before = folderState(id, path)
    if before == want then return false, "unchanged" end
    local admitted, admissionError = reserveRows(id, 0, want and 1 or -1,
        want and addedFolderWork(id, path) or 0)
    if not admitted then
        if not quiet then
            chat(("Could not assign folder |cffffffff%s|r to |cffffd100%s|r: %s.")
                :format(chatLabel(path), collectionLabel(id), admissionError))
        end
        return false, admissionError
    end
    if want then set[path] = true else set[path] = nil end
    state.db.folders[id] = set
    local details = { id = id, path = path, assigned = want, action = want and "assign" or "remove" }
    Collections.RebuildFolderMembership(details)
    if not quiet then reportFolderMembership(id, path, before, want) end
    return true
end

function Collections.SetFolderMember(id, path, on)
    ensureReady()
    if state.error then return false, state.error end
    id, path = canonicalID(id), normalizeFolderPath(path)
    if not (id and state.nodes[id]) then return false, "invalid collection" end
    if not path then return false, "invalid folder" end
    return mutateFolder(id, path, on and true or false, false)
end

function Collections.ToggleFolderMember(id, path)
    ensureReady()
    if state.error then return false, state.error end
    id, path = canonicalID(id), normalizeFolderPath(path)
    if not (id and state.nodes[id]) then return false, "invalid collection" end
    if not path then return false, "invalid folder" end
    return mutateFolder(id, path, not folderState(id, path), false)
end

-- -----------------------------------------------------------------------------------------
-- Keyword rules (Epsilon Viewer's include and exclude words)
-- -----------------------------------------------------------------------------------------

-- Words split and cleaned the way a rule keeps them, and the text that identifies the rule ("" for
-- none). Exclude words without include words make no rule and come back empty.
function Collections.NormalizeKeywords(include, exclude)
    local rule = keywordRule(include, exclude)
    if not rule then return {}, {}, "" end
    return copyList(rule.include), copyList(rule.exclude), rule.key
end

-- A collection's include and exclude words (fresh lists), or nil without a rule.
function Collections.GetKeywords(id)
    ensureReady()
    local rule = state.keywordRules[canonicalID(id) or ""]
    if not rule then return nil end
    return copyList(rule.include), copyList(rule.exclude)
end

-- How many objects the rule lists once resolved; nil while it resolves, has no rule, or is held
-- back by the collection limit.
function Collections.GetKeywordMatchCount(id)
    ensureReady()
    id = canonicalID(id)
    local rule = id and state.keywordRules[id]
    if not rule then return nil end
    local owners = state.folders.owners[rule.key]
    if owners and owners[id] then return state.folders.counts[rule.key] or 0 end
    return nil
end

-- The collection also lists every object whose name holds one include word and no exclude word.
-- Words come as lists or as text split on spaces and commas; no include words clears the rule.
-- quiet skips the chat line, for another addon's edit (Epsilon Viewer's sync).
function Collections.SetKeywords(id, include, exclude, quiet)
    ensureReady()
    if state.error then return false, state.error end
    id = canonicalID(id)
    if not (id and state.nodes[id]) then return false, "invalid collection" end
    if Collections.IsPatch(id) then return false, "patch collection" end
    local rule, current = keywordRule(include, exclude), state.keywordRules[id]
    if (rule and rule.key) == (current and current.key) then return false, "unchanged" end
    state.keywordRules[id] = rule
    if type(state.db.keywords) ~= "table" then state.db.keywords = {} end
    state.db.keywords[id] = rule and storedKeywords(rule) or nil
    state.revision = state.revision + 1
    event("keywords", id, nil, { action = "keywords", revision = state.revision })
    Collections.RebuildFolderMembership({ id = id, action = "keywords" })
    if not quiet then
        if not rule then
            chat(("Cleared the keywords of |cffffd100%s|r."):format(collectionLabel(id)))
        else
            local leaving = #rule.exclude > 0
                and (", leaving out |cffffffff%s|r"):format(chatLabel(table.concat(rule.exclude, ", "))) or ""
            chat(("|cffffd100%s|r now lists objects named with |cffffffff%s|r%s.")
                :format(collectionLabel(id), chatLabel(table.concat(rule.include, ", ")), leaving))
        end
    end
    return true
end

local applyUndo

function Collections.HandleUndoLink(link)
    local token = type(link) == "string" and link:match("epsiloneditmode_collection_undo:([^|]+)")
    if not token then return false end
    ensureReady()
    if state.error then return false, state.error end
    local action = takeUndo(token)                   -- every link is one-shot, success or stale
    if not action then
        chat("That collection membership undo is no longer available.")
        return true
    end
    applyUndo(action)
    -- A refused undo leaves its heads behind; a successful one already moved them back.
    clearUndoHead(token, action)
    return true
end

applyUndo = function(action)
    if not state.nodes[action.id] or Collections.IsPatch(action.id) then
        chat("That collection membership undo is no longer available.")
        return true
    end
    if action.kind == "folder" then
        if folderUndoHead[action.key] ~= action.token
            or folderState(action.id, action.path) ~= action.after then
            chat("Could not undo that folder collection assignment: it has a newer change.")
            return true
        end
        folderUndoHead[action.key] = liveToken(action.beforeToken)
        local ok = mutateFolder(action.id, action.path, action.before, true)
        chat(ok and ("Undid collection assignment for folder |cffffffff%s|r in |cffffd100%s|r.")
            :format(chatLabel(action.path), collectionLabel(action.id))
            or "Could not undo that folder collection assignment.")
        return true
    end

    if action.kind == "files" then
        local delta = 0
        for _, change in ipairs(action.changes) do
            local now = fileOverrideSnapshot(action.id, change.fileid)
            if membershipUndoHead[change.key] ~= action.token or not overrideMatches(now, change.afterOverride) then
                chat("Could not undo that collection membership: it has a newer change.")
                return true
            end
            delta = delta + (change.beforeOverride.included and 1 or 0) + (change.beforeOverride.excluded and 1 or 0)
                - (now.included and 1 or 0) - (now.excluded and 1 or 0)
        end
        if not reserveRows(action.id, delta, 0) then
            chat("Could not undo that collection membership: the collection limit would be exceeded.")
            return true
        end
        local members, excluded = state.db.members[action.id], state.db.excluded[action.id]
        for _, change in ipairs(action.changes) do
            local fid = change.fileid
            local beforeFile = fileSnapshot(fid)
            members[fid] = change.beforeOverride.included or nil
            excluded[fid] = change.beforeOverride.excluded or nil
            membershipUndoHead[change.key] = liveToken(change.beforeToken)
            local details = updateFile(action.id, fid, { before = action.after, beforeFile = beforeFile })
            details.member = directState(action.id, fid)
            event("membership", action.id, fid, details)
        end
        chat(("Undid collection membership for %d objects in |cffffd100%s|r.")
            :format(#action.changes, collectionLabel(action.id)))
        return true
    end

    local currentOverride = fileOverrideSnapshot(action.id, action.fileid)
    if membershipUndoHead[action.key] ~= action.token
        or not overrideMatches(currentOverride, action.afterOverride) then
        chat("Could not undo that collection membership: it has a newer change.")
        return true
    end
    local members, excluded = state.db.members[action.id], state.db.excluded[action.id]
    local delta = (action.beforeOverride.included and 1 or 0) + (action.beforeOverride.excluded and 1 or 0)
        - (currentOverride.included and 1 or 0) - (currentOverride.excluded and 1 or 0)
    local admitted = reserveRows(action.id, delta, 0)
    if not admitted then
        chat("Could not undo that collection membership: the collection limit would be exceeded.")
        return true
    end
    local beforeFile = fileSnapshot(action.fileid)
    if action.beforeOverride.included then members[action.fileid] = true else members[action.fileid] = nil end
    if action.beforeOverride.excluded then excluded[action.fileid] = true else excluded[action.fileid] = nil end
    membershipUndoHead[action.key] = liveToken(action.beforeToken)
    local details = updateFile(action.id, action.fileid, { before = action.after, beforeFile = beforeFile })
    details.member = directState(action.id, action.fileid)
    event("membership", action.id, action.fileid, details)
    chat(("Undid collection membership for |cffffffff%s|r in |cffffd100%s|r.")
        :format(fileLabel(action.fileid), collectionLabel(action.id)))
    return true
end

-- -----------------------------------------------------------------------------------------
-- Mutation API
-- -----------------------------------------------------------------------------------------

-- Collection interchange -----------------------------------------------------------------
--
-- EEMC1 is a deterministic, checksummed text package wrapped in ordinary Base64. It contains
-- collection hierarchy, explicit FileID memberships/exclusions, and recursive folder rules.
-- It deliberately excludes hidden/filter state because visibility is a local UI preference.
-- The decoder is data-only: imported text is never evaluated as Lua.

local BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local BASE64_VALUES = {}
for i = 1, #BASE64_ALPHABET do BASE64_VALUES[BASE64_ALPHABET:byte(i)] = i - 1 end

local function base64Encode(value)
    local out = {}
    for i = 1, #value, 3 do
        local a = value:byte(i) or 0
        local b = value:byte(i + 1) or 0
        local c = value:byte(i + 2) or 0
        local n = a * 65536 + b * 256 + c
        local one = math.floor(n / 262144) % 64
        local two = math.floor(n / 4096) % 64
        local three = math.floor(n / 64) % 64
        local four = n % 64
        out[#out + 1] = BASE64_ALPHABET:sub(one + 1, one + 1)
        out[#out + 1] = BASE64_ALPHABET:sub(two + 1, two + 1)
        out[#out + 1] = i + 1 <= #value and BASE64_ALPHABET:sub(three + 1, three + 1) or "="
        out[#out + 1] = i + 2 <= #value and BASE64_ALPHABET:sub(four + 1, four + 1) or "="
    end
    return table.concat(out)
end

-- Scanning a long string pattern by pattern is the slowest part of reading it, so the scans run a
-- piece at a time and can yield between pieces. `tick`, when given, hears the share done (0 to 1).
-- "=" has no value, so a padded first or second character fails the padding check.
local function base64Decode(value, tick)
    value = tostring(value or "")
    local pieces = {}
    for at = 1, #value, 16384 do
        local piece = value:sub(at, at + 16383)
        if piece:find("%s") then piece = piece:gsub("%s", "") end
        pieces[#pieces + 1] = piece
        if tick then tick(0.1 * at / #value) end
    end
    value = table.concat(pieces)
    if value == "" or #value % 4 ~= 0 then return nil, "invalid Base64 length" end
    for at = 1, #value, 16384 do
        if value:sub(at, at + 16383):find("[^A-Za-z0-9%+/%=]") then return nil, "invalid Base64 character" end
        if tick then tick(0.1 + 0.1 * at / #value) end
    end

    local out, count, size = {}, 0, #value
    local byte, char, values = string.byte, string.char, BASE64_VALUES
    for i = 1, size, 4 do
        local c1, c2, c3, c4 = byte(value, i, i + 3)
        local v1, v2, v3, v4 = values[c1], values[c2], values[c3], values[c4]
        count = count + 1
        if v1 and v2 and v3 and v4 then
            local n = v1 * 262144 + v2 * 4096 + v3 * 64 + v4
            local third = n % 256
            n = (n - third) / 256
            local second = n % 256
            out[count] = char((n - second) / 256, second, third)
        else
            local last = i + 3 == size
            if not (v1 and v2) or (v3 == nil and v4 ~= nil) or not last then
                return nil, "invalid Base64 padding"
            end
            local n = v1 * 262144 + v2 * 4096 + (v3 or 0) * 64
            local second = (n % 65536 - n % 256) / 256
            out[count] = v3 and char((n - n % 65536) / 65536, second) or char((n - n % 65536) / 65536)
        end
        if tick and count % 2048 == 0 then tick(0.2 + 0.8 * i / size) end
    end
    return table.concat(out)
end

-- Eight bytes per call and one reduction per block give the same sums as one byte at a time.
local function adler32(value, tick)
    local a, b, size, at, byte = 1, 0, #value, 1, string.byte
    while at + 7 <= size do
        local c1, c2, c3, c4, c5, c6, c7, c8 = byte(value, at, at + 7)
        a = a + c1; b = b + a; a = a + c2; b = b + a; a = a + c3; b = b + a; a = a + c4; b = b + a
        a = a + c5; b = b + a; a = a + c6; b = b + a; a = a + c7; b = b + a; a = a + c8; b = b + a
        a, b = a % 65521, b % 65521
        at = at + 8
        if tick and at % 16384 == 1 then tick(at / size) end
    end
    for i = at, size do
        a = (a + byte(value, i)) % 65521
        b = (b + a) % 65521
    end
    return b * 65536 + a
end

local function escapeField(value)
    return (tostring(value or ""):gsub("%%", "%%25"):gsub("\t", "%%09")
        :gsub("\r", "%%0D"):gsub("\n", "%%0A"))
end

local function unescapeField(value)
    local out, cursor = {}, 1
    while cursor <= #value do
        local marker = value:find("%", cursor, true)
        if not marker then out[#out + 1] = value:sub(cursor); break end
        out[#out + 1] = value:sub(cursor, marker - 1)
        local hex = value:sub(marker + 1, marker + 2)
        if #hex ~= 2 or not hex:match("^%x%x$") then return nil, "invalid field escape" end
        out[#out + 1] = string.char(tonumber(hex, 16))
        cursor = marker + 3
    end
    return table.concat(out)
end

local function splitTabs(line)
    local out, cursor = {}, 1
    while true do
        local marker = line:find("\t", cursor, true)
        if not marker then out[#out + 1] = line:sub(cursor); break end
        out[#out + 1] = line:sub(cursor, marker - 1)
        cursor = marker + 1
    end
    return out
end

local function sortedFileIDs(set)
    local out = {}
    for rawFileID, enabled in pairs(set or EMPTY) do
        local fid = enabled and fileID(rawFileID) or nil
        if fid then out[#out + 1] = fid end
    end
    table.sort(out)
    return out
end

local function fileSetLine(kind, index, set)
    local ids = sortedFileIDs(set)
    if #ids == 0 then return nil, 0 end
    for i = 1, #ids do ids[i] = tostring(ids[i]) end
    return kind .. "\t" .. tostring(index) .. "\t" .. table.concat(ids, ","), #ids
end

function Collections.Export(rootID)
    ensureReady()
    local roots = state.roots
    if rootID ~= nil and rootID ~= false and rootID ~= "" then
        local id = canonicalID(rootID)
        if not (id and state.nodes[id]) then return nil, "invalid collection" end
        if Collections.IsPatch(id) then return nil, "patch collection" end
        roots = { id }
    end
    if #roots == 0 then return nil, "no collections to export" end

    local rows, indexByID = {}, {}
    local function walk(id, parentIndex)
        if Collections.IsPatch(id) then return end
        local index = #rows + 1
        rows[index] = { id = id, parent = parentIndex or 0 }
        indexByID[id] = index
        local children = state.children[id] or EMPTY
        for i = 1, #children do walk(children[i], index) end
    end
    for i = 1, #roots do walk(roots[i], 0) end
    if #rows == 0 then return nil, "no collections to export" end
    if #rows > MAX_IMPORT_NODES then return nil, "too many collections to export" end

    local lines = { "EEMCOLL\t1" }
    local memberCount, exclusionCount, folderCount, keywordCount = 0, 0, 0, 0
    for index = 1, #rows do
        local row, node = rows[index], state.nodes[rows[index].id]
        local nodeFields = {
            "N", tostring(index), tostring(row.parent), escapeField(node.name),
        }
        local color = Collections.GetColor(row.id)
        if color ~= "gold" then nodeFields[5] = color end
        lines[#lines + 1] = table.concat(nodeFields, "\t")
        local memberLine, members = fileSetLine("M", index, state.direct[row.id])
        if memberLine then lines[#lines + 1] = memberLine; memberCount = memberCount + members end
        local exclusionLine, exclusions = fileSetLine("X", index, state.exclusions[row.id])
        if exclusionLine then
            lines[#lines + 1] = exclusionLine
            exclusionCount = exclusionCount + exclusions
        end
        if memberCount + exclusionCount > MAX_IMPORT_FILE_ROWS then
            return nil, "too many FileIDs to export"
        end
        local paths = sortedKeys(state.folderRules[row.id])
        for i = 1, #paths do
            lines[#lines + 1] = "F\t" .. tostring(index) .. "\t" .. escapeField(paths[i])
            folderCount = folderCount + 1
            if folderCount > MAX_IMPORT_FOLDER_ROWS then return nil, "too many folder rules to export" end
        end
        -- K row: include words, then exclude words when there are some, each space-separated.
        local rule = state.keywordRules[row.id]
        if rule then
            local fields = { "K", tostring(index), escapeField(table.concat(rule.include, " ")) }
            if #rule.exclude > 0 then fields[4] = escapeField(table.concat(rule.exclude, " ")) end
            lines[#lines + 1] = table.concat(fields, "\t")
            keywordCount = keywordCount + 1
        end
    end

    local body = table.concat(lines, "\n")
    local payload = body .. "\nC\t" .. tostring(adler32(body))
    if #payload > MAX_INTERCHANGE_DECODED then return nil, "collection export is too large" end
    local encoded = INTERCHANGE_PREFIX .. base64Encode(payload)
    if #encoded > MAX_INTERCHANGE_ENCODED then return nil, "collection export is too large" end
    return encoded, {
        nodes = #rows, members = memberCount, exclusions = exclusionCount, folders = folderCount,
        keywords = keywordCount,
    }
end

local function parseInteger(value, minimum)
    local number = tonumber(value)
    if not number or number > MAX_ID or number ~= math.floor(number) or number < (minimum or 0) then return nil end
    return number
end

local function parseFileSet(value, package, tick)
    local out = {}
    if value == "" then return nil, "empty FileID row" end
    local tokens = 0
    for token, at in (value .. ","):gmatch("(.-),()") do
        local fid = fileID(token)
        if not fid then return nil, "invalid FileID" end
        if not out[fid] then
            package.fileRows = package.fileRows + 1
            if package.fileRows > MAX_IMPORT_FILE_ROWS then return nil, "too many FileIDs" end
            out[fid] = true
        end
        tokens = tokens + 1
        if tick and tokens % 256 == 0 then tick(at) end
    end
    return out
end

-- `tick`, when given, hears the share of the work done (0 to 1) and may yield. Shares follow where
-- the time goes: Base64, the checksum, then the rows.
local function decodePackage(text, tick)
    text = tostring(text or "")
    local stop = #text
    while stop > 0 and text:find("^%s", stop) do stop = stop - 1 end
    text = text:sub(text:match("^%s*()"), stop)
    if text:sub(1, #INTERCHANGE_PREFIX) ~= INTERCHANGE_PREFIX then
        return nil, "not an Epsilon Edit Mode collection string"
    end
    local encoded = text:sub(#INTERCHANGE_PREFIX + 1)
    if #encoded > MAX_INTERCHANGE_ENCODED then return nil, "collection string is too large" end
    local decoded, decodeError = base64Decode(encoded, tick and function(share) tick(0.4 * share) end)
    if not decoded then return nil, decodeError end
    if #decoded > MAX_INTERCHANGE_DECODED then return nil, "decoded collection is too large" end

    local body, checksumText = decoded:match("^(.*)\nC\t(%d+)$")
    if not body then return nil, "missing collection checksum" end
    if tonumber(checksumText) ~= adler32(body, tick and function(share) tick(0.4 + 0.05 * share) end) then
        return nil, "collection checksum mismatch"
    end

    local package = { records = {}, fileRows = 0, folderRows = 0, keywordRows = 0 }
    local lineNumber, parsed, size = 0, 0, #body
    local siblingNames = {}
    for line in (body .. "\n"):gmatch("(.-)\n") do
        lineNumber = lineNumber + 1
        if lineNumber == 1 then
            if line ~= "EEMCOLL\t1" then return nil, "unsupported collection format" end
        else
            local fields = splitTabs(line)
            local kind = fields[1]
            if kind == "N" then
                if #fields ~= 4 and #fields ~= 5 then return nil, "invalid collection node row" end
                local color = fields[5] or "gold"
                local validColor = false
                for _, allowed in ipairs(Collections.COLORS) do if color == allowed then validColor = true; break end end
                if not validColor then return nil, "invalid collection color" end
                local index = parseInteger(fields[2], 1)
                local parent = parseInteger(fields[3], 0)
                if index ~= #package.records + 1 or not parent or parent >= index then
                    return nil, "invalid collection hierarchy"
                end
                if index > MAX_IMPORT_NODES then return nil, "too many collections" end
                local rawName, nameError = unescapeField(fields[4])
                local name = rawName and cleanName(rawName) or nil
                if not name or name ~= rawName then return nil, nameError or "invalid collection name" end
                local siblingKey = tostring(parent) .. "\001" .. lowerName(name)
                if siblingNames[siblingKey] then return nil, "duplicate collection name" end
                siblingNames[siblingKey] = true
                package.records[index] = {
                    name = name, parent = parent, color = color, members = {}, excluded = {}, folders = {},
                    memberCount = 0, excludedCount = 0,
                    depth = parent == 0 and 1 or package.records[parent].depth + 1,
                }
            elseif kind == "M" or kind == "X" then
                if #fields ~= 3 then return nil, "invalid membership row" end
                local index = parseInteger(fields[2], 1)
                local record = index and package.records[index] or nil
                if not record then return nil, "membership references an unknown collection" end
                local set, setError = parseFileSet(fields[3], package, tick and function(at)
                    tick(0.45 + 0.45 * (parsed + at) / size)
                end)
                if not set then return nil, setError end
                local key, countKey = "members", "memberCount"
                if kind == "X" then key, countKey = "excluded", "excludedCount" end
                local target, added = record[key], 0
                if next(target) == nil then
                    record[key] = set
                    for _ in pairs(set) do added = added + 1 end
                else
                    for fid in pairs(set) do
                        if not target[fid] then target[fid] = true; added = added + 1 end
                    end
                end
                record[countKey] = record[countKey] + added
            elseif kind == "F" then
                if #fields ~= 3 then return nil, "invalid folder row" end
                local index = parseInteger(fields[2], 1)
                local record = index and package.records[index] or nil
                if not record then return nil, "folder references an unknown collection" end
                local rawPath, pathError = unescapeField(fields[3])
                local path = rawPath and normalizeFolderPath(rawPath) or nil
                if not path or #path > 512 then return nil, pathError or "invalid folder path" end
                if not record.folders[path] then
                    package.folderRows = package.folderRows + 1
                    if package.folderRows > MAX_IMPORT_FOLDER_ROWS then return nil, "too many folder rules" end
                    record.folders[path] = true
                end
            elseif kind == "K" then
                if #fields ~= 3 and #fields ~= 4 then return nil, "invalid keyword row" end
                local index = parseInteger(fields[2], 1)
                local record = index and package.records[index] or nil
                if not record then return nil, "keywords reference an unknown collection" end
                if record.keywords then return nil, "duplicate keyword row" end
                local include, includeError = unescapeField(fields[3])
                local exclude, excludeError = unescapeField(fields[4] or "")
                if not (include and exclude) then return nil, includeError or excludeError end
                local rule = keywordRule(include, exclude)
                if not rule then return nil, "keyword row without include words" end
                record.keywords = rule
                package.keywordRows = package.keywordRows + 1
            else
                return nil, "unknown collection record"
            end
        end
        parsed = parsed + #line + 1
        if tick then tick(0.45 + 0.45 * parsed / size) end
    end
    if #package.records == 0 then return nil, "collection package is empty" end
    local nodes, members, excluded, folders = {}, {}, {}, {}
    for index, record in ipairs(package.records) do
        nodes[index] = { parent = record.parent ~= 0 and record.parent or nil }
        members[index], excluded[index], folders[index] = record.members, record.excluded, record.folders
    end
    local admitted, admissionError, budget = validateBudget(nodes, members, excluded, folders, nil, tick and function() tick(0.9) end)
    if not admitted then return nil, admissionError end
    package.work, package.budget = budget.work, budget
    return package
end

-- Imported folder rules count once the catalogue can count them: each collection's outermost
-- paths, at the estimate folder assignment uses. Uncounted paths are admitted when they resolve.
local function importedFolderCounts(package, counted)
    local out = {}
    for index, record in ipairs(package.records) do
        local count = 0
        for _, path in ipairs(prunedFolderPaths(record.folders)) do
            if counted[path] == nil then counted[path] = folderPathCount(path) or false end
            count = count + (counted[path] or 0)
        end
        out[index] = count
    end
    return out
end

-- `names` holds one parent's sibling names, lowered.
local function uniqueImportedName(names, name)
    if not names or not names[lowerName(name)] then return name end
    for number = 1, 999 do
        local suffix = " (" .. tostring(number + 1) .. ")"
        local room = MAX_NAME - #suffix
        local candidate = cutUtf8(name, math.max(0, room)) .. suffix
        if not names[lowerName(candidate)] then return candidate end
    end
    return nil
end

-- Gives every record its ID, name and order against the current store and writes nothing. One
-- pass over the store answers every sibling name and next-order question.
local function planImport(package, parentID)
    local raw, taken, topOrder = state.db, {}, {}
    for _, node in pairs(raw.nodes) do
        local key = node.parent or ROOT
        local names = taken[key]
        if not names then names = {}; taken[key] = names end
        names[lowerName(node.name)] = true
        local value = orderNumber(node.order)
        if value and value > (topOrder[key] or 0) then topOrder[key] = value end
    end
    local plan = { nextID = raw.nextId, ids = {}, roots = {}, nodes = {} }
    for index = 1, #package.records do
        local record = package.records[index]
        local id, after, allocationError = allocateID(plan.nextID, raw.nodes)
        if not id then return nil, allocationError end
        plan.nextID = after
        local parent = record.parent == 0 and parentID or plan.ids[record.parent]
        local key = parent or ROOT
        local name = uniqueImportedName(taken[key], record.name)
        if not name then return nil, "could not resolve an imported collection name" end
        taken[key] = taken[key] or {}
        taken[key][lowerName(name)] = true
        topOrder[key] = (topOrder[key] or 0) + 1
        plan.ids[index] = id
        if record.parent == 0 then plan.roots[#plan.roots + 1] = id end
        plan.nodes[index] = { id = id, name = name, parent = parent, order = topOrder[key], color = record.color }
    end
    return plan
end

local function importDetails(package, plan)
    local members, exclusions = 0, 0
    for _, record in ipairs(package.records) do
        members, exclusions = members + record.memberCount, exclusions + record.excludedCount
    end
    return { action = "import", roots = plan.roots, nodes = #package.records,
        members = members, exclusions = exclusions, folders = package.folderRows,
        keywords = package.keywordRows or 0 }
end

function Collections.Import(text, parentID)
    ensureReady()
    if state.error then return nil, state.error end
    if parentID == false or parentID == "" then parentID = nil end
    parentID = parentID and canonicalID(parentID) or nil
    if parentID and not state.nodes[parentID] then return nil, "invalid parent" end
    if parentID and Collections.IsPatch(parentID) then return nil, "patch collection" end

    local package, packageError = decodePackage(text)
    if not package then return nil, packageError end
    local plan, planError = planImport(package, parentID)
    if not plan then return nil, planError end

    local raw = state.db
    local originalNextID = raw.nextId
    local nodes, members, excluded, folders = {}, {}, {}, {}
    for id, node in pairs(raw.nodes) do nodes[id] = node end
    for id, set in pairs(raw.members) do members[id] = set end
    for id, set in pairs(raw.excluded) do excluded[id] = set end
    for id, set in pairs(raw.folders) do folders[id] = set end
    -- Bootstrap copies every set it keeps, so the package's own tables need no copy here.
    for index, record in ipairs(package.records) do
        local id = plan.ids[index]
        nodes[id] = plan.nodes[index]
        members[id], excluded[id], folders[id] = record.members, record.excluded, record.folders
    end
    -- Validate the combined hierarchy, including the destination parent, existing data and the
    -- resolved members of every folder rule, before publishing even the first imported node.
    local resolved = resolvedCounts()
    for index, count in ipairs(importedFolderCounts(package, {})) do resolved[plan.ids[index]] = count end
    local admitted, admissionError = validateBudget(nodes, members, excluded, folders, resolved)
    if not admitted then return nil, admissionError end
    local keywords = {}
    for id, value in pairs(type(raw.keywords) == "table" and raw.keywords or EMPTY) do keywords[id] = value end
    for index, record in ipairs(package.records) do
        if record.keywords then keywords[plan.ids[index]] = storedKeywords(record.keywords) end
    end
    local previous = { nodes = raw.nodes, members = raw.members, excluded = raw.excluded, folders = raw.folders,
        keywords = raw.keywords }
    raw.nodes, raw.members, raw.excluded, raw.folders, raw.keywords = nodes, members, excluded, folders, keywords
    raw.nextId = plan.nextID

    local ok, rebuilt = pcall(Collections.Bootstrap, true)
    if not ok or not rebuilt then
        raw.nodes, raw.members, raw.excluded, raw.folders = previous.nodes, previous.members, previous.excluded, previous.folders
        raw.keywords = previous.keywords
        raw.nextId = originalNextID
        pcall(Collections.Bootstrap, true)
        return nil, "could not install the imported collections"
    end

    local details = importDetails(package, plan)
    if package.folderRows > 0 or package.keywordRows > 0 then Collections.RebuildFolderMembership(details) end
    event("structure", plan.roots[1], nil, details)
    return plan.roots, details
end

-- A checked package joins the top level without a whole-store Bootstrap: the store is already
-- repaired and every new row is valid, so this writes what Bootstrap would rebuild from them at a
-- cost that follows the import rather than the store. `base` holds each record's copy of its
-- members. The limits are Import's, from the running totals. Nothing is written until they pass.
local function publishChecked(check, base)
    local package = check.package
    if not package then return nil, "the collection has not been checked" end
    local plan, planError = planImport(package)
    if not plan then return nil, planError end
    local raw, stored, budget = state.db, state.storedRows, package.budget
    local count = #package.records
    for _ in pairs(state.nodes) do count = count + 1 end
    if count > MAX_STORED_NODES then return nil, "too many stored collections" end
    local files, rules, work = stored.files + budget.files, stored.folders + budget.folders, stored.work + budget.work
    if files > MAX_IMPORT_FILE_ROWS then return nil, "too many stored FileIDs" end
    if rules > MAX_IMPORT_FOLDER_ROWS then return nil, "too many stored folder rules" end
    if work > MAX_EXPANDED_WORK then return nil, "collection hierarchy exceeds expanded work limit" end
    local total = work + state.folders.work
    if package.folderRows > 0 then
        for index, members in ipairs(importedFolderCounts(package, {})) do
            total = total + members * package.records[index].depth
        end
    end
    if total > MAX_EXPANDED_WORK then return nil, folderLimitMessage(total) end

    -- From here the package's tables belong to the store, so it can never import again, even if a
    -- later step raises. A refusal above leaves it ready for a retry.
    check.package = nil
    raw.nextId = plan.nextID
    local reverse, collected, children = state.reverse, state.allCollected, state.children
    for index, record in ipairs(package.records) do
        local node, id = plan.nodes[index], plan.ids[index]
        raw.nodes[id], raw.members[id], raw.excluded[id], raw.folders[id] = node, record.members, record.excluded, record.folders
        state.direct[id], state.exclusions[id], state.folderRules[id] = record.members, record.excluded, record.folders
        if record.keywords then
            if type(raw.keywords) ~= "table" then raw.keywords = {} end
            raw.keywords[id], state.keywordRules[id] = storedKeywords(record.keywords), record.keywords
        end
        state.base[id], state.hasHidden[id] = base[index], false
        local key = node.parent or ROOT
        local siblings = children[key]
        if not siblings then siblings = {}; children[key] = siblings end
        siblings[#siblings + 1] = id
        -- Reverse entries are replaced and never edited, so files new to the store share one.
        local owner = { [id] = true }
        for fid in pairs(record.members) do
            local owners = reverse[fid]
            if owners then
                owners = copySet(owners); owners[id] = true
                reverse[fid] = owners
            else
                reverse[fid] = owner
            end
            collected[fid] = true
        end
    end
    local roots = {}
    for i, id in ipairs(children[ROOT]) do roots[i] = id end
    state.roots = roots
    rankNodes()
    state.storedRows = { files = files, folders = rules, work = work }
    state.revision = state.revision + 1

    local details = importDetails(package, plan)
    if package.folderRows > 0 or package.keywordRows > 0 then Collections.RebuildFolderMembership(details) end
    event("structure", plan.roots[1], nil, details)
    return plan.roots, details
end

-- Runs task(tick) across frames on the catalogue's shared budget, always starting on a later call.
-- tick(done, total) records progress and offers a yield; onProgress hears the latest pair once per
-- slice, never once per entry. onDone gets the task's two results, or nil and faultMessage if it
-- raised. job.Cancel() stops it between slices, and onDone then never runs.
local function runSliced(task, onProgress, onDone, faultMessage)
    local Work = EditMode.Cat and EditMode.Cat.Work
    local job, live, done, total, offer = {}, true, nil, nil, nil
    function job.Cancel() live = false end
    local function finish(result)
        if not live then return end
        live = false
        onDone(result[1], result[2])
    end
    local function guarded(fn)
        local ok, err = pcall(fn)
        if ok then return end
        finish({ nil, faultMessage })
        if type(geterrorhandler) == "function" then geterrorhandler()(err) end
    end
    local function later(fn)
        if Work then Work.Schedule(fn) else C_Timer.After(0, fn) end
    end
    local function tick(d, t)
        if d then done, total = d, t end
        if offer then offer() end
    end
    local function schedule(step)
        if onProgress and done then onProgress(done, total) end
        later(function() guarded(step) end)
    end
    later(function()
        if not live then return end
        guarded(function()
            if not Work then return finish({ task(tick) }) end
            Work.Run(function(yield)
                offer = yield
                return { task(tick) }
            end, schedule, function() return live end, finish)
        end)
    end)
    return job
end

-- Eyes stay account-local. EEMC1 accepts the original four-field N row and an
-- optional fifth color field; importing never changes existing collections.
Collections.COLORS = { "gold", "red", "orange", "green", "teal", "blue", "purple", "pink", "gray" }
function Collections.IsPatch(id)
    ensureReady()
    if state.error then return false end
    id = canonicalID(id)
    if not id then return false end
    local patchNodes = state.db.patchCollectionNodes
    for _, managedID in pairs(type(patchNodes) == "table" and patchNodes or EMPTY) do
        if canonicalID(managedID) == id then return true end
    end
    return false
end

function Collections.GetColor(id)
    ensureReady()
    local node = state.nodes[canonicalID(id)]
    local color = node and node.color
    for _, allowed in ipairs(Collections.COLORS) do if color == allowed then return color end end
    return "gold"
end

function Collections.SetColor(id, color)
    ensureReady()
    if state.error then return false, state.error end
    id = canonicalID(id)
    if not (id and state.nodes[id]) then return false, "invalid collection" end
    local valid = false
    for _, allowed in ipairs(Collections.COLORS) do if color == allowed then valid = true; break end end
    if not valid then return false, "invalid color" end
    if Collections.GetColor(id) == color then return false, "unchanged" end
    state.db.nodes[id].color = color
    event("color", id, nil, { color = color, membershipUnchanged = true, revision = state.revision })
    return true
end

-- Drop zones are relative to a target row. Validate every edge before mutating so a
-- rejected cycle, duplicate sibling, or stale row cannot partially move the source.
-- With rename, a name already taken at the destination becomes the next free "Name (2)", and
-- the second result is that new name.
function Collections.Move(id, targetID, zone, rename)
    ensureReady()
    if state.error then return false, state.error end
    id, targetID = canonicalID(id), canonicalID(targetID)
    local node, target = id and state.nodes[id], targetID and state.nodes[targetID]
    if not node then return false, "invalid collection" end
    if targetID and not target then return false, "invalid target" end
    if Collections.IsPatch(id) or Collections.IsPatch(targetID) then return false, "patch collection" end
    if targetID == id then return false, "cycle" end
    if zone ~= "before" and zone ~= "after" and zone ~= "inside" and zone ~= "top" then
        return false, "invalid drop zone"
    end
    local parent = zone == "inside" and targetID or (zone ~= "top" and target and target.parent or nil)
    if parent == id or (parent and isDescendant(parent, id)) then return false, "cycle" end
    local oldName, name = node.name, node.name
    if nameInSibling(state.nodes, id, parent, name) then
        name = rename and freeSiblingName(state.nodes, id, parent, name)
        if not name then return false, "duplicate sibling name" end
    end
    local admitted, admissionError = validateReparent(id, parent)
    if not admitted then return false, admissionError end
    local ordered = {}
    for _, sibling in ipairs(state.children[parent or ROOT] or EMPTY) do
        if sibling ~= id then ordered[#ordered + 1] = sibling end
    end
    local at = #ordered + 1
    if zone == "top" then at = 1
    elseif zone == "before" or zone == "after" then
        for i = 1, #ordered do
            if ordered[i] == targetID then at = i + (zone == "after" and 1 or 0); break end
        end
    end
    table.insert(ordered, at, id)
    state.db.nodes[id].parent = parent
    if name ~= oldName then state.db.nodes[id].name = name end
    for i = 1, #ordered do state.db.nodes[ordered[i]].order = i end
    Collections.Bootstrap(true)
    event("structure", id, nil, { action = "move", parent = parent, target = targetID, zone = zone,
        oldName = name ~= oldName and oldName or nil, name = name ~= oldName and name or nil })
    if name ~= oldName then return true, name end
    return true
end

-- The preview of a decoded package. Missing IDs are checked through the indexed Data lookup, never
-- by walking the catalogue.
local function previewPackage(package, tick)
    local D = EditMode.Cat.Data
    local preview = { nodes = #package.records, members = 0, missing = 0,
        folders = package.folderRows, exclusions = 0, rows = {}, availabilityPending = not (D and D.IsReady and D.IsReady()) }
    local seen, visited = {}, 0
    for i, record in ipairs(package.records) do
        local depth = 0
        local parent = record.parent
        while parent and parent > 0 do depth = depth + 1; parent = package.records[parent].parent end
        for fid in pairs(record.members) do
            if not seen[fid] then
                seen[fid] = true
                preview.members = preview.members + 1
                if not preview.availabilityPending and D.GetIndexByFileID and not D.GetIndexByFileID(fid) then
                    preview.missing = preview.missing + 1
                end
            end
            visited = visited + 1
            if tick and visited % 256 == 0 then tick() end
        end
        preview.exclusions = preview.exclusions + record.excludedCount
        preview.rows[i] = { name = record.name, parent = record.parent, depth = depth, count = record.memberCount, color = record.color }
    end

    -- Folder rules with their member counts, admitted with the existing store as Import does at
    -- the top level. A count is nil until the catalogue can count that folder.
    preview.folderRules, preview.folderMembers = {}, 0
    preview.keywordRules = package.keywordRows or 0
    if package.folderRows == 0 then return preview end
    ensureReady()
    local counted, work = {}, 0
    local counts = importedFolderCounts(package, counted)
    for i, record in ipairs(package.records) do
        for _, path in ipairs(prunedFolderPaths(record.folders)) do
            local rule = { collection = record.name, path = path, count = counted[path] or nil }
            preview.folderRules[#preview.folderRules + 1] = rule
            preview.folderCountsPending = preview.folderCountsPending or rule.count == nil
        end
        preview.folderMembers = preview.folderMembers + counts[i]
        work = work + counts[i] * (preview.rows[i].depth + 1)
    end
    if work > 0 and not state.error then
        local total = (state.storedRows and state.storedRows.work or 0) + state.folders.work + package.work + work
        if total > MAX_EXPANDED_WORK then preview.limitError = folderLimitMessage(total) end
    end
    return preview
end

-- This is a pure decode and preview. No IDs, nodes, membership or preferences are written.
function Collections.PreviewImport(text)
    local package, err = decodePackage(text)
    if not package then return nil, err end
    return previewPackage(package)
end

-- PreviewImport across frames, for strings a player waits on. onProgress(done, total) counts the
-- string's characters. A finished job keeps what it decoded for ImportChecked, so importing a
-- previewed string does not decode it again; dropping the job frees it.
function Collections.CheckImport(text, onProgress, onDone)
    local size, check = #tostring(text or ""), nil
    check = runSliced(function(tick)
        local function share(value) tick(math.floor(size * value), size) end
        local package, err = decodePackage(text, share)
        if not package then return nil, err end
        local preview = previewPackage(package, function() tick() end)
        check.package = package
        return preview
    end, onProgress, onDone, "something went wrong while reading it")
    return check
end

-- Imports a finished CheckImport at the top level. The members are copied across frames, off to
-- the side, then the store is read and written in one step, so a change made meanwhile cannot be
-- lost and cancelling before that step leaves nothing behind. onProgress(done, total) counts objects.
function Collections.ImportChecked(check, onProgress, onDone)
    local package = check and check.package
    return runSliced(function(tick)
        if not package then return nil, "the collection has not been checked" end
        local total, done, base = 0, 0, {}
        for _, record in ipairs(package.records) do total = total + record.memberCount end
        for index, record in ipairs(package.records) do
            local copy = {}
            for fid in pairs(record.members) do
                copy[fid], done = true, done + 1
                if done % 256 == 0 then tick(done, total) end
            end
            base[index] = copy
        end
        ensureReady()
        if state.error then return nil, state.error end
        return publishChecked(check, base)
    end, onProgress, onDone, "Something went wrong during the import. Check your collections before trying again.")
end

function Collections.SampleImport()
    local body = "EEMCOLL\t1\nN\t1\t0\tExample collection\nN\t2\t1\tExample sub-collection"
    return INTERCHANGE_PREFIX .. base64Encode(body .. "\nC\t" .. tostring(adler32(body)))
end

-- The name a collection would get under parent (nil for the top level): the name when it is
-- free there, else the next free "Name (2)". id is the collection being renamed, if any. The
-- second result is true when the name had to change.
function Collections.FreeName(name, parent, id)
    ensureReady()
    if state.error then return nil, state.error end
    name = cleanName(name)
    if not name then return nil, "blank name" end
    if parent == false or parent == "" then parent = nil end
    parent = parent and canonicalID(parent) or nil
    id = id and canonicalID(id) or nil
    local free = freeSiblingName(state.nodes, id, parent, name)
    if not free then return nil, "duplicate sibling name" end
    return free, free ~= name
end

function Collections.Create(name, parent, order)
    if type(name) == "table" then
        local options = name
        name, parent, order = options.name, options.parent, options.order
    end
    ensureReady()
    if state.error then return nil, state.error end
    name = cleanName(name)
    if not name then return nil, "blank name" end
    if parent == false or parent == "" then parent = nil end
    parent = parent and canonicalID(parent) or nil
    if parent and not state.nodes[parent] then return nil, "invalid parent" end
    if parent and Collections.IsPatch(parent) then return nil, "patch collection" end
    local duplicate = nameInSibling(state.nodes, nil, parent, name)
    if duplicate then return nil, "duplicate sibling name" end
    local raw = state.db
    local count = 0
    for _ in pairs(state.nodes) do count = count + 1 end
    if count >= MAX_STORED_NODES then return nil, "too many stored collections" end
    if parent and #Collections.GetPath(parent) >= MAX_DEPTH then
        return nil, "collection hierarchy exceeds 32 levels"
    end
    local id, nextID, allocationError = allocateID(raw.nextId, state.nodes)
    if not id then return nil, allocationError end
    raw.nextId = nextID
    local maxOrder = 0
    local siblings = state.children[parent or ROOT] or EMPTY
    for i = 1, #siblings do
        local sibling = state.nodes[siblings[i]]
        local value = sibling and orderNumber(sibling.order)
        if value and value > maxOrder then maxOrder = value end
    end
    local numericOrder = orderNumber(order) or (maxOrder + 1)
    raw.nodes[id] = { id = id, name = name, parent = parent, order = numericOrder }
    raw.members[id] = {}
    raw.excluded[id] = {}
    raw.folders[id] = {}
    state.direct[id], state.exclusions[id], state.folderRules[id] =
        raw.members[id], raw.excluded[id], raw.folders[id]
    state.base[id] = {}
    state.hasHidden[id] = false
    local list = state.children[parent or ROOT] or {}
    state.children[parent or ROOT] = list
    list[#list + 1] = id
    table.sort(list, function(a, b)
        local left, right = state.nodes[a], state.nodes[b]
        if left.order ~= right.order then return left.order < right.order end
        local ln, rn = lowerName(left.name), lowerName(right.name)
        if ln ~= rn then return ln < rn end
        return idSuffix(a) < idSuffix(b)
    end)
    for i = 1, #list do state.nodes[list[i]].order = i end
    if not parent then state.roots = list end
    rankNodes()
    local beforeRevision = state.revision
    state.revision = state.revision + 1
    event("structure", id, nil, { action = "create", node = copyNode(state.nodes[id]),
        beforeRevision = beforeRevision, revision = state.revision, membershipUnchanged = true })
    return id
end

function Collections.Rename(id, name)
    ensureReady()
    if state.error then return false, state.error end
    if Collections.IsPatch(id) then return false, "patch collection" end
    id = canonicalID(id)
    name = cleanName(name)
    if not (id and state.nodes[id]) then return false, "invalid collection" end
    if not name then return false, "blank name" end
    local node = state.nodes[id]
    local oldName = node.name
    if lowerName(node.name) == lowerName(name) and node.name == name then return false, "unchanged" end
    if nameInSibling(state.nodes, id, node.parent, name) then return false, "duplicate sibling name" end
    state.db.nodes[id].name = name
    local beforeRevision = state.revision
    state.revision = state.revision + 1
    event("rename", id, nil, { oldName = oldName, name = name,
        beforeRevision = beforeRevision, revision = state.revision, membershipUnchanged = true })
    return true
end

function Collections.Delete(id)
    ensureReady()
    if state.error then return false, state.error end
    if Collections.IsPatch(id) then return false, "patch collection" end
    id = canonicalID(id)
    local node = id and state.nodes[id]
    if not node then return false, "invalid collection" end
    local parent, promoted, removed = node.parent, {}, {}
    local childrenOf = state.children[id] or EMPTY
    -- Replace the deleted node in its sibling order with its children.  Simply retaining the
    -- children's old 1..N order would collide with the parent's existing order values and make
    -- Bootstrap re-sort unrelated siblings by name.
    local replacement = {}
    local siblings = state.children[parent or ROOT] or EMPTY
    for i = 1, #siblings do
        local siblingID = siblings[i]
        if siblingID == id then
            for j = 1, #childrenOf do
                local childID = childrenOf[j]
                state.db.nodes[childID].parent = parent
                replacement[#replacement + 1] = childID
                promoted[#promoted + 1] = childID
            end
        else
            replacement[#replacement + 1] = siblingID
        end
    end
    for i = 1, #replacement do
        local sibling = state.db.nodes[replacement[i]]
        if sibling then sibling.order = i end
    end
    for fid in pairs(state.direct[id] or EMPTY) do removed[#removed + 1] = fid end
    table.sort(removed)
    state.db.nodes[id] = nil
    state.db.members[id] = nil
    state.db.excluded[id] = nil
    state.db.folders[id] = nil
    if type(state.db.keywords) == "table" then state.db.keywords[id] = nil end
    discardCollectionUndo(id)
    local hidden = hiddenTable(catalogue(false), false)
    if hidden then hidden[id] = nil end
    local cat = catalogue(false)
    if cat and canonicalID(cat.lastItemCollection) == id then cat.lastItemCollection = nil end
    Collections.Bootstrap(true)
    event("structure", id, nil, {
        action = "delete", parent = parent, promoted = promoted, removedFileids = removed,
    })
    return true
end

function Collections.Reparent(id, parent)
    ensureReady()
    if state.error then return false, state.error end
    id = canonicalID(id)
    if not (id and state.nodes[id]) then return false, "invalid collection" end
    if parent == false or parent == "" then parent = nil end
    parent = parent and canonicalID(parent) or nil
    if parent and not state.nodes[parent] then return false, "invalid parent" end
    if Collections.IsPatch(id) or Collections.IsPatch(parent) then return false, "patch collection" end
    local node = state.nodes[id]
    if node.parent == parent then return false, "unchanged" end
    if parent == id or (parent and isDescendant(parent, id)) then return false, "cycle" end
    if nameInSibling(state.nodes, id, parent, node.name) then return false, "duplicate sibling name" end
    local admitted, admissionError = validateReparent(id, parent)
    if not admitted then return false, admissionError end
    local maxOrder = 0
    local siblings = state.children[parent or ROOT] or EMPTY
    for i = 1, #siblings do
        local sibling = state.nodes[siblings[i]]
        local value = sibling and orderNumber(sibling.order)
        if sibling and sibling.id ~= id and value and value > maxOrder then
            maxOrder = value
        end
    end
    state.db.nodes[id].parent = parent
    state.db.nodes[id].order = maxOrder + 1
    Collections.Bootstrap(true)
    event("structure", id, nil, { action = "reparent", parent = parent })
    return true
end

function Collections.SetHidden(id, on)
    ensureReady()
    if state.error then return false, state.error end
    id = canonicalID(id)
    if not (id and state.nodes[id]) then return false, "invalid collection" end
    local want = on and true or false
    local before = state.hidden[id] and true or false
    if before == want then return false, "unchanged" end
    local hidden = hiddenTable(catalogue(true), true)
    if want then hidden[id] = true else hidden[id] = nil end
    Collections.Bootstrap(true)
    event("visibility", id, nil, { hidden = want })
    return true
end

-- The snapshot's objects the native query says the Catalogue cannot offer, once per reconcile in the
-- query's largest batch. Without an answer nothing counts as unavailable, so a row stays and shows 0.
local function unavailableObjects(objects)
    local query, out = C_Epsilon and C_Epsilon.PatchCatalogue_GetFileAvailability, {}
    if type(query) ~= "function" then return out end
    for from = 1, #objects, AVAILABILITY_BATCH do
        local ids = {}
        for i = from, math.min(from + AVAILABILITY_BATCH - 1, #objects) do ids[#ids + 1] = objects[i].fileDataID end
        local ok, available = pcall(query, ids, #ids)
        if not ok or type(available) ~= "table" then return {} end
        for i = 1, #ids do
            if available[i] == false then out[ids[i]] = true end
        end
    end
    return out
end

-- Only the user node identity is persisted. Membership is rebuilt from the active native
-- snapshot on login, so removing a patch never leaves its rows in the user's direct set.
function Collections.ReconcilePatchCollections()
    ensureReady()
    if state.error then return false, state.error end
    local raw = state.db
    if type(raw) ~= "table" then return false, "collections database unavailable" end
    if not boundedKeys(raw.patchCollectionNodes, MAX_STORED_NODES) then
        return false, "collection preferences exceed row limits"
    end
    local nodes, projectedNodes, nodeCount = {}, {}, 0
    for source, id in pairs(type(raw.patchCollectionNodes) == "table" and raw.patchCollectionNodes or EMPTY) do
        nodes[source] = id
    end
    for id, node in pairs(raw.nodes) do projectedNodes[id] = node; nodeCount = nodeCount + 1 end
    -- ID assignment is provisional until the entire patch node set is admitted.
    local projected = { nodes = projectedNodes, nextId = raw.nextId }
    local changed = false
    local P = EditMode.Cat and EditMode.Cat.PatchData
    local snapshot = P and P.GetSnapshot() or { revision = "absent", collections = {}, objects = {} }
    local managed, bySource = {}, {}
    -- The patch-given name of each collection, so a later patch name replaces it unless
    -- the user renamed the collection themselves.
    local givenNames = {}
    if raw.patchCollectionNames ~= nil and not boundedKeys(raw.patchCollectionNames, MAX_STORED_NODES) then
        return false, "collection preferences exceed row limits"
    end
    for source, name in pairs(type(raw.patchCollectionNames) == "table" and raw.patchCollectionNames or EMPTY) do
        if type(source) == "string" and type(name) == "string" then givenNames[source] = name end
    end
    -- A collection folded into a category has no node any more. Its members were never saved;
    -- hidden flags and remembered focus heal once Bootstrap and the panels no longer find it.
    for source, id in pairs(nodes) do
        if P and P.IsFoldedCollection and P.IsFoldedCollection(source) then
            local canonical = canonicalID(id)
            if canonical and projectedNodes[canonical] then
                projectedNodes[canonical] = nil
                nodeCount = nodeCount - 1
            end
            nodes[source], givenNames[source] = nil, nil
            changed = true
        end
    end
    for index, source in ipairs(snapshot.collections) do
        if index > MAX_STORED_NODES then return false, "too many patch collections" end
        local id = canonicalID(nodes[source.id])
        if not (id and projectedNodes[id]) then
            nodeCount = nodeCount + 1
            if nodeCount > MAX_STORED_NODES then return false, "too many stored collections" end
            local nextID, allocationError
            id, nextID, allocationError = allocateID(projected.nextId, projectedNodes)
            if not id then return false, allocationError end
            projected.nextId = nextID
            projectedNodes[id] = { id = id, name = cleanName(source.displayName) or source.id,
                parent = nil, order = nodeCount }
            nodes[source.id] = id
            changed = true
        end
        local given = cleanName(source.displayName)
        local node = projectedNodes[id]
        if given and node.name ~= given then
            local previous = givenNames[source.id]
            if previous and lowerName(node.name) == lowerName(previous) then
                local renamed = {}
                for key, value in pairs(node) do renamed[key] = value end
                renamed.name = given
                projectedNodes[id] = renamed
                changed = true
            end
        end
        if given and givenNames[source.id] ~= given then
            givenNames[source.id] = given
            changed = true
        end
        bySource[source.id] = id
        managed[id] = managed[id] or {}
    end
    -- A patch collection none of whose objects can be offered is dormant too: an earlier patch can
    -- hold another expansion's objects, hidden until that expansion's patch returns with the row.
    local unavailable, active = unavailableObjects(snapshot.objects), {}
    for _, object in ipairs(snapshot.objects) do
        if not unavailable[object.fileDataID] then
            for _, sourceID in ipairs(object.collectionIds) do
                local id = bySource[sourceID]
                if id then active[id] = true end
            end
        end
    end
    state.activePatchNodes = active
    if not boundedKeys(nodes, MAX_STORED_NODES) then return false, "too many patch collections" end
    local admitted, admissionError = validateBudget(projectedNodes, state.direct, state.exclusions, state.folderRules)
    if not admitted then return false, admissionError end
    for _, object in ipairs(snapshot.objects) do
        for _, sourceID in ipairs(object.collectionIds) do
            local id = bySource[sourceID]
            if id then managed[id][object.fileDataID] = true end
        end
    end
    local patchIDs = {}
    for _, previousID in pairs(nodes) do
        local id = canonicalID(previousID)
        if id and projectedNodes[id] then
            patchIDs[id] = true
            if raw.members[id] ~= nil or raw.excluded[id] ~= nil or raw.folders[id] ~= nil then changed = true end
        end
    end
    for id, node in pairs(projectedNodes) do
        if node.parent and (patchIDs[id] or patchIDs[node.parent]) then changed = true end
    end
    for id, members in pairs(managed) do
        if not setsEqual(members, state.managed[id]) then changed = true end
    end
    for id, members in pairs(state.managed) do
        if not setsEqual(members, managed[id]) then changed = true end
    end
    if not changed then
        event("structure", nil, nil, { action = "patches", revision = snapshot.revision, membershipUnchanged = true })
        return false, "unchanged"
    end
    raw.nodes, raw.nextId, raw.patchCollectionNodes = projectedNodes, projected.nextId, nodes
    raw.patchCollectionNames = next(givenNames) and givenNames or nil
    Collections.Bootstrap(true)
    state.managed = managed
    rebuildIndexes()
    event("structure", nil, nil, { action = "patches", revision = snapshot.revision })
    return true
end

if type(EditMode.RegisterLoginCallback) == "function" then
    EditMode.RegisterLoginCallback(Collections.ReconcilePatchCollections)
end

EditMode.Cat.Collections = Collections
