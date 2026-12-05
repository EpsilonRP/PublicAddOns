local ADDON, EditMode = ...
-- Durable reuse is available only with a generated profile that hashes this module and
-- every semantic input. Legacy native fallback hashes do not include the extracted modules
-- and cannot identify this semantic dependency closure.
local Identity = {}
local function digest(value)
    return type(value) == "string" and #value == 64 and value:match("^[0-9a-f]+$") ~= nil
end
function Identity.IsAvailable()
    local identity = EditMode.CatalogueIdentity
    return type(identity) == "table" and identity.contract == "catalogue-semantics-v1"
        and digest(identity.baselineHash) and digest(identity.topologyCodeHash)
end

-- Classification also depends on the live personal overrides, ordered name rules and
-- patch revision below. Collections and learned visibility are separate runtime overlays.
function Identity.Signature()
    local catalogue = EditMode.db and EditMode.db.catalogue or {}
    -- v5: classification no longer carries a per-object preview switch (flag bit 4).
    -- v6: Blizzard models take their category from the listfile table, not their object list name.
    local parts = { "classifier-view-v6\n" }
    if not Identity.IsAvailable() then return nil end
    local identity = EditMode.CatalogueIdentity
    parts[#parts + 1] = "B" .. identity.baselineHash .. "\n"
    local function field(value)
        if value == nil then return "-:" end
        value = tostring(value)
        return tostring(#value) .. ":" .. value
    end
    local function tri(value)
        if value == nil then return "n" end
        return value and "t" or "f"
    end
    local objectIDs = {}
    for fileid, entry in pairs(type(catalogue.overrides) == "table" and catalogue.overrides or {}) do
        if type(fileid) == "number" and fileid > 0 and fileid % 1 == 0 and type(entry) == "table" then
            objectIDs[#objectIDs + 1] = fileid
        end
    end
    table.sort(objectIDs)
    for i = 1, #objectIDs do
        local fileid = objectIDs[i]
        local entry = catalogue.overrides[fileid]
        parts[#parts + 1] = "O" .. tostring(fileid) .. "|" .. field(entry.cat) .. "|"
            .. field(entry.sub) .. "|" .. tri(entry.broken) .. "\n"
    end
    local paths = {}
    for path, entry in pairs(type(catalogue.folderOverrides) == "table"
        and catalogue.folderOverrides or {}) do
        if type(path) == "string" and type(entry) == "table" then paths[#paths + 1] = path end
    end
    table.sort(paths)
    for i = 1, #paths do
        local path = paths[i]
        local entry = catalogue.folderOverrides[path]
        parts[#parts + 1] = "F" .. field(path) .. "|" .. field(entry.cat) .. "|"
            .. field(entry.sub) .. "\n"
    end

    -- Folder placement, names and Blizzard categories come from the generated listfile table.
    -- Its generator supplies a semantic payload digest, avoiding an O(N) hash of the Lua arrays
    -- on every reload while still invalidating a changed table.
    local listfile = EditMode.Cat and EditMode.Cat.ListfileIndex
    local pathFingerprint = listfile and listfile.fingerprint
    if type(pathFingerprint) ~= "string" or #pathFingerprint ~= 64 then return nil end
    parts[#parts + 1] = "L" .. pathFingerprint .. "\n"
    local patch = EditMode.Cat and EditMode.Cat.PatchData
    local patchRevision = field(patch and patch.GetRevision() or "absent")
    parts[#parts + 1] = "PATCH:" .. patchRevision .. "\n"
    -- Friendly replacement names can alter the virtual group of a pathless custom model.
    -- Their metadata revision therefore belongs to topology as well as classification.
    local okTopology, topologyHash = pcall(EpsilonEditMode_CatalogueCacheHashView,
        "folder-topology-v3:" .. pathFingerprint .. ":" .. identity.topologyCodeHash .. ":" .. patchRevision)
    if not okTopology or type(topologyHash) ~= "string" or #topologyHash ~= 64 then return nil end

    -- GetRules is deliberately a live API. Its order is semantically significant for equal-priority
    -- candidates and the first matching tile subtype, so encode every effective rule in order. Refuse native reuse for malformed dynamic
    -- values instead of producing an unstable identity from tostring(table/function).
    local assignments = EditMode.Cat and EditMode.Cat.Assignments
    local rulesOk, rules = false, nil
    if assignments and type(assignments.GetRules) == "function" then
        rulesOk, rules = pcall(assignments.GetRules)
    end
    if not rulesOk or type(rules) ~= "table" then return nil end
    local function ruleField(value)
        if value == nil then return "n:" end
        if type(value) ~= "string" then return nil end
        return "s" .. tostring(#value) .. ":" .. value
    end
    for i = 1, #rules do
        local rule = rules[i]
        if type(rule) ~= "table" then return nil end
        local pattern, cat, sub = ruleField(rule.pattern), ruleField(rule.cat), ruleField(rule.sub)
        if not pattern or not cat or not sub then return nil end
        parts[#parts + 1] = "R" .. tostring(i) .. "|" .. pattern .. "|" .. cat .. "|" .. sub .. "\n"
    end
    local ok, hash = pcall(EpsilonEditMode_CatalogueCacheHashView, table.concat(parts))
    if not ok or type(hash) ~= "string" or #hash ~= 64 then return nil end
    return hash, topologyHash
end

EditMode.Cat.CacheIdentity = Identity
