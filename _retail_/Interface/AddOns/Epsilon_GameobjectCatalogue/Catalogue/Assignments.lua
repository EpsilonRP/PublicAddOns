local ADDON, EditMode = ...
-- Classification data layer: maintained name rules and baked curation, with compatibility
-- for historical per-record overrides in the catalogue SavedVariables.
--
-- Everything is keyed by FILEID -- stable per model, phase-independent, and shared by every
-- displayid that points at the same file (GODI hands out one row per displayid, so the same
-- model appears several times; an override must move all of them together). Never guid,
-- never index: indices shift on every content patch.

local Assignments = {}

local baked = EditMode.Cat.BakedAssignments or {}
local bakedObjects = type(baked.objects) == "table" and baked.objects or {}
local bakedFolders = type(baked.folders) == "table" and baked.folders or {}
local brokenExclusions = type(baked.brokenExclusions) == "table" and baked.brokenExclusions or {}

local function normalizeCategory(cat, sub)
    if cat == "items" then return sub == "armor" and "armor" or "weapon", nil end
    if cat == "tiles" then return (sub == "plane" or sub == "water") and sub or "tile", nil end
    return cat, sub
end
-- Lenses (Interactable) are marked assignable = false: no rule,
-- pin or personal assignment may ever place a model there.
local function assignable(T, cat)
    if not (T and cat) or cat == T.ALL then return false end
    if T.IsAssignable then return T.IsAssignable(cat) end
    -- Minimal facades may answer Get with a plain flag.
    local entry = T.Get and T.Get(cat)
    if type(entry) ~= "table" then return entry and true or false end
    return entry.assignable ~= false
end
-- An active replacement supplies the baseline below personal classification and pins.
-- An object of a patch collection folded into a category (PatchData) arrives pinned.
local function replacementEntry(fileid)
    local P = EditMode.Cat and EditMode.Cat.PatchData
    return P and P.GetAssignment(fileid)
end

-- A curated placement baked with pin = true is a hard assignment (a collection promoted to a
-- category): it outranks the active patch's own category, Broken and every name, folder or
-- identity signal. Only the building tile family ranks ahead of it.
local PIN_OBJECT_RANK, PIN_FOLDER_RANK = -20, -10
local function bakedBaseline(fileid)
    local e = bakedObjects[fileid]
    if e and e.pin and e.cat then return e end
    return replacementEntry(fileid) or e
end

-- RULES: matched against the lowered GODI name; category conflicts use sidebar order.
-- Within the Tiles family the first matching name rule supplies the subtype. DATA ONLY --
-- curating the taxonomy means editing this table and nothing else. Names are full listfile
-- paths, so a bare substring matches anywhere; "%.wmo$" is anchored to the extension, and a
-- rule starting with "^" is ALSO tried against the path's basename (most weapon/armor rules
-- describe file names like "1hsword...", which may or may not arrive with a path).
local RULES = {
    { pattern = "watertile",     cat = "water" },
    { pattern = "oceantile",     cat = "water" },
    { pattern = "laketile",      cat = "water" },
    { pattern = "buildingtile",  cat = "tile"  },
    { pattern = "buildingplane", cat = "plane" },
    -- Epsilon's dimension-named tiles ("100x100.m2", "1000x1000...", and the "200x200plane"
    -- helpers). USER RULING: the Planes category is STRICTLY "buildingplane" names -- the
    -- NxN pseudo-planes are not building planes and stay in the plain Tiles bucket.
    { pattern = "^%d+x%d+[%a_]*water", cat = "water" },
    { pattern = "^%d+x%d+",            cat = "tile"  },
    { pattern = "%.wmo$",        cat = "wmo"                  },

    -- Spell and particle effects are model assets too, but their top-level paths are a
    -- stronger catalogue signal than the generic M2 fallback.
    { pattern = "^spell[/\\]",          cat = "spells" },
    { pattern = "^particles[/\\]",      cat = "spells" },
    { pattern = "^creature[/\\]",       cat = "creature" },

    -- Armor & Weapons. PRIMARY SIGNAL (user-confirmed): the model's TOP-LEVEL folder --
    -- anything under "item/" is wearable/holdable kit (e.g. item/objectcomponents/weapon/
    -- axe_1h_ahnqiraj_d_01.m2, item/objectcomponents/head/helm_robe_pvpwarlock_b_04_drf.m2).
    -- Weapon-ish subfolders split to Weapons; every other item/ subfolder is Armor. The
    -- basename prefixes below remain as the net for records whose GODI name carries no path.
    -- Curate freely -- this block is the expected editing ground.
    { pattern = "^item[/\\].-[/\\]weapon[/\\]", cat = "weapon" },
    { pattern = "^item[/\\].-[/\\]shield[/\\]", cat = "weapon" },
    { pattern = "^item[/\\].-[/\\]ammo",        cat = "weapon" },
    { pattern = "^item[/\\].-[/\\]quiver",      cat = "weapon" },
    { pattern = "^item[/\\]",                   cat = "armor"  },
    { pattern = "^spells[/\\]",                 cat = "spells"                }, -- customs w/ pathed names
    { pattern = "objectcomponents[/\\]weapon", cat = "weapon" },
    { pattern = "objectcomponents[/\\]shield", cat = "weapon" },
    { pattern = "objectcomponents",            cat = "armor"  }, -- head/shoulder/cape/waist/...
    { pattern = "^collections_", cat = "armor"  }, -- armor-collection chest models
    { pattern = "^1h",           cat = "weapon" },
    { pattern = "^2h",           cat = "weapon" },
    { pattern = "^sword",        cat = "weapon" },
    { pattern = "^axe_",         cat = "weapon" },
    { pattern = "^mace_",        cat = "weapon" },
    { pattern = "^dagger",       cat = "weapon" },
    { pattern = "^polearm",      cat = "weapon" },
    { pattern = "^spear",        cat = "weapon" },
    { pattern = "^staff_",       cat = "weapon" },
    { pattern = "^bow_",         cat = "weapon" },
    { pattern = "^crossbow",     cat = "weapon" },
    { pattern = "^gun_",         cat = "weapon" },
    { pattern = "^rifle",        cat = "weapon" },
    { pattern = "^firearm",      cat = "weapon" },
    { pattern = "^wand_",        cat = "weapon" },
    { pattern = "^thrown",       cat = "weapon" },
    { pattern = "^shield",       cat = "weapon" },
    { pattern = "^offhand",      cat = "weapon" },
    { pattern = "^glaive",       cat = "weapon" },
    { pattern = "^glave",        cat = "weapon" },
    { pattern = "^knife",        cat = "weapon" },
    { pattern = "^scythe",       cat = "weapon" },
    { pattern = "^lance",        cat = "weapon" },
    { pattern = "^arrow",        cat = "weapon" },
    { pattern = "^bullet",       cat = "weapon" },
    { pattern = "^quiver",       cat = "weapon" },
    { pattern = "^%dsided",      cat = "weapon" }, -- "2sidedpickaxe..." et al
    { pattern = "pickaxe",       cat = "weapon" },
    { pattern = "^helm",         cat = "armor"  },
    { pattern = "^shoulder",     cat = "armor"  },
    { pattern = "^lshoulder",    cat = "armor"  },
    { pattern = "^rshoulder",    cat = "armor"  },
    { pattern = "^cape",         cat = "armor"  },
    { pattern = "^cloak",        cat = "armor"  },
    { pattern = "^belt",         cat = "armor"  },
    { pattern = "^buckle",       cat = "armor"  },

    -- fallthrough is DEFAULT_CAT; a patternless rule such as { cat = "m2" } makes it explicit
}
local DEFAULT_CAT = "m2"
local function isTileCategory(cat)
    return cat == "tile" or cat == "plane" or cat == "water" or cat == "tiles"
end

-- Classify runs once per record per build pass, so each rule is pre-tested for Lua
-- pattern magic: a magic-free pattern is matched with plain find, which is the same result
-- for far less work. Curators keep writing ordinary strings in RULES either way.
local rulePlain, ruleAnchored, ruleFirst, protectedTileRules = {}, {}, {}, {}
local ruleDispatch, ruleDispatchSize, allRuleIndices = {}, 0, {}
local function indexRules()
    rulePlain, ruleAnchored, ruleFirst, protectedTileRules = {}, {}, {}, {}
    ruleDispatch, ruleDispatchSize, allRuleIndices = {}, 0, {}
    for i = 1, #RULES do
        allRuleIndices[i] = i
        local p = RULES[i].pattern
        rulePlain[i]    = (type(p) == "string") and (p:find("[%^%$%(%)%%%.%[%]%*%+%-%?]") == nil)
        ruleAnchored[i] = (type(p) == "string") and p:sub(1, 1) == "^"
        -- Only a mandatory literal byte can exclude a rule. Pattern classes,
        -- captures and optional/repeated first bytes retain the general matcher.
        if ruleAnchored[i] then
            local first, modifier = p:sub(2, 2), p:sub(3, 3)
            if first ~= "" and not first:find("[%^%$%(%)%%%.%[%]%*%+%-%?]")
                and modifier ~= "*" and modifier ~= "-" and modifier ~= "?" then
                ruleFirst[i] = first:byte()
            end
        end
        -- Building Tiles live in a dedicated workspace and are hidden from Catalogue's All.
        -- Compile their handful of rules separately so a broad folder override can be checked
        -- after them without scanning the entire rule table twice for every record.
        if isTileCategory(RULES[i].cat) then
            protectedTileRules[#protectedTileRules + 1] = i
        end
    end
end
indexRules()

-- Preserve the original rule order, including equal-priority and Tiles ties.
-- A path rule can match either the full name or its basename. There are few
-- first-byte pairs in practice; cap the memo for arbitrary custom rule/name data.
local function rulesForName(name, base)
    local first, baseFirst = name:byte() or 0, base and base:byte() or 0
    local key = first * 256 + baseFirst
    local selected = ruleDispatch[key]
    if selected then return selected end
    if ruleDispatchSize >= 512 then return allRuleIndices end
    selected = {}
    for i = 1, #RULES do
        local required = ruleFirst[i]
        if not required or required == first or required == baseFirst then
            selected[#selected + 1] = i
        end
    end
    ruleDispatch[key] = selected
    ruleDispatchSize = ruleDispatchSize + 1
    return selected
end

local function ruleMatches(i, loweredName, base)
    local p = RULES[i].pattern
    if not p then return true end
    if rulePlain[i] then return loweredName:find(p, 1, true) ~= nil end
    return loweredName:find(p) ~= nil
        or (ruleAnchored[i] and base and base:find(p) ~= nil)
end

-- Persistence -----------------------------------------------------------------------------
-- Wiring bootstraps db.catalogue before any UI exists, but the data layer also runs from
-- slash probes, so every access nil-guards and only creates the subtable when writing.
local function overrides(create)
    local cat = EditMode.db and EditMode.db.catalogue
    if not cat then return nil end
    local o = cat.overrides
    if not o and create then o = {}; cat.overrides = o end
    return o
end

-- Folder assignments are deliberately separate from per-file overrides. A single persisted
-- path can govern an entire subtree (including future records added beneath it), while an
-- explicit file override remains the final curation decision for that one model.
local function folderOverrides(create)
    local cat = EditMode.db and EditMode.db.catalogue
    if not cat then return nil end
    local o = cat.folderOverrides
    if not o and create then o = {}; cat.folderOverrides = o end
    return o
end

local function normalizeFolderPath(path)
    if type(path) ~= "string" or path == "" then return nil end
    path = path:lower():gsub("\\", "/"):gsub("/+", "/"):gsub("^/", "")
    if path == "" then return nil end
    if path:sub(-1) ~= "/" then path = path .. "/" end
    return path
end

-- Nearest ancestor wins: assigning world/ establishes a broad default, while a later
-- assignment on world/expansion09/ can specialize that subtree without copying entries for
-- every model. The returned path is useful to UI/debug consumers that want to show inheritance.
local function inheritedEntryIn(source, path)
    path = type(source) == "table" and normalizeFolderPath(path) or nil
    while path do
        local e = source[path]
        if type(e) == "table" and e.cat then return e, path end
        local bare = path:sub(1, -2)
        local parent = bare:match("^(.*)/[^/]*$")
        path = parent and (parent .. "/") or nil
    end
    return nil, nil
end

local folderMemo, folderMemoSource, folderMemoSize = {}, nil, 0
local function inheritedFolderEntry(path)
    -- Personal folder assignments explicitly override the baked baseline, even when the
    -- baked match is a more specific descendant path.
    local source = folderOverrides(false)
    if source ~= folderMemoSource then folderMemo, folderMemoSize, folderMemoSource = {}, 0, source end
    local cached = path and folderMemo[path]
    if cached then return cached.entry or nil, cached.owner end
    local e, owner = inheritedEntryIn(source, path)
    if not e then e, owner = inheritedEntryIn(bakedFolders, path) end
    if type(path) == "string" then
        if folderMemoSize >= 32768 then folderMemo, folderMemoSize = {}, 0 end
        folderMemo[path] = { entry = e or false, owner = owner }
        folderMemoSize = folderMemoSize + 1
    end
    return e, owner
end

local function entryFor(fileid)
    local o = overrides(false)
    local personal = o and o[fileid]
    local baseline = bakedBaseline(fileid)
    if not personal or not baseline then return personal or baseline end
    local broken = personal.broken
    if broken == nil and personal.cat == "broken" then broken = true end
    if broken == nil then broken = baseline.broken end
    -- A legacy personal category replaces the curated one. A broken flag, including the
    -- legacy cat = "broken" form, does not.
    local keepPin = baseline.pin and (not personal.cat or personal.cat == "broken")
    local sub = baseline.sub
    if personal.cat and not keepPin then sub = personal.sub end
    return { cat = keepPin and baseline.cat or personal.cat or baseline.cat,
        sub = sub,
        broken = broken,
        pin = keepPin or nil }
end

local function fire(fileid, kind, folderPath)
    folderMemo, folderMemoSize = {}, 0
    -- nil fileid == bulk reclassify. `kind` lets Wiring distinguish a folder transaction from
    -- a rule-table rebuild, whose interim refresh semantics are intentionally different.
    EditMode.Cat.Fire("ASSIGNMENTS_CHANGED", fileid, kind, folderPath)
end

-- Sorted FileDataID sets (the Broken report, the projected decals): file identity, which no
-- name can contradict. Cooperative preparation builds membership maps once; the sorted arrays
-- remain usable before preparation completes.
local membershipSets = setmetatable({}, { __mode = "k" })
local function inSortedSet(t, v)
    if not t then return false end
    local cached = membershipSets[t]
    if cached then return cached[v] and true or false end
    local lo, hi = 1, #t
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local x = t[mid]
        if x == v then return true
        elseif x < v then lo = mid + 1
        else hi = mid - 1 end
    end
    return false
end

function Assignments.PrepareLookupCaches(schedule, current, done)
    local Work = EditMode.Cat.Work
    if not Work then done(); return end
    Work.Run(function(yield)
        for _, key in ipairs({ "broken", "decal" }) do
            local list
            if key == "broken" then list = EditMode.Cat.BrokenFileIDs
            else list = EditMode.Cat.ProjectorIndex and EditMode.Cat.ProjectorIndex.models end
            if type(list) == "table" and not membershipSets[list] then
                local set = {}
                for i = 1, #list do set[list[i]] = true; yield() end
                membershipSets[list] = set
            end
        end
    end, schedule, current, done)
end

-- Broken is the patch-replacement shelf. Building helpers and Epsilon-authored assets
-- retain their ordinary category, including when older SavedVariables still mark them broken.
-- Explicit FileDataID exclusions cover curated removals even before the data index is ready.
local function brokenExempt(fid, loweredName, folderPath)
    if fid and brokenExclusions[fid] then return true end
    local name = type(loweredName) == "string" and loweredName:lower() or ""
    name = name:gsub("%[.-%]%s*", ""):gsub("^%s+", "")
    local base = name:match("([^\\/]+)$") or name
    if base:find("^eps[_%-]") or base:find("^epsilon[_%-]") then return true end
    local path = (folderPath or name):lower():gsub("\\", "/")
    if ("/" .. path):find("/epsilon/", 1, true)
        or ("/" .. path):find("/eps/", 1, true) then return true end
    for i = 1, #protectedTileRules do
        if ruleMatches(protectedTileRules[i], name, base) then return true end
    end
    return false
end

local function IsBrokenFile(fid, e, exempt)
    -- A curated category is final: Broken only when that is the curated category.
    if e and e.pin and e.cat then return e.cat == "broken" end
    if exempt then return false end
    if e and e.broken ~= nil then return e.broken end
    if e and e.cat == "broken" then return true end
    local B = EditMode.Cat.BrokenFileIDs
    return (B and fid and inSortedSet(B, fid)) and true or false
end

function Assignments.IsBroken(fileid, loweredName, folderPath)
    local fid = tonumber(fileid)
    local D = EditMode.Cat.Data
    -- The exemption reads the object list name, as classification does, never the shown name.
    local lookup = D and (D.GetObjectListNameByFileID or D.GetNameByFileID)
    if not loweredName and lookup then loweredName = lookup(fid) end
    return IsBrokenFile(fid, entryFor(fid), brokenExempt(fid, loweredName, folderPath))
end

-- on = true/false pins the record; on = nil clears the pin and defers to the baked report.
function Assignments.SetBroken(fileid, on)
    local fid = tonumber(fileid)
    if not fid then return false end
    -- Only create the SavedVariables entry when the pin disagrees with the report; agreeing
    -- with it is already the default and would just litter the table.
    local B = EditMode.Cat.BrokenFileIDs
    local bakedEntry = bakedBaseline(fid)
    local baked
    if bakedEntry and bakedEntry.broken ~= nil then
        baked = bakedEntry.broken and true or false
    else
        baked = ((bakedEntry and bakedEntry.cat == "broken")
            or (B and inSortedSet(B, fid))) and true or false
    end
    local want = (on == nil) and nil or (on and true or false)
    if want == baked then want = nil end
    local o = overrides(want ~= nil)
    local en = o and o[fid]
    if en and en.cat == "broken" then
        -- Migrate the pre-tristate category representation on the next explicit edit.
        en.cat, en.sub = nil, nil
    end
    if want == nil then
        if not en then return false end
        en.broken = nil
        if not en.cat then o[fid] = nil end   -- prune an empty entry
    else
        if not o then return false end
        if not en then en = {}; o[fid] = en end
        en.broken = want
    end
    fire(fid)
    return true
end

-- Classification --------------------------------------------------------------------------
-- Anchored rules describe basenames as well as paths. Trim old display tags/leading spaces
-- consistently so the exclusion check and native tile classification recognize the same name.
-- Categories form one partition. A building tile, plane or watertile is only ever that
-- category, whatever else matches. Curated (pinned) placements come next, objects before
-- folders. Every other applicable specialist signal beats M2/WMO; eligible Broken wins, then
-- specialists follow the sidebar order. Collection membership is independent. Explain uses
-- this same resolver so review reports cannot drift from it.
-- A model the listfile names (Listfile.lua) takes the category these same rules gave its real
-- path, baked by tools/gen_listfile_index.py, instead of name rules on its object list name:
-- that name is often friendly ("Table") or a placeholder. Epsilon's own models keep the rules.
local function classify(fileid, loweredName, folderPath, candidates)
    local fid = tonumber(fileid)
    local e = entryFor(fid)
    if loweredName then
        if loweredName:find("[", 1, true) then loweredName = loweredName:gsub("%[.-%]%s*", "") end
        if loweredName:find("^%s") then loweredName = loweredName:gsub("^%s+", "") end
    end
    local bestCat,bestSub,bestRank
    local T=EditMode.Cat.Taxonomy
    local function consider(cat,sub,source,pinRank)
        cat,sub=normalizeCategory(cat,sub)
        if not cat or (T and T.Get and not T.Get(cat)) then return end
        if T and T.Get and not assignable(T,cat) then return end
        local rank=T and T.ClassificationPriority and T.ClassificationPriority(cat,sub)
        -- Older standalone consumers may supply only the minimal taxonomy facade.
        if not rank then
            rank=({tile=-30,plane=-29,water=-28,broken=0,spells=3,decal=4,weapon=5,armor=6,creature=7,
                wmo=100000,m2=100001})[cat] or 99999
        end
        -- The tile family keeps its own rank: a curated pin never takes a tile out of it.
        if pinRank and not isTileCategory(cat) then rank=pinRank end
        if not bestRank or rank<bestRank then bestCat,bestSub,bestRank=cat,sub,rank end
        if candidates then
            for _,c in ipairs(candidates) do
                if c.cat==cat and c.sub==sub then c.source=c.source.."; "..source;return end
            end
            candidates[#candidates+1]={cat=cat,sub=sub,source=source,rank=rank}
        end
    end
    local pinned = e and e.pin and e.cat
    local markedBroken = IsBrokenFile(fid, e)
    local exempt = markedBroken and not pinned and brokenExempt(fid, loweredName, folderPath)
    if markedBroken and not exempt then
        consider("broken",nil,pinned and "curated category" or "broken pin/report",pinned and PIN_OBJECT_RANK)
    end
    -- Explicit broken=false still supersedes a stale legacy cat=broken value.
    if e and e.cat~="broken" then
        consider(e.cat,e.sub,pinned and "curated category" or "object assignment",pinned and PIN_OBJECT_RANK)
    end
    local folder=inheritedFolderEntry(folderPath)
    if folder and folder.pin then
        consider(folder.cat,folder.sub,"curated folder",PIN_FOLDER_RANK)
    elseif folder and not (folder.cat=="broken" and (exempt or brokenExempt(fid,loweredName,folderPath))) then
        consider(folder.cat,folder.sub,"folder assignment")
    end
    local L=EditMode.Cat.Listfile
    local listed=L and fid and L.IsListed(fid)
    if listed then
        local cat=L.Category(fid)
        if cat then consider(cat,nil,"listfile path") end
    end
    -- Models whose every batch is projected (Catalogue\ProjectorIndex.lua) are decals. It loads
    -- after this file, so read it at call time. Decals rank after FX: a projected spell state
    -- or an FX folder keeps FX unless it is curated into Decals.
    local P=EditMode.Cat.ProjectorIndex
    if P and fid and inSortedSet(P.models,fid) then consider("decal",nil,"file identity: projected decal") end
    if loweredName and not listed then
        local base=loweredName:match("([^\\/]+)$")
        if base==loweredName then base=nil end
        local tileMatched=false
        local selected = rulesForName(loweredName, base)
        for slot = 1, #selected do
            local i = selected[slot]
            local r = RULES[i]
            if (not isTileCategory(r.cat) or not tileMatched) and ruleMatches(i,loweredName,base) then
                consider(r.cat,r.sub,"name rule: "..tostring(r.pattern or "default"))
                if isTileCategory(r.cat) then tileMatched=true end
            end
        end
    end
    if not bestCat then consider(DEFAULT_CAT,nil,"default") end
    return bestCat,bestSub
end
function Assignments.Classify(fileid,loweredName,folderPath)
    return classify(fileid,loweredName,folderPath)
end
function Assignments.Explain(fileid,loweredName,folderPath)
    local candidates={}
    local cat,sub=classify(fileid,loweredName,folderPath,candidates)
    table.sort(candidates,function(a,b) return a.rank<b.rank end)
    return {cat=cat,sub=sub,candidates=candidates}
end

-- Assignment feedback + one-shot undo -----------------------------------------------------
-- Chat windows survive /reload, while this Lua state does not. Include a per-load session
-- component in every link so an old line can never collide with a newly-issued undo token.
local undoActions, undoOrder, undoSerial = {}, {}, 0
local objectUndoHead, folderUndoHead = {}, {}
local MAX_UNDO_ACTIONS = 100
local undoSession = tostring(type(time) == "function" and time() or 0) .. "-"
    .. tostring(math.floor(((type(GetTime) == "function" and GetTime()) or 0) * 1000))

local function placementSnapshot(e)
    if type(e) ~= "table" or not e.cat then return nil end
    return { cat = e.cat, sub = e.sub }
end

local function placementMatches(e, placement)
    local cat = type(e) == "table" and e.cat or nil
    local sub = type(e) == "table" and e.sub or nil
    return cat == placement.cat and sub == placement.sub
end

local function cleanChatLabel(value, basenameOnly)
    local label = tostring(value or "")
    label = label:gsub("%[.-%]%s*", ""):gsub("[\r\n]+", " "):gsub("[%c|]+", " ")
    if basenameOnly then label = label:match("([^\\/]+)$") or label end
    label = label:gsub("^%s+", ""):gsub("%s+$", "")
    return label
end

local function objectLabel(fileid)
    local D = EditMode.Cat and EditMode.Cat.Data
    local name = D and D.GetNameByFileID and D.GetNameByFileID(fileid)
    name = cleanChatLabel(name, true)
    if name == "" then name = "FileID " .. tostring(fileid) end
    return name
end

local function categoryLabel(cat, sub)
    local T = EditMode.Cat and EditMode.Cat.Taxonomy
    local label = T and T.PathString and T.PathString(cat, sub)
    return cleanChatLabel(label or cat or "category", false)
end

local function chat(message)
    local line = (EditMode.CHAT_SENTINEL or "|cff4594c1[Epsilon Edit Mode]|r")
        .. " " .. tostring(message or "")
    local frame = DEFAULT_CHAT_FRAME
    if frame and frame.AddMessage then frame:AddMessage(line) else print(line) end
end

-- A head names the newest live undo for one file or folder. It leaves with its action, so the
-- head maps stay as small as the history; a head left by another action is kept.
local function clearUndoHead(token, action)
    if not action then return end
    local heads = action.kind == "folder" and folderUndoHead or objectUndoHead
    local key = action.kind == "folder" and action.path or action.fileid
    if key ~= nil and heads[key] == token then heads[key] = nil end
end

-- The previous token becomes the head again only while its action can still be undone.
local function liveToken(token)
    if token ~= nil and undoActions[token] then return token end
    return nil
end

local function rememberUndo(action)
    undoSerial = undoSerial + 1
    local token = undoSession .. "-" .. tostring(undoSerial)
    undoActions[token] = action
    undoOrder[#undoOrder + 1] = token
    if #undoOrder > MAX_UNDO_ACTIONS then
        local expired = table.remove(undoOrder, 1)
        clearUndoHead(expired, undoActions[expired])
        undoActions[expired] = nil
    end
    return token
end

local function undoLink(token)
    return ("|cff33ccff|Hepsiloneditmode_undo:%s|h[Undo]|h|r"):format(token)
end

local function reportAssignment(kind, label, cat, sub, action)
    if kind == "folder" then
        action.beforeToken = folderUndoHead[action.path]
    else
        action.beforeToken = objectUndoHead[action.fileid]
    end
    local token = rememberUndo(action)
    action.token = token
    if kind == "folder" then
        folderUndoHead[action.path] = token
    else
        objectUndoHead[action.fileid] = token
    end
    local noun = kind == "folder" and "folder " or ""
    chat(("Assigned %s|cffffffff%s|r to |cffffd100%s|r. %s")
        :format(noun, label, categoryLabel(cat, sub), undoLink(token)))
end

local function restoreObject(action)
    local current = entryFor(action.fileid)
    if objectUndoHead[action.fileid] ~= action.token
        or not placementMatches(current, action.after) then
        return false, ("Could not undo: |cffffffff%s|r has a newer assignment.")
            :format(action.label)
    end

    local previous = action.before
    local o = overrides(previous ~= nil)
    local e = o and o[action.fileid]
    if previous then
        if not e then e = {}; o[action.fileid] = e end
        e.cat, e.sub = previous.cat, previous.sub
    elseif e then
        e.cat, e.sub = nil, nil
        -- A Broken pin shares this entry and is unrelated to category placement.
        if e.broken == nil then o[action.fileid] = nil end
    end
    objectUndoHead[action.fileid] = liveToken(action.beforeToken)
    fire(action.fileid)

    if previous then
        return true, ("Restored |cffffffff%s|r to |cffffd100%s|r.")
            :format(action.label, categoryLabel(previous.cat, previous.sub))
    end
    return true, ("Removed the assignment from |cffffffff%s|r.")
        :format(action.label)
end

local function restoreFolder(action)
    local o = folderOverrides(false)
    local current = o and o[action.path] or nil
    if folderUndoHead[action.path] ~= action.token
        or not placementMatches(current, action.after) then
        return false, ("Could not undo: folder |cffffffff%s|r has a newer assignment.")
            :format(action.label)
    end

    local previous = action.before
    if previous then
        o = o or folderOverrides(true)
        o[action.path] = { cat = previous.cat, sub = previous.sub }
    elseif o then
        o[action.path] = nil
    end
    folderUndoHead[action.path] = liveToken(action.beforeToken)
    fire(nil, "folder", action.path)

    if previous then
        return true, ("Restored folder |cffffffff%s|r to |cffffd100%s|r.")
            :format(action.label, categoryLabel(previous.cat, previous.sub))
    end
    return true, ("Removed the assignment from folder |cffffffff%s|r; inherited categorization restored.")
        :format(action.label)
end

-- Called by Cell's existing outermost chat-link wrapper. Returning true means the link belongs
-- to this module and must not fall through to SetItemRef/GLink.
function Assignments.HandleUndoLink(link)
    local token = type(link) == "string" and link:match("^epsiloneditmode_undo:(.+)$")
    if not token then return false end
    local action = undoActions[token]
    undoActions[token] = nil                         -- every link is one-shot, success or stale
    if not action then
        chat("That assignment undo is no longer available.")
        return true
    end
    local _, message
    if action.kind == "folder" then
        _, message = restoreFolder(action)
    else
        _, message = restoreObject(action)
    end
    -- A refused undo is consumed too; drop its head if it still holds one.
    clearUndoHead(token, action)
    chat(message)
    return true
end

-- Overrides -------------------------------------------------------------------------------
-- Assigning a record to "wmo" is also the crash kill switch for WMOs whose name lacks the
-- .wmo extension: Cell's icon-path predicate reads the classification, not just the flag.
function Assignments.SetOverride(fileid, cat, sub)
    fileid = tonumber(fileid)
    local T = EditMode.Cat.Taxonomy
    cat, sub = normalizeCategory(cat, sub)
    if not (fileid and T) then return false end
    if not assignable(T, cat) then return false end     -- ALL and lenses are not buckets
    if sub and not T.GetSub(cat, sub) then sub = nil end
    local o = overrides(true)
    if not o then return false end
    local e = o[fileid]
    local before = placementSnapshot(e)
    if not e then e = {}; o[fileid] = e end
    e.cat, e.sub = cat, sub
    fire(fileid)
    local label = objectLabel(fileid)
    reportAssignment("object", label, cat, sub, {
        kind = "object", fileid = fileid, label = label,
        before = before, after = { cat = cat, sub = sub },
    })
    return true
end

function Assignments.ClearOverride(fileid)
    fileid = tonumber(fileid)
    local o = fileid and overrides(false)
    local e = o and o[fileid]
    if not (e and (e.cat or e.sub)) then return false end
    e.cat, e.sub = nil, nil
    if e.broken == nil then o[fileid] = nil end
    objectUndoHead[fileid] = nil
    fire(fileid)
    return true
end

function Assignments.GetOverride(fileid)
    local o = overrides(false)
    fileid = tonumber(fileid)
    return o and fileid and o[fileid] or nil     -- personal exact assignment only; live/read-only
end

-- Folder overrides ------------------------------------------------------------------------
-- Only real navigator paths are passed here. The UI excludes synthetic Epsilon/unfiled
-- buckets because they are grouping conveniences rather than stable file folders.
function Assignments.SetFolderOverride(path, cat, sub)
    path = normalizeFolderPath(path)
    local T = EditMode.Cat.Taxonomy
    cat, sub = normalizeCategory(cat, sub)
    if not (path and T) then return false end
    if not assignable(T, cat) then return false end
    if sub and not T.GetSub(cat, sub) then sub = nil end
    local o = folderOverrides(true)
    if not o then return false end
    local before = placementSnapshot(o[path])
    o[path] = { cat = cat, sub = sub }
    fire(nil, "folder", path)                      -- every descendant may have changed class
    local label = cleanChatLabel(path, false)
    reportAssignment("folder", label, cat, sub, {
        kind = "folder", path = path, label = label,
        before = before, after = { cat = cat, sub = sub },
    })
    return true
end

function Assignments.ClearFolderOverride(path)
    path = normalizeFolderPath(path)
    local o = path and folderOverrides(false)
    if not (o and o[path]) then return false end
    o[path] = nil
    folderUndoHead[path] = nil
    fire(nil, "folder", path)
    return true
end

function Assignments.GetFolderOverride(path)
    local o = folderOverrides(false)
    path = o and normalizeFolderPath(path) or nil
    return path and o[path] or nil                 -- exact assignment; live/read-only
end

function Assignments.HasFolderOverrides()
    local o = folderOverrides(false)
    return (o ~= nil and next(o) ~= nil) or next(bakedFolders) ~= nil
end

-- Rules -----------------------------------------------------------------------------------
function Assignments.GetRules()
    return RULES                                 -- live table; call SetRules to publish edits
end

function Assignments.SetRules(tbl)
    if type(tbl) ~= "table" then return false end
    RULES = tbl
    indexRules()
    fire(nil)                                    -- bulk: every record reclassifies
    return true
end

EditMode.Cat.Assignments = Assignments
