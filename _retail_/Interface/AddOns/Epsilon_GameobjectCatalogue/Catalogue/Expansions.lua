local ADDON, EditMode = ...
-- Expansion filter: which expansion each catalogue model comes from, and the files the current
-- filter hides from every listing.
--
-- Everything the Catalogue files under its Epsilon folder is Epsilon's, building and water tiles
-- and renamed Blizzard copies included; only an emptywmo_ copy of a known expansion model takes
-- that model's expansion. Any other model's expansion comes from, in order: a water tile's
-- liquid, its patch's own data (patch objects: their expansion collection, then their path), the
-- listfile table's letter for a Blizzard model (copied from ExpansionIndex), the generated
-- ExpansionIndex runs (every model Epsilon names, dated offline from the old game clients, the
-- community listfile and Epsilon's names), and then the same name and ID rules the generator uses
-- for models it never saw. What nothing dates is Epsilon's. Keep the rules, GROUPS and their code
-- letters in step with tools/gen_expansion_index.py.
--
-- Hidden models reach the native query as hidden files (scope 2). Their FileDataIDs are
-- gathered once per data generation into 512-entry chunks, the bridge's transfer size, so a
-- query only hands over chunk references. The chunks are gathered in the background after
-- every data build, so they are usually ready before the filter menu opens. Until they exist,
-- an active filter shows an empty page with this sorting's progress (Searcher, Wiring), and the
-- menu says so instead of showing counts. The finished sort is saved with the Catalogue's
-- settings at logout and read back on the next load, normally a /reload, while everything it
-- was sorted from is unchanged (Saved index, below), so it is sorted again only after a change.

local Expansions = {}
local floor = math.floor

local GROUPS = {
    { id = "classic",  name = "Classic" },
    { id = "tbc",      name = "The Burning Crusade" },
    { id = "wrath",    name = "Wrath of the Lich King" },
    { id = "cata",     name = "Cataclysm" },
    { id = "mop",      name = "Mists of Pandaria" },
    { id = "wod",      name = "Warlords of Draenor" },
    { id = "legion",   name = "Legion" },
    { id = "bfa",      name = "Battle for Azeroth" },
    { id = "sl",       name = "Shadowlands" },
    { id = "df",       name = "Dragonflight" },
    { id = "epsilon",  name = "Epsilon", help = "Models made by or for Epsilon, and models that can't be dated." },
}
-- Table code letters: a to j are the expansions in order, n is Epsilon. The other letters are
-- retired; a table run with one is left to the name and ID rules.
local BY_ID, BY_CODE, EXPANSIONS = {}, {}, {}
for index, group in ipairs(GROUPS) do
    BY_ID[group.id] = group
    if group.id ~= "epsilon" then
        EXPANSIONS[index] = group.id
        BY_CODE[string.byte("a") + index - 1] = group.id
    end
end
BY_CODE[string.byte("n")] = "epsilon"
local UNKNOWN_CODE = string.byte("?")
local CHUNK = 512

local FIRST_DATED_ID, CUSTOM_ID = 250000, 9000000
local ID_STARTS = { { 250000, "cata" }, { 520000, "mop" }, { 840000, "wod" }, { 1100000, "legion" },
    { 1720000, "bfa" }, { 3020000, "sl" }, { 4360000, "df" } }
local WMO_REGIONS = { outland = "tbc", northrend = "wrath", pandaria = "mop", draenor = "wod",
    brokenisles = "legion", kultiras = "bfa", zandalar = "bfa", shadowlands = "sl", dragonisles = "df",
    azeroth = "classic", kalimdor = "classic", lordaeron = "classic", khazmodan = "classic" }
local OLD_WORLD = { azeroth = true, kalimdor = true, lordaeron = true, khazmodan = true, generic = true }
local TAGS = { { "^%[bfa", "bfa" }, { "^%[sl ", "sl" }, { "^%[legion", "legion" }, { "^%[df", "df" } }

-- Water tiles are only liquid, so they take the expansion their LiquidType comes from.
-- BEGIN GENERATED liquid expansions (tools/gen_liquid_expansions.py; do not hand-edit)
local LIQUID_GROUPS = {
    classic = "1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,17,19,20,21",
    tbc = "41,61",
    wrath = "81,100,121,141,181",
    cata = "101,221,301,302,303,321,324,350,397,404,406,407,411,412,671,689,739",
    mop = "733,750,751,752,760,761,763,764,765,787,805,806,807,808,809,812,814",
    wod = "834,837,839,844,848,849,850,851,852,853,855,856,859,860,869,870,873,874,875,876,877,878,879,936,1172",
    legion = "864,865,866,868,872,880,881,884,885,886,887,888,890,891,894,896,915,920,923,924,926,927,928,929,931",
    bfa = "892,897,898,899,909,940,941,943,945,946,947,949,951,952,1055,1065,1100,1132,1135,1142,1145,1157",
    sl = "1133,1136,1138,1140,1141,1143,1146,1147,1148,1149,1155,1156,1158,1159,1160,1161,1162,1163,1164,1165,1170,1174,1177,1178,1188,1190",
    df = "1191,1192,1193,1194,1195,1196,1197,1198,1199,1200,1203,1204,1205,1206,1207,1210",
}
-- END GENERATED liquid expansions
local LIQUIDS = {}
for group, ids in pairs(LIQUID_GROUPS) do
    for id in ids:gmatch("%d+") do LIQUIDS[tonumber(id)] = group end
end
local TILE_KINDS = { "watertile_", "laketile_", "oceantile_" }

-- Rules ------------------------------------------------------------------------------------
local function unwrap(base)
    for _, prefix in ipairs({ "buildingtile_", "buildingplane_", "emptywmo_" }) do
        if base:sub(1, #prefix) == prefix then return base:sub(#prefix + 1) end
    end
    return base
end

local function prefixExpansion(base)
    local number = unwrap(base):match("^(%d%d?)%l%l%l?%l?_")
    number = tonumber(number)
    -- Blizzard prefixes count from 1 (6 = Warlords of Draenor); EXPANSIONS[1] is Classic.
    return number and number >= 6 and EXPANSIONS[number] or nil
end

local function pathExpansion(path, fid)
    local folder = tonumber(("/" .. path .. "/"):match("/expansion(%d%d)/"))
    if folder and folder >= 1 and folder < #EXPANSIONS then return EXPANSIONS[folder + 1] end
    local found = prefixExpansion(path:match("([^/]*)$") or path)
    if found then return found end
    local region = path:match("^world/wmo/([^/]+)/")
    found = region and WMO_REGIONS[region]
    if found and (found ~= "classic" or fid < FIRST_DATED_ID) then return found end
    if fid < FIRST_DATED_ID and OLD_WORLD[path:match("^world/([^/]+)/") or ""] then return "classic" end
    return nil
end

local function idExpansion(fid)
    if fid >= CUSTOM_ID then return nil end
    local found
    for _, start in ipairs(ID_STARTS) do
        if fid >= start[1] then found = start[2] end
    end
    return found
end

-- The generator also follows the Blizzard file Epsilon's generated tile names come from (their
-- source FileDataID, or the one listfile file they repeat); the models it saw are in the table,
-- so in game a name only decides models added since. What nothing dates is Epsilon's.
local function nameExpansion(fid, name)
    name = type(name) == "string" and name:lower() or ""
    for _, tag in ipairs(TAGS) do
        if name:find(tag[1]) then return tag[2] end
    end
    local bare = name
    repeat
        local stripped = bare:gsub("^%[[^%]]*%]%s*", "", 1)
        local changed = stripped ~= bare
        bare = stripped
    until not changed
    if bare:find("/", 1, true) then
        local found = pathExpansion(bare, fid)
        if found then return found end
    end
    if bare:sub(1, 4) == "eps_" then return "epsilon" end
    local found = prefixExpansion(bare:match("([^/]*)$") or bare)
    if found then return found end
    return idExpansion(fid) or "epsilon"
end

-- watertile_/laketile_/oceantile_<LiquidType ID>_..., Epsilon's or a patch's: its liquid's
-- expansion, else Epsilon. Checked first, so tiles from patches and Epsilon's table agree.
local function tileExpansion(name)
    if type(name) ~= "string" then return nil end
    -- Every tile name holds "tile_" in some case. Most names do not, so they skip the lowering.
    if not name:find("[Tt][Ii][Ll][Ee]_") then return nil end
    local bare = name:lower()
    repeat
        local stripped = bare:gsub("^%[[^%]]*%]%s*", "", 1)
        local changed = stripped ~= bare
        bare = stripped
    until not changed
    local base = bare:match("([^/]*)$") or bare
    for _, kind in ipairs(TILE_KINDS) do
        local liquid = base:match("^" .. kind .. "(%d+)_")
        if liquid then return LIQUIDS[tonumber(liquid)] or "epsilon" end
    end
    return nil
end

local function tableExpansion(fid)
    local index = EditMode.Cat.ExpansionIndex
    local starts, codes = index and index.starts, index and index.codes
    if type(starts) ~= "table" or type(codes) ~= "string" or #starts == 0 or fid < starts[1] then return nil end
    local low, high = 1, #starts
    while low < high do
        local middle = floor((low + high + 1) / 2)
        if starts[middle] <= fid then low = middle else high = middle - 1 end
    end
    local code = codes:byte(low)
    if not code or code == UNKNOWN_CODE then return nil end
    return BY_CODE[code]
end

-- Patch objects: a water tile's liquid, their expansion collection, their asset path, else the
-- retail model they replace (its table run, else its release-order ID), else a Blizzard prefix in
-- their internal name. Patches reuse spare FileDataIDs, so the patch's own ID never dates a path;
-- the source's ID does. What none of these date is Epsilon's own or third-party content (such as
-- Sims 4): Epsilon. The native snapshot is frozen for the client's lifetime, so it is read once.
-- It is read raw, because PatchData drops the tag from objects it folds into a category: those
-- stay out of the expansion collections, but the tag still dates them here.
local COLLECTION_EXPANSION = { ["epsilon.collection.10dg.gameobjects"] = "df" }
local function collectionExpansion(row)
    for _, id in ipairs(type(row.collectionIds) == "table" and row.collectionIds or {}) do
        if COLLECTION_EXPANSION[id] then return COLLECTION_EXPANSION[id] end
    end
    return nil
end

local patchGroups
local function patchGroup(fid)
    if not patchGroups then
        patchGroups = {}
        local bridge = type(C_Epsilon) == "table" and C_Epsilon.PatchCatalogue_GetSnapshot
        local ok, snapshot = false, nil
        if type(bridge) == "function" then ok, snapshot = pcall(bridge) end
        if ok and type(snapshot) == "table" and type(snapshot.objects) == "table" then
            for _, row in ipairs(snapshot.objects) do
                local id = type(row) == "table" and tonumber(row.fileDataID)
                if id and not patchGroups[id] then
                    local asset = type(row.asset) == "string" and row.asset:lower() or nil
                    local source = tonumber(row.sourceFileDataID)
                    local internal = type(row.internalName) == "string" and row.internalName:lower() or nil
                    patchGroups[id] = tileExpansion(row.displayName)
                        or collectionExpansion(row)
                        or (asset and pathExpansion(asset, source or CUSTOM_ID))
                        or (source and (tableExpansion(source) or idExpansion(source)))
                        or (internal and prefixExpansion(internal))
                        or "epsilon"
                end
            end
        end
    end
    return patchGroups[fid]
end

-- A Blizzard model's letter in the listfile table (Listfile.lua): the same letter ExpansionIndex
-- holds for it, copied there by tools/gen_listfile_index.py.
local function listfileExpansion(fid)
    local L = EditMode.Cat.Listfile
    local code = L and L.ExpansionCode(fid)
    if not code or code == UNKNOWN_CODE then return nil end
    return BY_CODE[code]
end

-- Epsilon's folder: FolderPolicy files a model under Epsilon when the listfile
-- table does not list it and its object list name holds no path. Everything there is Epsilon's,
-- except an emptywmo_ copy whose original is known: it takes the original's expansion, so a copy
-- served by an optional patch hides with that patch. Without the listfile table the folder cannot
-- tell Epsilon's models from Blizzard's, so the other rules decide.
local function hasPath(name)
    if type(name) ~= "string" or not name:find("[/\\]") then return false end
    return (name:gsub("%[.-%]", "")):find("[/\\]") ~= nil
end

-- A patch object shows its label, so its folder comes from its object list name, looked up once:
-- the object list and the patch snapshot do not change while the client runs.
local patchFolder = {}
local function patchInEpsilonFolder(fid)
    local known = patchFolder[fid]
    if known ~= nil then return known end
    local Data = EditMode.Cat.Data
    local listed = Data and Data.GetObjectListNameByFileID and Data.GetObjectListNameByFileID(fid)
    if type(listed) ~= "string" then return true end
    known = not hasPath(listed)
    patchFolder[fid] = known
    return known
end

local function inEpsilonFolder(fid, name)
    local L = EditMode.Cat.Listfile
    if not (L and L.Count() > 0) then return false end
    local dir = L.Dir(fid)
    if (dir and dir ~= "") or hasPath(name) then return false end
    if patchGroup(fid) then return patchInEpsilonFolder(fid) end
    return true
end

-- Listed WMOs by lower-case file name without .wmo: their shared expansion, or false when they
-- disagree or one is undated. Built once per listfile table.
local wmoStems, wmoStemsOf
local function listedWmoExpansion(stem)
    local L = EditMode.Cat.Listfile
    local published = EditMode.Cat.ListfileIndex
    if wmoStemsOf ~= published or not wmoStems then
        wmoStems, wmoStemsOf = {}, published
        for _, id in ipairs(L.WmoFileIDs()) do
            local key = L.Name(id):lower():sub(1, -5)
            local group = listfileExpansion(id) or false
            local seen = wmoStems[key]
            if seen == nil then wmoStems[key] = group
            elseif seen ~= group then wmoStems[key] = false end
        end
    end
    return wmoStems[stem] or nil
end

-- emptywmo_<original>.wmo: a patch copy's own data names its original; otherwise the listed WMOs
-- of that name when they agree, else the name's Blizzard prefix (the original of a copy an
-- optional patch serves is not in the listfile table).
local function copyExpansion(fid, name)
    -- Only a name holding "emptywmo_" in some case can be a copy; the rest skip the lowering.
    if type(name) ~= "string" or not name:find("[Ee][Mm][Pp][Tt][Yy][Ww][Mm][Oo]_") then return nil end
    local bare = name:lower()
    repeat
        local stripped = bare:gsub("^%[[^%]]*%]%s*", "", 1)
        local changed = stripped ~= bare
        bare = stripped
    until not changed
    local stem = bare:match("^emptywmo_(.+)%.wmo$")
    if not stem then return nil end
    local patch = patchGroup(fid)
    if patch then return patch end
    local found = listedWmoExpansion(stem) or prefixExpansion(stem)
    return found ~= "epsilon" and found or nil
end

function Expansions.Of(fid, name)
    fid = tonumber(fid)
    if not fid then return "epsilon" end
    if inEpsilonFolder(fid, name) then return copyExpansion(fid, name) or "epsilon" end
    return tileExpansion(name) or patchGroup(fid) or listfileExpansion(fid) or tableExpansion(fid)
        or nameExpansion(fid, name)
end

function Expansions.Groups() return GROUPS end
function Expansions.Get(id) return BY_ID[id] end

-- Filter state -----------------------------------------------------------------------------
local function hiddenState(create)
    local c = EditMode.db and EditMode.db.catalogue
    local f = c and c.filters
    if type(f) ~= "table" then
        if not (create and c) then return nil end
        f = {}; c.filters = f
    end
    if type(f.hiddenExpansions) ~= "table" then
        if not create then return nil end
        f.hiddenExpansions = {}
    end
    return f.hiddenExpansions
end

function Expansions.IsHidden(id)
    local hidden = hiddenState(false)
    return hidden and BY_ID[id] and hidden[id] == true or false
end

-- A group with no models hides nothing, and its menu row is not shown, so it could never be
-- ticked again: once the counts are known it never counts as hidden.
local function empty(id)
    local counts = Expansions.Counts and Expansions.Counts()
    return counts and (counts[id] or 0) == 0 or false
end

function Expansions.IsActive()
    local hidden = hiddenState(false)
    if not hidden then return false end
    for id, value in pairs(hidden) do
        if value == true and BY_ID[id] and not empty(id) then return true end
    end
    return false
end

-- Stable text of the hidden set, for search recall and count keys.
function Expansions.Key()
    local hidden, ids = hiddenState(false), {}
    for _, group in ipairs(GROUPS) do
        if hidden and hidden[group.id] == true and not empty(group.id) then ids[#ids + 1] = group.id end
    end
    return table.concat(ids, ",")
end

local function changed()
    EditMode.Cat.Fire("EXPANSION_FILTER_CHANGED", Expansions.Key())
end

function Expansions.SetHidden(id, hidden)
    if not BY_ID[id] then return false end
    local state = hiddenState(true)
    if not state then return false end
    hidden = hidden and true or nil
    if state[id] == hidden then return false end
    state[id] = hidden
    changed()
    return true
end

-- Show every group (true) or none (false).
function Expansions.SetAll(visible)
    local state = hiddenState(true)
    if not state then return false end
    local any = false
    for _, group in ipairs(GROUPS) do
        -- None hides only groups that have models; an empty group's row cannot be ticked back.
        local value = (not visible and not empty(group.id)) or nil
        if state[group.id] ~= value then state[group.id] = value; any = true end
    end
    if any then changed() end
    return any
end

-- Index: each group's FileDataIDs in transfer-sized chunks, and its catalogue row count -----
local index = { generation = nil, ready = false, building = false, token = 0 }

local function dataGeneration(Data)
    return Data and Data.GetGeneration and Data.GetGeneration()
end

function Expansions.Invalidate()
    index = { generation = nil, ready = false, building = false, token = index.token + 1 }
end

function Expansions.IsIndexReady()
    local Data = EditMode.Cat.Data
    return index.ready and index.generation == dataGeneration(Data) or false
end

function Expansions.Counts()
    return Expansions.IsIndexReady() and index.counts or nil
end

-- Records sorted so far and the total, while the index is being gathered.
function Expansions.IndexProgress()
    return index.done or 0, index.total or 0, index.building and true or false
end

-- Saved index -------------------------------------------------------------------------------
-- The finished index is saved in the Catalogue's SavedVariables (expansionIndex) at logout,
-- which a /reload also passes through, and read back instead of sorting again while its key
-- still matches. The key holds everything a row's expansion and visibility are read from: the
-- packaged hash of this file, the tables and the name code (ExpansionIdentity, written by
-- tools/package_addon.py), the native object index's identity (the object list, the display
-- table, the row count and probe rows), the patch revision, which files are on offer (the
-- availability key), and the two tables' fingerprints. Without a
-- packaged identity nothing is saved or read. Each group is saved as its sorted FileDataIDs,
-- written as the gaps between them in base-64 digits, five bits each, lowest first, with digits
-- from 32 up continuing the number. A /reload reads them back in a few frames.
local SAVED_VERSION = "expansion-index-saved-v1"
local DIGITS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_"
local DIGIT, VALUE = {}, {}
for at = 1, #DIGITS do DIGIT[at - 1] = DIGITS:sub(at, at); VALUE[DIGITS:byte(at)] = at - 1 end

local function savedKey(Data, n)
    local identity = EditMode.ExpansionIdentity
    local code = type(identity) == "table" and identity.contract == "catalogue-expansion-index-v1" and identity.hash
    local source = Data.GetSourceKey and Data.GetSourceKey()
    if type(code) ~= "string" or #code ~= 64 or type(source) ~= "string" or source == "" then return nil end
    local P, L, X = EditMode.Cat.PatchData, EditMode.Cat.Listfile, EditMode.Cat.ExpansionIndex
    return table.concat({ SAVED_VERSION, code, source, tostring(n),
        tostring(Data.GetAvailabilityKey and Data.GetAvailabilityKey()),
        tostring(P and P.GetRevision and P.GetRevision()),
        tostring(L and L.Fingerprint and L.Fingerprint()),
        tostring(type(X) == "table" and X.fingerprint) }, "\n")
end

local function savedIndex(key)
    local db = EditMode.db
    local saved = key and type(db) == "table" and db.expansionIndex
    if type(saved) ~= "table" or saved.key ~= key or type(saved.lists) ~= "table"
        or type(saved.counts) ~= "table" or type(saved.files) ~= "table" then return nil end
    for _, group in ipairs(GROUPS) do
        local id = group.id
        if type(saved.lists[id]) ~= "string" or type(saved.counts[id]) ~= "number"
            or type(saved.files[id]) ~= "number" then return nil end
    end
    return saved
end

local function encode(chunks)
    local ids, seen = {}, {}
    for _, chunk in ipairs(chunks) do
        for at = 1, #chunk do
            local fid = chunk[at]
            if not seen[fid] then seen[fid] = true; ids[#ids + 1] = fid end
        end
    end
    table.sort(ids)
    local out, last = {}, 0
    for at = 1, #ids do
        local gap = ids[at] - last
        last = ids[at]
        repeat
            local low = gap % 32
            gap = (gap - low) / 32
            out[#out + 1] = DIGIT[gap > 0 and low + 32 or low]
        until gap == 0
    end
    return table.concat(out), #ids
end

-- Save the index this session sorted. One read back from the saved copy is already there.
function Expansions.SaveIndex()
    local db = EditMode.db
    if type(db) ~= "table" or not index.ready or index.restored or not index.savedKey then return false end
    local lists, files, counts = {}, {}, {}
    for _, group in ipairs(GROUPS) do
        local id = group.id
        lists[id], files[id] = encode(index.chunks[id])
        counts[id] = index.counts[id]
    end
    db.expansionIndex = { key = index.savedKey, counts = counts, lists = lists, files = files }
    return true
end

-- Whether a saved index matches the current data, so reading it back costs a few frames.
function Expansions.HasSavedIndex()
    local Data = EditMode.Cat.Data
    if not (Data and Data.IsReady and Data.IsReady()) then return false end
    return savedIndex(savedKey(Data, Data.GetCount())) ~= nil
end

-- background: the gather nobody waits for. Any other call (an active filter's search, the open
-- filter menu) moves a background build up to the foreground frame budget.
function Expansions.EnsureIndex(background)
    local Data = EditMode.Cat.Data
    if not (Data and Data.IsReady and Data.IsReady()) then return false end
    local generation = dataGeneration(Data)
    if index.generation == generation and (index.ready or index.building) then
        if not background then index.background = false end
        return index.ready
    end
    Expansions.Invalidate()
    local token = index.token
    local work = index
    work.generation, work.building, work.background = generation, true, background and true or false
    local n = Data.GetCount()
    local Work = EditMode.Cat.Work
    local function schedule(step)
        if Work and Work.Schedule then Work.Schedule(step, work.background) else C_Timer.After(0, step) end
    end
    local function current()
        if token ~= index.token then return false end
        if not Data.IsReady() or dataGeneration(Data) ~= generation then Expansions.Invalidate(); return false end
        return true
    end
    local function publish(chunks, counts, key, restored)
        work.chunks, work.counts, work.building, work.ready = chunks, counts, false, true
        work.savedKey, work.restored, work.done = key, restored, work.total
        -- A saved hidden group that turned out to have no models, or that no longer exists, is
        -- forgotten, so the next session does not wait for the sort because of a filter that
        -- hides nothing.
        local state = hiddenState(false)
        if state then
            for id in pairs(state) do
                if not BY_ID[id] or counts[id] == 0 then state[id] = nil end
            end
        end
        EditMode.Cat.Fire("EXPANSION_INDEX_READY", Expansions.Key())
    end

    local function walk()
        local chunks, counts = {}, {}
        for _, group in ipairs(GROUPS) do chunks[group.id], counts[group.id] = {}, 0 end
        local from = 1
        work.done, work.total = 0, n
        local function append(group, fid)
            local list = chunks[group]
            local chunk = list[#list]
            if not chunk or #chunk >= CHUNK then chunk = {}; list[#list + 1] = chunk end
            chunk[#chunk + 1] = fid
            counts[group] = counts[group] + 1
        end
        local step
        step = function()
            if not current() then return end
            local deadline = Work and Work.Deadline()
            repeat
                local last = math.min(n, from + 31)
                if Data.PrepareReadBatch then Data.PrepareReadBatch(from, last - from + 1, false) end
                for r = from, last do
                    local fid, _, name = Data.Get(r)
                    -- A model the Catalogue hides gives its expansion no count, so no filter row.
                    if fid and (not Data.IsFileAvailable or Data.IsFileAvailable(fid)) then
                        append(Expansions.Of(fid, name), fid)
                    end
                end
                from = last + 1
            until from > n or not Work or Work.Expired(deadline)
            work.done = from - 1
            if from <= n then
                EditMode.Cat.Fire("EXPANSION_INDEX_PROGRESS", work.done, n)
                schedule(step)
                return
            end
            publish(chunks, counts, savedKey(Data, n), false)
        end
        schedule(step)
    end

    -- Read a saved index back, a slice per frame; anything malformed sorts afresh instead.
    local function restore(saved)
        local chunks, counts, total = {}, {}, 0
        for _, group in ipairs(GROUPS) do
            chunks[group.id], counts[group.id] = {}, saved.counts[group.id]
            total = total + saved.files[group.id]
        end
        work.done, work.total = 0, total
        local byte = string.byte
        local groupAt, at, value, scale, last, chunk, files = 1, 1, 0, 1, 0, nil, 0
        local step
        step = function()
            if not current() then return end
            local deadline = Work and Work.Deadline()
            while groupAt <= #GROUPS do
                local id = GROUPS[groupAt].id
                local text, list = saved.lists[id], chunks[id]
                local stop = #text
                while at <= stop do
                    local limit = math.min(stop, at + 1023)
                    for i = at, limit do
                        local digit = VALUE[byte(text, i)]
                        if not digit then EditMode.db.expansionIndex = nil; walk(); return end
                        if digit >= 32 then
                            value, scale = value + (digit - 32) * scale, scale * 32
                        else
                            last, value, scale = last + value + digit * scale, 0, 1
                            if not chunk or #chunk >= CHUNK then chunk = {}; list[#list + 1] = chunk end
                            chunk[#chunk + 1] = last
                            files = files + 1
                        end
                    end
                    at = limit + 1
                    if at <= stop and Work and Work.Expired(deadline) then
                        work.done = work.done + files; files = 0
                        EditMode.Cat.Fire("EXPANSION_INDEX_PROGRESS", work.done, total)
                        schedule(step)
                        return
                    end
                end
                work.done = work.done + files
                local decoded = 0
                for _, c in ipairs(list) do decoded = decoded + #c end
                if scale ~= 1 or decoded ~= saved.files[id] then EditMode.db.expansionIndex = nil; walk(); return end
                groupAt, at, value, scale, last, chunk, files = groupAt + 1, 1, 0, 1, 0, nil, 0
            end
            publish(chunks, counts, saved.key, true)
        end
        schedule(step)
    end

    local saved = savedIndex(savedKey(Data, n))
    if saved then restore(saved) else walk() end
    return false
end

-- The chunks of every hidden group: nil when the filter is off, false while the index is not
-- ready (the caller scans in Lua and asks again once EXPANSION_INDEX_READY fires).
function Expansions.HiddenChunks()
    if not Expansions.IsActive() then return nil end
    if not Expansions.IsIndexReady() then Expansions.EnsureIndex(); return false end
    local hidden, out = hiddenState(false), {}
    for _, group in ipairs(GROUPS) do
        if hidden[group.id] == true and not empty(group.id) then
            for _, chunk in ipairs(index.chunks[group.id]) do out[#out + 1] = chunk end
        end
    end
    return out
end

-- Per-record test for the Lua scan: nil when the filter is off.
function Expansions.HiddenTest()
    if not Expansions.IsActive() then return nil end
    local hidden = hiddenState(false)
    return function(fid, name)
        return fid ~= nil and hidden[Expansions.Of(fid, name)] == true
    end
end

EditMode.Cat.Expansions = Expansions
-- Gather the index after every data build: at once when a filter is on or a saved index matches,
-- otherwise a few seconds later so the first listing keeps the frame budget.
local GATHER_DELAY = 5
if EditMode.Cat.On then
    EditMode.Cat.On("DATA_READY", function()
        Expansions.Invalidate()
        if Expansions.IsActive() then Expansions.EnsureIndex(); return end
        if Expansions.HasSavedIndex() then Expansions.EnsureIndex(true); return end
        local token = index.token
        C_Timer.After(GATHER_DELAY, function()
            if token == index.token then Expansions.EnsureIndex(true) end
        end)
    end)
end
if type(CreateFrame) == "function" then
    local ok, logout = pcall(CreateFrame, "Frame")
    if ok and type(logout) == "table" and logout.RegisterEvent and logout.SetScript then
        pcall(logout.RegisterEvent, logout, "PLAYER_LOGOUT")
        pcall(logout.SetScript, logout, "OnEvent", function() pcall(Expansions.SaveIndex) end)
    end
end
