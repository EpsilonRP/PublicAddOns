local ADDON, Catalogue = ...
local Results = {}
local PAGE_SIZE, PAGE_LIMIT = 64, 4

function Results.Count(value)
    return type(value) == "table" and (value.nativeQuery and value.count or #value) or 0
end

function Results.Native(handle, count)
    local D = Catalogue.Cat.Data
    local result = { nativeQuery = true, handle = handle, count = count, pages = {}, slots = {}, nextSlot = 1,
        dataGeneration = D and D.GetGeneration and D.GetGeneration() }
    return setmetatable(result, { __index = function(self, position)
        if type(position) ~= "number" or position ~= math.floor(position) or position < 1
            or position > self.count or not self.handle then return nil end
        local data = Catalogue.Cat.Data
        if data and data.GetGeneration and self.dataGeneration ~= data.GetGeneration() then return nil end
        local first = math.floor((position - 1) / PAGE_SIZE) * PAGE_SIZE + 1
        local page = self.pages[first]
        if not page then
            page = {}
            local expected = math.min(PAGE_SIZE, self.count - first + 1)
            local ok, received = pcall(EpsilonEditMode_CatalogueQueryRead, self.handle, first, expected, page)
            if not ok or tonumber(received) ~= expected then return nil end
            for i = 1, expected do
                if type(page[i]) ~= "number" or page[i] < 1 or page[i] ~= math.floor(page[i]) then return nil end
            end
            local old = self.slots[self.nextSlot]
            if old then self.pages[old] = nil end
            self.pages[first], self.slots[self.nextSlot] = page, first
            self.nextSlot = self.nextSlot % PAGE_LIMIT + 1
        end
        return page[position - first + 1]
    end })
end

function Results.Release(result)
    if type(result) == "table" and result.nativeQuery and result.handle then
        pcall(EpsilonEditMode_CatalogueQueryRelease, result.handle)
        result.handle, result.pages = nil, {}
    end
end

function Results.Patch(previous, remove, add)
    if not previous.nativeQuery or #remove > 512 or #add > 512 then return nil end
    local ok, handle, count = pcall(EpsilonEditMode_CatalogueQueryPatch, previous.handle, remove, #remove, add, #add)
    if ok and type(handle) == "number" and handle > 0 and type(count) == "number" and count >= 0 then
        return Results.Native(handle, count)
    end
end

-- The 9.2.7 fixed-extent ScrollBox consumes GetSize, Find, FindIndex and ranged
-- Enumerate. Weak descriptor values retain identity while a visible row owns one,
-- without allocating metadata for the rest of a 170k-record result.
function Results.Provider(count, columns)
    local provider = CreateDataProvider()
    local size = math.ceil(count / columns)
    local descriptors = setmetatable({}, { __mode = "v" })
    function provider:GetSize() return size end
    function provider:Find(index)
        if type(index) ~= "number" or index < 1 or index > size or index ~= math.floor(index) then return nil end
        local row = descriptors[index]
        if not row then
            row = { first = (index - 1) * columns + 1, queryRow = index, queryProvider = self }
            descriptors[index] = row
        end
        return row
    end
    function provider:FindIndex(row)
        if type(row) == "table" and row.queryProvider == self and self:Find(row.queryRow) == row then
            return row.queryRow, row
        end
    end
    function provider:Enumerate(first, last)
        local at = math.max(1, first or 1) - 1
        local stop = math.min(size, last or size)
        return function()
            at = at + 1
            if at <= stop then return at, self:Find(at) end
        end
    end
    return provider
end

Catalogue.Cat.QueryResults = Results
