local ADDON, EditMode = ...
-- Catalogue category row: the horizontal button strip inside header band B.
--
-- One shared layout, switched by the bottom workspace tabs. Catalogue is [All] plus its general
-- decor categories; Building Tiles owns its tile parent; Misc owns Armor & Weapons and Broken.
-- Categories render at 44px, left to right;
-- when the FOCUSED category owns subcategories they expand INLINE immediately after it, inside
-- a dark strip, at 36px, and every later category simply shifts right. The parent button itself
-- carries (cat, nil), so there is no All stand-in inside the cluster and nothing to drill in or
-- out of -- which is why the old A/B/C states, folder mode and its Exit/Back widgets are gone
-- from this file entirely. Folder navigation belongs to the tree pane now.
--
-- ANCHOR BINDING (load-bearing): every button and the strip anchors to the PANEL frame, in
-- panel coordinates. `row` exists only to own the buttons' lifetime and frame level; it is
-- inset inside band B, takes no mouse, and must NEVER be used as an anchor reference --
-- anchoring to it would displace the entire row by its own inset.
--
-- Peer modules (Taxonomy, Searcher, Panel) resolve at call time and are nil-guarded: the row
-- must still build while a peer is a stub, and TOC order must never matter for correctness.

local Categories = {}

-- Layout: panel coordinates. Worst case width is 14 + 6*50 + (3*40 + 12 + 12) = 458, leaving
-- drag-safe wood to the right within the fixed-width panel.
local CAT_SIZE, CAT_PITCH, CAT_FIRST_X = 44, 50, 14
local SUB_SIZE, SUB_PITCH, SUB_PAD, CLUSTER_GAP = 36, 40, 6, 12
local STRIP_ALPHA = 0.28
-- Band geometry belongs to Panel.METRICS; these are only the last-resort values for a stubbed
-- or older Panel, never a second source of truth.
local DEF_HEADER_A, DEF_HEADER_TOTAL = 36, 88
local BAND_INSET = 6                -- keeps category controls clear of the panel edge
local GLOW_REF = 54                 -- the glow art was authored around the retired 54px button
local GLOW_W, GLOW_H = 75, 74
local SPARK_W, SPARK_H = 76, 82
-- Sparkle sheet: 48 frames on a 6 col x 8 row grid, row-major, 2.0 s loop (24 fps).
local FLIP_COLS, FLIP_ROWS, FLIP_FRAMES, FLIP_LOOP = 6, 8, 48, 2.0
local MOUSE_HILIGHT = "Interface\\Buttons\\UI-Common-MouseHilight"

local host, row, strip, glow
local pools, used = { [CAT_SIZE] = {}, [SUB_SIZE] = {} }, { [CAT_SIZE] = 0, [SUB_SIZE] = 0 }
local focusCat, focusSub, focusDrilled = "ALL", nil, false
local workspace = "catalogue"

-- Panel bridge -------------------------------------------------------------------------------
local function Band()
    local p = EditMode.Cat.Panel
    local m = p and p.METRICS
    local a = m and tonumber(m.HEADER_A) or DEF_HEADER_A
    local t = m and tonumber(m.HEADER_TOTAL) or DEF_HEADER_TOTAL
    return a, t
end

-- Band B's vertical centre in PANEL coordinates (-62 at the shipped 36/88 pair). Derived, not
-- declared: re-declaring the header height here is exactly the trap that made the old rail and
-- the old panel disagree by a hard-coded 68.
local function RowCY()
    local a, t = Band()
    return -(a + t) / 2
end

-- Taxonomy bridge ----------------------------------------------------------------------------
local function Media() return EditMode.MEDIA .. "catalogue/" end
-- Packed images are drawn from their sprite sheet (Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = EditMode.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetButton(button, kind, file, blend) local s = EditMode.Sheets; if s then return s.Button(button, kind, file, blend) end if blend ~= nil then return button["Set" .. kind .. "Texture"](button, file, blend) end return button["Set" .. kind .. "Texture"](button, file) end
local function Tax() return EditMode.Cat.Taxonomy end

local function AllId()
    local t = Tax()
    return (t and t.ALL) or "ALL"
end

-- The ALL pseudo-category is not in the tree; it owns the cat-all art prefix and never has a
-- parent variant.
local allEntry = { name = "All", icon = "cat-all", hasParentArt = false }
local function AllEntry()
    allEntry.id = AllId()
    return allEntry
end

-- Taxonomy owns the path formula; it is mirrored here only so the row still dresses buttons
-- when that module is absent -- never as a second source of truth.
local function IconPath(entry, state)
    local t = Tax()
    if t and t.IconPath then return t.IconPath(entry, state) end
    if state == "parent" and not entry.hasParentArt then state = "active" end
    return Media() .. entry.icon .. "-" .. state .. ".tga"
end

local function CatList()
    if workspace == "collections" then return {} end
    local t = Tax()
    if not (t and t.Categories) then return {} end
    local all = t.Categories() or {}
    local out = {}
    for i = 1, #all do
        local entry = all[i]
        local owner = t.WorkspaceFor and t.WorkspaceFor(entry.id) or entry.workspace
            or (entry.id == "tiles" and "tiles" or "catalogue")
        if owner == workspace then
            out[#out + 1] = entry
        end
    end
    return out
end

local function SubList(catId)
    local t = Tax()
    if not (t and t.Subcategories) or not catId or catId == AllId() then return {} end
    return t.Subcategories(catId) or {}
end

local function GetEntry(catId)
    local t = Tax()
    if t and t.Get and catId and catId ~= AllId() then return t.Get(catId) end
end

-- Heal an id pair the caller (db restore, search mirror) cannot vouch for: anything unknown
-- collapses to (ALL, nil) rather than laying out a row with dead buttons.
local function Heal(cat, sub)
    local ALL = AllId()
    if workspace == "collections" then return ALL, nil end
    local default = workspace == "tiles" and "tile"
        or workspace == "misc" and "weapon" or ALL
    local t = Tax()
    if t and t.NormalizeCategory then cat, sub = t.NormalizeCategory(cat, sub) end
    if workspace == "catalogue" and (not cat or cat == ALL) then return ALL, nil end
    if not t then return default, nil end
    local entry = GetEntry(cat)
    local owner = entry and ((t.WorkspaceFor and t.WorkspaceFor(cat)) or entry.workspace
        or (cat == "tiles" and "tiles" or "catalogue")) or nil
    if not entry or owner ~= workspace then cat, sub, entry = default, nil, GetEntry(default) end
    if workspace == "catalogue" and cat == ALL then return ALL, nil end
    if sub and t.GetSub and not t.GetSub(cat, sub) then sub = nil end
    return cat, sub
end

-- Kept for one job only: deciding whether the focused category renders an inline cluster.
local function IsDrilled(cat) return cat ~= AllId() and #SubList(cat) > 0 end

-- Selected glow + flipbook driver --------------------------------------------------------------
-- One shared glow frame re-anchors to whichever button is checked -- every button now, not just
-- the subs -- and rescales to that button's size, because the art was drawn for 54px widgets.
-- The driver is its OnUpdate, so it costs nothing while the frame is hidden.
local function GlowOnUpdate(self, elapsed)
    local t = (self.t or 0) + elapsed
    if t >= FLIP_LOOP then t = t % FLIP_LOOP end
    self.t = t
    local f = math.floor(t / FLIP_LOOP * FLIP_FRAMES)
    if f >= FLIP_FRAMES then f = FLIP_FRAMES - 1 end
    if f ~= self.frame then
        self.frame = f
        -- `sheetRow` and not `row`: `row` is this file's band-B frame upvalue.
        local col, sheetRow = f % FLIP_COLS, math.floor(f / FLIP_COLS)
        self.spark:SetTexCoord(col / FLIP_COLS, (col + 1) / FLIP_COLS,
                               sheetRow / FLIP_ROWS, (sheetRow + 1) / FLIP_ROWS)
    end
end

-- Parented to the PANEL rather than to `row`. SyncFrameLevels keeps the glow above inactive
-- neighbours but below its selected icon, so both side borders survive overlap with the next
-- button. Panel calls that sync again whenever it re-levels the catalogue subtree.
local function MakeGlow(parent)
    local g = CreateFrame("Frame", nil, parent)
    g:SetSize(SPARK_W, SPARK_H)
    g.spark = g:CreateTexture(nil, "BACKGROUND", nil, -1)
    g.spark:SetTexture(Media() .. "cat-highlight-flipbook.tga")
    g.spark:SetSize(SPARK_W, SPARK_H)
    g.spark:SetPoint("CENTER")
    g.spark:SetTexCoord(0, 1 / FLIP_COLS, 0, 1 / FLIP_ROWS)   -- frame 0 until the driver ticks
    g.tex = g:CreateTexture(nil, "BACKGROUND", nil, 0)
    SheetTexture(g.tex, Media() .. "cat-selected-glow.tga")
    g.tex:SetSize(GLOW_W, GLOW_H)
    g.tex:SetPoint("CENTER")
    g:SetScript("OnUpdate", GlowOnUpdate)
    g:Hide()
    return g
end

-- Accepted overdraw: at 44px the halo stands ~67px tall, so it softly overhangs the 52px band
-- by ~7px into band A and ~2.5px past the container top. It is additive art and the band's
-- border lines draw beneath it -- do NOT clip the row to fix this.
local function AttachGlow(btn)
    if not glow then return end
    if not btn then glow.owner = nil; glow:Hide(); return end
    if glow.owner ~= btn then
        glow.owner, glow.t, glow.frame = btn, 0, nil
        local s = (btn:GetWidth() or GLOW_REF) / GLOW_REF
        glow:SetSize(SPARK_W * s, SPARK_H * s)
        glow.tex:SetSize(GLOW_W * s, GLOW_H * s)
        glow.spark:SetSize(SPARK_W * s, SPARK_H * s)
        glow:ClearAllPoints()
        glow:SetPoint("CENTER", btn, "CENTER", 0, 0)
    end
    glow:Show()
end

-- The active patch set may add more categories than fit in band B. Reuse the native
-- context-menu pattern already used by Cell and CollectionBar, with bounded submenu pages.
local overflowMenu
local function MenuEntries()
    local entries = {}
    if workspace == "catalogue" then entries[1] = AllEntry() end
    for _, entry in ipairs(CatList()) do entries[#entries + 1] = entry end
    return entries
end
local function BuildOverflowMenu(_, level, range)
    local entries = MenuEntries()
    local first = type(range) == "table" and range.first or 1
    local last = type(range) == "table" and range.last or #entries
    if last - first + 1 > 20 then
        local size = math.ceil((last - first + 1) / 20)
        for start = first, last, size do
            local finish = math.min(start + size - 1, last)
            local info = UIDropDownMenu_CreateInfo()
            info.text = "Categories " .. start .. "-" .. finish
            info.notCheckable, info.hasArrow = true, true
            info.menuList = { first = start, last = finish }
            UIDropDownMenu_AddButton(info, level)
        end
        return
    end
    for index = first, last do
        local entry = entries[index]
        if entry then
            local info = UIDropDownMenu_CreateInfo()
            info.text, info.checked = entry.name, focusCat == entry.id
            info.func = function() Categories.SetFocus(entry.id, nil) end
            UIDropDownMenu_AddButton(info, level)
        end
    end
end
local function OpenOverflowMenu()
    if not (UIDropDownMenu_Initialize and ToggleDropDownMenu) then return end
    if not overflowMenu then
        overflowMenu = CreateFrame("Frame", "EpsilonEditModeCatalogueCategoryMenu", UIParent, "UIDropDownMenuTemplate")
        UIDropDownMenu_Initialize(overflowMenu, BuildOverflowMenu, "MENU")
    end
    ToggleDropDownMenu(1, nil, overflowMenu, "cursor", 0, 0)
end

-- Buttons ---------------------------------------------------------------------------------------
-- Every routing row in the spec reduces to SetFocus(cat, sub), so one handler serves the whole
-- row; the pair a button carries is what makes it All, a category or a sub.
local function OnRowClick(self)
    if self.egEntry and self.egEntry.overflow then OpenOverflowMenu(); return end
    if EditMode.UISound then
        EditMode.UISound(self.egSub and "subcategorySelect" or self.egCat and "categorySelect"
            or "categoryDeselect", 856)
    elseif PlaySound then PlaySound(856) end
    Categories.SetFocus(self.egCat, self.egSub)
end

-- ANCHOR_BOTTOM, not ANCHOR_RIGHT: a tooltip growing to the right of a header button would sit
-- straight over the filter dropdown's drop zone.
local function OnRowEnter(self)
    if not self.egEntry then return end
    if EditMode.UISound then EditMode.UISound("categoryHover", nil, 0.03) end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:SetText(self.egEntry.name or "", 1, 1, 1)
    GameTooltip:Show()
end

local function OnRowLeave() GameTooltip:Hide() end

-- MakeToolButton idiom from Epsilon_EditMode.lua: CheckButton + the art triplet, checked state is
-- the selection. Parented to `row` (never anchored to it) so the whole set shares one lifetime.
local function MakeRowButton(size)
    local b = CreateFrame("CheckButton", nil, row)
    b:SetSize(size, size)
    b:SetHighlightTexture(MOUSE_HILIGHT, "ADD")
    b:SetScript("OnClick", OnRowClick)
    b:SetScript("OnEnter", OnRowEnter)
    b:SetScript("OnLeave", OnRowLeave)
    return b
end

local function Acquire(size, entry, cat, sub)
    local pool, n = pools[size], used[size] + 1
    used[size] = n
    local b = pool[n]
    if not b then b = MakeRowButton(size); pool[n] = b end
    b.egEntry, b.egCat, b.egSub = entry, cat, sub
    SheetButton(b, "Normal", IconPath(entry, "inactive"))
    SheetButton(b, "Pushed", IconPath(entry, "pressed"))
    SheetButton(b, "Checked", IconPath(entry, "active"))
    if entry.overflow and not b.overflowLabel then
        b.overflowLabel = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        b.overflowLabel:SetPoint("CENTER")
        b.overflowLabel:SetText("...")
    end
    if b.overflowLabel then b.overflowLabel:SetShown(entry.overflow and true or false) end
    b:ClearAllPoints()
    b:Show()
    return b
end

local function ReleaseAll()
    for size, pool in pairs(pools) do
        for i = 1, #pool do
            local b = pool[i]
            b:Hide(); b:ClearAllPoints()
            b.egEntry, b.egCat, b.egSub = nil, nil, nil
        end
        used[size] = 0
    end
    if strip then strip:Hide(); strip:ClearAllPoints() end
    if glow then glow.owner = nil; glow:Hide() end
end

-- Explicit three-layer stack: neighbours, selected glow, selected icon. The selected glow is
-- wider than a button and intentionally overlaps the neighbouring frame by a few pixels; if all
-- buttons share one level, the later-created neighbour erases its right border.
function Categories.SyncFrameLevels()
    if not (host and row and glow) then return end
    local base = host:GetFrameLevel()
    row:SetFrameLevel(base + 1)
    glow:SetFrameLevel(base + 3)
    for size, pool in pairs(pools) do
        for i = 1, used[size] do
            local b = pool[i]
            b:SetFrameLevel(base + (b:GetChecked() and 4 or 2))
        end
    end
end

-- Refresh checked art + the glow without touching the layout. The (cat, sub) pair is unique
-- across the row, so at most one button is ever lit.
local function RefreshStates()
    local lit
    for size, pool in pairs(pools) do
        for i = 1, used[size] do
            local b = pool[i]
            local on = (b.egCat == focusCat and b.egSub == focusSub)
            b:SetChecked(on)
            if on then lit = b end
        end
    end
    AttachGlow(lit)
    Categories.SyncFrameLevels()
end

-- Layout ------------------------------------------------------------------------------------
-- The inline cluster: strip first, then its subs, both in panel coordinates. Returns how far
-- the x cursor has to advance before the next category button.
local function LayoutCluster(f, cy, x, catId)
    local subs = SubList(catId)
    local n = #subs
    if n == 0 or not strip then return 0 end
    local w = n * SUB_PITCH + 2 * SUB_PAD
    strip:ClearAllPoints()
    strip:SetSize(w, CAT_SIZE)
    strip:SetPoint("LEFT", f, "TOPLEFT", x, cy)
    strip:Show()
    for j = 1, n do
        local b = Acquire(SUB_SIZE, subs[j], catId, subs[j].id)
        -- Centred in its 40px slot rather than packed at 36px, so the strip's 6px pads read as
        -- equal margins at both ends.
        b:SetPoint("CENTER", f, "TOPLEFT",
                   x + SUB_PAD + (j - 1) * SUB_PITCH + SUB_PITCH / 2, cy)
    end
    return w + CLUSTER_GAP
end

local function Layout()
    ReleaseAll()
    local f, cy = host, RowCY()
    if not f then return end
    -- CollectionBar owns band B in this workspace.  Keeping this branch here (rather than
    -- inventing dynamic Taxonomy entries) leaves every category identity and assignment path
    -- byte-for-byte independent from user collections.
    if workspace == "collections" then return end
    local entries = MenuEntries()
    local x = CAT_FIRST_X
    local cluster = focusDrilled and (#SubList(focusCat) * SUB_PITCH + 2 * SUB_PAD + CLUSTER_GAP) or 0
    local width = type(f.GetWidth) == "function" and tonumber(f:GetWidth()) or 0
    local available = width > 0 and (width - CAT_FIRST_X - BAND_INSET) or 720
    local overflow = #entries * CAT_PITCH + cluster > available
    local slots = overflow and math.max(1, math.floor((available - cluster - CAT_PITCH) / CAT_PITCH))
        or #entries
    local visible, focused = {}, false
    for i = 1, math.min(slots, #entries) do
        visible[#visible + 1] = entries[i]
        if entries[i].id == focusCat then focused = true end
    end
    if overflow and not focused then
        for _, entry in ipairs(entries) do
            if entry.id == focusCat then visible[#visible] = entry; break end
        end
    end
    for _, entry in ipairs(visible) do
        local b = Acquire(CAT_SIZE, entry, entry.id, nil)
        b:SetPoint("CENTER", f, "TOPLEFT", x + CAT_SIZE / 2, cy)
        x = x + CAT_PITCH
        if entry.id == focusCat and focusDrilled then
            x = x + LayoutCluster(f, cy, x, entry.id)
        end
    end
    if overflow then
        local b = Acquire(CAT_SIZE, { name = "More categories", icon = "cat-all", overflow = true }, nil, nil)
        b:SetPoint("CENTER", f, "TOPLEFT", x + CAT_SIZE / 2, cy)
    end
    RefreshStates()
end

-- Create ---------------------------------------------------------------------------------------
function Categories.Create(panel)
    if EditMode.Cat.SidePanel then return nil end
    if row then return row end
    -- Built into locals and published (`host, row = ...`) only once every piece Layout()
    -- dereferences exists. A throw part way through construction then leaves `row` nil -- the
    -- row is simply unbuilt -- instead of latching a half-built frame that makes the next
    -- Layout() error inside callers that cannot afford it (Searcher commits SetFocus straight
    -- from a debounce timer, so an error there kills the search run).
    local a, total = Band()
    local r = CreateFrame("Frame", nil, panel)
    r:SetPoint("TOPLEFT", panel, "TOPLEFT", BAND_INSET, -a)
    r:SetPoint("BOTTOMRIGHT", panel, "TOPRIGHT", -BAND_INSET, -total)
    -- Normative: this frame must never eat a click. The wood between and after the buttons is
    -- part of the panel's drag grip.
    r:EnableMouse(false)

    -- A panel texture, not a `row` one: panel textures are guaranteed under every child frame,
    -- so the glow (panel+1) and the buttons (panel+2) both draw over the strip with no
    -- same-level tie to arbitrate.
    strip = panel:CreateTexture(nil, "ARTWORK")
    strip:SetColorTexture(0, 0, 0, STRIP_ALPHA)
    strip:Hide()

    glow = MakeGlow(panel)

    host, row = panel, r   -- complete: from here Layout() is safe and every row-gated path may run

    -- Restore the persisted focus; fromSearch keeps creation free of peer side effects (Wiring
    -- pushes the saved view into Searcher itself). focusDrilled is cleared first so the restore
    -- always takes the rebuild branch -- restoring ALL onto the default ALL is still a build.
    focusDrilled = nil
    local W = EditMode.Cat.Workspace
    if W and type(W.GetActive) == "function" then workspace = W.GetActive() end
    local v = W and type(W.GetState) == "function" and W.GetState(workspace)
        or (EditMode.db and EditMode.db.catalogue and EditMode.db.catalogue.view)
    Categories.SetFocus(v and v.category, v and v.subcategory, { fromSearch = true })
    return row
end

-- Focus ------------------------------------------------------------------------------------
function Categories.SetFocus(cat, sub, opts)
    cat, sub = Heal(cat, sub)
    local prevCat, prevDrilled = focusCat, focusDrilled
    focusCat, focusSub = cat, sub
    focusDrilled = IsDrilled(cat)
    if row then
        if focusDrilled ~= prevDrilled or focusCat ~= prevCat then
            Layout()          -- the cluster shape or the button set changed
        else
            RefreshStates()   -- a sub swap inside the same cluster
        end
    end

    local c = EditMode.db and EditMode.db.catalogue
    if c then
        c.view = c.view or {}
        c.view.category, c.view.subcategory = cat, sub
        c.workspaces = c.workspaces or {}
        c.workspaces[workspace] = c.workspaces[workspace] or {}
        c.workspaces[workspace].category = cat
        c.workspaces[workspace].subcategory = sub
    end

    if not (opts and opts.fromSearch) then
        local s = EditMode.Cat.Searcher
        if s and s.SetFocus then s.SetFocus(cat, sub) end
    end

    -- Fired last, after the mirror above: focusing a real category clears the search text inside
    -- Searcher, so firing first would hand every consumer a query that is already stale. The
    -- tree pane re-lenses off this event; nothing here calls it directly.
    if not (opts and opts.silent) then EditMode.Cat.Fire("FOCUS_CHANGED", cat, sub) end
end

function Categories.SetSideFocus(cat, sub, workspaceID)
    focusCat, focusSub, workspace = cat, sub, workspaceID or "catalogue"
    local c = EditMode.db and EditMode.db.catalogue
    if c then c.view = c.view or {}; c.view.category, c.view.subcategory = cat, sub end
end
function Categories.GetFocus() return focusCat, focusSub end

-- Workspace swaps reuse this exact category row. They heal the saved focus against the
-- workspace's allowed category set, repaint the row, and deliberately leave query/search/tree
-- side effects to Workspace so the swap produces one coherent search generation.
function Categories.SetWorkspace(id, cat, sub)
    local previous = workspace
    workspace = id == "tiles" and "tiles" or id == "misc" and "misc"
        or id == "collections" and "collections" or "catalogue"
    Categories.SetFocus(cat, sub, { fromSearch = true, silent = true })
    if row and previous ~= workspace then Layout() end
    return focusCat, focusSub
end

EditMode.Cat.Categories = Categories
