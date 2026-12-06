local ADDON, EditMode = ...

-- Text navigation for the Collections workspace's second header band.  The collection service
-- owns hierarchy and persistence, Workspace owns the retained selection, and Wiring owns event
-- subscriptions.  This module only renders their current state and performs explicit user
-- actions, so it intentionally subscribes to no bus events.
local CollectionBar = {}

local WORKSPACE_ID = "collections"
local ALL_LABEL = "All Collections"

local BUTTON_H = 30
local BUTTON_GAP = 3
local BUTTON_MIN_W = 78
local BUTTON_MAX_W = 178
local BUTTON_PAD = 10
local CONTROL_W = 20
local ROOT_W = 54
local SCROLL_STEP = 124

local GOLD_R, GOLD_G, GOLD_B = 0.85, 0.72, 0.50

local CREATE_POPUP = "EPSILON_EDIT_MODE_COLLECTION_CREATE"
local RENAME_POPUP = "EPSILON_EDIT_MODE_COLLECTION_RENAME"
local DELETE_POPUP = "EPSILON_EDIT_MODE_COLLECTION_DELETE"
local EXPORT_POPUP = "EPSILON_EDIT_MODE_COLLECTION_EXPORT"
local IMPORT_POPUP = "EPSILON_EDIT_MODE_COLLECTION_IMPORT"

local panel, host, lane, content, leftButton, rightButton, rootButton
local menuFrame, menuTarget
local transferFrame
local buttons, used = {}, 0
local workspace = "catalogue"
local scrollOffset, contentWidth = 0, 0
local selectedButton, lastFocus
local hasBuilt, layoutPending = false, false

local function peer(name)
    local cat = EditMode and EditMode.Cat
    return cat and cat[name] or nil
end

local function collections()
    return peer("Collections")
end

local function report(kind, text)
    local feedback = EditMode and EditMode.Feedback
    local method = feedback and feedback[kind]
    if type(method) == "function" then
        pcall(method, tostring(text or ""))
    end
end

local function collectionNode(id)
    local C = collections()
    if not (C and type(C.Get) == "function") then return nil end
    local ok, node = pcall(C.Get, id)
    return ok and type(node) == "table" and node or nil
end

local function collectionPath(id)
    if id == nil then return ALL_LABEL end
    local C = collections()
    if C and type(C.PathString) == "function" then
        local ok, value = pcall(C.PathString, id, " / ")
        if ok and type(value) == "string" and value ~= "" then return value end
    end
    local node = collectionNode(id)
    return node and node.name or tostring(id or "")
end

local function collectionFlag(method, id)
    local C = collections()
    local fn = C and C[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, id)
    return ok and value and true or false
end

local function focusID()
    local W = peer("Workspace")
    local value
    if W and type(W.GetCollectionFocus) == "function" then
        local ok, result = pcall(W.GetCollectionFocus)
        if ok then value = result end
    elseif W and type(W.GetState) == "function" then
        local ok, state = pcall(W.GetState, WORKSPACE_ID)
        if ok and type(state) == "table" then
            value = state.collectionId or state.collectionID or state.collection
        end
    end
    return value and collectionNode(value) and value or nil
end

local function setFocus(id)
    local W = peer("Workspace")
    if W and type(W.SetCollectionFocus) == "function" then
        pcall(W.SetCollectionFocus, id)
    end
    if PlaySound then PlaySound(856) end
    CollectionBar.Refresh()
end

local function friendlyError(action, err)
    if err == "blank name" then return "Enter a collection name." end
    if err == "duplicate sibling name" then
        return "A collection with that name already exists at this level."
    end
    if err == "invalid parent" then return "That parent collection no longer exists." end
    if err == "invalid collection" then return "That collection no longer exists." end
    if err == "unchanged" then return "The collection name is unchanged." end
    return ("Couldn't %s the collection."):format(action)
end

local function reportFailure(action, err)
    local validation = err == "blank name" or err == "duplicate sibling name"
        or err == "invalid parent" or err == "invalid collection" or err == "unchanged"
    report(validation and "Warning" or "Error", friendlyError(action, err))
end

local function setEditBox(dialog, text, highlight)
    local editBox = dialog and dialog.editBox
    if not editBox then return end
    editBox:SetText(text or "")
    if highlight then editBox:HighlightText() end
    editBox:SetFocus()
end

local function acceptCreate(dialog, data)
    local C = collections()
    if not (C and type(C.Create) == "function") then
        report("Error", "Collections are not available yet.")
        return false
    end
    local parentID = type(data) == "table" and data.parent or nil
    if parentID == false then parentID = nil end
    if parentID and not collectionNode(parentID) then
        report("Warning", "That parent collection no longer exists.")
        return false
    end
    local name = dialog and dialog.editBox and dialog.editBox:GetText() or ""
    -- A name taken at this level becomes the next free "Name (2)", as in the side panel.
    if type(C.FreeName) == "function" then
        local okName, free = pcall(C.FreeName, name, parentID)
        if okName and free then name = free end
    end
    local ok, id, err = pcall(C.Create, name, parentID)
    if not ok then
        report("Error", "Could not create the collection.")
        return false
    end
    if not id then
        reportFailure("create", err)
        return false
    end
    setFocus(id)
    report("Success", "Created collection: " .. collectionPath(id))
    return true
end

local function acceptRename(dialog, data)
    local id = type(data) == "table" and data.id or nil
    local C = collections()
    if not (id and C and type(C.Rename) == "function") then
        report("Warning", "That collection no longer exists.")
        return false
    end
    local name = dialog and dialog.editBox and dialog.editBox:GetText() or ""
    local node = collectionNode(id)
    if node and type(C.FreeName) == "function" then
        local okName, free = pcall(C.FreeName, name, node.parent, id)
        if okName and free then name = free end
    end
    local ok, changed, err = pcall(C.Rename, id, name)
    if not ok then
        report("Error", "Could not rename the collection.")
        return false
    end
    if not changed then
        reportFailure("rename", err)
        return false
    end
    CollectionBar.Refresh()
    report("Success", "Renamed collection: " .. collectionPath(id))
    return true
end

local function acceptDelete(data)
    local id = type(data) == "table" and data.id or nil
    local node = id and collectionNode(id) or nil
    local C = collections()
    if not (node and C and type(C.Delete) == "function") then
        report("Warning", "That collection no longer exists.")
        return false
    end
    local parentID, oldName = node.parent, node.name
    local ok, deleted, err = pcall(C.Delete, id)
    if not ok then
        report("Error", "Could not delete the collection.")
        return false
    end
    if not deleted then
        reportFailure("delete", err)
        return false
    end
    setFocus(parentID)
    report("Success", "Deleted collection: " .. tostring(oldName or id))
    return true
end

local function ensurePopups()
    if not StaticPopupDialogs then return false end

    if not StaticPopupDialogs[CREATE_POPUP] then
        StaticPopupDialogs[CREATE_POPUP] = {
            text = "Name the new collection under %s:",
            button1 = ACCEPT,
            button2 = CANCEL,
            hasEditBox = true,
            maxLetters = 48,
            OnShow = function(self) setEditBox(self, "", false) end,
            OnAccept = function(self, data)
                -- StaticPopup keeps the dialog open when OnAccept returns true.
                return not acceptCreate(self, data)
            end,
            EditBoxOnEnterPressed = function(self)
                local dialog = self:GetParent()
                if acceptCreate(dialog, dialog.data) then dialog:Hide() end
            end,
            EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
            preferredIndex = 3,
        }
    end

    if not StaticPopupDialogs[RENAME_POPUP] then
        StaticPopupDialogs[RENAME_POPUP] = {
            text = "Rename \"%s\" to:",
            button1 = ACCEPT,
            button2 = CANCEL,
            hasEditBox = true,
            maxLetters = 48,
            OnShow = function(self, data)
                local node = type(data) == "table" and collectionNode(data.id) or nil
                setEditBox(self, node and node.name or "", true)
            end,
            OnAccept = function(self, data)
                return not acceptRename(self, data)
            end,
            EditBoxOnEnterPressed = function(self)
                local dialog = self:GetParent()
                if acceptRename(dialog, dialog.data) then dialog:Hide() end
            end,
            EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
            preferredIndex = 3,
        }
    end

    if not StaticPopupDialogs[DELETE_POPUP] then
        StaticPopupDialogs[DELETE_POPUP] = {
            text = "Delete \"%s\"?\n\nIts children move up one level and its direct memberships are removed. The objects themselves are not deleted.",
            button1 = DELETE,
            button2 = CANCEL,
            OnAccept = function(self, data)
                return not acceptDelete(data)
            end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
            showAlert = true,
            preferredIndex = 3,
        }
    end
    return true
end

local function showRename(id)
    if collectionFlag("IsPatch", id) then return false end
    local node = collectionNode(id)
    if not node then
        report("Warning", "That collection no longer exists.")
        return
    end
    if ensurePopups() and StaticPopup_Show then
        StaticPopup_Show(RENAME_POPUP, collectionPath(id), nil, { id = id })
    end
end

local function showDelete(id)
    if collectionFlag("IsPatch", id) then return false end
    local node = collectionNode(id)
    if not node then
        report("Warning", "That collection no longer exists.")
        return
    end
    if ensurePopups() and StaticPopup_Show then
        StaticPopup_Show(DELETE_POPUP, collectionPath(id), nil, { id = id })
    end
end

local function ensureTransferFrame()
    if transferFrame then return transferFrame end
    transferFrame = CreateFrame("Frame")
    transferFrame:SetSize(420, 150)

    local scroll = CreateFrame("ScrollFrame", nil, transferFrame, "InputScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 0, 0)
    scroll:SetPoint("BOTTOMRIGHT", 0, 0)
    scroll.maxLetters = 0
    if scroll.CharCount then scroll.CharCount:Hide() end
    local editBox = scroll.EditBox
    editBox:SetWidth(396)
    editBox:SetAutoFocus(false)
    editBox:SetMaxLetters(0)
    editBox:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
        local dialog = self:GetParent():GetParent():GetParent()
        if dialog and dialog.Hide then dialog:Hide() end
    end)
    transferFrame.ScrollFrame = scroll
    transferFrame.EditBox = editBox
    transferFrame:Hide()
    return transferFrame
end

local function acceptImport(dialog, data)
    local C = collections()
    if not (C and type(C.Import) == "function") then
        report("Error", "Collection import is not available yet.")
        return false
    end
    local box = dialog and dialog.insertedFrame and dialog.insertedFrame.EditBox
    local text = box and box:GetText() or ""
    local parentID = type(data) == "table" and data.parent or nil
    if parentID == false then parentID = nil end
    local ok, roots, details = pcall(C.Import, text, parentID)
    if not ok then
        report("Error", "That collection string can't be imported.")
        return false
    end
    if not roots then
        report("Warning", "That collection string can't be imported.")
        return false
    end
    if roots[1] then setFocus(roots[1]) else CollectionBar.Refresh() end
    details = type(details) == "table" and details or {}
    report("Success", ("Imported %d collection%s with %d object placement%s."):format(
        tonumber(details.nodes) or #roots, (tonumber(details.nodes) or #roots) == 1 and "" or "s",
        tonumber(details.members) or 0, (tonumber(details.members) or 0) == 1 and "" or "s"))
    return true
end

local function ensureTransferPopups()
    if not StaticPopupDialogs then return false end
    ensureTransferFrame()

    if not StaticPopupDialogs[EXPORT_POPUP] then
        StaticPopupDialogs[EXPORT_POPUP] = {
            text = "Export Collection: %s",
            subText = "Press Ctrl+C to copy this Base64 collection string.",
            button1 = CLOSE,
            OnShow = function(self, data)
                local box = self.insertedFrame and self.insertedFrame.EditBox
                if box then
                    box:SetText(type(data) == "table" and data.text or "")
                    box:SetFocus()
                    box:HighlightText()
                end
            end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
            preferredIndex = 3,
        }
    end

    if not StaticPopupDialogs[IMPORT_POPUP] then
        StaticPopupDialogs[IMPORT_POPUP] = {
            text = "Import Collection under %s",
            subText = "Paste an EEMC1 Base64 collection string, then choose Import.",
            button1 = "Import",
            button2 = CANCEL,
            OnShow = function(self)
                local box = self.insertedFrame and self.insertedFrame.EditBox
                if box then box:SetText(""); box:SetFocus() end
            end,
            OnAccept = function(self, data)
                -- Returning true keeps the dialog open so an invalid paste can be corrected.
                return not acceptImport(self, data)
            end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
            preferredIndex = 3,
        }
    end
    return true
end

local function showExport(id)
    if collectionFlag("IsPatch", id) then return false end
    local C = collections()
    if not (C and type(C.Export) == "function") then
        report("Error", "Collection export is not available yet.")
        return false
    end
    local ok, text, details = pcall(C.Export, id)
    if not ok or not text then
        report("Warning", "Couldn't export that collection.")
        return false
    end
    if not (ensureTransferPopups() and StaticPopup_Show) then
        report("Error", "The collection export window is not available yet.")
        return false
    end
    local label = id and collectionPath(id) or ALL_LABEL
    StaticPopup_Show(EXPORT_POPUP, label, nil, { text = text }, transferFrame)
    return true
end

local function showImport(parentID)
    if collectionFlag("IsPatch", parentID) then return false end
    if parentID and not collectionNode(parentID) then
        report("Warning", "That parent collection no longer exists.")
        return false
    end
    if not (ensureTransferPopups() and StaticPopup_Show) then
        report("Error", "The collection import window is not available yet.")
        return false
    end
    local label = parentID and collectionPath(parentID) or ALL_LABEL
    StaticPopup_Show(IMPORT_POPUP, label, nil, { parent = parentID or false }, transferFrame)
    return true
end

function CollectionBar.ShowCreate(parentID)
    if collectionFlag("IsPatch", parentID) then return false end
    if parentID == false then parentID = nil end
    if parentID and not collectionNode(parentID) then
        report("Warning", "That parent collection no longer exists.")
        return false
    end
    if not (ensurePopups() and StaticPopup_Show) then
        report("Error", "Collection naming is not available yet.")
        return false
    end
    local parentPath = parentID and collectionPath(parentID) or ALL_LABEL
    StaticPopup_Show(CREATE_POPUP, parentPath, nil, { parent = parentID or false })
    return true
end

local function buildMenu(_, level, menuList)
    level = level or 1
    if not menuTarget then return end
    if level == 2 and menuList == "FOLDER_COLOR" and collectionFlag("IsPatch", menuTarget.id) then
        local C, targetID = collections(), menuTarget.id
        for _, color in ipairs(C.COLORS) do
            local choice = color
            local info = UIDropDownMenu_CreateInfo()
            info.text = choice:sub(1, 1):upper() .. choice:sub(2)
            info.isNotRadio = true
            info.checked = C.GetColor(targetID) == choice
            info.func = function() C.SetColor(targetID, choice); CloseDropDownMenus(); CollectionBar.Refresh() end
            UIDropDownMenu_AddButton(info, level)
        end
        return
    end
    if level ~= 1 then return end
    local targetID = menuTarget.id
    local node = targetID and collectionNode(targetID) or nil

    local info = UIDropDownMenu_CreateInfo()
    info.text = node and collectionPath(targetID) or ALL_LABEL
    info.isTitle = true
    info.notCheckable = true
    UIDropDownMenu_AddButton(info, level)

    if node and collectionFlag("IsPatch", targetID) then
        local C = collections()
        info = UIDropDownMenu_CreateInfo()
        info.text = collectionFlag("IsHidden", targetID) and "Show" or "Hide"
        info.notCheckable = true
        info.func = function()
            C.SetHidden(targetID, not C.IsHidden(targetID)); CloseDropDownMenus(); CollectionBar.Refresh()
        end
        UIDropDownMenu_AddButton(info, level)
        info = UIDropDownMenu_CreateInfo()
        info.text = "Folder color"
        info.notCheckable = true
        info.hasArrow = true
        info.menuList = "FOLDER_COLOR"
        UIDropDownMenu_AddButton(info, level)
        return
    end

    info = UIDropDownMenu_CreateInfo()
    info.text = node and "New Sub-Collection" or "New Root Collection"
    info.notCheckable = true
    info.func = function()
        CollectionBar.ShowCreate(targetID)
        CloseDropDownMenus()
    end
    UIDropDownMenu_AddButton(info, level)

    info = UIDropDownMenu_CreateInfo()
    info.text = node and "Import as Sub-Collection..." or "Import Collection String..."
    info.notCheckable = true
    info.func = function()
        showImport(targetID)
        CloseDropDownMenus()
    end
    UIDropDownMenu_AddButton(info, level)

    info = UIDropDownMenu_CreateInfo()
    info.text = node and "Export Collection..." or "Export All Personal Collections..."
    info.notCheckable = true
    info.func = function()
        showExport(targetID)
        CloseDropDownMenus()
    end
    UIDropDownMenu_AddButton(info, level)

    if not node then return end

    info = UIDropDownMenu_CreateInfo()
    info.text = "Rename"
    info.notCheckable = true
    info.func = function()
        showRename(targetID)
        CloseDropDownMenus()
    end
    UIDropDownMenu_AddButton(info, level)

    local side = peer("SidePanel")
    if side and side.ShowKeywords then
        info = UIDropDownMenu_CreateInfo()
        info.text = "Keywords..."
        info.notCheckable = true
        info.func = function()
            CloseDropDownMenus()
            side.ShowKeywords({ key = targetID, collectionId = targetID, name = node.name })
        end
        UIDropDownMenu_AddButton(info, level)
    end

    info = UIDropDownMenu_CreateInfo()
    info.text = "Delete"
    info.notCheckable = true
    info.colorCode = "|cffff5555"
    info.func = function()
        showDelete(targetID)
        CloseDropDownMenus()
    end
    UIDropDownMenu_AddButton(info, level)
end

local function openMenu(id)
    if not (UIDropDownMenu_Initialize and ToggleDropDownMenu) then return end
    menuTarget = { id = id }
    if not menuFrame then
        menuFrame = CreateFrame("Frame", "EpsilonEditModeCollectionBarMenu", UIParent,
            "UIDropDownMenuTemplate")
        UIDropDownMenu_Initialize(menuFrame, buildMenu, "MENU")
    end
    ToggleDropDownMenu(1, nil, menuFrame, "cursor", 0, 0)
end

local function showTooltip(button)
    local entry = button and button.egEntry
    if not (entry and GameTooltip) then return end
    GameTooltip:SetOwner(button, "ANCHOR_BOTTOM")
    GameTooltip:SetText(entry.path or entry.name or ALL_LABEL, 1, 1, 1, true)
    if entry.all then
        GameTooltip:AddLine("View visible objects from every collection.", 0.78, 0.78, 0.78, true)
    else
        GameTooltip:AddLine("Shows this collection and all of its sub-collections.",
            0.78, 0.78, 0.78, true)
    end
    if entry.hidden then
        GameTooltip:AddLine("Hidden outside direct collection viewing by the Filter menu.",
            1.0, 0.42, 0.28, true)
    elseif entry.hasHidden then
        GameTooltip:AddLine("Contains sub-collections hidden by the Filter menu.",
            1.0, 0.72, 0.28, true)
    end
    GameTooltip:AddLine("Left-click to view", GOLD_R, GOLD_G, GOLD_B)
    GameTooltip:AddLine(entry.all and "Right-click to create a root collection"
        or "Right-click to manage", 0.65, 0.65, 0.65)
    GameTooltip:Show()
end

local function hideTooltip(button)
    if GameTooltip and (not GameTooltip.IsOwned or GameTooltip:IsOwned(button)) then
        GameTooltip:Hide()
    end
end

local function onNavClick(button, mouseButton)
    local entry = button and button.egEntry
    if not entry then return end
    if mouseButton == "RightButton" then
        openMenu(entry.id)
    else
        setFocus(entry.id)
    end
end

local function makeNavButton(parent)
    local button = CreateFrame("Button", nil, parent)
    button:SetHeight(BUTTON_H)
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")

    local background = button:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints()
    background:SetColorTexture(GOLD_R, GOLD_G, GOLD_B, 0.17)
    background:Hide()
    button.SelectedBackground = background

    local highlight = button:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 0.82, 0.20, 0.10)

    local underline = button:CreateTexture(nil, "ARTWORK")
    underline:SetHeight(1)
    underline:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 5, 2)
    underline:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -5, 2)
    underline:SetColorTexture(GOLD_R, GOLD_G, GOLD_B, 0.9)
    underline:Hide()
    button.SelectedUnderline = underline

    local depth = button:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    depth:SetPoint("LEFT", button, "LEFT", BUTTON_PAD, 0)
    depth:SetJustifyH("LEFT")
    depth:SetWordWrap(false)
    button.DepthText = depth

    local label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetJustifyH("LEFT")
    label:SetWordWrap(false)
    button.NameText = label

    button:SetScript("OnClick", onNavClick)
    button:SetScript("OnEnter", showTooltip)
    button:SetScript("OnLeave", hideTooltip)
    return button
end

local function releaseButtons()
    selectedButton = nil
    for i = 1, #buttons do
        local button = buttons[i]
        button:Hide()
        button:ClearAllPoints()
        button.egEntry, button.egX = nil, nil
    end
    used = 0
end

local function acquireButton(entry, selected)
    used = used + 1
    local button = buttons[used]
    if not button then
        button = makeNavButton(content)
        buttons[used] = button
    end

    local depthCount = tonumber(entry.depth) or 0
    local cue = depthCount > 0 and (string.rep(">", math.min(depthCount, 4)) .. " ") or ""
    button.DepthText:SetText(cue)
    button.NameText:SetText(entry.name or "")
    local cueWidth = cue ~= "" and math.ceil(button.DepthText:GetStringWidth()) or 0
    local nameWidth = math.ceil(button.NameText:GetStringWidth())
    local width = nameWidth + cueWidth + BUTTON_PAD * 2
    if width < BUTTON_MIN_W then width = BUTTON_MIN_W end
    if width > BUTTON_MAX_W then width = BUTTON_MAX_W end
    button:SetWidth(width)

    button.DepthText:SetWidth(cueWidth)
    button.NameText:ClearAllPoints()
    button.NameText:SetPoint("LEFT", button, "LEFT", BUTTON_PAD + cueWidth, 0)
    button.NameText:SetWidth(math.max(1, width - BUTTON_PAD * 2 - cueWidth))

    entry.path = entry.path or (entry.id and collectionPath(entry.id) or ALL_LABEL)
    entry.hidden = entry.id and collectionFlag("IsHidden", entry.id) or false
    entry.hasHidden = collectionFlag("HasHidden", entry.id)
    button.egEntry = entry

    button.SelectedBackground:SetShown(selected)
    button.SelectedUnderline:SetShown(selected)
    if selected then
        button.NameText:SetFontObject(GameFontNormalSmall)
        button.NameText:SetTextColor(1, 0.82, 0)
        button.DepthText:SetTextColor(1, 0.72, 0)
        button:SetAlpha(1)
        selectedButton = button
    else
        button.NameText:SetFontObject(GameFontHighlightSmall)
        button.NameText:SetTextColor(0.92, 0.92, 0.92)
        button.DepthText:SetTextColor(0.48, 0.48, 0.48)
        button:SetAlpha(entry.hidden and 0.67 or 1)
    end
    button:Show()
    return button, width
end

local function safeList(method, arg)
    local C = collections()
    local fn = C and C[method]
    if type(fn) ~= "function" then return {} end
    local ok, result
    if arg == nil then ok, result = pcall(fn) else ok, result = pcall(fn, arg) end
    return ok and type(result) == "table" and result or {}
end

local function visibleEntries(focus)
    local out = {{name=ALL_LABEL,depth=0,all=true}}
    local path = focus and safeList("GetPath", focus) or {}

    local function appendChildren(parentID, depth, pathIndex)
        local children = safeList("GetChildren", parentID)
        for i = 1, #children do
            local child = children[i]
            if type(child) == "table" and child.id then
                out[#out + 1] = {
                    id = child.id,
                    name = child.name or tostring(child.id),
                    depth = depth,
                }
                if path[pathIndex] == child.id then
                    -- Display every direct child of each selected ancestor, but expand only the
                    -- child that continues the selected path.
                    appendChildren(child.id, depth + 1, pathIndex + 1)
                end
            end
        end
    end

    local roots = safeList("GetRoots")
    for i = 1, #roots do
        local root = roots[i]
        if type(root) == "table" and root.id then
            out[#out + 1] = {
                id = root.id,
                name = root.name or tostring(root.id),
                depth = 0,
            }
            if path[1] == root.id then appendChildren(root.id, 1, 2) end
        end
    end
    return out
end

local function laneWidth()
    local width = lane and lane:GetWidth() or 0
    return width and width > 1 and width or 1
end

local function maximumOffset()
    return math.max(0, contentWidth - laneWidth())
end

local function updateScrollButtons()
    if not (leftButton and rightButton) then return end
    local maxOffset = maximumOffset()
    if scrollOffset > 0.5 then
        leftButton:Enable()
        leftButton:SetAlpha(1)
    else
        leftButton:Disable()
        leftButton:SetAlpha(0.35)
    end
    if scrollOffset < maxOffset - 0.5 then
        rightButton:Enable()
        rightButton:SetAlpha(1)
    else
        rightButton:Disable()
        rightButton:SetAlpha(0.35)
    end
end

local function applyScroll()
    local maxOffset = maximumOffset()
    if scrollOffset < 0 then scrollOffset = 0 end
    if scrollOffset > maxOffset then scrollOffset = maxOffset end
    if content then
        content:ClearAllPoints()
        content:SetPoint("LEFT", lane, "LEFT", -math.floor(scrollOffset + 0.5), 0)
        content:SetSize(math.max(1, contentWidth), BUTTON_H)
    end
    updateScrollButtons()
end

local function scrollBy(amount)
    scrollOffset = scrollOffset + (tonumber(amount) or 0)
    applyScroll()
end

local function revealSelected()
    if not selectedButton then return end
    local x = selectedButton.egX or 0
    local right = x + (selectedButton:GetWidth() or 0)
    local visibleWidth = laneWidth()
    if x < scrollOffset then
        scrollOffset = x
    elseif right > scrollOffset + visibleWidth then
        scrollOffset = right - visibleWidth
    end
end

function CollectionBar.Refresh()
    if not (host and content) then return end
    local focus = focusID()
    local reveal = not hasBuilt or focus ~= lastFocus
    lastFocus, hasBuilt = focus, true

    releaseButtons()
    local entries = visibleEntries(focus)
    local x = 0
    for i = 1, #entries do
        local entry = entries[i]
        local selected = (entry.id == focus) and (entry.id ~= nil or focus == nil)
        local button, width = acquireButton(entry, selected)
        button.egX = x
        button:ClearAllPoints()
        button:SetPoint("LEFT", content, "LEFT", x, 0)
        x = x + width + BUTTON_GAP
    end
    contentWidth = math.max(0, x - (x > 0 and BUTTON_GAP or 0))
    if reveal then revealSelected() end
    applyScroll()
    CollectionBar.SyncFrameLevels()
end

local function scheduleRefresh()
    if layoutPending then return end
    layoutPending = true
    local function run()
        layoutPending = false
        if host then CollectionBar.Refresh() end
    end
    if C_Timer and C_Timer.After then C_Timer.After(0, run) else run() end
end

local function makePageButton(parent, previous)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(CONTROL_W, 28)
    local stem = previous and "Interface\\Buttons\\UI-SpellbookIcon-PrevPage-"
        or "Interface\\Buttons\\UI-SpellbookIcon-NextPage-"
    button:SetNormalTexture(stem .. "Up")
    button:SetPushedTexture(stem .. "Down")
    button:SetDisabledTexture(stem .. "Disabled")
    return button
end

function CollectionBar.SyncFrameLevels()
    if not host then return end
    local P = peer("Panel")
    local frame = P and type(P.GetFrame) == "function" and P.GetFrame() or panel
    local base = frame and frame:GetFrameLevel() or host:GetFrameLevel()
    host:SetFrameLevel(base + 2)
    if lane then lane:SetFrameLevel(base + 3) end
    if content then content:SetFrameLevel(base + 4) end
    if leftButton then leftButton:SetFrameLevel(base + 5) end
    if rightButton then rightButton:SetFrameLevel(base + 5) end
    if rootButton then rootButton:SetFrameLevel(base + 5) end
    for i = 1, used do
        local button = buttons[i]
        button:SetFrameLevel(base + (button == selectedButton and 6 or 5))
    end
end

function CollectionBar.SetWorkspace(id)
    workspace = tostring(id or "catalogue"):lower()
    if not host then return end
    local shown = workspace == WORKSPACE_ID
    host:SetShown(shown)
    if shown then CollectionBar.Refresh() end
end

function CollectionBar.Create(parent)
    if EditMode.Cat.SidePanel then return nil end
    if host then return host end
    panel = parent
    if not panel then
        local P = peer("Panel")
        panel = P and type(P.GetFrame) == "function" and P.GetFrame() or nil
    end
    if not panel then return nil end

    ensurePopups()

    host = CreateFrame("Frame", nil, panel)
    host:SetPoint("TOPLEFT", panel, "TOPLEFT", 7, -37)
    host:SetPoint("BOTTOMRIGHT", panel, "TOPRIGHT", -7, -87)

    leftButton = makePageButton(host, true)
    leftButton:SetPoint("LEFT", host, "LEFT", 0, 0)
    leftButton:SetScript("OnClick", function() scrollBy(-SCROLL_STEP) end)

    rootButton = CreateFrame("Button", nil, host, "BackdropTemplate")
    rootButton:SetSize(ROOT_W, 22)
    rootButton:SetPoint("RIGHT", host, "RIGHT", 0, 0)
    rootButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    rootButton:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
        insets = { left = 1, right = 1, top = 1, bottom = 1 },
    })
    rootButton:SetBackdropColor(0.035, 0.045, 0.075, 0.95)
    rootButton:SetBackdropBorderColor(0.55, 0.39, 0.16, 0.95)
    local rootText = rootButton:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    rootText:SetPoint("CENTER")
    rootText:SetText("New")
    rootButton:SetScript("OnClick", function(_, mouseButton)
        if mouseButton == "RightButton" then openMenu(nil) else CollectionBar.ShowCreate(nil) end
    end)
    rootButton:SetScript("OnEnter", function(self)
        self:SetBackdropColor(0.10, 0.12, 0.19, 1)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText("New Root Collection", 1, 1, 1)
        GameTooltip:AddLine("Create a collection at the top level.", 0.78, 0.78, 0.78, true)
        GameTooltip:AddLine("Right-click to import or export all collections.", GOLD_R, GOLD_G, GOLD_B, true)
        GameTooltip:Show()
    end)
    rootButton:SetScript("OnLeave", function(self)
        self:SetBackdropColor(0.035, 0.045, 0.075, 0.95)
        hideTooltip(self)
    end)

    rightButton = makePageButton(host, false)
    rightButton:SetPoint("RIGHT", rootButton, "LEFT", -3, 0)
    rightButton:SetScript("OnClick", function() scrollBy(SCROLL_STEP) end)

    lane = CreateFrame("Frame", nil, host)
    lane:SetPoint("TOPLEFT", leftButton, "TOPRIGHT", 2, 2)
    lane:SetPoint("BOTTOMRIGHT", rightButton, "BOTTOMLEFT", -2, -2)
    lane:SetClipsChildren(true)
    lane:EnableMouse(true)
    lane:EnableMouseWheel(true)
    lane:SetScript("OnMouseWheel", function(_, delta)
        scrollBy(delta > 0 and -SCROLL_STEP or SCROLL_STEP)
    end)

    content = CreateFrame("Frame", nil, lane)
    content:SetSize(1, BUTTON_H)
    content:SetPoint("LEFT", lane, "LEFT", 0, 0)

    host:SetScript("OnSizeChanged", scheduleRefresh)
    host:SetScript("OnShow", scheduleRefresh)

    local W = peer("Workspace")
    if W and type(W.GetActive) == "function" then
        local ok, active = pcall(W.GetActive)
        if ok and active then workspace = tostring(active):lower() end
    end
    host:SetShown(workspace == WORKSPACE_ID)
    CollectionBar.SyncFrameLevels()
    if host:IsShown() then CollectionBar.Refresh() else updateScrollButtons() end
    return host
end

EditMode.Cat.CollectionBar = CollectionBar
