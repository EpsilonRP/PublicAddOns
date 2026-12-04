local ADDON, EditMode = ...
-- Packed images are drawn from their sprite sheet (Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = EditMode.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetCoord(texture, ...) local s = EditMode.Sheets; if s then return s.TexCoord(texture, ...) end return texture:SetTexCoord(...) end
-- Catalogue file tree: the persistent 180px pane down the panel's left edge.
--
-- The pane is a WowScrollBoxList over a FLATTENED array of visible nodes -- one entry per row,
-- { node, depth, expandable } -- rebuilt whenever anything that decides visibility changes. A
-- real tree widget would need a frame per node and an insert/remove protocol; flattening costs
-- one walk of the EXPANDED subset and hands the ScrollBox the linear list it is actually built
-- for. Construction follows Grid.lua's proven recipe verbatim (Frame/"WowScrollBoxList",
-- CreateScrollBoxListLinearView, 3-arg SetElementInitializer, SetView AFTER the initializer,
-- and CreateFrame("EventFrame", ..., "MinimalScrollBar")); every method those proven call sites
-- do not exercise is probed with type(x) == "function" and has a fallback.
--
-- The pane is permanently present at the panel's left edge. It never narrows the grid, whose
-- width and column count are decided once at construction, and none of Grid/Cell learns the pane
-- exists.
-- Nothing in this file may fire PANEL_HIDDEN -- that would release every ModelScene.
--
-- Scope is the ONLY query state this file writes, and only through SetScope: folder prefix plus
-- a re-run, never SetFocus and never a search clear, so text / category / favourites / sort all
-- survive a click on a folder. SavedVariables are bound LAZILY -- EditMode.db is nil while this file
-- loads, and a file-scope bind would capture the pre-Bootstrap defaults table instead of the
-- real EpsilonEditModeDB subtable.
--
-- Peers resolve through EditMode.Cat at CALL time and are nil-guarded; reads are pcall'd so a
-- half-built peer degrades the pane instead of erroring inside somebody else's event.

local Tree = {}

-- Geometry ---------------------------------------------------------------------------------
-- Panel-relative numbers are READ from Panel.METRICS at call time (Panel publishes it before
-- Tree.Create runs) with the design value as fallback: this file must never become a second
-- source of truth for the panel's layout.
local FALLBACK = { H = 660, PANE_W = 180, HEADER_TOTAL = 88, CONT_BOTTOM = 10, DIVIDER_CX = 180 }

local TITLE_H     = 22
local EXTENT      = 20            -- row height
local SPACING     = 1
local BOX_L, BOX_T, BOX_R, BOX_B = 8, -34, -26, 8   -- inset beneath the filigree; bar uses right lane
local BAR_GAP     = 6
local INDENT_BASE = 4
local INDENT_STEP = 12
local DEPTH_MAX   = 5             -- paths nest deep; clamping keeps names legible
local EXP_SIZE    = 14
local NAME_GAP    = 16            -- expander column, reserved even when the expander is hidden
local EDGE        = 4
local GOLD_R, GOLD_G, GOLD_B = 0.85, 0.72, 0.50
local TINT_A   = 0.16
local HOVER_A  = 0.06
local NAME_R, NAME_G, NAME_B = 0.9, 0.9, 0.9
local COUNT_C  = 0.62

local TITLE_TEXT   = "File Folders"
local TXT_WAIT     = "Waiting for object index"
local TXT_BUILD    = "Building file tree\n%d%%"
local TIP_ROOT     = "All files (root)"
local TIP_FILES    = " files in this view"

local ART_LEGEND_FRAME    = "tree-legend-frame.tga"
local ART_LEGEND_FILIGREE = "tree-legend-filigree.tga"
local ART_EXPAND   = "tree-expand.tga"       -- closed: right triangle
local ART_COLLAPSE = "tree-collapse.tga"     -- open: down triangle

-- Widgets (nil until Create) ---------------------------------------------------------------
local pane, title, titleTint, statusText
local scrollBox, scrollView, scrollBar, dataProvider
local SyncScrollBarVisibility
local syncedPaneLevel, syncedPaneStrata
local probes = {}
local rows   = {}                 -- every row Button the view has ever initialized

-- State ------------------------------------------------------------------------------------
local expanded                    -- path -> true map; nil until bound (see exp)
local scope    = ""               -- current folder scope, "" = root; deliberately NOT persisted
local workspace = "catalogue"     -- selects the independent expansion map currently being edited
local flat     = {}               -- { { node =, depth =, expandable = }, ... }
local lensCat, lensSub            -- focus pair the current flatten was built under
local building = false            -- pane owns the tree-build status line
local buildPct = 0
local pendingRevealRecord         -- record index waiting for the lazy folder build to finish

-- Shared helpers ---------------------------------------------------------------------------
local MEDIA
local function media()
    if not MEDIA then MEDIA = (EditMode.MEDIA or "Interface/AddOns/Epsilon_GameobjectCatalogue/media/") .. "catalogue/" end
    return MEDIA
end

local function peer(name) return EditMode.Cat[name] end   -- resolved at call time, never cached

local function NormalizeWorkspace(id)
    if id == "tiles" or id == "misc" or id == "collections" then return id end
    return "catalogue"
end

-- Every peer READ goes through here: an absent module answers nil, a throwing one answers nil
-- rather than taking the pane's caller down with it.
local function ask(name, fn, ...)
    local m = peer(name)
    local f = m and m[fn]
    if type(f) ~= "function" then return nil end
    local ok, a = pcall(f, ...)
    if not ok then return nil end
    return a
end

local function metric(key)
    local P = peer("Panel")
    local m = P and P.METRICS
    local v = (type(m) == "table") and tonumber(m[key]) or nil
    return v or FALLBACK[key]
end

-- Separators earn their keep on a 83,406-file bucket; probed rather than assumed, same as Cell's.
local function FmtCount(n)
    n = tonumber(n) or 0
    if BreakUpLargeNumbers then
        local ok, s = pcall(BreakUpLargeNumbers, n)
        if ok and type(s) == "string" then return s end
    end
    return tostring(n)
end

-- The unfiled bucket's path carries a control byte so no real name can ever start with it; it
-- must never reach a tooltip.
local function DisplayPath(node)
    if node.displayPath then return node.displayPath end
    if node.unfiled then return node.name or "" end
    return node.path or ""
end

-- A path that misses is not an error here: the art pack may not be deployed yet, and every
-- consumer below has a text fallback.
local function applyArt(tex, file)
    local ok = pcall(SheetTexture, tex, media() .. file)
    return (ok and tex:GetTexture()) and true or false
end

-- ========================================================================================
-- Persisted state -- bound LAZILY, never at file scope (see the header)
-- ========================================================================================
-- Same idiom as Panel's pdb(): resolve on every use, and materialise the subtable rather than
-- assume it, so the pane still works under a stubbed Wiring.
local function vdb()
    local db = EditMode.db
    if not db then return nil end
    local c = db.catalogue; if not c then c = {}; db.catalogue = c end
    local v = c.view;       if not v then v = {}; c.view = v end
    return v
end

local function workspaceDb()
    local db = EditMode.db
    if not db then return nil end
    local c = db.catalogue; if not c then c = {}; db.catalogue = c end
    local all = (peer("Taxonomy") and peer("Taxonomy").ALL) or "ALL"
    if type(c.workspaces) ~= "table" then c.workspaces = {} end
    local s = c.workspaces[workspace]
    if type(s) ~= "table" then
        local category = workspace == "tiles" and "tile"
        or workspace == "misc" and "weapon" or all
        s = { category = category, treeExpanded = {} }
        c.workspaces[workspace] = s
    end
    if type(s.treeExpanded) ~= "table" then s.treeExpanded = {} end
    return s
end

-- Pre-Bootstrap reads see an empty, NON-persisted table -- one shared scratch rather than a
-- fresh table per call, because the flatten walker asks for this map once per node.
local SCRATCH = {}
local function exp()
    if not expanded then
        local s = workspaceDb()
        if s then expanded = s.treeExpanded end
    end
    return expanded or SCRATCH
end

-- Forward declarations: the row scripts below drive these, and they in turn build rows.
local Rebuild, SyncStatus, RepaintSelection

-- Row hover and selection art are 3-slices; a group gives each the texture surface
-- (Show/Hide/SetShown/IsShown) the row scripts use.
local function artGroup(slices)
    local group = { slices = slices, shown = false }
    function group:SetShown(on)
        self.shown = on and true or false
        local Style = peer("Style"); if Style then Style.ShowSlices(self.slices, self.shown) end
    end
    function group:Show() self:SetShown(true) end
    function group:Hide() self:SetShown(false) end
    function group:IsShown() return self.shown end
    return group
end

-- ========================================================================================
-- Flatten
-- ========================================================================================
-- Folders' own order, mirrored (not imported -- it is a local there): synthetic bucket last,
-- everything else alphabetical. Only the scope-chain copy below ever needs it.
local function ByName(a, b)
    if (a.misc and true or false) ~= (b.misc and true or false) then
        return not a.misc
    end
    if (a.unfiled and true or false) ~= (b.unfiled and true or false) then
        return not a.unfiled
    end
    return (a.name or "") < (b.name or "")
end

local function focusPair()
    local C = peer("Categories")
    if not (C and type(C.GetFocus) == "function") then return nil, nil end
    local ok, cat, sub = pcall(C.GetFocus)
    if not ok then return nil, nil end
    return cat, sub
end

-- Collections owns a dynamic hierarchy rather than a Taxonomy id pair.  Workspace is the
-- authority for its current collection; nil is the collected-union root.  The structured lens
-- travels through the same Folders API slot as `cat`, preserving every existing positional
-- taxonomy call while making the selected view explicit.
local function currentLens()
    if workspace == "collections" then
        local W = peer("Workspace")
        local id
        if W and type(W.GetCollectionFocus) == "function" then
            local ok, value = pcall(W.GetCollectionFocus)
            if ok then id = value end
        end
        return { mode = "collections", collectionId = id }, nil
    end
    return focusPair()
end

-- The child of `node` the current scope descends through (or IS). Under a category lens a
-- zero-count folder is hidden, which would otherwise make the SELECTED row vanish out from
-- under the user while the grid still shows its subtree.
local function chainChild(node)
    if scope == "" or type(node) ~= "table" then return nil end
    local p = node.path or ""
    if #scope <= #p then return nil end
    if scope:sub(1, #p) ~= p then return nil end
    local s = scope:find("/", #p + 1, true)
    if not s then return nil end
    local child = ask("Folders", "GetNode", scope:sub(1, s))
    return (type(child) == "table") and child or nil
end

local function visibleChildren(node)
    local list = ask("Folders", "ListFolders", node, lensCat, lensSub)
    if type(list) ~= "table" then return {} end
    -- Building tiles are generated Epsilon helpers, but their synthetic prefix folders add no
    -- useful navigation beneath the dedicated Tiles / Planes / WaterTiles tabs. Hide only that
    -- synthetic branch from the Files pane; real listfile folders remain available.
    if lensCat == "tile" or lensCat == "plane" or lensCat == "water" then
        local filtered = {}
        for i = 1, #list do
            local child = list[i]
            if not (child.unfiled or child.epsilonVirtual) then
                filtered[#filtered + 1] = child
            end
        end
        list = filtered
    end
    local want = chainChild(node)
    if (lensCat == "tile" or lensCat == "plane" or lensCat == "water") and want and (want.unfiled or want.epsilonVirtual) then want = nil end
    if not want then return list end
    for i = 1, #list do
        if list[i] == want then return list end
    end
    -- Folders hands its list out BY REFERENCE and caches it for the life of the tree, so the
    -- exception has to build its own copy: appending to that array would poison every later
    -- walk under the same category key.
    local out = {}
    for i = 1, #list do out[i] = list[i] end
    out[#out + 1] = want
    table.sort(out, ByName)
    return out
end

-- walk(nil) is a harmless no-op by construction: ListFolders type-guards a non-table node and
-- returns an empty list, which is what makes a flatten before FOLDERS_READY cost nothing.
local function walk(node, depth, out)
    out = out or flat
    local kids = visibleChildren(node)
    for i = 1, #kids do
        local child = kids[i]
        out[#out + 1] = {
            node       = child,
            depth      = depth,
            expandable = #visibleChildren(child) > 0,
        }
        if exp()[child.path] then walk(child, depth + 1, out) end
    end
end

-- ========================================================================================
-- Scroll position (retained across every rebuild)
-- ========================================================================================
local function CaptureScroll()
    if not scrollBox then return nil end
    if probes.derivedOffset and probes.scrollToOffset then
        local ok, v = pcall(scrollBox.GetDerivedScrollOffset, scrollBox)
        if ok then return { mode = "offset", v = v or 0 } end
    end
    if probes.scrollPercentage then
        local ok, v = pcall(scrollBox.GetScrollPercentage, scrollBox)
        if ok then return { mode = "pct", v = v or 0 } end
    end
    return nil
end

-- Restoring immediately after SetDataProvider is NOT enough: the box lays the new provider out
-- on its next frame, so at this instant its scroll RANGE is still zero and any offset we ask
-- for is clamped straight back to the top -- which is exactly what expanding a node looked like
-- (the rows appeared, the view jumped to row 1). So restore twice: now, for the case where the
-- range happens to be current, and again next frame once the range is real. The token makes the
-- deferred pass a no-op if a newer rebuild has started meanwhile, so a stale offset can never
-- yank a fresh listing around.
local restoreToken = 0

local function ApplyScroll(saved)
    if not (saved and scrollBox) then return end
    if saved.mode == "offset" then
        pcall(scrollBox.ScrollToOffset, scrollBox, saved.v, EXTENT, SPACING)
    elseif saved.mode == "pct" then
        pcall(scrollBox.SetScrollPercentage, scrollBox, saved.v)
    end
end

-- Read back where the box ACTUALLY is, in the same units the save used.

local function CurrentScroll(mode)
    if not scrollBox then return nil end
    if mode == "offset" and probes.derivedOffset then
        local ok, v = pcall(scrollBox.GetDerivedScrollOffset, scrollBox)
        if ok then return v end
    elseif mode == "pct" and probes.scrollPercentage then
        local ok, v = pcall(scrollBox.GetScrollPercentage, scrollBox)
        if ok then return v end
    end
    return nil
end

-- Apply, then VERIFY, and retry for a few frames until it sticks. One deferred pass was not
-- enough: the box's layout (and therefore its real scroll range) can land more than a frame
-- after SetDataProvider, and every attempt made before that is clamped to zero, which is what
-- kept snapping the pane back to the first row when a collapsed parent was expanded. Retrying
-- until the read-back matches is tier-agnostic -- it works whether the box exposes offsets or
-- only percentages, and it self-terminates the moment the value takes.
local RESTORE_TRIES = 8

local function RestoreScroll(saved)
    if not (saved and scrollBox) then return end
    if (saved.v or 0) <= 0 then return end          -- already at the top: nothing to preserve
    restoreToken = restoreToken + 1
    local mine, tries = restoreToken, 0
    local tol = (saved.mode == "pct") and 0.001 or 1
    local function attempt()
        if mine ~= restoreToken or not scrollBox then return end   -- a newer rebuild owns the view
        ApplyScroll(saved)
        tries = tries + 1
        local cur = CurrentScroll(saved.mode)
        local stuck = cur and math.abs(cur - saved.v) <= tol
        if not stuck and tries < RESTORE_TRIES then C_Timer.After(0, attempt) end
    end
    attempt()
end

-- Context-menu navigation should leave the chosen folder on screen, not merely select it in
-- an off-screen branch. SetDataProvider lays out asynchronously on this client, so repeat the
-- indexed scroll for a handful of frames just like RestoreScroll does for retained offsets.
-- Advancing restoreToken also cancels any old retained-position retry started by Rebuild.
local function ScrollToPath(path)
    if not (scrollBox and type(path) == "string" and path ~= "") then return end
    local index
    for i = 1, #flat do
        local node = flat[i] and flat[i].node
        if node and node.path == path then index = i; break end
    end
    if not index then return end

    restoreToken = restoreToken + 1
    local mine, tries = restoreToken, 0
    local function attempt()
        if mine ~= restoreToken or not scrollBox then return end
        if type(scrollBox.ScrollToElementDataIndex) == "function" then
            pcall(scrollBox.ScrollToElementDataIndex, scrollBox, index,
                (ScrollBoxConstants and ScrollBoxConstants.AlignCenter) or 0.5, true)
        elseif type(scrollBox.ScrollToOffset) == "function" then
            pcall(scrollBox.ScrollToOffset, scrollBox, (index - 1) * (EXTENT + SPACING),
                EXTENT, 0.5, true)
        end
        tries = tries + 1
        if tries < RESTORE_TRIES then C_Timer.After(0, attempt) end
    end
    attempt()
end

-- ========================================================================================
-- Folder context menu (collection membership)
-- ========================================================================================
-- Keep only a snapshot. Folder rebuilds replace every node, and a bulk folder assignment
-- intentionally triggers exactly such a rebuild after reclassification finishes.
local folderMenuFrame, folderMenu

local function AssignableFolder(node)
    return type(node) == "table" and type(node.path) == "string" and node.path ~= ""
        and not node.unfiled and not node.epsilonVirtual
end

local function AddFolderCollectionEntry(level, row, emit)
    local C = peer("Collections")
    local path = folderMenu and folderMenu.path
    local id = row and row.id
    if not (C and path and id) then return end
    local info = UIDropDownMenu_CreateInfo()
    info.text = string.rep("   ", tonumber(row.depth) or 0) .. tostring(row.name or id)
    info.isNotRadio = true
    info.keepShownOnClick = true
    info.checked = C.IsFolderMember and C.IsFolderMember(id, path) or false
    info.tooltipTitle = C.PathString and C.PathString(id) or row.name
    info.tooltipText = "Assign this folder and all of its descendants to the collection. Explicit object membership overrides the folder rule."
    info.tooltipOnButton = true
    info.func = function()
        if C.ToggleFolderMember then C.ToggleFolderMember(id, path) end
    end
    (emit or UIDropDownMenu_AddButton)(info, level)
end

local function BuildFolderMenu(_, level, menuList, emit)
    local rec = folderMenu
    if not rec then return end
    level = level or 1

    if level == 1 then
        local info = UIDropDownMenu_CreateInfo()
        info.text = rec.name or rec.path
        info.isTitle = true
        info.notCheckable = true
        (emit or UIDropDownMenu_AddButton)(info, level)

        info = UIDropDownMenu_CreateInfo()
        info.text = "Assign to Collection"
        info.notCheckable = true
        info.hasArrow = true
        info.menuList = "ASSIGN_FOLDER_COLLECTION"
        info.catalogueGlyph = "folder"
        (emit or UIDropDownMenu_AddButton)(info, level)

        return
    end

    if level == 2 and menuList == "ASSIGN_FOLDER_COLLECTION" then
        local C = peer("Collections")
        local rows = {}
        for _, row in ipairs(C and C.Flatten and C.Flatten() or {}) do
            if not (C.IsPatch and C.IsPatch(row.id)) then rows[#rows + 1] = row end
        end
        if #rows == 0 then
            local info = UIDropDownMenu_CreateInfo()
            info.text = "No personal collections yet"
            info.notCheckable = true
            info.disabled = true
            (emit or UIDropDownMenu_AddButton)(info, level)

            info = UIDropDownMenu_CreateInfo()
            info.text = "Create Collection..."
            info.notCheckable = true
            info.func = function()
                CloseDropDownMenus()
                local side = peer("SidePanel"); if side then side.NewCollection(); return end
                local B = peer("CollectionBar")
                if B and B.ShowCreate then B.ShowCreate(nil) end
            end
            (emit or UIDropDownMenu_AddButton)(info, level)
            return
        end
        for i = 1, #rows do AddFolderCollectionEntry(level, rows[i], emit) end
        return
    end

end

function Tree.OpenFolderMenu(node)
    if not AssignableFolder(node) then return false end
    folderMenu = { name = node.name, path = node.path }
    if peer("SidePanel") and peer("Style") then
        peer("Style").Menu(pane, pane, BuildFolderMenu); return true
    end
    if not folderMenuFrame then
        folderMenuFrame = CreateFrame("Frame", "EpsilonEditModeCatalogueFolderMenu", UIParent,
            "UIDropDownMenuTemplate")
        UIDropDownMenu_Initialize(folderMenuFrame, BuildFolderMenu, "MENU")
    end
    ToggleDropDownMenu(1, nil, folderMenuFrame, "cursor", 0, 0)
    return true
end

-- ========================================================================================
-- Row element (150 x 20 pooled Button)
-- ========================================================================================
local function OnExpanderClick(self)
    local row = self.egRow
    local e = row and row.egData
    local node = e and e.node
    if not node then return end
    if PlaySound then PlaySound(856) end
    local m = exp()
    -- true to open, nil to close -- NEVER false: this map is SavedVariables, and false entries
    -- would accumulate across every session for folders the user merely looked at.
    m[node.path] = (not m[node.path]) or nil
    Rebuild()
end

local function OnRowClick(self, button)
    local e = self.egData
    local node = e and e.node
    if not node then return end
    if button == "RightButton" then
        Tree.OpenFolderMenu(node)
        return
    end
    if EditMode.UISound then EditMode.UISound("subcategorySelect", 856) elseif PlaySound then PlaySound(856) end
    local p = node.path or ""

    -- Clicking the selected row toggles its folder scope off. Returning through SetScope keeps
    -- every other query component (search text, category, favourites and sort) intact, while
    -- leaving the folder expanded so the navigator does not jump or discard the user's place.
    if p == scope then
        Tree.SetScope("")
        if peer("SidePanel") and pane and not Tree.IsPinned() then pane:Hide() end
        return
    end

    -- One-way expand: a row click reveals the children its count advertises, and can never
    -- close the node it just selected. Collapsing is the expander's job alone.
    --
    -- EXPANDABLE rows only. A leaf has nothing to reveal, and it draws no expander (see
    -- InitTreeRow), so nothing in the UI could ever put its entry back to nil: writing true
    -- here would strand one permanent SavedVariables key per leaf the user merely looked at,
    -- which is exactly what the true/nil rule above exists to prevent. A leaf click is a pure
    -- SetScope, and skips the rebuild it had no reason to run.
    local m = exp()
    local grew = e.expandable and not m[p]
    if grew then m[p] = true end
    Tree.SetScope(p)
    if grew then Rebuild() end
    if peer("SidePanel") and pane and not Tree.IsPinned() then pane:Hide() end
end

local function OnRowEnter(self)
    local e = self.egData
    local node = e and e.node
    if not node then return end
    if self.Hover then self.Hover:Show() end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(node.name or "", 1, 1, 1)
    GameTooltip:AddLine(DisplayPath(node), 0.65, 0.65, 0.65)
    GameTooltip:AddLine(FmtCount(ask("Folders", "CountFor", node, lensCat, lensSub)) .. TIP_FILES,
        0.8, 0.8, 0.8)
    if AssignableFolder(node) then
        GameTooltip:AddLine("Right-click to assign this folder", 0.5, 0.7, 1)
    end
    GameTooltip:Show()
end

local function OnRowLeave(self)
    if self.Hover then self.Hover:Hide() end
    GameTooltip:Hide()
end

-- The expander is a child Button, so entering it fires the row's OnLeave; without these the
-- hover tint would blink off exactly where the user is aiming.
local function OnExpanderEnter(self)
    if self.egRow and self.egRow.Hover then self.egRow.Hover:Show() end
end

local function OnExpanderLeave(self)
    if self.egRow and self.egRow.Hover then self.egRow.Hover:Hide() end
end

-- Native list rows and scrollbar parts keep explicit levels after their
-- parent is raised. Keep the popout's input surfaces above its backdrop.
local function SyncLayer(frame, strata, level)
    if not frame then return end
    if frame:GetFrameStrata() ~= strata then frame:SetFrameStrata(strata) end
    if frame:GetFrameLevel() ~= level then frame:SetFrameLevel(level) end
end

-- The window's own layer is set here, never read back from the window. A change to an
-- ancestor's layer can be handed down to it: once, the window, its list and its rows
-- were all at MEDIUM level 10000, the client's highest level, so the rows tied with the
-- background, drew under it and lost the mouse. The window sits in the Catalogue's menu layer,
-- above Edit Mode's Gizmo Dial (FULLSCREEN), one level above the Catalogue, and low enough
-- that its list, rows and scrollbar always fit above it.
local PANE_STRATA, LEVEL_CEILING, PANE_HEADROOM = "FULLSCREEN_DIALOG", 10000, 8
local function PaneLayer()
    local parent = pane:GetParent()
    local level = (parent and parent:GetFrameLevel() or 0) + 1
    return PANE_STRATA, math.max(1, math.min(level, LEVEL_CEILING - PANE_HEADROOM))
end

local function SyncRowLayer(row)
    if not (pane and peer("SidePanel")) then return end
    SyncLayer(pane, PaneLayer())
    local base, strata = pane:GetFrameLevel(), pane:GetFrameStrata()
    SyncLayer(row, strata, base + 3)
    SyncLayer(row.Expander, strata, base + 4)
end

function Tree.SyncFrameLevels()
    if not (pane and peer("SidePanel")) then return end
    SyncLayer(pane, PaneLayer())
    local base, strata = pane:GetFrameLevel(), pane:GetFrameStrata()
    SyncLayer(scrollBox, strata, base + 1)
    local target = scrollBox and (scrollBox.ScrollTarget or (scrollBox.GetScrollTarget and scrollBox:GetScrollTarget()))
    SyncLayer(target, strata, base + 2)
    for i = 1, #rows do
        if rows[i]:IsShown() then SyncRowLayer(rows[i]) end
    end
    SyncLayer(scrollBar, strata, base + 3)
    if scrollBar then
        local track = scrollBar.Track
        SyncLayer(track, strata, base + 5)
        SyncLayer(track and track.Thumb, strata, base + 6)
        SyncLayer(scrollBar.Back, strata, base + 6)
        SyncLayer(scrollBar.Forward, strata, base + 6)
    end
    syncedPaneLevel, syncedPaneStrata = base, strata
end

local function BuildRow(row)
    row.egBuilt = true
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")

    local tint = row:CreateTexture(nil, "BACKGROUND", nil, 0)
    tint:SetAllPoints(row)
    tint:SetColorTexture(GOLD_R, GOLD_G, GOLD_B, TINT_A)
    tint:Hide()
    row.Tint = tint

    -- No SetHighlightTexture: a plain texture toggled in OnEnter/OnLeave stays inside the API
    -- this client is proven on, and the expander's own enter/leave can drive it too.
    local hover = row:CreateTexture(nil, "BACKGROUND", nil, 1)
    hover:SetAllPoints(row)
    hover:SetColorTexture(1, 1, 1, HOVER_A)
    hover:Hide()
    row.Hover = hover

    local x = CreateFrame("Button", nil, row)
    x:SetSize(EXP_SIZE, EXP_SIZE)
    x.egRow = row
    local icon = x:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints(x)      -- 16x16 canvas on a 14x14 button: the glyph has a safe margin
    x.egArt = applyArt(icon, ART_EXPAND)
    if x.egArt then
        x.Icon = icon
    else
        icon:Hide()
        -- ASCII "+"/"-" only: the project forbids dash glyphs of any other width.
        local g = x:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        g:SetPoint("CENTER", x, "CENTER", 0, 0)
        x.Glyph = g
    end
    x:SetScript("OnClick", OnExpanderClick)
    x:SetScript("OnEnter", OnExpanderEnter)
    x:SetScript("OnLeave", OnExpanderLeave)
    row.Expander = x

    local count = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    count:SetPoint("RIGHT", row, "RIGHT", -EDGE, 0)
    count:SetJustifyH("RIGHT")
    row.Count = count

    local name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    name:SetJustifyH("LEFT")
    name:SetPoint("RIGHT", count, "LEFT", -EDGE, 0)   -- truncates the NAME, never the count
    row.Name = name
    if peer("SidePanel") then
        -- Inspector rows: the rounded hover wash, the gold selection highlight (which carries the
        -- accent bar, so it is also the row's Mark), the folder glyph and chevron expanders.
        local Style = peer("Style")
        tint:Hide(); hover:Hide()
        local hoverArt, selectArt = Style.RowArt(row)
        row.Hover, row.Tint = artGroup(hoverArt), artGroup(selectArt)
        row.Mark = row.Tint
        row.Folder = row:CreateTexture(nil,"ARTWORK"); row.Folder:SetSize(14,14)
        Style.Glyph(row.Folder, "folder")
        if x.Icon then x.Icon:ClearAllPoints(); x.Icon:SetSize(10, 10); x.Icon:SetPoint("CENTER") end
    end

    row:SetScript("OnClick", OnRowClick)
    row:SetScript("OnEnter", OnRowEnter)
    row:SetScript("OnLeave", OnRowLeave)
end

-- Selection is the one thing repainted without a rebuild (SetScope on an already-flattened
-- tree), so it is kept separate from the layout half of the initializer.
local function PaintRow(row)
    local e = row.egData
    local node = e and e.node
    if not node then return end
    -- The synthetic Epsilon bucket is a first-class catalogue source, not a dim fallback.
    -- Rows are recycled, so restore both font objects here on every paint.
    row.Name:SetFontObject(node.unfiled and GameFontNormal or GameFontHighlightSmall)
    row.Count:SetFontObject(node.unfiled and GameFontNormalSmall or GameFontDisableSmall)
    local sel = (node.path == scope)
    if peer("SidePanel") then
        local Style = peer("Style")
        -- The selected folder is gold; its ancestors on the way to it are a paler gold.
        local onPath = scope:sub(1, #node.path) == node.path
        Style.InspectorFont(row.Name, 11, sel and "title" or onPath and {1,.847,.447} or "body")
        Style.InspectorFont(row.Count, 10, "muted")
        row.Folder:SetVertexColor(unpack(sel and Style.COLORS.title or Style.COLORS.accent))
        row.Tint:SetShown(sel)
        return
    end
    row.Tint:SetShown(sel)
    if sel then
        row.Name:SetTextColor(GOLD_R, GOLD_G, GOLD_B)
        row.Count:SetTextColor(GOLD_R, GOLD_G, GOLD_B)
    else
        if node.unfiled then
            row.Name:SetTextColor(GOLD_R, GOLD_G, GOLD_B)
            row.Count:SetTextColor(GOLD_R, GOLD_G, GOLD_B)
        else
            row.Name:SetTextColor(NAME_R, NAME_G, NAME_B)
            row.Count:SetTextColor(COUNT_C, COUNT_C, COUNT_C)
        end
    end
end

local function InitTreeRow(row, elementData)
    if not row.egBuilt then BuildRow(row) end
    SyncRowLayer(row)
    if not row.egRegistered then
        row.egRegistered = true
        rows[#rows + 1] = row
    end
    row.egData = elementData

    local node = elementData and elementData.node
    if type(node) ~= "table" then
        row.Name:SetText("")
        row.Count:SetText("")
        row.Expander:Hide()
        row.Tint:Hide()
        row.Hover:Hide()
        return
    end

    local depth = elementData.depth or 0
    if depth > DEPTH_MAX then depth = DEPTH_MAX end
    local indent = INDENT_BASE + depth * INDENT_STEP

    local x = row.Expander
    x:ClearAllPoints()
    x:SetPoint("LEFT", row, "LEFT", indent, 0)
    if elementData.expandable then
        local open = exp()[node.path] and true or false
        if x.egArt and peer("SidePanel") then
            peer("Style").Glyph(x.Icon, open and "down" or "chevron")
            x.Icon:SetVertexColor(unpack(peer("Style").COLORS.cream))
        elseif x.egArt then
            SheetTexture(x.Icon, media() .. (open and ART_COLLAPSE or ART_EXPAND))
        elseif x.Glyph then
            x.Glyph:SetText(open and "-" or "+")
        end
        x:Show()
    else
        x:Hide()          -- the 16px column stays reserved so sibling names still align
    end

    -- The trailing slash is what makes a folder read as a folder; the synthetic bucket is not
    -- a path and never gets one.
    row.Name:ClearAllPoints()
    row.Name:SetPoint("LEFT", row, "LEFT", indent + NAME_GAP, 0)
    row.Name:SetPoint("RIGHT", row.Count, "LEFT", -EDGE, 0)
    row.Name:SetText((node.name or "") .. ((peer("SidePanel") or node.unfiled) and "" or "/"))
    if row.Folder then row.Folder:ClearAllPoints(); row.Folder:SetPoint("LEFT", row, "LEFT", indent + 16, 0) end
    row.Count:SetText(FmtCount(ask("Folders", "CountFor", node, lensCat, lensSub)))

    row.Hover:Hide()
    PaintRow(row)
end

local function ResetRow(row)
    row.egData = nil
    if row.Tint then row.Tint:Hide() end
    if row.Hover then row.Hover:Hide() end
end

-- ========================================================================================
-- Rebuild / status / selection
-- ========================================================================================
function RepaintSelection()
    if titleTint then titleTint:SetShown(scope == "") end
    for i = 1, #rows do
        local row = rows[i]
        if row:IsShown() then PaintRow(row) end
    end
end

function SyncStatus()
    if not statusText then return end
    if peer("SidePanel") then Tree.Layout() end
    local ready = ask("Data", "IsReady")
    if ready == false then
        statusText:SetText(TXT_WAIT)
        statusText:Show()
        return
    end
    if building or ask("Folders", "IsBuilding") then
        statusText:SetFormattedText(TXT_BUILD, buildPct)
        statusText:Show()
        return
    end
    if peer("SidePanel") and #flat == 0 then
        statusText:SetText("No folders in this view"); statusText:Show()
    else statusText:Hide() end
end

function Rebuild(forcedScroll, useForcedScroll)
    if not scrollBox then return end
    -- NOTHING is flattened while Folders is mid-build. EnsureBuilt publishes the root at the
    -- START of the walk and fills it chunk by chunk, so a rebuild inside that window (a
    -- category click during "Building file tree 37%") would walk a HALF-BUILT tree: it renders
    -- clickable rows the design forbids before FOLDERS_READY, and ListFolders CACHES whatever
    -- partial child list it was asked for -- that array is then served under the same lens key
    -- for the life of the tree, silently hiding folders. The pane stays empty and keeps
    -- explaining itself; OnFoldersReady's Rebuild is the first real flatten.
    if ask("Folders", "IsBuilding") then
        if #flat > 0 then
            wipe(flat)
            dataProvider = CreateDataProvider()
            scrollBox:SetDataProvider(dataProvider)
        end
        SyncStatus()
        return
    end
    lensCat, lensSub = currentLens()

    local saved = useForcedScroll and forcedScroll or CaptureScroll()
    local nextFlat = {}
    walk(ask("Folders", "GetRoot"), 0, nextFlat)

    -- A derived collection recount often changes only counters for a collection that is not the
    -- active Files lens.  Replacing an identical provider still makes the 9.2.7 ScrollBox tear
    -- down and recreate its range, which visibly nudges the thumb.  Keep the existing provider
    -- when row identity/layout is unchanged; repaint visible rows so genuinely changed counts
    -- still update without touching scroll state.
    local same = #nextFlat == #flat
    if same then
        for i = 1, #flat do
            local a, b = flat[i], nextFlat[i]
            if a.node ~= b.node or a.depth ~= b.depth or a.expandable ~= b.expandable then
                same = false
                break
            end
        end
    end
    if same then
        for i = 1, #rows do
            local row = rows[i]
            if row:IsShown() and row.egData then InitTreeRow(row, row.egData) end
        end
        RepaintSelection()
        SyncStatus()
        return
    end

    flat = nextFlat
    if peer("SidePanel") then Tree.Layout() end

    local dp = CreateDataProvider()          -- built detached: no layout pass per insert
    for i = 1, #flat do dp:Insert(flat[i]) end
    dataProvider = dp
    scrollBox:SetDataProvider(dp)
    RestoreScroll(saved)

    RepaintSelection()
    SyncStatus()
end

-- ========================================================================================
-- Construction
-- ========================================================================================
local function OnTitleClick()
    if PlaySound then PlaySound(856) end
    local openFolders = exp()
    local hadOpenFolders = next(openFolders) ~= nil
    if hadOpenFolders then wipe(openFolders) end
    Tree.SetScope("")
    if hadOpenFolders then Rebuild() end
end

local function OnTitleEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(TIP_ROOT, 1, 1, 1)
    GameTooltip:AddLine("Click to collapse all folders", 0.8, 0.8, 0.8)
    GameTooltip:Show()
end

local function OnTitleLeave() GameTooltip:Hide() end

local function buildTitle(f)
    if peer("SidePanel") then
        local Style = peer("Style")
        -- The catalogue window's rounded inspector chrome, its title and Close; then the tree pin.
        f.Chrome = Style.InspectorWindow(f)
        Style.WindowTitle(f, "folder", "Folders")
        local pin = CreateFrame("Button",nil,f,"BackdropTemplate"); pin:SetSize(24,24); pin:SetPoint("TOPRIGHT",-33,-5)
        local icon = pin:CreateTexture(nil,"ARTWORK"); SheetTexture(icon, media().."layout-pin.tga"); icon:SetSize(16,16); icon:SetPoint("CENTER")
        pin:SetScript("OnClick",function() Tree.SetPinned(not Tree.IsPinned()) end)
        pin:SetScript("OnEnter",function(self) GameTooltip:SetOwner(self,"ANCHOR_RIGHT");GameTooltip:SetText("Keep the tree open");GameTooltip:Show() end)
        pin:SetScript("OnLeave",function() GameTooltip:Hide() end)
        f.Pin = pin; f.PinIcon = icon
        Style.InspectorClose(f, function() f:Hide() end):SetPoint("TOPRIGHT", -1.5, 0)
        -- All folders: the root row above the tree, selected while no folder is, then a rule.
        -- A click returns to the root and collapses every folder.
        local t = CreateFrame("Button", nil, f)
        t:SetPoint("TOPLEFT", 12, -41); t:SetPoint("TOPRIGHT", -12, -41); t:SetHeight(24)
        local hoverArt, selectArt = Style.RowArt(t)
        t.Hover = artGroup(hoverArt)
        local glyph = t:CreateTexture(nil, "ARTWORK"); glyph:SetSize(16, 16); glyph:SetPoint("LEFT", 8, 0)
        Style.Glyph(glyph, "tree"); glyph:SetVertexColor(unpack(Style.COLORS.accent))
        local label = Style.InspectorText(t, 11, "body"); label:SetPoint("LEFT", glyph, "RIGHT", 8, 0); label:SetText("All folders")
        t:SetScript("OnClick", OnTitleClick)
        t:SetScript("OnEnter", function(self) self.Hover:Show(); OnTitleEnter(self) end)
        t:SetScript("OnLeave", function(self) self.Hover:Hide(); OnTitleLeave(self) end)
        local rule = Style.Rule(f); rule:SetPoint("TOPLEFT", 16, -70); rule:SetPoint("TOPRIGHT", -16, -70)
        return t, artGroup(selectArt)
    end
    -- The retail atlas is one square image, but stretching it across this tall pane distorts its
    -- ornaments. Render it as eight slices: fixed corners and independently stretched edges.
    local cut, corner = 29 / 128, 24
    local borderBottom = -metric("CONT_BOTTOM")
    local shade = f:CreateTexture(nil, "BACKGROUND", nil, -2)
    shade:SetColorTexture(0.005, 0.008, 0.018, 0.32)
    shade:SetPoint("TOPLEFT", f, "TOPLEFT", 3, -(TITLE_H - 2))
    shade:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -3, borderBottom + 3)
    local function borderPiece(l, r, top, bottom)
        local tex = f:CreateTexture(nil, "BORDER", nil, 0)
        SheetTexture(tex, media() .. ART_LEGEND_FRAME)
        SheetCoord(tex, l, r, top, bottom)
        return tex
    end
    local tl = borderPiece(0, cut, 0, cut)
    local tr = borderPiece(1 - cut, 1, 0, cut)
    local bl = borderPiece(0, cut, 1 - cut, 1)
    local br = borderPiece(1 - cut, 1, 1 - cut, 1)
    tl:SetSize(corner, corner); tl:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -(TITLE_H - 4))
    tr:SetSize(corner, corner); tr:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, -(TITLE_H - 4))
    bl:SetSize(corner, corner); bl:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 0, borderBottom)
    br:SetSize(corner, corner); br:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, borderBottom)

    local topEdge = borderPiece(cut, 1 - cut, 0, cut)
    topEdge:SetPoint("TOPLEFT", tl, "TOPRIGHT", 0, 0)
    topEdge:SetPoint("BOTTOMRIGHT", tr, "BOTTOMLEFT", 0, 0)
    local bottomEdge = borderPiece(cut, 1 - cut, 1 - cut, 1)
    bottomEdge:SetPoint("TOPLEFT", bl, "TOPRIGHT", 0, 0)
    bottomEdge:SetPoint("BOTTOMRIGHT", br, "BOTTOMLEFT", 0, 0)
    local leftEdge = borderPiece(0, cut, cut, 1 - cut)
    leftEdge:SetPoint("TOPLEFT", tl, "BOTTOMLEFT", 0, 0)
    leftEdge:SetPoint("BOTTOMRIGHT", bl, "TOPRIGHT", 0, 0)
    local rightEdge = borderPiece(1 - cut, 1, cut, 1 - cut)
    rightEdge:SetPoint("TOPLEFT", tr, "BOTTOMLEFT", 0, 0)
    rightEdge:SetPoint("BOTTOMRIGHT", br, "TOPRIGHT", 0, 0)

    local filigree = f:CreateTexture(nil, "ARTWORK", nil, 1)
    SheetTexture(filigree, media() .. ART_LEGEND_FILIGREE)
    filigree:SetSize(48, 19)
    filigree:SetPoint("TOP", topEdge, "TOP", 0, 1)

    local t = CreateFrame("Button", nil, f)
    t:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    t:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
    t:SetHeight(TITLE_H)

    -- The title bar IS the root row, so it carries the same selection tint the rows do.
    local tint = t:CreateTexture(nil, "BACKGROUND", nil, 1)
    tint:SetAllPoints(t)
    tint:SetColorTexture(GOLD_R, GOLD_G, GOLD_B, TINT_A * 0.5)
    tint:Hide()

    -- Game15Font_Shadow in modern retail is Game15Font plus a 1,-1 black shadow. The base
    -- family exists in 9.2.7, so reproduce the later wrapper exactly.
    local label = t:CreateFontString(nil, "OVERLAY", "Game15Font")
    label:SetPoint("CENTER", t, "CENTER", 0, 1)
    label:SetTextColor(GOLD_R, GOLD_G, GOLD_B)
    label:SetShadowColor(0, 0, 0, 1)
    label:SetShadowOffset(1, -1)
    label:SetText(TITLE_TEXT)

    t:SetScript("OnClick", OnTitleClick)
    t:SetScript("OnEnter", OnTitleEnter)
    t:SetScript("OnLeave", OnTitleLeave)
    return t, tint
end

local function buildScrollBox(f)
    local box = CreateFrame("Frame", nil, f, "WowScrollBoxList")
    if peer("SidePanel") then box:SetFrameStrata("FULLSCREEN_DIALOG") end
    -- Grid's recipe verbatim: clip the box AND its scroll target, whichever one this build's
    -- template honors. At a 21px pitch in a 530px viewport a partial row always straddles an
    -- edge, so the wrong single clip would draw a row's tint/name/count outside the box.
    box:SetClipsChildren(true)
    local tgt = box.ScrollTarget or (box.GetScrollTarget and box:GetScrollTarget())
    if tgt and tgt.SetClipsChildren then tgt:SetClipsChildren(true) end
    if tgt and peer("SidePanel") then tgt:SetFrameStrata("FULLSCREEN_DIALOG") end
    box:SetPoint("TOPLEFT", f, "TOPLEFT", BOX_L, BOX_T)
    box:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", BOX_R, BOX_B)

    local view = CreateScrollBoxListLinearView()
    if type(view.SetPadding) == "function" then
        view:SetPadding(0, 0, 0, 0, SPACING)                      -- Epsilon_Map's route
        probes.padding = "SetPadding"
    else
        view = CreateScrollBoxListLinearView(0, 0, 0, 0, SPACING)  -- GossipEditor's route
        probes.padding = "constructor"
    end

    if type(view.SetElementExtent) == "function" then
        view:SetElementExtent(EXTENT)
        probes.extent = "SetElementExtent"
    elseif type(view.SetElementExtentCalculator) == "function" then
        view:SetElementExtentCalculator(function() return EXTENT end)
        probes.extent = "SetElementExtentCalculator"
    else
        probes.extent = "none"
    end

    view:SetElementInitializer("Button", nil, InitTreeRow)   -- 3-arg form: the only one here
    probes.elementResetter = type(view.SetElementResetter) == "function"
    if probes.elementResetter then view:SetElementResetter(ResetRow) end

    box:SetView(view)                                        -- AFTER the initializer
    local dp = CreateDataProvider()
    box:SetDataProvider(dp)

    -- "EventFrame" is not a guess: both proven call sites on this client use it, and a wrong
    -- frame-type string is a hard error that would brick the pane.
    local ok, bar = pcall(CreateFrame, "EventFrame", nil, f, "MinimalScrollBar")
    if not ok or not bar then
        ok, bar = pcall(CreateFrame, "Frame", nil, f, "MinimalScrollBar")
    end
    bar = (ok and bar) or nil
    probes.scrollBar = bar and true or false
    if bar then
        if peer("SidePanel") then bar:SetFrameStrata("FULLSCREEN_DIALOG") end
        -- Bound the thumb to its track without clipping folder context menus
        -- or the native arrow buttons, which are wider than the track.
        if bar.Track then bar.Track:SetClipsChildren(true) end
        bar:SetPoint("TOPLEFT", box, "TOPRIGHT", BAR_GAP, 0)
        bar:SetPoint("BOTTOMLEFT", box, "BOTTOMRIGHT", BAR_GAP, 0)
        if bar.Back then bar.Back:SetPoint("TOP", bar, "TOP", 0, -4) end
        if bar.Forward then bar.Forward:SetPoint("BOTTOM", bar, "BOTTOM", 0, 4) end
        if ScrollUtil and ScrollUtil.InitScrollBoxListWithScrollBar then
            ScrollUtil.InitScrollBoxListWithScrollBar(box, bar, view)
        end
        -- The native strict ratio can report rounding gaps or a retained
        -- derived extent as scrollable. Compare the current rows to the viewport
        -- with one rendered pixel of tolerance instead.
        SyncScrollBarVisibility = function()
            local count = #flat
            local content = count * EXTENT + math.max(0, count - 1) * SPACING
            local visible = type(box.GetVisibleExtent) == "function" and box:GetVisibleExtent() or box:GetHeight()
            local scale = type(box.GetEffectiveScale) == "function" and box:GetEffectiveScale() or 1
            local pixel = scale > 0 and 1 / scale or 1
            local needed = count > 0 and content - visible > pixel
            bar:SetShown(needed)
            if not needed and type(box.GetScrollPercentage) == "function"
                and type(box.SetScrollPercentage) == "function" and box:GetScrollPercentage() ~= 0 then
                box:SetScrollPercentage(0)
            end
        end
        if BaseScrollBoxEvents and type(box.RegisterCallback) == "function" then
            box:RegisterCallback(BaseScrollBoxEvents.OnLayout, SyncScrollBarVisibility, bar)
            box:RegisterCallback(BaseScrollBoxEvents.OnLayout, Tree.SyncFrameLevels, Tree)
            box:RegisterCallback(BaseScrollBoxEvents.OnSizeChanged, SyncScrollBarVisibility, bar)
        end
        SyncScrollBarVisibility()
    end

    probes.derivedOffset    = type(box.GetDerivedScrollOffset) == "function"
    probes.scrollToOffset   = type(box.ScrollToOffset) == "function"
    probes.scrollPercentage = type(box.GetScrollPercentage) == "function"
        and type(box.SetScrollPercentage) == "function"
    probes.retain = (probes.derivedOffset and probes.scrollToOffset and "offset")
        or (probes.scrollPercentage and "percentage") or "none"

    return box, view, bar, dp
end

-- Published (`pane = f`) only once every widget the entry points below dereference exists: a
-- throw part way through construction must leave the pane simply unbuilt instead of latching a
-- half-built frame nothing can repair.
function Tree.Create(panel)
    if pane then return pane end
    if not panel then return nil end

    if peer("SidePanel") then
        TITLE_H, EXTENT, SPACING = 34, 24, 0
        -- Rows start under the header strip, All folders and its rule. The native 17px arrow
        -- buttons are wider than the 8px track.
        BOX_L, BOX_T, BOX_R, BOX_B, BAR_GAP = 12, -77, -24, 11, 6
        INDENT_BASE, INDENT_STEP, NAME_GAP = 4, 16, 38
    end
    local f = CreateFrame("Frame", nil, panel, "BackdropTemplate")
    -- Establish the flyout layer before creating its children. Template scroll
    -- widgets must share it or the mouse-enabled backdrop can cover their rows.
    -- The layer is above Edit Mode's Gizmo Dial (FULLSCREEN), like every Catalogue menu.
    if peer("SidePanel") then
        f:EnableMouse(true); f:SetFrameStrata("FULLSCREEN_DIALOG"); f:SetClampedToScreen(true)
    end
    f:SetWidth(metric("PANE_W"))
    f:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -metric("HEADER_TOTAL"))
    f:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 0, metric("CONT_BOTTOM"))
    -- The pane follows the panel; its native pooled rows and scrollbar parts
    -- are synchronized separately because their explicit levels do not re-base.

    local t, tint = buildTitle(f)

    local st = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    st:SetPoint("CENTER", f, "CENTER", 0, 0)
    st:SetJustifyH("CENTER")
    st:Hide()

    local box, view, bar, dp = buildScrollBox(f)
    if peer("SidePanel") then st:ClearAllPoints(); st:SetPoint("CENTER", box, "CENTER", 0, 0) end

    pane, title, titleTint, statusText = f, t, tint, st
    scrollBox, scrollView, scrollBar, dataProvider = box, view, bar, dp
    if peer("SidePanel") then
        peer("Style").Escape(pane, "EpsilonCatalogueFolders")
        pane:HookScript("OnShow", Tree.SyncFrameLevels)
        -- The catalogue's Folders button stays lit while the tree is open.
        local function lit(shown)
            local side = peer("SidePanel")
            if side and side.SetFoldersShown then side.SetFoldersShown(shown) end
        end
        pane:HookScript("OnShow", function() lit(true) end)
        pane:HookScript("OnHide", function() lit(false) end)
        pane:HookScript("OnUpdate", function()
            local strata, level = PaneLayer()
            if pane:GetFrameLevel() ~= level or pane:GetFrameStrata() ~= strata
                or level ~= syncedPaneLevel or strata ~= syncedPaneStrata then
                Tree.SyncFrameLevels()
            end
        end)
        Tree.Layout(); Tree.SetPinned(Tree.IsPinned())
        if bar then peer("Style").ScrollBar(bar) end
        pane:Hide()
    else pane:Show() end
    RepaintSelection()
    SyncStatus()
    return pane
end

-- ========================================================================================
-- Scope
-- ========================================================================================
-- The single scope mutator. It touches the folder prefix and nothing else: q.text, q.cat,
-- q.sub, q.favoritesOnly and q.sort all survive, which is the whole point of dropping the old
-- folder MODE -- and RunSearch (not ClearSearch, not SetFocus) is what composes them.
function Tree.Layout()
    if not (pane and peer("SidePanel")) then return end
    local parent = pane:GetParent()
    -- Docked beside the catalogue, clear of its 32-unit collapse tab.
    pane:ClearAllPoints(); pane:SetPoint("TOPLEFT", parent, "TOPRIGHT", 36, -150)
    -- cat.flyH is CSS max-height, not a fixed height. Short lists shrink to
    -- their visible rows; long trees keep the bounded, virtualized viewport.
    local cap = math.max(260, parent:GetHeight() - 160)
    local loading = building or ask("Folders", "IsBuilding") or ask("Data", "IsReady") == false
    local content = not loading and #flat > 0 and (-BOX_T + BOX_B + #flat * EXTENT) or (-BOX_T + BOX_B + 2 * EXTENT)
    pane:SetSize(300, math.min(content, cap))
    if SyncScrollBarVisibility then SyncScrollBarVisibility() end
    Tree.SyncFrameLevels()
end
function Tree.IsPinned()
    local c = EditMode.db and EditMode.db.catalogue
    return c and c.panel and c.panel.treePinned or false
end
function Tree.SetPinned(value)
    local c = EditMode.db and EditMode.db.catalogue
    if c then c.panel = c.panel or {}; c.panel.treePinned = value and true or false end
    if pane and pane.Pin then
        pane.Pin:SetBackdrop(value and {edgeFile="Interface/Buttons/WHITE8X8",edgeSize=1} or nil)
        pane.Pin:SetBackdropBorderColor(1,.82,0,1); pane.PinIcon:SetAlpha(value and 1 or .55)
    end
end
function Tree.TogglePanel()
    if pane then Tree.Layout(); pane:SetShown(not pane:IsShown()) end
end
function Tree.GetFrame() return pane end
function Tree.SetScope(path)
    path = tostring(path or "")
    if path == scope then RepaintSelection(); return end
    scope = path
    local S = peer("Searcher")
    if S and type(S.SetFolderPrefix) == "function" then S.SetFolderPrefix(path) end
    if S and type(S.RunSearch) == "function" then S.RunSearch() end
    RepaintSelection()
end

function Tree.GetScope() return scope end

-- Expand every parent needed to expose `path`, select that folder, and centre its row. The
-- record index is used instead of reconstructing a directory from the displayed model name:
-- Folders.PathOf is the same canonical mapping used by scoped search (including listfile and
-- synthetic Epsilon paths), so the navigator and the results can never disagree.
local function RevealRecord(recordIdx)
    local F = peer("Folders")
    if not (F and type(F.PathOf) == "function" and type(F.GetNode) == "function") then
        return false
    end
    local okPath, path = pcall(F.PathOf, recordIdx)
    if not okPath or type(path) ~= "string" then return false end
    local okNode, node = pcall(F.GetNode, path)
    if not okNode or type(node) ~= "table" then return false end

    -- The dedicated Building Tiles workspace intentionally hides synthetic/unfiled branches.
    -- Such a record has no real folder to reveal there, so its honest visible destination is
    -- the root rather than an impossible selection in a branch the Files pane suppresses.
    if workspace == "tiles" and (node.unfiled or node.epsilonVirtual) then path = "" end

    if path ~= "" then
        local m, from = exp(), 1
        while true do
            local slash = path:find("/", from, true)
            if not slash then break end
            local parent = path:sub(1, slash)
            if parent ~= path then m[parent] = true end
            from = slash + 1
        end
    end

    Tree.SetScope(path)
    Rebuild()
    ScrollToPath(path)
    return true
end

-- Public entry point for catalogue-cell context menus. Folder construction is deliberately
-- lazy, so remember the request while it builds; Wiring will route FOLDERS_READY back here.
function Tree.NavigateToRecord(recordIdx)
    recordIdx = tonumber(recordIdx)
    if not recordIdx then return false end

    local F = peer("Folders")
    if not F then return false end
    local ready = ask("Folders", "IsReady")
    if not ready then
        pendingRevealRecord = recordIdx
        if type(F.EnsureBuilt) == "function" then pcall(F.EnsureBuilt) end
        SyncStatus()
        return true
    end

    pendingRevealRecord = nil
    return RevealRecord(recordIdx)
end

function Tree.CaptureWorkspaceState()
    return { scope = scope, scroll = CaptureScroll() }
end

-- Swap the file navigator onto the destination workspace without starting a search. Workspace
-- restores Categories first, then calls this so the rebuilt counts and visible branches use the
-- destination lens; Searcher is applied once after the whole navigation state is coherent.
function Tree.ApplyWorkspaceState(id, nav)
    workspace = NormalizeWorkspace(id)
    nav = type(nav) == "table" and nav or {}
    expanded = type(nav.expanded) == "table" and nav.expanded or nil
    if not expanded then exp() end
    scope = tostring(nav.scope or "")
    local S = peer("Searcher")
    if S and type(S.SetFolderPrefix) == "function" then S.SetFolderPrefix(scope) end
    Rebuild(nav.scroll, true)
end

-- ========================================================================================
-- Bus entry points (Wiring routes; this file subscribes to nothing)
-- ========================================================================================
function Tree.SetBuildProgress(done, total)
    done, total = tonumber(done) or 0, tonumber(total) or 0
    buildPct = (total > 0) and math.floor(done / total * 100) or 0
    building = true
    SyncStatus()
end

function Tree.OnFoldersReady()
    building = false
    buildPct = 100
    if pendingRevealRecord then
        local recordIdx = pendingRevealRecord
        pendingRevealRecord = nil
        if RevealRecord(recordIdx) then return end
    end
    -- The tree was rebuilt: a scope whose path no longer resolves would scope the grid to
    -- nothing forever, so it heals to root before the flatten runs.
    if scope ~= "" and not ask("Folders", "GetNode", scope) then Tree.SetScope("") end
    Rebuild()
end

function Tree.OnFocusChanged()
    local cat, sub = currentLens()
    if scope ~= "" then
        local node = ask("Folders", "GetNode", scope)
        -- A collection mutation leaves every path valid but makes the old derived counters
        -- stale until the chunked recount commits.  Never turn that temporary zero into a real
        -- navigation reset; OnFolderDerivedReady performs the authoritative heal.
        local derivedCurrent = ask("Folders", "IsDerivedReady")
        local count
        if derivedCurrent and node then
            count = tonumber(ask("Folders", "CountFor", node, cat, sub))
        end
        -- A path selected under the previous object type must not strand the grid on an empty
        -- scope after the header filter changes. CountFor is recursive and uses the same
        -- category/subcategory lens as both the tree and searcher, so zero means the new type
        -- genuinely has nothing anywhere under this path. Return to root while preserving the
        -- new focus, search text, favourites and sort order.
        local emptyForFocus = count ~= nil and count <= 0
        local hiddenTileBranch = (cat == "tile" or cat == "plane" or cat == "water") and node and (node.unfiled or node.epsilonVirtual)
        if emptyForFocus or hiddenTileBranch then
            Tree.SetScope("")
        end
    end
    Rebuild()          -- new category lens: counts change and zero-count nodes drop out
end

-- Wiring routes FOLDERS_DERIVED_READY here.  Paths were deliberately retained throughout the
-- recount, so the only possible navigation repair is a now-empty lens.  Rebuild captures and
-- restores the existing ScrollBox position; if the selected path empties, SetScope returns the
-- result query to root first and the same retained scroll is then clamped naturally.
function Tree.OnFolderDerivedReady()
    local cat, sub = currentLens()
    if scope ~= "" then
        local node = ask("Folders", "GetNode", scope)
        local count = node and tonumber(ask("Folders", "CountFor", node, cat, sub))
        local hiddenTileBranch = workspace == "tiles" and node
            and (node.unfiled or node.epsilonVirtual)
        if (count ~= nil and count <= 0) or hiddenTileBranch then Tree.SetScope("") end
    end
    Rebuild()
end

-- Called on DATA_READY, after Folders.Invalidate and before the handler's own RunSearch.
function Tree.OnDataInvalidated()
    -- 1. Wipe the rows. Load-bearing, not cosmetic: Invalidate dropped dirOfRecord, so a click
    --    on a stale row would run a scoped scan in which every PathOf is nil -- a permanently
    --    empty grid that OnFoldersReady's heal would NOT fix, because the same path usually
    --    exists in the new tree. No rows means no stale clicks.
    wipe(flat)
    if scrollBox then
        dataProvider = CreateDataProvider()
        scrollBox:SetDataProvider(dataProvider)
    end
    -- 2. Explain the empty pane for the length of the rebuild window.
    pendingRevealRecord = nil
    building = true
    buildPct = 0
    SyncStatus()
    -- 3. Reset the scope SILENTLY: the DATA_READY handler runs its own search, and a scoped
    --    scan against a tree that has not been rebuilt yet returns nothing at all.
    scope = ""
    local S = peer("Searcher")
    if S and type(S.SetFolderPrefix) == "function" then S.SetFolderPrefix("") end
    RepaintSelection()
end

-- Called from Wiring's restoreView, after Bootstrap: the authoritative bind of the persisted
-- expansion maps. No scope logic, no search, and no position write.
function Tree.ApplyPersisted()
    vdb()
    local W = peer("Workspace")
    if W and type(W.GetActive) == "function" then
        local id = W.GetActive()
        workspace = NormalizeWorkspace(id)
    end
    expanded = nil
    exp()                                  -- rebinds against the real SavedVariables table
    if not pane then return end
    pane:SetAlpha(1)
    pane:SetShown(not peer("SidePanel"))
    Rebuild()
end

EditMode.Cat.Tree = Tree
