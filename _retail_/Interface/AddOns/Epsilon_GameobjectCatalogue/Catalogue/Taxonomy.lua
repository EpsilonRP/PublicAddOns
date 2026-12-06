local ADDON, EditMode = ...
-- Catalogue taxonomy: independent categories, their art and display names.
-- Pure data and functions, shared by browsing, classification and picking exclusions.

local Taxonomy = {}

Taxonomy.ALL = "ALL"

-- Art lives at media/catalogue/<icon>-<state>.tga. hasParentArt marks the categories that
-- ship an "-active-parent" variant (drawn on the rail divider while drilled in); the rest
-- reuse their active art, which is what IconPath's "parent" fallback does.
Taxonomy.tree = {
    { id = "m2",    name = "Doodads",        icon = "cat-m2",    hasParentArt = true,  order = 1,
      workspace = "catalogue" },
    { id = "wmo",   name = "World Objects",  icon = "cat-wmo",   hasParentArt = false, order = 2,
      workspace = "catalogue" },
    { id = "tile", name = "Tiles", icon = "sub-tile", hasParentArt = false, order = 3,
      hiddenFromAll = true, workspace = "tiles" },
    { id = "plane", name = "Planes", icon = "sub-plane", hasParentArt = false, order = 4,
      hiddenFromAll = true, workspace = "tiles" },
    { id = "water", name = "Watertiles", icon = "sub-water", hasParentArt = false, order = 5,
      hiddenFromAll = true, workspace = "tiles" },
    -- Weapons, Armor and Creatures show in All: the multi-skin filter
    -- (Skins.lua) hides their models that would draw white.
    { id = "weapon", name = "Weapons", icon = "sub-weapon", hasParentArt = false, order = 6,
      workspace = "misc" },
    { id = "armor", name = "Armor", icon = "sub-tabard", hasParentArt = false, order = 7,
      workspace = "misc" },
    { id = "spells", name = "FX", icon = "cat-spells", hasParentArt = false, order = 8,
      workspace = "catalogue" },
    -- Projected ground and wall textures: every ProjectorIndex model plus curated picks. The
    -- sidebar owns its art.
    { id = "decal", name = "Decals", icon = "cat-m2", hasParentArt = false, order = 8.5,
      workspace = "catalogue" },
    -- Interactable is a lens: it lists the models Interactables.lua
    -- names and spawns their usable template. Nothing is ever classified or assigned into it,
    -- and every model stays in its own category. Its models show in All until it is hidden.
    { id = "interact", name = "Interactable", icon = "cat-m2", hasParentArt = false, order = 8.6,
      workspace = "catalogue", assignable = false, lens = true },
    { id = "creature", name = "Creatures", icon = "sub-armor", hasParentArt = false, order = 9,
      workspace = "misc" },
    -- Broken is also hidden from All: models Epsilon flagged as broken or placeholder are noise
    -- in a general browse. Every hidden category remains available from its dedicated rail tab.
    { id = "broken", name = "Broken", icon = "cat-broken", hasParentArt = false, order = 10,
      hiddenFromAll = true, workspace = "misc" },
}

-- Patch categories use the existing rail and workspace routing. Names/identities come only
-- from the active native snapshot; the addon carries no patch-specific categories.
do
    local P = EditMode.Cat.PatchData
    local rows = P and P.GetSnapshot().categories or {}
    local known = { items = true, tiles = true }
    for _, row in ipairs(Taxonomy.tree) do known[row.id] = true end
    for _, row in ipairs(rows) do
        if not known[row.id] and row.id ~= Taxonomy.ALL then
            known[row.id] = true
            Taxonomy.tree[#Taxonomy.tree + 1] = { id = row.id, name = row.displayName,
                icon = "cat-m2", hasParentArt = false, order = row.order,
                workspace = row.workspace }
        end
    end
end

-- ALL is not part of the tree (it filters nothing and is never an override target) but it
-- owns rail art and a header string, so it gets an entry shaped like a real one.
Taxonomy.allEntry =
    { id = Taxonomy.ALL, name = "All", icon = "cat-all", hasParentArt = false, order = 0 }

-- Categories excluded from the ALL listing. Consumers ask Taxonomy rather than hard-coding ids,
-- so grid results and Files-pane counts stay in agreement.
function Taxonomy.IsHiddenFromAll(catId)
    if not catId or catId == Taxonomy.ALL then return false end
    local e = Taxonomy.Get(catId)
    return (e and e.hiddenFromAll) and true or false
end

-- Indexes ---------------------------------------------------------------------------------
-- Built once at load: the ordered arrays are handed out directly (read-only by contract),
-- so the rail can iterate them every refresh without re-sorting.
local EMPTY = {}
local byId, ordered = {}, {}

local function byOrder(a, b)
    if (a.order or 0) ~= (b.order or 0) then return (a.order or 0) < (b.order or 0) end
    return a.id < b.id
end

do
    for i = 1, #Taxonomy.tree do ordered[i] = Taxonomy.tree[i] end
    table.sort(ordered, byOrder)
    for i = 1, #ordered do
        local e = ordered[i]
        byId[e.id] = e
    end
end

-- Resolve overlapping classification signals in the layouts sidebar order. M2/WMO
-- describe the remaining model formats, while Broken owns any eligible broken model.
-- Building tiles, planes and watertiles are only ever their own category: they rank ahead of
-- Broken and of curated (pinned) placements, which Assignments ranks between the two.
local specialistOrder = { spells=3, decal=4, weapon=5, armor=6, creature=7, broken=0 }
local tileOrder = { tile=-30, plane=-29, water=-28 }
function Taxonomy.ClassificationPriority(cat, sub)
    if cat=="wmo" then return 100000 end
    if cat=="m2" then return 100001 end
    if tileOrder[cat] then return tileOrder[cat] end
    if specialistOrder[cat] then return specialistOrder[cat] end
    -- Patch categories follow the standard rows in the sidebar.
    for i,entry in ipairs(ordered) do if entry.id==cat then return 20+i end end
    return 99999
end

-- Queries ---------------------------------------------------------------------------------
function Taxonomy.Categories()
    return ordered                      -- excludes ALL: the rail adds that button itself
end

-- Read old saved category pairs without retaining a parent or child classification.
function Taxonomy.NormalizeCategory(catId, subId)
    if catId == "items" then return subId == "armor" and "armor" or "weapon", nil end
    if catId == "tiles" then return tileOrder[subId] and subId or "tile", nil end
    return catId, nil
end

function Taxonomy.Get(catId)
    if catId == Taxonomy.ALL then return Taxonomy.allEntry end
    return (catId and byId[catId]) or nil
end

-- Whether a model can be classified or assigned into this category. ALL, unknown ids and the
-- lenses (assignable = false) cannot.
function Taxonomy.IsAssignable(catId)
    if not catId or catId == Taxonomy.ALL then return false end
    local e = byId[catId]
    return e ~= nil and e.assignable ~= false
end

-- A lens lists models by its own rule instead of by classification.
function Taxonomy.IsLens(catId)
    local e = catId and byId[catId]
    return (e and e.lens) and true or false
end

-- Bottom-tab ownership. Keeping this beside the category data lets the rail move a shelf to a
-- different workspace without teaching Categories another hard-coded list of taxonomy ids.
function Taxonomy.WorkspaceFor(catId)
    if not catId or catId == Taxonomy.ALL then return "catalogue" end
    local e = byId[catId]
    return (e and e.workspace) or "catalogue"
end

-- Compatibility queries for older consumers. The catalogue has no subcategories.
function Taxonomy.Subcategories() return EMPTY end
function Taxonomy.GetSub() return nil end

-- "Tiles" | "Doodads" | "All". An unknown or missing id heals to "All" so a
-- stale persisted focus can never render a blank header.
function Taxonomy.PathString(catId, subId)
    catId = Taxonomy.NormalizeCategory(catId, subId)
    local e = Taxonomy.Get(catId)
    if not e or e.id == Taxonomy.ALL then return Taxonomy.allEntry.name end
    return e.name
end

-- states: "inactive" | "active" | "pressed" | "parent"
function Taxonomy.IconPath(entry, state)
    if type(entry) ~= "table" or not entry.icon then return nil end
    if state == "parent" and not entry.hasParentArt then state = "active" end
    -- MEDIA is read at call time: EditMode.MEDIA is a load-order dependency we refuse to cache.
    return (EditMode.MEDIA or "Interface/AddOns/Epsilon_GameobjectCatalogue/media/") .. "catalogue/"
        .. entry.icon .. "-" .. (state or "inactive") .. ".tga"
end

EditMode.Cat.Taxonomy = Taxonomy
