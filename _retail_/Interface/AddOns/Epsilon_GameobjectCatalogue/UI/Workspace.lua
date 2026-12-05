local ADDON, EditMode = ...
-- Catalogue workspace tabs: one shared housing catalogue shell, four independently retained
-- navigation states. The bottom buttons reproduce retail HouseEditorStorageTabTemplate's
-- UIFrameTabs.BLP composition without importing retail's unavailable TabSystem runtime.

local Workspace = {}

local CATALOGUE, TILES, MISC, COLLECTIONS = "catalogue", "tiles", "misc", "collections"
local active = CATALOGUE
local tabs = {}
local pendingGridScroll
local runtime = {
    [CATALOGUE] = { scope = "" },
    [TILES] = { scope = "" },
    [MISC] = { scope = "" },
    [COLLECTIONS] = { scope = "" },
}

local TAB_SHEET = (EditMode.MEDIA or "Interface/AddOns/Epsilon_GameobjectCatalogue/media/")
    .. "catalogue/ui-frame-tabs.tga"
local FALLBACK_BG = (EditMode.MEDIA or "Interface/AddOns/Epsilon_GameobjectCatalogue/media/")
    .. "catalogue/panel-bg-tile.tga"
local SHEET_W, SHEET_H = 64, 256
-- Retail's one-pixel button spacing includes six pixels of shadow canvas between actual rims.
-- Pull that in by three pixels, leaving a compact but clearly visible separation.
local TAB_W, TAB_H, TAB_GAP = 120, 32, -2
local TAB_OFFSET_X, TAB_OFFSET_Y = 34, 2

-- Exact AtlasUtil rects from retail 12.1's Interface/FrameGeneral/UIFrameTabs.BLP.
local ART = {
    normal = {
        left   = { 1, 36, 209, 245, 35, 36 },
        middle = { 0, 1,   45,  81,  1, 36 },
        right  = { 1, 38, 171, 207, 37, 36 },
        rightX = 6,
    },
    selected = {
        left   = { 1, 36, 127, 169, 35, 42 },
        middle = { 0, 1,    1,  43,  1, 42 },
        right  = { 1, 38,  83, 125, 37, 42 },
        rightX = 7,
    },
}

local function valid(id)
    if id == TILES then return TILES end
    if id == MISC then return MISC end
    if id == COLLECTIONS then return COLLECTIONS end
    return CATALOGUE
end

local function validCollection(id)
    if id == nil then return nil end
    local C = EditMode.Cat.Collections
    if not (C and type(C.ValidateSelection) == "function") then return nil end
    local ok, _, canonical = C.ValidateSelection(id)
    return ok and canonical or nil
end

-- A rejected collection store keeps its data for recovery, and the remembered focus with it.
local function collectionsAvailable()
    local C = EditMode.Cat.Collections
    return C and type(C.IsAvailable) == "function" and C.IsAvailable() or false
end

local function cdb()
    local db = EditMode.db
    if not db then return nil end
    local c = db.catalogue; if type(c) ~= "table" then c = {}; db.catalogue = c end
    local all = (EditMode.Cat.Taxonomy and EditMode.Cat.Taxonomy.ALL) or "ALL"
    if type(c.workspaces) ~= "table" then c.workspaces = {} end
    if type(c.workspaces[CATALOGUE]) ~= "table" then
        c.workspaces[CATALOGUE] = { category = all, searchText = "", treeExpanded = {} }
    end
    if type(c.workspaces[TILES]) ~= "table" then
        c.workspaces[TILES] = { category = "tile", searchText = "", treeExpanded = {} }
    end
    if type(c.workspaces[MISC]) ~= "table" then
        c.workspaces[MISC] = { category = "weapon", searchText = "", treeExpanded = {} }
    end
    if type(c.workspaces[COLLECTIONS]) ~= "table" then
        c.workspaces[COLLECTIONS] = {
            category = all, collectionId = nil, searchText = "", treeExpanded = {},
        }
    end
    return c
end

local function state(id)
    id = valid(id)
    local c = cdb()
    if not c then
        if id == TILES then return { category = "tile", searchText = "", treeExpanded = {} } end
        if id == MISC then return { category = "weapon", searchText = "", treeExpanded = {} } end
        if id == COLLECTIONS then
            return { category = "ALL", collectionId = nil, searchText = "", treeExpanded = {} }
        end
        return { category = "ALL", searchText = "", treeExpanded = {} }
    end
    local s = c.workspaces[id]
    if type(s.searchText) ~= "string" then s.searchText = "" end
    if type(s.treeExpanded) ~= "table" then s.treeExpanded = {} end
    local T = EditMode.Cat.Taxonomy
    if T and T.NormalizeCategory then s.category, s.subcategory = T.NormalizeCategory(s.category, s.subcategory) end
    if id == TILES and s.category ~= "tile" and s.category ~= "plane" and s.category ~= "water" then
        s.category, s.subcategory = "tile", nil
    end
    if id == COLLECTIONS then
        s.category, s.subcategory = (EditMode.Cat.Taxonomy and EditMode.Cat.Taxonomy.ALL) or "ALL", nil
        if collectionsAvailable() then s.collectionId = validCollection(s.collectionId) end
    end
    return s
end

local function peer(name) return EditMode.Cat[name] end

local function slice(parent, spec, layer, subLevel)
    local t = parent:CreateTexture(nil, layer or "BACKGROUND", nil, subLevel or 0)
    t:SetTexture(TAB_SHEET)
    t:SetTexCoord(spec[1] / SHEET_W, spec[2] / SHEET_W,
                  spec[3] / SHEET_H, spec[4] / SHEET_H)
    t:SetSize(spec[5], spec[6])
    return t
end

local function buildTriplet(button, art, highlight)
    local layer = highlight and "HIGHLIGHT" or "BACKGROUND"
    local left = slice(button, art.left, layer)
    local right = slice(button, art.right, layer)
    local middle = slice(button, art.middle, layer)
    left:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
    right:SetPoint("TOPRIGHT", button, "TOPRIGHT", art.rightX, 0)
    middle:ClearAllPoints()
    middle:SetPoint("TOPLEFT", left, "TOPRIGHT", 0, 0)
    middle:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT", 0, 0)
    if highlight then
        left:SetBlendMode("ADD"); middle:SetBlendMode("ADD"); right:SetBlendMode("ADD")
        left:SetAlpha(0.4); middle:SetAlpha(0.4); right:SetAlpha(0.4)
    end
    return { left, middle, right }
end

local function showTriplet(parts, shown)
    for i = 1, #parts do parts[i]:SetShown(shown) end
end

-- The edited UIFrameTabs sheet keeps retail's border and selected-state shading but makes its
-- interior transparent. Put the same viewport-anchored MainBg surface used by Panel BEHIND that
-- art. The geometry proxy makes EpsilonLib calculate texture coordinates from the fill's actual
-- screen rectangle, so the thumbprint remains continuous as the catalogue is dragged.
local function buildViewportFill(button)
    local proxy = CreateFrame("Frame", nil, button)
    proxy:EnableMouse(false)

    local fill = button:CreateTexture(nil, "BACKGROUND", nil, -8)
    fill:SetAllPoints(proxy)

    local epsilonNineSlice = EpsilonLib and EpsilonLib.Utils and EpsilonLib.Utils.NineSlice
    if epsilonNineSlice and type(epsilonNineSlice.SetBackgroundAsViewport) == "function" then
        epsilonNineSlice.SetBackgroundAsViewport(proxy, fill)
        fill:SetAlpha(1)
    else
        -- Match Panel's no-EpsilonLib fallback. This path cannot provide the screen-space
        -- thumbprint, but it keeps the tab and panel on the same authored surface.
        fill:SetTexture(FALLBACK_BG, "REPEAT", "REPEAT")
        fill:SetHorizTile(true)
        fill:SetVertTile(true)
    end

    button.ViewportProxy = proxy
    button.ViewportFill = fill
end

local function layoutViewportFill(button, selected)
    local proxy = button.ViewportProxy
    if not proxy then return end
    proxy:ClearAllPoints()
    -- Extend one/two pixels beneath the visible rims instead of ending at their transparent
    -- inner boundary. The art remains above this fill and masks the overlap, eliminating the
    -- world-colored hairline without letting the rectangle escape the shaped corners.
    proxy:SetPoint("TOPLEFT", button, "TOPLEFT", 4, 0)
    proxy:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT",
        -4, selected and -2 or 4)
end

local function paintTabs()
    for id, b in pairs(tabs) do
        local selected = id == active
        showTriplet(b.NormalParts, not selected)
        showTriplet(b.SelectedParts, selected)
        layoutViewportFill(b, selected)
        b:SetEnabled(not selected)
        b.Text:SetFontObject(selected and GameFontHighlightSmall or GameFontNormalSmall)
        b.Text:ClearAllPoints()
        b.Text:SetPoint("CENTER", b, "CENTER", 0, selected and -3 or 2)
    end
end

local function makeTab(panel, id, label, index)
    local b = CreateFrame("Button", nil, panel)
    b:SetSize(TAB_W, TAB_H)
    -- Retail's original panel-left placement. This deliberately stays put when Files opens or
    -- closes instead of following the sliding catalogue content frame.
    b:SetPoint("TOPLEFT", panel, "BOTTOMLEFT",
        TAB_OFFSET_X + (index - 1) * (TAB_W + TAB_GAP), TAB_OFFSET_Y)
    b:SetFrameLevel(panel:GetFrameLevel() + 4)
    b.NormalParts = buildTriplet(b, ART.normal, false)
    b.SelectedParts = buildTriplet(b, ART.selected, false)
    b.HighlightParts = buildTriplet(b, ART.normal, true)
    buildViewportFill(b)

    local text = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    text:SetPoint("CENTER", b, "CENTER", 0, 2)
    text:SetText(label)
    b.Text = text

    b:SetScript("OnClick", function()
        Workspace.Switch(id, true)
    end)
    tabs[id] = b
    return b
end

local function captureActive()
    local s, r = state(active), runtime[active]
    local C = peer("Categories")
    if C and type(C.GetFocus) == "function" then
        local cat, sub = C.GetFocus()
        if cat then s.category, s.subcategory = cat, sub end
    end
    local F = peer("Filters")
    if F and type(F.GetSearchText) == "function" then s.searchText = F.GetSearchText() end
    local T = peer("Tree")
    if T and type(T.CaptureWorkspaceState) == "function" then
        local nav = T.CaptureWorkspaceState()
        if type(nav) == "table" then r.scope, r.treeScroll = nav.scope or "", nav.scroll end
    end
    local G = peer("Grid")
    if G and type(G.CaptureWorkspaceScroll) == "function" then
        r.gridScroll = G.CaptureWorkspaceScroll()
    end
end

local function apply(id)
    local s, r = state(id), runtime[id]
    local C = peer("Categories")
    local cat, sub = s.category, s.subcategory
    if C and type(C.SetWorkspace) == "function" then
        cat, sub = C.SetWorkspace(id, cat, sub)
        s.category, s.subcategory = cat, sub
    end

    local B = peer("CollectionBar")
    if B and type(B.SetWorkspace) == "function" then B.SetWorkspace(id) end

    local F = peer("Filters")
    if F and type(F.SetSearchText) == "function" then F.SetSearchText(s.searchText or "") end

    local T = peer("Tree")
    if T and type(T.ApplyWorkspaceState) == "function" then
        T.ApplyWorkspaceState(id, {
            scope = r.scope or "",
            scroll = r.treeScroll,
            expanded = s.treeExpanded,
        })
    end

    pendingGridScroll = r.gridScroll
    local S = peer("Searcher")
    if S and type(S.ApplyWorkspaceQuery) == "function" then
        S.ApplyWorkspaceQuery({
            text = s.searchText or "", cat = cat, sub = sub, folder = r.scope or "",
            workspace = id, collectionId = id == COLLECTIONS and s.collectionId or nil,
        })
    elseif S then
        if type(S.SetFolderPrefix) == "function" then S.SetFolderPrefix(r.scope or "") end
        if type(S.SetFocus) == "function" then S.SetFocus(cat, sub) end
    end
    paintTabs()
end

function Workspace.Create(panel)
    if tabs[CATALOGUE] then
        return tabs[CATALOGUE], tabs[TILES], tabs[MISC], tabs[COLLECTIONS]
    end
    local c = cdb()
    active = valid(c and c.activeWorkspace)
    if peer("SidePanel") then return end
    makeTab(panel, CATALOGUE, "Catalogue", 1)
    makeTab(panel, TILES, "Building Tiles", 2)
    makeTab(panel, MISC, "Misc", 3)
    makeTab(panel, COLLECTIONS, "Collections", 4)
    paintTabs()
    return tabs[CATALOGUE], tabs[TILES], tabs[MISC], tabs[COLLECTIONS]
end

function Workspace.SetSideFocus(spec)
    if type(spec) ~= "table" then return false end
    captureActive()
    local F, T, S = peer("Filters"), peer("Tree"), peer("Searcher")
    local text = F and F.GetSearchText and F.GetSearchText() or state(active).searchText
    local scope = T and T.GetScope and T.GetScope() or ""
    active = valid(spec.workspace)
    local c = cdb(); if c then c.activeWorkspace = active end
    local s = state(active)
    s.category, s.subcategory, s.collectionId, s.searchText = spec.cat or "ALL", spec.sub, spec.collectionId, text
    local C = peer("Categories")
    if C and C.SetSideFocus then C.SetSideFocus(s.category, s.subcategory, active) end
    if T and T.ApplyWorkspaceState then T.ApplyWorkspaceState(active, { scope = scope, expanded = s.treeExpanded }) end
    if S and S.ApplyWorkspaceQuery then S.ApplyWorkspaceQuery({ text = text, cat = s.category,
        sub = s.subcategory, folder = scope, workspace = active, collectionId = s.collectionId,
        favoritesOnly = spec.favoritesOnly == true }) end
    EditMode.Cat.Fire("FOCUS_CHANGED", s.category, s.subcategory)
    return true
end

function Workspace.ApplyInitial()
    local side = peer("SidePanel")
    if side and side.RestoreFocus then side.RestoreFocus(); return end
    local c = cdb()
    active = valid(c and c.activeWorkspace)
    apply(active)
end

function Workspace.Switch(id, userAction)
    id = valid(id)
    if id == active then return end
    captureActive()
    active = id
    local c = cdb(); if c then c.activeWorkspace = id end
    apply(id)
    if userAction and PlaySound then PlaySound(856) end
end

function Workspace.OnResultsUpdated()
    if not pendingGridScroll then return end
    local saved = pendingGridScroll
    pendingGridScroll = nil
    local G = peer("Grid")
    if G and type(G.RestoreWorkspaceScroll) == "function" then G.RestoreWorkspaceScroll(saved) end
end

function Workspace.SyncFrameLevels()
    local P = peer("Panel")
    local panel = P and type(P.GetFrame) == "function" and P.GetFrame() or nil
    if not panel then return end
    local level = panel:GetFrameLevel() + 4
    for _, b in pairs(tabs) do b:SetFrameLevel(level) end
end

function Workspace.GetActive() return active end
function Workspace.GetState(id) return state(id or active) end

function Workspace.GetCollectionFocus()
    return state(COLLECTIONS).collectionId
end

-- The Collections root is represented by nil and means the visible union of every collection.
-- CollectionBar owns the buttons; Workspace owns the retained navigation state and mirrors one
-- settled query before announcing the focus change to header/tree consumers.
function Workspace.SetCollectionFocus(id, userAction)
    id = validCollection(id)
    local s = state(COLLECTIONS)
    if s.collectionId == id then return false end
    s.collectionId = id
    if active == COLLECTIONS then
        local S = peer("Searcher")
        if S and type(S.SetCollectionFocus) == "function" then S.SetCollectionFocus(id) end
        local B = peer("CollectionBar")
        if B and type(B.Refresh) == "function" then B.Refresh() end
        EditMode.Cat.Fire("COLLECTION_FOCUS_CHANGED", id)
        if userAction and PlaySound then PlaySound(856) end
    end
    return true
end

-- Structure changes are synchronous and Collections has already repaired its indexes when this
-- runs.  If the selected node was deleted, heal to its former parent (or the union root) without
-- starting a second scan; Wiring publishes once after all consumers share the replacement ID.
function Workspace.OnCollectionsChanged(reason, id, details)
    if not collectionsAvailable() then return false end
    local c = cdb()
    local persisted = c and c.workspaces and c.workspaces[COLLECTIONS]
    local previous = type(persisted) == "table" and persisted.collectionId or nil
    local s = state(COLLECTIONS)
    local nextId = validCollection(s.collectionId)
    if reason == "structure" and type(details) == "table" and details.action == "delete"
        and previous == id then
        nextId = validCollection(details.parent)
    end
    local changed = nextId ~= previous
    s.collectionId = nextId
    if changed and active == COLLECTIONS then
        local S = peer("Searcher")
        if S and type(S.SetCollectionFocus) == "function" then S.SetCollectionFocus(nextId, true) end
    end
    return changed, nextId
end

-- Filters calls this for user-driven edits as soon as the box changes. Waiting until the next
-- tab switch left SavedVariables holding the previous non-empty search when the player cleared
-- the active box and then reloaded or logged out without switching workspaces again.
function Workspace.SetActiveSearchText(text)
    state(active).searchText = tostring(text or "")
end

Workspace.CATALOGUE = CATALOGUE
Workspace.TILES = TILES
Workspace.MISC = MISC
Workspace.COLLECTIONS = COLLECTIONS
EditMode.Cat.Workspace = Workspace
