local ADDON, EditMode = ...
-- Deterministic classification and normalization. Every implementation input is hashed
-- by the packager; corpus access, work budgets and cache publication stay in Data.lua.
local Classifier = {}
local Policy = assert(EditMode.Cat.FolderPolicy, "FolderPolicy must load before Classifier")
-- Bit 4 is retired: it was a per-object preview switch, and previews are no longer optional.
Classifier.FLAG_WMO, Classifier.FLAG_BLACKLIST, Classifier.FLAG_M2 = 1, 2, 8

-- Models that crash or garbage the client when rendered: they still list, but always as
-- icon cells -- SetModelByFileID is never called on them. Same set Epsilon_Viewer hides
-- outright (Epsilon_Viewer\main.lua:53-63); plain substring matches, no patterns.
local BLACKLIST = {
    "alphabet_caligo", "alphabet_futhark", "alphabet_mechanical",
    "alphabet_morpheus", "alphabet_romansd", "alphabet_suastornad", "collections_",
}

-- A name can only match a blacklist entry if it also contains that entry's first six
-- characters, so the overwhelmingly common miss costs two plain scans instead of seven.
-- Derived FROM the list, so extending BLACKLIST needs no second edit.
local BL_GATE = {}
do
    local seen = {}
    for i = 1, #BLACKLIST do
        local p = BLACKLIST[i]:sub(1, 6)
        if not seen[p] then seen[p] = true; BL_GATE[#BL_GATE + 1] = p end
    end
end

-- The shown name is a read-time overlay on the object list name: a patch collection's label
-- first, then the model's listfile file name in lower case ("lshoulder_challengemage_doodad.m2",
-- as Epsilon's object list writes file names), else nil and the caller keeps the object list
-- name (Epsilon's own models). Folder grouping and file order read SearchName, its lower-case
-- form. Classification still reads the object list name.
function Classifier.DisplayName(fileid)
    local P = EditMode.Cat and EditMode.Cat.PatchData
    local label = P and P.GetName(fileid)
    if label then return label end
    local L = EditMode.Cat and EditMode.Cat.Listfile
    local name = L and L.Name(fileid)
    return name and name:lower() or nil
end
function Classifier.SearchName(fileid, normalizedName)
    local P = EditMode.Cat and EditMode.Cat.PatchData
    local label = P and P.GetName(fileid)
    if label then return label end
    local L = EditMode.Cat and EditMode.Cat.Listfile
    local name = L and L.Name(fileid)
    if name then return name:lower() end
    return normalizedName
end

function Classifier.NormalizeName(name)
    return (name or ""):lower():gsub("%[.-%]", ""):gsub("[%s%c]+$", "")
end

-- treePath is an optional path from a tree for this same corpus. Cold builds leave it nil.
function Classifier.Classify(fileid, searchName, A, treePath)
    local cat, sub
    local ln = searchName or ""
    if A then
        local path
        if A.HasFolderOverrides and A.HasFolderOverrides() then
            path = treePath or Policy.PathForFile(fileid, ln)
        end
        cat, sub = A.Classify(fileid, ln, path)
    else
        cat, sub = "m2", nil
    end
    local f = 0
    local Fo = Policy
    local P = EditMode.Cat and EditMode.Cat.PatchData
    local object = P and P.GetObject(fileid)
    local assetType = object and object.assetType
        or (Fo and Fo.AssetTypeForFile and Fo.AssetTypeForFile(fileid, ln))
    if not assetType then
        if ln:sub(-4) == ".wmo" then assetType = "wmo"
        elseif ln:sub(-3) == ".m2" or ln:sub(-4) == ".mdx" then assetType = "m2" end
    end
    if assetType == "wmo" then f = f + Classifier.FLAG_WMO
    elseif assetType == "m2" then f = f + Classifier.FLAG_M2 end
    for g = 1, #BL_GATE do
        if ln:find(BL_GATE[g], 1, true) then
            -- One gate hit is enough: the inner loop checks the whole list, so no entry
            -- behind a different gate can be missed.
            for b = 1, #BLACKLIST do
                if ln:find(BLACKLIST[b], 1, true) then f = f + Classifier.FLAG_BLACKLIST; break end
            end
            break
        end
    end
    return cat, sub, f
end

EditMode.Cat.Classifier = Classifier
