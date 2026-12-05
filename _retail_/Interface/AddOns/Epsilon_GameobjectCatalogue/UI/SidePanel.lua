local ADDON, Catalogue = ...
-- The layouts side panel shares independent category IDs with classification and search.
-- Its presentation follows the catalogue design (design/catalogue-mockup): the Edit Mode
-- inspector's window, a sectioned sidebar, breadcrumb and folder bars over the grid, and one
-- Recent row that also carries the object being placed, Clear and the tile size.
local Side = {}
local panel, scroll, child, sideBar, title, header, folderButton, footRule, footEnd, status, recent
local recentHeading, recentClear, sizeControl, sizeButton, sizeMenu
local rows, specs, counts, recentCells, recentSlots = {}, {}, {}, {}, {}
local refreshPending, layoutBusy, narrow, menu, dialog, renameBox, recentKey, recentClassification, recentGeneration
local hiddenDirty
-- The menu, each dialog and each row's rename field are built once and repainted on every open.
local menuItems, menuSwatches, dialogs, shownFocus = {}, {}, {}, nil
local M = Catalogue.MEDIA .. "catalogue/"
-- Packed images are drawn from their sprite sheet (Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = Catalogue.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetCoord(texture, ...) local s = Catalogue.Sheets; if s then return s.TexCoord(texture, ...) end return texture:SetTexCoord(...) end
local Style = Catalogue.Cat.Style
-- Window geometry: an 11-unit pad, the 32-unit header strip and 9 units beneath it, 22-unit
-- bars 9 units apart, the grid 17 units past the sidebar, and the Recent row 75 units up.
local PAD, TOP, SEARCH_H, BAR_H, BAR_GAP, GRID_GAP = 11, 41, 24, 22, 9, 17
local SIDE_BAR_RIGHT = 9      -- the sidebar scrollbar's right edge, left of the grid column
local GRID_BOTTOM, FOOT_Y = 110, 75
local categories = {
    { key = "m2", name = "Doodads", cat = "m2", icon = "barrel" },
    { key = "wmo", name = "World Objects", cat = "wmo", icon = "castle" },
    { key = "spells", name = "FX", cat = "spells", icon = "sparkles" },
    { key = "decal", name = "Decals", cat = "decal", icon = "decal" },
    -- A lens (Interactables.lua): nothing is filed under it. Its eye keeps its models out of All.
    { key = "interact", name = "Interactable", cat = "interact", icon = "interact", lens = true },
    { key = "weapon", name = "Weapons", cat = "weapon", icon = "weapon", workspace = "misc" },
    { key = "armor", name = "Armor", cat = "armor", icon = "armor-stand", workspace = "misc" },
    { key = "creature", name = "Creatures", cat = "creature", icon = "wolf", workspace = "misc" },
    { key = "broken", name = "Broken", cat = "broken", icon = "checkered", workspace = "misc" },
    { key = "tile", name = "Tiles", cat = "tile", icon = "tile", workspace = "tiles" },
    { key = "plane", name = "Planes", cat = "plane", icon = "plane", workspace = "tiles" },
    { key = "water", name = "Watertiles", cat = "water", icon = "waves", workspace = "tiles" },
}
Side.CATEGORIES = categories
local function db()
    local c = Catalogue.db and Catalogue.db.catalogue
    if not c then return nil end
    c.sidePanel = c.sidePanel or {}; c.sidePanel.expanded = c.sidePanel.expanded or {}
    return c.sidePanel
end
local function text(parent, size, color) return Style.Text(parent, size, color) end
local function itext(parent, size, color) return Style.InspectorText(parent, size, color) end
local function surface(frame) Style.Surface(frame, "popup") end
local function button(parent, label, width, callback) return Style.Button(parent, label, width, callback) end
-- The store answers with short reasons. Players read these sentences instead.
local LIMIT = "The Catalogue holds as many collections as it can. Delete one to make room."
local COLLECTION_ERRORS = {
    ["blank name"] = "Enter a collection name.",
    ["invalid collection"] = "That collection no longer exists.",
    ["invalid target"] = "That collection no longer exists.",
    ["invalid parent"] = "That collection no longer exists.",
    ["patch collection"] = "Patch collections can't be changed.",
    ["cycle"] = "A collection can't go inside itself or one of its own sub-collections.",
    ["duplicate sibling name"] = "Every name there is taken. Choose another name.",
    ["collection hierarchy exceeds 32 levels"] = "Collections can nest at most 32 levels deep.",
    ["too many stored collections"] = LIMIT,
    ["too many collections"] = LIMIT,
    ["no collections to export"] = "There are no collections to share yet.",
    ["too many collections to export"] = "That is too many collections to share in one string.",
}
local function notify(err, action)
    local message = COLLECTION_ERRORS[err]
        or ("Couldn't %s the collection."):format(action or "change")
    if Catalogue.Feedback and Catalogue.Feedback.Warning then Catalogue.Feedback.Warning(message) end
end
-- A name taken where the collection lands gets the next free "Name (2)". Say why it changed.
local function renamedNotice(wanted, name, parent)
    local node = parent and Catalogue.Cat.Collections.Get(parent)
    local place = node and ('in "' .. tostring(node.name) .. '"') or "at the top level"
    local message = ('There is already a "%s" %s, so this one is named "%s".'):format(wanted, place, name)
    if Catalogue.Feedback and Catalogue.Feedback.Info then Catalogue.Feedback.Info(message) end
end
local function measure(label)
    local width = label.GetStringWidth and label:GetStringWidth()
    return tonumber(width) or #(label:GetText() or "") * 6
end
-- On this client GetStringHeight reports only the lines the label's current height holds, so
-- give it room for every line first. Returns the height of the text.
local function fitHeight(label, minimum)
    label:SetHeight(1000)
    local height = math.max(minimum or 1, math.ceil(tonumber((label:GetStringHeight())) or 0))
    label:SetHeight(height)
    return height
end
-- A single-line label that truncates shows its whole text on hover, and only while it is cut.
local function fullTextTip(label)
    local tip = CreateFrame("Frame", nil, label:GetParent())
    tip:SetAllPoints(label); tip:EnableMouse(true); tip:Hide()
    tip:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:SetText(label:GetText() or "", 1, 1, 1, true); GameTooltip:Show()
    end)
    local function leave(self) if GameTooltip:IsOwned(self) then GameTooltip:Hide() end end
    tip:SetScript("OnLeave", leave); tip:SetScript("OnHide", leave)
    label.FullTextTip = tip
end
-- Sets the label to its text's width, up to room.
local function fitRoom(label, room)
    label:SetWidth(0)
    local width = measure(label)
    label:SetWidth(math.max(1, math.min(width, room)))
    label.FullTextTip:SetShown(width > room)
end
-- A row's hover wash and selection highlight are 3-slice art. These groups give each pair the
-- Show/Hide/IsShown surface the row logic used when they were single textures.
local function artGroup(slices)
    local group = { slices = slices, shown = false }
    function group:SetShown(on) self.shown = on and true or false; Style.ShowSlices(self.slices, self.shown) end
    function group:Show() self:SetShown(true) end
    function group:Hide() self:SetShown(false) end
    function group:IsShown() return self.shown end
    return group
end
-- The breadcrumb bar: the view's icon, name and count, a rule, then its Hide/Show and Back to
-- All plates at the right. When the plates do not fit beside the name they wrap to a second
-- line, which moves the folder bar and the grid down. Returns the extra height.
local function layoutHeader(width)
    if not header then return 0 end
    local buttons = {}
    if header.ShowAll:IsShown() then buttons[#buttons + 1] = header.ShowAll end
    if header.Back:IsShown() then buttons[#buttons + 1] = header.Back end
    local controls = 0
    for i, b in ipairs(buttons) do controls = controls + b:GetWidth() + (i > 1 and 6 or 0) end
    -- A long name truncates rather than running under the count and plates; hover shows it all.
    local count = measure(header.Count)
    fitRoom(header.Label, width - 24 - 7 - count - 20)
    local name = 24 + measure(header.Label) + 7 + count
    local wrap = #buttons > 0 and name + 20 + controls > width
    local right
    for i = #buttons, 1, -1 do
        local b = buttons[i]
        b:ClearAllPoints()
        if right then b:SetPoint("RIGHT", right, "LEFT", -6, 0)
        else b:SetPoint("TOPRIGHT", header, "TOPRIGHT", 0, wrap and -(BAR_H + 4) or 0) end
        right = b
    end
    header.Rule:ClearAllPoints(); header.Rule:SetPoint("LEFT", header.Count, "RIGHT", 10, 0)
    if right and not wrap then header.Rule:SetPoint("RIGHT", right, "LEFT", -10, 0)
    else header.Rule:SetPoint("RIGHT", header, "TOPRIGHT", 0, -BAR_H / 2) end
    local height = wrap and 2 * BAR_H + 4 or BAR_H
    header:SetHeight(height)
    return height - BAR_H
end
function Side.IsHidden(spec)
    if spec.diagnostic then return false, false end
    local F, C = Catalogue.Cat.Filters, Catalogue.Cat.Collections
    if spec.collectionId then
        local path = C.GetPath(spec.collectionId)
        if not path then return false, false end
        local own = C.IsHidden(spec.collectionId)
        for i = 1, #path - 1 do if C.IsHidden(path[i]) then return true, not own end end
        return own, false
    end
    if spec.key == "favorites" then return F.IsFavoritesHidden(), false end
    return spec.key ~= "all" and F.IsHiddenFromCatalogue(spec.cat), false
end
function Side.ToggleEye(spec)
    if spec.diagnostic then return end
    local hidden = Side.IsHidden(spec)
    if spec.collectionId then Catalogue.Cat.Collections.SetHidden(spec.collectionId, not Catalogue.Cat.Collections.IsHidden(spec.collectionId))
    elseif spec.key == "favorites" then Catalogue.Cat.Filters.SetFavoritesHidden(not hidden)
    elseif spec.key ~= "all" then Catalogue.Cat.Filters.SetCategoryVisible(spec.key, hidden) end
    Side.Refresh()
end
-- Shared category presentation for the sidebar and the editor's picking filter.
-- Keep category identities here so consumers never maintain a second row list.
function Side.CategoryRows()
    local result, known = {}, {}
    for _, spec in ipairs(categories) do result[#result + 1] = spec; known[spec.cat] = true end
    local T = Catalogue.Cat.Taxonomy
    for _, row in ipairs(T and T.Categories and T.Categories() or {}) do
        if row.id ~= T.ALL and not known[row.id] and not row.diagnostic then
            result[#result + 1] = { key = row.id, name = row.name, cat = row.id, icon = "m2", workspace = row.workspace }
        end
    end
    return result
end
-- All, a rule, then sections: Categories, Favorites, the read-only collections patches add,
-- and the collections the player owns (whose New and Import controls share its heading).
-- Headings are rows too; Collections' heading stays the drop target for top-level moves.
function Side.BuildRows(includeCollapsed)
    local result = { { key = "all", name = "All", cat = "ALL", icon = "all" }, { divider = true, key = "all-divider" },
        { section = true, key = "categories", name = "Categories" } }
    for _, spec in ipairs(Side.CategoryRows()) do result[#result + 1] = spec end
    result[#result + 1] = { section = true, key = "favorites-section", name = "Favorites" }
    result[#result + 1] = { key = "favorites", name = "Favorites", cat = "ALL", icon = "star", favoritesOnly = true, workspace = "misc" }
    local C, saved = Catalogue.Cat.Collections, db()
    local function visit(nodes, depth, patch)
        for _, node in ipairs(nodes) do
            local isPatch = C.IsPatch(node.id)
            if depth > 0 or isPatch == patch then
                local children = C.GetChildren(node.id)
                local expanded = saved and saved.expanded[node.id] ~= false
                result[#result + 1] = { key = node.id, collectionId = node.id, name = node.name, parent = node.parent,
                    icon = #children > 0 and expanded and "folder-open" or "folder", color = C.GetColor(node.id),
                    patch = isPatch, depth = depth, children = #children, expanded = expanded, workspace = "collections", cat = "ALL" }
                if expanded or includeCollapsed then visit(children, depth + 1, patch) end
            end
        end
    end
    local roots = C and C.GetRoots() or {}
    for _, node in ipairs(roots) do
        if C.IsPatch(node.id) then
            result[#result + 1] = { section = true, key = "patch-collections", name = "Patch Collections" }
            visit(roots, 0, true)
            break
        end
    end
    result[#result + 1] = { section = true, key = "collections", name = "Collections" }
    if C then visit(roots, 0, false) end
    return result
end
function Side.GetFocus() local d = db(); return shownFocus or d and d.focus or "all" end
-- keepSaved shows a row without replacing the remembered focus.
function Side.Focus(spec, keepSaved)
    if type(spec) == "string" then
        local key = spec; spec = nil
        for _, row in ipairs(Side.BuildRows(true)) do if row.key == key then spec = row; break end end
    end
    if not spec or spec.section or spec.divider then return false end
    local d = db()
    if keepSaved then shownFocus = spec.key
    else shownFocus = nil; if d then d.focus = spec.key end end
    Catalogue.Cat.Workspace.SetSideFocus(spec)
    if menu then menu:Hide() end
    Side.Refresh(false)
    return true
end
function Side.RestoreFocus()
    local d = db()
    if Side.Focus(d and d.focus or "all") then return end
    -- A rejected collection store keeps its data for recovery, and the remembered focus with it.
    local C = Catalogue.Cat.Collections
    Side.Focus("all", C and C.IsAvailable and not C.IsAvailable())
end
local function iconPath(spec, selected)
    local name = spec.icon or "folder"
    if spec.collectionId and spec.color and spec.color ~= "gold" then name = name .. "-" .. spec.color
    elseif selected and not spec.collectionId and not spec.diagnostic and name ~= "star" then name = name .. "-gold" end
    return M .. "layout-" .. name .. ".tga"
end
-- A dialog already hidden along with its window hears no OnHide from Hide, so a close also stops
-- any work it has running: closing the Catalogue hides the window first.
function Side.CloseDialog()
    if not dialog then return end
    dialog:Hide()
    if dialog.StopWork then dialog.StopWork() end
end
-- One frame per dialog kind, built on first use. Returns it and whether it was just built, so the
-- caller adds its controls once and repaints them on later opens.
local function newDialog(kind, label)
    Side.CloseDialog()
    local f, created = dialogs[kind], false
    if not f then
        f, created = CreateFrame("Frame", nil, panel, "BackdropTemplate"), true
        f:SetSize(320, 306); f:SetFrameStrata("FULLSCREEN_DIALOG"); f:SetClampedToScreen(true); f:EnableMouse(true); surface(f)
        f.Heading = text(f, 14, { 1, 0.82, 0 }); f.Heading:SetPoint("TOPLEFT", 12, -12)
        Style.Close(f, Side.CloseDialog, true):SetPoint("TOPRIGHT", 3, 3)
        local desc = text(f, 11.5); desc:SetPoint("TOPLEFT", 12, -36); desc:SetPoint("TOPRIGHT", -12, -36)
        desc:SetWordWrap(true); desc:SetNonSpaceWrap(true); desc:SetJustifyV("TOP"); f.Description = desc
        dialogs[kind] = f
    end
    dialog = f
    Style.Escape(f, "EpsilonCatalogueCollectionDialog")
    f:ClearAllPoints(); f:SetPoint("TOPLEFT", panel, "TOPRIGHT", 10, -38)
    f:SetFrameLevel(panel:GetFrameLevel() + 30)
    f.Heading:SetText(label)
    return f, created
end
function Side.ShowDelete(spec)
    if not spec.collectionId or Catalogue.Cat.Collections.IsPatch(spec.collectionId) then return end
    local f, created = newDialog("delete", "Delete collection")
    if created then
        f:SetHeight(164)
        local yes = button(f, "Delete", 80, function()
            local target = f.spec
            local ok, err = Catalogue.Cat.Collections.Delete(target.collectionId)
            if not ok then notify(err, "delete"); return end
            if Side.GetFocus() == target.key then Side.Focus(target.parent or "all") end
            f:Hide()
        end); yes:SetPoint("BOTTOMRIGHT", -104, 14)
        button(f, "Cancel", 80, function() f:Hide() end):SetPoint("BOTTOMRIGHT", -14, 14)
    end
    f.spec = spec
    f.Description:SetText('Delete "' .. spec.name .. '"? Its sub-collections move up one level. Objects stay in the Catalogue.')
    f:Show()
end
local function codeBox(f)
    local sc = CreateFrame("ScrollFrame", nil, f)
    sc:SetPoint("TOPLEFT", 12, -92); sc:SetPoint("TOPRIGHT", -12, -92); sc:SetHeight(70)
    Style.Surface(sc, "input"); sc:EnableMouseWheel(true); sc:SetClipsChildren(true)
    local edit = CreateFrame("EditBox", nil, sc)
    edit:SetMultiLine(true); edit:SetAutoFocus(false); Style.Font(edit, 11.5, "text", true)
    edit:SetWidth(f:GetWidth() - 34); edit:SetTextInsets(5, 5, 4, 4); edit:SetMaxLetters(0)
    edit:SetScript("OnEscapePressed", function() f:Hide() end); sc:SetScrollChild(edit)
    sc:SetScript("OnMouseWheel", function(self, delta)
        self:SetVerticalScroll(math.max(0, math.min(math.max(0, edit:GetHeight() - self:GetHeight()), self:GetVerticalScroll() - delta * 26)))
    end)
    edit:HookScript("OnEditFocusGained", function() Style.Surface(sc, "input-focus") end)
    edit:HookScript("OnEditFocusLost", function() Style.Surface(sc, "input") end)
    return edit
end
function Side.ShowShare(spec)
    if spec.collectionId and Catalogue.Cat.Collections.IsPatch(spec.collectionId) then return false end
    local value, meta = Catalogue.Cat.Collections.Export(spec.collectionId)
    if not value then notify(meta, "share"); return end
    local f, created = newDialog("share", "Share collection")
    if created then
        f.Description:SetText("Copy this string and paste it wherever you share. It keeps names, objects and folder colors. Your eye preferences stay yours.")
        local edit = codeBox(f); f.Edit = edit
        edit:SetScript("OnTextChanged", function(self) if self:GetText() ~= f.value then self:SetText(f.value) end end)
        f.Info = text(f, 11); f.Info:SetPoint("TOPLEFT", 12, -174)
        button(f, "Select all", 92, function() edit:SetFocus(); edit:HighlightText() end):SetPoint("BOTTOMRIGHT", -104, 14)
        button(f, "Close", 80, function() f:Hide() end):SetPoint("BOTTOMRIGHT", -14, 14)
    end
    f.value = value
    f.Edit:SetText(value); f.Edit:HighlightText(); f.Edit:SetFocus()
    f.Info:SetText(tostring(meta.nodes) .. " collections, " .. tostring(meta.members) .. " object memberships")
    f:Show()
end
-- The checked string's contents: collections, then folder rules with the objects each adds.
local function importPreview(data)
    local folderRules = data.folderRules or {}
    local shown = #folderRules > 0 and 4 or 8
    local lines = { tostring(data.nodes) .. " collections, " .. tostring(data.members) .. " objects" }
    for i = 1, math.min(shown, #data.rows) do
        local r = data.rows[i]; lines[#lines + 1] = string.rep("  ", math.min(5, r.depth)) .. r.name .. " (" .. tostring(r.count) .. ")"
    end
    if #data.rows > shown then lines[#lines + 1] = "+ " .. tostring(#data.rows - shown) .. " more collections" end
    if #folderRules > 0 then
        lines[#lines + 1] = tostring(#folderRules) .. (#folderRules == 1 and " folder rule" or " folder rules")
            .. (data.folderCountsPending and ", counted once the object index has loaded"
                or (", " .. tostring(data.folderMembers) .. " objects"))
        for i = 1, math.min(2, #folderRules) do
            local rule = folderRules[i]
            lines[#lines + 1] = "  " .. rule.collection .. ": " .. rule.path
                .. (rule.count and (" (" .. tostring(rule.count) .. ")") or "")
        end
        if #folderRules > 2 then lines[#lines + 1] = "+ " .. tostring(#folderRules - 2) .. " more folder rules" end
    end
    local keywordRules = tonumber(data.keywordRules) or 0
    if keywordRules > 0 then
        lines[#lines + 1] = tostring(keywordRules) .. (keywordRules == 1 and " collection lists" or " collections list")
            .. " objects by keyword"
    end
    if data.missing > 0 then lines[#lines + 1] = "|cffffb266" .. tostring(data.missing) .. " objects are unavailable in this Catalogue. Their IDs will be kept.|r" end
    if data.availabilityPending then lines[#lines + 1] = "The object index is still loading; availability is not checked yet." end
    if data.limitError then lines[#lines + 1] = "|cffff6060Can't import: " .. data.limitError .. ".|r" end
    return table.concat(lines, "\n")
end
local IMPORT_EMPTY_PREVIEW = "A preview of the collection shows here once you paste its string."
function Side.ShowImport()
    local f, created = newDialog("import", "Import collection")
    if created then
        local C = Catalogue.Cat.Collections
        f.Description:SetText("Paste a collection string. Preview its contents before adding anything. Imported collections join the top level.")
        local edit = codeBox(f); f.Edit = edit
        local preview = text(f, 11); preview:SetPoint("TOPLEFT", 12, -176); preview:SetPoint("TOPRIGHT", -12, -176)
        preview:SetWordWrap(true); preview:SetNonSpaceWrap(true); preview:SetJustifyV("TOP"); f.Preview = preview
        -- A long check or import fills this bar under the preview's "n of m" line.
        local track = CreateFrame("Frame", nil, f)
        track:SetPoint("TOPLEFT", preview, "BOTTOMLEFT", 0, -6); track:SetPoint("TOPRIGHT", preview, "BOTTOMRIGHT", 0, -6)
        track:SetHeight(8); track:Hide(); f.Track = track
        track.Back = track:CreateTexture(nil, "BACKGROUND"); track.Back:SetAllPoints(track); track.Back:SetColorTexture(1, 1, 1, 0.1)
        local fill = track:CreateTexture(nil, "ARTWORK"); fill:SetPoint("TOPLEFT"); fill:SetPoint("BOTTOMLEFT")
        fill:SetColorTexture(1, 0.82, 0, 0.9); f.Fill = fill
        -- The dialog is as tall as its content, so it grows with the preview and the bar and its
        -- last lines stay clear of the buttons.
        function f.SetPreview(value)
            preview:SetText(value)
            f:SetHeight(176 + fitHeight(preview) + (track:IsShown() and 14 or 0) + 52)
        end
        function f.SetProgress(label, done, total, unit)
            track:Show()
            fill:SetWidth(math.max(1, (f:GetWidth() - 24) * math.min(1, done / math.max(1, total))))
            f.SetPreview(label .. ": " .. tostring(done) .. " of " .. tostring(total) .. unit)
        end
        -- Stops a running check or import; nothing reaches the store until an import's last step.
        local function stop()
            if f.job then f.job.Cancel() end
            f.job, f.check, f.approved = nil, nil, nil
            track:Hide()
        end
        local yes = button(f, "Import", 80, function()
            if f.job or not (f.check and f.check.package) or edit:GetText() ~= f.approved then return end
            f.Accept:Disable()
            f.job = C.ImportChecked(f.check, function(done, total)
                f.SetProgress("Importing", done, total, " objects")
            end, function(roots, err)
                f.job = nil; track:Hide()
                if not roots then
                    f.SetPreview(tostring(err))
                    -- An import that failed partway has used its check; only a refusal can retry.
                    if f.check.package then f.Accept:Enable() end
                    return
                end
                f:Hide(); Side.Focus(roots[1]); Side.Reveal(roots[1])
            end)
        end); yes:SetPoint("BOTTOMRIGHT", -104, 14); f.Accept = yes
        button(f, "Cancel", 80, function() f:Hide() end):SetPoint("BOTTOMRIGHT", -14, 14)
        f.serial = 0
        edit:SetScript("OnTextChanged", function(self)
            f.serial = f.serial + 1; local token, value = f.serial, self:GetText()
            stop(); yes:Disable()
            if value == "" then f.SetPreview(IMPORT_EMPTY_PREVIEW); return end
            f.SetPreview("Checking collection...")
            C_Timer.After(0.2, function()
                if token ~= f.serial or not f:IsShown() then return end
                local check
                check = C.CheckImport(value, function(done, total)
                    f.SetProgress("Checking collection", math.ceil(done / 1024), math.ceil(total / 1024), " KB")
                end, function(data, err)
                    f.job = nil; track:Hide()
                    if not data then f.SetPreview("Damaged collection: " .. tostring(err)); return end
                    f.SetPreview(importPreview(data))
                    if not data.limitError then f.check, f.approved = check, value; yes:Enable() end
                end)
                f.job = check
            end)
        end)
        -- Closing stops the work rather than finishing it: it has written nothing yet, and a
        -- closed dialog could no longer report the result or show the new collection.
        function f.StopWork() f.serial = f.serial + 1; stop() end
        -- Hiding with the whole UI (Alt-Z, a cinematic) is not a close: the dialog comes back with
        -- the UI, so its work carries on meanwhile.
        f:HookScript("OnHide", function() if not f:IsShown() then f.StopWork() end end)
        -- Text set while the UI was hidden may have measured wrongly, so fit it again on return.
        f:HookScript("OnShow", function() f.SetPreview(preview:GetText() or "") end)
    end
    -- A reopened dialog starts empty; checks queued by an earlier open are stale.
    f.serial, f.approved = f.serial + 1, nil
    f.Accept:Disable(); f.SetPreview(IMPORT_EMPTY_PREVIEW)
    f.Edit:SetText(""); f.Edit:SetFocus()
    f:Show()
end
-- Keyword rules, as in Epsilon Viewer's catalogues: the collection also lists every object whose
-- name holds one include word and no exclude word.
local KEYWORD_HELP = '"%s" also lists every object whose name contains one of these words. Separate words with spaces or commas. Epsilon Viewer shares them.'
local function keywordField(f, label, y)
    local caption = text(f, 11, "muted"); caption:SetPoint("TOPLEFT", 12, y); caption:SetText(label)
    local edit = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    Style.Field(edit); edit:SetAutoFocus(false); edit:SetMaxLetters(2000)
    edit:SetPoint("TOPLEFT", 12, y - 16); edit:SetPoint("TOPRIGHT", -12, y - 16); edit:SetHeight(24)
    return edit
end
function Side.ShowKeywords(spec)
    local C = Catalogue.Cat.Collections
    if not (spec and spec.collectionId) or C.IsPatch(spec.collectionId) or not C.SetKeywords then return false end
    local f, created = newDialog("keywords", "Collection keywords")
    if created then
        f:SetHeight(234)
        f.Include = keywordField(f, "Include names containing", -96)
        f.Exclude = keywordField(f, "Leave out names containing (optional)", -146)
        local function apply(include, exclude)
            local ok, err = C.SetKeywords(f.spec.collectionId, include, exclude)
            if ok or err == "unchanged" then f:Hide(); Side.Refresh() else notify(err, "change") end
        end
        local function save() apply(f.Include:GetText(), f.Exclude:GetText()) end
        for _, edit in ipairs({ f.Include, f.Exclude }) do
            edit:SetScript("OnEnterPressed", save)
            edit:SetScript("OnEscapePressed", function() f:Hide() end)
        end
        f.Include:SetScript("OnTabPressed", function() f.Exclude:SetFocus() end)
        f.Exclude:SetScript("OnTabPressed", function() f.Include:SetFocus() end)
        f.Remove = button(f, "Remove", 80, function() apply("", "") end)
        f.Remove:SetPoint("BOTTOMRIGHT", -194, 14)
        button(f, "Save", 80, save):SetPoint("BOTTOMRIGHT", -104, 14)
        button(f, "Cancel", 80, function() f:Hide() end):SetPoint("BOTTOMRIGHT", -14, 14)
    end
    f.spec = spec
    f.Description:SetText(KEYWORD_HELP:format(tostring(spec.name or "")))
    local include, exclude = C.GetKeywords(spec.collectionId)
    f.Remove:SetShown(include ~= nil)
    f.Include:SetText(table.concat(include or {}, ", "))
    f.Exclude:SetText(table.concat(exclude or {}, ", "))
    f:Show()
    f.Include:SetFocus(); f.Include:HighlightText()
    return true
end
-- Close a rename field without renaming. Its row (or the narrow rail's dialog) owns it.
local function closeRename(edit)
    if edit.dialog then edit.dialog:Hide() else edit:Hide() end
end
local function commitRename(edit)
    local C, id = Catalogue.Cat.Collections, edit.collectionId
    local node, typed = C.Get(id), edit:GetText() or ""
    local name, changed = C.FreeName(typed, node and node.parent, id)
    if not name then notify(changed, "rename"); return end
    local ok, err = C.Rename(id, name)
    if not (ok or err == "unchanged") then notify(err, "rename"); return end
    closeRename(edit); Side.Refresh()
    if ok and changed then renamedNotice(typed:match("^%s*(.-)%s*$"), name, node and node.parent) end
end
local function renameField(owner)
    local edit = CreateFrame("EditBox", nil, owner, "InputBoxTemplate")
    Style.Field(edit); edit:SetAutoFocus(true); edit:SetMaxLetters(80)
    edit:SetScript("OnEscapePressed", closeRename); edit:SetScript("OnEnterPressed", commitRename)
    return edit
end
function Side.Rename(spec, owner)
    if not spec.collectionId or Catalogue.Cat.Collections.IsPatch(spec.collectionId) then return end
    if renameBox then closeRename(renameBox) end
    local row
    for _, candidate in ipairs(rows) do if candidate.spec and candidate.spec.key == spec.key then row = candidate; break end end
    owner = owner or row
    if not owner then return end
    local edit
    if narrow then
        -- The rail's 32px row has no room for an inline editor.
        local f, created = newDialog("rename", "Rename collection")
        if created then
            f:SetHeight(132); f.Description:Hide()
            edit = renameField(f); edit.dialog = f; f.Edit = edit
            edit:SetPoint("TOPLEFT",12,-44); edit:SetPoint("TOPRIGHT",-12,-44); edit:SetHeight(24)
            button(f,"Save",80,function() commitRename(edit) end):SetPoint("BOTTOMRIGHT",-102,12)
            button(f,"Cancel",80,function() f:Hide() end):SetPoint("BOTTOMRIGHT",-12,12)
        end
        edit = f.Edit
        f:Show(); edit:Show()
    else
        edit = owner.renameField
        if not edit then
            edit = renameField(owner); owner.renameField = edit
            edit:HookScript("OnHide", function()
                if owner.renameBox ~= edit then return end
                owner.renameBox = nil
                owner.Label:SetShown(not owner.strip)
                owner.Count:SetShown(not owner.strip and not owner.spec.section)
            end)
        end
        edit:ClearAllPoints()
        edit:SetPoint("LEFT", 28 + (spec.depth or 0) * 12 + (spec.collectionId and 8 or 0), 0); edit:SetPoint("RIGHT", -26, 0); edit:SetHeight(20)
        owner.renameBox = edit
        owner.Label:Hide(); owner.Count:Hide()
        edit:Show()
    end
    renameBox, edit.collectionId = edit, spec.collectionId
    edit:SetText(spec.name); edit:HighlightText(); edit:SetFocus()
end
function Side.NewCollection(parent, payload)
    local C = Catalogue.Cat.Collections
    local name, err = C.FreeName("New collection", parent)
    local id
    if name then id, err = C.Create(name, parent) end
    if not id then notify(err, "create"); return false end
    if payload then C.SetMember(id, payload.fileid, true) end
    if parent and db() then db().expanded[parent] = true end
    Side.Focus(id)
    -- A new collection often lands below the fold: scroll to it before its name field opens.
    C_Timer.After(0, function()
        for _, spec in ipairs(Side.BuildRows()) do if spec.key == id then Side.Reveal(id); Side.Rename(spec); break end end
    end)
    return true
end
local MENU_COLORS = { { 232, 180, 64 }, { 217, 87, 74 }, { 232, 135, 58 }, { 108, 191, 79 }, { 63, 188, 174 },
    { 90, 143, 224 }, { 164, 107, 224 }, { 224, 107, 169 }, { 163, 167, 174 } }
-- Built on the first open, then repainted: one frame and one outside-click registration for the
-- whole session. Rows and swatches act on the spec of the open menu.
function Side.OpenMenu(spec, owner)
    if menu then menu:Hide() end
    if spec.key == "all" or spec.diagnostic then return end
    if not menu then
        menu = CreateFrame("Frame", nil, panel, "BackdropTemplate")
        menu:Hide()
        Style.Escape(menu, "EpsilonCatalogueCollectionMenu")
        menu:SetSize(230,32); menu:SetFrameStrata("FULLSCREEN_DIALOG"); menu:SetClampedToScreen(true); menu:EnableMouse(true)
        Style.MenuSurface(menu)
        menu.Heading = text(menu, 11, "gold"); Style.MenuFont(menu.Heading,11,"gold"); menu.Heading:SetPoint("TOPLEFT", 12, -8); menu.Heading:SetWidth(206)
        Style.MenuRule(menu,25)
    end
    menu.spec, menu.egOwner = spec, owner
    menu:ClearAllPoints(); menu:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", 0, -2)
    menu:SetFrameLevel(panel:GetFrameLevel()+30)
    Style.AdoptMenu(menu, owner)
    -- The menu widens for a long collection name; its rows follow.
    menu.Heading:SetWidth(0); menu.Heading:SetText(spec.name)
    local width = math.max(230, math.ceil(measure(menu.Heading)) + 24)
    menu:SetWidth(width); menu.Heading:SetWidth(width - 24)
    local y, used = 26, 0
    local function item(label, fn)
        used = used + 1
        local b = menuItems[used]
        if not b then
            b = Style.Button(menu, label, 228, function() menu:Hide(); b.action() end, true)
            menuItems[used] = b
            b:SetHeight(24); b.Label:ClearAllPoints(); b.Label:SetPoint("LEFT", 11, 0); Style.MenuFont(b.Label, 11, "text")
        end
        b.action = fn; b.Label:SetText(label); b:SetWidth(width - 2)
        b:ClearAllPoints(); b:SetPoint("TOPLEFT", 1, -y); b:Show(); y = y + 24
    end
    if spec.key ~= "all" then item(Side.IsHidden(spec) and "Show" or "Hide", function() Side.ToggleEye(spec) end) end
    if spec.collectionId then
        if not Catalogue.Cat.Collections.IsPatch(spec.collectionId) then
            item("New sub-collection", function() Side.NewCollection(spec.collectionId) end)
            item("Rename", function() Side.Rename(spec, owner) end)
            item("Keywords", function() Side.ShowKeywords(spec) end)
            item("Share", function() Side.ShowShare(spec) end)
            item("Delete", function() Side.ShowDelete(spec) end)
        end
    end
    for i = used + 1, #menuItems do menuItems[i]:Hide() end
    if spec.collectionId then
        if not menu.colorLabel then
            menu.colorRule = Style.MenuRule(menu, 0)
            menu.colorLabel = text(menu, 10.5); Style.MenuFont(menu.colorLabel,10.5,"muted"); menu.colorLabel:SetText("Folder color")
            for i, color in ipairs(MENU_COLORS) do
                local key = Catalogue.Cat.Collections.COLORS[i]
                local b = button(menu, "", 18, function() Catalogue.Cat.Collections.SetColor(menu.spec.collectionId, key); menu:Hide() end)
                b:SetSize(18, 18)
                Style.ClearSurface(b); b:SetBackdrop({bgFile="Interface/Buttons/WHITE8X8",edgeFile="Interface/Buttons/WHITE8X8",edgeSize=1})
                b:SetBackdropColor(color[1] / 255, color[2] / 255, color[3] / 255, 1)
                b:SetScript("OnEnter", function(self) GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:SetText(key); GameTooltip:Show() end)
                b:SetScript("OnLeave", function() GameTooltip:Hide() end)
                b.key, menuSwatches[i] = key, b
            end
        end
        menu.colorRule:ClearAllPoints(); menu.colorRule:SetPoint("TOPLEFT",10,-(y+3)); menu.colorRule:SetPoint("TOPRIGHT",-10,-(y+3)); y=y+8
        menu.colorLabel:ClearAllPoints(); menu.colorLabel:SetPoint("TOPLEFT", 10, -y - 3); y = y + 23
        local current = Catalogue.Cat.Collections.GetColor(spec.collectionId)
        for i, b in ipairs(menuSwatches) do
            b:ClearAllPoints(); b:SetPoint("TOPLEFT", 10 + (i - 1) * 24, -y)
            if current == b.key then b:SetBackdropBorderColor(1,1,1,1) else b:SetBackdropBorderColor(0,0,0,.55) end
        end
        y = y + 27
    end
    if menu.colorLabel then
        menu.colorRule:SetShown(spec.collectionId ~= nil); menu.colorLabel:SetShown(spec.collectionId ~= nil)
        for _, b in ipairs(menuSwatches) do b:SetShown(spec.collectionId ~= nil) end
    end
    menu:SetHeight(y + 7)
    menu:Show()
end
local function isHeading(spec) return spec and (spec.section or spec.divider) and true or false end
-- The eye shows on a hidden row and on a hovered one; it brightens under the pointer and dims
-- when an ancestor collection's eye is what hides the row.
local function paintEye(row)
    local spec = row.spec
    if not spec or isHeading(spec) then return end
    local hidden, inherited = Side.IsHidden(spec)
    Style.Glyph(row.Eye.Icon, hidden and "eyeoff" or "eye")
    row.Eye.Icon:SetVertexColor(unpack(Style.COLORS.cream))
    row.Eye.Icon:SetAlpha(inherited and .35 or row.Eye.over and 1 or hidden and .75 or .45)
end
local function setHovered(row, hovered, deferEye)
    local spec = row.spec
    row.hovered = not not (hovered and spec and not isHeading(spec))
    row.Hover:SetShown(row.hovered and Side.GetFocus() ~= spec.key)
    -- Keep the eye available until the next update when moving from its parent
    -- into the child button. The child's OnEnter can retain it in the meantime.
    row.refreshHover = deferEye or nil
    if deferEye then return end
    local hidden = spec and not isHeading(spec) and Side.IsHidden(spec)
    row.Eye:SetShown(spec and not isHeading(spec) and not spec.diagnostic and spec.key ~= "all"
        and (hidden or row.tourEye or not row.strip and row.hovered) or false)
    paintEye(row)
end
local function paint(row, spec, strip)
    if row.renameBox and (strip or row.renameBox.collectionId ~= spec.collectionId) then row.renameBox:Hide() end
    if row.spec and row.spec.key ~= spec.key then
        row.hovered, row.refreshHover, row.Eye.over, row.tourEye = nil, nil, nil, nil
    end
    row.spec = spec; row.strip = strip
    local editing = row.renameBox and row.renameBox:IsShown()
    local selected = Side.GetFocus() == spec.key
    local heading = isHeading(spec)
    if strip then row:SetHeight(heading and 10 or 30)
    else row:SetHeight(spec.divider and 1 or spec.section and 13 or 24) end
    -- Background is drop feedback only; selection is the gold highlight (Mark).
    row.Background:SetColorTexture(1, .82, 0, 0)
    setHovered(row, row.hovered)
    row.Mark:SetShown(selected and not heading)
    row.Icon:SetShown(not heading); row.Icon:ClearAllPoints()
    if not heading then
        SheetTexture(row.Icon, iconPath(spec, selected)); row.Icon:SetSize(strip and 18 or 16, strip and 18 or 16)
        row.Icon:SetPoint("LEFT", strip and 7 or 8 + (spec.depth or 0) * 12 + (spec.collectionId and 8 or 0), 0)
    end
    row.Label:ClearAllPoints()
    if spec.section then
        row.Label:SetText(spec.name:upper()); Style.InspectorFont(row.Label, 10, "accent")
        row.Label:SetPoint("LEFT", 0, 0)
    else
        row.Label:SetText(spec.name or ""); Style.InspectorFont(row.Label, 11, selected and "title" or "body")
        row.Label:SetPoint("LEFT", row.Icon, "RIGHT", 8, 0); row.Label:SetPoint("RIGHT", row.Count, "LEFT", -6, 0)
    end
    row.Label:SetShown(not strip and not editing and not spec.divider)
    -- Headings carry a rule: after the label, or across the row for the divider under All and
    -- for every heading on the narrow rail. Collections' rule stops at its New control.
    row.Rule:ClearAllPoints()
    if spec.divider or (spec.section and strip) then
        row.Rule:SetPoint("LEFT", strip and 6 or 0, 0); row.Rule:SetPoint("RIGHT", strip and -6 or 0, 0)
    elseif spec.section then
        row.Rule:SetPoint("LEFT", row.Label, "RIGHT", 8, 0)
        if spec.key == "collections" and Side.New then row.Rule:SetPoint("RIGHT", Side.New, "LEFT", -7, 0)
        else row.Rule:SetPoint("RIGHT", 0, 0) end
    end
    row.Rule:SetShown(heading)
    row.Count:SetText(counts[spec.key] ~= nil and tostring(counts[spec.key]) or "")
    row.Count:SetShown(not strip and not heading and not editing)
    row.Count:ClearAllPoints(); row.Count:SetPoint("RIGHT", spec.key == "all" and -8 or -28, 0)
    -- The rail has no section headings, so a patch's collection keeps its corner mark there.
    row.PatchEdge:SetShown(strip and spec.patch or false); row.PatchMark:SetShown(strip and spec.patch or false)
    row.Eye:SetSize(strip and 13 or 17, strip and 13 or 17); row.Eye:ClearAllPoints()
    row.Eye:SetPoint(strip and "BOTTOMRIGHT" or "RIGHT", row, strip and "BOTTOMRIGHT" or "RIGHT", strip and -1 or -6, 0)
    paintEye(row)
    row.Twisty:SetShown(not strip and not heading and (spec.children or 0) > 0)
    row.Twisty:ClearAllPoints(); row.Twisty:SetPoint("LEFT", 2 + (spec.depth or 0) * 12, 0)
    if spec.expanded then SheetCoord(row.Twisty.Icon, 0, 1, 1, 1, 0, 0, 1, 0) else SheetCoord(row.Twisty.Icon, 0, 1, 0, 1) end
end
local function makeRow(parent)
    local row = CreateFrame("Button", nil, parent)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp"); row:RegisterForDrag("LeftButton")
    row.Background = row:CreateTexture(nil, "BACKGROUND"); row.Background:SetAllPoints(row); row.Background:SetColorTexture(1, .82, 0, 0)
    local hover, selected = Style.RowArt(row)
    row.Hover, row.Mark = artGroup(hover), artGroup(selected)
    row.DropLine = row:CreateTexture(nil, "OVERLAY"); row.DropLine:SetHeight(2); row.DropLine:SetColorTexture(1, 0.82, 0, 1); row.DropLine:Hide()
    row.Icon = row:CreateTexture(nil, "ARTWORK")
    row.Label = itext(row, 11); row.Label:SetHeight(16)
    row.Count = itext(row, 10, "muted"); row.Count:SetJustifyH("RIGHT")
    row.Rule = Style.Rule(row); row.Rule:Hide()
    -- On the narrow rail a patch's collection carries a small teal square on its icon's corner.
    row.PatchEdge = row:CreateTexture(nil, "OVERLAY", nil, 6); row.PatchEdge:SetSize(8, 8); row.PatchEdge:SetColorTexture(.055, .043, .027, 1)
    row.PatchEdge:SetPoint("TOPLEFT", row.Icon, "TOPLEFT", -4, 3); row.PatchEdge:Hide()
    row.PatchMark = row:CreateTexture(nil, "OVERLAY", nil, 7); row.PatchMark:SetSize(6, 6); row.PatchMark:SetColorTexture(.263, .776, .702, 1)
    row.PatchMark:SetPoint("CENTER", row.PatchEdge); row.PatchMark:Hide()
    row.Eye = CreateFrame("Button", nil, row); row.Eye.Icon = row.Eye:CreateTexture(nil, "ARTWORK"); row.Eye.Icon:SetAllPoints(row.Eye)
    row.Eye:SetScript("OnClick", function() Side.ToggleEye(row.spec) end)
    row.Eye:SetScript("OnEnter", function(self)
        self.over = true; setHovered(row, true)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:SetText(Side.IsHidden(row.spec) and "Show" or "Hide"); GameTooltip:Show()
    end); row.Eye:SetScript("OnLeave", function(self) self.over = nil; setHovered(row, false, true); GameTooltip:Hide() end)
    row.Twisty = CreateFrame("Button", nil, row); row.Twisty:SetSize(12, 24)
    row.Twisty.Icon = row.Twisty:CreateTexture(nil, "ARTWORK"); SheetTexture(row.Twisty.Icon, M .. "layout-chevron.tga")
    row.Twisty.Icon:SetSize(10, 10); row.Twisty.Icon:SetPoint("CENTER")
    row.Twisty:SetScript("OnClick", function() local d = db(); d.expanded[row.spec.key] = not row.spec.expanded; Side.Refresh(false) end)
    row.Twisty:SetScript("OnEnter", function() setHovered(row, true) end)
    row.Twisty:SetScript("OnLeave", function() setHovered(row, false, true) end)
    row:SetScript("OnClick", function(_, mouse)
        if row.dragged then row.dragged = nil; return end
        if isHeading(row.spec) then return end
        if mouse == "RightButton" then Side.OpenMenu(row.spec, row)
        elseif Side.Focus(row.spec) and Catalogue.UISound then
            -- Retail's catalog: All is its back button, nested rows are subcategories.
            local spec = row.spec
            Catalogue.UISound(spec.key == "all" and "categoryDeselect"
                or (spec.depth or 0) > 0 and "subcategorySelect" or "categorySelect")
        end
    end)
    row:SetScript("OnMouseDown", function() row.dragged = nil end)
    row:SetScript("OnDragStart", function()
        if row.spec.collectionId and Catalogue.Cat.CollectionDrag.BeginCollection(row.spec.collectionId, row) then row.dragged = true end
    end)
    row:SetScript("OnDragStop", function() Catalogue.Cat.CollectionDrag.Finish() end)
    row:SetScript("OnUpdate", function()
        -- Clear missed leaves after scrolling or moving the panel. Geometry
        -- may revoke a hover, but only enter events can acquire one.
        if row.hovered and (not MouseIsOver(row) or row:GetParent() == child and not MouseIsOver(scroll)) then
            setHovered(row, false)
            if GameTooltip:IsOwned(row) then GameTooltip:Hide() end
        elseif row.refreshHover then
            setHovered(row, row.hovered)
        end
        local D = Catalogue.Cat.CollectionDrag; local value = D.GetPayload()
        local hovered = value and row.spec and MouseIsOver(row) and MouseIsOver(scroll)
            and not (row.spec.collectionId and Catalogue.Cat.Collections.IsPatch(row.spec.collectionId))
            and (row.spec.collectionId or row.spec.key == "collections" or row.spec.key == "favorites")
        if hovered then
            local zone = value.kind == "collection" and D.Zone(row) or "inside"
            row.Background:SetColorTexture(1, 0.82, 0, 0.18)
            row.DropLine:ClearAllPoints()
            row.DropLine:SetPoint(zone == "after" and "BOTTOMLEFT" or "TOPLEFT")
            row.DropLine:SetPoint(zone == "after" and "BOTTOMRIGHT" or "TOPRIGHT")
            row.DropLine:SetShown(zone ~= "inside")
            row.wasDrop = true
        elseif row.wasDrop then row.wasDrop = nil; row.DropLine:Hide(); paint(row, row.spec, row.strip) end
    end)
    row:SetScript("OnEnter", function()
        setHovered(row, true)
        if not isHeading(row.spec) then
            if Catalogue.UISound then Catalogue.UISound("categoryHover", nil, 0.03) end
            GameTooltip:SetOwner(row, "ANCHOR_RIGHT"); GameTooltip:SetText(row.spec.name)
            if row.strip then
                GameTooltip:EnableMouse(false)
            else
                GameTooltip:AddLine("Click to look only at this category.", 1, 1, 1, true)
                if row.spec.patch then GameTooltip:AddLine("Collection added by a patch", .56, .88, .82, true) end
                local C, include, exclude = Catalogue.Cat.Collections, nil, nil
                if row.spec.collectionId and C and C.GetKeywords then include, exclude = C.GetKeywords(row.spec.collectionId) end
                if include then
                    local matched = C.GetKeywordMatchCount(row.spec.collectionId)
                    local accent, muted = Style.COLORS.accent, Style.COLORS.muted
                    GameTooltip:AddLine("Lists names with: " .. table.concat(include, ", ")
                        .. (matched and (" (" .. matched .. ")") or ""), accent[1], accent[2], accent[3], true)
                    if #exclude > 0 then
                        GameTooltip:AddLine("Leaves out: " .. table.concat(exclude, ", "), muted[1], muted[2], muted[3], true)
                    end
                end
            end
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function() setHovered(row, false, true); GameTooltip:Hide() end)
    row:SetScript("OnHide", function()
        -- A removed collection no longer has a visibility path. Cleanup only clears row state.
        row.hovered, row.refreshHover, row.wasDrop = nil, nil, nil
        row.Hover:Hide(); row.Eye:Hide(); row.DropLine:Hide()
        if row.renameBox then row.renameBox:Hide() end
        if GameTooltip:IsOwned(row) then GameTooltip:Hide() end
    end)
    return row
end
-- "TILE SIZE" and its slider, for the Recent row and for the rail's flyout.
local SIZE_LABEL, SIZE_GAP, SIZE_TRACK = 53, 10, 120 -- the label is 51.5 wide
local function makeSizeControl(parent)
    local P = Catalogue.Cat.Panel
    -- An open Edit Mode Settings window shows the same setting, so its slider follows this one.
    local function release()
        P.ReleaseWindow()
        local editor = Catalogue.GetEditor and Catalogue.GetEditor()
        local settings = editor and editor.DockSettings
        if settings and settings.Refresh then settings.Refresh() end
    end
    local control = CreateFrame("Frame", nil, parent)
    control.Slider = Style.Slider(control, SIZE_TRACK, {
        min = Catalogue.TILE_SIZE_MIN, max = Catalogue.TILE_SIZE_MAX, step = Catalogue.TILE_SIZE_STEP,
        format = "%d%%", tooltip = "Tile size", body = "%s. Drag to change how big the previews are.",
        onStart = P.HoldWindow, onStop = release,
        onChange = function(percent) Catalogue.SaveOption("catalogueTileSize", percent) end,
    })
    control.Slider:SetPoint("RIGHT")
    control.Label = itext(control, 10, "accent"); control.Label:SetText("TILE SIZE")
    control.Label:SetPoint("RIGHT", control.Slider, "LEFT", -SIZE_GAP, 0)
    control:SetSize(SIZE_LABEL + SIZE_GAP + SIZE_TRACK, control.Slider:GetHeight())
    return control
end
local function showTileSize()
    local percent = Catalogue.GetOption("catalogueTileSize")
    sizeControl.Slider:SetValue(percent)
    if sizeMenu then sizeMenu.Control.Slider:SetValue(percent) end
    sizeButton.body = percent .. "%"
end
-- The rail has no room for the slider, so its button opens the same one above it.
local function toggleSizeMenu()
    if sizeMenu and sizeMenu:IsShown() then sizeMenu:Hide(); return end
    if not sizeMenu then
        local f = CreateFrame("Frame", nil, panel)
        f:Hide(); f:SetClampedToScreen(true); f:EnableMouse(true)
        f.Control = makeSizeControl(f); f.Control:SetPoint("CENTER")
        f:SetSize(f.Control:GetWidth() + 24, 44); f:SetPoint("BOTTOMRIGHT", sizeButton, "TOPRIGHT", 10, 6)
        Style.MenuSurface(f)
        Style.Escape(f, "EpsilonCatalogueTileSizeMenu"); Style.AdoptMenu(f, sizeButton)
        -- The open flyout is where the button's tooltip would be.
        f:HookScript("OnShow", function() sizeButton.tooltip = nil; sizeButton:SetToggled(true) end)
        f:HookScript("OnHide", function() sizeButton.tooltip = "Tile size"; sizeButton:SetToggled(false) end)
        sizeMenu = f
    end
    -- The window hands its own layer down when its parent changes, so take this one on every open.
    sizeMenu:SetFrameStrata("FULLSCREEN_DIALOG"); sizeMenu:SetFrameLevel(panel:GetFrameLevel() + 30)
    GameTooltip:Hide()
    showTileSize()
    sizeMenu:Show()
end
-- The Recent row. Over the sidebar: RECENT, then a rule or the object being placed, then Clear.
-- Over the grid: a rule, then the tile size, which ends level with the tiles. The rail only has
-- room for RECENT, so Clear, the rule or placed object, and the tile size button go over the grid.
function Side.LayoutFoot()
    if not (panel and sizeButton) then return end
    local P = Catalogue.Cat.Panel
    local part = narrow and P.METRICS.RAIL_W or P.METRICS.SIDE_W
    local main, sideEnd = GRID_GAP + part + P.SideLane(part), 12 + part - 4
    local gridEnd = panel:GetWidth() - 22
    recentHeading:ClearAllPoints(); recentHeading:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 12, FOOT_Y)
    recentHeading:SetWidth(part - 4)
    -- Positions on RECENT's line, from the window's left edge.
    local function place(region, point, x) region:SetPoint(point, recentHeading, "LEFT", x - 12, 0) end
    local function line(rule, from, to)
        rule:ClearAllPoints(); rule:SetShown(to > from)
        place(rule, "LEFT", from); place(rule, "RIGHT", math.max(from, to))
    end
    sizeControl:SetShown(not narrow); sizeButton:SetShown(narrow and true or false)
    if sizeMenu and not narrow then sizeMenu:Hide() end
    showTileSize()
    local clearWidth = recentClear:IsShown() and measure(recentClear.Label) or nil
    local labelEnd = 12 + measure(recentHeading.Label) + 8
    -- The name being placed has the room from `from` to `nameEnd`, and cuts off past it. The rule
    -- there takes what is left.
    local rule, from, nameEnd, ruleEnd
    recentClear:ClearAllPoints(); recentClear.Label:ClearAllPoints()
    if narrow then
        place(recentClear, "LEFT", main); recentClear.Label:SetPoint("LEFT")
        line(recentHeading.Rule, labelEnd, sideEnd)
        rule, from = footRule, main + (clearWidth and clearWidth + 8 or 0)
        nameEnd = gridEnd - sizeButton:GetWidth() - 10; ruleEnd = nameEnd
    else
        place(recentClear, "RIGHT", sideEnd); recentClear.Label:SetPoint("RIGHT")
        line(footRule, main, gridEnd - sizeControl:GetWidth() - 10)
        rule, from = recentHeading.Rule, labelEnd
        nameEnd = sideEnd - (clearWidth and clearWidth + 12 or 0)
        ruleEnd = sideEnd - (clearWidth and clearWidth + 8 or 0)
    end
    status:SetWidth(0); status:ClearAllPoints(); place(status, "RIGHT", nameEnd)
    if (status:GetText() or "") ~= "" then
        local name, room = measure(status), math.max(1, nameEnd - from)
        if name > room then status:SetWidth(room) end
        status.FullTextTip:SetShown(name > room)
        ruleEnd = nameEnd - math.min(name, room) - 8
    else status.FullTextTip:Hide() end
    line(rule, from, ruleEnd)
end
-- Placing an object from the grid or Recent names it in the Recent row until it is placed or
-- the placement is cancelled. Grid gives its cell the same glow.
function Side.SetPlacing(idx)
    local name
    if idx then
        local D, Cell = Catalogue.Cat.Data, Catalogue.Cat.Cell
        local raw = D and D.Get and select(3, D.Get(idx))
        name = raw and (Cell and Cell.ShortName and Cell.ShortName(raw) or tostring(raw)) or nil
    end
    if not status then return end
    status:SetText(name and ("Placing  |cffefe5cf" .. name .. "|r") or "")
    Side.LayoutFoot()
end
function Side.SetFoldersShown(shown)
    if folderButton then folderButton:SetToggled(shown) end
end
-- Synthetic Epsilon scopes keep their sentinel for queries, never for visible text.
local UNFILED_SCOPE = "\1unfiled/"
local function scopeLabel(scope)
    if scope:sub(1, #UNFILED_SCOPE) == UNFILED_SCOPE then
        local tail = scope:sub(#UNFILED_SCOPE + 1)
        return tail == "" and "Epsilon" or ("Epsilon/" .. tail)
    end
    return scope
end
-- Header geometry from the last full Layout. A count result changes only header and folder-path
-- text, so it repaints those alone; the full Layout reruns only when the header's wrap or the
-- panel width changed. Row geometry never depends on counts.
local laidWidth, laidMain, laidExtra, laidFolderY
local function layoutFolderPath(width, main, folderY)
    local path = folderButton.Path
    fitRoom(path, width - main - PAD - folderButton:GetWidth() - 9 - 19 - 30)
    folderButton.Rule:ClearAllPoints()
    folderButton.Rule:SetPoint("LEFT", folderButton.Clear:IsShown() and folderButton.Clear or path, "RIGHT", 10, 0)
    folderButton.Rule:SetPoint("RIGHT", panel, "TOPRIGHT", -PAD, -(folderY + BAR_H / 2))
end
local function layoutHeaderOnly()
    if not laidMain or layoutBusy then return false end
    local width = panel:GetWidth()
    if width ~= laidWidth or layoutHeader(width - laidMain - PAD) ~= laidExtra then return false end
    layoutFolderPath(width, laidMain, laidFolderY)
    return true
end
local function paintHeader()
    local focused
    for _, spec in ipairs(specs) do if spec.key == Side.GetFocus() then focused = spec; break end end
    local all = not focused or focused.key == "all"
    SheetTexture(header.Icon, iconPath(focused or { icon = "all" }, true)); header.Label:SetText(focused and focused.name or "All")
    header.Back:SetShown(not all); header.ShowAll:SetShown(not all)
    if not all then
        local hidden, inherited = Side.IsHidden(focused)
        header.ShowAll:SetEnabled(not inherited)
        header.ShowAll:SetLabel(hidden and "Show in Categories" or "Hide in Categories", hidden and "eye" or "eyeoff")
        header.ShowAll:SetToggled(hidden)
        header.ShowAll.tooltip = inherited and "Show the parent collection first."
            or focused.collectionId and "Hidden collections keep their objects out of All and categories. It stays available here."
            or "Keeps this out of All. It stays available here."
        header.ShowAll:SetScript("OnClick", function() Side.ToggleEye(focused) end)
    end
    local R = Catalogue.Cat.QueryResults
    local result = Catalogue.Cat.Searcher.GetResults(); local total = R and R.Count(result) or #result
    -- While the catalogue is still loading, a zero would read as an empty category.
    local D, W = Catalogue.Cat.Data, Catalogue.Cat.Wiring
    local loading = total == 0 and D and ((D.IsBuilding and D.IsBuilding())
        or (D.IsReady and D.IsReady() and W and W.IsListingReady and not W.IsListingReady()))
    header.Count:SetText(loading and "Loading\226\128\166" or (tostring(total)..(total==1 and " object" or " objects")))
    local scope = Catalogue.Cat.Tree.GetScope()
    folderButton.Path:SetText(scope ~= "" and scopeLabel(scope) or "All folders")
    folderButton.Clear:SetShown(scope ~= "")
end
function Side.RefreshHeader()
    if not header then return end
    paintHeader()
    if header:IsShown() and not layoutHeaderOnly() then Side.Layout() end
end
function Side.RefreshRecent()
    if not recent then return end
    local Cell, D, Spawn = Catalogue.Cat.Cell, Catalogue.Cat.Data, Catalogue.Cat.Spawn
    local shown = panel:IsShown()
    local picks = shown and Spawn.GetRecentPicks and Spawn.GetRecentPicks() or {}
    if recentClear then
        recentClear:SetShown(shown and #picks > 0)
        Side.LayoutFoot()
    end
    local size, maximum, pitch = Catalogue.Cat.Panel.RecentLayout(panel:GetWidth())
    -- Lightweight empty slots finish the row without allocating preview actors.
    for i = 1, maximum do
        local slot = recentSlots[i]
        if not slot then
            slot = CreateFrame("Frame", nil, recent); recentSlots[i] = slot
            local fill = slot:CreateTexture(nil, "BACKGROUND"); fill:SetAllPoints(slot)
            fill:SetTexture(M .. "layout-cell-fill.tga")
            fill:SetVertexColor(.5, .5, .5)
            local mask = slot:CreateMaskTexture(nil, "BACKGROUND")
            mask:SetTexture(M .. "layout-cell-mask.tga", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            mask:SetAllPoints(slot); fill:AddMaskTexture(mask)
            local border = slot:CreateTexture(nil, "BORDER"); border:SetAllPoints(slot)
            border:SetTexture(M .. "layout-cell.tga")
            slot:SetAlpha(.4)
        end
        slot:SetSize(size, size); slot:ClearAllPoints()
        slot:SetPoint("BOTTOMLEFT", recent, "BOTTOMLEFT", (i - 1) * pitch, 0); slot:SetShown(shown)
    end
    for i = maximum + 1, #recentSlots do recentSlots[i]:Hide() end
    local scale = size / (Cell.SIZE or 97)
    for _, cell in ipairs(recentCells) do
        cell:SetScale(scale)
        cell:ClearAllPoints(); cell:SetPoint("BOTTOMLEFT", recent, "BOTTOMLEFT", (cell.egRecentSlot - 1) * pitch / scale, 0)
    end
    local ready = not D.IsReady or D.IsReady()
    local generation = D.GetGeneration and D.GetGeneration() or 0
    local key
    if shown then
        local parts = { tostring(generation), tostring(ready), tostring(maximum) }
        for i = 1, math.min(maximum, #picks) do
            parts[#parts + 1] = tostring(picks[i].fileid) .. ":" .. tostring(picks[i].displayid)
        end
        key = table.concat(parts, "|")
    end
    -- Count and header updates share Layout(). Capacity and ordering changes
    -- move matching cells; only a new corpus invalidates every preview.
    local classification = D.GetClassificationRevision and D.GetClassificationRevision() or 0
    if key == recentKey then
        if classification ~= recentClassification then
            recentClassification = classification
            for _, cell in ipairs(recentCells) do Cell.SetRecord(cell, cell.recordIdx) end
        end
        return
    end
    local reclassify = classification ~= recentClassification
    local retained = {}
    for _, cell in ipairs(recentCells) do
        if shown and ready and generation == recentGeneration and cell.egRecentKey then
            retained[cell.egRecentKey] = cell
        else Cell.Release(cell) end
    end
    recentKey, recentClassification, recentGeneration = key, classification, generation
    recentCells = {}
    if not shown or not ready then return end
    for i = 1, math.min(maximum, #picks) do
        local pick = picks[i]; local idx = D.GetIndexByFileID(pick.fileid)
        if idx then
            local _, did = D.Get(idx)
            if did ~= pick.displayid then
                idx = nil
                for _, candidate in ipairs(D.GetFileIndices and D.GetFileIndices(pick.fileid) or {}) do
                    local _, alias = D.Get(candidate)
                    if alias == pick.displayid then idx = candidate; break end
                end
            end
        end
        if idx then
            local identity = tostring(pick.fileid) .. ":" .. tostring(pick.displayid)
            local cell = retained[identity]
            retained[identity] = nil
            local bind = not cell or cell.recordIdx ~= idx or reclassify
            cell = cell or Cell.Acquire(recent)
            cell.egCompact, cell.egRecentSlot, cell.egRecentKey = true, i, identity
            cell:SetScale(scale); cell:ClearAllPoints()
            cell:SetPoint("BOTTOMLEFT", recent, "BOTTOMLEFT", (i - 1) * pitch / scale, 0)
            if bind then Cell.SetRecord(cell, idx) end
            recentCells[#recentCells + 1] = cell
        end
    end
    for _, cell in pairs(retained) do Cell.Release(cell) end
end
local function syncSideBar()
    if not (scroll and sideBar) then return end
    local range = math.max(0, child:GetHeight() - scroll:GetHeight())
    local value = math.max(0, math.min(range, scroll:GetVerticalScroll() or 0))
    if value ~= scroll:GetVerticalScroll() then scroll:SetVerticalScroll(value) end
    sideBar:Sync(value, range, scroll:GetHeight())
end
-- Scrolls the sidebar just far enough to show a whole row, or centres it when asked.
local function revealRow(row, centre)
    local y, h, view = row.sideY, row:GetHeight(), scroll and scroll:GetHeight() or 0
    if not y or view <= 0 then return end
    local now = scroll:GetVerticalScroll() or 0
    if y >= now and y + h <= now + view then return end
    local target = centre and y - (view - h) / 2 or y < now and y or y + h - view
    local range = math.max(0, child:GetHeight() - view)
    scroll:SetVerticalScroll(math.max(0, math.min(range, target)))
    syncSideBar()
end
function Side.Reveal(key)
    for _, row in ipairs(rows) do
        if row:IsShown() and row.spec and row.spec.key == key then revealRow(row); return row end
    end
end
-- New and Import: compact plates on the Collections heading's line, right-aligned where the
-- section rules end; on the narrow rail, icon-only plates stacked under the list.
local function placeCollectionControls(rowWidth, part, y, centre)
    for i, b in ipairs({ Side.New, Side.Import }) do
        b:ClearAllPoints(); b:SetLabel(narrow and "" or (i == 1 and "New" or "Import"))
        b.Glyph:ClearAllPoints()
        if narrow then
            b.Glyph:SetPoint("CENTER"); b:SetWidth(rowWidth)
            b:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -y - (i == 1 and 2 or 26))
        else b.Glyph:SetPoint("LEFT", 6, 0) end
    end
    if not narrow then
        Side.Import:SetPoint("RIGHT", child, "TOPLEFT", part - 4, -(centre or 0))
        Side.New:SetPoint("RIGHT", Side.Import, "LEFT", -4, 0)
    end
end
-- Tree guide lines: a dotted line down each open level, from under its parent's chevron to its last
-- child, with a stub into each child. They sit in the sidebar's own scroll child, below the rows, so
-- they scroll and clip with them and never take the mouse. Columns follow paint's row offsets.
local GUIDE_DASH, GUIDE_STEP, GUIDE_ALPHA = 2, 4, .4
local guideDashes, guideKey = {}, nil
local guideColumns, guideTicks, guideTop, guideBottom, guidePixel = {}, {}, nil, nil, nil
Side.GuideDashes = guideDashes
-- Takes the rows in order as { spec, y, height }; returns the lines in the scroll child's units.
function Side.TreeGuides(list)
    local columns, ticks, open, deepest = {}, {}, {}, 0
    for _, item in ipairs(list) do
        local spec = item.spec
        local depth = spec.collectionId and (spec.depth or 0) or -1
        for level = deepest, depth + 1, -1 do
            local line = open[level]
            if line and line.bottom then columns[#columns + 1] = line end
            open[level] = nil
        end
        deepest = math.max(depth, 0)
        local middle = item.y + item.height / 2
        local line = depth > 0 and open[depth]
        if line then
            line.bottom = middle
            -- To the chevron, or to the icon where the row has no chevron.
            -- The chevron's art turns, and sits further in when it is closed.
            local right = (spec.children or 0) == 0 and depth * 12 + 14 or spec.expanded and depth * 12 + 1 or depth * 12 + 3
            ticks[#ticks + 1] = { left = line.x, right = right, y = middle }
        end
        if depth >= 0 and spec.expanded and (spec.children or 0) > 0 then
            deepest = depth + 1
            open[deepest] = { x = 8 + depth * 12, top = middle + 6 }
        end
    end
    for level = deepest, 1, -1 do
        local line = open[level]
        if line and line.bottom then columns[#columns + 1] = line end
    end
    return columns, ticks
end
-- Calls emit(x, y, width, height) for each whole dot inside the view, in the scroll child's units.
-- pixel is one screen pixel in those units. Every size and offset is a whole number of pixels, and
-- the client rounds a texture's edges alike, so the dots stay even wherever the window or scroll
-- puts them. Counting from the last child's elbow and from a stub's end, never from the view, keeps
-- them still while scrolling.
function Side.GuideDots(columns, ticks, pixel, top, bottom, emit)
    local function round(value) return math.floor(value + .5) end
    local width = math.max(1, round(1 / pixel))
    local dash = math.max(2, round(GUIDE_DASH / pixel))
    local step = dash * GUIDE_STEP / GUIDE_DASH
    local first, last = math.ceil(top / pixel), math.floor(bottom / pixel)
    local function place(value) return round(value / pixel - width / 2) end
    for _, line in ipairs(columns) do
        local x, elbow = place(line.x), place(line.bottom) + width - dash
        local stop = math.max(math.ceil(line.top / pixel), first)
        -- Skip off-screen dots without walking the length of a large tree.
        local y = elbow - math.max(0, math.ceil((elbow + dash - last) / step)) * step
        while y >= stop do
            emit(x * pixel, y * pixel, width * pixel, dash * pixel)
            y = y - step
        end
    end
    for _, tick in ipairs(ticks) do
        local y = place(tick.y)
        if y >= first and y + width <= last then
            -- Every stub of a kind has the same dots at every depth, and the column keeps the corner.
            local column = round(tick.left / pixel)
            local x = column + round((tick.right - tick.left) / pixel) - dash
            while x > column + width do
                emit(x * pixel, y * pixel, dash * pixel, width * pixel)
                x = x - step
            end
        end
    end
end
local function drawGuides()
    if not (scroll and child) then return end
    local top = scroll:GetVerticalScroll() or 0
    local bottom = top + math.max(0, scroll:GetHeight())
    local screenHeight = GetPhysicalScreenSize and select(2, GetPhysicalScreenSize()) or 768
    local pixel = 768 / screenHeight / child:GetEffectiveScale()
    if top == guideTop and bottom == guideBottom and pixel == guidePixel then return end
    guideTop, guideBottom, guidePixel = top, bottom, pixel
    local count = 0
    Side.GuideDots(guideColumns, guideTicks, pixel, top, bottom, function(x, y, width, height)
        count = count + 1
        local texture = guideDashes[count]
        if not texture then
            local color = Style.COLORS.muted
            texture = child:CreateTexture(nil, "BACKGROUND")
            texture:SetColorTexture(color[1], color[2], color[3], GUIDE_ALPHA)
            guideDashes[count] = texture
        end
        texture:ClearAllPoints(); texture:SetPoint("TOPLEFT", child, "TOPLEFT", x, -y)
        texture:SetSize(width, height); texture:Show()
    end)
    for i = count + 1, #guideDashes do guideDashes[i]:Hide() end
end
local function placeGuides(list)
    local columns, ticks = Side.TreeGuides(list)
    local parts = {}
    for _, line in ipairs(columns) do parts[#parts + 1] = line.x .. ":" .. line.top .. ":" .. line.bottom end
    for _, tick in ipairs(ticks) do parts[#parts + 1] = tick.left .. ":" .. tick.right .. ":" .. tick.y end
    local key = table.concat(parts, "|")
    if key ~= guideKey then
        guideKey, guideColumns, guideTicks = key, columns, ticks
        guideTop, guideBottom = nil, nil
    end
    drawGuides()
end
local function layoutWindow()
    local P = Catalogue.Cat.Panel
    narrow = P.IsNarrow(panel:GetWidth())
    local part = narrow and P.METRICS.RAIL_W or P.METRICS.SIDE_W
    local rowWidth = narrow and part - 16 or part
    local main = GRID_GAP + part + P.SideLane(part)
    local left = narrow and 12 or PAD
    scroll:ClearAllPoints(); scroll:SetPoint("TOPLEFT", panel, "TOPLEFT", left, -TOP)
    scroll:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", left, GRID_BOTTOM)
    scroll:SetWidth(narrow and part - 14 or part); child:SetWidth(narrow and part - 14 or part)
    -- The scrollbar has its own lane, clear of the rows and outside the clipped list.
    sideBar:ClearAllPoints()
    sideBar:SetPoint("TOPLEFT", panel, "TOPLEFT", main - SIDE_BAR_RIGHT - sideBar:GetWidth(), -TOP)
    sideBar:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", main - SIDE_BAR_RIGHT - sideBar:GetWidth(), GRID_BOTTOM)
    local box, filter = Catalogue.Cat.Filters.GetWidgets()
    box:ClearAllPoints(); box:SetPoint("TOPLEFT", panel, "TOPLEFT", main, -TOP)
    box:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -(PAD + 30), -TOP); box:SetHeight(SEARCH_H)
    filter:ClearAllPoints(); filter:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -PAD, -TOP); filter:SetSize(SEARCH_H, SEARCH_H)
    -- Breadcrumb, then the folder bar, then the grid; the breadcrumb may wrap to two lines.
    local crumbY = TOP + SEARCH_H + 11
    header:ClearAllPoints(); header:SetPoint("TOPLEFT", panel, "TOPLEFT", main, -crumbY)
    header:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -PAD, -crumbY)
    local width = panel:GetWidth()
    local extra = layoutHeader(width - main - PAD)
    local folderY = crumbY + BAR_H + extra + BAR_GAP
    folderButton:ClearAllPoints(); folderButton:SetPoint("TOPLEFT", panel, "TOPLEFT", main, -folderY)
    layoutFolderPath(width, main, folderY)
    laidWidth, laidMain, laidExtra, laidFolderY = width, main, extra, folderY
    local container = panel.OptionsContainer
    -- These two corners are installed by Panel and stay stable across layouts.
    -- Keep them attached so the ScrollBox never sees a temporary empty viewport.
    container:SetPoint("TOPLEFT", panel, "TOPLEFT", main, -(folderY + BAR_H + BAR_GAP))
    container:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -12, GRID_BOTTOM)
    -- The grid's wheel scope starts right of the sidebar's scrollbar, which keeps its own wheel.
    local scope = container.PreviewWheelScope
    if type(scope) == "table" and scope.SetPoint then
        scope:SetPoint("TOPLEFT", panel, "TOPLEFT", main - SIDE_BAR_RIGHT + 1, -P.METRICS.HEADER_TOTAL)
    end
    local G = Catalogue.Cat.Grid; if G and G.SetHeaderShown then G.SetHeaderShown(false) end
    if G and G.RefreshLayout then G.RefreshLayout() end
    Side.LayoutFoot()
    -- Sidebar: All, the rule under it, then each section's heading and rows. The rail keeps its
    -- compact 30-unit icon rows and draws headings as short rules.
    local y, centre = 0, nil
    local guideRows = {}
    for i, spec in ipairs(specs) do
        local row = rows[i]
        if row then
            paint(row, spec, narrow)
            local inset = (not narrow and isHeading(spec)) and 4 or 0
            if not narrow then
                if spec.divider then y = y + 5
                elseif spec.section then
                    y = y + ((specs[i - 1] and specs[i - 1].divider) and 0 or 12) + (spec.key == "collections" and 3 or 0)
                end
            end
            row:ClearAllPoints(); row:SetPoint("TOPLEFT", inset, -y); row:SetWidth(rowWidth - 2 * inset); row.sideY = y
            if spec.key == "collections" then centre = y + row:GetHeight() / 2 end
            -- The rail has no indent, so it has no levels to draw.
            if not narrow then guideRows[#guideRows + 1] = { spec = spec, y = y, height = row:GetHeight() } end
            y = y + row:GetHeight()
            if not narrow then
                if spec.divider then y = y + 11 elseif spec.section then y = y + (spec.key == "collections" and 9 or 6) end
            end
        end
    end
    placeCollectionControls(rowWidth, part, y, centre)
    child:SetHeight(math.max(1, y + (narrow and 54 or 4)))
    syncSideBar()
    placeGuides(guideRows)
end
local reportedLayoutErrors = {}
local function reportLayoutError(err)
    local key = tostring(err)
    if reportedLayoutErrors[key] then return end
    reportedLayoutErrors[key] = true
    geterrorhandler()(err)
end
function Side.Layout()
    if not panel or not scroll or layoutBusy then return end
    layoutBusy = true
    local previous = narrow
    -- An error must not leave layoutBusy set, or the window would stop laying out until a reload.
    xpcall(layoutWindow, reportLayoutError)
    layoutBusy = nil
    if previous ~= narrow then GameTooltip:Hide() end
    if Catalogue.Cat.Tree.Layout then Catalogue.Cat.Tree.Layout() end
    Side.RefreshRecent()
end
function Side.Refresh(wantCounts)
    if not panel then return end
    hiddenDirty = nil
    specs = Side.BuildRows()
    local D = Catalogue.Cat.CollectionDrag
    for i, spec in ipairs(specs) do
        local row = rows[i]
        if not row then row = makeRow(child); rows[i] = row end
        row.spec = spec; row:Show()
        D.RegisterTarget("collection-row-" .. i, row, function(value)
            local C = Catalogue.Cat.Collections
            if spec.collectionId and C.IsPatch(spec.collectionId)
                or value.kind == "collection" and C.IsPatch(value.collectionId) then return false end
            return spec.collectionId ~= nil or spec.key == "favorites" and value.kind == "catalogue-object"
                or spec.key == "collections" and value.kind == "collection"
        end, function(value, frame)
            if value.kind == "collection" then
                local C = Catalogue.Cat.Collections
                local moving = C.Get(value.collectionId)
                local ok, err = C.Move(value.collectionId, spec.collectionId,
                    spec.key == "collections" and "top" or D.Zone(frame), true)
                if not ok and err ~= "unchanged" then notify(err, "move") end
                if ok and err and moving then
                    local moved = C.Get(value.collectionId)
                    renamedNotice(moving.name, err, moved and moved.parent)
                end
                if ok and spec.collectionId and db() then db().expanded[spec.collectionId] = true end
                Side.Refresh(); return ok
            elseif spec.key == "favorites" then
                local favorites = Catalogue.db.catalogue.favorites
                if favorites[value.displayid] then return true end
                favorites[value.displayid] = true
                Catalogue.Cat.Fire("FAVORITES_CHANGED", value.recordIndex)
                return true
            elseif spec.collectionId then return Catalogue.Cat.Collections.SetMember(spec.collectionId, value.fileid, true) end
        end, scroll)
    end
    for i = #specs + 1, #rows do rows[i]:Hide(); D.UnregisterTarget("collection-row-" .. i) end
    paintHeader(); Side.Layout()
    if wantCounts ~= false and panel:IsShown() and Catalogue.Cat.SideCounts then
        local queryRows = {}; for _, spec in ipairs(Side.BuildRows(true)) do if not isHeading(spec) then queryRows[#queryRows + 1] = spec end end
        Catalogue.Cat.SideCounts.Request(queryRows, function(value)
            counts = value
            for _, row in ipairs(rows) do if row:IsShown() and row.spec then row.Count:SetText(value[row.spec.key] ~= nil and tostring(value[row.spec.key]) or "") end end
            Side.RefreshHeader()
        end)
    end
end
function Side.SyncFrameLevels()
    if not panel then return end
    local base = panel:GetFrameLevel()
    local function level(frame, offset)
        if frame and frame:GetFrameLevel() ~= base + offset then frame:SetFrameLevel(base + offset) end
    end
    level(scroll, 1); level(child, 2); level(sideBar, 3)
    local track = sideBar and sideBar.Track
    level(track, 4); level(track and track.Thumb, 5)
    for _, row in ipairs(rows) do
        level(row, 3); level(row.Eye, 4); level(row.Twisty, 4); level(row.renameBox, 4)
    end
    level(Side.New, 3); level(Side.Import, 3)
    level(header, 1)
    level(header and header.Back, 2); level(header and header.ShowAll, 2)
    level(folderButton, 2); level(folderButton and folderButton.Clear, 2)
    level(recent, 1); level(recentClear, 2)
    level(sizeControl, 1); level(sizeControl and sizeControl.Slider, 2); level(sizeButton, 2)
    local C = Catalogue.Cat.Cell
    for _, cell in ipairs(recentCells) do
        level(cell, 2)
        if C and C.SyncFrameLevels then C.SyncFrameLevels(cell) end
    end
end

local function tooltip(frame, heading, body)
    frame:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:SetText(heading, 1, 1, 1)
        if body then GameTooltip:AddLine(body, .82, .82, .82, true) end
        GameTooltip:Show()
    end)
    frame:HookScript("OnLeave", function(self) if GameTooltip:IsOwned(self) then GameTooltip:Hide() end end)
end
function Side.Create(owner)
    if panel then return end
    panel = owner
    -- Header strip: the catalogue glyph and title at the left and the tour's button at the right
    -- (there is no close button; the drawer collapse and catalogue toggle hide the window). The
    -- grip between them drags the window.
    local grip = CreateFrame("Frame", nil, panel); panel.TitleGrip = grip
    grip:SetPoint("TOPLEFT", 4, -2); grip:SetPoint("TOPRIGHT", -32, -2); grip:SetHeight(28)
    grip:SetFrameLevel(panel:GetFrameLevel() + 2); Catalogue.Cat.Panel.AttachTitleDrag(panel, grip)
    local _, label = Style.WindowTitle(panel, "catalogue", "Catalogue"); title = label
    scroll = CreateFrame("ScrollFrame", nil, panel)
    scroll:EnableMouseWheel(true); scroll:SetClipsChildren(true)
    child = CreateFrame("Frame", nil, scroll); scroll:SetScrollChild(child)
    scroll:HookScript("OnVerticalScroll", drawGuides)
    sideBar = Style.SilverBar(panel, function(value) scroll:SetVerticalScroll(value) end)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        self:SetVerticalScroll(math.max(0, math.min(math.max(0, child:GetHeight() - self:GetHeight()), self:GetVerticalScroll() - delta * 48)))
        syncSideBar()
    end)
    sideBar:EnableMouseWheel(true)
    sideBar:SetScript("OnMouseWheel", function(_, delta) scroll:GetScript("OnMouseWheel")(scroll, delta) end)
    scroll:HookScript("OnSizeChanged", function() syncSideBar(); drawGuides() end)
    -- A new scale moves the screen pixels without changing any size, so nothing else redraws them.
    if hooksecurefunc then hooksecurefunc(panel, "SetScale", drawGuides) end
    scroll:RegisterEvent("UI_SCALE_CHANGED"); scroll:RegisterEvent("DISPLAY_SIZE_CHANGED")
    scroll:SetScript("OnEvent", function() C_Timer.After(0, drawGuides) end)
    Side.New = Style.PlateButton(child, "New", "plus", { tooltip = "Starts a collection. Drop an object here to start one with it." })
    Side.New:SetCompact(); Side.New:SetScript("OnClick", function() Side.NewCollection() end)
    Side.Import = Style.PlateButton(child, "Import", "share", { tooltip = "Paste a shared collection string." })
    Side.Import:SetCompact(); Side.Import:SetScript("OnClick", function() Side.ShowImport() end)
    -- Breadcrumb: the view's icon, name and count, then Hide/Show and Back to All.
    header = CreateFrame("Frame", nil, panel); header:SetHeight(BAR_H)
    header.Icon = header:CreateTexture(nil, "ARTWORK"); header.Icon:SetSize(16, 16); header.Icon:SetPoint("TOPLEFT", header, "TOPLEFT", 1, -3)
    header.Label = itext(header, 13, "title"); header.Label:SetPoint("LEFT", header.Icon, "RIGHT", 7, 0); fullTextTip(header.Label)
    header.Count = itext(header, 10.5, "muted"); header.Count:SetPoint("LEFT", header.Label, "RIGHT", 7, -.5)
    header.Rule = Style.Rule(header)
    header.Back = Style.PlateButton(header, "Back to All", "cat-all"); header.Back:SetScript("OnClick", function() Side.Focus("all") end)
    header.ShowAll = Style.PlateButton(header, "Hide in Categories", "eyeoff"); header.ShowAll:Hide()
    -- Folder bar: Folders opens the file tree beside the window; its path clears with the x.
    folderButton = Style.PlateButton(panel, "Folders", "tree", { minWidth = 92, caret = true,
        tooltip = "Browse this view by its original file folders." })
    folderButton:SetScript("OnClick", function() Catalogue.Cat.Tree.TogglePanel() end)
    folderButton.Path = itext(panel, 10.5, "muted"); folderButton.Path:SetPoint("LEFT", folderButton, "RIGHT", 9, 0); fullTextTip(folderButton.Path)
    local clear = CreateFrame("Button", nil, panel); clear:SetSize(14, 14); clear:SetPoint("LEFT", folderButton.Path, "RIGHT", 5, 0)
    local x = clear:CreateTexture(nil, "ARTWORK"); x:SetAllPoints(clear); Style.Glyph(x, "x"); x:SetVertexColor(unpack(Style.COLORS.cream))
    clear:SetScript("OnClick", function() Catalogue.Cat.Tree.SetScope("") end)
    tooltip(clear, "All folders"); clear:Hide(); folderButton.Clear = clear
    folderButton.Rule = Style.Rule(panel)
    -- The Recent row and strip.
    recent = CreateFrame("Frame", nil, panel); recent:SetPoint("BOTTOMLEFT", 12, 12); recent:SetPoint("BOTTOMRIGHT", -22, 12); recent:SetHeight(Catalogue.Cat.Panel.METRICS.RECENT_SIZE)
    Side.Recent = recent; Side.RecentSlots = recentSlots
    recentHeading = Style.Section(panel, "Recent")
    footRule = Style.Rule(panel)
    footEnd = CreateFrame("Frame", nil, panel); footEnd:SetSize(1, 13); footEnd:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -22, FOOT_Y)
    recentClear = CreateFrame("Button", nil, panel); recentClear:SetSize(34, 13)
    recentClear.Label = itext(recentClear, 10, "muted"); recentClear.Label:SetText("Clear")
    recentClear:SetScript("OnEnter", function(self) self.Label:SetTextColor(unpack(Style.COLORS.title)) end)
    recentClear:SetScript("OnLeave", function(self) self.Label:SetTextColor(unpack(Style.COLORS.muted)) end)
    recentClear:SetScript("OnClick", function()
        local Spawn = Catalogue.Cat.Spawn
        if Spawn and Spawn.ClearRecentPicks then Spawn.ClearRecentPicks() end
    end)
    tooltip(recentClear, "Clear Recent", "Empties the Recent strip.")
    recentClear:Hide()
    status = itext(panel, 10, "muted"); status:SetJustifyH("RIGHT"); status:SetWordWrap(false); fullTextTip(status)
    sizeControl = makeSizeControl(panel); sizeControl:SetPoint("RIGHT", footEnd, "RIGHT")
    sizeButton = Style.IconButton(panel, "cat-all", 22, "Tile size"); sizeButton:SetPoint("RIGHT", footEnd, "RIGHT")
    sizeButton:SetScript("OnClick", toggleSizeMenu)
    Catalogue.Cat.CollectionDrag.RegisterTarget("new-collection", Side.New, function(p) return p.kind == "catalogue-object" end,
        function(p) return Side.NewCollection(nil, p) end, scroll)
    Side.Refresh(false)
end
function Side.GetTourTarget(key)
    if key == "search" then return Catalogue.Cat.Filters.GetWidgets() end
    if key == "filter" then local _, filter = Catalogue.Cat.Filters.GetWidgets(); return filter end
    if key == "resize" then return panel and panel.ResizeDragger end
    if key == "collapse" then return Catalogue.Cat.Panel.GetCollapseButton() end
    for _, row in ipairs(rows) do
        if row.spec and row.spec.key == key then
            -- The ring sits outside the clipped sidebar, so the row is scrolled into view first.
            revealRow(row, true)
            return row
        end
    end
    return scroll
end
-- An eye only shows on a hovered or hidden row. The tour's eye step keeps one row's up and returns
-- it to ring; nil lets it go back to following the pointer.
local tourEyeRow
function Side.ShowTourEye(key)
    if tourEyeRow then
        local row = tourEyeRow
        tourEyeRow, row.tourEye = nil, nil
        setHovered(row, row.hovered)
    end
    local row = key and Side.GetTourTarget(key)
    if not (row and row.Eye) then return nil end
    tourEyeRow, row.tourEye = row, true
    setHovered(row, row.hovered)
    return row.Eye
end
-- A hidden sidebar is not repainted for each event; it catches up when the panel shows.
local function queueRefresh()
    if not (panel and panel:IsShown()) then hiddenDirty = true; return end
    if refreshPending then return end
    refreshPending = true
    C_Timer.After(0, function()
        refreshPending = nil
        if panel and panel:IsShown() then Side.Refresh() else hiddenDirty = true end
    end)
end
Catalogue.Cat.SidePanel = Side
for _, event in ipairs({ "RESULTS_UPDATED", "COLLECTIONS_CHANGED", "MISC_VISIBILITY_CHANGED", "FAVORITES_CHANGED", "FOLDERS_READY", "DATA_READY", "CLASSIFICATION_READY", "ASSIGNMENTS_CHANGED", "EXPANSION_FILTER_CHANGED", "EXPANSION_INDEX_READY", "SKIN_FILTER_CHANGED" }) do
    Catalogue.Cat.On(event, queueRefresh)
end
-- Rows changed while hidden repaint before the first visible frame, as a hidden refresh would
-- have; the queued pass then requests counts once the listing is ready.
Catalogue.Cat.On("PANEL_SHOWN", function()
    if hiddenDirty then Side.Refresh(false) end
    queueRefresh()
end)
Catalogue.Cat.On("RECENT_PICKS_CHANGED", Side.RefreshRecent)
Catalogue.Cat.On("PLACEMENT_PREVIEW", function(idx) Side.SetPlacing(idx) end)
Catalogue.Cat.On("PLACEMENT_CANCELLED", function() Side.SetPlacing(nil) end)
Catalogue.Cat.On("PLACEMENT_COMMITTED", function(_, repeating) if not repeating then Side.SetPlacing(nil) end end)
Catalogue.Cat.On("PANEL_HIDDEN", function()
    if Catalogue.Cat.SideCounts then Catalogue.Cat.SideCounts.Cancel() end
    if menu then menu:Hide() end; if sizeMenu then sizeMenu:Hide() end; Side.CloseDialog(); GameTooltip:Hide()
    if renameBox then renameBox:Hide() end
    Side.RefreshRecent()
end)
