local ADDON, EditMode = ...

-- Two-way sync between Epsilon Viewer's catalogues and the Catalogue's collections and favourites.
-- Viewer's files are never touched: it keeps its catalogues in its saved table Epsilon_ViewerDB,
-- which this module reads and edits in the same shape Viewer writes itself.
--
--   catalogNameList[i] = { text, value = i, favourites?, keywords?, exclude?, color?, icon? }
--   userCatalogs[i - 1][fileID] = { name, displayid }      (gameobjects, the only synced mode)
--
-- Position 1 is Viewer's "Default" list (everything) and is never synced. A synced catalogue
-- carries LINK = its collection's ID. Viewer edits catalogue entries in place, so the field
-- survives renames, recolours and other catalogues being deleted or inserted before it.
--
-- Membership merges three ways against the set both sides last agreed on: a model kept on one
-- side and removed on the other goes, a model added on either side is added. Only models Viewer
-- can draw take part (no WMOs, nothing the Catalogue hides or has no row for); anything else is
-- left exactly as it is on both sides. Patch collections stay out: they are read-only here.
--
-- A keyword list's words (keywords, exclude) travel as words; each addon works out its own
-- matches, so only hand-picked models are members here. Words changed on one side since the
-- last agreement win; changed on both, Viewer's win, as with names.

local ViewerSync = {}

local LINK = "catalogueCollection"
local STORAGE = { "userCatalogs", "userDisplayCatalogs", "userAnimKitCatalogs", "userTilesetCatalogs" }
local TICK_SECONDS = 2
local CHANGE_DELAY = 0.3
local SCAN_CHUNK = 2000
local EMPTY = {}

local running, queued, forceNext, ticker = false, false, false, nil
local lastViewerPrint, lastCataloguePrint = nil, nil
local scan = nil
local unknownDisplays = {}        -- favourite display IDs no row carries, this session only

-- -----------------------------------------------------------------------------------------
-- Saved state: the links and the sets both sides last agreed on
-- -----------------------------------------------------------------------------------------
local function store()
    local db = EditMode.db
    local cat = type(db) == "table" and db.catalogue or nil
    if type(cat) ~= "table" then return nil end
    local s = cat.viewerSync
    if type(s) ~= "table" then s = {}; cat.viewerSync = s end
    if type(s.links) ~= "table" then s.links = {} end
    if type(s.favourites) ~= "table" then s.favourites = {} end
    if type(s.favourites.base) ~= "table" then s.favourites.base = {} end
    if type(s.favourites.map) ~= "table" then s.favourites.map = {} end
    return s
end

local function link(s, id)
    local l = s.links[id]
    if type(l) ~= "table" then l = {}; s.links[id] = l end
    if type(l.base) ~= "table" then l.base = {} end
    return l
end

local function catalogueFavourites(create)
    local cat = type(EditMode.db) == "table" and EditMode.db.catalogue or nil
    if type(cat) ~= "table" then return nil end
    if type(cat.favorites) ~= "table" then
        if not create then return nil end
        cat.favorites = {}
    end
    return cat.favorites
end

-- -----------------------------------------------------------------------------------------
-- Viewer's saved table, edited the way Viewer edits it
-- -----------------------------------------------------------------------------------------
local function viewerDB()
    local db = rawget(_G, "Epsilon_ViewerDB")
    if type(db) ~= "table" or type(db.catalogNameList) ~= "table" then return nil end
    return db
end

-- Viewer builds its window on first open; until then nothing of it holds a list position.
local function viewerWindowBuilt()
    return rawget(_G, "EpsilonViewerWindow1") ~= nil
end

local function objectSlot(vdb, index, create)
    local t = vdb.userCatalogs
    if type(t) ~= "table" then
        if not create then return nil end
        t = {}
        vdb.userCatalogs = t
    end
    local slot = t[index - 1]
    if type(slot) ~= "table" then
        if not create then return nil end
        slot = {}
        t[index - 1] = slot
    end
    return slot
end

local function viewerMembers(slot)
    local out = {}
    for key in pairs(slot or EMPTY) do
        if type(key) == "number" then out[key] = true end
    end
    return out
end

local function appendCatalogue(vdb, name, id)
    local list = vdb.catalogNameList
    local value = #list + 1
    for _, key in ipairs(STORAGE) do
        if type(vdb[key]) ~= "table" then vdb[key] = {} end
        vdb[key][value - 1] = {}
    end
    list[value] = { text = name, value = value, [LINK] = id }
    return value
end

-- Viewer's own delete: every mode's slots after it move up one, positions renumber.
local function removeCatalogue(vdb, index)
    local list = vdb.catalogNameList
    local used = #list - 1
    for _, key in ipairs(STORAGE) do
        local t = vdb[key]
        if type(t) == "table" then
            for i = index - 1, used do t[i] = t[i + 1] end
        end
    end
    table.remove(list, index)
    for i, entry in ipairs(list) do
        if type(entry) == "table" then entry.value = i end
    end
end

local function lowerText(value)
    return tostring(value or ""):lower()
end

-- -----------------------------------------------------------------------------------------
-- Catalogue side
-- -----------------------------------------------------------------------------------------
local function collectionsReady()
    local C = EditMode.Cat.Collections
    if C and C.IsAvailable and C.IsAvailable() and C.SetMembersQuiet and C.GetExplicitMembers then
        return C
    end
end

local function dataReady()
    local D = EditMode.Cat.Data
    if D and D.IsReady and D.IsReady() then return D end
end

-- A model takes part when the Catalogue offers a row for it and Viewer can draw it.
local function syncableTest(D)
    local cache = {}
    return function(fid)
        local index = cache[fid]
        if index == nil then
            index = D.GetIndexByFileID(fid)
            if index and D.IsWMO(index) then index = nil end
            cache[fid] = index or false
        end
        return index or nil
    end
end

local function rowDisplay(D, index, fid)
    local fileid, displayid = D.Get(index)
    if fileid ~= fid then return nil end
    if displayid and D.IsRecordUnspawnable and D.IsRecordUnspawnable(index, displayid)
        and D.GetSpawnDisplayID then
        displayid = D.GetSpawnDisplayID(index) or displayid
    end
    return displayid
end

-- Whether displayid is one of fid's rows.
local function displayOfFile(D, fid, displayid)
    if type(displayid) ~= "number" then return false end
    for _, index in ipairs(D.GetFileIndices(fid) or EMPTY) do
        local fileid, rowDisplayID = D.Get(index)
        if fileid == fid and rowDisplayID == displayid then return true end
    end
    return false
end

local function viewerEntry(D, index, fid, displayid)
    displayid = displayid or rowDisplay(D, index, fid)
    if not displayid then return nil end
    local name = D.GetNameByFileID(fid) or select(3, D.Get(index)) or tostring(fid)
    return { name = name, displayid = displayid }
end

-- -----------------------------------------------------------------------------------------
-- Three-way membership merge
-- -----------------------------------------------------------------------------------------
-- c, v and base are sets of FileIDs. Returns the FileIDs to add to and remove from each side.
local function merge(c, v, base, syncable)
    local plan = { addC = {}, removeC = {}, addV = {}, removeV = {} }
    local seen = {}
    local function consider(fid)
        if seen[fid] then return end
        seen[fid] = true
        if not syncable(fid) then return end
        local inC, inV, inB = c[fid] == true, v[fid] == true, base[fid] == true
        local keep
        if inB then keep = inC and inV else keep = inC or inV end
        if keep then
            if not inC then plan.addC[#plan.addC + 1] = fid end
            if not inV then plan.addV[#plan.addV + 1] = fid end
        else
            if inC then plan.removeC[#plan.removeC + 1] = fid end
            if inV then plan.removeV[#plan.removeV + 1] = fid end
        end
    end
    for fid in pairs(c) do consider(fid) end
    for fid in pairs(v) do consider(fid) end
    for fid in pairs(base) do consider(fid) end
    for _, list in pairs(plan) do table.sort(list) end
    return plan
end

-- The new agreed set: models that take part and that both sides now hold.
local function agreed(c, slot, syncable)
    local out = {}
    for fid in pairs(c) do
        if slot[fid] ~= nil and syncable(fid) then out[fid] = true end
    end
    return out
end

local function syncMembers(C, D, id, slot, l, syncable, report)
    local plan = merge(C.GetExplicitMembers(id), viewerMembers(slot), l.base, syncable)
    if #plan.addC > 0 then
        local _, _, n = C.SetMembersQuiet(id, plan.addC, true)
        report.added = report.added + (n or 0)
    end
    if #plan.removeC > 0 then
        local _, _, n = C.SetMembersQuiet(id, plan.removeC, false)
        report.removed = report.removed + (n or 0)
    end
    for _, fid in ipairs(plan.addV) do
        local entry = viewerEntry(D, syncable(fid), fid)
        if entry then slot[fid] = entry end
    end
    for _, fid in ipairs(plan.removeV) do slot[fid] = nil end
    l.base = agreed(C.GetExplicitMembers(id), slot, syncable)
end

-- -----------------------------------------------------------------------------------------
-- Keyword words
-- -----------------------------------------------------------------------------------------
-- Viewer's dialog writes keywords only when there are some, and exclude only beside keywords.
local function writeViewerWords(entry, include, exclude)
    entry.keywords = #include > 0 and include or nil
    entry.exclude = (#include > 0 and #exclude > 0) and exclude or nil
end

local function syncKeywords(C, id, entry, l, report)
    if not (C.GetKeywords and C.SetKeywords and C.NormalizeKeywords) then return end
    local cInclude, cExclude = C.GetKeywords(id)
    local _, _, cKey = C.NormalizeKeywords(cInclude, cExclude)
    local vInclude, vExclude, vKey = C.NormalizeKeywords(entry.keywords, entry.exclude)
    local base = l.keywords
    if cKey ~= vKey then
        -- Never agreed (a new pairing): Viewer's words when it has any, else the Catalogue's.
        local fromViewer = vKey ~= base and (base ~= nil or vKey ~= "")
        if fromViewer then
            if C.SetKeywords(id, vInclude, vExclude, true) and not report.fresh[id] then
                report.keywords = report.keywords + 1
            end
        else
            writeViewerWords(entry, cInclude or {}, cExclude or {})
        end
    end
    local _, _, agreedKey = C.NormalizeKeywords(C.GetKeywords(id))
    l.keywords = agreedKey
end

-- -----------------------------------------------------------------------------------------
-- Favourites: the Catalogue keys them by display ID, Viewer by FileID
-- -----------------------------------------------------------------------------------------
local function favouritesIndex(vdb)
    for i, entry in ipairs(vdb.catalogNameList) do
        if i > 1 and type(entry) == "table" and entry.favourites then return i end
    end
end

local function requestSync(delay, force) end   -- assigned below

-- Find the FileIDs of favourite display IDs the map lacks, one bounded chunk per frame.
local function startScan(D, map, wanted, count)
    if scan then return end
    scan = { wanted = wanted, remaining = count, at = 1, generation = D.GetGeneration() }
    local function finish()
        for displayid in pairs(scan.wanted) do unknownDisplays[displayid] = true end
        scan = nil
        requestSync(0, true)
    end
    local function step()
        local current = dataReady()
        if not current or not scan or current.GetGeneration() ~= scan.generation then
            scan = nil
            return
        end
        local total = current.GetCount()
        local last = math.min(scan.at + SCAN_CHUNK - 1, total)
        if scan.at <= last then
            if not current.PrepareReadBatch(scan.at, last - scan.at + 1, false) then
                scan = nil          -- tried again next session
                return
            end
            for i = scan.at, last do
                local fid, displayid = current.Get(i)
                if displayid and fid and scan.wanted[displayid] then
                    map[displayid] = fid
                    scan.wanted[displayid] = nil
                    scan.remaining = scan.remaining - 1
                end
            end
        end
        scan.at = last + 1
        if scan.remaining <= 0 or scan.at > total then return finish() end
        if not (current.ScheduleWork and current.ScheduleWork(step)) then C_Timer.After(0, step) end
    end
    step()
end

local function syncFavourites(s, vdb, D, syncable, report)
    local index = favouritesIndex(vdb)
    if not index then return end
    local map = s.favourites.map
    local favs = catalogueFavourites(false)
    local c, displaysOf, wanted, missing = {}, {}, {}, 0
    for displayid, on in pairs(favs or EMPTY) do
        if on and type(displayid) == "number" then
            local fid = map[displayid]
            if fid then
                c[fid] = true
                displaysOf[fid] = displaysOf[fid] or {}
                local list = displaysOf[fid]
                list[#list + 1] = displayid
            elseif not unknownDisplays[displayid] then
                wanted[displayid] = true
                missing = missing + 1
            end
        end
    end
    if missing > 0 then return startScan(D, map, wanted, missing) end

    local slot = objectSlot(vdb, index, true)
    local plan = merge(c, viewerMembers(slot), s.favourites.base, syncable)
    local changed = false
    for _, fid in ipairs(plan.addC) do
        local viewerDisplay = slot[fid] and slot[fid].displayid
        local displayid = displayOfFile(D, fid, viewerDisplay) and viewerDisplay
            or rowDisplay(D, syncable(fid), fid)
        if displayid then
            favs = favs or catalogueFavourites(true)
            favs[displayid] = true
            map[displayid] = fid
            c[fid] = true
            changed = true
            report.favouritesAdded = report.favouritesAdded + 1
        end
    end
    for _, fid in ipairs(plan.removeC) do
        for _, displayid in ipairs(displaysOf[fid] or EMPTY) do favs[displayid] = nil end
        c[fid] = nil
        changed = true
        report.favouritesRemoved = report.favouritesRemoved + 1
    end
    for _, fid in ipairs(plan.addV) do
        local list = displaysOf[fid]
        local entry = viewerEntry(D, syncable(fid), fid, list and list[1])
        if entry then slot[fid] = entry end
    end
    for _, fid in ipairs(plan.removeV) do slot[fid] = nil end
    s.favourites.base = agreed(c, slot, syncable)
    if changed then EditMode.Cat.Fire("FAVORITES_CHANGED") end
end

-- -----------------------------------------------------------------------------------------
-- One pass
-- -----------------------------------------------------------------------------------------
local function chat(message)
    local line = (EditMode.CHAT_SENTINEL or "|cff4594c1[Epsilon Catalogue]|r") .. " " .. message
    local frame = rawget(_G, "DEFAULT_CHAT_FRAME")
    if frame and type(frame.AddMessage) == "function" then frame:AddMessage(line) end
end

local function plural(n, one, many)
    return ("%d %s"):format(n, n == 1 and one or many)
end

local function announce(report)
    local parts = {}
    if report.created > 0 then parts[#parts + 1] = plural(report.created, "new collection", "new collections") end
    if report.renamed > 0 then parts[#parts + 1] = plural(report.renamed, "renamed collection", "renamed collections") end
    if report.keywords > 0 then
        parts[#parts + 1] = plural(report.keywords, "collection with new keywords", "collections with new keywords")
    end
    if report.deleted > 0 then parts[#parts + 1] = plural(report.deleted, "deleted collection", "deleted collections") end
    if report.added > 0 then parts[#parts + 1] = plural(report.added, "object added", "objects added") end
    if report.removed > 0 then parts[#parts + 1] = plural(report.removed, "object removed", "objects removed") end
    if report.favouritesAdded > 0 then
        parts[#parts + 1] = plural(report.favouritesAdded, "favourite added", "favourites added")
    end
    if report.favouritesRemoved > 0 then
        parts[#parts + 1] = plural(report.favouritesRemoved, "favourite removed", "favourites removed")
    end
    if #parts > 0 then chat("From Epsilon Viewer: " .. table.concat(parts, ", ") .. ".") end
    if report.copied > 0 then
        chat(("Copied %s to Epsilon Viewer."):format(plural(report.copied, "collection", "collections")))
    end
    if report.viewerReset then
        chat("Epsilon Viewer's catalogues were reset. Your collections were kept and copied back to it.")
    end
end

-- Leaf name for a collection from the text Viewer shows, which is the collection's path.
local function leafName(C, id, text)
    local path = C.GetPath(id)
    if path and #path > 1 then
        local prefix = C.PathString(path[#path - 1]) .. " / "
        if text:sub(1, #prefix) == prefix then return text:sub(#prefix + 1) end
    end
    return text
end

local function createCollection(C, name)
    local id = C.Create(name)
    local n = 2
    while not id and n <= 20 do
        id = C.Create(("%s (%d)"):format(name, n))
        n = n + 1
    end
    return id
end

local function run(s, vdb, C, D)
    local report = { created = 0, renamed = 0, deleted = 0, added = 0, removed = 0, copied = 0,
        keywords = 0, favouritesAdded = 0, favouritesRemoved = 0, fresh = {} }
    local list = vdb.catalogNameList
    local function exists(id)
        return C.Get(id) ~= nil and not C.IsPatch(id)
    end

    -- Where each linked collection sits in Viewer's list. A copied entry keeps only the first link.
    local function indexLinks()
        local at = {}
        for i, entry in ipairs(list) do
            if i > 1 and type(entry) == "table" and entry[LINK] ~= nil then
                local id = entry[LINK]
                if at[id] or entry.favourites then entry[LINK] = nil else at[id] = i end
            end
        end
        return at
    end
    local at = indexLinks()

    -- A linked list that lost its link but still has the name both sides agreed on is the same list.
    for id, l in pairs(s.links) do
        if not at[id] and l.name then
            for i, entry in ipairs(list) do
                if i > 1 and type(entry) == "table" and not entry.favourites and entry[LINK] == nil
                    and lowerText(entry.text) == lowerText(l.name) then
                    entry[LINK] = id
                    at[id] = i
                    break
                end
            end
        end
    end

    -- Wholesale disappearance on one side is a reset, never a reason to delete the other side.
    -- Viewer counts its own loads; a lower count than last time means its saved data started over.
    local sessions = tonumber(vdb.sessions)
    local restarted = sessions and s.viewerSessions and sessions < s.viewerSessions
    s.viewerSessions = sessions or s.viewerSessions
    local linked, goneInViewer, goneHere = 0, 0, 0
    for id in pairs(s.links) do
        linked = linked + 1
        if not at[id] then goneInViewer = goneInViewer + 1 end
        if not exists(id) then goneHere = goneHere + 1 end
    end
    if linked > 0 and (restarted or (linked >= 2 and goneInViewer == linked)) then
        for _, index in pairs(at) do list[index][LINK] = nil end
        s.links = {}
        at = {}
        report.viewerReset = true
    elseif linked >= 2 and goneHere == linked then
        for _, index in pairs(at) do list[index][LINK] = nil end
        s.links = {}
        at = {}
    end

    -- Deleted on one side: delete on the other. Viewer positions only move before its window exists.
    local removeAt = {}
    for id in pairs(s.links) do
        local here, there = exists(id), at[id]
        if not here and there then
            if not viewerWindowBuilt() then
                removeAt[#removeAt + 1] = there
                s.links[id] = nil
            end
        elseif here and not there then
            if C.Delete(id) then report.deleted = report.deleted + 1 end
            s.links[id] = nil
        elseif not here and not there then
            s.links[id] = nil
        end
    end
    table.sort(removeAt, function(a, b) return a > b end)
    for _, index in ipairs(removeAt) do removeCatalogue(vdb, index) end
    if #removeAt > 0 then at = indexLinks() end

    -- A link Viewer remembers but this side lost (its saved data started over): re-attach it only
    -- to a collection of the same name, since a new collection can reuse an old ID.
    for id, index in pairs(at) do
        if not s.links[id] then
            if exists(id) and lowerText(C.PathString(id)) == lowerText(list[index].text) then
                link(s, id).name = nil
            else
                list[index][LINK] = nil
                at[id] = nil
            end
        end
    end

    -- New collections: pair with an unlinked Viewer catalogue of the same name, else copy over.
    local byName = {}
    for i, entry in ipairs(list) do
        if i > 1 and type(entry) == "table" and not entry.favourites and entry[LINK] == nil then
            local key = lowerText(entry.text)
            byName[key] = byName[key] or i
        end
    end
    for _, row in ipairs(C.Flatten()) do
        local id = row.id
        if not s.links[id] and not C.IsPatch(id) then
            local path = C.PathString(id)
            local index = byName[lowerText(path)]
            if index then
                byName[lowerText(path)] = nil
                list[index][LINK] = id
            else
                index = appendCatalogue(vdb, path, id)
                report.copied = report.copied + 1
            end
            at[id] = index
            link(s, id).name = list[index].text
        end
    end

    -- New Viewer catalogues become collections.
    for i, entry in ipairs(list) do
        if i > 1 and type(entry) == "table" and not entry.favourites and entry[LINK] == nil then
            local id = createCollection(C, tostring(entry.text or ""))
            if id then
                entry[LINK] = id
                at[id] = i
                link(s, id).name = nil
                report.created = report.created + 1
                report.fresh[id] = true
            end
        end
    end

    -- Names, then members.
    local syncable = syncableTest(D)
    for id, l in pairs(s.links) do
        local index = at[id]
        if index and exists(id) then
            local entry = list[index]
            local path = C.PathString(id)
            local text = tostring(entry.text or "")
            if l.name and text ~= l.name and path == l.name then
                if C.Rename(id, leafName(C, id, text)) then report.renamed = report.renamed + 1 end
                path = C.PathString(id)
            end
            if text ~= path then entry.text = path end
            l.name = path
            syncKeywords(C, id, entry, l, report)
            syncMembers(C, D, id, objectSlot(vdb, index, true), l, syncable, report)
        end
    end

    syncFavourites(s, vdb, D, syncable, report)
    announce(report)
end

-- -----------------------------------------------------------------------------------------
-- Fingerprints: a pass runs only when either side changed since the last one
-- -----------------------------------------------------------------------------------------
local function viewerPrint(vdb)
    local objects = type(vdb.userCatalogs) == "table" and vdb.userCatalogs or EMPTY
    local parts = { #vdb.catalogNameList }
    for i, entry in ipairs(vdb.catalogNameList) do
        if type(entry) == "table" then
            local n, sum, squares = 0, 0, 0
            for key in pairs(objects[i - 1] or EMPTY) do
                if type(key) == "number" then
                    n = n + 1
                    sum = (sum + key) % 2147483647
                    squares = (squares + (key % 65536) * (key % 65521)) % 2147483647
                end
            end
            local words = {}
            for _, key in ipairs({ "keywords", "exclude" }) do
                local list = entry[key]
                if type(list) == "table" then
                    for k = 1, #list do words[#words + 1] = tostring(list[k]) end
                end
                words[#words + 1] = "\029"
            end
            parts[#parts + 1] = table.concat({ tostring(entry.text), tostring(entry[LINK]),
                tostring(entry.favourites), n, sum, squares, table.concat(words, " ") }, "\031")
        end
    end
    return table.concat(parts, "\030")
end

local function cataloguePrint(C)
    local n, sum = 0, 0
    for displayid, on in pairs(catalogueFavourites(false) or EMPTY) do
        if on and type(displayid) == "number" then
            n = n + 1
            sum = (sum + displayid) % 2147483647
        end
    end
    return tostring(C.GetRevision()) .. ":" .. n .. ":" .. sum
end

-- -----------------------------------------------------------------------------------------
-- Public
-- -----------------------------------------------------------------------------------------
function ViewerSync.IsEnabled()
    local s = store()
    return s ~= nil and s.disabled ~= true
end

function ViewerSync.SetEnabled(on)
    local s = store()
    if not s then return false end
    s.disabled = (not on) or nil
    if on then requestSync(0, true) end
    return true
end

-- Runs one pass now. Returns true when both addons were ready and the pass ran.
function ViewerSync.Sync(force)
    if running then return false end
    local s = store()
    if not s or s.disabled then return false end
    local vdb, C, D = viewerDB(), collectionsReady(), dataReady()
    if not (vdb and C and D) then return false end
    if not force and lastViewerPrint == viewerPrint(vdb) and lastCataloguePrint == cataloguePrint(C) then
        return true
    end
    running = true
    local ok, err = pcall(run, s, vdb, C, D)
    running = false
    lastViewerPrint, lastCataloguePrint = viewerPrint(vdb), cataloguePrint(C)
    if not ok then
        local handler = rawget(_G, "geterrorhandler")
        if handler then handler()(err) else error(err, 0) end
        return false
    end
    return true
end

-- A pass after this one's change settles. force runs it even when neither side's print moved,
-- for work that lives outside them (a finished favourites lookup, turning sync back on).
requestSync = function(delay, force)
    if force then forceNext = true end
    if queued then return end
    queued = true
    C_Timer.After(delay or CHANGE_DELAY, function()
        queued = false
        local forced = forceNext
        forceNext = false
        ViewerSync.Sync(forced)
    end)
end

function ViewerSync.Start()
    if ticker or not C_Timer.NewTicker then return end
    ticker = C_Timer.NewTicker(TICK_SECONDS, function()
        if not running and not queued then ViewerSync.Sync(false) end
    end)
    requestSync(0, true)
end

-- Tests reset module state between scenarios.
function ViewerSync._Reset()
    running, queued, forceNext, scan = false, false, false, nil
    lastViewerPrint, lastCataloguePrint = nil, nil
    unknownDisplays = {}
    if ticker and ticker.Cancel then ticker:Cancel() end
    ticker = nil
end

ViewerSync.LINK = LINK

-- -----------------------------------------------------------------------------------------
-- Wiring
-- -----------------------------------------------------------------------------------------
EditMode.Cat.On("COLLECTIONS_CHANGED", function()
    if not running then requestSync() end
end)
EditMode.Cat.On("FAVORITES_CHANGED", function(recordIndex)
    if running then return end
    local D = dataReady()
    local s = store()
    if D and s and recordIndex then
        local fid, displayid = D.Get(recordIndex)
        if fid and displayid then s.favourites.map[displayid] = fid end
    end
    requestSync()
end)
EditMode.Cat.On("DATA_READY", function() requestSync(0, true) end)

if EditMode.RegisterLoginCallback then EditMode.RegisterLoginCallback(ViewerSync.Start) end

if type(CreateFrame) == "function" then
    local logout = CreateFrame("Frame")
    logout:RegisterEvent("PLAYER_LOGOUT")
    logout:SetScript("OnEvent", function() ViewerSync.Sync(false) end)
end

if type(EditMode.slash) == "table" then
    EditMode.slash.viewersync = function(rest)
        local verb = tostring(rest or ""):lower():match("^%s*(%S*)")
        if verb == "off" then
            ViewerSync.SetEnabled(false)
            chat("Sync with Epsilon Viewer is off.")
        elseif verb == "on" then
            ViewerSync.SetEnabled(true)
            chat("Sync with Epsilon Viewer is on.")
        else
            chat(("Sync with Epsilon Viewer is %s. Use /gocatalogue viewersync on or off.")
                :format(ViewerSync.IsEnabled() and "on" or "off"))
        end
    end
end

EditMode.Cat.ViewerSync = ViewerSync
