local ADDON, EditMode = ...
-- Packed images are drawn from their sprite sheet (Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = EditMode.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
-- Catalogue search box + filter dropdown (the panel's header strip).
--
-- The box is the built-in SearchBoxTemplate, whose own OnTextChanged keeps the clear button and
-- instruction text honest -- so we HOOK that script instead of replacing it, and commit only on
-- userInput: a programmatic SetText (focus change, ClearSearchBox) must never read as typing.
-- The template's clear button empties the box with SetText, i.e. NOT userInput, so its OnClick
-- is hooked separately to commit the empty query the user actually asked for.
--
-- Peer modules resolve at call time (EditMode.Cat.Searcher / EditMode.Cat.Grid) and are nil-guarded.

local Filters = {}

local SEARCH_H = 26          -- band A is 36 tall (y 0..-36): 5px of slack above and below the box
local FILTER_W, FILTER_H = 125, 20
local ARROW_TEX = "Interface\\ChatFrame\\ChatFrameExpandArrow"
local SORT_MENU = "SORT"
local COLLECTION_MENU = "HIDE_COLLECTIONS"
local MISC_MENU = "HIDE_MISC"
local SETTINGS_MENU = "CATALOGUE_SETTINGS"
local EXPANSION_MENU = "EXPANSIONS"
local SETTINGS = {
    { key = "catalogueQuickCollectionAssign", text = "Ctrl-click collection assignment",
      help = "Ctrl-click an object to add it to the last collection you chose." },
}
local SORT_OPTIONS = {
    { mode = "NAME", text = "Name (A-Z)" },
    { mode = "ID",   text = "Display ID" },
}
-- The multi-skin filter (Skins.lua): on by default.
local SKIN_TEXT = "Hide objects with multiple skins (appears white)"
local SKIN_HELP = "Hide models that take their textures from a skin, such as most creatures, armor and weapons. A gameobject can't choose a skin, so they show white."

local searchBox, filterButton, menuFrame
local suppress = false

-- DB view: Wiring bootstraps it, but a nil db must degrade to defaults, never error. ---------
local function View()
    local c = EditMode.db and EditMode.db.catalogue
    return c and c.view
end

local function FilterState()
    local c = EditMode.db and EditMode.db.catalogue
    return c and c.filters
end

function Filters.MiscCategories()
    local T, rows = EditMode.Cat.Taxonomy, {}
    if T and T.Categories then
        for _, entry in ipairs(T.Categories()) do
            if entry.workspace == "misc" then rows[#rows + 1] = entry end
        end
    end
    return rows
end

-- Misc shelves start hidden from All, old and newly introduced ones alike, except these: now
-- that the multi-skin filter (Skins.lua) hides their models that draw white.
local MISC_SHOWN_BY_DEFAULT = { weapon = true, armor = true, creature = true }
function Filters.IsMiscHiddenByDefault(id)
    return not MISC_SHOWN_BY_DEFAULT[id]
end

function Filters.IsMiscHidden(id)
    local f = FilterState()
    local hidden = f and f.hiddenMisc
    local saved = type(hidden) == "table" and hidden[id]
    if type(saved) == "boolean" then return saved end
    return Filters.IsMiscHiddenByDefault(id)
end

function Filters.SetMiscHidden(id, hidden)
    local T = EditMode.Cat.Taxonomy
    local entry = T and T.Get and T.Get(id)
    if not entry or entry.workspace ~= "misc" then return false end
    local f = FilterState()
    if not f then return false end
    if type(f.hiddenMisc) ~= "table" then f.hiddenMisc = {} end
    hidden = hidden and true or false
    if f.categoryEyes then f.categoryEyes[id] = not hidden end
    local changed = Filters.IsMiscHidden(id) ~= hidden
    f.hiddenMisc[id] = hidden
    if changed then EditMode.Cat.Fire("MISC_VISIBILITY_CHANGED", id, hidden) end
    return changed
end

-- Common grid/Files policy for the Catalogue All lens. Dedicated category and collection
-- views remain browsable regardless of these general-browse visibility preferences.
function Filters.IsHiddenFromCatalogue(id)
    local f = FilterState()
    local eyes = f and f.categoryEyes
    if type(eyes) == "table" and eyes[id] ~= nil then return eyes[id] == false end
    local T = EditMode.Cat.Taxonomy
    local entry = T and T.Get and T.Get(id)
    if entry and entry.workspace == "misc" then return Filters.IsMiscHidden(id) end
    return T and T.IsHiddenFromAll and T.IsHiddenFromAll(id) or false
end

function Filters.SetCategoryVisible(id, visible)
    local f = FilterState(); if not f then return false end
    f.categoryEyes = f.categoryEyes or {}
    visible = visible and true or false
    f.categoryEyes[id] = visible
    local T = EditMode.Cat.Taxonomy; local e = T and T.Get(id)
    if e and e.workspace == "misc" then f.hiddenMisc = f.hiddenMisc or {}; f.hiddenMisc[id] = not visible end
    EditMode.Cat.Fire("MISC_VISIBILITY_CHANGED", id, not visible)
    return true
end
function Filters.IsFavoritesHidden()
    local f = FilterState(); return f and f.favoritesHidden == true or false
end
function Filters.SetFavoritesHidden(hidden)
    local f = FilterState(); if not f then return end
    f.favoritesHidden = hidden and true or false
    EditMode.Cat.Fire("MISC_VISIBILITY_CHANGED", "favorites", hidden)
end
function Filters.GetWidgets() return searchBox, filterButton end
function Filters.MiscVisibilityKey()
    local hidden = {}
    for _, entry in ipairs(Filters.MiscCategories()) do
        if Filters.IsMiscHidden(entry.id) then hidden[#hidden + 1] = entry.id end
    end
    table.sort(hidden)
    local parts = {}
    for i = 1, #hidden do parts[i] = tostring(#hidden[i]) .. ":" .. hidden[i] end
    return table.concat(parts)
end

local function Sort()
    local v = View()
    return (v and v.sort) or "NAME"
end

-- Search box ---------------------------------------------------------------------------------
local function CommitText(text)
    text = tostring(text or "")
    local w = EditMode.Cat.Workspace
    if w and w.SetActiveSearchText then w.SetActiveSearchText(text) end
    local s = EditMode.Cat.Searcher
    if s and s.SetSearchText then s.SetSearchText(text) end
end

local function MakeSearchBox(panel)
    local b = CreateFrame("EditBox", "EpsilonEditModeCatalogueSearchBox", panel, "SearchBoxTemplate")
    b:SetHeight(SEARCH_H)
    b:SetPoint("TOPLEFT", panel, "TOPLEFT", 20, -5)
    b:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -160, -5)
    b:SetAutoFocus(false)
    if EditMode.Cat.SidePanel then
        if EditMode.Cat.Style then EditMode.Cat.Style.SearchField(b) end
        local instructions=b.Instructions
        if (type(instructions)=="table" or type(instructions)=="userdata") and type(instructions.SetText)=="function" then
            instructions:SetText("Search the catalogue")
        end
    end
    local last = ""
    b:HookScript("OnTextChanged", function(self, userInput)
        local text, was = self:GetText() or "", last
        last = text
        if suppress then return end                  -- our own clear: state already handled
        -- The template's clear button empties the box with SetText, so it arrives here as NOT
        -- userInput; emptying a non-empty box is always a clear and must commit. Keying off the
        -- transition (not the button) keeps this independent of the template's child names.
        if not userInput and not (text == "" and was ~= "") then return end
        CommitText(text)
    end)
    return b
end

function Filters.ClearSearchBox()
    Filters.SetSearchText("")
end

-- Visual-only workspace bridge. Workspace applies the matching Searcher query atomically after
-- the category and folder scopes are restored, so changing the box here must not commit.
function Filters.SetSearchText(text)
    if not searchBox then return end
    suppress = true
    searchBox:SetText(tostring(text or ""))
    suppress = false
end

function Filters.GetSearchText()
    return (searchBox and searchBox:GetText()) or ""
end

-- Filter dropdown ------------------------------------------------------------------------------
local function SetSort(mode)
    local v = View()
    if v then v.sort = mode end
    local s = EditMode.Cat.Searcher
    if s and s.SetSort then s.SetSort(mode) end
end

-- UIDropDownMenu hands the post-click state as the 4th arg for keepShownOnClick checkboxes;
-- derive it ourselves only if that ever arrives as something other than a boolean.
local function SetToggle(key, checked)
    local f = FilterState()
    if type(checked) ~= "boolean" then checked = not (f and f[key]) end
    if f then f[key] = checked end
    return checked
end

local function BuildMenu(_, level, menuList)
    if not level then return end
    local info
    if level == 1 and EditMode.Cat.SidePanel then
        for _, option in ipairs(SORT_OPTIONS) do
            local mode = option.mode
            info = UIDropDownMenu_CreateInfo(); info.text = option.text
            info.checked = Sort() == mode; info.func = function() SetSort(mode) end
            UIDropDownMenu_AddButton(info, level)
        end
        return
    end
    if level == 1 then
        info = UIDropDownMenu_CreateInfo()
        info.text = "Sort By"
        info.notCheckable = true
        info.hasArrow = true
        info.menuList = SORT_MENU
        UIDropDownMenu_AddButton(info, level)

        if UIDropDownMenu_AddSeparator then UIDropDownMenu_AddSeparator(level) end

        local f = FilterState()
        info = UIDropDownMenu_CreateInfo()
        info.text = "Favorites Only"
        info.isNotRadio = true
        info.keepShownOnClick = true
        info.checked = (f and f.favoritesOnly) or false
        info.func = function(_, _, _, checked)
            local s = EditMode.Cat.Searcher
            local on = SetToggle("favoritesOnly", checked)
            if s and s.SetFavoritesOnly then s.SetFavoritesOnly(on) end
        end
        UIDropDownMenu_AddButton(info, level)

        local Skins = EditMode.Cat.Skins
        if Skins then
            info = UIDropDownMenu_CreateInfo()
            info.text = SKIN_TEXT
            info.isNotRadio = true
            info.keepShownOnClick = true
            info.checked = Skins.IsHidden()
            info.tooltipTitle = SKIN_TEXT
            info.tooltipText = SKIN_HELP
            info.tooltipOnButton = true
            info.func = function(_, _, _, checked)
                if type(checked) ~= "boolean" then checked = not Skins.IsHidden() end
                Skins.SetHidden(checked)
            end
            UIDropDownMenu_AddButton(info, level)
        end

        if UIDropDownMenu_AddSeparator then UIDropDownMenu_AddSeparator(level) end

        info = UIDropDownMenu_CreateInfo()
        info.text = "Hide Collections"
        info.notCheckable = true
        info.hasArrow = true
        info.menuList = COLLECTION_MENU
        UIDropDownMenu_AddButton(info, level)
        info = UIDropDownMenu_CreateInfo()
        info.text = "Hide Misc"
        info.notCheckable = true
        info.hasArrow = true
        info.menuList = MISC_MENU
        UIDropDownMenu_AddButton(info, level)
        if EditMode.Cat.Expansions then
            info = UIDropDownMenu_CreateInfo()
            info.text = "Expansions"
            info.notCheckable = true
            info.hasArrow = true
            info.menuList = EXPANSION_MENU
            UIDropDownMenu_AddButton(info, level)
        end
        if UIDropDownMenu_AddSeparator then UIDropDownMenu_AddSeparator(level) end
        info = UIDropDownMenu_CreateInfo()
        info.text = "Catalogue Settings"
        info.notCheckable = true
        info.hasArrow = true
        info.menuList = SETTINGS_MENU
        UIDropDownMenu_AddButton(info, level)
    elseif level == 2 and menuList == SETTINGS_MENU then
        for _, setting in ipairs(SETTINGS) do
            local key = setting.key
            info = UIDropDownMenu_CreateInfo()
            info.text = setting.text
            info.isNotRadio = true
            info.keepShownOnClick = true
            info.checked = EditMode.GetOption and EditMode.GetOption(key) == true or false
            info.tooltipTitle = setting.text
            info.tooltipText = setting.help
            info.tooltipOnButton = true
            info.func = function(_, _, _, checked)
                if type(checked) ~= "boolean" then checked = not EditMode.GetOption(key) end
                if EditMode.SaveOption then EditMode.SaveOption(key, checked) end
            end
            UIDropDownMenu_AddButton(info, level)
        end
    elseif level == 2 and menuList == SORT_MENU then
        local current = Sort()
        for _, opt in ipairs(SORT_OPTIONS) do
            info = UIDropDownMenu_CreateInfo()
            info.text = opt.text
            info.isNotRadio = false
            info.checked = (current == opt.mode)
            info.func = function() SetSort(opt.mode) end
            UIDropDownMenu_AddButton(info, level)
        end
    elseif level == 2 and menuList == EXPANSION_MENU then
        local X = EditMode.Cat.Expansions
        local counts = X.Counts()
        for _, action in ipairs({ { "Show All", true }, { "Hide All", false } }) do
            info = UIDropDownMenu_CreateInfo()
            info.text = action[1]
            info.notCheckable = true
            info.func = function() X.SetAll(action[2]) end
            UIDropDownMenu_AddButton(info, level)
        end
        for _, group in ipairs(X.Groups()) do
            if not counts or (counts[group.id] or 0) > 0 then
                local id = group.id
                info = UIDropDownMenu_CreateInfo()
                info.text = group.name
                info.isNotRadio = true
                info.keepShownOnClick = true
                info.checked = not X.IsHidden(id)
                info.func = function(_, _, _, checked)
                    if type(checked) ~= "boolean" then checked = X.IsHidden(id) end
                    X.SetHidden(id, not checked)
                end
                UIDropDownMenu_AddButton(info, level)
            end
        end
    elseif level == 2 and menuList == MISC_MENU then
        for _, entry in ipairs(Filters.MiscCategories()) do
            local id = entry.id
            info = UIDropDownMenu_CreateInfo()
            info.text = entry.name
            info.isNotRadio = true
            info.keepShownOnClick = true
            info.checked = Filters.IsMiscHidden(id)
            info.tooltipTitle = entry.name
            info.tooltipText = "Hide this category from All. Open the category to browse it."
            info.tooltipOnButton = true
            info.func = function(_, _, _, checked)
                if type(checked) ~= "boolean" then checked = not Filters.IsMiscHidden(id) end
                Filters.SetMiscHidden(id, checked)
            end
            UIDropDownMenu_AddButton(info, level)
        end
    elseif level == 2 and menuList == COLLECTION_MENU then
        local C = EditMode.Cat.Collections
        local rows = C and type(C.Flatten) == "function" and C.Flatten() or {}
        if #rows == 0 then
            info = UIDropDownMenu_CreateInfo()
            info.text = "No collections yet"
            info.notCheckable = true
            info.disabled = true
            UIDropDownMenu_AddButton(info, level)
            return
        end
        for i = 1, #rows do
            local row = rows[i]
            local id = row.id
            local depth = tonumber(row.depth) or 0
            info = UIDropDownMenu_CreateInfo()
            info.text = string.rep("   ", depth) .. tostring(row.name or id)
            info.isNotRadio = true
            info.keepShownOnClick = true
            info.checked = C.IsHidden and C.IsHidden(id) or false
            info.tooltipTitle = C.PathString and C.PathString(id) or row.name
            info.tooltipText = "Hide these objects from All and categories. Open a collection to browse its full contents."
            info.tooltipOnButton = true
            info.func = function(_, _, _, checked)
                local current = C.IsHidden and C.IsHidden(id) or false
                if type(checked) ~= "boolean" then checked = not current end
                if C.SetHidden then C.SetHidden(id, checked) end
            end
            UIDropDownMenu_AddButton(info, level)
        end
    end
end

-- P4: UIMenuButtonStretchTemplate is unproven on 9.2.7 -- create it inside a pcall and fall
-- back to a plain backdrop button at the same metrics if the template is missing.
-- Anchors to `box` rather than the searchBox upvalue: Create publishes the box only after the
-- whole header strip is built (see Filters.Create).
local layoutsMenu
local SORT_ROW, EXPANSION_ROW, SKIN_ROW = 24, 22, 34
local function FilterBody()
    local X = EditMode.Cat.Expansions
    if not (X and X.IsActive()) then return "Sort by name or display ID, hide objects that show white, and show only the expansions you choose." end
    local shown, counts = {}, X.Counts()
    for _, group in ipairs(X.Groups()) do
        if not X.IsHidden(group.id) and (not counts or (counts[group.id] or 0) > 0) then shown[#shown + 1] = group.name end
    end
    return "Showing " .. (#shown > 0 and table.concat(shown, ", ") or "no expansions") .. "."
end
-- The filter button stays lit while an expansion filter hides models, not only while open.
function Filters.SyncFilterButton()
    local b = filterButton
    if not (b and b.SetToggled) then return end
    local X = EditMode.Cat.Expansions
    b.body = FilterBody()
    b:SetToggled((layoutsMenu and layoutsMenu:IsShown()) or (X and X.IsActive()) or false)
end
local function FormatCount(value)
    local text, replaced = tostring(math.floor(value)), 0
    repeat text, replaced = text:gsub("^(%d+)(%d%d%d)", "%1,%2") until replaced == 0
    return text
end
-- Rows for groups with no models stay hidden once the counts exist; before then every group shows.
local function LayoutExpansions(f)
    local X = EditMode.Cat.Expansions
    if not (f.ExpansionRows and X) then return end
    local counts = X.Counts()
    if not counts then X.EnsureIndex() end
    local y = f.ExpansionTop
    -- Until every model is sorted, say so: choices already apply once sorting finishes.
    if f.ExpansionStatus then
        f.ExpansionStatus:SetShown(not counts)
        if not counts then
            local done, total, building = X.IndexProgress()
            f.ExpansionStatus:SetText(building and total > 0
                and ("Sorting objects by expansion\226\128\166 " .. math.floor(done * 100 / total) .. "%")
                or "Waiting for the catalogue\226\128\166")
            f.ExpansionStatus:ClearAllPoints(); f.ExpansionStatus:SetPoint("TOPLEFT", 12, -(y + 4))
            y = y + EXPANSION_ROW
        end
    end
    for _, b in ipairs(f.ExpansionRows) do
        local count = counts and (counts[b.group] or 0) or nil
        local shown = not counts or count > 0
        b:SetShown(shown)
        if shown then
            b:ClearAllPoints(); b:SetPoint("TOPLEFT", 1, -y); y = y + EXPANSION_ROW
            b.Check:SetShown(not X.IsHidden(b.group))
            b.Count:SetText(count and FormatCount(count) or "")
        end
    end
    f:SetHeight(y + 6)
end
local function OpenLayoutsMenu(owner)
    local Style = EditMode.Cat.Style
    if layoutsMenu and layoutsMenu:IsShown() then layoutsMenu:Hide(); return end
    if not layoutsMenu then
        local f = CreateFrame("Frame", "EpsilonCatalogueFilters", owner:GetParent())
        layoutsMenu = f; f:Hide(); f:SetSize(230, 82); f:SetFrameStrata("FULLSCREEN_DIALOG"); f:SetFrameLevel(owner:GetParent():GetFrameLevel()+30); f:SetClampedToScreen(true); f:EnableMouse(true)
        Style.MenuSurface(f); Style.AdoptMenu(f, owner)
        local heading = Style.Text(f,11,"gold"); Style.MenuFont(heading,11,"gold"); heading:SetPoint("TOPLEFT",12,-8); heading:SetText("Sort by")
        Style.MenuRule(f,25)
        f.Rows = {}
        local function check(b)
            b.Check = b:CreateTexture(nil,"ARTWORK"); b.Check:SetSize(13,13); b.Check:SetPoint("LEFT",10,0); SheetTexture(b.Check, EditMode.MEDIA.."catalogue/layout-check.tga")
        end
        local function row(label, y, checked, click)
            local b = Style.Button(f,label,220,function() click(); f:Hide() end,true)
            b:SetPoint("TOPLEFT",1,-y); b:SetHeight(SORT_ROW)
            b.Label:ClearAllPoints(); b.Label:SetPoint("LEFT",29,0); Style.MenuFont(b.Label,11,"text")
            check(b)
            b.checked = checked; f.Rows[#f.Rows + 1] = b
        end
        for i, option in ipairs(SORT_OPTIONS) do
            local mode = option.mode
            row(option.text,26+(i-1)*SORT_ROW,function() return Sort()==mode end,function() SetSort(mode) end)
        end
        local bottom = 26 + #SORT_OPTIONS * SORT_ROW
        local Skins = EditMode.Cat.Skins
        if Skins then
            -- The multi-skin toggle, kept open like the expansion rows. Its label wraps to two lines.
            local top = bottom + 4
            Style.MenuRule(f, top)
            local b = Style.Button(f, SKIN_TEXT, 220, function(self)
                Skins.SetHidden(not Skins.IsHidden()); self.Check:SetShown(Skins.IsHidden())
            end, true)
            b:SetPoint("TOPLEFT", 1, -(top + 1)); b:SetHeight(SKIN_ROW)
            b.Label:ClearAllPoints(); b.Label:SetPoint("LEFT", 29, 0); b.Label:SetPoint("RIGHT", -10, 0)
            Style.MenuFont(b.Label, 11, "text"); b.Label:SetJustifyH("LEFT"); b.Label:SetWordWrap(true)
            b:HookScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:SetText(SKIN_TEXT, 1, 1, 1, 1, true)
                GameTooltip:AddLine(SKIN_HELP, .82, .82, .82, true); GameTooltip:Show()
            end)
            b:HookScript("OnLeave", function(self) if GameTooltip:IsOwned(self) then GameTooltip:Hide() end end)
            check(b)
            b.checked = Skins.IsHidden; f.Rows[#f.Rows + 1] = b; f.SkinRow = b
            bottom = top + 1 + SKIN_ROW
        end
        f:SetHeight(bottom + 6)
        local X = EditMode.Cat.Expansions
        if X then
            -- Expansion: one toggle per group, kept open for several picks, with All and None.
            local top = bottom + 4
            Style.MenuRule(f, top)
            local label = Style.Text(f,11,"gold"); Style.MenuFont(label,11,"gold"); label:SetPoint("TOPLEFT",12,-(top+8)); label:SetText("Expansion")
            local function action(text, width, visible)
                local b = Style.Button(f, text, width, function() X.SetAll(visible); LayoutExpansions(f) end, true)
                b:SetHeight(18); Style.MenuFont(b.Label, 10, "accent")
                return b
            end
            local none = action("None", 40, false); none:SetPoint("TOPRIGHT", -8, -(top+5))
            local all = action("All", 32, true); all:SetPoint("RIGHT", none, "LEFT", -2, 0)
            f.ExpansionTop, f.ExpansionRows = top + 27, {}
            f.ExpansionStatus = Style.Text(f, 10, "dim"); Style.MenuFont(f.ExpansionStatus, 10, "dim")
            for _, group in ipairs(X.Groups()) do
                local id = group.id
                local b = Style.Button(f, group.name, 220, function()
                    X.SetHidden(id, not X.IsHidden(id)); LayoutExpansions(f)
                end, true)
                b:SetHeight(EXPANSION_ROW)
                b.Label:ClearAllPoints(); b.Label:SetPoint("LEFT",29,0); Style.MenuFont(b.Label,11,"text")
                b.Count = Style.Text(b, 10, "dim"); Style.MenuFont(b.Count, 10, "dim"); b.Count:SetPoint("RIGHT", -12, 0)
                b.Count:SetJustifyH("RIGHT")
                if group.help then
                    b:HookScript("OnEnter", function(self)
                        GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:SetText(group.name, 1, 1, 1)
                        GameTooltip:AddLine(group.help, .82, .82, .82, true); GameTooltip:Show()
                    end)
                    b:HookScript("OnLeave", function(self) if GameTooltip:IsOwned(self) then GameTooltip:Hide() end end)
                end
                check(b)
                b.group = id; f.ExpansionRows[#f.ExpansionRows + 1] = b
            end
        end
        if UISpecialFrames then table.insert(UISpecialFrames,"EpsilonCatalogueFilters") end
        if owner.SetToggled then f:HookScript("OnHide", function() Filters.SyncFilterButton() end) end
    end
    layoutsMenu:ClearAllPoints(); layoutsMenu:SetPoint("TOPRIGHT",owner,"BOTTOMRIGHT",0,-6)
    for _, b in ipairs(layoutsMenu.Rows) do b.Check:SetShown(b.checked() and true or false) end
    LayoutExpansions(layoutsMenu)
    layoutsMenu:Show()
end
local function RefreshOpenMenu()
    if layoutsMenu and layoutsMenu:IsShown() then LayoutExpansions(layoutsMenu) end
    Filters.SyncFilterButton()
end
function Filters.CloseMenu() if layoutsMenu then layoutsMenu:Hide() end end

local function MakeFilterButton(panel, box)
    if EditMode.Cat.SidePanel and EditMode.Cat.Style then
        -- The inspector's square icon plate, lit while its menu is open or an expansion filter is on.
        local b = EditMode.Cat.Style.IconButton(panel, "filter", 24, "Sort and filter", FilterBody())
        b:SetScript("OnClick", function(self)
            OpenLayoutsMenu(self)
            Filters.SyncFilterButton()
        end)
        return b
    end
    local ok, b = pcall(CreateFrame, "Button", nil, panel, "UIMenuButtonStretchTemplate")
    if not ok or not b then
        b = CreateFrame("Button", nil, panel, "BackdropTemplate")
        b:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 16, edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        b:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    end
    if not b:GetFontString() then
        local fs = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("CENTER", -6, 0)      -- leaves the right lane to the arrow
        b:SetFontString(fs)
    end
    b:SetText(EditMode.Cat.SidePanel and "" or "Filter")
    b:SetSize(FILTER_W, FILTER_H)
    b:SetPoint("LEFT", box, "RIGHT", 10, 0)
    -- Both refs resolve off the panel (box's own right edge is panel-anchored too), so the pair
    -- pins the button to exactly FILTER_W at EVERY panel width -- do not collapse it to one point.
    b:SetPoint("RIGHT", panel, "RIGHT", -25, 0)

    if EditMode.Cat.SidePanel then
        local icon = b:CreateTexture(nil, "ARTWORK")
        SheetTexture(icon, EditMode.MEDIA .. "catalogue/layout-filter.tga"); icon:SetSize(18, 18); icon:SetPoint("CENTER")
        b:SetScript("OnClick", function(self) ToggleDropDownMenu(1, nil, menuFrame, self, 0, 0) end)
        return b
    end
    local arrow = b:CreateTexture(nil, "ARTWORK")
    local drawn = pcall(arrow.SetTexture, arrow, ARROW_TEX)   -- P5 fallback: a glyph
    if drawn and arrow:GetTexture() then
        arrow:SetSize(12, 12)
        arrow:SetPoint("RIGHT", b, "RIGHT", -5, 0)
    else
        arrow:Hide()
        local glyph = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        glyph:SetText("\226\150\188")   -- U+25BC
        glyph:SetPoint("RIGHT", b, "RIGHT", -5, 0)
    end

    b:SetScript("OnClick", function(self)
        ToggleDropDownMenu(1, nil, menuFrame, self, 0, 0)
    end)
    return b
end

function Filters.SyncFrameLevels()
    if not searchBox then return end
    local owner = searchBox:GetParent()
    searchBox:SetFrameLevel(owner:GetFrameLevel() + 3)
    filterButton:SetFrameLevel(owner:GetFrameLevel() + 3)
end

function Filters.Create(panel)
    if searchBox then return searchBox, filterButton end
    local box = MakeSearchBox(panel)
    -- Menu host only: never anchored, so the template's own widget art never draws. The list
    -- frames ToggleDropDownMenu shows are globals and do not need this frame positioned.
    menuFrame = CreateFrame("Frame", "EpsilonEditModeCatalogueFilterMenu", panel, "UIDropDownMenuTemplate")
    UIDropDownMenu_Initialize(menuFrame, BuildMenu, "MENU")
    filterButton = MakeFilterButton(panel, box)
    -- Explicitly above every same-level sibling in the header strip (the panel is draggable
    -- from its chrome): mouse arbitration between equal-level overlapping frames is not worth
    -- gambling the header widgets on.
    box:SetFrameLevel(panel:GetFrameLevel() + 3)
    filterButton:SetFrameLevel(panel:GetFrameLevel() + 3)
    -- Published last: searchBox is both the built flag and what ClearSearchBox drives, so a
    -- throw above must leave it nil rather than latch a header strip with no filter button.
    searchBox = box
    Filters.SyncFilterButton()
    return searchBox, filterButton
end

EditMode.Cat.Filters = Filters
if EditMode.Cat.On then
    EditMode.Cat.On("PANEL_HIDDEN", Filters.CloseMenu)
    EditMode.Cat.On("EXPANSION_FILTER_CHANGED", RefreshOpenMenu)
    EditMode.Cat.On("SKIN_FILTER_CHANGED", function()
        if layoutsMenu and layoutsMenu.SkinRow then
            layoutsMenu.SkinRow.Check:SetShown(EditMode.Cat.Skins.IsHidden())
        end
    end)
    EditMode.Cat.On("EXPANSION_INDEX_READY", RefreshOpenMenu)
    EditMode.Cat.On("EXPANSION_INDEX_PROGRESS", function()
        if layoutsMenu and layoutsMenu:IsShown() then LayoutExpansions(layoutsMenu) end
    end)
end
