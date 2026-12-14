-- ===========================================================================
--  Ui/AddItemWindow.lua — add item by ItemDisplayInfoID + attach point
--
--  Replaces the old ENSEMBLES_ADD_ITEM_POPUP StaticPopup. A mode dropdown
--  (Item / Advanced: Display ID) picks what the entered ID is: item entries
--  are resolved to display ids via Ensemble.GetItemDisplayInfoIDs, display
--  ids are validated directly (isDisplayId param). Result rows are labeled
--  Default Appearance / Variant N; raw ids sit in tooltips. Model rows
--  carry an M2 attach-point dropdown (curated: Common + More), texture-only
--  rows carry none (AddItem derives body sections server-side). Every row
--  has an Add button.
-- ===========================================================================

local _, EpsilonEnsembles = ...

local Ensemble         = EpsilonLib.Classes.Ensemble
local AttachmentPoints = EpsilonEnsembles.Core.AttachmentPoints
local Api              = EpsilonEnsembles.Api.EnsembleApi

-- ItemForge registers "EpsilonEnsembles" with AddonCommands already
-- (Register errors on a second registration), so reuse that registry entry.
local sendLookupCmd
if EpsilonLib and EpsilonLib.AddonCommands then
    local registration = EpsilonLib.AddonCommands.Get("EpsilonEnsembles")
    sendLookupCmd = registration and registration.SendAddonCommand
end

local resultDataProvider = CreateDataProvider()

-- Attach-point dropdown (UIUXSuggestions.md appendix): curated Common list
-- plus a "More…" expander for advanced indices. Entries not in
-- DROPDOWN_COMMON/DROPDOWN_MORE are never offered. The menu offers 5/6
-- individually plus one mirrored pair entry (Shoulders (both), stored as
-- attachPoint 6 + pairShoulder): OnAddRow mirrors 6 <-> 5 via ShoulderPair
-- for two-slot items. Individual 5/6 add a single component with the
-- matching model slot (slot 0 = left model -> attach 6, slot 1 = right
-- model -> attach 5). Native pairing (AddShouldersToCharModel): slot 0 =
-- left model at attach 6, slot 1 = right model at attach 5 — so the pair
-- base MUST be 6, never 5.
local SHOULDER_PAIR         = 6
local SHOULDER_PAIR_LABEL   = "Shoulders (both)"
local SHOULDER_MODEL_SLOT   = { [6] = 0, [5] = 1 }

-------------------------------------------------------------------------------
-- Dropdown arrow: standard WoW "expand" arrow on the right edge of a
-- combo button, so it reads as an openable menu instead of a plain
-- action button. Textures never take mouse input, so they don't block
-- the click.
-------------------------------------------------------------------------------
local function addDropdownArrow(btn)
    local arrow = btn:CreateTexture(nil, "OVERLAY")
    arrow:SetTexture("Interface\\ChatFrame\\ChatFrameExpandArrow")
    -- Square region: the arrow texture is 12x12. The 8-arg TexCoord
    -- corner order is UL, LL, UR, LR; remapping (0,1)(1,1)(0,0)(1,0)
    -- turns the texture 90° clockwise (points down instead of right).
    arrow:SetSize(12, 12)
    arrow:SetTexCoord(0, 1, 1, 1, 0, 0, 1, 0)
    arrow:SetPoint("RIGHT", -4, 0)
    btn._arrow = arrow
    return arrow
end

-- SetText re-centers the button label; re-anchor it left of the arrow
-- so label and arrow never overlap.
local function setDropdownText(btn, text)
    btn:SetText(text)
    local fs = btn:GetFontString()
    fs:ClearAllPoints()
    fs:SetPoint("RIGHT", btn._arrow, "LEFT", -2, 0)
end

local function attachPointName(data)
    -- The mirrored pair collapses 5/6 into one entry; the pre-selection must
    -- show the same label the open menu checks, not "Left Shoulder".
    if data.pairShoulder or data.attachPoint == SHOULDER_PAIR then
        return SHOULDER_PAIR_LABEL
    end
    return AttachmentPoints.GetAttachPointLabel(data.attachPoint)
end

-- Search mode options: what the entered ID refers to. The display-id mode is
-- advanced (raw db2 reference with no item entry) — named accordingly.
local MODE_OPTIONS = {
    { value = "item",    name = "Item" },
    { value = "display", name = "Advanced: Display ID" },
}

-- The API returns the default appearance first, then its variants in
-- ascending modifier order — label by role, not by raw display id
-- (UIUXSuggestions.md). Raw ids move to the row tooltip.
local function rowLabel(data)
    if data.slotCount > 0 then
        if data.variantIndex == 1 then
            return "Default Appearance"
        end
        return ("Variant %d"):format(data.variantIndex - 1)
    end
    return "Texture"
end

-------------------------------------------------------------------------------
-- Attach-point menus: Common list first, "More…" opens the advanced list at
-- the same anchor (LibScrollableDropdown:Open replaces the open menu, so the
-- toggle-close check on the row button keeps working).
-------------------------------------------------------------------------------
local function setRowAttachPoint(data, id)
    data.attachPoint = id
    if data._pointBtn then
        setDropdownText(data._pointBtn, attachPointName(data))
    end
end

local function openMoreAttachPointMenu(btn, data)
    local menuData = {}
    for _, id in ipairs(AttachmentPoints.DROPDOWN_MORE) do
        menuData[#menuData + 1] = LibScrollableDropdown:CreateButton(
            AttachmentPoints.GetAttachPointLabel(id),
            function()
                setRowAttachPoint(data, id)
                data.pairShoulder = nil
            end,
            not data.pairShoulder and id == data.attachPoint)
    end
    LibScrollableDropdown:Open(btn, menuData, "BOTTOMLEFT", "TOPLEFT", 0, 0)
end

local function openAttachPointMenu(btn, data)
    local menuData = {}
    for _, id in ipairs(AttachmentPoints.DROPDOWN_COMMON) do
        local isPair = id == SHOULDER_PAIR
        -- Pair entry is active when the mirrored pair is selected; raw 6
        -- (Left Shoulder) is active only without the pair flag.
        local checked = isPair
            and (data.pairShoulder or data.attachPoint == SHOULDER_PAIR)
            or (not isPair and id == data.attachPoint)
        menuData[#menuData + 1] = LibScrollableDropdown:CreateButton(
            isPair and SHOULDER_PAIR_LABEL or AttachmentPoints.GetAttachPointLabel(id),
            function()
                setRowAttachPoint(data, id)
                data.pairShoulder = isPair or nil
            end,
            checked)
    end
    menuData[#menuData + 1] = LibScrollableDropdown:CreateButton("More…",
        function()
            -- The dropdown closes itself after a menu-button click (it
            -- closes AFTER the callback runs), so a plain Open here is
            -- immediately torn down. Reopen on the next frame instead.
            C_Timer.After(0, function()
                openMoreAttachPointMenu(btn, data)
            end)
        end)
    LibScrollableDropdown:Open(btn, menuData, "BOTTOMLEFT", "TOPLEFT", 0, 0)
end

-------------------------------------------------------------------------------
-- Result row: label + Add button; attach-point dropdown button on model
-- rows only (pooled: toggled per data).
-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
-- Label spans from the row's left edge to whatever control follows it
-- (attach-point button on model rows, Add button on texture rows). Anchored
-- on both sides, so its width adapts and can never overlap the next control.
-------------------------------------------------------------------------------
-- Result rows: a Viewer page break across the top of every row but the
-- first; the row content sits centred in the space below it.
local RESULT_LABEL_SIZE = 14
local ROW_BREAK_H = 8
local ROW_HEIGHT = 28 + ROW_BREAK_H
local ROW_CONTENT_Y = -ROW_BREAK_H / 2
local PAGE_BREAK_TEXTURE = "Interface\\AddOns\\EpsilonLib\\Resources\\ViewerPageBreak"

local function anchorResultRowLabel(button, rightElement)
    local label = button._label
    label:ClearAllPoints()
    label:SetPoint("LEFT", 4, ROW_CONTENT_Y)
    label:SetPoint("RIGHT", rightElement, "LEFT", -6, 0)
end

local function resultRowInitializer(button, data)
    if not button._init then
        button._init = true
        -- White, a little larger than the old GameFontNormalSmall.
        button._label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        local labelFont, _, labelFlags = button._label:GetFont()
        button._label:SetFont(labelFont, RESULT_LABEL_SIZE, labelFlags)
        button._label:SetTextColor(1, 1, 1)
        button._label:SetJustifyH("LEFT")
        button._label:SetPoint("LEFT", 4, 0)

        button._pointBtn = CreateFrame("Button", nil, button, "EpsilonEnsembles_ButtonTemplate")
        button._pointBtn:SetSize(150, 22)
        addDropdownArrow(button._pointBtn)

        button._addBtn = CreateFrame("Button", nil, button, "EpsilonEnsembles_ButtonTemplate")
        button._addBtn:SetSize(55, 22)
        button._addBtn:SetPoint("RIGHT", -4, ROW_CONTENT_Y)
        button._pageBreak = button:CreateTexture(nil, "ARTWORK")
        button._pageBreak:SetTexture(PAGE_BREAK_TEXTURE)
        button._pageBreak:SetTexCoord(7 / 512, 504 / 512, 0, 1)
        button._pageBreak:SetHeight(ROW_BREAK_H)
        button._pageBreak:SetPoint("TOPLEFT")
        button._pageBreak:SetPoint("TOPRIGHT")
        button._addBtn:SetText("Add")
        -- Attach-point button sits directly left of Add; anchored to it
        -- instead of a fixed offset so it can never overlap it, regardless
        -- of the row's actual (inset) width.
        button._pointBtn:SetPoint("RIGHT", button._addBtn, "LEFT", -6, 0)

        -- Technical detail lives here, not in the label (UIUXSuggestions.md).
        button:SetScript("OnEnter", function(self)
            local d = self.rowData
            if not d then return end
            GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
            GameTooltip:SetText(("Display ID %d"):format(d.displayId))
            if d.slotCount > 0 then
                GameTooltip:AddLine(("%d model slot(s)"):format(d.slotCount), 1, 1, 1)
                GameTooltip:AddLine(AttachmentPoints.GetAttachPointLabel(d.attachPoint), 1, 1, 1)
            else
                GameTooltip:AddLine("Texture only - body sections are chosen automatically.", 1, 1, 1, true)
            end
            GameTooltip:Show()
        end)
        button:SetScript("OnLeave", GameTooltip_Hide)
    end
    button.rowData = data
    button._pageBreak:SetShown((data.variantIndex or 1) > 1)
    button._label:SetText(rowLabel(data))
    -- Rows are pooled: toggle the dropdown per data instead of recreating it.
    if data.slotCount > 0 then
        data._pointBtn = button._pointBtn
        anchorResultRowLabel(button, button._pointBtn)
        button._pointBtn:Show()
        setDropdownText(button._pointBtn, attachPointName(data))
        button._pointBtn:SetScript("OnClick", function(self)
            -- Toggle: clicking the button while its menu is open closes it
            -- (same pattern as LibScrollableDropdown:AttachToButton).
            if LibScrollableDropdown.currentParent == self then
                LibScrollableDropdown:CloseAll()
                return
            end
            openAttachPointMenu(self, data)
        end)
    else
        data._pointBtn = nil
        button._pointBtn:Hide()
        button._pointBtn:SetScript("OnClick", nil)
        anchorResultRowLabel(button, button._addBtn)
    end
    button._addBtn:SetScript("OnClick", function()
        EpsilonEnsemblesAddItemWindowMixin:OnAddRow(data)
    end)
end

-------------------------------------------------------------------------------
-- Name lookup: parse ".lookup item" reply lines
-- ("12170014 - [bow_1h_battledungeon_c_01-blue [Ranged-Right]]") and rows
-- styled after the Aura Manager search preview.
-------------------------------------------------------------------------------
local function parseLookupLine(line)
    line = line:gsub("|cff%x%x%x%x%x%x", ""):gsub("|r", "")
    -- Skip the status/footer lines ("... fetched", "Enter .lookup next");
    -- only the first result page is used.
    if line:find("fetched", 1, true) or line:find("lookup next", 1, true) then
        return nil
    end
    -- Don't anchor on the separator: server may use a non-ASCII dash.
    -- Grab the leading id, then skip to the first bracket for the name.
    local itemId = line:match("^%s*(%d+)")
    if not itemId then return nil end
    local name = line:match("^%s*%d+[^%[]*%[(.+)%]")
    return tonumber(itemId), name
end

local function lookupRowInitializer(button, data, window)
    button.rowData = data
    button.name:SetText(data.name)
    button.itemID:SetText(data.itemId)
    button.icon:SetTexture(GetItemIcon(data.itemId) or "Interface/Icons/inv_misc_questionmark")
    button:SetScript("OnClick", function(self)
        window:OnSelectLookupResult(self.rowData.itemId)
    end)
    button:SetScript("OnEnter", function(self)
        self.selectedTexture:Show()
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetItemByID(self.rowData.itemId)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function(self)
        self.selectedTexture:Hide()
        GameTooltip:Hide()
    end)
    -- Row buttons are the topmost mouse regions over themselves; wheel
    -- routing from a button to ancestor frames is unreliable on the legacy
    -- client (worked over the first row only). Attach the handler per row.
    button:EnableMouseWheel(true)
    button:SetScript("OnMouseWheel", function(_, delta)
        window:ScrollLookupDropdown(delta)
    end)
end

EpsilonEnsemblesAddItemWindowMixin = {}

function EpsilonEnsemblesAddItemWindowMixin:OnLoad()
    -- OnDragStart/OnDragStop in the XML only fire after this call;
    -- movable="true" alone is not enough (same as MainFrame).
    self:RegisterForDrag("LeftButton")
    ButtonFrameTemplate_HidePortrait(self)
    ButtonFrameTemplate_HideAttic(self)
    ButtonFrameTemplate_HideButtonBar(self)
    -- Same chrome as the main frame (Epsilon Phase Codex look).
    EpsilonEnsembles_ApplyAlwaysFrame(self, "Add Item")
    -- The X sat a few pixels too high on this window.
    if self.CloseButton and self.CloseButton:GetWidth() <= 40 then
        self.CloseButton:ClearAllPoints()
        self.CloseButton:SetPoint("TOPRIGHT", self, "TOPRIGHT", 4, 5)
    end
    EpsilonLib.Utils.NineSlice.SetBackgroundAsViewport(self, self.Bg)
    self.Inset.Bg:Hide()
    self.searchMode = MODE_OPTIONS[1].value
    addDropdownArrow(self.ModeButton)
    setDropdownText(self.ModeButton, MODE_OPTIONS[1].name)

    local view = CreateScrollBoxListLinearView()
    ScrollUtil.InitScrollBoxListWithScrollBar(
        self.ResultList.scrollFrame, self.ResultList.scrollBar, view)
    EpsilonEnsembles_UseViewerScrollBar(self.ResultList)
    view:SetElementFactory(function(factory, elementData)
        local button = factory("Button")
        resultRowInitializer(button, elementData)
    end)
    view:SetElementExtent(ROW_HEIGHT)
    -- Search bar art matching the rest of the addon, and the results in an
    -- Epsilon Always box over an 80% black background.
    EpsilonEnsembles_UseSearchbarArt(self.ItemIdEditBox, 26)
    self.ResultBox = EpsilonEnsembles_AddAlwaysBox(self.ResultList, 10, 0.7)
    view:SetDataProvider(resultDataProvider)
end

-- Center on screen on the first show only. Re-centering on every Show
-- discarded the user's dragged position, which read as "the window is not
-- movable" (To-Do bug; UIUXSuggestions.md bug list).
function EpsilonEnsemblesAddItemWindowMixin:OnShow()
    if not self.positioned then
        self:ClearAllPoints()
        self:SetPoint("CENTER", UIParent, "CENTER")
        self.positioned = true
    end
    self:UpdateLimitMessage(EpsilonEnsembles:GetCurrentEnsemble())
end

-------------------------------------------------------------------------------
-- Full ensemble: AddItem skips a model past the piece limit without an error,
-- so the message line says it. Called on show and after every change to the
-- components (RefreshComponentList); the line is cleared again once there is
-- room, unless something else has been written there since.
-- @param ens EnsembleClass|nil
-- @param added number|nil, wanted number|nil  the pieces of the look just
--        added that went in, when only some of them did
-------------------------------------------------------------------------------
function EpsilonEnsemblesAddItemWindowMixin:UpdateLimitMessage(ens, added, wanted)
    local limit = ens and Api.GetReachedPieceLimit(ens)
    if limit then
        local text = added
            and ("Only %d of %d pieces fit: this ensemble is full (%d model pieces)."):format(added, wanted, limit)
            or ("This ensemble is full (%d model pieces). Remove one to add another."):format(limit)
        self.limitText = "|cffff5959" .. text .. "|r"
        self.Message:SetText(self.limitText)
    elseif self.limitText then
        if self.Message:GetText() == self.limitText then
            self.Message:SetText("")
        end
        self.limitText = nil
    end
end

function EpsilonEnsemblesAddItemWindowMixin:OnHide()
    self.LookupDropdown:Hide()
    self.WheelShield:Hide()
end

-------------------------------------------------------------------------------
-- Mode dropdown: what the entered ID refers to (item entry vs display id).
-------------------------------------------------------------------------------
function EpsilonEnsemblesAddItemWindowMixin:OnModeClick()
    -- Toggle: clicking the button while its menu is open closes it (same
    -- pattern as LibScrollableDropdown:AttachToButton).
    if LibScrollableDropdown.currentParent == self.ModeButton then
        LibScrollableDropdown:CloseAll()
        return
    end
    local menuData = {}
    for _, opt in ipairs(MODE_OPTIONS) do
        menuData[#menuData + 1] = LibScrollableDropdown:CreateButton(opt.name, function()
            self.searchMode = opt.value
            setDropdownText(self.ModeButton, opt.name)
            self.LookupDropdown:Hide()
        end, opt.value == self.searchMode)
    end
    LibScrollableDropdown:Open(self.ModeButton, menuData, "TOPLEFT", "BOTTOMLEFT", 0, 0)
end

-------------------------------------------------------------------------------
-- Find: Item mode + non-numeric input sends ".lookup item <term>" to the
-- server and shows the matching entries in a dropdown; a clicked entry puts
-- its itemID back into the edit box and re-runs OnFind (API path below).
-- Numeric IDs resolve to display entries and fill the result list.
-------------------------------------------------------------------------------
function EpsilonEnsemblesAddItemWindowMixin:OnFind()
    local text = self.ItemIdEditBox:GetText() or ""
    local itemId = tonumber(text)
    self.LookupDropdown:Hide()

    -- Name search only runs in Item mode; other modes keep the numeric rule.
    if self.searchMode == "item" and not itemId then
        if text:match("%S") then
            self:DoLookupItem(text)
        else
            self.Message:SetText("Enter a numeric ID or an item name.")
        end
        return
    end

    if not itemId or itemId <= 0 then
        self.ItemName:SetText("")
        self.Message:SetText("Enter a numeric ID.")
        resultDataProvider:Flush()
        return
    end

    -- Display mode passes the id straight through (isDisplayId = true):
    -- the API validates the display id instead of resolving an item entry.
    local isDisplayId = self.searchMode == "display"
    local ids = Ensemble.GetItemDisplayInfoIDs(itemId, isDisplayId)
    local count = 0
    for _ in pairs(ids) do count = count + 1 end
    if count == 0 then
        self.ItemName:SetText("")
        if isDisplayId then
            self.Message:SetText(("No entry for display id %d."):format(itemId))
        else
            self.Message:SetText(("No display entries for item %d (unknown item or no active player model)."):format(itemId))
        end
        resultDataProvider:Flush()
        return
    end

    local equipLoc
    if isDisplayId then
        -- No item entry behind a raw display id: no name or equip-loc
        -- lookup (DefaultAttachPointForEquipLoc(nil) yields the body -2).
        self.ItemName:SetText(("Display %d"):format(itemId))
        self.sourceItemId = nil
    else
        self.sourceItemId = itemId
        local name = GetItemInfo(itemId)
        equipLoc = select(9, GetItemInfo(itemId))
        self.ItemName:SetText(name or ("Item %d"):format(itemId))
    end
    self.Message:SetText(("Found %d display entr%s."):format(count, count == 1 and "y" or "ies"))

    local defaultPoint = AttachmentPoints.DefaultAttachPointForEquipLoc(equipLoc)
    resultDataProvider:Flush()
    -- The API returns an ordered array: element 1 is the item's default
    -- appearance, the rest are its variants in ascending modifier order.
    -- Keep that order; don't sort. variantIndex drives the row label.
    for idx, entry in ipairs(ids) do
        -- Texture-only entries carry no attachPoint: AddItem derives the
        -- body sections server-side.
        resultDataProvider:Insert({
            displayId    = entry.itemDisplayInfoId,
            slotCount    = entry.slotCount,
            attachPoint  = entry.slotCount > 0 and defaultPoint or nil,
            variantIndex = idx,
            -- Source item for the Components tooltip (nil in display mode).
            itemId       = not isDisplayId and itemId or nil,
        })
    end
end

-------------------------------------------------------------------------------
-- Name search: ".lookup item <term>" via EpsiLib AddonCommands; the reply
-- lines arrive through the registered callback. First page only.
-------------------------------------------------------------------------------
function EpsilonEnsemblesAddItemWindowMixin:DoLookupItem(term)
    term = term:match("^%s*(.-)%s*$")
    if term == "" then return end
    self.ItemName:SetText("")
    self.Message:SetText(("Searching items for '%s'…"):format(term))
    if not sendLookupCmd then
        self.Message:SetText("EpsilonLib.AddonCommands unavailable.")
        return
    end
    sendLookupCmd("lookup item " .. term, function(success, replies)
        self:OnLookupReply(success, replies, term)
    end)
end

function EpsilonEnsemblesAddItemWindowMixin:OnLookupReply(success, replies, term)
    if not success or not replies then
        self.Message:SetText(("Item lookup for '%s' failed."):format(term))
        return
    end
    local results = {}
    local matchCount = 0
    for _, line in ipairs(replies) do
        local itemId, name = parseLookupLine(line)
        if itemId then
            matchCount = matchCount + 1
            -- Equippable filter (To-Do / UIUXSuggestions.md): GetItemInfoInstant
            -- is synchronous and reads the local db2, so every Blizzard item is
            -- judged instantly, cached or not (equipLoc = 4th return). Custom
            -- Epsilon items have no client-DB entry -> nil -> pass through
            -- (Alt 1; an async GET_ITEM_INFO_RECEIVED pass would be needed to
            -- judge those).
            local _, _, _, equipLoc = GetItemInfoInstant(itemId)
            if equipLoc == nil or equipLoc ~= "" then
                results[#results + 1] = { itemId = itemId, name = name }
            end
        end
    end
    if matchCount == 0 then
        self.Message:SetText(("No items found for '%s'."):format(term))
        return
    end
    if #results == 0 then
        self.Message:SetText(("Only non-equippable items matched '%s'."):format(term))
        return
    end
    self.Message:SetText(("Found %d item%s - click one to add it."):format(#results, #results == 1 and "" or "s"))
    self:ShowLookupResults(results)
end

function EpsilonEnsemblesAddItemWindowMixin:ShowLookupResults(results)
    local dropdown = self.LookupDropdown
    for _, row in ipairs(dropdown.rows or {}) do
        row:Hide()
    end
    dropdown.rows = {}

    local child = dropdown.scrollFrame:GetScrollChild()
    child:SetHeight(#results * 27)
    for i, data in ipairs(results) do
        local row = CreateFrame("Button", nil, child, "EpsilonEnsembles_LookupResultTemplate")
        row:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -(i - 1) * 27)
        row:SetPoint("RIGHT", child, "RIGHT")
        lookupRowInitializer(row, data, self)
        dropdown.rows[i] = row
    end
    -- 5 rows visible; more rows scroll within the same extent. The +4 lines
    -- up the dropdown box with the scroll frame's 2px top/bottom insets, so
    -- 5 rows fit without clipping and no phantom scroll range remains.
    dropdown:SetHeight(math.min(#results, 5) * 27 + 4)
    dropdown.scrollFrame:UpdateScrollChildRect()
    self:ScrollLookupDropdown(0) -- reset stale offset between searches
    dropdown:Show()
    self.WheelShield:Show()
end

function EpsilonEnsemblesAddItemWindowMixin:ScrollLookupDropdown(delta)
    -- One row per wheel tick, wheel up = delta > 0. Drive the scrollbar
    -- directly so the thumb tracks the position; the name lookup is a
    -- fallback in case the template boots without a named scrollbar.
    local sf = self.LookupDropdown.scrollFrame
    local maxScroll = sf:GetVerticalScrollRange()
    local bar = sf.ScrollBar or (sf:GetName() and _G[sf:GetName() .. "ScrollBar"])
    if bar then
        bar:SetValue(math.max(0, math.min(maxScroll, sf:GetVerticalScroll() - delta * 27)))
    else
        sf:SetVerticalScroll(math.max(0, math.min(maxScroll, sf:GetVerticalScroll() - delta * 27)))
    end
end

function EpsilonEnsemblesAddItemWindowMixin:OnSelectLookupResult(itemId)
    self.LookupDropdown:Hide()
    self.ItemIdEditBox:SetText(itemId)
    self:OnFind()
end

-------------------------------------------------------------------------------
-- Shift-click capture: the game routes shift-clicked item links from bag,
-- bank, character pane etc. into the chat edit box via the global
-- HandleModifiedItemClick. While this window's input has focus, intercept
-- instead: fill the input with the item's id and run Find. Clicking in the
-- world/bags doesn't steal keyboard focus, so HasFocus survives the click.
-------------------------------------------------------------------------------
function EpsilonEnsemblesAddItemWindowMixin:OnItemLinkShiftClick(itemId)
    self.ItemIdEditBox:SetText(itemId)
    -- Non-item links fail the match; raw numeric ids can't be distinguished
    -- here, so force Item mode (the id's own meaning).
    if self.searchMode ~= "item" then
        self.searchMode = MODE_OPTIONS[1].value
        setDropdownText(self.ModeButton, MODE_OPTIONS[1].name)
    end
    self:OnFind()
end

-------------------------------------------------------------------------------
-- Add: model entries add one component per model slot. Only the mirrored
-- pair entry (pairShoulder, attachPoint 6) mirrors — the second slot gets
-- ShoulderPair(6) = 5, so this also holds for legacy rows stored with 6 and
-- no flag. Individual shoulder points (5/6) add the matching single model
-- slot (slot 0 = left model -> 6, slot 1 = right model -> 5); other points
-- take slot 0 on attach, then the mirrored point. A display can leave slot 0
-- empty and keep its model in slot 1 (the Oribos collars), so the slots are
-- tried in order until slotCount pieces are in (Api.AddModelEntries).
-- Texture-only entries add a single call without attachPoint (server
-- derives body sections). Then refresh the component list + re-equip the
-- preview.
-------------------------------------------------------------------------------
-- Remember which item this look was added from. The components carry the
-- look's display id, so one record covers all of them. A look added by its
-- display id alone has no item and keeps whatever record it already has.
function EpsilonEnsemblesAddItemWindowMixin:RecordSource(data)
    -- Rows carry their own source item: OnAddRow is called on the mixin
    -- table (not the window instance), so window fields are not reachable.
    if data.itemId and data.displayId then
        EpsilonEnsembles.SetItemSource(data.displayId, data.itemId, (GetItemInfo(data.itemId)))
    end
end

function EpsilonEnsemblesAddItemWindowMixin:OnAddRow(data)
    local ens = EpsilonEnsembles:GetCurrentEnsemble()
    if not ens then
        self.Message:SetText("No ensemble to add to - open an ensemble first.")
        return
    end
    local before, wanted = #ens.data.modelComponents, data.slotCount
    if data.slotCount > 0 then
        -- Slot 0 on the chosen point, later slots on its mirror (only a
        -- shoulder point mirrors; every other point passes through).
        local function pointForSlot(slot)
            return slot == 0 and data.attachPoint or AttachmentPoints.ShoulderPair(data.attachPoint)
        end
        if data.pairShoulder or data.attachPoint == SHOULDER_PAIR then
            -- Mirrored pair: slot 0 at 6, slot 1 at 5.
            Api.AddModelEntries(ens, data.displayId, data.slotCount, pointForSlot)
        elseif SHOULDER_MODEL_SLOT[data.attachPoint] then
            -- Single shoulder: only the model slot matching the side.
            wanted = 1
            ens:AddItem(data.displayId, data.attachPoint, SHOULDER_MODEL_SLOT[data.attachPoint])
        else
            Api.AddModelEntries(ens, data.displayId, data.slotCount, pointForSlot)
        end
    else
        ens:AddItem(data.displayId)
    end
    self:RecordSource(data)
    EpsilonEnsembles:RefreshComponentList(ens)
    -- A look that only went in partly, such as one shoulder of a pair.
    local added = #ens.data.modelComponents - before
    local window = EpsilonEnsemblesCreateWindow and EpsilonEnsemblesCreateWindow.AddItemWindow
    if window and added > 0 and added < wanted then
        window:UpdateLimitMessage(ens, added, wanted)
    end
    EpsilonEnsembles:EquipPreview(ens)
end

function EpsilonEnsemblesAddItemWindowMixin:OnClose()
    self:Hide()
end

-------------------------------------------------------------------------------
-- Pre-hook on the global click handler: replaces HandleModifiedItemClick for
-- the interception case only; everything else falls through to the original.
-- The window reference is resolved at click time — the frame is created later
-- (EpsilonEnsemblesCreateWindow.AddItemWindow) than this file loads.
-------------------------------------------------------------------------------
local origHandleModifiedItemClick = HandleModifiedItemClick
function HandleModifiedItemClick(link, ...)
    if IsModifiedClick("CHATLINK") and link then
        local itemId = tonumber(link:match("|Hitem:(%d+):"))
        local window = EpsilonEnsemblesCreateWindow and EpsilonEnsemblesCreateWindow.AddItemWindow
        if itemId and window and window.ItemIdEditBox:HasFocus() then
            window:OnItemLinkShiftClick(itemId)
            return true
        end
    end
    return origHandleModifiedItemClick(link, ...)
end
