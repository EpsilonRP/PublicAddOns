local ADDON_NAME, EpsilonEnsembles = ...

-- ===========================================================================
--  Epsilon Ensembles — addon entry
--
--  Owns the SavedVariable (EpsilonEnsemblesDB) and exposes the public API
--  surface on the EpsilonEnsembles table for UI modules.
-- ===========================================================================

EpsilonEnsembles.DB = EpsilonEnsemblesDB or {}        -- [ensembleId] = ensembleData snapshot

--------------------------------------------------------------------------
-- Debug output for the fetch/query pipeline. Set to true to re-enable.
--------------------------------------------------------------------------
EpsilonEnsembles.DEBUG = false

---@param msg string
function EpsilonEnsembles.DebugLog(msg)
    if EpsilonEnsembles.DEBUG then
        print("|cff33ff99Epsilon Ensembles:|r " .. msg)
    end
end

-- Persist DB to the SavedVariable on logout. Fetch the owned-ensemble list
-- once on PLAYER_ENTERING_WORLD (deferred so the C_Ensemble DLL has settled).
local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_LOGOUT")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
eventFrame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGOUT" then
        EpsilonEnsemblesDB = EpsilonEnsembles.DB
    else
        C_Timer.After(1, function()
            EpsilonEnsembles:RefreshFromServer()
        end)
    end
end)

--------------------------------------------------------------------------
-- Pure helpers for DB access (no frames, no C_Ensemble).
--------------------------------------------------------------------------

---@param id number
---@return EnsembleData|nil
function EpsilonEnsembles.GetStored(id)
    return EpsilonEnsembles.DB[id]
end

---@param data EnsembleData
function EpsilonEnsembles.Store(data)
    if data and data.ensembleId and data.ensembleId ~= 0 then
        EpsilonEnsembles.DB[data.ensembleId] = data
    end
end

---@return EnsembleData[]
function EpsilonEnsembles.GetStoredList()
    local list = {}
    for _, data in pairs(EpsilonEnsembles.DB) do
        list[#list + 1] = data
    end
    table.sort(list, function(a, b) return a.ensembleId < b.ensembleId end)
    return list
end

--------------------------------------------------------------------------
-- Ensemble entry colours: a hex string (RRGGBB) per ensemble id, kept in the
-- EpsilonEnsemblesColours SavedVariable. The server does not store colours,
-- so they are local to this WoW install. Entries without a colour use
-- EpsilonEnsembles.DEFAULT_ENTRY_COLOUR (the original border blue).
--------------------------------------------------------------------------
EpsilonEnsembles.DEFAULT_ENTRY_COLOUR = "0EC5FF"

function EpsilonEnsembles.GetEntryColour(id)
    local colours = EpsilonEnsemblesColours
    return id and colours and colours[id] or nil
end

function EpsilonEnsembles.SetEntryColour(id, hex)
    if not id or id == 0 then return end
    EpsilonEnsemblesColours = EpsilonEnsemblesColours or {}
    EpsilonEnsemblesColours[id] = hex
end

--------------------------------------------------------------------------
-- Window settings, kept in the EpsilonEnsemblesSettings SavedVariable.
--   showListWhileEditing  true once the user brought the ensemble list back
--                         beside the editor; the list hides while editing
--                         otherwise (MainFrame.lua, window layout).
--------------------------------------------------------------------------
function EpsilonEnsembles.GetSetting(key)
    local settings = EpsilonEnsemblesSettings
    if type(settings) ~= "table" then return nil end
    return settings[key]
end

function EpsilonEnsembles.SetSetting(key, value)
    if type(EpsilonEnsemblesSettings) ~= "table" then
        EpsilonEnsemblesSettings = {}
    end
    EpsilonEnsemblesSettings[key] = value
end

--------------------------------------------------------------------------
-- Item sources: which item a look (ItemDisplayInfo id) was added from, kept
-- in the EpsilonEnsemblesItems SavedVariable. Every component carries its
-- display id (component.id), saved with the ensemble, so one record names
-- the item for all components of that look. A display is a look, not an
-- item: several items can share one, and the last item added names it.
--   EpsilonEnsemblesItems.byDisplay[displayId] = { itemId = number, name = string? }
-- The records are local to this WoW install: the server stores no item.
--
-- EpsilonEnsemblesSources is the older record, keyed by file id:
--   [filedataid] = { itemId = number?, name = string?, displayId = number }
-- Looks share files, so one file could only name the last item added with
-- it. It is read once, to carry its items over, and no longer written.
--------------------------------------------------------------------------

--- Pure: build the per-display records from the older per-file records.
---@param fileSources table|nil  EpsilonEnsemblesSources
---@return table  [displayId] = { itemId, name }
function EpsilonEnsembles.ConvertFileSources(fileSources)
    local byDisplay = {}
    if type(fileSources) ~= "table" then return byDisplay end
    -- Sorted, so the result does not depend on table order.
    local fileIds = {}
    for fileId in pairs(fileSources) do
        if type(fileId) == "number" then fileIds[#fileIds + 1] = fileId end
    end
    table.sort(fileIds)
    for _, fileId in ipairs(fileIds) do
        local source = fileSources[fileId]
        if type(source) == "table" and source.itemId
            and source.displayId and source.displayId ~= 0 then
            local kept = byDisplay[source.displayId]
            if not kept then
                byDisplay[source.displayId] = { itemId = source.itemId, name = source.name }
            elseif not kept.name and kept.itemId == source.itemId then
                kept.name = source.name
            end
        end
    end
    return byDisplay
end

-- Resolved at call time: SavedVariables load after this file has run.
local function itemSources()
    local store = EpsilonEnsemblesItems
    if type(store) ~= "table" or type(store.byDisplay) ~= "table" then
        store = { byDisplay = EpsilonEnsembles.ConvertFileSources(EpsilonEnsemblesSources) }
        EpsilonEnsemblesItems = store
    end
    return store.byDisplay
end

---@param displayId number|nil
---@return table|nil  { itemId, name }
function EpsilonEnsembles.GetItemSource(displayId)
    if not displayId or displayId == 0 then return nil end
    return itemSources()[displayId]
end

---@param displayId number
---@param itemId number
---@param name string|nil  the item's name when the client knows it
function EpsilonEnsembles.SetItemSource(displayId, itemId, name)
    if not displayId or displayId == 0 or not itemId or itemId == 0 then return end
    local sources = itemSources()
    local kept = sources[displayId]
    if kept and kept.itemId == itemId then
        kept.name = name or kept.name
    else
        sources[displayId] = { itemId = itemId, name = name }
    end
end

--- Item name and id for a look. The name comes from the client when it has
--- the item loaded (and is then kept for later), else from the record.
---@param displayId number|nil
---@return string|nil name, number|nil itemId, boolean loaded  loaded = the client had the name
function EpsilonEnsembles.GetItemSourceName(displayId)
    local source = EpsilonEnsembles.GetItemSource(displayId)
    if not source then return nil, nil, false end
    local name = GetItemInfo(source.itemId)
    if name then
        source.name = name
    end
    return name or source.name, source.itemId, name ~= nil
end

--------------------------------------------------------------------------
-- Shared look helpers.
--------------------------------------------------------------------------
-- InputBoxTemplate edit box -> the Epsilon Viewer's Keywords search bar art
-- (ViewerSearchbar: 19px end caps on a 512px strip).
local SEARCHBAR_TEXTURE = "Interface\\AddOns\\EpsilonLib\\Resources\\ViewerSearchbar"
function EpsilonEnsembles_UseSearchbarArt(editBox, height)
    if not editBox or editBox.BorderMiddle then return end
    for _, key in ipairs({ "Left", "Middle", "Right" }) do
        if editBox[key] then editBox[key]:Hide() end
    end
    if height then editBox:SetHeight(height) end
    editBox:SetTextInsets(6, 8, 0, 0)
    local h = height or editBox:GetHeight()
    local capTex = 19 / 512
    local capW = math.floor(19 * h / 32 + 0.5)
    local function slice(u1, u2)
        local tex = editBox:CreateTexture(nil, "BACKGROUND")
        tex:SetTexture(SEARCHBAR_TEXTURE)
        tex:SetTexCoord(u1, u2, 0, 1)
        return tex
    end
    local left, middle, right = slice(0, capTex), slice(capTex, 1 - capTex), slice(1 - capTex, 1)
    left:SetPoint("TOPLEFT")
    left:SetPoint("BOTTOMLEFT")
    left:SetWidth(capW)
    right:SetPoint("TOPRIGHT")
    right:SetPoint("BOTTOMRIGHT")
    right:SetWidth(capW)
    middle:SetPoint("TOPLEFT", left, "TOPRIGHT")
    middle:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT")
    editBox.BorderLeft, editBox.BorderMiddle, editBox.BorderRight = left, middle, right
end

-- Epsilon Always box (the Ensemble Editor table look) around a frame: gold
-- box border over an 80% black background, padded out by `pad` px.
function EpsilonEnsembles_AddAlwaysBox(target, pad, borderScale)
    if not target then return end
    pad = pad or 0
    local box = CreateFrame("Frame", nil, target:GetParent())
    box:SetPoint("TOPLEFT", target, "TOPLEFT", -pad, pad)
    box:SetPoint("BOTTOMRIGHT", target, "BOTTOMRIGHT", pad, -pad)
    box:SetFrameLevel(target:GetFrameLevel() + 1)
    box:EnableMouse(false)
    -- The background lives on the target itself (bottom-most layer), so the
    -- window's own background or inset frames can never cover it; it still
    -- spans the padded box.
    local bg = target:CreateTexture(nil, "BACKGROUND", nil, -8)
    bg:SetColorTexture(0, 0, 0, 0.8)
    bg:SetPoint("TOPLEFT", box, "TOPLEFT", 2, -2)
    bg:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -2, 2)
    box.Background = bg
    if NineSliceUtil.GetLayout("EpsilonAlwaysBoxTemplate") then
        local border = CreateFrame("Frame", nil, box, "NineSlicePanelTemplate")
        border:SetAllPoints()
        if borderScale then border:SetScale(borderScale) end
        NineSliceUtil.ApplyLayoutByName(border, "EpsilonAlwaysBoxTemplate")
        box.NineSlice = border
    end
    return box
end

function EpsilonEnsembles.HexToRGB(hex)
    hex = hex or EpsilonEnsembles.DEFAULT_ENTRY_COLOUR
    local r, g, b = hex:match("^(%x%x)(%x%x)(%x%x)$")
    if not r then return 1, 1, 1 end
    return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255
end

--------------------------------------------------------------------------
-- Epsilon Always window frame, shared by every Ensembles window.
--------------------------------------------------------------------------
local ALWAYS_LAYOUT = "EpsilonAlwaysBorderFrameTemplateNoPortrait"
local FALLBACK_LAYOUT = "EpsilonGoldBorderFrameTemplateNoPortrait"
local TITLE_COLOR = CreateColor(80 / 255, 45 / 255, 169 / 255, 0.5)

local CORNER_ATLAS_H = 512
local CORNER_TILE_H = 200
local CORNER_KEEP_ROWS = 100
local CORNER_BL_ROW = 1
local CORNER_BR_ROW = 203

function EpsilonEnsembles_CropAlwaysBottomCorners(nineSlice)
    if not nineSlice then return end
    local pieces = {
        { nineSlice.BottomLeftCorner, CORNER_BL_ROW },
        { nineSlice.BottomRightCorner, CORNER_BR_ROW },
    }
    for _, p in ipairs(pieces) do
        local tex, row = p[1], p[2]
        if tex then
            local l, _, _, _, _, _, r = tex:GetTexCoord()
            local top = (row + CORNER_TILE_H - CORNER_KEEP_ROWS) / CORNER_ATLAS_H
            local bottom = (row + CORNER_TILE_H) / CORNER_ATLAS_H
            local h = tex:GetHeight()
            tex:SetTexCoord(l, r, top, bottom)
            tex:SetHeight(h * CORNER_KEEP_ROWS / CORNER_TILE_H)
        end
    end
end

function EpsilonEnsembles_ApplyAlwaysFrame(frame, title)
    local ns = EpsilonLib and EpsilonLib.Utils and EpsilonLib.Utils.NineSlice
    local hasAlways = ns and ns.SetupEpsilonAlwaysTitleBar and NineSliceUtil.GetLayout(ALWAYS_LAYOUT)
    if not hasAlways then
        NineSliceUtil.ApplyLayoutByName(frame.NineSlice, FALLBACK_LAYOUT)
        return false
    end

    NineSliceUtil.ApplyLayoutByName(frame.NineSlice, ALWAYS_LAYOUT)
    EpsilonEnsembles_CropAlwaysBottomCorners(frame.NineSlice)

    if frame.Inset and frame.Inset.NineSlice then
        frame.Inset.NineSlice:Hide()
    end

    local close = frame.CloseButton
    if close and close:GetWidth() <= 40 then
        if ns.AddEpsilonAlwaysButtonBorders then
            ns.AddEpsilonAlwaysButtonBorders(frame.NineSlice, 1, 24)
        end
        close:ClearAllPoints()
        close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 4, 9)
        close:SetFrameLevel(frame.NineSlice:GetFrameLevel() + 2)
    end

    if frame.TitleBg then
        ns.SetupEpsilonAlwaysTitleBar(frame, TITLE_COLOR, title, false)
    end
    if frame.TitleText then
        frame.TitleText:SetDrawLayer("OVERLAY", 7)
    end
    return true
end

--------------------------------------------------------------------------
-- Bottom tabs drawn with the Epsilon Viewer's tab art. The Viewer's tabs sit
-- on top of their window; these hang below it, so the crop is flipped. The
-- label keeps one fixed position whether the tab is selected or not.
--------------------------------------------------------------------------
local TAB_ASSETS = "Interface\\AddOns\\EpsilonLib\\Resources\\"
local TAB_COORDS = { 2 / 256, 255 / 256, 1, 11 / 64 }
local TAB_TEXT_Y = 1
local TAB_TEMPLATE_PIECES = { "Left", "Middle", "Right", "LeftDisabled", "MiddleDisabled", "RightDisabled" }

-- Tab width. The tab template sizes a tab to its label whenever it shows,
-- but cuts a label longer than 88 and lets a short one shrink the tab to
-- 76, which squeezes the art. So each tab is sized again after it: the
-- label plus the template's 20 each side, and never narrower than
-- TAB_MIN_WIDTH (the Viewer's minimum for this art, 90 at 29 high, scaled
-- to these 32 high tabs).
local TAB_LABEL_PADDING = 40
local TAB_MIN_WIDTH = 100

local function fitViewerTab(tab)
    local name = tab:GetName()
    local text = tab.Text or (name and _G[name .. "Text"]) or tab:GetFontString()
    if not text then return end
    text:SetWidth(0)
    tab:SetWidth(math.max(TAB_MIN_WIDTH, math.ceil(text:GetStringWidth()) + TAB_LABEL_PADDING))
end

local function styleViewerTabs(frame)
    for i = 1, frame.numTabs or 0 do
        local tab = frame["tab" .. i] or (frame:GetName() and _G[frame:GetName() .. "Tab" .. i])
        if tab then
            local name = tab:GetName()
            for _, piece in ipairs(TAB_TEMPLATE_PIECES) do
                local tex = tab[piece] or (name and _G[name .. piece])
                if tex then tex:Hide() end
            end
            if not tab.viewerTabBg then
                tab.viewerTabBg = tab:CreateTexture(nil, "BACKGROUND")
                tab.viewerTabBg:SetAllPoints()
                tab:SetHighlightTexture(TAB_ASSETS .. "ViewerTabHighlighted", "BLEND")
                local highlight = tab:GetHighlightTexture()
                highlight:ClearAllPoints()
                highlight:SetAllPoints()
                highlight:SetTexCoord(unpack(TAB_COORDS))
                tab.selectedTextX, tab.deselectedTextX = 0, 0
                tab.selectedTextY, tab.deselectedTextY = TAB_TEXT_Y, TAB_TEXT_Y
                -- After the template's own resize on show and on a display
                -- size change.
                tab:HookScript("OnShow", fitViewerTab)
                tab:HookScript("OnEvent", fitViewerTab)
            end
            fitViewerTab(tab)
            local selected = frame.selectedTab == i
            tab.viewerTabBg:SetTexture(TAB_ASSETS .. (selected and "ViewerTabSelected" or "ViewerTabInactive"))
            tab.viewerTabBg:SetTexCoord(unpack(TAB_COORDS))
            tab:GetHighlightTexture():SetAlpha(selected and 0 or 1)
            local text = tab.Text or (name and _G[name .. "Text"]) or tab:GetFontString()
            if text then
                text:ClearAllPoints()
                text:SetPoint("CENTER", tab, "CENTER", 0, TAB_TEXT_Y)
            end
        end
    end
end

local tabHooksInstalled = false
function EpsilonEnsembles_UseViewerTabs(frame)
    frame.useViewerTabs = true
    if not tabHooksInstalled then
        tabHooksInstalled = true
        local function restyle(target)
            if target and target.useViewerTabs then styleViewerTabs(target) end
        end
        hooksecurefunc("PanelTemplates_SetTab", restyle)
        hooksecurefunc("PanelTemplates_UpdateTabs", restyle)
    end
    styleViewerTabs(frame)
end

--------------------------------------------------------------------------
-- Epsilon Viewer scrollbar for a ScrollBox list (container with
-- .scrollFrame + .scrollBar, as EpsiLib_ScrollListTemplate): the Blizzard
-- trim bar is hidden and a Viewer-style slider beside the list drives the
-- scroll box, running exactly the list's height.
--------------------------------------------------------------------------
local SCROLL_SLIDER_W, SCROLL_SLIDER_GAP, SCROLL_RANGE = 15, 5, 1000

function EpsilonEnsembles_UseViewerScrollBar(list)
    local scrollBox, oldBar = list and list.scrollFrame, list and list.scrollBar
    if not scrollBox or list.viewerSlider then return end

    if oldBar then
        oldBar:Hide()
        oldBar:HookScript("OnShow", oldBar.Hide)
    end

    local slider = CreateFrame("Slider", nil, list, "BackdropTemplate")
    slider:SetOrientation("VERTICAL")
    slider:SetWidth(SCROLL_SLIDER_W)
    slider:SetPoint("TOPLEFT", scrollBox, "TOPRIGHT", SCROLL_SLIDER_GAP, 0)
    slider:SetPoint("BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", SCROLL_SLIDER_GAP, 0)
    slider:SetBackdrop({
        bgFile = "Interface\\Buttons\\UI-SliderBar-Background",
        edgeFile = "Interface\\Buttons\\UI-SliderBar-Border",
        tile = true, tileSize = 8, edgeSize = 8,
        insets = { left = 3, right = 3, top = 6, bottom = 6 },
    })
    slider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Vertical")
    local thumb = slider:GetThumbTexture()
    if thumb then thumb:SetSize(32, 32) end
    slider:SetMinMaxValues(0, SCROLL_RANGE)
    slider:SetValueStep(1)
    slider:SetObeyStepOnDrag(true)
    slider:SetValue(0)
    slider:EnableMouseWheel(true)
    list.viewerSlider = slider

    local syncing = false
    slider:SetScript("OnValueChanged", function(_, value)
        if syncing then return end
        scrollBox:SetScrollPercentage(value / SCROLL_RANGE)
    end)
    slider:SetScript("OnMouseWheel", function(_, delta)
        if scrollBox.OnMouseWheel then scrollBox:OnMouseWheel(delta) end
    end)

    local function sync()
        local scrollable = scrollBox.HasScrollableExtent and scrollBox:HasScrollableExtent()
        slider:Show()
        if slider.SetEnabled then slider:SetEnabled(scrollable and true or false) end
        if thumb then thumb:SetDesaturated(not scrollable) thumb:SetAlpha(scrollable and 1 or 0.5) end
        syncing = true
        slider:SetValue(scrollable and (scrollBox:GetScrollPercentage() or 0) * SCROLL_RANGE or 0)
        syncing = false
    end
    for _, event in ipairs({ "OnScroll", "OnLayout", "OnSizeChanged", "OnAllowScrollChanged" }) do
        pcall(scrollBox.RegisterCallback, scrollBox, event, sync, slider)
    end
    scrollBox:HookScript("OnSizeChanged", sync)
    sync()
end
