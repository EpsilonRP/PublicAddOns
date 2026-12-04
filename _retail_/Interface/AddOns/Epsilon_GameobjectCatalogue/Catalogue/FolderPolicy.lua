local ADDON, EditMode = ...
-- Deterministic folder placement and asset identity. Scheduling, native publication and
-- collection updates live in Folders.lua. The packager hashes this module and its inputs.
local Policy = {}

-- PATH SOURCE (v3). Two thirds of GODI names are BARE FILENAMES ("lionstatue.m2"), so a tree
-- built from names alone filed most of the corpus under (unfiled). The listfile table (Listfile.lua,
-- keyed by fileid) supplies the real directory for every record the listfile knows; the name's own
-- path is the fallback for Epsilon customs the listfile has never heard of, and only a record with
-- neither is genuinely unfiled.
local function DirForFileID(fid)
    local L = EditMode.Cat.Listfile
    return L and fid and L.Dir(fid) or nil
end

-- Pure record-to-folder resolver shared with classification. It does not require the lazy tree
-- to be built, so persisted folder assignments already apply during the initial data pass.
-- The listfile is authoritative; a path embedded in an Epsilon custom's GODI name is the fallback.
function Policy.PathForFile(fid, searchName)
    local dir = DirForFileID(tonumber(fid))
    if dir and dir ~= "" then return dir .. "/" end
    if type(searchName) ~= "string" or searchName == "" then return nil end
    local normalized = searchName:lower():gsub("\\", "/")
    return normalized:match("^(.*[/])[^/]*$")
end

-- Directory (no trailing slash) the tree files one record under, or nil for a pathless record.
-- Pass the record's stored object-list name (Data.GetStoredSearchName, the name Classifier gives
-- PathForFile), not its display name. Patch labels are bare file names ("10xp_tree01.m2"), so
-- the label sent every patch object that the listfile table predates, such as the Dragonflight port, to
-- Epsilon/Misc instead of the folder the object list gives it
-- ("world/expansion09/doodads/exterior/10xp_tree01.m2").
function Policy.DirForRecord(fid, objectName)
    local path = Policy.PathForFile(fid, objectName)
    if not path or path == "/" then return nil end
    return path:sub(1, -2)
end

-- GODI exposes a friendly display name, not an asset path. Most rows happen to keep their
-- extension, but named Blizzard templates such as "Bed Roll" and "Fel FX" do not. The listfile
-- table knows the real file, and so the real type, by FileDataID.
function Policy.AssetTypeForFile(fid, searchName)
    local P = EditMode.Cat.PatchData
    local object = P and P.GetObject(fid)
    if object and object.assetType then return object.assetType end
    local normalized = type(searchName) == "string" and searchName:lower():gsub("[%s%c]+$", "") or ""
    if normalized:sub(-4) == ".wmo" then return "wmo" end
    if normalized:sub(-3) == ".m2" or normalized:sub(-4) == ".mdx" then return "m2" end

    local L = EditMode.Cat.Listfile
    local wmo = L and L.IsWmo(fid)
    if wmo == nil then return nil end
    return wmo and "wmo" or "m2"
end

-- A pathless record has no prefix a search could be scoped BY, so the unfiled bucket takes a
-- path no real (lowered, slash-separated) name can ever start with: a search inside it matches
-- nothing, which is honest -- the alternative, the empty prefix, silently searches the whole
-- corpus while claiming to search one folder.
local UNFILED_NAME = "Epsilon"
local UNFILED_PATH = "\1unfiled/"
local UNFILED_KEY  = "\1unfiled"   -- map key, not a segment: a real "(unfiled)" folder is
                                   -- a legal segment name and must not collide with this one
local MISC_NAME    = "Misc"
local MISC_KEY     = "\1misc"      -- cannot collide with a real eps_misc_* prefix
local EPSILON_MIN_GROUP = 4         -- groups with 1-3 records are folded into Misc

-- The node IS the folder entry Grid/Cell switch on (`folder = true`): a parallel entry table
-- per node would double the allocation count of a 20k-folder tree to carry the same four
-- fields the node already has.
local function NewNode(state, name, path, unfiled, parent)
    local n = {
        folder  = true,
        name    = name,
        path    = path,
        parent  = parent,
        subs    = {},
        files   = {},
        total   = 0,
        cnt     = {},          -- [catKey] = recursive file count, for the category lens
        visibleTotal = 0,      -- global collection-hides applied; taxonomy ALL subtracts later
        visibleCnt = {},       -- same visibility, keyed like cnt
        collectedVisible = 0, -- union of collected files minus the globally-hidden union
        collectionCnt = {},   -- effective (descendant-inclusive) membership; hides bypassed
        unfiled = unfiled or nil,
    }
    state.index[path] = n
    return n
end

local function UnfiledNode(state)
    local root = state.root
    local u = root.subs[UNFILED_KEY]
    if not u then
        u = NewNode(state, UNFILED_NAME, UNFILED_PATH, true, root)
        root.subs[UNFILED_KEY] = u
    end
    return u
end

-- Epsilon custom models generally use eps_<pack>_<object>. The pack becomes a virtual child
-- folder; names with no distinct object component (eps_chair), non-eps names, and malformed
-- prefixes share Misc. Search names are already lower-cased and stripped of trailing metadata.
local function EpsilonGroup(sn)
    if type(sn) == "string" then
        local stem = sn:gsub("%.[^%.]+$", "")
        local group, object = stem:match("^eps_([^_]+)_(.+)$")
        if group and group ~= "" and object and object ~= "" then
            if group == "misc" then return MISC_NAME, true end
            return group, false
        end
    end
    return MISC_NAME, true
end

local function EpsilonGroupNode(state, parent, sn)
    local name, misc = EpsilonGroup(sn)
    local key = misc and MISC_KEY or name
    local child = parent.subs[key]
    if not child then
        local segment = misc and "misc" or name
        child = NewNode(state, name, UNFILED_PATH .. segment .. "/", nil, parent)
        child.epsilonVirtual = true
        child.misc = misc or nil
        child.displayPath = UNFILED_NAME .. "/" .. name .. "/"
        parent.subs[key] = child
    end
    return child
end

-- One record into the tree. `total` is incremented on every node the path passes through, so
-- it is the RECURSIVE file count without a second pass; `files` only ever takes the leaf.
-- `dirs` is the directory string (no trailing slash) when the listfile resolved one; otherwise the
-- walk falls back to the path embedded in `sn`. k1/k2 are the record's category keys.
local function Bump(node, k1, k2, globallyVisible, collectedVisible, collectionIDs)
    node.total = node.total + 1
    local c = node.cnt
    if k1 then c[k1] = (c[k1] or 0) + 1 end
    if k2 then c[k2] = (c[k2] or 0) + 1 end

    if globallyVisible then
        node.visibleTotal = node.visibleTotal + 1
        local visible = node.visibleCnt
        if k1 then visible[k1] = (visible[k1] or 0) + 1 end
        if k2 then visible[k2] = (visible[k2] or 0) + 1 end
    end
    if collectedVisible then node.collectedVisible = node.collectedVisible + 1 end
    if collectionIDs then
        local counts = node.collectionCnt
        for id in pairs(collectionIDs) do counts[id] = (counts[id] or 0) + 1 end
    end
end

function Policy.Place(state, i, sn, dir, k1, k2, globallyVisible, collectedVisible, collectionIDs)
    local root, dirOfRecord = state.root, state.paths
    Bump(root, k1, k2, globallyVisible, collectedVisible, collectionIDs)
    local walk = dir and (dir .. "/") or sn
    if type(walk) ~= "string" or walk == "" or not walk:find("/", 1, true) then
        local u = UnfiledNode(state)
        Bump(u, k1, k2, globallyVisible, collectedVisible, collectionIDs)
        local child = EpsilonGroupNode(state, u, sn)
        Bump(child, k1, k2, globallyVisible, collectedVisible, collectionIDs)
        child.files[#child.files + 1] = i
        dirOfRecord[i] = child.path
        return
    end
    local node, pos = root, 1
    while true do
        local s = walk:find("/", pos, true)
        if not s then break end
        -- An empty segment ("a//b") is kept as a segment rather than skipped: node.path must
        -- stay an EXACT prefix of every name underneath it or the scoped search below it
        -- silently matches nothing.
        local seg = walk:sub(pos, s - 1)
        local child = node.subs[seg]
        if not child then
            child = NewNode(state, seg, node.path .. seg .. "/", nil, node)
            node.subs[seg] = child
        end
        Bump(child, k1, k2, globallyVisible, collectedVisible, collectionIDs)
        node, pos = child, s + 1
    end
    node.files[#node.files + 1] = i
    dirOfRecord[i] = node.path
end

function Policy.FoldSmallGroups(state, yield)
    local root, index, dirOfRecord = state.root, state.index, state.paths
    local parent = root and root.subs[UNFILED_KEY]
    if not parent then return end
    local small = {}
    for key, child in pairs(parent.subs) do
        if key ~= MISC_KEY and (child.total or 0) < EPSILON_MIN_GROUP then
            small[#small + 1] = { key = key, node = child }
        end
        yield()
    end
    if #small == 0 then return end

    local misc = EpsilonGroupNode(state, parent, nil)
    for i = 1, #small do
        local item, child = small[i], small[i].node
        for k, v in pairs(child.cnt) do misc.cnt[k] = (misc.cnt[k] or 0) + v end
        for k, v in pairs(child.visibleCnt) do
            misc.visibleCnt[k] = (misc.visibleCnt[k] or 0) + v
        end
        for id, v in pairs(child.collectionCnt) do
            misc.collectionCnt[id] = (misc.collectionCnt[id] or 0) + v
        end
        misc.total = misc.total + (child.total or 0)
        misc.visibleTotal = misc.visibleTotal + (child.visibleTotal or 0)
        misc.collectedVisible = misc.collectedVisible + (child.collectedVisible or 0)
        for j = 1, #child.files do
            local r = child.files[j]
            misc.files[#misc.files + 1] = r
            dirOfRecord[r] = misc.path
            yield()
        end
        parent.subs[item.key] = nil
        index[child.path] = nil
        yield()
    end
    return misc
end

function Policy.NewTree()
    local state = { index = {}, paths = {} }
    state.root = NewNode(state, "File Folders", "", nil, nil)
    return state
end

Policy.DirForFileID = DirForFileID
EditMode.Cat.FolderPolicy = Policy
