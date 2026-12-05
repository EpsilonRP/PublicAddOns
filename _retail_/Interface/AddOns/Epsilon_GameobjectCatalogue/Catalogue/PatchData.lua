local ADDON, Catalogue = ...
-- Active patch metadata comes from the runtime. Never scan the disk or
-- persist its objects in SavedVariables: without the runtime's bridge, stock data only.
local PatchData = {}
local snapshot = { schema = 2, revision = "absent", collections = {}, categories = {}, objects = {} }
local byFile, bySource, categories = {}, {}, {}

local function text(value)
    if type(value) ~= "string" then return nil end
    value = value:gsub("[%c|]", ""):gsub("^%s+", ""):gsub("%s+$", "")
    return value ~= "" and value or nil
end
local function integer(value)
    value = tonumber(value)
    return value and value > 0 and value < math.huge and value == math.floor(value) and value or nil
end

-- Older patch manifests advertised a collection as both a collection and a
-- same-named category. Keep its members in the collection, but let their normal
-- asset type determine their catalogue category. A genuinely separate patch
-- category remains available, even when some of its objects join a collection.
local function removeCollectionOnlyCategories()
    local collectionIdsByName, membersByCategory = {}, {}
    for _, collection in ipairs(snapshot.collections) do
        local name = collection.displayName:lower()
        local ids = collectionIdsByName[name]
        if not ids then ids = {}; collectionIdsByName[name] = ids end
        ids[#ids + 1] = collection.id
    end
    for _, object in ipairs(snapshot.objects) do
        if object.categoryId then
            local members = membersByCategory[object.categoryId]
            if not members then members = {}; membersByCategory[object.categoryId] = members end
            members[#members + 1] = object
        end
    end
    local redundant = {}
    for _, category in ipairs(snapshot.categories) do
        local members = membersByCategory[category.id]
        local collectionIds = collectionIdsByName[category.displayName:lower()]
        if members and collectionIds then
            for _, collectionId in ipairs(collectionIds) do
                local allMembersInCollection = true
                for _, object in ipairs(members) do
                    local found = false
                    for _, id in ipairs(object.collectionIds) do
                        if id == collectionId then found = true; break end
                    end
                    if not found then allMembersInCollection = false; break end
                end
                if allMembersInCollection then redundant[category.id] = true; break end
            end
        end
    end
    if not next(redundant) then return end
    for i = #snapshot.categories, 1, -1 do
        if redundant[snapshot.categories[i].id] then
            categories[snapshot.categories[i].id] = nil
            table.remove(snapshot.categories, i)
        end
    end
    for _, object in ipairs(snapshot.objects) do
        if redundant[object.categoryId] then object.categoryId = nil end
    end
end

-- Four aggregate collections describe what a model is, so they fold into the built-in
-- categories: their rows never reach Collections and their objects take a pinned category.
-- Identity is the resolved aggregate ID; another patch's collection of the same name is
-- namespaced differently and stays a collection. Earlier rows win an overlap (sidebar order).
local FOLDED_COLLECTIONS = {
    { id = "epsilon.collection.spellfx.gameobjects", cat = "spells" },
    { id = "epsilon.collection.weapons.gameobjects", cat = "weapon" },
    { id = "epsilon.collection.armor.gameobjects", cat = "armor" },
    { id = "epsilon.collection.creatures.gameobjects", cat = "creature" },
}
-- On a folded object an expansion collection only dates it for the Expansion filter, which reads
-- the native snapshot (Expansions.lua). It does not put the object in that collection here.
local EXPANSION_COLLECTIONS = { ["epsilon.collection.10dg.gameobjects"] = true }
local foldRank = {}
for rank, row in ipairs(FOLDED_COLLECTIONS) do foldRank[row.id] = rank end
local function foldCollections()
    for i = #snapshot.collections, 1, -1 do
        if foldRank[snapshot.collections[i].id] then table.remove(snapshot.collections, i) end
    end
    local tagOnly, members = {}, {}
    for _, object in ipairs(snapshot.objects) do
        local best
        for i = #object.collectionIds, 1, -1 do
            local rank = foldRank[object.collectionIds[i]]
            if rank then
                if not best or rank < best then best = rank end
                table.remove(object.collectionIds, i)
            end
        end
        -- A separate patch category is the author's explicit choice and stays.
        if best and not object.categoryId then
            object.foldedCategory = FOLDED_COLLECTIONS[best].cat
            for i = #object.collectionIds, 1, -1 do
                local id = object.collectionIds[i]
                if EXPANSION_COLLECTIONS[id] then
                    tagOnly[id] = true
                    table.remove(object.collectionIds, i)
                end
            end
        end
        for _, id in ipairs(object.collectionIds) do members[id] = true end
    end
    -- A collection only folded objects were tagged with would be an empty row in Collections.
    for i = #snapshot.collections, 1, -1 do
        local id = snapshot.collections[i].id
        if tagOnly[id] and not members[id] then table.remove(snapshot.collections, i) end
    end
end
local bridge = type(C_Epsilon) == "table" and C_Epsilon.PatchCatalogue_GetSnapshot
if type(bridge) == "function" then
    local ok, value = pcall(bridge)
    if ok and type(value) == "table" and value.schema == 2 and text(value.revision)
        and type(value.objects) == "table" then
        snapshot.revision = value.revision
        local collections = {}
        for _, row in ipairs(type(value.collections) == "table" and value.collections or {}) do
            local id = type(row) == "table" and text(row.id)
            local name = type(row) == "table" and text(row.displayName)
            if id and name and not collections[id] then
                collections[id] = true
                snapshot.collections[#snapshot.collections + 1] = { id = id, displayName = name }
            end
        end
        for _, row in ipairs(type(value.categories) == "table" and value.categories or {}) do
            local id = type(row) == "table" and text(row.id)
            local name = type(row) == "table" and text(row.displayName)
            if id and name and not categories[id] then
                local workspace = row.workspace
                if workspace ~= "tiles" and workspace ~= "misc" then workspace = "catalogue" end
                local order = tonumber(row.order)
                if not order or order ~= order or math.abs(order) == math.huge then order = 100 end
                local category = { id = id, displayName = name, workspace = workspace, order = order }
                categories[id] = category
                snapshot.categories[#snapshot.categories + 1] = category
            end
        end
        for _, row in ipairs(value.objects) do
            local fid = type(row) == "table" and integer(row.fileDataID)
            if fid and not byFile[fid] then
                local assetType = row.assetType
                if assetType ~= "wmo" and assetType ~= "m2" then assetType = nil end
                local object = { fileDataID = fid, displayName = text(row.displayName),
                    categoryId = categories[row.categoryId] and row.categoryId or nil,
                    assetType = assetType, sourceFileDataID = integer(row.sourceFileDataID),
                    collectionIds = {}, dyeChannels = {} }
                local seen = {}
                for _, id in ipairs(type(row.collectionIds) == "table" and row.collectionIds or {}) do
                    if collections[id] and not seen[id] then
                        seen[id] = true
                        object.collectionIds[#object.collectionIds + 1] = id
                    end
                end
                seen = {}
                for _, channel in ipairs(type(row.dyeChannels) == "table" and row.dyeChannels or {}) do
                    local number = type(channel) == "table" and tonumber(channel.channel)
                    local order = type(channel) == "table" and tonumber(channel.orderIndex)
                    if number and number >= 0 and number <= 2 and number == math.floor(number)
                        and not seen[number] and order and math.abs(order) < math.huge
                        and order == math.floor(order) then
                        seen[number] = true
                        object.dyeChannels[#object.dyeChannels + 1] = { channel = number, orderIndex = order }
                    end
                end
                if #object.dyeChannels == 0 then object.dyeChannels = nil end
                byFile[fid] = object
                snapshot.objects[#snapshot.objects + 1] = object
                local source = object.sourceFileDataID
                if source then
                    -- A shared retail source can map to several replacements. It is not an
                    -- authority for channel order unless the mapping is unambiguous.
                    if bySource[source] ~= nil then bySource[source] = false else bySource[source] = object end
                end
            end
        end
        removeCollectionOnlyCategories()
        foldCollections()
    end
end

function PatchData.GetSnapshot() return snapshot end
function PatchData.GetRevision() return snapshot.revision end
function PatchData.GetObject(fileID) return byFile[tonumber(fileID)] end
function PatchData.GetDyeObject(fileID)
    fileID = tonumber(fileID)
    return byFile[fileID] or bySource[fileID] or nil
end
function PatchData.GetName(fileID)
    local object = byFile[tonumber(fileID)]
    return object and object.displayName
end
function PatchData.GetAssignment(fileID)
    local object = byFile[tonumber(fileID)]
    if not object then return nil end
    if object.foldedCategory then return { cat = object.foldedCategory, pin = true, broken = false } end
    return { cat = object.categoryId or object.assetType, broken = false }
end
function PatchData.IsFoldedCollection(id) return foldRank[id] ~= nil end
Catalogue.Cat.PatchData = PatchData
