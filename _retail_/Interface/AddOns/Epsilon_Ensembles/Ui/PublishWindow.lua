-- ===========================================================================
--  Ui/PublishWindow.lua — publish (share) window controller
--
--  Publish button: asks for confirmation (publishing is permanent), then
--  sets the carrier item description (must succeed) and finally makes the
--  item public ("forge item set property additem anyone on"), then
--  re-queries the ensemble so the list reflects the updated carrier item.
-- ===========================================================================

local _, EpsilonEnsembles = ...

local Api       = EpsilonEnsembles.Api.EnsembleApi
local ItemForge = EpsilonEnsembles.Api.ItemForge

-- Minimal modern item link fallback (same format as ItemForge).
local minItemLink = "|cnIQ1|Hitem:%d::::::::60:250::::::::|h[%s]|h|r"

-------------------------------------------------------------------------------
-- Window dressing, called from the template OnLoad:
--  * the item description box gets a thin Epsilon Always frame (the box
--    NineSlice drawn at DESC_BORDER_SCALE) over an 80% black background, in
--    place of the InputScrollFrame's own border art;
--  * the icon gets the Viewer gold icon frame;
--  * the two Ensembles_Icon_Decoration flourishes keep the art's 2:1 ratio
--    and tuck in against either side of the icon.
-------------------------------------------------------------------------------
local DESC_BORDER_SCALE = 0.7
local DESC_BOX_PAD = 8           -- px between the scroll frame and the box edge
local DESC_BG_ALPHA = 0.8
local DECORATION_H = 58
local DECORATION_W = DECORATION_H * 2   -- source art is 128 x 64
local DECORATION_GAP = 11 / 128         -- transparent cols beside the icon end
local DECORATION_TUCK = 3               -- art end sits this far under the icon
local ICON_FRAME_RATIO = 49 / 40

-- Vertical stack, top to bottom, with STACK_GAP px between each piece:
--   name (wraps to 2 lines) / icon (gold frame) / "Item Description" /
--   description box / Publish. The window height follows the name.
local NAME_SIZE = 16
local NAME_TOP = 34              -- px below the window top (under the title bar)
local NAME_WIDTH = 280
local STACK_GAP = 6
local WINDOW_BOTTOM_PAD = 15

function EpsilonEnsemblesPublishWindow_Layout(self)
    local name, icon, label, desc = self.EnsembleNameText, self.IconButton, self.DescriptionLabel, self.Description
    if not (name and icon and label and desc) then return end
    local overhang = (icon:GetWidth() * ICON_FRAME_RATIO - icon:GetWidth()) / 2
    local decorationBelow = math.max((DECORATION_H - icon:GetHeight()) / 2 - overhang, 0)

    name:ClearAllPoints()
    name:SetPoint("TOP", self, "TOP", 0, -NAME_TOP)
    icon:ClearAllPoints()
    icon:SetPoint("TOP", name, "BOTTOM", 0, -(STACK_GAP + overhang))
    -- The icon is centred in the window, so offsets from its bottom centre
    -- line the label up with the description text's left edge.
    local belowIcon = STACK_GAP + overhang + decorationBelow
    label:ClearAllPoints()
    label:SetPoint("TOPLEFT", icon, "BOTTOM", -desc:GetWidth() / 2, -belowIcon)
    desc:ClearAllPoints()
    desc:SetPoint("TOP", icon, "BOTTOM", 0,
        -(belowIcon + label:GetStringHeight() + STACK_GAP + DESC_BOX_PAD))

    local publishH = self.SaveButton and self.SaveButton:GetHeight() or 24
    local height = NAME_TOP + name:GetStringHeight()
        + STACK_GAP + overhang + icon:GetHeight() + overhang + decorationBelow
        + STACK_GAP + label:GetStringHeight()
        + STACK_GAP + DESC_BOX_PAD + desc:GetHeight() + DESC_BOX_PAD
        + STACK_GAP * 2 + publishH + WINDOW_BOTTOM_PAD
    self:SetHeight(math.ceil(height))
end

function EpsilonEnsemblesPublishWindow_Style(self)
    -- Bigger ensemble name that wraps onto a second line when long.
    local name = self.EnsembleNameText
    if name then
        local font, _, flags = name:GetFont()
        name:SetFont(font, NAME_SIZE, flags)
        name:SetWidth(NAME_WIDTH)
        name:SetJustifyH("CENTER")
        name:SetWordWrap(true)
        if name.SetMaxLines then name:SetMaxLines(2) end
    end
    local desc = self.Description
    if desc then
        for _, key in ipairs({ "TopLeftTex", "TopRightTex", "TopTex", "BottomLeftTex",
            "BottomRightTex", "BottomTex", "LeftTex", "RightTex", "MiddleTex" }) do
            if desc[key] then desc[key]:Hide() end
        end
        -- Shared helper: background on the scroll frame itself, so the
        -- window background can never cover it.
        local box = EpsilonEnsembles_AddAlwaysBox(desc, DESC_BOX_PAD, DESC_BORDER_SCALE)
        self.DescriptionBox = box
    end

    local iconButton = self.IconButton
    if iconButton then
        local size = iconButton:GetWidth()
        local frame = iconButton:CreateTexture(nil, "OVERLAY")
        frame:SetTexture("Interface\\AddOns\\EpsilonLib\\Resources\\ViewerIconFrame")
        frame:SetSize(size * ICON_FRAME_RATIO, size * ICON_FRAME_RATIO)
        frame:SetPoint("CENTER")
        iconButton.IconFrame = frame

        local inset = DECORATION_W * DECORATION_GAP + DECORATION_TUCK
        local left, right = self.DecorationLeft, self.DecorationRight
        if left then
            left:ClearAllPoints()
            left:SetSize(DECORATION_W, DECORATION_H)
            left:SetPoint("RIGHT", iconButton, "LEFT", inset, 0)
        end
        if right then
            right:ClearAllPoints()
            right:SetSize(DECORATION_W, DECORATION_H)
            right:SetPoint("LEFT", iconButton, "RIGHT", -inset, 0)
        end
    end
end

EpsilonEnsemblesPublishWindowMixin = {}

-------------------------------------------------------------------------------
-- Prefill: heading shows the ensemble name; description from the carrier
-- item (C_Item.GetItemInfo adds itemDescription as the 18th return on
-- 12.0+ clients; older clients fall back to empty).
-------------------------------------------------------------------------------
function EpsilonEnsemblesPublishWindowMixin:OnShow()
    -- Template default (GameFontHighlightSmall) renders washed out on the
    -- Epsilon client; use the proven GossipEditor font instead.
    local editBox = self.Description.EditBox
    editBox:SetFontObject(SystemFont_Med2)
    editBox:SetTextColor(1, 1, 1)

    local ens = EpsilonEnsembles:GetCurrentEnsemble()
    if not ens then return end

    -- Name/icon on the carrier item are server-locked to the ensemble
    -- ("This property is locked: ... the ensemble's name, icon, sheath and
    -- appearance"), so they are display-only here.
    self.EnsembleNameText:SetText(ens.data.name or "")
    EpsilonEnsemblesPublishWindow_Layout(self)

    local icon = ens.data.icon
    if icon then
        self.IconButton.icon:SetTexture(icon)
    else
        self.IconButton.icon:SetTexture("Interface/Icons/inv_misc_questionmark")
    end
    self.IconButton:Disable()

    local description = ""
    local itemId = ens.data.itemId
    if itemId and itemId ~= 0 and C_Item and C_Item.GetItemInfo then
        local desc = select(18, C_Item.GetItemInfo(itemId))
        if desc and desc ~= "" then description = desc end
    end
    self.Description.EditBox:SetText(description)
end

-------------------------------------------------------------------------------
-- Icon picker (same flow as the create window). The button is disabled for
-- now (icon is server-locked) but stays wired up for when that changes.
-------------------------------------------------------------------------------
function EpsilonEnsemblesPublishWindowMixin:OnAddIcon()
    local returnFunc = function(_, _, fileID)
        if not self then return end
        self.IconFileID = fileID
        self.IconButton.icon:SetTexture(fileID)
    end
    EpsilonLibIconPicker_Open(returnFunc, true)
end

-------------------------------------------------------------------------------
-- Publish is permanent, so the button only opens the confirmation popup.
-- The actual publish chain runs from DoPublish on accept.
-------------------------------------------------------------------------------
function EpsilonEnsemblesPublishWindowMixin:OnSave()
    StaticPopup_Show("EPSILON_ENSEMBLES_CONFIRM_PUBLISH", nil, nil, self)
end

-------------------------------------------------------------------------------
-- Publish: set the description first (must succeed, it is user-editable
-- content), then make the item public, then re-query the ensemble.
-- Name/icon are server-locked to the ensemble and are not sent.
-------------------------------------------------------------------------------
function EpsilonEnsemblesPublishWindowMixin:DoPublish()
    local ens = EpsilonEnsembles:GetCurrentEnsemble()
    if not ens then
        print("|cffff0000No ensemble to publish.|r")
        return
    end
    if ens.data.ensembleId == 0 or not ens.data.itemId or ens.data.itemId == 0 then
        print("|cffff0000Save the ensemble first - it needs an ensemble item.|r")
        return
    end

    local name        = ens.data.name
    local description = self.Description.EditBox:GetText()

    local itemId = ens.data.itemId
    local _, itemLink = GetItemInfo(itemId)
    if not itemLink then
        itemLink = minItemLink:format(itemId, name or "Ensemble")
    end
    local link = " " .. itemLink .. " "

    local publish = function()
        ItemForge.SendCommandChain(
            { "forge item set property additem anyone" .. link .. "on" },
            function(success)
                if not success then
                    print("|cffff0000Publish command chain failed.|r")
                    return
                end
                self:Hide()
                -- Name/icon are derived from the carrier item; re-query so
                -- the list and stored snapshot reflect the updated item.
                Api.QueryEnsemble(ens.data.ensembleId, function(queried)
                    if queried then
                        EpsilonEnsembles.Store(queried.data)
                        EpsilonEnsembles:RefreshEnsemblesList()
                    end
                    print("Ensemble published: additem set to anyone.")
                end)
            end)
    end

    if description and description ~= "" then
        local descCommand = "f i s de" .. link .. description
        if #descCommand < 250 then
            ItemForge.SendCommandChain({ descCommand }, function(success)
                if not success then
                    print("|cffff0000Setting the description failed - publish aborted.|r")
                    return
                end
                publish()
            end)
        else
            -- AddonCommands rejects anything >= 250 bytes with a Lua error;
            -- chunked guild chat has no acks, so a failure cannot be
            -- detected and publishing continues (same trade-off the
            -- PhaseToolkit item creator makes).
            EpsilonLib.AddonCommands.SendByChat(descCommand)
            publish()
        end
    else
        publish()
    end
end

-------------------------------------------------------------------------------
-- Confirmation popup. DIALOG strata keeps it above the HIGH publish window.
-------------------------------------------------------------------------------
StaticPopupDialogs["EPSILON_ENSEMBLES_CONFIRM_PUBLISH"] = {
    text = "Publishing your ensemble makes it public. You will not be able to change anything about it afterwards.\n\nProceed?",
    button1 = "Publish",
    button2 = "Cancel",
    OnAccept = function(dialog, data)
        if data then data:DoPublish() end
    end,
    timeout = 0,
    whileDead = 1,
    hideOnEscape = 1,
    exclusive = 1,
    preferredIndex = 3,
}
