-- ===========================================================================
--  Core/ImportExport.lua — pure serialize / deserialize
--
--  Export = LibSerialize -> LibDeflate -> base64 of a full ensemble snapshot.
--  Import = base64 -> LibDeflate -> LibSerialize -> ensemble data table.
--  No frame access, no C_Ensemble calls.
-- ===========================================================================

local _, EpsilonEnsembles = ...

local LibSerialize = LibStub:GetLibrary("LibSerialize")
local LibDeflate   = LibStub:GetLibrary("LibDeflate")

local ImportExport = {}
EpsilonEnsembles.Core = EpsilonEnsembles.Core or {}
EpsilonEnsembles.Core.ImportExport = ImportExport

--------------------------------------------------------------------------
-- base64 encode/decode (URL-safe variant not needed; printable ASCII only).
--------------------------------------------------------------------------
local b64chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function b64encode(data)
    local out = {}
    for i = 1, #data, 3 do
        local a = data:byte(i) or 0
        local b = data:byte(i + 1) or 0
        local c = data:byte(i + 2) or 0
        local n = a * 65536 + b * 256 + c
        local c1 = math.floor(n / 262144) % 64 + 1
        local c2 = math.floor(n / 4096)   % 64 + 1
        local c3 = math.floor(n / 64)     % 64 + 1
        local c4 = n % 64 + 1
        out[#out + 1] = b64chars:sub(c1, c1)
        out[#out + 1] = b64chars:sub(c2, c2)
        out[#out + 1] = b64chars:sub(c3, c3)
        out[#out + 1] = b64chars:sub(c4, c4)
    end
    local s = table.concat(out)
    local pad = #data % 3
    if pad == 1 then s = s:sub(1, -2) .. "==" end
    if pad == 2 then s = s:sub(1, -1) .. "="  end
    return s
end

local b64lookup = {}
for i = 1, #b64chars do b64lookup[b64chars:byte(i)] = i - 1 end

local function b64decode(str)
    str = str:gsub("=+$", "")
    local out = {}
    for i = 1, #str, 4 do
        local a = b64lookup[str:byte(i)] or 0
        local b = b64lookup[str:byte(i + 1)] or 0
        local c = b64lookup[str:byte(i + 2)] or 0
        local d = b64lookup[str:byte(i + 3)] or 0
        local n = a * 262144 + b * 4096 + c * 64 + d
        out[#out + 1] = string.char(math.floor(n / 65536) % 256)
        if str:byte(i + 2) then out[#out + 1] = string.char(math.floor(n / 256) % 256) end
        if str:byte(i + 3) then out[#out + 1] = string.char(n % 256) end
    end
    return table.concat(out)
end

--------------------------------------------------------------------------
-- Export a full ensemble snapshot to a printable string.
-- @param ensembleData EnsembleData
-- @return string  base64-encoded compressed payload
--------------------------------------------------------------------------
function ImportExport.Export(ensembleData)
    if not ensembleData then return nil end
    local serialized = LibSerialize:Serialize(ensembleData)
    local compressed  = LibDeflate:CompressDeflate(serialized)
    return b64encode(compressed)
end

--------------------------------------------------------------------------
-- Import a payload string back to an ensemble data table.
-- @param payload string  base64-encoded compressed payload
-- @return EnsembleData|nil, string|nil  data, error
--------------------------------------------------------------------------
function ImportExport.Import(payload)
    if not payload or payload == "" then return nil, "empty payload" end
    local ok, compressed = pcall(b64decode, payload)
    if not ok or not compressed then return nil, "invalid base64" end
    local serialized = LibDeflate:DecompressDeflate(compressed)
    if not serialized then return nil, "decompress failed" end
    local success, data = LibSerialize:Deserialize(serialized)
    if not success then return nil, "deserialize failed" end
    return data
end
