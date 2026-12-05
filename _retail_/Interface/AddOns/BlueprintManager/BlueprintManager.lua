--#region Setup and models
local addonName = ...
BlueprintManager = {}

BlueprintManager.selectedTagForFiltering={}
BlueprintManager.currentTab = "personnal"
BlueprintManager.tabs = {}
BlueprintManager.tabButtons = {}
BlueprintManager.mainTabControls = {}
BlueprintManager.sharedList = BlueprintManager.sharedList or {}
-- Safe comparison function for blueprint sorting
local function safeCompare(a, b, field)
    local valueA = a[field] or ""
    local valueB = b[field] or ""
    
    -- Handle numeric fields
    if field == "blueprintObjectCount" then
        valueA = tonumber(valueA) or 0
        valueB = tonumber(valueB) or 0
    end
    
    -- Handle string fields (convert to lowercase for case-insensitive sorting)
    if type(valueA) == "string" and type(valueB) == "string" then
        valueA = string.lower(valueA)
        valueB = string.lower(valueB)
    end
    
    return valueA < valueB
end

BlueprintManager.orderingModeList={
    {label="Default",func= function(a,b) return safeCompare(a, b, "dateOfCreation") end},
    {label="By name (A-Z)",func= function(a,b) return safeCompare(a, b, "blueprintName") end},
    {label="By name (Z-A)",func= function(a,b) return safeCompare(b, a, "blueprintName") end},
    {label="By creator (A-Z)",func= function(a,b) return safeCompare(a, b, "creator") end},
    {label="By creator (Z-A)",func= function(a,b) return safeCompare(b, a, "creator") end},
    {label="By date (oldest first)",func= function(a,b) return safeCompare(a, b, "dateOfCreation") end},
    {label="By date (newest first)",func= function(a,b) return safeCompare(b, a, "dateOfCreation") end},
    {label="By object count (less first)",func= function(a,b) return safeCompare(a, b, "blueprintObjectCount") end},
    {label="By object count (more first)",func= function(a,b) return safeCompare(b, a, "blueprintObjectCount") end},
}
BlueprintManager.lastOrderingMode="Default"

BlueprintManager.sharedOrderingModeList={
    {label="Default",func= function(a,b) return safeCompare(a, b, "dateOfCreation") end},
    {label="By name (A-Z)",func= function(a,b) return safeCompare(a, b, "blueprintName") end},
    {label="By name (Z-A)",func= function(a,b) return safeCompare(b, a, "blueprintName") end},
    {label="By creator (A-Z)",func= function(a,b) return safeCompare(a, b, "creator") end},
    {label="By creator (Z-A)",func= function(a,b) return safeCompare(b, a, "creator") end},
    {label="By date (oldest first)",func= function(a,b) return safeCompare(a, b, "dateOfCreation") end},
    {label="By date (newest first)",func= function(a,b) return safeCompare(b, a, "dateOfCreation") end},
    {label="By object count (less first)",func= function(a,b) return safeCompare(a, b, "blueprintObjectCount") end},
    {label="By object count (more first)",func= function(a,b) return safeCompare(b, a, "blueprintObjectCount") end},
}
BlueprintManager.sharedLastOrderingMode="Default"

-- Variables saved to WTF
BlueprintManagerSavedVars = BlueprintManagerSavedVars or {}

-- Initialize saved variables with defaults
local function InitializeSavedVars()
    BlueprintManagerSavedVars.lastOrderingMode = BlueprintManagerSavedVars.lastOrderingMode or "Default"
    BlueprintManager.lastOrderingMode = BlueprintManagerSavedVars.lastOrderingMode
end

-- Save variables to WTF
local function SaveVarsToWTF()
    BlueprintManagerSavedVars.lastOrderingMode = BlueprintManager.lastOrderingMode
end

-- Function to apply sorting based on selected mode
local function ApplySorting()
    if not BlueprintManagerData or not BlueprintManagerData.blueprint then
        return
    end
    
    -- Find the sorting function for the current mode
    local sortFunc = nil
    for _, mode in ipairs(BlueprintManager.orderingModeList) do
        if mode.label == BlueprintManager.lastOrderingMode then
            sortFunc = mode.func
            break
        end
    end
    
    -- Apply sorting if a function is found
    if sortFunc then
        table.sort(BlueprintManagerData.blueprint, sortFunc)
    end
    
    -- Refresh the left panel to show sorted results
    BlueprintManager.RefreshLeftPanelKeepOffset()
end

local function GetSharedSortFunc()
    for _, mode in ipairs(BlueprintManager.sharedOrderingModeList or {}) do
        if mode.label == BlueprintManager.sharedLastOrderingMode then
            return mode.func
        end
    end
    return nil
end

local function SortSharedEntriesInPlace(entries)
    local sortFunc = GetSharedSortFunc()
    if sortFunc and entries then
        table.sort(entries, sortFunc)
    end
end

function BlueprintManager.ApplySharedSorting()
    if not BlueprintManager.sharedList then
        return
    end

    SortSharedEntriesInPlace(BlueprintManager.sharedList)

    if BlueprintManager.sharedFilterText and BlueprintManager.sharedFilterText ~= "" then
        BlueprintManager.ApplySharedFilter(BlueprintManager.sharedFilterText)
    else
        BlueprintManager.RenderSharedList()
    end
end

-- Function to create ordering dropdown
local function CreateOrderingDropdown(parent)
    local dropdown = CreateFrame("Frame", "BlueprintOrderingDropdown", parent, "UIDropDownMenuTemplate")
    dropdown:SetPoint("TOPLEFT", 47.5, -20) -- Position to the right of refresh button
    
    -- Initialize dropdown
    UIDropDownMenu_SetWidth(dropdown, 120)
    UIDropDownMenu_SetText(dropdown, BlueprintManager.lastOrderingMode)
    
    -- Dropdown initialization function
    local function InitializeDropdown(self, level)
        local info = UIDropDownMenu_CreateInfo()
        
        for i, mode in ipairs(BlueprintManager.orderingModeList) do
            info.text = mode.label
            info.value = mode.label
            info.func = function()
                BlueprintManager.lastOrderingMode = mode.label
                UIDropDownMenu_SetText(dropdown, mode.label)
                SaveVarsToWTF() -- Save the selection
                ApplySorting() -- Apply the sorting
            end
            info.checked = (mode.label == BlueprintManager.lastOrderingMode)
            UIDropDownMenu_AddButton(info, level)
        end
    end
    
    UIDropDownMenu_Initialize(dropdown, InitializeDropdown)
    
    return dropdown
end

local function CreateSharedOrderingDropdown(parent, anchorFrame)
    local dropdown = CreateFrame("Frame", "BlueprintSharedOrderingDropdown", parent, "UIDropDownMenuTemplate")
    dropdown:SetPoint("LEFT", anchorFrame, "RIGHT", -14, -2)

    UIDropDownMenu_SetWidth(dropdown, 130)
    UIDropDownMenu_SetText(dropdown, BlueprintManager.sharedLastOrderingMode)

    local function InitializeDropdown(self, level)
        local info = UIDropDownMenu_CreateInfo()

        for _, mode in ipairs(BlueprintManager.sharedOrderingModeList) do
            info.text = mode.label
            info.value = mode.label
            info.func = function()
                BlueprintManager.sharedLastOrderingMode = mode.label
                UIDropDownMenu_SetText(dropdown, mode.label)
                BlueprintManager.ApplySharedSorting()
            end
            info.checked = (mode.label == BlueprintManager.sharedLastOrderingMode)
            UIDropDownMenu_AddButton(info, level)
        end
    end

    UIDropDownMenu_Initialize(dropdown, InitializeDropdown)

    return dropdown
end

-- Event frame for ADDON_LOADED and PLAYER_LOGOUT
local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_LOGOUT")
eventFrame:SetScript("OnEvent", function(self, event, addonName)
    if event == "ADDON_LOADED" and addonName == "BlueprintManager" then
        InitializeSavedVars()
    elseif event == "PLAYER_LOGOUT" then
        SaveVarsToWTF()
    end
end)

--BlueprintManagerData={}
-- model for blueprint data 
-- [blueprintId] = {
--         blueprintName = "",
--         blueprintObjectCount = 0,
--         creator = "",
--         dateOfCreation = "",
--         icon="",
--         tags={NUMBERS},
--}
--BlueprintManagerData.blueprint={}

--model for tags data 
-- [tagId] = {
--         tagName = "",
--         icon="",
--         color=""
--}
--BlueprintManagerData.tags={}
-- // EpsilonLib for AddOnCommands:
local sendAddonCmd

if EpsilonLib and EpsilonLib.AddonCommands then
    sendAddonCmd = EpsilonLib.AddonCommands.Register("BlueprintManager")
else
    -- command, callbackFn, forceShowMessages
    function sendAddonCmd(command, callbackFn, forceShowMessages)
        if EpsilonLib and EpsilonLib.AddonCommands then
            -- Reassign it.
            sendAddonCmd = EpsilonLib.AddonCommands.Register("BlueprintManager")
            sendAddonCmd(command, callbackFn, forceShowMessages)
            return
        end

        -- Fallback ...
        print("Something went wrong with epsilib... report this please")
        SendChatMessage("." .. command, "GUILD")
    end
end

--#endregion

--#region Epsilon Always framing
-- Applies EpsilonLib's "Always" interface (metal border, leather title bar, title-bar divider, close button
-- position) to a PortraitFrameTemplate window - the same calls Epsilon_Phase_Codex and Epsilon_Viewer use.
-- Falls back to the previous Epsilon gold border if this EpsilonLib build has no Always framing.
local ALWAYS_LAYOUT_NO_PORTRAIT = "EpsilonAlwaysBorderFrameTemplateNoPortrait"
local LEGACY_LAYOUT_NO_PORTRAIT = "EpsilonGoldBorderFrameTemplateNoPortrait"
local TITLE_COLOR_HEX = "FF000F55" -- royal blue (drawn over the leather at TITLE_COLOR_ALPHA)
local TITLE_COLOR_ALPHA = 0.6

local function GetAlwaysLib()
    local ns = EpsilonLib and EpsilonLib.Utils and EpsilonLib.Utils.NineSlice
    if not (ns and ns.SetupEpsilonAlwaysTitleBar) then return nil end
    if not (NineSliceUtil.GetLayout and NineSliceUtil.GetLayout(ALWAYS_LAYOUT_NO_PORTRAIT)) then return nil end
    return ns
end

local function GetTitleColor()
    local color = CreateColorFromHexString(TITLE_COLOR_HEX)
    local r, g, b = color:GetRGB()
    return CreateColor(r, g, b, TITLE_COLOR_ALPHA)
end

--- Old-style title bar (gold border fallback): purple tint over the Blizzard title bar.
local function ApplyLegacyTitleBar(f, title, titleX)
    local titleBgColor = f:CreateTexture(nil, "BACKGROUND")
    local color = CreateColorFromHexString(TITLE_COLOR_HEX)
    titleBgColor:SetPoint("TOPLEFT", f.TitleBg)
    titleBgColor:SetPoint("BOTTOMRIGHT", f.TitleBg, -0, 0)
    titleBgColor:SetColorTexture(color:GetRGBA())
    f.TitleBgColor = titleBgColor
    local r,g,b = color:GetRGB()
    f.TitleBg:SetVertexColor(r,g,b, 1)

    f.TitleText:SetText(title)
    f.TitleText:SetPoint("LEFT", titleX or 80, 0) -- Fix title text position with no portrait
end

--- Frames a PortraitFrameTemplate window with the Always interface.
---@param frame Frame
---@param title string
---@param opts? table  opts.dragBar (boolean, add EpsilonLib's title drag bar), opts.legacyTitleX (fallback title offset)
function BlueprintManager.ApplyAlwaysFrame(frame, title, opts)
    opts = opts or {}
    ButtonFrameTemplateMinimizable_HidePortrait(frame)

    local ns = GetAlwaysLib()
    if not ns then
        NineSliceUtil.ApplyLayoutByName(frame.NineSlice, LEGACY_LAYOUT_NO_PORTRAIT)
        ApplyLegacyTitleBar(frame, title, opts.legacyTitleX)
        return false
    end

    -- Border, then the divider left of the close button and the close button in the Always position
    NineSliceUtil.ApplyLayoutByName(frame.NineSlice, ALWAYS_LAYOUT_NO_PORTRAIT)
    if ns.AddEpsilonAlwaysButtonBorders then
        ns.AddEpsilonAlwaysButtonBorders(frame.NineSlice, 1, 24)
    end
    if frame.CloseButton then
        frame.CloseButton:ClearAllPoints()
        frame.CloseButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 4, 9)
    end

    -- Leather title bar with the purple tint and centred title (needs the Always border applied first)
    ns.SetupEpsilonAlwaysTitleBar(frame, GetTitleColor(), title, opts.dragBar)

    -- The NineSlice is a child frame: keep the close button, drag bar and title above it
    local sliceLevel = frame.NineSlice:GetFrameLevel()
    if frame.CloseButton then frame.CloseButton:SetFrameLevel(sliceLevel + 2) end
    if frame.DragBar then frame.DragBar:SetFrameLevel(sliceLevel + 1) end
    if frame.TitleText then frame.TitleText:SetDrawLayer("OVERLAY", 7) end
    return true
end

-- Always metal divider bar (EpsilonLib\Resources\uiframemetalhorizontal2xc60, 256x512): the thick gold bar
-- with its shadows sits in rows 168-200, shown at half size (2x texture) = 16px.
local METAL_BAR_TEXTURE = "Interface/AddOns/EpsilonLib/Resources/uiframemetalhorizontal2xc60"
local METAL_BAR_V1, METAL_BAR_V2 = 168 / 512, 200 / 512
local METAL_BAR_SIZE = 16
local DIVIDER_H_Y = -43  -- top of the horizontal bar, from the main frame's top (under the toolbar)
local DIVIDER_V_X = 327  -- left of the vertical bar, from the main frame's left (just right of the list)

--- Creates (once) and positions the horizontal and vertical divider bars on the main window.
--- parent: the frame that owns the bars (the "personnal" tab, so they hide with it); positions are from the main window.
function BlueprintManager.UpdateDividerBars(parent)
    local f = BlueprintManager.mainFrame
    if not f then return end
    local owner = parent or f

    if not owner.dividerV then
        -- vertical: the horizontal bar turned 90 degrees (texture u runs down the screen, v across it)
        owner.dividerV = owner:CreateTexture(nil, "BORDER", nil, 1)
        owner.dividerV:SetTexture(METAL_BAR_TEXTURE)
        owner.dividerV:SetTexCoord(0, METAL_BAR_V1, 1, METAL_BAR_V1, 0, METAL_BAR_V2, 1, METAL_BAR_V2)

        -- horizontal: drawn above the vertical one so it caps the join
        owner.dividerH = owner:CreateTexture(nil, "BORDER", nil, 2)
        owner.dividerH:SetTexture(METAL_BAR_TEXTURE)
        owner.dividerH:SetTexCoord(0, 1, METAL_BAR_V1, METAL_BAR_V2)
    end

    owner.dividerH:ClearAllPoints()
    owner.dividerH:SetPoint("TOPLEFT", f, "TOPLEFT", 0, DIVIDER_H_Y)
    owner.dividerH:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, DIVIDER_H_Y)
    owner.dividerH:SetHeight(METAL_BAR_SIZE)

    owner.dividerV:ClearAllPoints()
    owner.dividerV:SetPoint("TOPLEFT", f, "TOPLEFT", DIVIDER_V_X, DIVIDER_H_Y - METAL_BAR_SIZE / 2)
    owner.dividerV:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", DIVIDER_V_X, 0)
    owner.dividerV:SetWidth(METAL_BAR_SIZE)
    owner.dividerH:Show()
    owner.dividerV:Show()
end
--#endregion

-- // Lookup lock: the server keeps a single ".lookup next" cursor per player, so the personal
-- fetch, the shared fetch and the public search must never paginate at the same time
-- (their pages would get mixed up). Lookups are queued and run one after another.
local LOOKUP_WATCHDOG_SECONDS = 15 -- max silence between two pages
local lookupQueue = {}
local currentLookupToken = nil
local lookupTokenCounter = 0
local lastLookupActivity = 0

local function StartNextLookup()
    if currentLookupToken or #lookupQueue == 0 then
        return
    end
    local lookup = table.remove(lookupQueue, 1)
    lookupTokenCounter = lookupTokenCounter + 1
    local token = lookupTokenCounter
    currentLookupToken = token
    lastLookupActivity = GetTime()
    -- Safety net: if no page comes back for a while, don't block every future lookup.
    -- Its late pages are then ignored (IsLookupCurrent), so a partial listing never prunes anything.
    local function watchdog()
        if currentLookupToken ~= token then
            return
        end
        if GetTime() - lastLookupActivity < LOOKUP_WATCHDOG_SECONDS then
            C_Timer.After(2, watchdog)
            return
        end
        currentLookupToken = nil
        if lookup.onAbort then
            lookup.onAbort()
        end
        StartNextLookup()
    end
    C_Timer.After(2, watchdog)
    lookup.starter(token)
end

-- starter(token) must eventually call ReleaseLookup(token) once its last page is parsed (or on failure).
-- onAbort (optional) runs if the watchdog gives up on it.
-- A lookup of the same kind already waiting in the queue is replaced (e.g. refresh spam).
local function QueueLookup(kind, starter, onAbort)
    for _, pending in ipairs(lookupQueue) do
        if pending.kind == kind then
            pending.starter = starter
            pending.onAbort = onAbort
            return
        end
    end
    table.insert(lookupQueue, { kind = kind, starter = starter, onAbort = onAbort })
    StartNextLookup()
end

-- Parsers call this first for every page: true if the page belongs to the running lookup
-- (and then counts as activity for the watchdog).
local function IsLookupCurrent(token)
    if token ~= nil and token == currentLookupToken then
        lastLookupActivity = GetTime()
        return true
    end
    return false
end

local function ReleaseLookup(token)
    if IsLookupCurrent(token) then
        currentLookupToken = nil
        StartNextLookup()
    end
end

local lastClickedObject;
local lastClickedObjectIndex;
local lastOffset=0
local filteredTags = {}
local isFilteringTags = false

local function SetTabButtonActiveVisual(button, isActive)
    if not button or not button.background then
        return
    end

    if isActive then
        button.background:SetVertexColor(0.7, 0.9, 1, 1)
        if button.selectedHighlight then
            button.selectedHighlight:Show()
        end
    else
        button.background:SetVertexColor(1, 1, 1, 1)
        if button.selectedHighlight then
            button.selectedHighlight:Hide()
        end
    end
end

local function HideAuxiliaryPanelsForTabSwitch(tabId)
    -- The filter panel belongs to one tab (personal or shared): close it when leaving that tab.
    if BlueprintManager.filterPanel and BlueprintManager.filterPanelMode ~= tabId then
        BlueprintManager.filterPanel:Hide()
        BlueprintManager.filterPanel = nil
        BlueprintManager.filterPanelMode = nil
    end

    if tabId ~= "personnal" and BlueprintManager.tagManager and BlueprintManager.tagManager:IsShown() then
        BlueprintManager.tagManager:Hide()
        BlueprintManager.tagManager = nil
    end
end

function BlueprintManager.SwitchTab(tabId)
    if not BlueprintManager.tabs or not BlueprintManager.tabs[tabId] then
        return
    end

    for id, frame in pairs(BlueprintManager.tabs) do
        frame:SetShown(id == tabId)
    end

    for id, button in pairs(BlueprintManager.tabButtons or {}) do
        SetTabButtonActiveVisual(button, id == tabId)
    end

    BlueprintManager.currentTab = tabId

    HideAuxiliaryPanelsForTabSwitch(tabId)

    if tabId == "personnal" and BlueprintManager._personalListDirty then
        -- A personal fetch completed while another tab was shown: rebuild from the fresh data now.
        BlueprintManager._personalListDirty = nil
        BlueprintManager.RefreshLeftPanelKeepOffset()

        local loaded = BlueprintManager.editionPanel and BlueprintManager.editionPanel.blueprint
        if loaded then
            local stillExists = false
            for _, blueprint in ipairs(BlueprintManagerData.blueprint) do
                if blueprint == loaded then
                    stillExists = true
                    break
                end
            end
            if not stillExists then
                BlueprintManager.createRightPanelForMainFrame()
            end
        end
    end

    if tabId == "shared" then
        if not BlueprintManager._sharedLoaded then
            BlueprintManager._sharedLoaded = true
            BlueprintManager.FetchSharedBlueprintData()
        elseif BlueprintManager.RenderSharedList then
            BlueprintManager.RenderSharedList()
        end
    end
end

local function RGBAToNormalized(r, g, b,a)
    return r / 255, g / 255, b / 255, a / 255
end

local function SanitizeAddonMessage(message)
    return (message or ""):gsub("|cff%x%x%x%x%x%x", ""):gsub("|r", "")
end

local function TruncateTextToWidth(text, fontString, maxWidth)
    -- Handle empty or nil text
    if not text or text == "" then
        return ""
    end
    
    local originalFontString = fontString
    local isEditBox = fontString:GetObjectType() == "EditBox"
    
    -- If fontString is an editbox, create a temp fontString for measurement
    if isEditBox then
        local tempFontString = fontString:CreateFontString(nil, "OVERLAY")
        -- Get font from EditBox, with fallback
        local fontObject = fontString:GetFontObject()
        if fontObject then
            tempFontString:SetFontObject(fontObject)
        else
            -- Fallback to a default font if EditBox doesn't have one
            tempFontString:SetFontObject("GameFontHighlight")
        end
        fontString = tempFontString
    end
    
    -- Set the text temporarily to measure it
    fontString:SetText(text)
    local textWidth = fontString:GetStringWidth()
    
    -- If it fits, return as is (don't modify EditBox)
    if textWidth <= maxWidth then
        if not isEditBox then
            fontString:SetText(text)
        end
        return text
    end
    
    -- If it doesn't fit, truncate with ellipsis
    local ellipsis = "..."
    fontString:SetText(ellipsis)
    local ellipsisWidth = fontString:GetStringWidth()
    
    -- If even ellipsis doesn't fit, return just ellipsis
    if ellipsisWidth > maxWidth then
        if not isEditBox then
            fontString:SetText(ellipsis)
        end
        return ellipsis
    end
    
    -- Binary search to find the longest text that fits
    local left, right = 1, #text
    local result = ""
    
    while left <= right do
        local mid = math.floor((left + right) / 2)
        local truncated = string.sub(text, 1, mid) .. ellipsis
        fontString:SetText(truncated)
        local truncatedWidth = fontString:GetStringWidth()
        
        if truncatedWidth <= maxWidth then
            result = truncated
            left = mid + 1
        else
            right = mid - 1
        end
    end
    
    local finalResult = result ~= "" and result or ellipsis
    
    -- Only set text on the original fontString if it's NOT an EditBox
    if not isEditBox then
        originalFontString:SetText(finalResult)
    end

    return finalResult
end

function BlueprintManager.HideTooltip()
    GameTooltip:Hide() -- Cache le tooltip
end

function BlueprintManager.ShowTooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT") -- Positionne le tooltip à droite du bouton
    
    -- Clear any existing tooltip content
    GameTooltip:ClearLines()
    
    local text = self.tooltipText or ""
    local maxLineLength = 50 -- Increased to allow more text per line
    
    -- Function to break long text into manageable chunks (word-aware)
    local function wrapText(inputText, maxLen)
        local lines = {}
        
        -- Split by existing line breaks first
        for line in (inputText .. "\n"):gmatch("([^\n]*)\n") do
            if #line <= maxLen then
                if #line > 0 then -- Don't add empty lines
                    table.insert(lines, line)
                end
            else
                -- Break long lines at word boundaries
                local words = {}
                for word in line:gmatch("%S+") do
                    table.insert(words, word)
                end
                
                local currentLine = ""
                for i, word in ipairs(words) do
                    local testLine = currentLine == "" and word or (currentLine .. " " .. word)
                    if #testLine <= maxLen then
                        currentLine = testLine
                    else
                        -- Add current line and start new one
                        if currentLine ~= "" then
                            table.insert(lines, currentLine)
                        end
                        currentLine = word
                    end
                end
                
                -- Add the last line if it's not empty
                if currentLine ~= "" then
                    table.insert(lines, currentLine)
                end
            end
        end
        
        return lines
    end
    
    -- Always use the wrapping approach for consistency
    local wrappedLines = wrapText(text, maxLineLength)
    
    if #wrappedLines > 1 then
        -- For multi-line tooltips, combine all lines with newlines and use SetText
        local combinedText = table.concat(wrappedLines, "\n")
        GameTooltip:SetText(combinedText, 1, 1, 1, 1, true)
    elseif #wrappedLines == 1 then
        -- Single line tooltip
        GameTooltip:SetText(wrappedLines[1], 1, 1, 1, 1, false)
    else
        -- Fallback for empty text
        GameTooltip:SetText(text, 1, 1, 1, 1, false)
    end
    
    GameTooltip:Show() -- Affiche le tooltip
end

function BlueprintManager.RegisterTooltip(frame, tooltip)
    frame.tooltipText = tooltip
    frame:HookScript("OnEnter", BlueprintManager.ShowTooltip)
    frame:HookScript("OnLeave", PhaseToolkit.HideTooltip)
end

local function disableInteraction(component)
    component:EnableMouse(false)
    component:SetMouseClickEnabled(false)
end

local function enableInteraction(component)
    component:EnableMouse(true)
    component:SetMouseClickEnabled(true)
end

-- // Group sharing of addon-only blueprint metadata (icon/tags) the server doesn't track.
local AceComm = LibStub("AceComm-3.0")
local LibSerialize = LibStub("LibSerialize")
local LibDeflate = LibStub("LibDeflate")
AceComm:Embed(BlueprintManager)

local SHARE_COMM_PREFIX = "BPMShare"

local function SerializeShareData(data)
    local serialized = LibSerialize:Serialize(data)
    local compressed = LibDeflate:CompressDeflate(serialized)
    return LibDeflate:EncodeForWoWAddonChannel(compressed)
end

local function DeserializeShareData(encoded)
    local decoded = LibDeflate:DecodeForWoWAddonChannel(encoded)
    if not decoded then return nil end
    local decompressed = LibDeflate:DecompressDeflate(decoded)
    if not decompressed then return nil end
    local success, data = LibSerialize:Deserialize(decompressed)
    if not success then return nil end
    return data
end

local function GetGroupDistribution()
    if IsInRaid() then
        return "RAID"
    elseif IsInGroup() then
        return "PARTY"
    end
    return nil
end

local function GetGroupMemberNames()
    local names = {}
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            local unit = "raid"..i
            if UnitExists(unit) and not UnitIsUnit(unit, "player") then
                table.insert(names, (GetUnitName(unit, true)))
            end
        end
    elseif IsInGroup() then
        for i = 1, GetNumSubgroupMembers() do
            local unit = "party"..i
            if UnitExists(unit) then
                table.insert(names, (GetUnitName(unit, true)))
            end
        end
    end
    return names
end

local MAX_SHARED_TAGS = 50
local MAX_SHARED_STRING_LENGTH = 256

-- Data received from other clients is untrusted (old versions, bugs): keep only well-formed values.
local function SanitizeReceivedShareMeta(blueprintId, icon, tags)
    if type(blueprintId) == "number" then
        blueprintId = tostring(blueprintId)
    end
    if type(blueprintId) ~= "string" or not blueprintId:match("^%d+$") then
        return nil
    end

    if type(icon) == "number" then
        icon = tostring(icon)
    end
    if type(icon) ~= "string" or #icon > MAX_SHARED_STRING_LENGTH then
        icon = nil
    end

    local cleanTags = {}
    if type(tags) == "table" then
        for _, tag in ipairs(tags) do
            if type(tag) == "string" and tag ~= "" and #tag <= MAX_SHARED_STRING_LENGTH then
                table.insert(cleanTags, tag)
                if #cleanTags >= MAX_SHARED_TAGS then
                    break
                end
            end
        end
    end

    return blueprintId, icon, cleanTags
end

local DEFAULT_BLUEPRINT_ICON = "Interface\\Icons\\inv_mechagon_blueprints"

-- Icon/tags received via group share for this id (sanitized again: older saved data wasn't).
local function GetReceivedShareMeta(blueprintId)
    local meta = BlueprintManagerData.sharedBlueprintMeta and BlueprintManagerData.sharedBlueprintMeta[blueprintId]
    if type(meta) ~= "table" then
        return DEFAULT_BLUEPRINT_ICON, {}
    end
    local _, icon, tags = SanitizeReceivedShareMeta(blueprintId, meta.icon, meta.tags)
    return (icon and icon ~= "") and icon or DEFAULT_BLUEPRINT_ICON, tags or {}
end

local function ApplyReceivedShareMeta(blueprintId, icon, tags)
    blueprintId, icon, tags =SanitizeReceivedShareMeta(blueprintId, icon, tags)
    if not blueprintId then return end
    BlueprintManagerData.sharedBlueprintMeta = BlueprintManagerData.sharedBlueprintMeta or {}
    BlueprintManagerData.sharedBlueprintMeta[blueprintId] = { icon = icon, tags = tags }

    local existing = BlueprintManagerData.sharedBlueprint and BlueprintManagerData.sharedBlueprint[blueprintId]
    if existing then
        existing.icon = (icon and icon ~= "") and icon or existing.icon
        existing.tags = tags or existing.tags

        if BlueprintManager.currentTab == "shared" and BlueprintManager.RenderSharedList then
            BlueprintManager.RenderSharedList()
        end
        if BlueprintManager.sharedSelectedEntry == existing and BlueprintManager.RenderSharedDetails then
            BlueprintManager.RenderSharedDetails(existing)
        end
    end
end

BlueprintManager:RegisterComm(SHARE_COMM_PREFIX, function(prefix, message, distribution, sender)
    if Ambiguate(sender or "", "none") == UnitName("player") then
        return
    end
    local data = DeserializeShareData(message)
    if type(data) ~= "table" then return end
    ApplyReceivedShareMeta(data.blueprintId, data.icon, data.tags)
end)

function BlueprintManager.ShareBlueprintWithGroup(blueprint)
    if not blueprint then return end
    local distribution = GetGroupDistribution()
    if not distribution then return end

    local members = GetGroupMemberNames()
    for _, playerName in ipairs(members) do
        sendAddonCmd("gobject blueprint share "..blueprint.blueprintId.." "..playerName)
    end

    local payload = SerializeShareData({
        blueprintId = blueprint.blueprintId,
        icon = blueprint.icon,
        tags = blueprint.tags,
    })
    BlueprintManager:SendCommMessage(SHARE_COMM_PREFIX, payload, distribution)

    print(string.format("|cff00ccff[Blueprint Manager]|r \"%s\" shared with %d group member%s.",
        blueprint.blueprintName or blueprint.blueprintId, #members, #members > 1 and "s" or ""))
end

function BlueprintManager.RefreshShareButtonState()
    local btn = BlueprintManager.editionPanel and BlueprintManager.editionPanel.shareButton
    if not btn then return end

    -- Mouse stays enabled so the tooltip can explain why sharing is unavailable.
    if not btn.blueprint then
        btn.shareDisabled = true
        btn.tooltipText = "Select a blueprint to share it with your group"
    elseif not GetGroupDistribution() then
        btn.shareDisabled = true
        btn.tooltipText = "You must be in a group with the people you want to share with"
    else
        btn.shareDisabled = false
        btn.tooltipText = "Share this blueprint's icon and tags with your group"
    end
end

local shareGroupEventFrame = CreateFrame("Frame")
shareGroupEventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
shareGroupEventFrame:SetScript("OnEvent", function()
    BlueprintManager.RefreshShareButtonState()
end)

local function getTagInfoByName(tagName)
    if BlueprintManagerData.tags then
        for i, tag in ipairs(BlueprintManagerData.tags) do
            if tag.name == tagName then
                return tag
            end
        end
    end
    return nil
end

local function UpdateBlueprint(BlueprintToLoad)
    if BlueprintToLoad then
        -- Use the stored full name if available, otherwise get from EditBox
        local newName = BlueprintManager.currentBlueprintFullNameUntruncated or BlueprintManager.editionPanel.champDeNom:GetText()
        
        -- Store original name for comparison
        local originalName = BlueprintToLoad.blueprintName
        
        --getting rid of space in the name of the blueprint
        newName = newName:gsub("%s+", "_")
        local newDescription = BlueprintManager.editionPanel.descriptionField:GetText()

        if newDescription ~= BlueprintToLoad.description then
            sendAddonCmd("gobject blueprint description "..BlueprintToLoad.blueprintId.." "..newDescription,function(success, replies)
                BlueprintToLoad.description = newDescription;
                if success then
                    BlueprintManager.RefreshLeftPanelKeepOffset()
                    BlueprintManager.createRightPanelForMainFrame(BlueprintToLoad)
                end
            end)
            return
        end
        print("Renaming blueprint to "..newName)
        if newName ~= originalName then
            sendAddonCmd("gobject blueprint rename "..BlueprintToLoad.blueprintId.." "..newName, function(success, replies)
            BlueprintToLoad.blueprintName = newName;
            BlueprintManager.currentBlueprintFullNameUntruncated = newName; -- Update stored name
            if success then
                BlueprintManager.RefreshLeftPanelKeepOffset()
                BlueprintManager.createRightPanelForMainFrame(BlueprintToLoad)
            end
            end)
            return
        end

        BlueprintManager.RefreshLeftPanelKeepOffset()
        BlueprintManager.createRightPanelForMainFrame(BlueprintToLoad)
    end
end

local function createTechnicalButton(BlueprintToLoad)
    BlueprintManager.editionPanel.SpawnButton= CreateFrame("Button", nil, BlueprintManager.editionPanel)
    BlueprintManager.editionPanel.SpawnButton:SetSize(25, 25)
    BlueprintManager.editionPanel.SpawnButton:SetPoint("TOPLEFT",5,24)
    BlueprintManager.editionPanel.SpawnButton.icon = BlueprintManager.editionPanel.SpawnButton:CreateTexture(nil, "OVERLAY")

    BlueprintManager.editionPanel.SpawnButton.icon:SetTexture("Interface\\AddOns\\BlueprintManager\\assets\\buttons\\BPMAddButton.blp")
    BlueprintManager.editionPanel.SpawnButton.icon:SetSize(25,25)
    BlueprintManager.editionPanel.SpawnButton.icon:SetAllPoints()
    
    BlueprintManager.editionPanel.SpawnButton:SetScript("OnEnter", function(self)
        self.icon:SetVertexColor(0.8, 0.8, 1, 1) -- Light blue highlight
    end)

    BlueprintManager.editionPanel.SpawnButton:SetScript("OnLeave", function(self)
        self.icon:SetVertexColor(1, 1, 1, 1) -- Reset to normal
    end)

    BlueprintManager.editionPanel.SpawnButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    BlueprintManager.editionPanel.SpawnButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    BlueprintManager.RegisterTooltip(BlueprintManager.editionPanel.SpawnButton, "Spawn the blueprint")

    if(not BlueprintToLoad) then
        disableInteraction(BlueprintManager.editionPanel.SpawnButton);
    
        BlueprintManager.editionPanel.SpawnButton:SetScript("OnClick", function()
        end)
    else
        enableInteraction(BlueprintManager.editionPanel.SpawnButton);
        
        BlueprintManager.editionPanel.SpawnButton:SetScript("OnClick", function()
            sendAddonCmd("gobject blueprint spawn "..BlueprintToLoad.blueprintId)
        end)
    end

    BlueprintManager.editionPanel.deleteButton = CreateFrame("Button", nil, BlueprintManager.editionPanel)
    BlueprintManager.editionPanel.deleteButton:SetSize(25, 25)
    BlueprintManager.editionPanel.deleteButton:SetPoint("TOPLEFT",30,24)
    BlueprintManager.editionPanel.deleteButton.icon = BlueprintManager.editionPanel.deleteButton:CreateTexture(nil, "OVERLAY")
    BlueprintManager.editionPanel.deleteButton.icon:SetTexture("Interface\\AddOns\\BlueprintManager\\assets\\buttons\\BPMXButton.blp")
    BlueprintManager.editionPanel.deleteButton.icon:SetSize(25,25)
    BlueprintManager.editionPanel.deleteButton.icon:SetAllPoints()

    BlueprintManager.editionPanel.deleteButton:SetScript("OnEnter", function(self)
        self.icon:SetVertexColor(0.8, 0.8, 1, 1) -- Light blue highlight
    end)

    BlueprintManager.editionPanel.deleteButton:SetScript("OnLeave", function(self)
        self.icon:SetVertexColor(1, 1, 1, 1) -- Reset to normal
    end)

    BlueprintManager.editionPanel.deleteButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    BlueprintManager.editionPanel.deleteButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    -- color the word "DELETE" in the tooltip
    --#FFFF0000

    BlueprintManager.RegisterTooltip(BlueprintManager.editionPanel.deleteButton, "|cffff0000Delete|r the blueprint from your blueprints")

    if(not BlueprintToLoad) then
        disableInteraction(BlueprintManager.editionPanel.deleteButton);
    
        BlueprintManager.editionPanel.deleteButton:SetScript("OnClick", function()
        end)
    else
        enableInteraction(BlueprintManager.editionPanel.deleteButton);
        
        BlueprintManager.editionPanel.deleteButton:SetScript("OnClick", function()
            StaticPopup_Show("CONFIRM_DELETE_BLUEPRINT", nil, nil, BlueprintToLoad)
        end)
    end

    BlueprintManager.editionPanel.resetButton = CreateFrame("Button", nil, BlueprintManager.editionPanel)
    BlueprintManager.editionPanel.resetButton:SetSize(25, 25)
    BlueprintManager.editionPanel.resetButton:SetPoint("TOPLEFT", 55, 24)
    BlueprintManager.editionPanel.resetButton.texture = BlueprintManager.editionPanel.resetButton:CreateTexture(nil, "BORDER")
    BlueprintManager.editionPanel.resetButton.texture:SetTexture("Interface\\AddOns\\BlueprintManager\\assets\\buttons\\BPMBackButton.blp")
    BlueprintManager.editionPanel.resetButton.texture:SetSize(25,25)
    BlueprintManager.editionPanel.resetButton.texture:SetAllPoints()

    BlueprintManager.editionPanel.resetButton:SetScript("OnEnter", function(self)
        self.texture:SetVertexColor(0.8, 0.8, 1, 1) -- Light blue highlight
    end)

    BlueprintManager.editionPanel.resetButton:SetScript("OnLeave", function(self)
        self.texture:SetVertexColor(1, 1, 1, 1) -- Reset to normal
    end)

    BlueprintManager.editionPanel.resetButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    BlueprintManager.editionPanel.resetButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)


    BlueprintManager.RegisterTooltip(BlueprintManager.editionPanel.resetButton, "Stop modifying the blueprint")

    if(not BlueprintToLoad) then
        disableInteraction(BlueprintManager.editionPanel.resetButton);
    
        BlueprintManager.editionPanel.resetButton:SetScript("OnClick", function()end)
    else
        enableInteraction(BlueprintManager.editionPanel.resetButton);
        
        BlueprintManager.editionPanel.resetButton:SetScript("OnClick", function()
            if(lastClickedObject and lastClickedObjectIndex) then
                lastClickedObject.background:SetVertexColor(1, 1, 1) -- Revert to original color
                lastClickedObject = nil
                lastClickedObjectIndex = nil
            end
            BlueprintManager.createRightPanelForMainFrame()
        end)
    end

    BlueprintManager.editionPanel.updateButton = CreateFrame("Button", nil, BlueprintManager.editionPanel)
    BlueprintManager.editionPanel.updateButton:SetSize(25, 25)
    BlueprintManager.editionPanel.updateButton:SetPoint("TOPLEFT",80,24)
    BlueprintManager.editionPanel.updateButton.texture = BlueprintManager.editionPanel.updateButton:CreateTexture(nil, "OVERLAY")
    BlueprintManager.editionPanel.updateButton.texture:SetTexture("Interface\\AddOns\\BlueprintManager\\assets\\buttons\\BPMUpButton.blp")
    BlueprintManager.editionPanel.updateButton.texture:SetSize(25,25)
    BlueprintManager.editionPanel.updateButton.texture:SetAllPoints()

    BlueprintManager.editionPanel.updateButton:SetScript("OnEnter", function(self)
        self.texture:SetVertexColor(0.8, 0.8, 1, 1) -- Light blue highlight
    end)

    BlueprintManager.editionPanel.updateButton:SetScript("OnLeave", function(self)
        self.texture:SetVertexColor(1, 1, 1, 1) -- Reset to normal
    end)

    BlueprintManager.editionPanel.updateButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    BlueprintManager.editionPanel.updateButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)

    if(not BlueprintToLoad) then
        disableInteraction(BlueprintManager.editionPanel.updateButton);
    
        BlueprintManager.editionPanel.updateButton:SetScript("OnClick", function()end)
    else
        enableInteraction(BlueprintManager.editionPanel.updateButton);
        
        BlueprintManager.editionPanel.updateButton:SetScript("OnClick", function()
            StaticPopup_Show("CONFIRM_UPDATE_BLUEPRINT", nil, nil, BlueprintToLoad)
        end)
    end

    BlueprintManager.RegisterTooltip(BlueprintManager.editionPanel.updateButton, "Update the blueprint with selected group")

    BlueprintManager.editionPanel.shareButton = CreateFrame("Button", nil, BlueprintManager.editionPanel)
    BlueprintManager.editionPanel.shareButton:SetSize(25, 25)
    BlueprintManager.editionPanel.shareButton:SetPoint("TOPLEFT",105,24)
    BlueprintManager.editionPanel.shareButton.background = BlueprintManager.editionPanel.shareButton:CreateTexture(nil, "BACKGROUND")
    BlueprintManager.editionPanel.shareButton.background:SetTexture("Interface/AddOns/"..addonName.."/assets/buttons/BPMEmptyButton.blp")
    BlueprintManager.editionPanel.shareButton.background:SetAllPoints()
    BlueprintManager.editionPanel.shareButton.icon = BlueprintManager.editionPanel.shareButton:CreateTexture(nil, "OVERLAY")
    BlueprintManager.editionPanel.shareButton.icon:SetAtlas("socialqueuing-icon-group")
    BlueprintManager.editionPanel.shareButton.icon:SetSize(16, 16)
    BlueprintManager.editionPanel.shareButton.icon:SetPoint("CENTER")

    BlueprintManager.editionPanel.shareButton:SetScript("OnEnter", function(self)
        self.icon:SetVertexColor(0.8, 0.8, 1, 1)
    end)
    BlueprintManager.editionPanel.shareButton:SetScript("OnLeave", function(self)
        self.icon:SetVertexColor(1, 1, 1, 1)
    end)
    BlueprintManager.editionPanel.shareButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    BlueprintManager.editionPanel.shareButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)

    BlueprintManager.editionPanel.shareButton.blueprint = BlueprintToLoad
    BlueprintManager.RegisterTooltip(BlueprintManager.editionPanel.shareButton, "")
    BlueprintManager.editionPanel.shareButton:SetScript("OnClick", function(self)
        if self.shareDisabled or not self.blueprint then return end
        BlueprintManager.ShareBlueprintWithGroup(self.blueprint)
    end)
    BlueprintManager.RefreshShareButtonState()

    BlueprintManager.editionPanel.validationButton = CreateFrame("Button", nil, BlueprintManager.editionPanel)
    BlueprintManager.editionPanel.validationButton:SetSize(25, 25)
    BlueprintManager.editionPanel.validationButton:SetPoint("TOPRIGHT",BlueprintManager.editionPanel,"TOPRIGHT",-5,24)
    BlueprintManager.editionPanel.validationButton.texture = BlueprintManager.editionPanel.validationButton:CreateTexture(nil, "OVERLAY")
    BlueprintManager.editionPanel.validationButton.texture:SetTexture("Interface/AddOns/"..addonName.."/assets/buttons/BPMTickButton.blp")
    BlueprintManager.editionPanel.validationButton.texture:SetSize(25,25)
    BlueprintManager.editionPanel.validationButton.texture:SetAllPoints()

    BlueprintManager.editionPanel.validationButton:SetScript("OnEnter", function(self)
        self.texture:SetVertexColor(0.8, 0.8, 1, 1) -- Light blue highlight
    end)

    BlueprintManager.editionPanel.validationButton:SetScript("OnLeave", function(self)
        self.texture:SetVertexColor(1, 1, 1, 1) -- Reset to normal
    end)

    BlueprintManager.editionPanel.validationButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    BlueprintManager.editionPanel.validationButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)

    BlueprintManager.RegisterTooltip(BlueprintManager.editionPanel.validationButton, "Apply the changes")

    if(not BlueprintToLoad) then
        disableInteraction(BlueprintManager.editionPanel.validationButton);
    
        BlueprintManager.editionPanel.validationButton:SetScript("OnClick", function()end)
    else
        enableInteraction(BlueprintManager.editionPanel.validationButton);
        
        BlueprintManager.editionPanel.validationButton:SetScript("OnClick", function()
            StaticPopup_Show("CONFIRM_APPLY_CHANGES", nil, nil, BlueprintToLoad)
        end)
    end

end

local function createTagListForRightPanel(lineTexture,BlueprintToLoad)
    for i = 1, 4 do
        local blueprintFrame = _G["RPTagFrame"..i] 
        if blueprintFrame then
            blueprintFrame:Hide()
            _G["RPTagFrame"..i]  = nil
        end
    end
    
    BlueprintManager.editionPanel.tagSection = CreateFrame("Frame", nil, BlueprintManager.editionPanel)
    BlueprintManager.editionPanel.tagSection:SetSize(200, 100)
    BlueprintManager.editionPanel.tagSection:SetPoint("TOP", lineTexture, "BOTTOM",-25, -10)

    BlueprintManager.editionPanel.tagSection.title = BlueprintManager.editionPanel.tagSection:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    BlueprintManager.editionPanel.tagSection.title:SetPoint("TOP", BlueprintManager.editionPanel.tagSection, "TOP", -60, 5)
    BlueprintManager.editionPanel.tagSection.title:SetText("Tags")

    BlueprintManager.editionPanel.tagSection.tagList = CreateFrame("Frame", nil, BlueprintManager.editionPanel.tagSection)
    BlueprintManager.editionPanel.tagSection.tagList:SetSize(110, 80)
    BlueprintManager.editionPanel.tagSection.tagList:SetPoint("TOP", BlueprintManager.editionPanel.tagSection, "BOTTOM", 20, -5)

    -- Create scroll frame with original positioning
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame = CreateFrame("ScrollFrame", nil, BlueprintManager.editionPanel.tagSection.tagList, "FauxScrollFrameTemplate")
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame:SetPoint("TOPLEFT",BlueprintManager.editionPanel.tagSection.title,"BOTTOMLEFT", -40, -5)
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame:SetSize(110, 120)
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:Hide()

    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar = CreateFrame("Slider", nil, BlueprintManager.editionPanel.tagSection.tagList.scrollFrame, "UIPanelScrollBarTemplate")
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:SetMinMaxValues(0, math.max(0, math.ceil(#BlueprintToLoad.tags/6) - 1))
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:SetValueStep(1)
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar.scrollStep = 1
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:SetValue(0)
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:SetWidth(16)
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame:Show()
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:SetScript("OnValueChanged", function(self, value)
        FauxScrollFrame_OnVerticalScroll(self:GetParent(), value, 20, function()
            BlueprintManager.editionPanel.tagSection.tagList.Update()
        end)
    end)

    local content = CreateFrame("Frame", nil, BlueprintManager.editionPanel.tagSection.tagList)
    content:SetSize(BlueprintManager.editionPanel.tagSection.tagList.scrollFrame:GetWidth(), BlueprintManager.editionPanel.tagSection.tagList.scrollFrame:GetHeight())
    content:SetPoint("TOPLEFT",BlueprintManager.editionPanel.tagSection.title,"BOTTOMLEFT", -40, -5)
    content:Show()
    
    -- Also enable mouse wheel on content frame
    content:EnableMouseWheel(true)
    content:SetScript("OnMouseWheel", function(self, direction)
        -- Forward to parent scrollFrame
        BlueprintManager.editionPanel.tagSection.tagList.scrollFrame:GetScript("OnMouseWheel")(BlueprintManager.editionPanel.tagSection.tagList.scrollFrame, direction)
    end)

    -- Update function for the scroll frame
    function BlueprintManager.editionPanel.tagSection.tagList.Update()
        local scrollOffset = BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:GetValue()
        local numTags = #BlueprintToLoad.tags
        
        for i = 1, 6 do
            local index = scrollOffset * 6 + i
            local tagFrame = _G["RPTagFrame"..i]

            if not tagFrame then
                tagFrame = CreateFrame("Frame", "RPTagFrame"..i, content)
                tagFrame:SetSize(110, 20)
                tagFrame:SetPoint("TOPLEFT", 0, -((i - 1) * 20))

                tagFrame.background = tagFrame:CreateTexture(nil, "BACKGROUND")
                tagFrame.background:SetTexture("Interface/AddOns/"..addonName.."/assets/BlueprintManagerFrame.blp");
                    tagFrame.background:SetTexCoord(
                        77/512, (77+360)/512,
                        26/128, (26+78)/128
                    );
                tagFrame.background:SetPoint("TOPLEFT", 0, 0)
                tagFrame.background:SetSize(tagFrame:GetWidth(), tagFrame:GetHeight())

                tagFrame.topLeftDecoration = tagFrame:CreateTexture(nil, "OVERLAY")
                tagFrame.topLeftDecoration:SetTexture("Interface/AddOns/"..addonName.."/assets/CornerTopLeft.blp");
                tagFrame.topLeftDecoration:SetPoint("TOPLEFT", tagFrame, "TOPLEFT", 1, 0)
                tagFrame.topLeftDecoration:SetSize(20, 20)

                tagFrame.bottomRightDecoration = tagFrame:CreateTexture(nil, "OVERLAY")
                tagFrame.bottomRightDecoration:SetTexture("Interface/AddOns/"..addonName.."/assets/CornerBottomRight.blp");
                tagFrame.bottomRightDecoration:SetPoint("BOTTOMRIGHT", tagFrame, "BOTTOMRIGHT", -1, 0)
                tagFrame.bottomRightDecoration:SetSize(20, 20)

                tagFrame.nameText = tagFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                tagFrame.nameText:SetPoint("LEFT",tagFrame.background,"LEFT", 10, 0)
                tagFrame.nameText:SetSize(100, 20)
                tagFrame.nameText:SetJustifyH("LEFT")
                -- use the triming func here
            end

            if index <= numTags then
                local tag = BlueprintToLoad.tags[index]

                TruncateTextToWidth(tag, tagFrame.nameText,100)

                local fetchedTag=getTagInfoByName(tag)
                if fetchedTag then
                    local color = CreateColorFromHexString("FF"..fetchedTag.color[1])
                    local r,g,b = color:GetRGB()
                    tagFrame.topLeftDecoration:SetVertexColor(r,g,b)
                    tagFrame.bottomRightDecoration:SetVertexColor(r,g,b)
                else
                    -- Use default colors when tag doesn't exist in database
                    tagFrame.topLeftDecoration:SetVertexColor(0.5, 0.5, 0.5) -- Gray
                    tagFrame.bottomRightDecoration:SetVertexColor(0.5, 0.5, 0.5) -- Gray
                end
                tagFrame:Show()
            else
                tagFrame:Hide()
            end
        end

        -- Update scrollbar range based on current number of tags
        local maxScroll = math.max(0, math.ceil(numTags/6) - 1)
        BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:SetMinMaxValues(0, maxScroll)
        
        -- Don't use FauxScrollFrame_Update as it overrides our scrollbar settings
    end

    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame:SetScript("OnVerticalScroll", function(self, offset)
        FauxScrollFrame_OnVerticalScroll(self, offset, 20, function()
            BlueprintManager.editionPanel.tagSection.tagList.Update()
        end)
    end)

    -- Enable mouse wheel scrolling
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame:EnableMouseWheel(true)
    
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame:SetScript("OnMouseWheel", function(self, direction)
        local scrollBar = self.ScrollBar
        local currentValue = scrollBar:GetValue()
        local minValue, maxValue = scrollBar:GetMinMaxValues()
        
        local newValue
        if direction > 0 then
            -- Scroll up
            newValue = math.max(minValue, currentValue - 1)
        else
            -- Scroll down  
            newValue = math.min(maxValue, currentValue + 1)
        end
        
        -- Force the scroll update even if value doesn't change
        if newValue ~= currentValue then
            scrollBar:SetValue(newValue)
        else
            -- Manually trigger the scroll update when at boundaries
            FauxScrollFrame_OnVerticalScroll(self, newValue * 20, 20, function()
                BlueprintManager.editionPanel.tagSection.tagList.Update()
            end)
        end
    end)

    BlueprintManager.editionPanel.tagSection.tagList.Update()

    -- Adjust the position of the vertical scroll bar (ORIGINAL POSITIONING)
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:ClearAllPoints()
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:SetPoint("TOPRIGHT", BlueprintManager.editionPanel.tagSection.tagList.scrollFrame, "TOPRIGHT", 18, -18)
    BlueprintManager.editionPanel.tagSection.tagList.scrollFrame.ScrollBar:SetPoint("BOTTOMRIGHT", BlueprintManager.editionPanel.tagSection.tagList.scrollFrame, "BOTTOMRIGHT", 18, 18)
end

function BlueprintManager.RefreshLeftPanelKeepOffset(fetchAgain)
    if BlueprintManager.currentTab ~= "personnal" then
        return
    end

    -- Throttle re-entrant calls to avoid rapid repeated recreation loops
    -- If a refresh is already in progress, ignore subsequent calls for a short window.
    if BlueprintManager._isRefreshingLeftPanel then
        -- Debug print kept minimal to avoid flooding; uncomment for deeper diagnostics
        -- print("RefreshLeftPanelKeepOffset: already running, skipping")
        return
    end
    BlueprintManager._isRefreshingLeftPanel = true
    -- safety reset in case something went wrong; unlock after 0.6s
    C_Timer.After(0.6, function() BlueprintManager._isRefreshingLeftPanel = false end)

    if not BlueprintManager.mainFrame or not BlueprintManager.mainFrame.leftPannel or not BlueprintManager.mainFrame.leftPannel.scrollFrame then
        BlueprintManager._isRefreshingLeftPanel = false
        return
    end

    -- Diagnostic helper: when enabled, print a rate-limited stacktrace to help identify
    -- where repeated calls originate. Enable by setting BlueprintManager._diagnoseRefresh = true
    -- (you can toggle it at runtime from the Lua console). Rate-limited to once per 5s.
    if BlueprintManager._diagnoseRefresh then
        if not BlueprintManager._didLogStack then
            BlueprintManager._didLogStack = true
            print("[BlueprintManager] RefreshLeftPanelKeepOffset diagnostic stacktrace:")
            if debugstack then
                print(debugstack(2, 10, 0))
            else
                print("(debugstack not available)")
            end
            C_Timer.After(5, function() BlueprintManager._didLogStack = false end)
        end
    end

    local scrollBar = BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar
    local currentOffset = scrollBar:GetValue()
    if fetchAgain then
        -- Rebuild happens asynchronously (possibly over several paginated round trips); the offset
        -- is restored once by parseBlueprintResponse itself, right after the final page rebuilds the list.
        BlueprintManager._pendingScrollRestore = { offset = currentOffset, filtering = isFilteringTags }
    end
    BlueprintManager.createLeftPanelForMainFrame(true, fetchAgain, false, isFilteringTags)
    if not fetchAgain then
        -- Rebuild from local data is synchronous, so restore immediately (no snap-to-top flash).
        if BlueprintManager.mainFrame and BlueprintManager.mainFrame.leftPannel and BlueprintManager.mainFrame.leftPannel.scrollFrame then
            BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetValue(currentOffset)
            if BlueprintManager.mainFrame.leftPannel.UpdateScrollFrame then
                BlueprintManager.mainFrame.leftPannel.UpdateScrollFrame(isFilteringTags)
            end
        end
    end
end

local function createTagAddingThing(lineTexture,BlueprintToLoad)
    -- Create a search-enabled tag selector
    local tagSelector = CreateFrame("Frame", nil, BlueprintManager.editionPanel)
    tagSelector:SetSize(150, 140)
    tagSelector:SetPoint("TOP", lineTexture, "BOTTOM", 55, -20)
    
    -- Title
    tagSelector.title = tagSelector:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    tagSelector.title:SetPoint("TOP", 0, 15)
    tagSelector.title:SetText("Add/Remove Tags")
    
    -- Search box
    tagSelector.searchBox = CreateFrame("EditBox", nil, tagSelector, "InputBoxTemplate")
    tagSelector.searchBox:SetSize(115, 20)
    tagSelector.searchBox:SetPoint("TOP", tagSelector.title, "BOTTOM", 0, -5)
    tagSelector.searchBox:SetAutoFocus(false)
    tagSelector.searchBox:SetFontObject("GameFontHighlight")
    tagSelector.searchBox:SetMaxLetters(50)
    tagSelector.searchBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    tagSelector.searchBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    
    -- Search placeholder text
    tagSelector.searchBox.placeholder = tagSelector.searchBox:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    tagSelector.searchBox.placeholder:SetPoint("LEFT", 8, 0)
    tagSelector.searchBox.placeholder:SetText("Search tags...")
    
    -- Container for the tag list (like the existing tag list)
    tagSelector.tagListContainer = CreateFrame("Frame", nil, tagSelector)
    tagSelector.tagListContainer:SetSize(140, 100)
    tagSelector.tagListContainer:SetPoint("TOP", tagSelector.searchBox, "BOTTOM", 0, -5)
    
    -- Scroll frame using the same style as existing tag list
    tagSelector.scrollFrame = CreateFrame("ScrollFrame", nil, tagSelector.tagListContainer, "FauxScrollFrameTemplate")
    tagSelector.scrollFrame:SetSize(140, 100)
    tagSelector.scrollFrame:SetPoint("TOPLEFT", 0, 0)
    tagSelector.scrollFrame.ScrollBar:Hide()
    
    -- Content frame (must be created before setting as scroll child)
    tagSelector.content = CreateFrame("Frame", nil, tagSelector.scrollFrame)
    tagSelector.content:SetSize(140, 100)
    tagSelector.scrollFrame:SetScrollChild(tagSelector.content)
    
    -- Custom scrollbar (same style as existing)
    tagSelector.scrollFrame.ScrollBar = CreateFrame("Slider", nil, tagSelector.scrollFrame, "UIPanelScrollBarTemplate")
    tagSelector.scrollFrame.ScrollBar:SetWidth(16)
    tagSelector.scrollFrame.ScrollBar:SetValueStep(1)
    tagSelector.scrollFrame.ScrollBar.scrollStep = 1
    tagSelector.scrollFrame.ScrollBar:SetValue(0)
    
    -- Filtered tags storage
    local filteredTagList = {}
    local selectorTagFrames = {}
    
    -- Function to filter tags based on search
    local function filterTags(searchText)
        filteredTagList = {}
        searchText = searchText:lower()
        
        -- Always show all available tags for selection
        for _, tag in ipairs(BlueprintManagerData.tags or {}) do
            if searchText == "" or tag.name:lower():find(searchText, 1, true) then
                table.insert(filteredTagList, tag)
            end
        end
        
        -- Update scrollbar with proper calculation
        local maxScroll = math.max(0, math.ceil(#filteredTagList/5) - 1)
        tagSelector.scrollFrame.ScrollBar:SetMinMaxValues(0, maxScroll)
        
        if #filteredTagList <= 5 then
            tagSelector.scrollFrame.ScrollBar:Hide()
        else
            tagSelector.scrollFrame.ScrollBar:Show()
        end
        
        updateTagDisplay()
    end
    
    -- Function to update tag display (matching existing tag list style)
    function updateTagDisplay()
        local scrollOffset = tagSelector.scrollFrame.ScrollBar:GetValue()
        
        -- Display 5 tags at a time (like existing lists)
        for i = 1, 5 do
            local index = math.floor(scrollOffset) * 5 + i
            
            -- Create frame if it doesn't exist (using same style as existing tag frames)
            if not selectorTagFrames[i] then
                local tagFrame = CreateFrame("Button", "SelectorTagFrame"..i, tagSelector.content)
                tagFrame:SetSize(130, 18)
                tagFrame:SetPoint("TOPLEFT", 5, -((i - 1) * 20 + 2))
                
                -- Background using same texture as existing tag list
                tagFrame.background = tagFrame:CreateTexture(nil, "BACKGROUND")
                tagFrame.background:SetTexture("Interface/AddOns/"..addonName.."/assets/BlueprintManagerFrame.blp")
                tagFrame.background:SetTexCoord(
                    77/512, (77+360)/512,   -- left, right (77 to 437)
                    26/128, (26+78)/128     -- top, bottom (26 to 104)
                )
                tagFrame.background:SetPoint("TOPLEFT", 0, 0)
                tagFrame.background:SetSize(130, 18)

                tagFrame.topLeftDecoration = tagFrame:CreateTexture(nil, "OVERLAY")
                tagFrame.topLeftDecoration:SetTexture("Interface/AddOns/"..addonName.."/assets/CornerTopLeft.blp");
                tagFrame.topLeftDecoration:SetPoint("TOPLEFT", tagFrame, "TOPLEFT", 1, 0)
                tagFrame.topLeftDecoration:SetSize(20, 20)

                tagFrame.bottomRightDecoration = tagFrame:CreateTexture(nil, "OVERLAY")
                tagFrame.bottomRightDecoration:SetTexture("Interface/AddOns/"..addonName.."/assets/CornerBottomRight.blp");
                tagFrame.bottomRightDecoration:SetPoint("BOTTOMRIGHT", tagFrame, "BOTTOMRIGHT", -1, 0)
                tagFrame.bottomRightDecoration:SetSize(20, 20)
                
                -- Text using same style as existing
                tagFrame.nameText = tagFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                tagFrame.nameText:SetPoint("LEFT", tagFrame.background, "LEFT", 8, 0)
                tagFrame.nameText:SetSize(100, 18)
                tagFrame.nameText:SetJustifyH("LEFT")
                
                -- Checkmark for selected tags
                tagFrame.checkmark = tagFrame:CreateTexture(nil, "OVERLAY")
                tagFrame.checkmark:SetSize(12, 12)
                tagFrame.checkmark:SetPoint("RIGHT", -5, 0)
                tagFrame.checkmark:SetAtlas("UI-HUD-MicroMenu-StreamDLRed-Up")
                
                -- Hover effects (same as existing)
                tagFrame:SetScript("OnEnter", function(self)
                    self.background:SetVertexColor(0.5, 0.5, 1, 1)
                end)
                
                tagFrame:SetScript("OnLeave", function(self)
                    -- Only reset color if not selected
                    local isSelected = false
                    if index <= #filteredTagList then
                        local tag = filteredTagList[index]
                        isSelected = tContains(BlueprintToLoad.tags, tag.name)
                    end
                    if isSelected then
                        self.background:SetVertexColor(0.7, 1, 0.7, 1)
                    else
                        self.background:SetVertexColor(1, 1, 1, 1)
                    end
                end)
                
                selectorTagFrames[i] = tagFrame
            end
            
            local tagFrame = selectorTagFrames[i]
            
            if index <= #filteredTagList then
                local tag = filteredTagList[index]
                local truncatedText = TruncateTextToWidth(tag.name, tagFrame.nameText,130)
                if string.sub(truncatedText, -3) == "..." then
                    BlueprintManager.RegisterTooltip(tagFrame, tag.name)
                else
                    tagFrame:HookScript("OnEnter", function() end)
                    tagFrame:HookScript("OnLeave", function() end)
                end

                if tag then
                    local color = CreateColorFromHexString("FF"..tag.color[1])
                    local r,g,b = color:GetRGB()
                    tagFrame.topLeftDecoration:SetVertexColor(r,g,b)
                    tagFrame.bottomRightDecoration:SetVertexColor(r,g,b)
                else
                    -- Use default colors when tag doesn't exist in database
                    tagFrame.topLeftDecoration:SetVertexColor(0.5, 0.5, 0.5) -- Gray
                    tagFrame.bottomRightDecoration:SetVertexColor(0.5, 0.5, 0.5) -- Gray
                end
                
                -- Show/hide checkmark based on selection
                local isSelected = tContains(BlueprintToLoad.tags, tag.name)
                tagFrame.checkmark:SetShown(isSelected)
                
                -- Update background color to indicate selection
                if isSelected then
                    tagFrame.background:SetVertexColor(0.7, 1, 0.7, 1) -- Light green tint
                else
                    tagFrame.background:SetVertexColor(1, 1, 1, 1)
                end

                -- Click handler
                tagFrame:SetScript("OnClick", function()
                    if tContains(BlueprintToLoad.tags, tag.name) then
                        -- Remove tag
                        for j, existingTag in ipairs(BlueprintToLoad.tags) do
                            if existingTag == tag.name then
                                table.remove(BlueprintToLoad.tags, j)
                                break
                            end
                        end
                    else
                        -- Add tag
                        table.insert(BlueprintToLoad.tags, tag.name)
                    end

                    BlueprintManager.RefreshLeftPanelKeepOffset()
                    BlueprintManager.editionPanel.tagSection.tagList.Update()
                    updateTagDisplay() -- Refresh checkmarks
                end)
                
                tagFrame:Show()
            else
                tagFrame:Hide()
            end
        end
        
        -- Update scrollbar range and visibility
        local maxScroll = math.max(0, math.ceil(#filteredTagList/5) - 1)
        tagSelector.scrollFrame.ScrollBar:SetMinMaxValues(0, maxScroll)
        
        -- Don't use FauxScrollFrame_Update as it can override our custom scrollbar settings
    end
    
    -- Search box events
    tagSelector.searchBox:SetScript("OnTextChanged", function(self)
        local text = self:GetText()
        
        -- Show/hide placeholder
        tagSelector.searchBox.placeholder:SetShown(text == "")
        
        -- Filter tags and reset scroll to top
        tagSelector.scrollFrame.ScrollBar:SetValue(0)
        filterTags(text)
    end)
    
    -- Scrollbar events (fixed to work properly)
    tagSelector.scrollFrame.ScrollBar:SetScript("OnValueChanged", function(self, value)
        FauxScrollFrame_OnVerticalScroll(self:GetParent(), value, 20, updateTagDisplay)
    end)
    
    tagSelector.scrollFrame:SetScript("OnVerticalScroll", function(self, offset)
        FauxScrollFrame_OnVerticalScroll(self, offset, 20, updateTagDisplay)
    end)
    
    -- Position scrollbar relative to the scroll frame
    tagSelector.scrollFrame.ScrollBar:ClearAllPoints()
    tagSelector.scrollFrame.ScrollBar:SetPoint("TOPRIGHT", tagSelector.scrollFrame, "TOPRIGHT", 12, -16)
    tagSelector.scrollFrame.ScrollBar:SetPoint("BOTTOMRIGHT", tagSelector.scrollFrame, "BOTTOMRIGHT", 12, 16)
    
    -- Initialize display
    filterTags("")
    
    -- Store reference for cleanup
    BlueprintManager.editionPanel.tagSection.tagSelector = tagSelector
end

function BlueprintManager.createRightPanelForMainFrame(BlueprintToLoad)
    if BlueprintManager.currentTab ~= "personnal" then
        return
    end

    if BlueprintToLoad then 
        if BlueprintToLoad == lastClickedObject then
            return
        end
    end
    
    if(BlueprintManager.editionPanel) then
        BlueprintManager.editionPanel:Hide()
        BlueprintManager.editionPanel = nil
    end

    local mainTabParent = (BlueprintManager.tabs and BlueprintManager.tabs.personnal) or BlueprintManager.mainFrame
    BlueprintManager.editionPanel= CreateFrame("Frame", nil, mainTabParent);
    BlueprintManager.editionPanel.blueprint = BlueprintToLoad
    BlueprintManager.editionPanel:SetSize(285,400)
    BlueprintManager.editionPanel:SetPoint("RIGHT", mainTabParent, "RIGHT", 0, -20)

    if(BlueprintManager.editionPanel.champDeNom ==nil) then 
        BlueprintManager.editionPanel.champDeNom = CreateFrame("EditBox", nil, BlueprintManager.editionPanel )
    end
    if(not BlueprintToLoad) then
        disableInteraction(BlueprintManager.editionPanel.champDeNom);
    else
        enableInteraction(BlueprintManager.editionPanel.champDeNom);
    end

    BlueprintManager.editionPanel.champDeNom:SetSize(210, 30);
    BlueprintManager.editionPanel.champDeNom:SetPoint("CENTER", 0, 170);
    BlueprintManager.editionPanel.champDeNom:SetAutoFocus(false);
    BlueprintManager.editionPanel.champDeNom:SetFont("Fonts\\FRIZQT__.TTF", 14, "OUTLINE");
    BlueprintManager.editionPanel.champDeNom:SetTextColor(1, 1, 1, 1); -- Blanc


    BlueprintManager.editionPanel.champDeNom:SetMaxLetters(50);

    local textureTopNom= BlueprintManager.editionPanel.champDeNom:CreateTexture(nil, "OVERLAY");
    textureTopNom:SetTexture("Interface/AddOns/"..addonName.."/assets/BPMLineName.blp");
    textureTopNom:SetPoint("BOTTOM",BlueprintManager.editionPanel.champDeNom,"TOP", 0, -7.5);
    textureTopNom:SetSize(250,12);
    textureTopNom:SetVertexColor(0.1, 0.1, 0.8);

    local textureBottomNom= BlueprintManager.editionPanel.champDeNom:CreateTexture(nil, "OVERLAY");
    textureBottomNom:SetTexture("Interface/AddOns/"..addonName.."/assets/BPMLineName.blp");
    textureBottomNom:SetPoint("TOP",BlueprintManager.editionPanel.champDeNom,"BOTTOM", 0, 7.5);
    textureBottomNom:SetSize(250,12);
    textureBottomNom:SetVertexColor(0.1, 0.1, 0.8);

    BlueprintManager.editionPanel.champDeNom:SetJustifyH("CENTER")
    BlueprintManager.editionPanel.champDeNom:SetMultiLine(false)

    BlueprintManager.editionPanel.champDeNom:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)
    BlueprintManager.editionPanel.champDeNom:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
    end)

    
    BlueprintManager.editionPanel.descriptionField = CreateFrame("EditBox", nil, BlueprintManager.editionPanel)
    BlueprintManager.editionPanel.descriptionField:SetSize(220, 100)
    BlueprintManager.editionPanel.descriptionField:SetPoint("TOP",BlueprintManager.editionPanel.champDeNom,"BOTTOM",0, -32.5)
    BlueprintManager.editionPanel.descriptionField:SetAutoFocus(false)
    BlueprintManager.editionPanel.descriptionField:SetFontObject("GameFontHighlight")
    BlueprintManager.editionPanel.descriptionField.texture= BlueprintManager.editionPanel.descriptionField:CreateTexture(nil, "BACKGROUND")

    BlueprintManager.editionPanel.descriptionField.interactionOverlay = CreateFrame("Frame", nil, BlueprintManager.editionPanel.descriptionField)
    BlueprintManager.editionPanel.descriptionField.interactionOverlay:SetPoint("TOPLEFT", BlueprintManager.editionPanel.descriptionField, "TOPLEFT", 0, -5)
    BlueprintManager.editionPanel.descriptionField.interactionOverlay:SetSize(BlueprintManager.editionPanel.descriptionField:GetWidth(), BlueprintManager.editionPanel.descriptionField:GetHeight())
    BlueprintManager.editionPanel.descriptionField.interactionOverlay:EnableMouse(true)

    BlueprintManager.editionPanel.descriptionField.interactionOverlay:SetScript("OnMouseDown", function(self, button)
        if button == "LeftButton" then
            BlueprintManager.editionPanel.descriptionField:SetFocus()
        end
    end)

    BlueprintManager.editionPanel.descriptionField:SetScript("OnEnterPressed", function(self)
        BlueprintManager.editionPanel.descriptionField:ClearFocus()
    end)

    BlueprintManager.editionPanel.descriptionField:SetScript("OnEscapePressed", function(self)
        BlueprintManager.editionPanel.descriptionField:ClearFocus()
    end)

    BlueprintManager.editionPanel.descriptionField.texture:SetAtlas("UI-Frame-Kyrian-PortraitWiderDisable")
    BlueprintManager.editionPanel.descriptionField.texture:SetPoint("TOPLEFT", -10, 10)
    BlueprintManager.editionPanel.descriptionField.texture:SetSize(240,120)
    BlueprintManager.editionPanel.descriptionField:SetMultiLine(true)
    BlueprintManager.editionPanel.descriptionField:SetJustifyH("LEFT")
    BlueprintManager.editionPanel.descriptionField:SetMaxLetters(0) -- unlimited text length
    BlueprintManager.editionPanel.descriptionField:EnableMouse(true) -- ensure mouse interaction
    BlueprintManager.editionPanel.descriptionField:SetCursorPosition(0) -- set initial cursor position

    BlueprintManager.editionPanel.descriptionField.title = BlueprintManager.editionPanel.descriptionField:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    BlueprintManager.editionPanel.descriptionField.title:SetPoint("BOTTOM",BlueprintManager.editionPanel.descriptionField,"TOP", 0, 15)
    BlueprintManager.editionPanel.descriptionField.title:SetText("Description")

    if(BlueprintToLoad and BlueprintToLoad.description~="") then
        BlueprintManager.editionPanel.descriptionField:SetText(BlueprintToLoad.description)
    end

    if(BlueprintToLoad) then
        -- Initialize the full name storage
        BlueprintManager.currentBlueprintFullNameUntruncated = BlueprintToLoad.blueprintName
        
        local truncatedName = TruncateTextToWidth(BlueprintToLoad.blueprintName, BlueprintManager.editionPanel.champDeNom, 200)
        BlueprintManager.editionPanel.champDeNom:SetText(truncatedName)

        BlueprintManager.editionPanel.champDeNom:SetScript("OnEditFocusGained", function(self)
            -- Show the full untruncated name for editing
            self:SetText(BlueprintManager.currentBlueprintFullNameUntruncated)
        end)

        BlueprintManager.editionPanel.champDeNom:SetScript("OnEditFocusLost", function(self)
            -- Store the full edited name
            local newName = self:GetText()
            BlueprintManager.currentBlueprintFullNameUntruncated = newName
            
            -- Show truncated version in the EditBox
            local truncatedName = TruncateTextToWidth(newName, self, 200)
            self:SetText(truncatedName)
        end)

        BlueprintManager.editionPanel.champDeNom:SetCursorPosition(0)
        createTechnicalButton(BlueprintToLoad)

        BlueprintManager.editionPanel.iconPickerButton = CreateFrame("Button", nil, BlueprintManager.editionPanel, "UIPanelButtonTemplate")
        BlueprintManager.editionPanel.iconPickerButton:SetSize(40, 40)
        BlueprintManager.editionPanel.iconPickerButton:SetPoint("CENTER", 0, -10)
        BlueprintManager.editionPanel.iconPickerButton.texture = BlueprintManager.editionPanel.iconPickerButton:CreateTexture(nil, "OVERLAY")
        if(BlueprintToLoad.icon=="") then
            BlueprintManager.editionPanel.iconPickerButton.texture:SetTexture("Interface\\Icons\\inv_mechagon_blueprints")
        else
            BlueprintManager.editionPanel.iconPickerButton.texture:SetTexture(BlueprintToLoad.icon)
        end
        BlueprintManager.editionPanel.iconPickerButton.texture:SetSize(38,38)
        BlueprintManager.editionPanel.iconPickerButton.texture:SetAllPoints()

        BlueprintManager.editionPanel.iconPickerButton:SetScript("OnMouseDown", function(self)
            self:SetSize(38, 38)
        end)
        BlueprintManager.editionPanel.iconPickerButton:SetScript("OnMouseUp", function(self)
            self:SetSize(40, 40)
        end)

        BlueprintManager.editionPanel.iconPickerButton:SetScript("OnClick", function()
            EpsilonLibIconPicker_Open(function(iconPath)
                BlueprintManager.editionPanel.iconPickerButton.texture:SetTexture(iconPath)
                
                BlueprintToLoad.icon = iconPath
            end, true, true)
        end)

        BlueprintManager.RegisterTooltip(BlueprintManager.editionPanel.iconPickerButton, "Open the icon picker")

        local lineTexture = BlueprintManager.editionPanel:CreateTexture(nil, "ARTWORK")
        lineTexture:SetColorTexture(0.25, 0.25, 0.25, 0.75) -- White color with 50% opacity
        lineTexture:SetSize(200, 2)
        lineTexture:SetPoint("TOP", BlueprintManager.editionPanel.iconPickerButton, "BOTTOM", 0, -12.5)

        createTagListForRightPanel(lineTexture,BlueprintToLoad)
        createTagAddingThing(lineTexture,BlueprintToLoad)
    else
        BlueprintManager.editionPanel.champDeNom:SetScript("OnTextChanged", nil)
    end
    
end

function BlueprintManager.createLeftPanelForMainFrame(regen,fetchAgain,Updating,filtering)
    if BlueprintManager.currentTab ~= "personnal" then
        if fetchAgain then
            BlueprintManager.FetchBlueprintData(Updating)
        end
        return
    end

    -- Debug: createLeftPanelForMainFrame called with params (suppressed to avoid log spam)
    -- print("Called createLeftPanelForMainFrame with regen:", regen, "fetchAgain:", fetchAgain, "filtering:", filtering)
    if regen then
        for i = 1, 5 do
            local blueprintFrame = _G["BlueprintFrame"..i]
            if blueprintFrame then
                blueprintFrame:Hide()
                _G["BlueprintFrame"..i] = nil
            end
        end
        if BlueprintManager.mainFrame.leftPannel then
            BlueprintManager.mainFrame.leftPannel:Hide()
            BlueprintManager.mainFrame.leftPannel = nil
        end
    end
    -- Style it
    local mainTabParent = (BlueprintManager.tabs and BlueprintManager.tabs.personnal) or BlueprintManager.mainFrame
    BlueprintManager.mainFrame.leftPannel = CreateFrame("Frame", nil, mainTabParent)
    BlueprintManager.mainFrame.leftPannel:SetSize(300, 370)
    BlueprintManager.mainFrame.leftPannel:SetPoint("LEFT",25)

    -- Divider bars between the list and the details/toolbar: EpsilonLib's Always metal bar
    -- (uiframemetalhorizontal2xc60, the thick bar at rows 168-200 of 512), rotated for the vertical one.
    -- Made once on the "personnal" tab (so they hide with it) and reused, so refreshing doesn't stack up copies.
    BlueprintManager.UpdateDividerBars(mainTabParent)
    BlueprintManager.mainFrame.leftPannel.rightBorder = mainTabParent.dividerV
    BlueprintManager.mainFrame.leftPannel.topBorder = mainTabParent.dividerH

    -- Make the working thingy
    --fetch the data
    if(fetchAgain) then
        BlueprintManager.FetchBlueprintData(Updating)
        return
    end
    if (regen and regen==true) then 
        -- Create a scroll frame using FauxScrollFrameTemplate
        BlueprintManager.mainFrame.leftPannel.scrollFrame = CreateFrame("ScrollFrame", "BlueprintScrollFrame", BlueprintManager.mainFrame.leftPannel, "FauxScrollFrameTemplate")
        BlueprintManager.mainFrame.leftPannel.scrollFrame:SetPoint("TOPLEFT", -10, -5)
        BlueprintManager.mainFrame.leftPannel.scrollFrame:SetPoint("BOTTOMRIGHT", -5, 5)
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:Hide()

        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar = CreateFrame("Slider", nil, BlueprintManager.mainFrame.leftPannel.scrollFrame, "UIPanelScrollBarTemplate")
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetPoint("TOPLEFT", BlueprintManager.mainFrame.leftPannel.scrollFrame, "TOPRIGHT", 50, -16)
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetPoint("BOTTOMLEFT", BlueprintManager.mainFrame.leftPannel.scrollFrame, "BOTTOMRIGHT", 34, 16)

        local numBlueprints = filtering and #BlueprintManager.filteredBlueprints or #BlueprintManagerData.blueprint
        local maxScroll = math.max(0, math.ceil(numBlueprints/5) - 1)
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetMinMaxValues(0, maxScroll)
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetValueStep(1)
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar.scrollStep = 1
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetValue(0)
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetWidth(16)

        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetScript("OnValueChanged", function(self, value)
            FauxScrollFrame_OnVerticalScroll(self:GetParent(), value, 80, function()
                BlueprintManager.mainFrame.leftPannel.UpdateScrollFrame(filtering)
            end)
        end)
        

        local content = CreateFrame("Frame", nil, BlueprintManager.mainFrame.leftPannel)
        content:SetSize(310, 350) -- Adjust size as needed
        content:SetPoint("TOPLEFT", -10, -15)
        content:Show()

        -- Update function for the scroll frame
        function BlueprintManager.mainFrame.leftPannel.UpdateScrollFrame(_filtering)
            local scrollOffset = BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:GetValue()
            local numBlueprints = #BlueprintManagerData.blueprint
            if(_filtering) then
                numBlueprints = #BlueprintManager.filteredBlueprints
            end
            for i = 1, 5 do
                local index = math.floor(scrollOffset)*5+i
                local blueprintFrame = _G["BlueprintFrame"..i]

                if not blueprintFrame then
                    blueprintFrame = CreateFrame("Frame", "BlueprintFrame"..i, content)
                    blueprintFrame:SetSize(295, 75)
                    blueprintFrame:SetPoint("TOPLEFT", 15, -((i - 1) * 80))

                    blueprintFrame.background = blueprintFrame:CreateTexture(nil, "BACKGROUND");
                    blueprintFrame.background:SetTexture("Interface/AddOns/"..addonName.."/assets/BlueprintManagerFrameBackground.blp");
                    blueprintFrame.background:SetTexCoord(
                        77/512, (77+360)/512,   -- left, right (77 to 437)
                        26/128, (26+78)/128     -- top, bottom (26 to 104)
                    );
                    
                    blueprintFrame.foreground = blueprintFrame:CreateTexture(nil, "OVERLAY");
                    blueprintFrame.foreground:SetTexture("Interface/AddOns/"..addonName.."/assets/BlueprintManagerFrameForeground.blp");
                    blueprintFrame.foreground:SetTexCoord(
                        77/512, (77+360)/512,   -- left, right (77 to 437)
                        26/128, (26+78)/128     -- top, bottom (26 to 104)
                    ); 
                    blueprintFrame.foreground:SetPoint("TOPLEFT", 0, 0);
                    blueprintFrame.foreground:SetSize(305, 75);
                    
                    blueprintFrame.background:SetPoint("TOPLEFT", 0, 0);
                    blueprintFrame.background:SetSize(305, 75);

                    blueprintFrame.icon = blueprintFrame:CreateTexture(nil, "ARTWORK")
                    blueprintFrame.icon:SetSize(62, 60)
                    blueprintFrame.icon:SetPoint("TOPLEFT", 7, -7)

                    blueprintFrame.iconRing = blueprintFrame:CreateTexture(nil, "OVERLAY")
                    blueprintFrame.iconRing:SetTexture("Interface/AddOns/"..addonName.."/assets/BPMRing.blp")
                    blueprintFrame.iconRing:SetSize(64, 64)
                    blueprintFrame.iconRing:SetPoint("CENTER",blueprintFrame.icon,"CENTER",0, 0)

                    local mask = blueprintFrame:CreateMaskTexture()
                    mask:SetTexture("Interface\\CHARACTERFRAME\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
                    mask:SetAllPoints(blueprintFrame.icon) -- Match the button's size and position

                    -- Apply the mask to the icon
                    blueprintFrame.icon:AddMaskTexture(mask)

                    blueprintFrame.nameText = blueprintFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalMed2")
                    blueprintFrame.nameText:SetPoint("TOPLEFT", 75, -5)
                    blueprintFrame.nameText:SetSize(220, 20) -- Adjusted to match our available width calculation
                    blueprintFrame.nameText:SetJustifyH("LEFT")
                    blueprintFrame.nameText:SetWordWrap(false)
                    blueprintFrame.nameText:SetNonSpaceWrap(true)

                    blueprintFrame.objectCountText = blueprintFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                    blueprintFrame.objectCountText:SetPoint("BOTTOMLEFT", 77, 21)
                    blueprintFrame.objectCountText:SetFont("Fonts\\FRIZQT__.TTF", 12)

                    blueprintFrame.creatorText = blueprintFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    blueprintFrame.creatorText:SetPoint("BOTTOMLEFT", 77.5, 11)
                    blueprintFrame.creatorText:SetFont("Fonts\\FRIZQT__.TTF", 10)

                    blueprintFrame.dateOfCreationText = blueprintFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                    blueprintFrame.dateOfCreationText:SetPoint("BOTTOMRIGHT", 2.5, 11)
                    blueprintFrame.dateOfCreationText:SetFont("Fonts\\FRIZQT__.TTF", 10)

                    blueprintFrame.tagSpace = blueprintFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    blueprintFrame.tagSpace:SetText("")
                    blueprintFrame.tagSpace:SetPoint("TOPLEFT", 77.5, -25)
                    blueprintFrame.tagSpace:SetFont("Fonts\\FRIZQT__.TTF", 10)
                end

                if index <= numBlueprints then
                    local blueprint={}
                    if(filtering) then
                        blueprint = BlueprintManager.filteredBlueprints[index]
                    else
                        blueprint = BlueprintManagerData.blueprint[index]
                    end
                    blueprintFrame.icon:SetTexture(blueprint.icon == "" and "Interface\\Icons\\inv_mechagon_blueprints" or blueprint.icon)
                    -- Truncate the blueprint name to fit available width (305px background - 75px offset - 10px margin = 220px)
                    blueprintFrame.nameText:SetText(blueprint.blueprintName)
                    --230
                    TruncateTextToWidth(blueprint.blueprintName,blueprintFrame.nameText, 230)
                    blueprintFrame.objectCountText:SetText("Objects: " .. blueprint.blueprintObjectCount)
                    blueprintFrame.creatorText:SetText("Creator: |cFFFFFFFF" .. blueprint.creator .. "|r")
                    blueprintFrame.dateOfCreationText:SetText(blueprint.dateOfCreation)

                    if(blueprint and  #blueprint.tags>0) then 
                        --get the first tag color 
                        local firstTag = getTagInfoByName(blueprint.tags[1]);
                        if firstTag then
                            local color = CreateColorFromHexString("FF"..firstTag.color[1])
                            local r,g,b = color:GetRGB()
                            blueprintFrame.foreground:SetVertexColor(r,g,b, 1)
                        else
                            blueprintFrame.foreground:SetVertexColor(0.1, 0.1, 0.8);
                        end
                    else
                        blueprintFrame.foreground:SetVertexColor(0.1, 0.1, 0.8);
                    end

                    -- Generate the tag list under the blueprint's name, limited to 3 because I said so
                    local limit = 1;
                    local tagString =""
                    for index,tag in ipairs (blueprint.tags) do 
                        if(limit>3) then
                            break;
                        else
                            local fetchedTag = getTagInfoByName(tag);
                            if fetchedTag then
                                local colorstart = "|cFF"..fetchedTag.color[1]
                                local colorend = "|r"
                                -- Crop tag name if it's too long (max 12 chars for last tag)

                                if(limit==3 or index == #blueprint.tags) then
                                    tagString = tagString..colorstart..tag..colorend
                                else
                                    tagString = tagString..colorstart..tag..colorend.." | "
                                end
                            end
                        end
                        limit = limit + 1;
                    end
                    if(#blueprint.tags<1) then
                        blueprintFrame.tagSpace:Hide()
                    else
                        blueprintFrame.tagSpace:Show()
                    end
                    TruncateTextToWidth(tagString, blueprintFrame.tagSpace, 227.5)
                    
                    -- Réinitialiser la couleur du background à blanc pour que la texture apparaisse correctement
                    blueprintFrame.background:SetVertexColor(1, 1, 1, 1)

                    blueprintFrame:SetScript("OnEnter", function()
                        blueprintFrame.background:SetVertexColor(0.5, 0.5, 1) -- Change to a highlight color
                    end)
    
                    blueprintFrame:SetScript("OnLeave", function()
                        if lastClickedObjectIndex ~= index then
                            blueprintFrame.background:SetVertexColor(1, 1, 1) -- Revert to original color
                        end
                    end)
    
                    blueprintFrame:SetScript("OnMouseDown", function()
                    if lastClickedObject and lastClickedObjectIndex then
                        lastClickedObject.background:SetVertexColor(1, 1, 1) -- Revert to original color
                    end

                    if string.sub(blueprint.description, -3) == "..." then
                        sendAddonCmd("gobject blueprint info " .. blueprint.blueprintId, function(success, replies)
                            if success then
                                for replyIndex, reply in ipairs(replies) do
                                    reply = SanitizeAddonMessage(reply)
                                    if replyIndex ~= 1 then 
                                        blueprint.description = reply
                                        if(_filtering) then 
                                            BlueprintManager.selectedBlueprint=BlueprintManager.filteredBlueprints[index]
                                            BlueprintManager.createRightPanelForMainFrame(BlueprintManager.filteredBlueprints[index])
                                        else
                                            BlueprintManager.selectedBlueprint=BlueprintManagerData.blueprint[index]
                                            BlueprintManager.createRightPanelForMainFrame(BlueprintManagerData.blueprint[index])
                                        end
                                        break
                                    end
                                end
                            end
                        end)
                    else
                        if(filtering) then
                            BlueprintManager.createRightPanelForMainFrame(BlueprintManager.filteredBlueprints[index])
                        else
                            BlueprintManager.createRightPanelForMainFrame(BlueprintManagerData.blueprint[index])
                        end
                    end
                    lastClickedObject = blueprintFrame
                    lastClickedObject.background = blueprintFrame.background
                    lastClickedObjectIndex = index



                    blueprintFrame.background:SetVertexColor(0.5, 0.5, 1) -- Change to a highlight color
                    
                    end)

                    blueprintFrame:Show()
                else
                    blueprintFrame:Hide()
                end
            end

            FauxScrollFrame_Update(BlueprintManager.mainFrame.leftPannel.scrollFrame, numBlueprints, 5, 78.5)
        end

        BlueprintManager.mainFrame.leftPannel.scrollFrame:SetScript("OnVerticalScroll", function(self, offset)
            FauxScrollFrame_OnVerticalScroll(self, offset, 78.5, function()
                BlueprintManager.mainFrame.leftPannel.UpdateScrollFrame(filtering)
            end)
        end)

        BlueprintManager.mainFrame.leftPannel.UpdateScrollFrame(filtering)

        -- Adjust the position of the vertical scroll bar
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:ClearAllPoints()
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetPoint("TOPRIGHT", BlueprintManager.mainFrame.leftPannel, "TOPRIGHT", 30, -30)
        BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetPoint("BOTTOMRIGHT", BlueprintManager.mainFrame.leftPannel, "BOTTOMRIGHT", 30, -19)
    end
end

local function checkIfDescriptionIsValid(description,dateOfCreation)
    if(description==dateOfCreation..")") then
        return ""
    elseif(string.find(description,"lookup")) then 
        return ""
    else
        return description
    end
end

local function areBlueprintsIdentical(savedBlueprint,_blueprintId, blueprintName, blueprintObjectCount, creator, dateOfCreation, description)
    return savedBlueprint.blueprintId == _blueprintId and
           savedBlueprint.blueprintName == blueprintName and
           savedBlueprint.blueprintObjectCount == blueprintObjectCount and
           savedBlueprint.creator == creator and
           savedBlueprint.dateOfCreation == dateOfCreation and
           savedBlueprint.description == description
end

local function createBlueprintObject(_blueprintId, blueprintName, blueprintObjectCount, creator, dateOfCreation, description,isUpdating)
    for index, blueprint in ipairs(BlueprintManagerData.blueprint) do
        if blueprint.blueprintId == _blueprintId then
            if(not areBlueprintsIdentical(blueprint,_blueprintId, blueprintName, blueprintObjectCount, creator, dateOfCreation, description)) then
                BlueprintManagerData.blueprint[index] = {
                    blueprintId = _blueprintId,
                    blueprintName = blueprintName,
                    blueprintObjectCount = tonumber(blueprintObjectCount),
                    creator = creator,
                    dateOfCreation = dateOfCreation,
                    description = checkIfDescriptionIsValid(description, dateOfCreation),
                    icon = blueprint.icon, -- You can set a default icon or fetch it from somewhere
                    tags = blueprint.tags -- Initialize with an empty table or fetch tags if available
                }
                return nil
            else
                return nil
            end
        end
    end
        return {
            blueprintId = _blueprintId,
            blueprintName = blueprintName,
            blueprintObjectCount = tonumber(blueprintObjectCount),
            creator = creator,
            dateOfCreation = dateOfCreation,
            description = checkIfDescriptionIsValid(description, dateOfCreation),
            icon = "", -- You can set a default icon or fetch it from somewhere
            tags = {} -- Initialize with an empty table or fetch tags if available
        }
end

local function parseBlueprintResponse(IsCommandSuccessful,replies,isUpdating,seenBlueprintIds,lookupToken)
    -- Another lookup took over (watchdog): these pages are incomplete, ignore them entirely
    -- so we never prune personal blueprints from a partial listing.
    if not IsLookupCurrent(lookupToken) then
        return
    end

    if IsCommandSuccessful then
        seenBlueprintIds = seenBlueprintIds or {}
        local needsContinuation = false
        for i,reply in ipairs(replies) do
            reply = SanitizeAddonMessage(reply)
            local isCallingAgainNeeded = string.find(reply, "Enter .lookup next") ~= nil
            local isFirstMessage = string.find(reply, "fetched") ~= nil
            local isAmbiguous = string.find(reply, "is ambiguous:") ~= nil

            if isAmbiguous then
                print("Something went wrong with the blueprint fetching");
                print("Please check your alias and ensure that you don't have something like :")
                print(" '.lo blueprint = XXXXXXXXX' => this would cause the error please remove it and try again.")
                BlueprintManager._pendingScrollRestore = nil
                ReleaseLookup(lookupToken)
                return
            end

            if isCallingAgainNeeded then
                needsContinuation = true
            end

            if(not isFirstMessage) then
                --283379 - [50] | #2 objects (Created by: Xraan on 2025-03-06).

                local blueprintId = string.match(reply, "(%d+) %-")
                local blueprintName = string.match(reply, "%[(.+)%]")
                local blueprintObjectCount = string.match(reply, "#(%d+) objects")
                local creator = string.match(reply, "Created by: (.+) on")
                local dateOfCreation = string.match(reply, "on (%d+-%d+-%d+)")
                local description=string.match(reply,"%) (.+)%.")
                if (not description) then
                    description = ""
                end

                if blueprintId then
                    seenBlueprintIds[blueprintId] = true
                end

                if(not BlueprintManagerData.blueprint[blueprintId] and not isCallingAgainNeeded and blueprintId) then
                    if (createBlueprintObject(blueprintId, blueprintName, blueprintObjectCount, creator, dateOfCreation, description,isUpdating)) then
                        table.insert(BlueprintManagerData.blueprint, createBlueprintObject(blueprintId, blueprintName, blueprintObjectCount, creator, dateOfCreation, description,isUpdating))
                    end
                end

            end
        end

        if needsContinuation then
            sendAddonCmd("lookup next ", function(success, nextReplies) parseBlueprintResponse(success, nextReplies, isUpdating, seenBlueprintIds, lookupToken) end, false)
        else
            -- Full listing received: drop local blueprints the server no longer knows about
            -- (e.g. deleted long ago through another means), so they can't be spawned anymore.
            for index = #BlueprintManagerData.blueprint, 1, -1 do
                local blueprint = BlueprintManagerData.blueprint[index]
                if not seenBlueprintIds[blueprint.blueprintId] then
                    table.remove(BlueprintManagerData.blueprint, index)
                end
            end

            -- Only rebuild once, on the final page, instead of once per paginated batch
            -- (rebuilding mid-fetch is what used to snap the scroll position back to the top).
            if BlueprintManager.currentTab == "personnal" then
                BlueprintManager.createLeftPanelForMainFrame(true)

                local pending = BlueprintManager._pendingScrollRestore
                if pending and BlueprintManager.mainFrame and BlueprintManager.mainFrame.leftPannel and BlueprintManager.mainFrame.leftPannel.scrollFrame then
                    BlueprintManager._pendingScrollRestore = nil
                    BlueprintManager.mainFrame.leftPannel.scrollFrame.ScrollBar:SetValue(pending.offset)
                    if BlueprintManager.mainFrame.leftPannel.UpdateScrollFrame then
                        BlueprintManager.mainFrame.leftPannel.UpdateScrollFrame(pending.filtering)
                    end
                end
            else
                -- Rebuilt when the personal tab is shown again (see SwitchTab).
                BlueprintManager._personalListDirty = true
            end

            ReleaseLookup(lookupToken)
            if BlueprintManager.OnPersonalLibraryUpdated then
                BlueprintManager.OnPersonalLibraryUpdated()
            end
        end
    else
        print("Failed to fetch blueprints")
        BlueprintManager._pendingScrollRestore = nil
        ReleaseLookup(lookupToken)
    end
end

function BlueprintManager.FetchBlueprintData(isUpdating)
    QueueLookup("personal", function(token)
        sendAddonCmd("lo blueprint ",function(IsCommandSuccessful,replies) parseBlueprintResponse(IsCommandSuccessful,replies,isUpdating,nil,token) end)
    end, function()
        BlueprintManager._pendingScrollRestore = nil
    end)
end

local function rotateTexture(texture, orientation)
    if orientation == "right" then
        texture:SetRotation(math.rad(-90))
    elseif orientation == "left" then
        texture:SetRotation(math.rad(90))
    elseif orientation == "down" then
        texture:SetRotation(math.rad(180))
    else
        texture:SetRotation(0) -- Default orientation (up)
    end
end

local function updateCreateTagButtonIcon(tagObject, button)
    local numberOrConditionMet=0
    if(tagObject.name and tagObject.name ~="") then
        numberOrConditionMet=numberOrConditionMet+1
    end
    if(tagObject.color) then
        numberOrConditionMet=numberOrConditionMet+1
    end

    if(numberOrConditionMet==2) then
        button.texture:SetAtlas("Vehicle-HammerGold")
    elseif (numberOrConditionMet==1) then
        button.texture:SetAtlas("Vehicle-HammerGold-3")
    else
        button.texture:SetAtlas("Vehicle-HammerGold-1")
    end
    button.texture:SetAllPoints()

end

local function doesTagExist(tagName)
    for _, tag in ipairs(BlueprintManagerData.tags) do
        if tag.name == tagName then
            return true
        end
    end
    return false
end

local function playHammerAnimation(_createcreateTagButton)
    local animationGroup = _createcreateTagButton.texture:CreateAnimationGroup()

    local scaleUp = animationGroup:CreateAnimation("Scale")
    scaleUp:SetScale(1.5, 1.5)
    scaleUp:SetDuration(0.25)
    scaleUp:SetOrder(1)

    local shine = animationGroup:CreateAnimation("Alpha")
    shine:SetFromAlpha(1)
    shine:SetToAlpha(0)
    shine:SetDuration(0.1)
    shine:SetOrder(2)
    shine:SetScript("OnPlay", function()
        _createcreateTagButton.texture:SetVertexColor(0, 1, 0) -- Green color
    end)
    shine:SetScript("OnFinished", function()
        _createcreateTagButton.texture:SetVertexColor(1, 1, 1) -- Reset to original color
    end)

    local shineBack = animationGroup:CreateAnimation("Alpha")
    shineBack:SetFromAlpha(0)
    shineBack:SetToAlpha(1)
    shineBack:SetDuration(0.1)
    shineBack:SetOrder(3)
    shineBack:SetScript("OnPlay", function()
        _createcreateTagButton.texture:SetVertexColor(0, 1, 0) -- Green color
    end)
    shineBack:SetScript("OnFinished", function()
        _createcreateTagButton.texture:SetVertexColor(1, 1, 1) -- Reset to original color
    end)

    local scaleDown = animationGroup:CreateAnimation("Scale")
    scaleDown:SetScale(0.67, 0.67) -- Scale down to original size
    scaleDown:SetDuration(0.25)
    scaleDown:SetOrder(4)

    animationGroup:Play()
end

local function playIncorrectDataAnimation(_createcreateTagButton,editbox,isNameAlreadyUsed,isNameIncorrect,isColorSelected,SelectColorButton)
    local flashTexture = _createcreateTagButton:CreateTexture(nil, "OVERLAY")
    flashTexture:SetAtlas("Capacitance-General-WorkOrderActive")
    flashTexture:SetSize(41, 41)
    flashTexture:SetPoint("CENTER", _createcreateTagButton, "CENTER")
    flashTexture:SetVertexColor(1, 0, 0) -- Set color to red

    local flashAnimation = flashTexture:CreateAnimationGroup()
    local fadeOut = flashAnimation:CreateAnimation("Alpha")
    fadeOut:SetFromAlpha(1)
    fadeOut:SetToAlpha(0)
    fadeOut:SetDuration(0.5)
    fadeOut:SetSmoothing("IN_OUT")
    fadeOut:SetScript("OnFinished", function()
        flashTexture:Hide()
    end)

    flashTexture:Show()
    flashAnimation:Play()
    if isNameIncorrect or isNameAlreadyUsed then
        local flashTexture2 = editbox:CreateTexture(nil, "OVERLAY")
        flashTexture2:SetAtlas("Capacitance-General-WorkOrderActive")
        flashTexture2:SetSize(220, 30)
        flashTexture2:SetPoint("CENTER", editbox, "CENTER")
        flashTexture2:SetVertexColor(1, 0, 0) -- Set color to red

        local flashAnimation2 = flashTexture2:CreateAnimationGroup()
        local fadeOut2 = flashAnimation2:CreateAnimation("Alpha")
        fadeOut2:SetFromAlpha(1)
        fadeOut2:SetToAlpha(0)
        fadeOut2:SetDuration(0.5)
        fadeOut2:SetSmoothing("IN_OUT")
        fadeOut2:SetScript("OnFinished", function()
            flashTexture2:Hide()
        end)

        flashTexture2:Show()
        flashAnimation2:Play()
    end

    if not isColorSelected then
        local flashTexture3 = SelectColorButton:CreateTexture(nil, "OVERLAY")
        flashTexture3:SetAtlas("Capacitance-General-WorkOrderActive")
        flashTexture3:SetSize(41, 41)
        flashTexture3:SetPoint("CENTER", SelectColorButton, "CENTER")
        flashTexture3:SetVertexColor(1, 0, 0) -- Set color to red

        local flashAnimation3 = flashTexture3:CreateAnimationGroup()
        local fadeOut3 = flashAnimation3:CreateAnimation("Alpha")
        fadeOut3:SetFromAlpha(1)
        fadeOut3:SetToAlpha(0)
        fadeOut3:SetDuration(0.5)
        fadeOut3:SetSmoothing("IN_OUT")
        fadeOut3:SetScript("OnFinished", function()
            flashTexture3:Hide()
        end)

        flashTexture3:Show()
        flashAnimation3:Play()
    end
end

local function removeTagFromBlueprints(tagName)
    for _, blueprint in ipairs(BlueprintManagerData.blueprint) do
        for i, tag in ipairs(blueprint.tags) do
            if tag == tagName then
                table.remove(blueprint.tags, i)
                break
            end
        end
    end
end

local function createTagList(lineTexture)
    for i = 1, 5 do
        local blueprintFrame = _G["TagFrame"..i] 
        if blueprintFrame then
            blueprintFrame:Hide()
            _G["TagFrame"..i]  = nil
        end
    end
    BlueprintManager.tagManager.tagListFrame = CreateFrame("Frame",nil,BlueprintManager.tagManager)
    BlueprintManager.tagManager.tagListFrame:SetSize(195, 140)
    BlueprintManager.tagManager.tagListFrame:SetPoint("TOP",lineTexture,"BOTTOM",-65,-5)
    BlueprintManager.tagManager.tagListFrame.texture = BlueprintManager.tagManager.tagListFrame:CreateTexture(nil, "BACKGROUND")
    BlueprintManager.tagManager.tagListFrame.texture:SetAtlas("UI-Frame-Kyrian-PortraitWiderDisable")
    BlueprintManager.tagManager.tagListFrame.texture:SetAllPoints()

    --create a scroll frame 

    BlueprintManager.tagManager.tagListFrame.scrollFrame = CreateFrame("ScrollFrame", "TagScrollFrame", BlueprintManager.tagManager.tagListFrame, "FauxScrollFrameTemplate")
    BlueprintManager.tagManager.tagListFrame.scrollFrame:SetSize(155, 120) -- Adjust size as needed
    BlueprintManager.tagManager.tagListFrame.scrollFrame:SetPoint("TOP", 0, -7.5)
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:Hide()
    
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar = CreateFrame("Slider", nil, BlueprintManager.tagManager.tagListFrame.scrollFrame, "UIPanelScrollBarTemplate")
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetPoint("TOPRIGHT", BlueprintManager.tagManager.tagListFrame.scrollFrame, "TOPRIGHT", 0, -16)
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetPoint("BOTTOMLEFT", BlueprintManager.tagManager.tagListFrame.scrollFrame, "BOTTOMRIGHT", 0, 16)
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetMinMaxValues(0, math.max(0, math.ceil(#BlueprintManagerData.tags/4) - 1))
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetValueStep(1)
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar.scrollStep = 1
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetValue(0)
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetWidth(16)
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:Show()

    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetScript("OnValueChanged", function(self, value)
        self:GetParent():SetVerticalScroll(value)
    end)
    
    local content = CreateFrame("Frame", nil, BlueprintManager.tagManager.tagListFrame)
    content:SetSize(155, 120) -- Adjust size as needed
    content:SetPoint("TOP", 0, -12)
    content:Show()

    -- Update function for the scroll frame
    
    function BlueprintManager.tagManager.tagListFrame.UpdateScrollFrame()
        local dataSource = isFilteringTags and filteredTags or BlueprintManagerData.tags
        local numTags = #dataSource
        BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetMinMaxValues(0, math.max(0, math.ceil(numTags/4) - 1))
        local scrollOffset = BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:GetValue()
        local numToDisplay = math.min(numTags, 4) -- Display 4 tags at a time
        
        for i = 1, 4 do
            local index = math.floor(scrollOffset)*4+i

            local tagFrame = _G["TagFrame"..i] 
            if not tagFrame then
                tagFrame = CreateFrame("Frame", "TagFrame"..i, content)
                tagFrame:SetSize(175, 27.5)
                tagFrame:SetPoint("TOPLEFT", -10, -((i - 1) * 30))

                tagFrame.background = tagFrame:CreateTexture(nil, "BACKGROUND")
                --use the same background as the blueprint list element
                tagFrame.background:SetTexture("Interface/AddOns/"..addonName.."/assets/BlueprintManagerFrame.blp");
                    tagFrame.background:SetTexCoord(
                        77/512, (77+360)/512,   -- left, right (77 to 437)
                        26/128, (26+78)/128     -- top, bottom (26 to 104)
                    );

                tagFrame:SetScript("OnEnter", function()
                    tagFrame.background:SetVertexColor(0.5, 0.5, 1) -- Change to a highlight color
                end)

                tagFrame:SetScript("OnLeave", function()
                    tagFrame.background:SetVertexColor(1, 1, 1) -- Revert to original color
                end)
    
                tagFrame.background:SetPoint("TOPLEFT", 0, 0)
                tagFrame.background:SetSize(tagFrame:GetWidth(), tagFrame:GetHeight())

                tagFrame.nameText = tagFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
                tagFrame.nameText:SetPoint("TOPLEFT", 15, -5)

                tagFrame.colorTexture = tagFrame:CreateTexture(nil, "ARTWORK")
                tagFrame.colorTexture:SetSize(16, 16)
                tagFrame.colorTexture:SetPoint("TOPRIGHT", -30, -5)

                -- we need a delete button
                tagFrame.deleteButton = CreateFrame("Button", nil, tagFrame)
                tagFrame.deleteButton:SetSize(25, 25)
                tagFrame.deleteButton:SetPoint("TOPRIGHT", 0, -2.5)

                tagFrame.deleteButton.texture = tagFrame.deleteButton:CreateTexture(nil, "ARTWORK")

                tagFrame.deleteButton.texture:SetTexture("Interface\\AddOns\\" .. addonName .. "\\assets\\buttons\\BPMXButton.blp")
                tagFrame.deleteButton.texture:SetSize(25, 25)
                tagFrame.deleteButton.texture:SetAllPoints()

                tagFrame.deleteButton:SetScript("OnEnter", function()
                    tagFrame.deleteButton.texture:SetVertexColor(0.8, 0.8, 1,1) -- Change to a highlight color
                end)

                tagFrame.deleteButton:SetScript("OnLeave", function(self)
                    tagFrame.deleteButton.texture:SetVertexColor(1, 1, 1, 1) -- Reset to normal
                end)

                tagFrame.deleteButton:SetScript("OnMouseDown", function(self)
                    self:SetSize(23, 23)
                end)

                tagFrame.deleteButton:SetScript("OnMouseUp", function(self)
                    self:SetSize(25, 25)
                end)

            end

            if index <= numTags then
                local tag = dataSource[index]
                TruncateTextToWidth(tag.name, tagFrame.nameText,100)
                if string.sub(tagFrame.nameText:GetText(), -3) == "..." then
                    BlueprintManager.RegisterTooltip(tagFrame, tag.name)
                else
                    tagFrame:HookScript("OnEnter", function() end)
                    tagFrame:HookScript("OnLeave", function() end)
                end

                tagFrame.colorTexture:SetColorTexture(tag.color[2], tag.color[3], tag.color[4])
                tagFrame.colorTexture.border = tagFrame:CreateTexture(nil, "OVERLAY")
                tagFrame.colorTexture.border:SetAtlas("UI-Frame-IconBorder")
                tagFrame.colorTexture.border:SetSize(20, 20)
                tagFrame.colorTexture.border:SetPoint("CENTER", tagFrame.colorTexture, "CENTER")
                tagFrame:Show()

                tagFrame.deleteButton:SetScript("OnClick", function()
                    removeTagFromBlueprints(dataSource[index].name)
                    table.remove(BlueprintManagerData.tags, index)
                    BlueprintManager.createLeftPanelForMainFrame(true)
                    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetValue(0)
                    BlueprintManager.tagManager.tagListFrame.UpdateScrollFrame()
                end)

                tagFrame:SetScript("OnMouseDown", function()
                    BlueprintManager.tagManager.selectedTag = tag
                    -- we need to show 
                    BlueprintManager.tagManager.editBoxForSelectedTag:Show()
                    BlueprintManager.tagManager.editBoxForSelectedTag:SetText(tag.name)
                    BlueprintManager.tagManager.title:Show()
                    BlueprintManager.tagManager.renameTagButton:Show()
                end)
            else
                tagFrame:Hide()
            end
        end

        FauxScrollFrame_Update(BlueprintManager.tagManager.tagListFrame.scrollFrame, numTags, 4, 30)
    end

    BlueprintManager.tagManager.tagListFrame.scrollFrame:SetScript("OnVerticalScroll", function(self, offset)
        FauxScrollFrame_OnVerticalScroll(self, offset, 30, BlueprintManager.tagManager.tagListFrame.UpdateScrollFrame)
    end)

    BlueprintManager.tagManager.tagListFrame.UpdateScrollFrame()

    -- Adjust the position of the vertical scroll bar
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:ClearAllPoints()
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetPoint("TOPRIGHT", BlueprintManager.tagManager.tagListFrame, "TOPRIGHT", 15, -17)
    BlueprintManager.tagManager.tagListFrame.scrollFrame.ScrollBar:SetPoint("BOTTOMRIGHT", BlueprintManager.tagManager.tagListFrame, "BOTTOMRIGHT", 15, 17)
end

local function OpenTagManagerUI()
    if BlueprintManager.tagManager then
        if BlueprintManager.tagManager:IsShown() then
            BlueprintManager.tagManager:Hide()
            BlueprintManager.tagManager = nil
            return
        else
            BlueprintManager.tagManager:Show()
            return
        end
    end

    BlueprintManager.tagManager = CreateFrame("Frame", nil, BlueprintManager.mainFrame ,"PortraitFrameTemplate")
    -- Epsilon Always framing (stays docked to the main window, so no drag bar)
    BlueprintManager.ApplyAlwaysFrame(BlueprintManager.tagManager, "Tag Manager")

    BlueprintManager.tagManager.bgTexture = BlueprintManager.tagManager:CreateTexture(nil, "BACKGROUND")
    BlueprintManager.tagManager.bgTexture:SetTexture("Interface/AddOns/" .. addonName .. "/assets/ninesplice/ManagerBG.blp")
    BlueprintManager.tagManager.bgTexture:SetPoint("CENTER", BlueprintManager.tagManager, "CENTER",0,0)
    BlueprintManager.tagManager.bgTexture:SetSize(325, 300)

    EpsilonLib.Utils.NineSlice.SetBackgroundAsViewport(BlueprintManager.tagManager, BlueprintManager.tagManager.bgTexture)


    BlueprintManager.tagManager:SetSize(325, 300)
    BlueprintManager.tagManager:SetPoint("BOTTOMLEFT", BlueprintManager.mainFrame, "BOTTOMRIGHT", 5, 0)

    local title = BlueprintManager.tagManager:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 5, -30)
    title:SetText("Create a tag")

    local tagObject={}

    

    local editBox = CreateFrame("EditBox", nil, BlueprintManager.tagManager, "InputBoxTemplate")
    editBox:SetSize(180, 30)
    editBox:SetPoint("TOP", title, "BOTTOM", 0, -10)
    editBox:SetAutoFocus(false)
    editBox:SetFontObject("GameFontHighlight")
    editBox:SetMaxLetters(50)
    editBox:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)
    editBox:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
    end)

    BlueprintManager.RegisterTooltip(editBox, "Enter the name of the tag")

    local createTagButton = CreateFrame("Button", nil, BlueprintManager.tagManager, "UIPanelButtonTemplate")
    createTagButton:SetSize(40, 40)
    createTagButton:SetPoint("TOPRIGHT", editBox, "BOTTOMRIGHT", -10, -2.5)
    createTagButton.texture = createTagButton:CreateTexture(nil, "ARTWORK")
    createTagButton.texture:SetAtlas("Vehicle-HammerGold-1")
    createTagButton.texture:SetSize(30,30)
    createTagButton.texture:SetPoint("CENTER")
    createTagButton:SetScript("OnMouseDown", function(self)
        self:SetSize(38, 38)
    end)
    createTagButton:SetScript("OnMouseUp", function(self)
        self:SetSize(40, 40)
    end)

    BlueprintManager.RegisterTooltip(createTagButton, "Create the tag")

    local SelectColorButton = CreateFrame("Button", nil, BlueprintManager.tagManager, "UIPanelButtonTemplate")
    SelectColorButton:SetSize(40, 40)
    SelectColorButton:SetPoint("TOPLEFT",editBox,"BOTTOMLEFT", 10, -2.5)
    SelectColorButton.texture = SelectColorButton:CreateTexture(nil, "ARTWORK")
    SelectColorButton.texture:SetAtlas("colorblind-colorwheel")
    SelectColorButton.texture:SetSize(30,30)
    SelectColorButton.texture:SetPoint("CENTER")


    local colorIndicator = CreateFrame("Frame", nil, SelectColorButton)
    colorIndicator:SetSize(60, 50)
    colorIndicator:SetPoint("LEFT", SelectColorButton, "RIGHT", 5, 0)
    colorIndicator.texture = colorIndicator:CreateTexture(nil, "ARTWORK")
    colorIndicator.texture:SetPoint("CENTER",colorIndicator,"CENTER",-5,-2.5)
    colorIndicator.texture:SetSize(60,30)
    colorIndicator.texture:SetTexture("Interface\\AddOns\\" .. addonName .. "\\assets\\InterfaceSwatch.blp")

    BlueprintManager.RegisterTooltip(SelectColorButton, "Select the tag color")

    SelectColorButton:SetScript("OnMouseDown", function(self)
        self:SetSize(38, 38)
    end)
    SelectColorButton:SetScript("OnMouseUp", function(self)
        self:SetSize(40, 40)
    end)

    SelectColorButton:SetScript("OnClick", function()
        EpsilonLibColourPicker_Open(function(r, g, b, a)
            tagObject.color = {r, g, b, a}
            updateCreateTagButtonIcon(tagObject, createTagButton)
            local color = CreateColorFromHexString("FF"..r);
            local rr,gg,bb = color:GetRGB()
            colorIndicator.texture:SetVertexColor(rr, gg, bb, 1);
        end, true, true)
        -- EpsilonLibColourPicker is a frame name get the frame
        local EpsilonLibColourPicker = _G["EpsilonLibColourPicker"]
        EpsilonLibColourPicker:ClearAllPoints()
        EpsilonLibColourPicker:SetPoint("BOTTOMLEFT", BlueprintManager.tagManager, "TOPLEFT", 0, 5)

        BlueprintManager.tagManager:HookScript("OnHide", function()
            EpsilonLibColourPicker:ClearAllPoints()
            EpsilonLibColourPicker:SetPoint("CENTER", UIParent, "CENTER")
        end)
    end)

    createTagButton:SetScript("OnClick", function()
        if tagObject.name and tagObject.name~="" and tagObject.color and not doesTagExist(tagObject.name) then
            tagObject.name = string.gsub(tagObject.name, " ", "_")
            table.insert(BlueprintManagerData.tags, tagObject)
            BlueprintManager.RefreshLeftPanelKeepOffset()

            playHammerAnimation(createTagButton)
            tagObject={}
            if(BlueprintManager.selectedBlueprint and BlueprintManager.editionPanel.tagSection.tagListFrame.dropDown) then
                BlueprintManager.editionPanel.tagSection.tagListFrame.dropDown:Hide()
                BlueprintManager.editionPanel.tagSection.tagListFrame.dropDown=nil
                BlueprintManager.editionPanel.tagSection.createTagDropdown(BlueprintManager.selectedBlueprint)
            end
            editBox:SetText("")
            colorIndicator.texture:SetVertexColor(1, 1, 1, 1)
            BlueprintManager.tagManager.tagListFrame.UpdateScrollFrame()
        else
            playIncorrectDataAnimation(createTagButton, editBox,doesTagExist(tagObject.name), not tagObject.name or tagObject.name=="",tagObject.color=={} ,SelectColorButton)
        end
    end)

    editBox:SetScript("OnTextChanged", function(self)
        tagObject.name = self:GetText()
        updateCreateTagButtonIcon(tagObject, createTagButton)
    end)

    -- Separator: an invisible 2px anchor line (the tag list and filter box are positioned from it) with
    -- EpsilonLib's page break art centred on it (EpsilonLib\Resources\ViewerPageBreak: a gold line with a soft
    -- shadow either side, visible x 7..504 of 512, drawn at half its 32px height).
    local lineTexture =BlueprintManager.tagManager:CreateTexture(nil, "ARTWORK")
    lineTexture:SetSize(200, 2)
    lineTexture:SetPoint("TOP", editBox, "BOTTOM", 0, -50)

    local pageBreak = BlueprintManager.tagManager:CreateTexture(nil, "ARTWORK")
    pageBreak:SetTexture("Interface/AddOns/EpsilonLib/Resources/ViewerPageBreak")
    pageBreak:SetTexCoord(7 / 512, 504 / 512, 0, 1)
    pageBreak:SetSize(290, 16)
    pageBreak:SetPoint("CENTER", lineTexture, "CENTER", 0, 0)
    BlueprintManager.tagManager.pageBreak = pageBreak

    createTagList(lineTexture)

    -- on the right side of the taglist I want an editbox that will filter those tags in case there is a lot
    local filterEditBox = CreateFrame("EditBox", nil, BlueprintManager.tagManager, "InputBoxTemplate")
    filterEditBox:SetSize(85, 30)
    filterEditBox:SetPoint("TOP", lineTexture, "BOTTOM", 100, -20)
    filterEditBox:SetAutoFocus(false)
    filterEditBox:SetFontObject("GameFontHighlight")
    filterEditBox:SetMaxLetters(50)
    filterEditBox:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)
    filterEditBox:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
    end)

    --insert "filter tags" on top
    local filterText = BlueprintManager.tagManager:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    filterText:SetPoint("BOTTOM", filterEditBox, "TOP", -2.5, -2.5)
    filterText:SetText("Filter tags")


    filterEditBox:SetScript("OnTextChanged", function(self)
        local filterText = self:GetText()
        if filterText == "" then
            isFilteringTags = false
            BlueprintManager.tagManager.tagListFrame.UpdateScrollFrame()
            return
        end

        local _filteredTags = {}
        for index, tag in ipairs(BlueprintManagerData.tags) do
            if(string.find(string.trim(tag.name),string.trim(filterText))) then
                table.insert(_filteredTags, tag)
            end
        end

        isFilteringTags = true
        filteredTags = _filteredTags
        BlueprintManager.tagManager.tagListFrame.UpdateScrollFrame()
    end)

    -- I need another editbox, similar but only visible when a tag is selected
    BlueprintManager.tagManager.editBoxForSelectedTag = CreateFrame("EditBox", nil, BlueprintManager.tagManager, "InputBoxTemplate")
    BlueprintManager.tagManager.editBoxForSelectedTag:SetSize(80, 30)
    BlueprintManager.tagManager.editBoxForSelectedTag:SetPoint("TOP", filterEditBox, "BOTTOM", 0, -15)
    BlueprintManager.tagManager.editBoxForSelectedTag:SetAutoFocus(false)
    BlueprintManager.tagManager.editBoxForSelectedTag:SetFontObject("GameFontHighlight")
    BlueprintManager.tagManager.editBoxForSelectedTag:SetMaxLetters(50)
    BlueprintManager.tagManager.editBoxForSelectedTag:Hide()
    BlueprintManager.tagManager.editBoxForSelectedTag:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)
    BlueprintManager.tagManager.editBoxForSelectedTag:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
    end)

    BlueprintManager.tagManager.title = BlueprintManager.tagManager.editBoxForSelectedTag:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    BlueprintManager.tagManager.title:SetPoint("BOTTOM", BlueprintManager.tagManager.editBoxForSelectedTag, "TOP", 0, 5)
    BlueprintManager.tagManager.title:SetText("Rename Tag")
    BlueprintManager.tagManager.title:Hide()

     BlueprintManager.tagManager.renameTagButton = CreateFrame("Button", nil, BlueprintManager.tagManager.editBoxForSelectedTag, "UIPanelButtonTemplate")
     BlueprintManager.tagManager.renameTagButton:SetSize(30, 30)
     BlueprintManager.tagManager.renameTagButton:SetPoint("TOP", BlueprintManager.tagManager.editBoxForSelectedTag, "BOTTOM", 0, -10)
     BlueprintManager.tagManager.renameTagButton.texture =  BlueprintManager.tagManager.renameTagButton:CreateTexture(nil, "ARTWORK")
     BlueprintManager.tagManager.renameTagButton.texture:SetTexture("Interface\\AddOns\\" .. addonName .. "\\assets\\buttons\\BPMRenameButton.blp")
     BlueprintManager.tagManager.renameTagButton.texture:SetSize(BlueprintManager.tagManager.renameTagButton:GetWidth(), BlueprintManager.tagManager.renameTagButton:GetHeight())
     BlueprintManager.tagManager.renameTagButton.texture:SetPoint("CENTER")
     BlueprintManager.tagManager.renameTagButton:SetScript("OnMouseDown", function(self)
        self:SetSize(BlueprintManager.tagManager.renameTagButton:GetWidth()-2, BlueprintManager.tagManager.renameTagButton:GetHeight()-2)
    end)
     BlueprintManager.tagManager.renameTagButton:SetScript("OnMouseUp", function(self)
        self:SetSize(BlueprintManager.tagManager.renameTagButton:GetWidth(), BlueprintManager.tagManager.renameTagButton:GetHeight())
    end)
    BlueprintManager.RegisterTooltip(BlueprintManager.tagManager.renameTagButton, "Rename the selected tag")

     BlueprintManager.tagManager.renameTagButton:SetScript("OnClick", function()
        local newTagName = BlueprintManager.tagManager.editBoxForSelectedTag:GetText()
        if newTagName and newTagName ~= "" and not doesTagExist(string.gsub(newTagName, " ", "_")) then
            newTagName = string.gsub(newTagName, " ", "_")
            for _, blueprint in ipairs(BlueprintManagerData.blueprint) do
                for i, tag in ipairs(blueprint.tags) do
                    if tag == BlueprintManager.tagManager.selectedTag.name then
                        blueprint.tags[i] = newTagName
                    end
                end
            end
            BlueprintManager.tagManager.selectedTag.name = newTagName
            BlueprintManager.createLeftPanelForMainFrame(true)
            BlueprintManager.tagManager.tagListFrame.UpdateScrollFrame()
            if BlueprintManager.editionPanel and BlueprintManager.editionPanel.tagSection and BlueprintManager.editionPanel.tagSection.dropDown then
                BlueprintManager.editionPanel.tagSection.dropDown:Hide()
                BlueprintManager.editionPanel.tagSection.dropDown = nil
                BlueprintManager.editionPanel.tagSection.createTagDropdown(BlueprintManager.selectedBlueprint)
            end
            BlueprintManager.tagManager.editBoxForSelectedTag:Hide()
            BlueprintManager.tagManager.title:Hide()
            BlueprintManager.tagManager.renameTagButton:Hide()
        else
            playIncorrectDataAnimation(BlueprintManager.tagManager.renameTagButton, BlueprintManager.tagManager.editBoxForSelectedTag, doesTagExist(newTagName), not newTagName or newTagName == "")
        end
    end)

    -- Hide the rename button and edit box initially
    BlueprintManager.tagManager.renameTagButton:Hide()
    BlueprintManager.tagManager.editBoxForSelectedTag:Hide()
    
end

function BlueprintManager.createPanelForFiltering(mode)
    mode = mode or BlueprintManager.currentTab
    if mode ~= "personnal" and mode ~= "shared" then
        return
    end

    if BlueprintManager.currentTab ~= mode then
        return
    end

    if BlueprintManager.filterPanel then
        if BlueprintManager.filterPanel:IsShown() and BlueprintManager.filterPanelMode == mode then
            BlueprintManager.filterPanel:Hide()
            BlueprintManager.filterPanel = nil
            BlueprintManager.filterPanelMode = nil
            return
        else
            BlueprintManager.filterPanel:Hide()
            BlueprintManager.filterPanel = nil
            BlueprintManager.filterPanelMode = nil
        end
    end

    BlueprintManager.filterPanelMode = mode

    BlueprintManager.filterPanel = CreateFrame("Frame", nil, BlueprintManager.mainFrame,"PortraitFrameTemplate")
    -- Epsilon Always framing (stays docked to the main window, so no drag bar)
    BlueprintManager.ApplyAlwaysFrame(BlueprintManager.filterPanel, mode == "shared" and "Shared Search" or "Filtering panel", { legacyTitleX = 30 })
    
    BlueprintManager.filterPanel:SetSize(180, 150)
    BlueprintManager.filterPanel:SetPoint("TOPRIGHT", BlueprintManager.mainFrame, "TOPLEFT", 0, -40)

    BlueprintManager.filterPanel.bgTexture = BlueprintManager.filterPanel:CreateTexture(nil, "BACKGROUND")
    BlueprintManager.filterPanel.bgTexture:SetTexture("Interface/AddOns/" .. addonName .. "/assets/ninesplice/ManagerBG.blp")
    BlueprintManager.filterPanel.bgTexture:SetPoint("CENTER", BlueprintManager.filterPanel, "CENTER",0,0)
    BlueprintManager.filterPanel.bgTexture:SetSize(180, 150)

    EpsilonLib.Utils.NineSlice.SetBackgroundAsViewport(BlueprintManager.filterPanel, BlueprintManager.filterPanel.bgTexture)


    if mode == "shared" then
        local searchBox = CreateFrame("EditBox", nil, BlueprintManager.filterPanel, "InputBoxTemplate")
        searchBox:SetSize(120, 24)
        searchBox:SetPoint("TOP", BlueprintManager.filterPanel, "TOP", 0, -55)
        searchBox:SetAutoFocus(false)
        searchBox:SetFontObject("GameFontHighlight")
        searchBox:SetText(BlueprintManager.sharedFilterText or "")

        local searchLabel = BlueprintManager.filterPanel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        searchLabel:SetPoint("BOTTOM", searchBox, "TOP", 0, 2)
        searchLabel:SetText("Filter Name/Creator")

        searchBox:SetScript("OnTextChanged", function(self)
            BlueprintManager.ApplySharedFilter(self:GetText())
        end)

        searchBox:SetScript("OnEscapePressed", function(self)
            self:ClearFocus()
        end)

        return
    end

    -- Zone de recherche textuelle
    local searchBox = CreateFrame("EditBox", nil, BlueprintManager.filterPanel, "InputBoxTemplate")
    searchBox:SetSize(120, 24)
    searchBox:SetPoint("TOP",BlueprintManager.filterPanel,"TOP",0, -40)
    searchBox:SetAutoFocus(false)
    searchBox:SetFontObject("GameFontHighlight")
    
    searchBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

    local searchLabel = BlueprintManager.filterPanel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    searchLabel:SetPoint("BOTTOM", searchBox, "TOP", 0, 2)
    searchLabel:SetText("Filter by Name")

    -- Dropdown de sélection de tags
    local tagDropDown = CreateFrame("Frame", "BlueprintFilterTagDropdown", BlueprintManager.filterPanel, "UIDropDownMenuTemplate")
    tagDropDown:SetPoint("TOP", searchBox, "TOP", 0, -50)
    UIDropDownMenu_SetWidth(tagDropDown, 120)
    UIDropDownMenu_SetText(tagDropDown, "Filter with Tags")

    local function UpdateBlueprintListByFilter()
        local filterText = searchBox:GetText():lower()
        if(filterText == "" and #BlueprintManager.selectedTagForFiltering == 0) then
            BlueprintManager.createLeftPanelForMainFrame(true,false,false,false)
            return
        end

        local filtered = {}
        for _, blueprint in ipairs(BlueprintManagerData.blueprint) do
            local matchText = filterText == "" or blueprint.blueprintName:lower():find(filterText, 1, true)
            local matchTags = #BlueprintManager.selectedTagForFiltering == 0
            if #BlueprintManager.selectedTagForFiltering > 0 then
                for _, tag in ipairs(BlueprintManager.selectedTagForFiltering) do
                    for _, btag in ipairs(blueprint.tags) do
                        if btag == tag then
                            matchTags = true
                            break
                        end
                    end
                    if matchTags then break end
                end
            end
            if matchText and matchTags then
                table.insert(filtered, blueprint)
            end
        end
        -- Remplace la liste affichée par la liste filtrée
        BlueprintManager.filteredBlueprints = filtered
        BlueprintManager.createLeftPanelForMainFrame(true,false,false,true)
    end

    local function TagDropDown_OnClick(self, arg1, arg2, checked)
        local tagName = self.value
        local found = false
        for i, v in ipairs(BlueprintManager.selectedTagForFiltering) do
            if v == tagName then
                table.remove(BlueprintManager.selectedTagForFiltering, i)
                found = true
                break
            end
        end
        if not found then
            table.insert(BlueprintManager.selectedTagForFiltering, tagName)
        end
        UIDropDownMenu_SetText(tagDropDown, #BlueprintManager.selectedTagForFiltering > 0 and table.concat(BlueprintManager.selectedTagForFiltering, ", ") or "Filtrer par tags")
        UpdateBlueprintListByFilter()
    end

    local function TagDropDown_Initialize(self, level)
        local info = UIDropDownMenu_CreateInfo()
        for _, tag in ipairs(BlueprintManagerData.tags) do
            info.text = tag.name
            info.value = tag.name
            info.func = TagDropDown_OnClick
            info.checked = tContains(BlueprintManager.selectedTagForFiltering, tag.name)
            info.keepShownOnClick = true
            UIDropDownMenu_AddButton(info, level)
        end
    end

    UIDropDownMenu_Initialize(tagDropDown, TagDropDown_Initialize)

    searchBox:SetScript("OnEnterPressed", function(self)
         UpdateBlueprintListByFilter()
    end)

end

local function CreateTabButton(parent, text, tabId, xOffset)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(155, 52)
    button:SetPoint("BOTTOMLEFT",parent,"BOTTOMLEFT", xOffset, -40)

    button.background = button:CreateTexture(nil, "BACKGROUND")
    button.background:SetTexture("Interface/AddOns/" .. addonName .. "/assets/EpsiIndexTab.blp")
    button.background:SetAllPoints()
    rotateTexture(button.background, "down")

    button.highlight = button:CreateTexture(nil, "HIGHLIGHT")
    button.highlight:SetTexture("Interface/AddOns/" .. addonName .. "/assets/EpsiIndexTabHover.blp")
    button.highlight:SetAllPoints()
    rotateTexture(button.highlight, "down")

    button.selectedHighlight = button:CreateTexture(nil, "OVERLAY")
    button.selectedHighlight:SetTexture("Interface/AddOns/" .. addonName .. "/assets/EpsiIndexTabHighlight.blp")
    button.selectedHighlight:SetAllPoints()
    rotateTexture(button.selectedHighlight, "down")
    button.selectedHighlight:Hide()
    

    button.label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    button.label:SetPoint("CENTER", 0, 0)
    button.label:SetText(text)

    button:SetScript("OnLeave", function(self)
        SetTabButtonActiveVisual(self, BlueprintManager.currentTab == tabId)
    end)

    button:SetScript("OnClick", function()
        BlueprintManager.SwitchTab(tabId)
    end)

    return button
end

local function InitializeTabs(parent)
    BlueprintManager.tabs.personnal = CreateFrame("Frame", nil, parent)
    BlueprintManager.tabs.personnal:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    BlueprintManager.tabs.personnal:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)

    BlueprintManager.tabs.shared = CreateFrame("Frame", nil, parent)
    BlueprintManager.tabs.shared:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    BlueprintManager.tabs.shared:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)

    BlueprintManager.tabs.public = CreateFrame("Frame", nil, parent)
    BlueprintManager.tabs.public:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    BlueprintManager.tabs.public:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)
end

local function BuildSharedListFromMap()
    local rebuilt = {}
    for _, entry in pairs(BlueprintManagerData.sharedBlueprint or {}) do
        table.insert(rebuilt, entry)
    end

    SortSharedEntriesInPlace(rebuilt)

    -- The map is pruned after each full fetch, so it is the truth: an empty map means nothing is shared.
    BlueprintManager.sharedList = rebuilt
    return #rebuilt
end

local function UpsertSharedBlueprint(id, name, objectCount, creator, dateOfCreation)
    BlueprintManagerData.sharedBlueprint = BlueprintManagerData.sharedBlueprint or {}
    local existing = BlueprintManagerData.sharedBlueprint[id]
    if existing then
        existing.blueprintId = id
        existing.blueprintName = name
        existing.blueprintObjectCount = tonumber(objectCount) or 0
        existing.creator = creator
        existing.dateOfCreation = dateOfCreation
        -- on garde existing.icon / existing.description / existing.tags
    else
        -- Icon/tags aren't tracked by the server; use whatever was received via group share, if any.
        local icon, tags = GetReceivedShareMeta(id)
        BlueprintManagerData.sharedBlueprint[id] = {
            blueprintId = id,
            blueprintName = name,
            blueprintObjectCount = tonumber(objectCount) or 0,
            creator = creator,
            dateOfCreation = dateOfCreation,
            icon = icon,
            description = "",
            tags = tags,
        }
    end
end

local function ParseSharedBlueprintImportResponse(success, replies, seenIds, lookupToken)
    if not IsLookupCurrent(lookupToken) then
        return
    end

    if not success or not replies then
        print("Failed to fetch shared blueprints")
        ReleaseLookup(lookupToken)
        return
    end

    seenIds = seenIds or {}
    local needsContinuation = false

    for _, replyRaw in ipairs(replies) do
        local reply = SanitizeAddonMessage(replyRaw)

        if reply:find("Enter %.lookup next to view the next 50 results%.", 1, false) then
            needsContinuation = true

        elseif not reply:find("fetched", 1, true) then
            local line = reply:gsub("^%s+", ""):gsub("%s+$", "")

            if line:find("You have reached the end of your lookup", 1, true) then
            else
                -- Very permissive parse: handles spacing/hyphen variations from server output.
                local id, name = line:match("(%d+).-%[(.+)%]")
                local objectCount = line:match("#%s*(%d+)%s*object")
                local creator = line:match("Created by:%s*(.-)%s+on%s+%d%d%d%d%-%d%d%-%d%d")
                local dateOfCreation = line:match("(%d%d%d%d%-%d%d%-%d%d)")

                if id and name then
                    seenIds[id] = true
                    UpsertSharedBlueprint(
                        id,
                        name,
                        objectCount or 0,
                        creator or "Unknown",
                        dateOfCreation or "Unknown"
                    )
                end
            end
        end
    end

    if needsContinuation then
        sendAddonCmd("lookup next", function(nextSuccess, nextReplies)
            ParseSharedBlueprintImportResponse(nextSuccess, nextReplies, seenIds, lookupToken)
        end, false)
        return
    end

    -- Full listing received: drop entries that are no longer shared with us.
    for id in pairs(BlueprintManagerData.sharedBlueprint or {}) do
        if not seenIds[id] then
            local removed = BlueprintManagerData.sharedBlueprint[id]
            BlueprintManagerData.sharedBlueprint[id] = nil
            if BlueprintManager.sharedSelectedEntry == removed then
                BlueprintManager.sharedSelectedEntry = nil
                if BlueprintManager.RenderSharedDetails then
                    BlueprintManager.RenderSharedDetails(nil)
                end
            end
        end
    end
    ReleaseLookup(lookupToken)

    BuildSharedListFromMap()
    if BlueprintManager.sharedFilterText and BlueprintManager.sharedFilterText ~= "" then
        BlueprintManager.ApplySharedFilter(BlueprintManager.sharedFilterText)
    elseif BlueprintManager.currentTab == "shared" and BlueprintManager.RenderSharedList then
        BlueprintManager.RenderSharedList()
    end
end

function BlueprintManager.FetchSharedBlueprintData()
    QueueLookup("shared", function(token)
        sendAddonCmd("lo blueprintimport", function(success, replies)
            ParseSharedBlueprintImportResponse(success, replies, nil, token)
        end, false)
    end)
end

local function IsBlueprintInPersonalLibrary(blueprintId)
    if not blueprintId then return false end
    for _, blueprint in ipairs(BlueprintManagerData.blueprint) do
        if blueprint.blueprintId == blueprintId then
            return true
        end
    end
    return false
end

local function AddBlueprintToPersonalLibrary(entry)
    if not entry or IsBlueprintInPersonalLibrary(entry.blueprintId) then
        return
    end
    table.insert(BlueprintManagerData.blueprint, {
        blueprintId = entry.blueprintId,
        blueprintName = entry.blueprintName,
        blueprintObjectCount = entry.blueprintObjectCount,
        creator = entry.creator,
        dateOfCreation = entry.dateOfCreation,
        description = entry.description or "",
        icon = entry.icon or "",
        tags = entry.tags or {},
    })
    if BlueprintManager.currentTab == "personnal" then
        BlueprintManager.RefreshLeftPanelKeepOffset()
    end
end

-- Mouse stays enabled when disabled so the tooltip can explain why; OnClick checks button.disabled.
-- The tooltip hook is registered once at creation, only the text changes here.
local function SetImportButtonState(button, enabled, tooltipText)
    if not button then return end
    if enabled then
        button.disabled = nil
        button.icon:SetVertexColor(1, 1, 1, 1)
    else
        button.disabled = true
        button.icon:SetVertexColor(0.4, 0.4, 0.4, 1)
    end
    button.tooltipText = tooltipText
end

local function HandleImportResponse(entry, renderDetailsFn)
    return function(success, replies)
        if success and replies then
            for _, replyRaw in ipairs(replies) do
                print(SanitizeAddonMessage(replyRaw))
            end
            -- Optimistic local copy (keeps the shared icon/tags), then re-fetch the personal list:
            -- the server stays the truth (failed import or different id => the local copy is pruned).
            AddBlueprintToPersonalLibrary(entry)
            BlueprintManager.FetchBlueprintData()
        else
            print("Failed to import blueprint.")
        end
        if renderDetailsFn then
            renderDetailsFn(entry)
        end
    end
end

-- Called once a full personal fetch has been applied: re-evaluate "already owned" on the other tabs.
function BlueprintManager.OnPersonalLibraryUpdated()
    if BlueprintManager.currentTab == "shared" and BlueprintManager.sharedSelectedEntry then
        BlueprintManager.RenderSharedDetails(BlueprintManager.sharedSelectedEntry)
    elseif BlueprintManager.currentTab == "public" and BlueprintManager.publicSelectedEntry then
        BlueprintManager.RenderPublicDetails(BlueprintManager.publicSelectedEntry)
    end
end

function BlueprintManager.RenderSharedDetails(entry)
    local tab = BlueprintManager.tabs and BlueprintManager.tabs.shared
    if not tab or not tab.detailPanel then
        return
    end

    if not entry then
        tab.detailTitle:SetText("No blueprint selected")
        tab.detailMeta:SetText("")
        tab.detailDesc:SetText("Select a shared blueprint from the list.")
        tab.detailIcon:SetTexture("Interface\\Icons\\inv_mechagon_blueprints")
        if tab.spawnButton then
            tab.spawnButton:Hide()
        end
        if tab.importButton then
            tab.importButton:Hide()
        end
        return
    end

    tab.detailTitle:SetText(entry.blueprintName or "Unknown")
    tab.detailMeta:SetText("By " .. (entry.creator or "?") .. " | " .. tostring(entry.blueprintObjectCount or 0) .. " objects | " .. (entry.dateOfCreation or "?"))
    tab.detailDesc:SetText((entry.description and entry.description ~= "") and entry.description or "No description.")
    tab.detailIcon:SetTexture((entry.icon and entry.icon ~= "") and entry.icon or "Interface\\Icons\\inv_mechagon_blueprints")
    if tab.spawnButton then
        tab.spawnButton:Show()
    end
    if tab.importButton then
        tab.importButton:Show()
        local alreadyOwned = IsBlueprintInPersonalLibrary(entry.blueprintId)
        SetImportButtonState(tab.importButton, not alreadyOwned,
            alreadyOwned and "Already in your personal library" or "Import the selected shared blueprint into your library")
    end
end

function BlueprintManager.ApplySharedFilter(filterText)
    local normalizedFilter = string.lower((filterText or ""):gsub("^%s+", ""):gsub("%s+$", ""))
    BlueprintManager.sharedFilterText = normalizedFilter

    if normalizedFilter == "" then
        BlueprintManager.sharedFilteredList = nil
    else
        local filtered = {}
        for _, entry in ipairs(BlueprintManager.sharedList or {}) do
            local name = string.lower(entry.blueprintName or "")
            local creator = string.lower(entry.creator or "")
            if name:find(normalizedFilter, 1, true) or creator:find(normalizedFilter, 1, true) then
                table.insert(filtered, entry)
            end
        end
        BlueprintManager.sharedFilteredList = filtered
    end

    local sharedTab = BlueprintManager.tabs and BlueprintManager.tabs.shared
    if sharedTab and sharedTab.scrollFrame then
        if FauxScrollFrame_SetOffset then
            FauxScrollFrame_SetOffset(sharedTab.scrollFrame, 0)
        else
            sharedTab.scrollFrame.offset = 0
        end
    end

    if BlueprintManager.sharedSelectedEntry and BlueprintManager.sharedFilteredList then
        local stillVisible = false
        for _, entry in ipairs(BlueprintManager.sharedFilteredList) do
            if entry == BlueprintManager.sharedSelectedEntry then
                stillVisible = true
                break
            end
        end
        if not stillVisible then
            BlueprintManager.sharedSelectedEntry = nil
            BlueprintManager.RenderSharedDetails(nil)
        end
    end

    BlueprintManager.RenderSharedList()
end

function BlueprintManager.RenderSharedList()
    local tab = BlueprintManager.tabs and BlueprintManager.tabs.shared
    if not tab or not tab.rows or not tab.scrollFrame then
        return
    end

    local hasFilter = BlueprintManager.sharedFilterText and BlueprintManager.sharedFilterText ~= ""
    local list = hasFilter and (BlueprintManager.sharedFilteredList or {}) or (BlueprintManager.sharedList or {})
    local numEntries = #list
    if numEntries == 0 and not hasFilter then
        numEntries = BuildSharedListFromMap()
        list = BlueprintManager.sharedList or {}
    end

    if numEntries == 0 then
        for i = 1, 10 do
            if tab.rows[i] then
                tab.rows[i].entry = nil
                tab.rows[i]:Hide()
            end
        end
        if hasFilter then
            BlueprintManager.RenderSharedDetails(nil)
            if tab.detailDesc then
                tab.detailDesc:SetText("No matching shared blueprints.")
            end
        end
        return
    end

    local rowHeight = 38
    local visibleRows = 10

    FauxScrollFrame_Update(tab.scrollFrame, numEntries, visibleRows, rowHeight)

    local offset = FauxScrollFrame_GetOffset(tab.scrollFrame) or 0
    local maxOffset = math.max(0, numEntries - visibleRows)
    if offset > maxOffset then
        offset = maxOffset
    elseif offset < 0 then
        offset = 0
    end

    if FauxScrollFrame_SetOffset then
        FauxScrollFrame_SetOffset(tab.scrollFrame, offset)
    else
        tab.scrollFrame.offset = offset
    end

    for i = 1, visibleRows do
        local index = offset + i
        local row = tab.rows[i]
        local entry = list[index]

        if entry then
            row.entry = entry
            row.icon:SetTexture((entry.icon and entry.icon ~= "") and entry.icon or "Interface\\Icons\\inv_mechagon_blueprints")
            TruncateTextToWidth(entry.blueprintName or "Unknown", row.nameText, 200)
            local meta = (entry.creator or "?") .. " | " .. tostring(entry.blueprintObjectCount or 0) .. " obj | " .. (entry.dateOfCreation or "?")
            TruncateTextToWidth(meta, row.metaText, 155)

            if BlueprintManager.sharedSelectedEntry == entry then
                row.background:SetVertexColor(0.6, 0.75, 1, 1)
            else
                row.background:SetVertexColor(1, 1, 1, 1)
            end

            row:Show()
        else
            row.entry = nil
            row:Hide()
        end
    end
end

-- // Public blueprint search: no auto-fetch, results only come from an explicit search.
function BlueprintManager.SetPublicSearchInProgress(inProgress)
    BlueprintManager._publicSearchInProgress = inProgress

    local tab = BlueprintManager.tabs and BlueprintManager.tabs.public
    if not tab then return end

    -- The search button keeps the mouse so its tooltip can say why it's unavailable;
    -- SearchPublicBlueprints itself refuses to start while a search is in progress.
    if inProgress then
        if tab.searchBox then disableInteraction(tab.searchBox) end
        if tab.searchButton then
            tab.searchButton.texture:SetVertexColor(0.4, 0.4, 0.4, 1)
            tab.searchButton.tooltipText = "A search is already in progress"
        end
    else
        if tab.searchBox then enableInteraction(tab.searchBox) end
        if tab.searchButton then
            tab.searchButton.texture:SetVertexColor(1, 1, 1, 1)
            tab.searchButton.tooltipText = "Search public blueprints by name"
        end
    end
end

local function ParsePublicBlueprintResponse(success, replies, lookupToken)
    if not IsLookupCurrent(lookupToken) then
        return
    end

    if not success or not replies then
        print("Failed to search public blueprints")
        ReleaseLookup(lookupToken)
        BlueprintManager.SetPublicSearchInProgress(false)
        return
    end

    local needsContinuation = false

    for _, replyRaw in ipairs(replies) do
        local reply = SanitizeAddonMessage(replyRaw)

        if reply:find("Enter %.lookup next to view the next 50 results%.", 1, false) then
            needsContinuation = true

        elseif not reply:find("fetched", 1, true) then
            local line = reply:gsub("^%s+", ""):gsub("%s+$", "")

            if line:find("You have reached the end of your lookup", 1, true) then
            else
                -- Very permissive parse: handles spacing/hyphen variations from server output.
                local id, name = line:match("(%d+).-%[(.+)%]")
                local objectCount = line:match("#%s*(%d+)%s*object")
                local creator = line:match("Created by:%s*(.-)%s+on%s+%d%d%d%d%-%d%d%-%d%d")
                local dateOfCreation = line:match("(%d%d%d%d%-%d%d%-%d%d)")

                if id and name then
                    -- Icon/tags aren't tracked by the server; reuse whatever a group share sent us, if any.
                    local icon, tags = GetReceivedShareMeta(id)
                    table.insert(BlueprintManager.publicList, {
                        blueprintId = id,
                        blueprintName = name,
                        blueprintObjectCount = tonumber(objectCount) or 0,
                        creator = creator or "Unknown",
                        dateOfCreation = dateOfCreation or "Unknown",
                        icon = icon,
                        description = "",
                        tags = tags,
                    })
                end
            end
        end
    end

    if needsContinuation then
        sendAddonCmd("lookup next", function(nextSuccess, nextReplies)
            ParsePublicBlueprintResponse(nextSuccess, nextReplies, lookupToken)
        end, false)
    else
        ReleaseLookup(lookupToken)
        BlueprintManager.SetPublicSearchInProgress(false)
    end

    if BlueprintManager.RenderPublicList then
        BlueprintManager.RenderPublicList()
    end
end

function BlueprintManager.SearchPublicBlueprints(searchText)
    if BlueprintManager._publicSearchInProgress then
        return
    end

    searchText = (searchText or ""):gsub("^%s+", ""):gsub("%s+$", "")

    BlueprintManager.publicList = {}
    BlueprintManager.publicSelectedEntry = nil
    if BlueprintManager.RenderPublicDetails then
        BlueprintManager.RenderPublicDetails(nil)
    end
    if BlueprintManager.RenderPublicList then
        BlueprintManager.RenderPublicList()
    end

    if searchText == "" then
        return
    end

    BlueprintManager.SetPublicSearchInProgress(true)
    QueueLookup("public", function(token)
        sendAddonCmd("lo blueprintpublic "..searchText, function(success, replies)
            ParsePublicBlueprintResponse(success, replies, token)
        end, false)
    end, function()
        BlueprintManager.SetPublicSearchInProgress(false)
    end)
end
    
function BlueprintManager.RenderPublicDetails(entry)
    local tab = BlueprintManager.tabs and BlueprintManager.tabs.public
    if not tab or not tab.detailPanel then
        return
    end

    if not entry then
        tab.detailTitle:SetText("No blueprint selected")
        tab.detailMeta:SetText("")
        tab.detailDesc:SetText("Search for a public blueprint above and select a result.")
        tab.detailIcon:SetTexture("Interface\\Icons\\inv_mechagon_blueprints")
        if tab.spawnButton then
            tab.spawnButton:Hide()
        end
        if tab.importButton then
            tab.importButton:Hide()
        end
        return
    end

    tab.detailTitle:SetText(entry.blueprintName or "Unknown")
    tab.detailMeta:SetText("By " .. (entry.creator or "?") .. " | " .. tostring(entry.blueprintObjectCount or 0) .. " objects | " .. (entry.dateOfCreation or "?"))
    tab.detailDesc:SetText((entry.description and entry.description ~= "") and entry.description or "No description.")
    tab.detailIcon:SetTexture((entry.icon and entry.icon ~= "") and entry.icon or "Interface\\Icons\\inv_mechagon_blueprints")
    if tab.spawnButton then
        tab.spawnButton:Show()
    end
    if tab.importButton then
        tab.importButton:Show()
        local alreadyOwned = IsBlueprintInPersonalLibrary(entry.blueprintId)
        SetImportButtonState(tab.importButton, not alreadyOwned,
            alreadyOwned and "Already in your personal library" or "Import the selected public blueprint into your library")
    end
end

function BlueprintManager.RenderPublicList()
    local tab = BlueprintManager.tabs and BlueprintManager.tabs.public
    if not tab or not tab.rows or not tab.scrollFrame then
        return
    end

    local list = BlueprintManager.publicList or {}
    local numEntries = #list

    if numEntries == 0 then
        FauxScrollFrame_Update(tab.scrollFrame, 0, 10, 38)
        for i = 1, 10 do
            if tab.rows[i] then
                tab.rows[i].entry = nil
                tab.rows[i]:Hide()
            end
        end
        return
    end

    local rowHeight = 38
    local visibleRows = 10

    FauxScrollFrame_Update(tab.scrollFrame, numEntries, visibleRows, rowHeight)

    local offset = FauxScrollFrame_GetOffset(tab.scrollFrame) or 0
    local maxOffset = math.max(0, numEntries - visibleRows)
    if offset > maxOffset then
        offset = maxOffset
    elseif offset < 0 then
        offset = 0
    end

    if FauxScrollFrame_SetOffset then
        FauxScrollFrame_SetOffset(tab.scrollFrame, offset)
    else
        tab.scrollFrame.offset = offset
    end

    for i = 1, visibleRows do
        local index = offset + i
        local row = tab.rows[i]
        local entry = list[index]

        if entry then
            row.entry = entry
            row.icon:SetTexture((entry.icon and entry.icon ~= "") and entry.icon or "Interface\\Icons\\inv_mechagon_blueprints")
            TruncateTextToWidth(entry.blueprintName or "Unknown", row.nameText, 200)
            local meta = (entry.creator or "?") .. " | " .. tostring(entry.blueprintObjectCount or 0) .. " obj | " .. (entry.dateOfCreation or "?")
            TruncateTextToWidth(meta, row.metaText, 155)

            if BlueprintManager.publicSelectedEntry == entry then
                row.background:SetVertexColor(0.6, 0.75, 1, 1)
            else
                row.background:SetVertexColor(1, 1, 1, 1)
            end

            row:Show()
        else
            row.entry = nil
            row:Hide()
        end
    end
end

local function BuildSharedTabContents()
    local sharedTab = BlueprintManager.tabs.shared
    if not sharedTab then
        return
    end

    sharedTab.listPanel = CreateFrame("Frame", nil, sharedTab)
    sharedTab.listPanel:SetSize(410, 380)
    sharedTab.listPanel:SetPoint("TOPLEFT", 15, -55)

    sharedTab.scrollFrame = CreateFrame("ScrollFrame", "BlueprintManagerSharedScrollFrame", sharedTab.listPanel, "FauxScrollFrameTemplate")
    sharedTab.scrollFrame:SetPoint("TOPLEFT", 0, 0)
    sharedTab.scrollFrame:SetPoint("BOTTOMRIGHT", -24, 0)

    sharedTab.scrollFrame.ScrollBar:SetPoint("TOPLEFT", sharedTab.scrollFrame, "TOPRIGHT", 6, -16)
    sharedTab.scrollFrame.ScrollBar:SetPoint("BOTTOMLEFT", sharedTab.scrollFrame, "BOTTOMRIGHT", 6, 16)
    sharedTab.scrollFrame.ScrollBar:SetFrameStrata("HIGH")
    sharedTab.scrollFrame.ScrollBar:Show()

    local searchButton = CreateFrame("Button", nil, sharedTab.listPanel)
    searchButton:SetSize(25, 25)
    searchButton:SetPoint("BOTTOMLEFT", sharedTab.scrollFrame, "TOPLEFT", -10, 6)
    searchButton.texture = searchButton:CreateTexture(nil, "OVERLAY")
    searchButton.texture:SetTexture("Interface/AddOns/" .. addonName .. "/assets/buttons/BPMSearchButton.blp")
    searchButton.texture:SetPoint("CENTER", searchButton, "CENTER", 0, 0)
    searchButton.texture:SetSize(25, 25)

    searchButton:SetScript("OnEnter", function(self)
        self.texture:SetVertexColor(0.8, 0.8, 1, 1)
    end)
    searchButton:SetScript("OnLeave", function(self)
        self.texture:SetVertexColor(1, 1, 1, 1)
    end)
    searchButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    searchButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    searchButton:SetScript("OnClick", function()
        BlueprintManager.createPanelForFiltering("shared")
    end)

    BlueprintManager.RegisterTooltip(searchButton, "Open the shared search panel")

    local refreshButton = CreateFrame("Button", nil, sharedTab.listPanel)
    refreshButton:SetSize(25, 25)
    refreshButton:SetPoint("LEFT", searchButton, "RIGHT", 4, 0)
    refreshButton.texture = refreshButton:CreateTexture(nil, "OVERLAY")
    refreshButton.texture:SetTexture("Interface/AddOns/" .. addonName .. "/assets/buttons/BPMRefreshButton.blp")
    refreshButton.texture:SetPoint("CENTER", refreshButton, "CENTER", 0, 0)
    refreshButton.texture:SetSize(25, 25)

    refreshButton:SetScript("OnEnter", function(self)
        self.texture:SetVertexColor(0.8, 0.8, 1, 1)
    end)
    refreshButton:SetScript("OnLeave", function(self)
        self.texture:SetVertexColor(1, 1, 1, 1)
    end)
    refreshButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    refreshButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    refreshButton:SetScript("OnClick", function()
        BlueprintManager.FetchSharedBlueprintData()
    end)

    BlueprintManager.RegisterTooltip(refreshButton, "Refetch shared blueprints")

    sharedTab.orderingDropdown = CreateSharedOrderingDropdown(sharedTab.listPanel, refreshButton)
    BlueprintManager.RegisterTooltip(sharedTab.orderingDropdown, "Select sorting mode for shared blueprints")

    

    sharedTab.scrollFrame:SetScript("OnVerticalScroll", function(self, offset)
        FauxScrollFrame_OnVerticalScroll(self, offset, 38, function()
            BlueprintManager.RenderSharedList()
        end)
    end)

    local content = CreateFrame("Frame", nil, sharedTab.listPanel)
    content:SetSize(386, 380)
    content:SetPoint("TOPLEFT", 0, 0)
    content:Show()

    local rowHeight = 38
    local visibleRows = 10

    sharedTab.rows = {}
    for i = 1, visibleRows do
        local row = CreateFrame("Button", "SharedBlueprintFrame"..i, content)
        row:SetSize(382, rowHeight - 2)
        row:SetPoint("TOPLEFT", 0, -((i - 1) * rowHeight))

        row.background = row:CreateTexture(nil, "BACKGROUND")
        row.background:SetTexture("Interface/AddOns/"..addonName.."/assets/BlueprintManagerFrameBackground.blp")
        row.background:SetTexCoord(77/512, (77+360)/512, 26/128, (26+78)/128)
        row.background:SetAllPoints()

        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(24, 24)
        row.icon:SetPoint("LEFT", 8, 0)
        row.icon:SetTexture("Interface\\Icons\\inv_mechagon_blueprints")

        row.nameText = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        row.nameText:SetPoint("LEFT", 38, 0)
        row.nameText:SetWidth(205)
        row.nameText:SetJustifyH("LEFT")
        row.nameText:SetWordWrap(false)

        row.metaText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.metaText:SetPoint("RIGHT", -10, 0)
        row.metaText:SetWidth(155)
        row.metaText:SetJustifyH("RIGHT")

        row:SetScript("OnEnter", function(self)
            if BlueprintManager.sharedSelectedEntry ~= self.entry then
                self.background:SetVertexColor(0.8, 0.85, 1, 1)
            end
        end)

        row:SetScript("OnLeave", function(self)
            if BlueprintManager.sharedSelectedEntry == self.entry then
                self.background:SetVertexColor(0.6, 0.75, 1, 1)
            else
                self.background:SetVertexColor(1, 1, 1, 1)
            end
        end)

        row:SetScript("OnClick", function(self)
            BlueprintManager.sharedSelectedEntry = self.entry
            BlueprintManager.RenderSharedDetails(self.entry)
            BlueprintManager.RenderSharedList()
        end)

        sharedTab.rows[i] = row
    end

    sharedTab.detailPanel = CreateFrame("Frame", nil, sharedTab)
    sharedTab.detailPanel:SetSize(175, 360)
    sharedTab.detailPanel:SetPoint("TOPRIGHT", -15, -55)

    sharedTab.detailIcon = sharedTab.detailPanel:CreateTexture(nil, "ARTWORK")
    sharedTab.detailIcon:SetSize(56, 56)
    sharedTab.detailIcon:SetPoint("TOP", 0, -35)
    sharedTab.detailIcon:SetTexture("Interface\\Icons\\inv_mechagon_blueprints")

    sharedTab.detailTitle = sharedTab.detailPanel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    sharedTab.detailTitle:SetPoint("TOPLEFT", 0, -101)
    sharedTab.detailTitle:SetWidth(175)
    sharedTab.detailTitle:SetJustifyH("LEFT")

    sharedTab.detailMeta = sharedTab.detailPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sharedTab.detailMeta:SetPoint("TOPLEFT", 0, -129)
    sharedTab.detailMeta:SetWidth(175)
    sharedTab.detailMeta:SetJustifyH("LEFT")

    sharedTab.detailDesc = sharedTab.detailPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sharedTab.detailDesc:SetPoint("TOPLEFT", 0, -181)
    sharedTab.detailDesc:SetWidth(175)
    sharedTab.detailDesc:SetJustifyH("LEFT")
    sharedTab.detailDesc:SetJustifyV("TOP")

    sharedTab.spawnButton = CreateFrame("Button", nil, sharedTab.detailPanel)
    sharedTab.spawnButton:SetSize(25, 25)
    sharedTab.spawnButton:SetPoint("TOP", sharedTab.detailPanel, "TOP", -15, -5)
    sharedTab.spawnButton.icon = sharedTab.spawnButton:CreateTexture(nil, "OVERLAY")
    sharedTab.spawnButton.icon:SetTexture("Interface\\AddOns\\BlueprintManager\\assets\\buttons\\BPMAddButton.blp")
    sharedTab.spawnButton.icon:SetAllPoints()

    sharedTab.spawnButton:SetScript("OnEnter", function(self)
        self.icon:SetVertexColor(0.8, 0.8, 1, 1)
    end)
    sharedTab.spawnButton:SetScript("OnLeave", function(self)
        self.icon:SetVertexColor(1, 1, 1, 1)
    end)
    sharedTab.spawnButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    sharedTab.spawnButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    sharedTab.spawnButton:SetScript("OnClick", function()
        if BlueprintManager.sharedSelectedEntry then
            sendAddonCmd("gobject blueprint spawn "..BlueprintManager.sharedSelectedEntry.blueprintId)
        end
    end)

    BlueprintManager.RegisterTooltip(sharedTab.spawnButton, "Spawn the selected shared blueprint")

    sharedTab.importButton = CreateFrame("Button", nil, sharedTab.detailPanel)
    sharedTab.importButton:SetSize(25, 25)
    sharedTab.importButton:SetPoint("TOP", sharedTab.detailPanel, "TOP", 15, -5)
    sharedTab.importButton.icon = sharedTab.importButton:CreateTexture(nil, "OVERLAY")
    sharedTab.importButton.icon:SetTexture("Interface\\AddOns\\BlueprintManager\\assets\\buttons\\BPMUpButton.blp")
    sharedTab.importButton.icon:SetAllPoints()
    rotateTexture(sharedTab.importButton.icon, "down")

    sharedTab.importButton:SetScript("OnEnter", function(self)
        if not self.disabled then
            self.icon:SetVertexColor(0.8, 0.8, 1, 1)
        end
    end)
    sharedTab.importButton:SetScript("OnLeave", function(self)
        if not self.disabled then
            self.icon:SetVertexColor(1, 1, 1, 1)
        end
    end)
    sharedTab.importButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    sharedTab.importButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    sharedTab.importButton:SetScript("OnClick", function(self)
        local entry = BlueprintManager.sharedSelectedEntry
        if entry and not self.disabled then
            sendAddonCmd("gobject blueprint import "..entry.blueprintId, HandleImportResponse(entry, BlueprintManager.RenderSharedDetails))
        end
    end)

    BlueprintManager.RegisterTooltip(sharedTab.importButton, "Import the selected shared blueprint into your library")

    BlueprintManager.RenderSharedDetails(nil)
end

local function BuildPublicTabContents()
    local publicTab = BlueprintManager.tabs.public
    if not publicTab then
        return
    end

    publicTab.listPanel = CreateFrame("Frame", nil, publicTab)
    publicTab.listPanel:SetSize(410, 380)
    publicTab.listPanel:SetPoint("TOPLEFT", 15, -55)

    publicTab.searchBox = CreateFrame("EditBox", nil, publicTab.listPanel, "InputBoxTemplate")
    publicTab.searchBox:SetSize(280, 24)
    publicTab.searchBox:SetPoint("BOTTOMLEFT", publicTab.listPanel, "TOPLEFT", 10, 6)
    publicTab.searchBox:SetAutoFocus(false)
    publicTab.searchBox:SetFontObject("GameFontHighlight")

    publicTab.searchBox:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
    end)
    publicTab.searchBox:SetScript("OnEnterPressed", function(self)
        BlueprintManager.SearchPublicBlueprints(self:GetText())
        self:ClearFocus()
    end)

    publicTab.searchButton = CreateFrame("Button", nil, publicTab.listPanel)
    local searchButton = publicTab.searchButton
    searchButton:SetSize(25, 25)
    searchButton:SetPoint("LEFT", publicTab.searchBox, "RIGHT", 6, 0)
    searchButton.texture = searchButton:CreateTexture(nil, "OVERLAY")
    searchButton.texture:SetTexture("Interface/AddOns/" .. addonName .. "/assets/buttons/BPMSearchButton.blp")
    searchButton.texture:SetPoint("CENTER", searchButton, "CENTER", 0, 0)
    searchButton.texture:SetSize(25, 25)

    searchButton:SetScript("OnEnter", function(self)
        self.texture:SetVertexColor(0.8, 0.8, 1, 1)
    end)
    searchButton:SetScript("OnLeave", function(self)
        self.texture:SetVertexColor(1, 1, 1, 1)
    end)
    searchButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    searchButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    searchButton:SetScript("OnClick", function()
        BlueprintManager.SearchPublicBlueprints(publicTab.searchBox:GetText())
        publicTab.searchBox:ClearFocus()
    end)

    BlueprintManager.RegisterTooltip(searchButton, "Search public blueprints by name")

    publicTab.scrollFrame = CreateFrame("ScrollFrame", "BlueprintManagerPublicScrollFrame", publicTab.listPanel, "FauxScrollFrameTemplate")
    publicTab.scrollFrame:SetPoint("TOPLEFT", 0, 0)
    publicTab.scrollFrame:SetPoint("BOTTOMRIGHT", -24, 0)

    publicTab.scrollFrame.ScrollBar:SetPoint("TOPLEFT", publicTab.scrollFrame, "TOPRIGHT", 6, -16)
    publicTab.scrollFrame.ScrollBar:SetPoint("BOTTOMLEFT", publicTab.scrollFrame, "BOTTOMRIGHT", 6, 16)
    publicTab.scrollFrame.ScrollBar:SetFrameStrata("HIGH")
    publicTab.scrollFrame.ScrollBar:Show()

    publicTab.scrollFrame:SetScript("OnVerticalScroll", function(self, offset)
        FauxScrollFrame_OnVerticalScroll(self, offset, 38, function()
            BlueprintManager.RenderPublicList()
        end)
    end)

    local content = CreateFrame("Frame", nil, publicTab.listPanel)
    content:SetSize(386, 380)
    content:SetPoint("TOPLEFT", 0, 0)
    content:Show()

    local rowHeight = 38
    local visibleRows = 10

    publicTab.rows = {}
    for i = 1, visibleRows do
        local row = CreateFrame("Button", "PublicBlueprintFrame"..i, content)
        row:SetSize(382, rowHeight - 2)
        row:SetPoint("TOPLEFT", 0, -((i - 1) * rowHeight))

        row.background = row:CreateTexture(nil, "BACKGROUND")
        row.background:SetTexture("Interface/AddOns/"..addonName.."/assets/BlueprintManagerFrameBackground.blp")
        row.background:SetTexCoord(77/512, (77+360)/512, 26/128, (26+78)/128)
        row.background:SetAllPoints()

        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(24, 24)
        row.icon:SetPoint("LEFT", 8, 0)
        row.icon:SetTexture("Interface\\Icons\\inv_mechagon_blueprints")

        row.nameText = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        row.nameText:SetPoint("LEFT", 38, 0)
        row.nameText:SetWidth(205)
        row.nameText:SetJustifyH("LEFT")
        row.nameText:SetWordWrap(false)

        row.metaText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.metaText:SetPoint("RIGHT", -10, 0)
        row.metaText:SetWidth(155)
        row.metaText:SetJustifyH("RIGHT")

        row:SetScript("OnEnter", function(self)
            if BlueprintManager.publicSelectedEntry ~= self.entry then
                self.background:SetVertexColor(0.8, 0.85, 1, 1)
            end
        end)

        row:SetScript("OnLeave", function(self)
            if BlueprintManager.publicSelectedEntry == self.entry then
                self.background:SetVertexColor(0.6, 0.75, 1, 1)
            else
                self.background:SetVertexColor(1, 1, 1, 1)
            end
        end)

        row:SetScript("OnClick", function(self)
            BlueprintManager.publicSelectedEntry = self.entry
            BlueprintManager.RenderPublicDetails(self.entry)
            BlueprintManager.RenderPublicList()
        end)

        publicTab.rows[i] = row
    end

    publicTab.detailPanel = CreateFrame("Frame", nil, publicTab)
    publicTab.detailPanel:SetSize(175, 360)
    publicTab.detailPanel:SetPoint("TOPRIGHT", -15, -55)

    publicTab.detailIcon = publicTab.detailPanel:CreateTexture(nil, "ARTWORK")
    publicTab.detailIcon:SetSize(56, 56)
    publicTab.detailIcon:SetPoint("TOP", 0, -35)
    publicTab.detailIcon:SetTexture("Interface\\Icons\\inv_mechagon_blueprints")

    publicTab.detailTitle = publicTab.detailPanel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    publicTab.detailTitle:SetPoint("TOPLEFT", 0, -101)
    publicTab.detailTitle:SetWidth(175)
    publicTab.detailTitle:SetJustifyH("LEFT")

    publicTab.detailMeta = publicTab.detailPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    publicTab.detailMeta:SetPoint("TOPLEFT", 0, -129)
    publicTab.detailMeta:SetWidth(175)
    publicTab.detailMeta:SetJustifyH("LEFT")

    publicTab.detailDesc = publicTab.detailPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    publicTab.detailDesc:SetPoint("TOPLEFT", 0, -181)
    publicTab.detailDesc:SetWidth(175)
    publicTab.detailDesc:SetJustifyH("LEFT")
    publicTab.detailDesc:SetJustifyV("TOP")

    publicTab.spawnButton = CreateFrame("Button", nil, publicTab.detailPanel)
    publicTab.spawnButton:SetSize(25, 25)
    publicTab.spawnButton:SetPoint("TOP", publicTab.detailPanel, "TOP", -15, -5)
    publicTab.spawnButton.icon = publicTab.spawnButton:CreateTexture(nil, "OVERLAY")
    publicTab.spawnButton.icon:SetTexture("Interface\\AddOns\\BlueprintManager\\assets\\buttons\\BPMAddButton.blp")
    publicTab.spawnButton.icon:SetAllPoints()

    publicTab.spawnButton:SetScript("OnEnter", function(self)
        self.icon:SetVertexColor(0.8, 0.8, 1, 1)
    end)
    publicTab.spawnButton:SetScript("OnLeave", function(self)
        self.icon:SetVertexColor(1, 1, 1, 1)
    end)
    publicTab.spawnButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    publicTab.spawnButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    publicTab.spawnButton:SetScript("OnClick", function()
        if BlueprintManager.publicSelectedEntry then
            sendAddonCmd("gobject blueprint spawn "..BlueprintManager.publicSelectedEntry.blueprintId)
        end
    end)

    BlueprintManager.RegisterTooltip(publicTab.spawnButton, "Spawn the selected public blueprint")

    publicTab.importButton = CreateFrame("Button", nil, publicTab.detailPanel)
    publicTab.importButton:SetSize(25, 25)
    publicTab.importButton:SetPoint("TOP", publicTab.detailPanel, "TOP", 15, -5)
    publicTab.importButton.icon = publicTab.importButton:CreateTexture(nil, "OVERLAY")
    publicTab.importButton.icon:SetTexture("Interface\\AddOns\\BlueprintManager\\assets\\buttons\\BPMUpButton.blp")
    publicTab.importButton.icon:SetAllPoints()
    rotateTexture(publicTab.importButton.icon, "down")

    publicTab.importButton:SetScript("OnEnter", function(self)
        if not self.disabled then
            self.icon:SetVertexColor(0.8, 0.8, 1, 1)
        end
    end)
    publicTab.importButton:SetScript("OnLeave", function(self)
        if not self.disabled then
            self.icon:SetVertexColor(1, 1, 1, 1)
        end
    end)
    publicTab.importButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    publicTab.importButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    publicTab.importButton:SetScript("OnClick", function(self)
        local entry = BlueprintManager.publicSelectedEntry
        if entry and not self.disabled then
            sendAddonCmd("gobject blueprint import "..entry.blueprintId, HandleImportResponse(entry, BlueprintManager.RenderPublicDetails))
        end
    end)

    BlueprintManager.RegisterTooltip(publicTab.importButton, "Import the selected public blueprint into your library")

    BlueprintManager.publicList = BlueprintManager.publicList or {}
    BlueprintManager.RenderPublicDetails(nil)
    BlueprintManager.RenderPublicList()
end

local function BuildMainTabContents()
    local mainTab = BlueprintManager.tabs.personnal
    if not mainTab then
        return
    end

    BlueprintManager.createLeftPanelForMainFrame(nil, true)
    BlueprintManager.createRightPanelForMainFrame()

    local searchButton=CreateFrame("Button", nil, mainTab)
    searchButton:SetSize(25, 25)
    searchButton:SetPoint("TOPLEFT", 2.5, -22)
    searchButton.texture = searchButton:CreateTexture(nil, "OVERLAY")
    searchButton.texture:SetTexture("Interface/AddOns/" .. addonName .. "/assets/buttons/BPMSearchButton.blp")
    searchButton.texture:SetPoint("CENTER",searchButton, "CENTER",0,0)
    searchButton.texture:SetSize(25,25)

    searchButton:SetScript("OnEnter", function(self)
        self.texture:SetVertexColor(0.8, 0.8, 1, 1)
    end)
    searchButton:SetScript("OnLeave", function(self)
        self.texture:SetVertexColor(1, 1, 1, 1)
    end)
    searchButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    searchButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    searchButton:SetScript("OnClick", function()
        BlueprintManager.createPanelForFiltering("personnal")
    end)
    BlueprintManager.RegisterTooltip(searchButton, "Open the filtering panel")

    local refreshButton = CreateFrame("Button", nil, mainTab)
    refreshButton:SetSize(25, 25)
    refreshButton:SetPoint("TOPLEFT", 27.5, -22)
    refreshButton.texture = refreshButton:CreateTexture(nil, "OVERLAY")
    refreshButton.texture:SetTexture("Interface/AddOns/" .. addonName .. "/assets/buttons/BPMRefreshButton.blp")
    refreshButton.texture:SetPoint("CENTER",refreshButton, "CENTER",0,0)
    refreshButton.texture:SetSize(25,25)

    refreshButton:SetScript("OnEnter", function(self)
        self.texture:SetVertexColor(0.8, 0.8, 1, 1)
    end)
    refreshButton:SetScript("OnLeave", function(self)
        self.texture:SetVertexColor(1, 1, 1, 1)
    end)
    refreshButton:SetScript("OnMouseDown", function(self)
        self:SetSize(23, 23)
    end)
    refreshButton:SetScript("OnMouseUp", function(self)
        self:SetSize(25, 25)
    end)
    refreshButton:SetScript("OnClick", function()
        BlueprintManager.createLeftPanelForMainFrame(true,true)
    end)
    BlueprintManager.RegisterTooltip(refreshButton, "Refresh the blueprint list")

    local orderingDropdown = CreateOrderingDropdown(mainTab)
    BlueprintManager.RegisterTooltip(orderingDropdown, "Select sorting mode for blueprints")

    local tagManagerButton = CreateFrame("Button", nil, mainTab, "UIPanelButtonTemplate")
    tagManagerButton:SetSize(23, 23)
    tagManagerButton:SetPoint("TOPLEFT", 310, -22)
    tagManagerButton.texture = tagManagerButton:CreateTexture(nil, "ARTWORK")
    tagManagerButton.texture:SetTexture("Interface/AddOns/" .. addonName .. "/assets/buttons/BPMEmptyButton.blp")
    tagManagerButton.texture:SetSize(23, 2523)
    tagManagerButton.texture:SetAllPoints()

    tagManagerButton.icon=tagManagerButton:CreateTexture(nil, "OVERLAY")
    tagManagerButton.icon:SetAtlas('poi-workorders')
    tagManagerButton.icon:SetSize(16, 16)
    tagManagerButton.icon:SetPoint("CENTER",tagManagerButton, "CENTER",0,0)

    tagManagerButton:SetScript("OnMouseDown", function(self)
        self:SetSize(21, 21)
    end)
    tagManagerButton:SetScript("OnMouseUp", function(self)
        self:SetSize(23, 23)
    end)
    tagManagerButton:SetScript("OnClick", function()
        OpenTagManagerUI()
    end)
    BlueprintManager.RegisterTooltip(tagManagerButton, "Open the tag manager")

    BlueprintManager.mainTabControls = {
        searchButton = searchButton,
        refreshButton = refreshButton,
        orderingDropdown = orderingDropdown,
        tagManagerButton = tagManagerButton,
    }
end

function BlueprintManager:CreateFrameWithTexture()
    if BlueprintManager.mainFrame then
        if BlueprintManager.mainFrame:IsShown() then
            BlueprintManager.mainFrame:Hide()
            return
        else
            BlueprintManager.mainFrame:Show()
            BlueprintManager.SwitchTab(BlueprintManager.currentTab or "personnal")
            return
        end
    else

        BlueprintManager.mainFrame = CreateFrame("Frame", "NPCCustomiserMainFrame", UIParent, "PortraitFrameTemplate")

        

        -- BlueprintManager.mainFrame = CreateFrame("Frame", nil, UIParent)
        BlueprintManager.mainFrame:SetSize(620, 450) -- Set the size of the frame
        BlueprintManager.mainFrame:SetPoint("CENTER") -- Position the frame in the center of the screen


        -- Epsilon Always framing (border, leather title bar, close button + divider)
        BlueprintManager.ApplyAlwaysFrame(BlueprintManager.mainFrame, "Blueprint Manager")

        BlueprintManager.mainFrame:EnableMouse(true)
        BlueprintManager.mainFrame:SetMovable(true)
        BlueprintManager.mainFrame:RegisterForDrag("LeftButton")
        BlueprintManager.mainFrame:SetScript("OnDragStart", BlueprintManager.mainFrame.StartMoving)
        BlueprintManager.mainFrame:SetScript("OnDragStop", BlueprintManager.mainFrame.StopMovingOrSizing)

        BlueprintManager.mainFrame.bgTexture = BlueprintManager.mainFrame:CreateTexture(nil, "BACKGROUND")
        BlueprintManager.mainFrame.bgTexture:SetTexture("Interface/AddOns/" .. addonName .. "/assets/ninesplice/ManagerBG.blp")
        BlueprintManager.mainFrame.bgTexture:SetPoint("CENTER", BlueprintManager.mainFrame, "CENTER",0,0)
        BlueprintManager.mainFrame.bgTexture:SetSize(620, 450)

        EpsilonLib.Utils.NineSlice.SetBackgroundAsViewport(BlueprintManager.mainFrame, BlueprintManager.mainFrame.bgTexture)

        InitializeTabs(BlueprintManager.mainFrame)
        BuildMainTabContents()
        BuildSharedTabContents()
        BuildPublicTabContents()

        BlueprintManager.tabButtons.personnal = CreateTabButton(BlueprintManager.mainFrame, "Personal", "personnal", -20)
        BlueprintManager.tabButtons.shared = CreateTabButton(BlueprintManager.mainFrame, "Shared", "shared", 80)
        BlueprintManager.tabButtons.public = CreateTabButton(BlueprintManager.mainFrame, "Public", "public", 180)

        BlueprintManager.mainFrame:Show()
        BlueprintManager.SwitchTab("personnal")
    end
end

local function CreateMinimapIcon()
    LibStub("EpsiLauncher-1.0").API.new("Blueprint Manager", function()
        if BlueprintManager.mainFrame and BlueprintManager.mainFrame:IsShown() then
            BlueprintManager.mainFrame:Hide()
            return
        else
            BlueprintManager:CreateFrameWithTexture()
            return
        end
    end, "Interface/AddOns/" .. addonName .. "/assets/EpsilonBlueprintManagerIcon2025.blp", { "Click to open the Blueprint Manager." })
end

-- Event handling
function BlueprintManager:OnEvent(event,arg1, ...)
    if event == "ADDON_LOADED" and arg1 == addonName then
        if BlueprintManagerData == nil then
            BlueprintManagerData = {}
        end
        if(BlueprintManagerData.blueprint==nil) then
            BlueprintManagerData.blueprint={}
        end
        if(BlueprintManagerData.tags==nil) then
            BlueprintManagerData.tags={}
        end
        if(BlueprintManagerData.sharedBlueprint==nil) then
            if BlueprintManagerData.sharedBlueprints ~= nil then
                BlueprintManagerData.sharedBlueprint = BlueprintManagerData.sharedBlueprints
            else
                BlueprintManagerData.sharedBlueprint = {}
            end
        end
        if LibStub.libs["EpsiLauncher-1.0"] then
            CreateMinimapIcon()
        else
            C_Timer.After(1, function()
                CreateMinimapIcon()
            end)
        end
    end
end

-- Register the addon
BlueprintManager.frame = CreateFrame("Frame")
BlueprintManager.frame:SetScript("OnEvent", function(_, event, ...)
    BlueprintManager:OnEvent(event, ...)
end)


BlueprintManager.frame:RegisterEvent("ADDON_LOADED")

-- Slash command handling
SLASH_BLUEPRINTMANAGER1 = "/BLUM"
SLASH_BLUEPRINTMANAGER2 = "/blum"

SlashCmdList["BLUEPRINTMANAGER"] = function(msg)
    BlueprintManager:CreateFrameWithTexture()
end

StaticPopupDialogs["CONFIRM_DELETE_BLUEPRINT"] = {
    text = "Are you sure you want to delete this blueprint ? (this |cffff0000delete it from the servers data|r, if you want to remove it from your phase see group commands.)",
    button1 = "Yes",
    button2 = "No",
    OnAccept = function(self, data)
        sendAddonCmd("gobject blueprint delete "..data.blueprintId)
        for index, blueprint in ipairs(BlueprintManagerData.blueprint) do
            if blueprint.blueprintId == data.blueprintId then
                table.remove(BlueprintManagerData.blueprint, index)
                break
            end
        end
        -- Re-fetch from the server to confirm the deletion and pick up any other server-side changes,
        -- restoring the scroll offset (clamped to the last valid page) once the fresh list is in.
        BlueprintManager.RefreshLeftPanelKeepOffset(true)
        BlueprintManager.createRightPanelForMainFrame()
    end,
    OnCancel = function(self, data)end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["CONFIRM_UPDATE_BLUEPRINT"] = {
    text = "Are you sure you want to update this blueprint with the selected group ?",
    button1 = "Yes",
    button2 = "No",
    OnAccept = function(self, data)
        sendAddonCmd("gobject blueprint update "..data.blueprintId,function(success,replies)
            if(success) then
                BlueprintManager.RefreshLeftPanelKeepOffset(true)
                BlueprintManager.createRightPanelForMainFrame(data)
            end
        end)
        -- Optionally, you can refresh the blueprint data or update the UI here

    end,
    OnCancel = function(self, data) end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["CONFIRM_APPLY_CHANGES"] = {
    text = "Are you sure you want to apply the changes to this blueprint?",
    button1 = "Yes",
    button2 = "No",
    OnAccept = function(self, data)
        UpdateBlueprint(data)
    end,
    OnCancel = function(self, data) end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}