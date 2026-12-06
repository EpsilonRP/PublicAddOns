local ADDON, EditMode = ...
-- The Interactable view: a lens over the catalogue. It lists the
-- models InteractableIndex names (chairs, doors, mailboxes, levers, buttons, valves, barber
-- chairs, books) and a pick from it spawns that model's existing usable gameobject template
-- instead of the plain object. Nothing is ever classified or assigned into it; every model
-- keeps its own category.
--
-- One record per model: of the catalogue rows carrying a listed FileDataID, the spawnable row
-- whose display the template uses, else the first spawnable row. Search, counts and folders all
-- read that same record set, so they agree with the grid.

local Interactables = {}

Interactables.LENS = "interact"

-- Kind codes in InteractableIndex, by position, and the tooltip line each one gets. An unknown
-- code (0, or one a newer list adds) gets no line.
local KIND_LABELS = { "Sittable", "Door", "Mailbox", "Lever", "Button", "Valve", "Barber Chair", "Book" }

local function Index()
    local index = EditMode.Cat.InteractableIndex
    if type(index) ~= "table" or type(index.fileids) ~= "table" or type(index.entries) ~= "table" then
        return nil
    end
    return index
end

function Interactables.IsLens(cat)
    return cat == Interactables.LENS
end

-- Whether a search or count context describes this lens: the catalogue (not a collection)
-- focused on Interactable.
function Interactables.IsLensContext(ctx)
    return type(ctx) == "table" and ctx.mode ~= "collections" and ctx.cat == Interactables.LENS
end

-- Binary search over the sorted FileDataIDs. Returns the position or nil.
local function Position(index, fileid)
    local fileids = index.fileids
    local lo, hi = 1, #fileids
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local value = fileids[mid]
        if value == fileid then return mid end
        if value < fileid then lo = mid + 1 else hi = mid - 1 end
    end
    return nil
end

-- The template entry a pick of this model spawns and its kind code, or nil when the model is
-- not listed.
function Interactables.Lookup(fileid)
    local index = Index()
    fileid = tonumber(fileid)
    if not (index and fileid) then return nil end
    local at = Position(index, fileid)
    if not at then return nil end
    local entry = tonumber(index.entries[at])
    if not entry or entry <= 0 then return nil end
    return entry, index.kinds and tonumber(index.kinds[at]) or nil
end

function Interactables.KindLabel(kind)
    return KIND_LABELS[tonumber(kind) or 0]
end

function Interactables.Count()
    local index = Index()
    return index and #index.fileids or 0
end

-- ========================================================================================
-- The lens record set
-- ========================================================================================
-- Built once per catalogue generation, classification revision (a learned miss can change which
-- rows are spawnable) and availability. A few thousand reads at most.
local cache

local function CacheKey(Data, index)
    return table.concat({
        tostring(index), tostring(index.fingerprint),
        tostring(Data.GetGeneration and Data.GetGeneration()),
        tostring(Data.GetClassificationRevision and Data.GetClassificationRevision()),
        tostring(Data.GetAvailabilityKey and Data.GetAvailabilityKey()),
        tostring(Data.GetCount and Data.GetCount()),
    }, "|")
end

local function Rows(Data, fileid)
    if type(Data.GetFileIndices) == "function" then
        local rows = Data.GetFileIndices(fileid)
        if type(rows) == "table" then return rows end
    end
    local single = type(Data.GetIndexByFileID) == "function" and Data.GetIndexByFileID(fileid) or nil
    return single and { single } or {}
end

-- Older Data facades have only the display-ID set; read it once per rebuild.
local function Spawnable(Data, record, displayid, unspawnable)
    if type(Data.IsRecordUnspawnable) == "function" then
        return not Data.IsRecordUnspawnable(record, displayid)
    end
    return not (unspawnable and unspawnable[math.abs(displayid)])
end

-- The one record shown for a model, or nil when no row of it can be spawned.
local function Representative(Data, fileid, display, unspawnable)
    local first
    for _, record in ipairs(Rows(Data, fileid)) do
        local fid, displayid = Data.Get(record)
        displayid = tonumber(displayid)
        if fid == fileid and displayid and displayid ~= 0 and Spawnable(Data, record, displayid, unspawnable) then
            if display and math.abs(displayid) == display then return record end
            first = first or record
        end
    end
    return first
end

-- Returns the lens records (in index order) and a { [record] = true } set of them. Both are
-- shared and read-only. Empty until the catalogue data is ready.
function Interactables.Records(Data)
    Data = Data or EditMode.Cat.Data
    local index = Index()
    if not (index and type(Data) == "table" and type(Data.Get) == "function")
        or (type(Data.IsReady) == "function" and not Data.IsReady()) then
        return {}, {}
    end
    local key = CacheKey(Data, index)
    if cache and cache.data == Data and cache.key == key then return cache.list, cache.set end
    local list, set = {}, {}
    local displays = type(index.displays) == "table" and index.displays or {}
    local unspawnable = type(Data.IsRecordUnspawnable) ~= "function"
        and type(Data.GetUnspawnableDisplayIDSet) == "function" and Data.GetUnspawnableDisplayIDSet() or nil
    for at = 1, #index.fileids do
        local record = Representative(Data, tonumber(index.fileids[at]), tonumber(displays[at]), unspawnable)
        if record and not set[record] then
            list[#list + 1] = record
            set[record] = true
        end
    end
    cache = { data = Data, key = key, list = list, set = set }
    return list, set
end

function Interactables.IsRecord(Data, record)
    local _, set = Interactables.Records(Data)
    return set[record] and true or false
end

-- Hiding Interactable keeps its models out of All, as hiding any category does. They stay in
-- their own categories and in the Interactable view.
function Interactables.IsHidden()
    local F = EditMode.Cat.Filters
    return F and F.IsHiddenFromCatalogue and F.IsHiddenFromCatalogue(Interactables.LENS) or false
end

-- The { [display id magnitude] = true } set of the lens records, for leaving them out of All
-- (the native query excludes rows by display). Shared and read-only; rebuilt with the records.
function Interactables.Displays(Data)
    Data = Data or EditMode.Cat.Data
    local list = Interactables.Records(Data)
    if not (cache and cache.list == list) then return {} end
    if not cache.displays then
        local displays = {}
        for i = 1, #list do
            local _, displayid = Data.Get(list[i])
            displayid = tonumber(displayid)
            if displayid then displays[math.abs(displayid)] = true end
        end
        cache.displays = displays
    end
    return cache.displays
end

function Interactables.Forget()
    cache = nil
end

-- ========================================================================================
-- Picks
-- ========================================================================================
-- The template entry and kind for a grid tile, but only while the grid shows the Interactable
-- view. Recent, Favorites, collections and every other view spawn the plain object.
function Interactables.ForCell(cell)
    if type(cell) ~= "table" or not cell.egGridCell or cell.folderEntry or not cell.recordIdx then
        return nil
    end
    local S = EditMode.Cat.Searcher
    if not (S and type(S.GetResultsLens) == "function" and S.GetResultsLens() == Interactables.LENS) then
        return nil
    end
    local Data = EditMode.Cat.Data
    local fileid = Data and type(Data.Get) == "function" and Data.Get(cell.recordIdx) or nil
    return Interactables.Lookup(fileid)
end

-- The spawn options a grid tile's pick carries: { entry = <template entry> } in the
-- Interactable view, nil anywhere else.
function Interactables.PickOptions(cell)
    local entry = Interactables.ForCell(cell)
    return entry and { entry = entry } or nil
end

-- ========================================================================================
-- Template sizes
-- ========================================================================================
-- A template's own size, which the runtime reads from the client's template cache (the client
-- asks the server once when it does not hold the template). It only sets where the placement
-- preview starts: a spawn whose scale nothing changed sends no scale, so the server's size wins.
-- One entry is asked at a time, the hovered or picked one; a runtime without the lookup never
-- answers, and then the preview starts at 1 as before. Learned this session; false is unknown.
local sizes, asking = {}, nil
local ANSWER_WAIT = 5

local function TakeAnswer()
    if not asking then return end
    if tonumber(EPSILON_EDIT_MODE_TEMPLATESIZE_ACK) == asking.seq then
        local size = tonumber(EPSILON_EDIT_MODE_TEMPLATESIZE)
        sizes[asking.entry] = size and size > 0 and size or false
        asking = nil
    elseif GetTime() - asking.at > ANSWER_WAIT then
        asking = nil
    end
end

function Interactables.AskSize(entry)
    entry = tonumber(entry)
    if not entry or entry <= 0 or entry ~= math.floor(entry) then return end
    TakeAnswer()
    if sizes[entry] ~= nil or (asking and asking.entry == entry) then return end
    local seq = (tonumber(EPSILON_EDIT_MODE_TEMPLATESIZE_SEQ) or 0) + 1
    EPSILON_EDIT_MODE_TEMPLATESIZE_ENTRY, EPSILON_EDIT_MODE_TEMPLATESIZE_SEQ = entry, seq
    asking = { entry = entry, seq = seq, at = GetTime() }
end

function Interactables.KnownSize(entry)
    TakeAnswer()
    return sizes[tonumber(entry)] or nil
end

-- A hovered tile in the Interactable view asks for its template's size, so it is usually known
-- by the time the tile is picked.
function Interactables.AskSizeForCell(cell)
    local entry = Interactables.ForCell(cell)
    if entry then Interactables.AskSize(entry) end
end

EditMode.Cat.Interactables = Interactables
