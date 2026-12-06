local _, EditMode = ...
local Records = {}
EditMode.ObjectRecords = Records

local function convert(value)
    if not value:match("^%d+$") then return nil end
    value = value:gsub("^0+", "")
    if value == "" then return "0" end
    if #value > 20 or (#value == 20 and value > "18446744073709551615") then return nil end
    return value
end
-- Every rebinding and identity-cache store of a large selection checks its members' spawns, so
-- the answers for recent strings are kept: two generations of at most 8,192. A full generation
-- becomes the previous one, and an answer found there moves to the current one, so a pass over
-- a saved group of up to about 16,000 members finds every answer again on its next pass.
local DECIMAL_GENERATION = 8192
local known, previous, knownCount = {}, {}, 0
local function decimal(value)
    if type(value) ~= "string" then return nil end
    local held = known[value]
    if held ~= nil then return held or nil end
    held = previous[value]
    if held == nil then held = convert(value) or false end
    if knownCount >= DECIMAL_GENERATION then previous, known, knownCount = known, {}, 0 end
    known[value], knownCount = held, knownCount + 1
    return held or nil
end
Records.Decimal = decimal

local function finite(value)
    value = tonumber(value)
    if not value or value ~= value or value == math.huge or value == -math.huge then return nil end
    return value
end

function Records.Words(value)
    value = decimal(value)
    if not value then return nil end
    -- Up to 15 digits is below 2^53, so the number converts exactly.
    if #value <= 15 then
        local n = tonumber(value)
        return n % 4294967296, math.floor(n / 4294967296)
    end
    local low, high = 0, 0
    for i = 1, #value do
        local nextLow = low * 10 + tonumber(value:sub(i, i))
        high = high * 10 + math.floor(nextLow / 4294967296)
        low = nextLow % 4294967296
    end
    return low, high
end

local function senderName(value)
    if type(value) ~= "string" then return nil end
    return value:gsub("%s", ""):lower()
end

function Records.TrustedSender(channel, sender, playerName, fullName)
    if channel ~= "WHISPER" then return false end
    sender = senderName(sender)
    return sender ~= nil and (sender == senderName(playerName) or sender == senderName(fullName))
end

-- Existing Epsilon object records have no wire context or request ID. Capture provenance here;
-- callers must join observations to a correlated operation or exact client GUID before binding.
-- Their text rounds the pose to six significant digits (rounded): it may be shown, but only an
-- exact object service record may become an edit or history baseline.
function Records.Parse(prefix, message, context, receivedAt)
    if prefix ~= "EPSILON_OBJ_SEL" and prefix ~= "EPSILON_OBJ_INFO" then return nil end
    if type(message) ~= "string" or message == "" or #message > 8192 then return nil end
    local raw = {}
    for field in (message .. string.char(31)):gmatch("(.-)" .. string.char(31)) do
        raw[#raw + 1] = field
        if #raw > 64 then return nil end
    end
    local spawn, entry = decimal(raw[1]), finite(raw[2])
    local x, y, z = finite(raw[5]), finite(raw[6]), finite(raw[7])
    if not spawn or spawn == "0" or not entry or not x or not y or not z then return nil end
    local lowLo, lowHi = Records.Words(raw[22])
    local highLo, highHi = Records.Words(raw[23])
    return {
        spawn = spawn, entry = entry, name = raw[3], fileID = finite(raw[4]),
        x = x, y = y, z = z, rx = finite(raw[9]), ry = finite(raw[10]), rz = finite(raw[11]),
        groupLeader = decimal(raw[19]),
        scale = finite(raw[18]), objType = finite(raw[20]), raw = raw,
        guid = lowLo and highLo and { lowLo, lowHi, highLo, highHi } or nil,
        context = context, receivedAt = receivedAt, source = prefix, rounded = true,
    }
end

-- The name the Catalogue shows for a model: its patch label, its community listfile file name, else
-- its object list name, written as the Catalogue writes it (lower case, no folder or extension).
-- A model the Catalogue can't name, or no model, keeps name. Answers are kept per model.
local shown, shownCount = {}, 0
function Records.ShownName(fileID, name)
    fileID = tonumber(fileID)
    if not fileID or fileID <= 0 then return name end
    local held = shown[fileID]
    if held then return held end
    local cat = EditMode.Cat
    local data, cell = cat and cat.Data, cat and cat.Cell
    if not (data and data.GetNameByFileID and cell and cell.ShortName) then return name end
    local ok, found = pcall(data.GetNameByFileID, fileID)
    if ok and type(found) == "string" and found ~= "" then ok, found = pcall(cell.ShortName, found) end
    if not ok or type(found) ~= "string" or found == "" then return name end
    if shownCount >= 4096 then shown, shownCount = {}, 0 end
    shown[fileID], shownCount = found, shownCount + 1
    return found
end

-- A world object's shown name from its record, a legacy record's raw fields or a deletion snapshot;
-- fallback when it carries no name.
function Records.Name(record, fallback)
    if type(record) ~= "table" then return fallback end
    local name, fileID = record.name, record.fileID
    if name == nil and fileID == nil then name, fileID = record[3], record[4] end
    if type(name) ~= "string" or name == "" then name = fallback end
    return Records.ShownName(fileID, name)
end

-- FileDataIDs of the models whose Catalogue name holds text (any case) where their object list name
-- may not: the listfile file names that object list names leave out, and patch labels. The runtime
-- matches object list names itself. The last answer is kept.
local named = {}
function Records.NamedFiles(text)
    text = tostring(text or ""):match("^%s*(.-)%s*$"):lower()
    if text == "" then return {} end
    local cat = EditMode.Cat
    local listfile, patch = cat and cat.Listfile, cat and cat.PatchData
    local fids, names
    if listfile and listfile.SearchNames then fids, names = listfile.SearchNames() end
    local revision = patch and patch.GetRevision and patch.GetRevision()
    if named.text == text and named.names == names and named.revision == revision and named.list then return named.list end
    local list, seen = {}, {}
    for at = 1, names and #names or 0 do
        local fileID = fids[at]
        if not seen[fileID] and names[at]:find(text, 1, true) then seen[fileID] = true; list[#list + 1] = fileID end
    end
    local snapshot = patch and patch.GetSnapshot and patch.GetSnapshot()
    for _, object in ipairs(type(snapshot) == "table" and snapshot.objects or {}) do
        local fileID, label = object.fileDataID, object.displayName
        if fileID and not seen[fileID] and type(label) == "string" and label:lower():find(text, 1, true) then
            seen[fileID] = true; list[#list + 1] = fileID
        end
    end
    named = { text = text, names = names, revision = revision, list = list }
    return list
end

function Records.SameGuid(a, b)
    return a and b and a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4]
end
