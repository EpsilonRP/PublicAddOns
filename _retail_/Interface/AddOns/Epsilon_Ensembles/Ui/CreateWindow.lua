-- ===========================================================================
--  Ui/CreateWindow.lua — create / edit window controller
--
--  Owns the component list + geoset/submesh list for the ensemble editor.
--  Every mutation (AddItem, RemoveComponent, ToggleGeoset) flushes + rebuilds
--  the component list from the API-returned ensemble data and re-equips the
--  preview.
-- ===========================================================================

local _, EpsilonEnsembles = ...

local Ensemble = EpsilonLib.Classes.Ensemble
local Api = EpsilonEnsembles.Api.EnsembleApi
local Data = EpsilonEnsembles.Core.Data
local AttachmentPoints = EpsilonEnsembles.Core.AttachmentPoints

-- ===========================================================================
--  Module state
-- ===========================================================================

local createWindow
-- Tree: item group headers at the root, their components as children.
local componentDataProvider = CreateTreeListDataProvider()
local geosetDataProvider = CreateDataProvider()
local charGeosetDataProvider = CreateTreeListDataProvider()
-- Character geoset rows as last built: [geosetId] = geoset row data (its
-- submesh rows in .submeshes), so a click can update every row of a geoset.
local charGeosetRowsById = {}
local currentEnsemble -- EnsembleClass currently being edited (single source of truth)
local componentListReady -- true after the component list's ScrollBox lazy-init
local page2ScrollBoxReady -- true after Page 2 ScrollBox lazy-init
local savedHide -- true when the next OnHide was caused by a successful save
-- Item groups of the component list as last built (see RefreshComponentList).
local componentGroups = {}
-- Collapsed item groups of the ensemble being edited: [displayId] = true.
-- The component list is rebuilt on every change, so the state lives here.
local collapsedLooks = {}
-- Item ids whose names the client was still loading when a group header
-- showed them: [itemId] = true, cleared when the name arrives.
local pendingItemNames = {}
-- Defined with the other ScrollBox dressing, below its helpers.
local ensureComponentList
-- Ends the re-check of the Toggle Geosets list. Defined with the list.
local stopGeosetRecheck

-- ===========================================================================
--  Inventory type options (Enum.InventoryType, equip-slot types only —
--  Bag/Ammo carry no slot). value = enum value passed to C_Ensemble.Save as
--  the carrier item's inventoryType. Duplicate names mirror the enum
--  (Chest/Robe, Shield/WeaponOffHand, Ranged/RangedRight).
-- ===========================================================================

local DEFAULT_INVENTORY_TYPE = 2 -- INVTYPE_NECK, matches Api.SaveEnsemble default

local INVENTORY_TYPE_OPTIONS = {
	{ value = 1, name = "Head" }, -- INVTYPE_HEAD
	{ value = 2, name = "Neck" }, -- INVTYPE_NECK
	{ value = 3, name = "Shoulder" }, -- INVTYPE_SHOULDER
	{ value = 4, name = "Shirt" }, -- INVTYPE_BODY
	{ value = 5, name = "Chest" }, -- INVTYPE_CHEST
	{ value = 6, name = "Waist" }, -- INVTYPE_WAIST
	{ value = 7, name = "Legs" }, -- INVTYPE_LEGS
	{ value = 8, name = "Feet" }, -- INVTYPE_FEET
	{ value = 9, name = "Wrist" }, -- INVTYPE_WRIST
	{ value = 10, name = "Hands" }, -- INVTYPE_HAND
	{ value = 11, name = "Finger" }, -- INVTYPE_FINGER
	{ value = 12, name = "Trinket" }, -- INVTYPE_TRINKET
	{ value = 13, name = "One-Hand" }, -- INVTYPE_WEAPON
	{ value = 14, name = "Off Hand" }, -- INVTYPE_SHIELD
	{ value = 15, name = "Ranged" }, -- INVTYPE_RANGED
	{ value = 16, name = "Back" }, -- INVTYPE_CLOAK
	{ value = 17, name = "Two-Hand" }, -- INVTYPE_2HWEAPON
	{ value = 19, name = "Tabard" }, -- INVTYPE_TABARD
	{ value = 20, name = "Chest" }, -- INVTYPE_ROBE
	{ value = 21, name = "Main Hand" }, -- INVTYPE_WEAPONMAINHAND
	{ value = 22, name = "Off Hand" }, -- INVTYPE_WEAPONOFFHAND
	{ value = 23, name = "Held In Off-hand" }, -- INVTYPE_HOLDABLE
	{ value = 25, name = "Thrown" }, -- INVTYPE_THROWN
	{ value = 26, name = "Ranged" }, -- INVTYPE_RANGEDRIGHT
}

---@param value number  inventory type enum value
---@return string|nil  display name, nil when not a selectable type
-- Type column text: left edge sits TYPE_TEXT_GAP px right of the Name / Type
-- divider. The divider's right edge is 126px in from the box's right edge and
-- a row's right edge is 36px in (list inset 6 + scroll frame inset 30).
local TYPE_TEXT_GAP = 6
local GEOSET_ROW_HEIGHT = 40 -- Toggle Geosets rows (35 + 15%)
local GEOSET_ROW_LEFT = -4   -- row left edge vs the list (the list is 10 in from the box)
local GEOSET_ROW_RIGHT = 19  -- row right edge in from the list edge: 15 slider + 4 gap
-- Toggle art spans columns 21-233 of the 256px toggle textures; cropping
-- to it lets the Toggle Geosets buttons fill the full row width.
local TOGGLE_ART_L = 21 / 256
local TOGGLE_ART_R = 233 / 256
local TYPE_TEXT_OFFSET = 126 - 36 - TYPE_TEXT_GAP
-- Component names end TYPE_TEXT_GAP px left of that divider (8px wide), so a
-- long name is cut off instead of running into the Type column.
local NAME_TEXT_RIGHT = 126 - 36 + 8 + TYPE_TEXT_GAP
local COMPONENT_ROW_HEIGHT = 35
-- Components sit under their item group's header, level with its icon.
local COMPONENT_LABEL_X = 31

local function inventoryTypeName(value)
	for _, opt in ipairs(INVENTORY_TYPE_OPTIONS) do
		if opt.value == value then
			return opt.name
		end
	end
	return nil
end

-- Type button text for an existing ensemble whose item type is not known.
local INVENTORY_TYPE_UNCHANGED_TEXT = "Unchanged"

-- Inventory type of an existing ensemble item, read from the item itself.
-- nil when the ensemble has no item yet or the client does not know the item.
local function itemInventoryType(itemId)
	if not itemId or itemId == 0 or not (C_Item and C_Item.GetItemInventoryTypeByID) then
		return nil
	end
	local ok, value = pcall(C_Item.GetItemInventoryTypeByID, itemId)
	return ok and value or nil
end

-- ===========================================================================
--  Component entry mixin
-- ===========================================================================
--  List initializers
-- ===========================================================================

--------------------------------------------------------------------------
-- Selection highlight. Selected component row renders its labels in
-- BLUE_FONT_COLOR, every other row white. Entries are matched by stable
-- identity (componentIndex + isTexture) instead of filedataid: two
-- components can share the same filedataid, and the filedataid match
-- highlighted all of them at once (To-Do bug). RefreshComponentList
-- rebuilds the entry tables, so identity must survive rebuilds — array
-- indices are stable across a plain refresh.
--------------------------------------------------------------------------
local function isEntrySelected(entry)
	local sel = createWindow and createWindow.selectedEntry
	if not sel or not entry or not entry.component or not sel.component then
		return false
	end
	return entry.isTexture == sel.isTexture
		and entry.componentIndex == sel.componentIndex
end

-- Remove button is only meaningful with a selection: keep it disabled
-- otherwise (error prevention instead of an after-the-fact message,
-- UIUXSuggestions.md).
local function updateRemoveButtonState()
	if createWindow and createWindow.RemoveComponentButton then
		createWindow.RemoveComponentButton:SetEnabled(createWindow.selectedEntry ~= nil)
	end
end

--------------------------------------------------------------------------
-- Geoset row labels, two formats:
--  * component (page 1, model geosets): "Geoset 401". An item model numbers
--    its geosets its own way, so the character geoset names (Gloves,
--    Sideburns...) would be wrong on a shoulder or helm: no name there.
--  * character (page 2): "Gloves - 401" / bare id
-- Character-geoset style ids group by floor(id/100). Unknown ids degrade to
-- the bare number; the tooltip carries the detail.
--------------------------------------------------------------------------
local function geosetLabel(id)
	local known = id >= 100 and Data.GetKnownCharacterGeosetTypeName(math.floor(id / 100))
	if known then
		return ("%s - %d"):format(known, id)
	end
	return tostring(id)
end

local function componentGeosetLabel(id)
	return ("Geoset %d"):format(id)
end

local function geosetLabelFor(entry)
	if entry.context == "component" then
		return componentGeosetLabel(entry.id)
	end
	-- Character geosets: the geoset's own name from the customization DB2s
	-- ("Sideburns: Tails") when it has one, else the group's label, in front
	-- of the number. Works for every type id, even beyond the known names
	-- table. A name too long for the row is cut short with "...", and the
	-- tooltip shows it whole.
	if entry.label then
		return ("%s - %d"):format(entry.label, entry.id)
	end
	if entry.typeLabel then
		return ("%s - %d"):format(entry.typeLabel, entry.id)
	end
	return geosetLabel(entry.id)
end

--------------------------------------------------------------------------
-- The particle switch. A model component's Toggle Geosets list starts with
-- one more toggle, "Particles", which turns the particle effects of that
-- piece off and on. The choice is part of the ensemble (see
-- Data.PARTICLES_GEOSET_ID) and is saved with it. Needs
-- C_Ensemble.SetParticles: with a DLL, or an EpsilonLib, that does not have
-- it the list shows no such row.
--------------------------------------------------------------------------
local PARTICLES_ROW_LABEL = "Particles"
local PARTICLES_ROW_TOOLTIP = "Turns the particle effects of this piece, such as sparks or smoke, on or off."

local function particleSwitchAvailable()
	return Ensemble.CanSetParticles ~= nil and Ensemble.CanSetParticles()
end

-- The switch only acts on the particle emitters of the piece's own model, so
-- its row is left off a piece whose model has none. That needs a DLL that
-- can tell (C_Ensemble.GetModelParticleEmitterCount) and an EpsilonLib that
-- can ask; without either the row is on every 3D piece, as before.
local function modelParticlesKnowable()
	return Ensemble.CanGetModelParticles ~= nil and Ensemble.ModelHasParticles ~= nil
		and Ensemble.CanGetModelParticles()
end

-- true, false, or nil while the DLL has not seen the piece's model loaded
-- (and when it cannot tell at all).
local function modelHasParticles(comp)
	if modelParticlesKnowable() then
		return Ensemble.ModelHasParticles(comp)
	end
	return nil
end

-- Whether the piece's list starts with the particle switch (Data.ShowParticleSwitch).
local function showParticleSwitch(comp)
	return Data.ShowParticleSwitch(comp, particleSwitchAvailable(), modelParticlesKnowable(), modelHasParticles(comp))
end

--------------------------------------------------------------------------
-- The light switch, the same way: one more toggle, "Lights", below
-- "Particles", which turns the lights of the piece's own model off and on,
-- such as the glow a wand throws around it (see Data.LIGHTS_GEOSET_ID).
-- Needs C_Ensemble.SetLights, and the row is left off a piece whose model
-- has no lights once the DLL can tell (C_Ensemble.GetModelLightCount).
--------------------------------------------------------------------------
-- One table, not six locals: this file's main chunk is close to Lua's
-- limit of 200 locals.
local lightSwitch = {
	LABEL = "Lights",
	TOOLTIP = "Turns the lights of this piece, such as the glow around a wand or a lantern, on or off.",
}

function lightSwitch.available()
	return Ensemble.CanSetLights ~= nil and Ensemble.CanSetLights()
end

function lightSwitch.knowable()
	return Ensemble.CanGetModelLights ~= nil and Ensemble.ModelHasLights ~= nil
		and Ensemble.CanGetModelLights()
end

-- true, false, or nil while the DLL has not seen the piece's model loaded
-- (and when it cannot tell at all).
function lightSwitch.modelHasLights(comp)
	if lightSwitch.knowable() then
		return Ensemble.ModelHasLights(comp)
	end
	return nil
end

-- Whether the piece's list has the light switch (Data.ShowLightSwitch).
function lightSwitch.shown(comp)
	return Data.ShowLightSwitch(comp, lightSwitch.available(), lightSwitch.knowable(), lightSwitch.modelHasLights(comp))
end

-- Whether the piece's geosets, or its particle or light answer, are still on their way (Data.GeosetListAwaited).
local function geosetListAwaited(comp)
	return Data.GeosetListAwaited(comp, particleSwitchAvailable(), modelParticlesKnowable(), modelHasParticles(comp),
		lightSwitch.available(), lightSwitch.knowable(), lightSwitch.modelHasLights(comp))
end

-- Character geoset ids from here up are barber shop models (collection
-- pieces): the DLL's CHARACTER_COLLECTION_ID_BASE plus the
-- ChrCustomizationSkinnedModel row id.
local CHARACTER_COLLECTION_ID_BASE = 50000

-- Whether the character itself shows a geoset (or one of its submeshes),
-- without this ensemble: the catalog read off the preview. A piece listed
-- more than once is shown when any of its entries is.
local function characterOwnState(geosetId, submeshId)
	local shown = false
	for _, geo in ipairs(createWindow and createWindow.charGeosetCatalog or {}) do
		if geo.id == geosetId then
			if submeshId then
				for _, sub in ipairs(geo.submeshes or {}) do
					if sub.id == submeshId and sub.active then
						shown = true
					end
				end
			elseif geo.active then
				shown = true
			end
		end
	end
	return shown
end

-- A barber shop piece's row shows what the game wears: of the pieces of
-- one option this ensemble turns on, only the worn one is on
-- (Data.IsBarberPieceShown). notWorn marks a piece this ensemble turns on
-- that is not the one worn.
local function showWornBarberPiece(row, worn)
	if row.kind ~= "geoset" or row.geosetId < CHARACTER_COLLECTION_ID_BASE then
		return
	end
	local labels = createWindow and createWindow.charGeosetLabels
	local shown = Data.IsBarberPieceShown(row.geosetId, row.active, row.overridden, worn, labels)
	row.notWorn = (row.overridden and row.active and not shown) or nil
	row.active = shown
end

-- What a click on a character geoset row does. "back": a barber shop model
-- this ensemble puts on goes back to the character's own. "toggle": hide or
-- show it.
local function charGeosetClickAction(entry)
	if entry.kind == "geoset" and entry.geosetId >= CHARACTER_COLLECTION_ID_BASE and entry.active and entry.overridden then
		if Ensemble.CanClearCharacterGeoset and Ensemble.CanClearCharacterGeoset() then
			return "back"
		end
	end
	return "toggle"
end

-- Rows this ensemble sets get the reset arrow in their bar (needs the DLL's
-- C_Ensemble.ClearCharacterGeoset).
local function showsCharGeosetReset(entry)
	return entry.overridden and Ensemble.CanClearCharacterGeoset and Ensemble.CanClearCharacterGeoset() or false
end

local function shownWord(shown)
	if shown then
		return GREEN_FONT_COLOR:WrapTextInColorCode("shown")
	end
	return RED_FONT_COLOR:WrapTextInColorCode("hidden")
end

-- Character geoset rows: who decides the row (the character or this
-- ensemble), what a click does, and what the reset arrow goes back to.
local function addCharGeosetStateLines(entry)
	if entry.notWorn then
		GameTooltip:AddLine("Turned on by this ensemble, but another piece of this option is worn. Only one per option shows.", 1, 1, 1, true)
	elseif entry.overridden then
		GameTooltip:AddLine(("Set by this ensemble: %s."):format(shownWord(entry.active)), 1, 1, 1, true)
	else
		GameTooltip:AddLine(("From the character: %s."):format(shownWord(entry.active)), 1, 1, 1, true)
	end
	local action = charGeosetClickAction(entry)
	if action == "back" then
		GameTooltip:AddLine(("Click: back to the character's own %s."):format(entry.typeLabel or "piece"), nil, nil, nil, true)
	elseif entry.kind == "geoset" and entry.geosetId >= CHARACTER_COLLECTION_ID_BASE and not entry.active then
		GameTooltip:AddLine("Click: wear this one instead.", nil, nil, nil, true)
	else
		GameTooltip:AddLine(entry.active and "Click: hide it." or "Click: show it.", nil, nil, nil, true)
	end
	if showsCharGeosetReset(entry) then
		local own = characterOwnState(entry.geosetId, entry.kind == "submesh" and entry.submeshId or nil)
		local withSubmeshes = false
		for _, sub in ipairs(entry.kind == "geoset" and entry.submeshes or {}) do
			if sub.overridden then
				withSubmeshes = true
			end
		end
		GameTooltip:AddLine(("The arrow in the bar: back to the character's (%s)%s."):format(
			shownWord(own), withSubmeshes and ", submeshes too" or ""), nil, nil, nil, true)
	end
end

-- Geoset row tooltip: raw id + a one-sentence explanation.
local function geosetRowTooltip(owner, entry)
	if entry and (entry.kind == "particles" or entry.kind == "lights") then
		local lights = entry.kind == "lights"
		GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
		GameTooltip:SetText(lights and lightSwitch.LABEL or PARTICLES_ROW_LABEL)
		GameTooltip:AddLine(lights and lightSwitch.TOOLTIP or PARTICLES_ROW_TOOLTIP, nil, nil, nil, true)
		GameTooltip:Show()
		return
	end
	-- Rows are pooled across lists (component / character-geoset views);
	-- only geoset and submesh entries get a tooltip here. Headers (and
	-- anything recycled in from another pool) fall through.
	if not entry or (entry.kind ~= "geoset" and entry.kind ~= "submesh") then
		return
	end
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	if entry.kind == "submesh" then
		GameTooltip:SetText(("Submesh %d"):format(entry.id))
		GameTooltip:AddLine("A sub-part of a geoset that can be toggled separately.", nil, nil, nil, true)
		if entry.context == "character" then
			addCharGeosetStateLines(entry)
		end
	else
		GameTooltip:SetText(geosetLabelFor(entry))
		GameTooltip:AddLine(("Raw ID: %d"):format(entry.id), 1, 1, 1)
		GameTooltip:AddLine("Geosets turn parts of the model on or off.", nil, nil, nil, true)
		if entry.context == "character" then
			addCharGeosetStateLines(entry)
		end
		-- Other customization choices that show the same piece (DB2 names).
		if entry.uses and #entry.uses > 1 then
			GameTooltip:AddLine("Also shown by:", nil, nil, nil, true)
			for i = 2, math.min(#entry.uses, 8) do
				GameTooltip:AddLine(Data.FormatCharacterGeosetLabel(entry.uses[i]), 1, 1, 1, true)
			end
			if #entry.uses > 8 then
				GameTooltip:AddLine(("and %d more"):format(#entry.uses - 8), nil, nil, nil, true)
			end
		end
	end
	GameTooltip:Show()
end

local function setComponentEntryColor(button, selected)
	if not button.ArmorName or not button.Type then
		return
	end
	if selected then
		button.ArmorName:SetTextColor(BLUE_FONT_COLOR:GetRGB())
		button.Type:SetTextColor(BLUE_FONT_COLOR:GetRGB())
	else
		button.ArmorName:SetTextColor(1, 1, 1)
		button.Type:SetTextColor(1, 1, 1)
	end
end

-- Recolor every acquired component-list row from the current selection.
local function updateComponentListColors()
	if not createWindow or not createWindow.Page1 then
		return
	end
	local scrollBox = createWindow.Page1.ComponentBox.List.scrollFrame
	if not scrollBox or not scrollBox.ForEachFrame then
		return
	end
	-- ForEachFrame callback is (frame, index); EnumerateFrames' iterator
	-- yields (index, frame) — binding a single loop var there hands back
	-- the numeric index, not the frame.
	scrollBox:ForEachFrame(function(button)
		setComponentEntryColor(button, isEntrySelected(button.entry))
	end)
end

-- Item group headers come from the same row pool as the component rows.
-- Their handlers are defined below, with the expand arrow helpers they use.
local toggleComponentGroup, showComponentGroupTooltip, hideComponentGroupVisuals
local hideComponentMoveButtons

-- Create a component list row's texts and scripts once. The scripts serve
-- both kinds of row: a header carries button.group, a component row
-- button.entry.
local function ensureComponentRow(button)
	if button._mode then
		-- Cross-pool recycle from character-geoset view; force full re-init
		-- Clean up old visuals from previous life before recreating
		if button.ArmorName then
			button.ArmorName:SetText("")
		end
		if button.Type then
			button.Type:SetText("")
		end
		if button._headerLabel then
			button._headerLabel:SetText("")
		end
		if button._headerBg then
			button._headerBg:SetTexture(nil)
		end
		button._init = nil
		button._mode = nil
	end
	if not button._init then
		button._init = true
		button.ArmorName = button:CreateFontString(nil, "OVERLAY", "EpsilonEnsemblesTableFont")
		-- Indented under the item group's header and kept clear of the
		-- Type column: a name too long for the space is cut off, the
		-- tooltip shows it in full.
		button.ArmorName:SetPoint("LEFT", button, "LEFT", COMPONENT_LABEL_X, 0)
		button.ArmorName:SetPoint("RIGHT", button, "RIGHT", -NAME_TEXT_RIGHT, 0)
		button.ArmorName:SetJustifyH("LEFT")
		button.ArmorName:SetWordWrap(false)
		button.Type = button:CreateFontString(nil, "OVERLAY", "EpsilonEnsemblesTableFont")
		-- Left-aligned, starting just right of the Name / Type divider.
		button.Type:SetPoint("LEFT", button, "RIGHT", -TYPE_TEXT_OFFSET, 0)
		button.Type:SetJustifyH("LEFT")
		button:SetScript("OnClick", function(self)
			if self.group then
				toggleComponentGroup(self)
				return
			end
			if not self.entry then
				return
			end
			EpsilonEnsembles:SelectComponent(self.entry)
		end)
		-- Technical detail on hover, not in the label (UIUXSuggestions.md):
		-- filedataID, raw M2 attach-point name + index, geoset count.
		button:SetScript("OnEnter", function(self)
			if self.group then
				showComponentGroupTooltip(self)
				return
			end
			local e = self.entry
			if not e or not e.component then
				return
			end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(e.label)
			GameTooltip:AddLine(("File ID: %d"):format(e.component.filedataid), 1, 1, 1)
			-- Where the component came from: its look (the display id saved
			-- with it), and the item when this install has a record of it.
			local displayId = e.component.id
			local itemName, itemId = EpsilonEnsembles.GetItemSourceName(displayId)
			if itemId then
				GameTooltip:AddLine(("From item: %s (%d)"):format(itemName or "?", itemId), 1, 0.82, 0)
			elseif displayId and displayId ~= 0 then
				GameTooltip:AddLine(("From display ID: %d"):format(displayId), 1, 0.82, 0)
			end
			if e.isModel then
				GameTooltip:AddLine(("Attach point: %s (%d)"):format(
					AttachmentPoints.GetAttachPointName(e.component.attachmentId),
					e.component.attachmentId), 1, 1, 1)
				-- The particle and light switches sit in the geosets list and are no geosets.
				GameTooltip:AddLine(("Geosets: %d"):format(Data.CountComponentGeosets(e.component)), 1, 1, 1)
			else
				GameTooltip:AddLine(("Body section: %s (%d)"):format(
					AttachmentPoints.GetSectionName(e.component.sectionId),
					e.component.sectionId), 1, 1, 1)
			end
			GameTooltip:Show()
		end)
		button:SetScript("OnLeave", GameTooltip_Hide)
	end
end

--------------------------------------------------------------------------
-- Component pictures. Every component row starts with a small slot: a
-- texture row shows the piece's own texture in it, a model row the tag
-- "3D". A texture component stores a material id, not a file; the file
-- comes from the DLL (Ensemble.GetTextureFileID). A client whose DLL
-- cannot give it keeps the plain rows.
--------------------------------------------------------------------------
local THUMB_WIDTH = 38
local THUMB_HEIGHT = 19
local THUMB_NAME_GAP = 11 -- px between the slot and the component's name
-- Body sections whose textures are four times as wide as they are tall
-- (hands, lower torso and feet in CharComponentTextureSections); the others
-- are twice as wide, like the slot.
local WIDE_TEXTURE_SECTIONS = { [2] = true, [4] = true, [7] = true }
-- The cloak's texture is a file of its own, as a rule twice as tall as it is
-- wide: the slot shows the band across its middle.
local CLOAK_TEXTURE_SECTION = 9

local function componentPicturesAvailable()
	return Ensemble.CanGetTextureFileID ~= nil and Ensemble.CanGetTextureFileID()
end

local function ensureComponentThumb(button)
	if button._thumbFill then
		return
	end
	-- A dark slot with a one pixel edge: gold on a texture row, blue on a
	-- model row.
	button._thumbEdge = button:CreateTexture(nil, "BACKGROUND")
	button._thumbEdge:SetDrawLayer("BACKGROUND", 1)
	button._thumbEdge:SetSize(THUMB_WIDTH + 2, THUMB_HEIGHT + 2)
	button._thumbEdge:SetPoint("LEFT", button, "LEFT", COMPONENT_LABEL_X - 1, 0)
	button._thumbFill = button:CreateTexture(nil, "BACKGROUND")
	button._thumbFill:SetDrawLayer("BACKGROUND", 2)
	button._thumbFill:SetSize(THUMB_WIDTH, THUMB_HEIGHT)
	button._thumbFill:SetPoint("CENTER", button._thumbEdge, "CENTER")
	button._thumbFill:SetColorTexture(0.08, 0.08, 0.12)
	button._thumbTex = button:CreateTexture(nil, "ARTWORK")
	button._thumbTex:SetPoint("CENTER", button._thumbFill, "CENTER")
	button._thumbTag = button:CreateFontString(nil, "OVERLAY", "EpsilonEnsemblesTableFont")
	local font, _, flags = button._thumbTag:GetFont()
	button._thumbTag:SetFont(font, 11, flags)
	button._thumbTag:SetPoint("CENTER", button._thumbFill, "CENTER")
	button._thumbTag:SetTextColor(0.6, 0.81, 0.96)
	button._thumbTag:SetText("3D")
end

local function hideComponentThumb(button)
	if not button._thumbFill then
		return
	end
	button._thumbEdge:Hide()
	button._thumbFill:Hide()
	button._thumbTex:Hide()
	button._thumbTag:Hide()
end

-- Draw a component row's slot and start its name after it.
local function updateComponentThumb(button, data)
	if not componentPicturesAvailable() then
		hideComponentThumb(button)
		button.ArmorName:SetPoint("LEFT", button, "LEFT", COMPONENT_LABEL_X, 0)
		return
	end
	ensureComponentThumb(button)
	button._thumbEdge:Show()
	button._thumbFill:Show()
	button.ArmorName:SetPoint("LEFT", button, "LEFT", COMPONENT_LABEL_X + THUMB_WIDTH + THUMB_NAME_GAP, 0)
	if data.isModel then
		button._thumbEdge:SetColorTexture(0.03, 0.5, 0.66)
		button._thumbTex:Hide()
		button._thumbTag:Show()
		return
	end
	button._thumbEdge:SetColorTexture(0.56, 0.47, 0.19)
	button._thumbTag:Hide()
	-- A texture the client cannot resolve leaves the slot empty.
	local fileId = Ensemble.GetTextureFileID(data.component)
	if not fileId then
		button._thumbTex:Hide()
		return
	end
	local sectionId = data.component.sectionId
	button._thumbTex:SetSize(THUMB_WIDTH, WIDE_TEXTURE_SECTIONS[sectionId] and THUMB_HEIGHT / 2 or THUMB_HEIGHT)
	if sectionId == CLOAK_TEXTURE_SECTION then
		button._thumbTex:SetTexCoord(0, 1, 0.375, 0.625)
	else
		button._thumbTex:SetTexCoord(0, 1, 0, 1)
	end
	button._thumbTex:SetTexture(fileId)
	button._thumbTex:Show()
end

local function componentEntryInitializer(button, data)
	-- Only item group headers show an expand arrow; hide one left on a
	-- recycled row (and a character geoset row's reset arrow).
	if button._expandBtn then
		button._expandBtn:Hide()
	end
	if button._resetBtn then
		button._resetBtn:Hide()
	end
	ensureComponentRow(button)
	hideComponentGroupVisuals(button)
	hideComponentMoveButtons(button)
	button.group = nil
	button.groupNode = nil
	button.ArmorName:SetText(data.label)
	button.Type:SetText(data.isModel and "Model" or "Texture")
	button.entry = data
	updateComponentThumb(button, data)
	setComponentEntryColor(button, isEntrySelected(data))
	EpsilonEnsembles.DebugLog(("component row rendered: %s"):format(data.label))
end

local function geosetEntryInitializer(button, data)
	-- This list never shows expand or reset arrows; hide any recycled from
	-- the character-geoset tree view
	if button._expandBtn then
		button._expandBtn:Hide()
	end
	if button._resetBtn then
		button._resetBtn:Hide()
	end
	if not button._init then
		button._init = true
		-- Toggle textures (same as EpsiLib_GeosetCheckButtonTemplate)
		local nt = button:CreateTexture(nil, "BACKGROUND")
		nt:SetTexture("Interface\\AddOns\\EpsilonLib\\Resources\\EpsiLib_Toggle_Off.blp")
		nt:SetTexCoord(TOGGLE_ART_L, TOGGLE_ART_R, 0.1, 0.9)
		nt:SetAllPoints()
		button:SetNormalTexture(nt)

		local ct = button:CreateTexture(nil, "BACKGROUND")
		ct:SetTexture("Interface\\AddOns\\EpsilonLib\\Resources\\EpsiLib_Toggle_On.blp")
		ct:SetTexCoord(TOGGLE_ART_L, TOGGLE_ART_R, 0.1, 0.9)
		ct:SetAllPoints()
		button:SetCheckedTexture(ct)

		local label = button:CreateFontString(nil, "OVERLAY", "EpsilonEnsemblesTableFont")
		button.Text = label
		-- Creation default; re-anchored per row in the initializer body.
		label:SetPoint("CENTER")

		button:SetScript("OnClick", function(self)
			local entry = self.entry
			if not entry then
				return
			end
			local ens = currentEnsemble
			if not ens then
				return
			end

			if entry.context == "character" then
				local actor = EpsilonEnsembles:GetPreviewActor()
				if entry.kind == "geoset" then
					ens:ToggleCharacterGeoset(entry.geosetId, actor)
				else
					ens:ToggleCharacterSubmesh(entry.geosetId, entry.submeshId, actor)
				end
				EpsilonEnsembles:RefreshCreateCharacterGeosets(ens, createWindow.charGeosetCatalog)
			else
				if entry.kind == "particles" then
					-- A click flips what the row shows.
					ens:SetParticles(entry.componentIndex, not entry.active)
				elseif entry.kind == "lights" then
					ens:SetLights(entry.componentIndex, not entry.active)
				elseif entry.kind == "geoset" then
					ens:ToggleGeoset(entry.componentIndex, entry.geosetIndex)
				else
					ens:ToggleSubmesh(entry.componentIndex, entry.geosetIndex, entry.submeshIndex)
				end
				EpsilonEnsembles:RefreshGeosetList()
			end
			EpsilonEnsembles:EquipPreview(ens)
		end)
	end
	button.entry = data
	button:SetChecked(data.active)
	button:SetScript("OnEnter", function(self)
		geosetRowTooltip(self, self.entry)
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	-- Re-anchor per row: pooled buttons come back with the label's previous
	-- anchor still set (a second LEFT anchor pushed the text out of the
	-- button). Offset 30 clears the toggle art, matching the char-geoset
	-- rows and the header label column.
	button.Text:ClearAllPoints()
	button.Text:SetPoint("CENTER")
	button.Text:SetJustifyH("CENTER")
	if data.kind == "particles" then
		button.Text:SetText(PARTICLES_ROW_LABEL)
	elseif data.kind == "lights" then
		button.Text:SetText(lightSwitch.LABEL)
	elseif data.kind == "submesh" then
		button.Text:SetText("Submesh " .. tostring(data.id))
	else
		button.Text:SetText(componentGeosetLabel(data.id))
	end
end

--------------------------------------------------------------------------
-- Character geosets list: tree view. Headers are root nodes, geosets are
-- children of headers, submeshes are children of geosets. Header + geoset
-- nodes are collapsible (dedicated expand button on the left, independent
-- of the active-toggle checkbox click).
--------------------------------------------------------------------------
-- The source texture points DOWN (EpsiIndexButtonDropDown is a dropdown
-- chevron; verified by decoding the BLP). The tree displays it pointing
-- RIGHT when collapsed and DOWN when expanded. Orientation is controlled
-- via texcoords only — Texture:SetRotation() is never used here because it
-- scales the texture by 2^-0.5. 8-arg SetTexCoord vertex order: UL, LL, UR,
-- LR.
local function setArrowTexCoord(tex, collapsed)
	if collapsed then
		-- 90° CCW of the source: down-pointing chevron displays pointing right
		tex:SetTexCoord(1, 0, 0, 0, 1, 1, 0, 1)
	else
		-- Identity texcoords: unrotated source points down
		tex:SetTexCoord(0, 0, 0, 1, 1, 0, 1, 1)
	end
end

local function ensureExpandButton(button)
	if button._expandBtn then
		return
	end
	local btn = CreateFrame("Button", nil, button)
	btn:SetSize(24, 24)
	btn:SetPoint("LEFT", 2, 0)
	local tex = btn:CreateTexture(nil, "ARTWORK")
	tex:SetAllPoints()
	tex:SetTexture("Interface\\AddOns\\Epsilon_Ensembles\\Assets\\EpsiIndexButtonDropDown.blp")
	-- Created in the rest orientation: arrow points right (collapsed state)
	setArrowTexCoord(tex, true)
	btn.texture = tex
	button._expandBtn = btn
end

-- Collapsed = right, expanded = down. Called from the initializers AND the
-- click handlers: the tree view may recycle rows without re-running
-- initializers on collapse, so the texcoords must be reset there directly.
local function updateExpandButton(button, collapsed)
	if not button._expandBtn then
		return
	end
	setArrowTexCoord(button._expandBtn.texture, collapsed)
end

-- Rows the character decides (nothing from this ensemble) are faded but keep
-- their red/green toggle colouring; rows this ensemble sets are drawn at
-- full brightness with gold text. The legend on the title line says which
-- is which.
local CHAR_GEOSET_FADE_ALPHA = 0.45

local function applyCharGeosetFade(button, overridden)
	local alpha = overridden and 1 or CHAR_GEOSET_FADE_ALPHA
	local nt = button:GetNormalTexture()
	if nt then
		nt:SetAlpha(alpha)
	end
	local ct = button:GetCheckedTexture()
	if ct then
		ct:SetAlpha(alpha)
	end
	if button.Text then
		button.Text:SetAlpha(alpha)
		if overridden then
			button.Text:SetTextColor(NORMAL_FONT_COLOR:GetRGB())
		else
			button.Text:SetTextColor(1, 1, 1)
		end
	end
	if button._expandBtn then
		button._expandBtn:SetAlpha(alpha)
	end
end

-- Character Geosets section dividers: the Viewer's page break drawn across
-- the top of every section header except the first. Header rows are taller
-- by PAGE_BREAK_H so the divider gets its own strip above the header text.
local PAGE_BREAK_TEXTURE = "Interface\\AddOns\\EpsilonLib\\Resources\\ViewerPageBreak"
local PAGE_BREAK_H = 12
local CHAR_ROW_HEIGHT = 35
local CHAR_SECTION_FONT_SIZE = 14 -- section names (Head / Hair ...); the heading is 16
local CHAR_LEGEND_FONT_SIZE = 12  -- legend captions on the heading's line
local CHAR_LEGEND_SAMPLE_W = 30   -- legend bars: small copies of a row's toggle
local CHAR_LEGEND_SAMPLE_H = 14

local function isFirstSection(node)
	local parent = node and node.parent
	local siblings = parent and parent.nodes
	return not siblings or siblings[1] == node
end

local function charGeosetRowExtent(_, node)
	local data = node and node.GetData and node:GetData()
	if data and data.kind == "header" and not isFirstSection(node) then
		return CHAR_ROW_HEIGHT + PAGE_BREAK_H
	end
	return CHAR_ROW_HEIGHT
end

--------------------------------------------------------------------------
-- Item groups (component list). The list is a tree: one header per look
-- (the display id every component carries), with that look's components
-- under it. A header shows the item the look was added from when this
-- install has a record of it (EpsilonEnsembles.GetItemSource), else the
-- display id. Headers look like the Character Geosets section headers.
--------------------------------------------------------------------------
local GROUP_ICON_SIZE = 24
local GROUP_ICON_X = 31    -- right of the expand arrow (2 + 24 wide + 5)
local GROUP_LABEL_GAP = 9  -- px between the icon and the name
local UNKNOWN_ITEM_ICON = "Interface/Icons/inv_misc_questionmark"

-- Headers after the first are taller by the page break above them.
local function componentRowExtent(_, node)
	local data = node and node.GetData and node:GetData()
	if data and data.kind == "group" and not isFirstSection(node) then
		return COMPONENT_ROW_HEIGHT + PAGE_BREAK_H
	end
	return COMPONENT_ROW_HEIGHT
end

-- Header text and icon for a look. An item whose name the client is still
-- loading is noted, so the header is redrawn when the name arrives.
local function componentGroupTitle(displayId)
	local name, itemId, loaded = EpsilonEnsembles.GetItemSourceName(displayId)
	if not itemId then
		if not displayId or displayId == 0 then
			return "Other components", UNKNOWN_ITEM_ICON
		end
		return ("Display %d"):format(displayId), UNKNOWN_ITEM_ICON
	end
	if not loaded then
		pendingItemNames[itemId] = true
	end
	return name or ("Item %d"):format(itemId), GetItemIcon(itemId) or UNKNOWN_ITEM_ICON
end

function hideComponentGroupVisuals(button)
	if not button._groupLabel then
		return
	end
	button._groupBg:Hide()
	button._groupBreak:Hide()
	button._groupIcon:Hide()
	button._groupIconFrame:Hide()
	button._groupLabel:Hide()
end

-- Collapse or expand a group. The state is kept per look, because the list
-- is rebuilt on every change. A selected component must stay visible, so
-- collapsing its group clears the selection.
function toggleComponentGroup(button)
	local node, group = button.groupNode, button.group
	if not node or not group then
		return
	end
	node:ToggleCollapsed()
	local collapsed = node:IsCollapsed() and true or false
	collapsedLooks[group.displayId] = collapsed or nil
	updateExpandButton(button, collapsed)
	local sel = createWindow and createWindow.selectedEntry
	if collapsed and sel and sel.displayId == group.displayId then
		createWindow.selectedEntry = nil
		updateRemoveButtonState()
		geosetDataProvider:Flush()
		stopGeosetRecheck()
	end
end

function showComponentGroupTooltip(button)
	local group = button.group
	if not group then
		return
	end
	GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
	local name, itemId = EpsilonEnsembles.GetItemSourceName(group.displayId)
	if itemId then
		GameTooltip:SetText(name or ("Item %d"):format(itemId))
		GameTooltip:AddLine(("Item ID: %d"):format(itemId), 1, 1, 1)
		GameTooltip:AddLine(("Display ID: %d"):format(group.displayId), 1, 1, 1)
	elseif group.displayId ~= 0 then
		GameTooltip:SetText(("Display %d"):format(group.displayId))
		GameTooltip:AddLine("The item this look was added from is not known on this computer.", nil, nil, nil, true)
	else
		GameTooltip:SetText("Other components")
		GameTooltip:AddLine("These components carry no display ID.", nil, nil, nil, true)
	end
	GameTooltip:AddLine(("Components: %d"):format(#group.entries), 1, 1, 1)
	GameTooltip:Show()
end

--------------------------------------------------------------------------
-- Moving an item group. The groups with textures are listed top layer
-- first: an item higher in the list is worn over the ones below it
-- (Data.BuildComponentGroups). Two arrows in the header's Type column move
-- a group a place among them: up the list is worn over one more item, down
-- the list under one more. The game paints an ensemble's textures in the
-- order they are stored, a later one over an earlier one on the same body
-- section, so a move up stores the group's textures a step later. Needs
-- C_Ensemble.SetTextureOrder; with a DLL that does not have it the headers
-- show no arrows.
--------------------------------------------------------------------------
local MOVE_ARROW_SIZE = 18
local MOVE_ARROW_GAP = 2
local MOVE_ARROW_OFF_ALPHA = 0.3 -- an arrow that cannot move the group further

local function componentOrderAvailable()
	return Ensemble.CanSetTextureOrder ~= nil and Ensemble.CanSetTextureOrder()
end

local function moveComponentGroup(group, delta)
	if not currentEnsemble or not group then
		return
	end
	local order = Data.GroupTextureOrderAfterMove(componentGroups, group.displayId, delta)
	if not order then
		return
	end
	-- The list finds the selected component again by its index: follow it
	-- to its new place.
	local sel = createWindow.selectedEntry
	if sel and sel.isTexture then
		for newIndex, oldIndex in ipairs(order) do
			if oldIndex == sel.componentIndex then
				sel.componentIndex = newIndex
				break
			end
		end
	end
	currentEnsemble = currentEnsemble:SetTextureOrder(order)
	EpsilonEnsembles:RefreshComponentList(currentEnsemble)
	EpsilonEnsembles:EquipPreview(currentEnsemble)
end

local function ensureComponentMoveButtons(button)
	if button._moveUp then
		return
	end
	local function create(delta, title)
		local btn = CreateFrame("Button", nil, button)
		btn:SetSize(MOVE_ARROW_SIZE, MOVE_ARROW_SIZE)
		local tex = btn:CreateTexture(nil, "ARTWORK")
		tex:SetAllPoints()
		tex:SetTexture("Interface\\AddOns\\Epsilon_Ensembles\\Assets\\EpsiIndexButtonDropDown.blp")
		-- The art points down; the up arrow is the same art upside down.
		if delta < 0 then
			tex:SetTexCoord(0, 1, 0, 0, 1, 1, 1, 0)
		else
			tex:SetTexCoord(0, 0, 0, 1, 1, 0, 1, 1)
		end
		btn.texture = tex
		btn:SetScript("OnClick", function()
			moveComponentGroup(button.group, delta)
		end)
		btn:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(title)
			GameTooltip:AddLine("An item higher in the list is worn over the ones below it.", nil, nil, nil, true)
			GameTooltip:Show()
		end)
		btn:SetScript("OnLeave", GameTooltip_Hide)
		return btn
	end
	button._moveUp = create(-1, "Move up")
	button._moveDown = create(1, "Move down")
end

function hideComponentMoveButtons(button)
	if button._moveUp then
		button._moveUp:Hide()
		button._moveDown:Hide()
	end
end

-- Show a header's arrows when its group has textures to reorder.
local function updateComponentMoveButtons(button, group, contentY)
	if not group.paintIndex or not componentOrderAvailable() then
		hideComponentMoveButtons(button)
		return
	end
	ensureComponentMoveButtons(button)
	-- In the Type column, which a header leaves empty.
	button._moveUp:ClearAllPoints()
	button._moveUp:SetPoint("LEFT", button, "RIGHT", -TYPE_TEXT_OFFSET, contentY)
	button._moveDown:ClearAllPoints()
	button._moveDown:SetPoint("LEFT", button._moveUp, "RIGHT", MOVE_ARROW_GAP, 0)
	local function refresh(arrow, delta)
		local canMove = Data.GroupTextureOrderAfterMove(componentGroups, group.displayId, delta) ~= nil
		arrow:SetEnabled(canMove)
		arrow:SetAlpha(canMove and 1 or MOVE_ARROW_OFF_ALPHA)
		arrow:Show()
	end
	refresh(button._moveUp, -1)
	refresh(button._moveDown, 1)
end

local function componentGroupInitializer(button, group, node)
	ensureComponentRow(button)
	if button._resetBtn then
		button._resetBtn:Hide()
	end
	hideComponentThumb(button)
	button.ArmorName:SetText("")
	button.Type:SetText("")
	button.entry = nil
	button.group = group
	button.groupNode = node
	if not button._groupLabel then
		button._groupBg = button:CreateTexture(nil, "BACKGROUND")
		button._groupBg:SetColorTexture(0, 0, 0, 0.3)
		button._groupBreak = button:CreateTexture(nil, "ARTWORK")
		button._groupBreak:SetTexture(PAGE_BREAK_TEXTURE)
		button._groupBreak:SetTexCoord(7 / 512, 504 / 512, 0, 1)
		button._groupBreak:SetHeight(PAGE_BREAK_H)
		button._groupBreak:SetPoint("TOPLEFT")
		button._groupBreak:SetPoint("TOPRIGHT")
		button._groupIcon = button:CreateTexture(nil, "ARTWORK")
		button._groupIcon:SetSize(GROUP_ICON_SIZE, GROUP_ICON_SIZE)
		-- The Viewer's gold icon frame, at the 49:40 ratio of the ensemble
		-- list icons.
		button._groupIconFrame = button:CreateTexture(nil, "OVERLAY")
		button._groupIconFrame:SetTexture("Interface\\AddOns\\EpsilonLib\\Resources\\ViewerIconFrame")
		button._groupIconFrame:SetSize(GROUP_ICON_SIZE * 49 / 40, GROUP_ICON_SIZE * 49 / 40)
		button._groupIconFrame:SetPoint("CENTER", button._groupIcon, "CENTER")
		button._groupLabel = button:CreateFontString(nil, "OVERLAY", "EpsilonEnsemblesTableFont")
		local font, _, flags = button._groupLabel:GetFont()
		button._groupLabel:SetFont(font, CHAR_SECTION_FONT_SIZE, flags)
		button._groupLabel:SetJustifyH("LEFT")
		button._groupLabel:SetWordWrap(false)
		button._groupLabel:SetTextColor(1, 1, 1)
	end
	-- A page break above every header but the first, in its own strip; the
	-- header's content is centred in the strip below it.
	local hasBreak = not isFirstSection(node)
	local contentY = hasBreak and -PAGE_BREAK_H / 2 or 0
	button._groupBreak:SetShown(hasBreak)
	button._groupBg:ClearAllPoints()
	button._groupBg:SetPoint("TOPLEFT", 0, hasBreak and -PAGE_BREAK_H or 0)
	button._groupBg:SetPoint("BOTTOMRIGHT")
	button._groupBg:Show()
	ensureExpandButton(button)
	button._expandBtn:Show()
	button._expandBtn:SetAlpha(1)
	button._expandBtn:ClearAllPoints()
	button._expandBtn:SetPoint("LEFT", 2, contentY)
	updateExpandButton(button, node:IsCollapsed())
	button._expandBtn:SetScript("OnClick", function()
		toggleComponentGroup(button)
	end)
	button._groupIcon:ClearAllPoints()
	button._groupIcon:SetPoint("LEFT", button, "LEFT", GROUP_ICON_X, contentY)
	-- The name ends short of the Type column, like the component names.
	button._groupLabel:ClearAllPoints()
	button._groupLabel:SetPoint("LEFT", button._groupIcon, "RIGHT", GROUP_LABEL_GAP, 0)
	button._groupLabel:SetPoint("RIGHT", button, "RIGHT", -NAME_TEXT_RIGHT, contentY)
	local title, icon = componentGroupTitle(group.displayId)
	button._groupLabel:SetText(title)
	button._groupIcon:SetTexture(icon)
	button._groupIcon:Show()
	button._groupIconFrame:Show()
	button._groupLabel:Show()
	updateComponentMoveButtons(button, group, contentY)
end

-- Redraw the visible group headers (an item's name has arrived).
local function refreshComponentGroupTitles()
	local scrollBox = createWindow and createWindow.Page1.ComponentBox.List.scrollFrame
	if not componentListReady or not scrollBox or not scrollBox.ForEachFrame then
		return
	end
	scrollBox:ForEachFrame(function(button)
		if button.group and button._groupLabel then
			local title, icon = componentGroupTitle(button.group.displayId)
			button._groupLabel:SetText(title)
			button._groupIcon:SetTexture(icon)
		end
	end)
end

local function charGeosetHeaderInitializer(button, data, node)
	if button._mode ~= "header" then
		-- Switching from entry: clear entry visuals
		local nt = button:GetNormalTexture()
		if nt then
			nt:SetTexture(nil)
		end
		local ct = button:GetCheckedTexture()
		if ct then
			ct:SetTexture(nil)
		end
		button:SetNormalTexture(nil)
		button:SetCheckedTexture(nil)
		button:SetChecked(false)
		if button.Text then
			button.Text:SetText("")
		end
		-- Force entry init to recreate textures on next recycle
		button._init = nil
		button._mode = "header"
	end
	-- Create header visuals once
	if not button._headerLabel then
		-- Same face as the "Character Geosets" heading, a little smaller.
		button._headerLabel = button:CreateFontString(nil, "OVERLAY", "EpsilonEnsemblesTableFont")
		local headerFont, _, headerFlags = button._headerLabel:GetFont()
		button._headerLabel:SetFont(headerFont, CHAR_SECTION_FONT_SIZE, headerFlags)
		button._headerLabel:SetJustifyH("LEFT")
		button._headerLabel:SetTextColor(1, 1, 1)
		-- One line, cut short with "..." at the row's right edge (the DB2
		-- group names can be long); the tooltip shows the whole name.
		button._headerLabel:SetWordWrap(false)
		button._headerBg = button:CreateTexture(nil, "BACKGROUND")
		button._headerBg:SetAllPoints()
		button._headerBg:SetColorTexture(0, 0, 0, 0.3)
	end
	button._headerLabel:Show()
	button._headerBg:Show()
	if button._resetBtn then
		button._resetBtn:Hide()
	end
	if not button._pageBreak then
		button._pageBreak = button:CreateTexture(nil, "ARTWORK")
		button._pageBreak:SetTexture(PAGE_BREAK_TEXTURE)
		button._pageBreak:SetTexCoord(7 / 512, 504 / 512, 0, 1)
		button._pageBreak:SetHeight(PAGE_BREAK_H)
		button._pageBreak:SetPoint("TOPLEFT")
		button._pageBreak:SetPoint("TOPRIGHT")
	end
	local hasBreak = not isFirstSection(node)
	button._pageBreak:SetShown(hasBreak)
	-- Header content is centred in the strip below the divider.
	local contentY = hasBreak and -PAGE_BREAK_H / 2 or 0
	button._headerBg:ClearAllPoints()
	button._headerBg:SetPoint("TOPLEFT", 0, hasBreak and -PAGE_BREAK_H or 0)
	button._headerBg:SetPoint("BOTTOMRIGHT")
	-- Expand arrow first: the label offset below depends on it.
	ensureExpandButton(button)
	button._expandBtn:Show()
	-- Reset the orientation to the node's actual state: recycled buttons
	-- keep their previous arrow texcoords, which made collapsed headers
	-- show a down arrow after tab swaps (tree flush + rebuild).
	updateExpandButton(button, node:IsCollapsed())
	button._expandBtn:ClearAllPoints()
	button._expandBtn:SetPoint("LEFT", 2, contentY)
	-- Clear stale fade alpha when recycled from a faded entry row.
	button._expandBtn:SetAlpha(1)
	button._headerLabel:SetText(data.label or "")
	-- Left edge of the text sits 15px right of the arrow. Anchored to the
	-- row button itself: font strings must not be anchored to descendant
	-- frames (anchor family restriction). Arrow: LEFT 2 + 24 wide + 15 gap.
	button._headerLabel:ClearAllPoints()
	button._headerLabel:SetPoint("LEFT", button, "LEFT", 30, contentY)
	button._headerLabel:SetPoint("RIGHT", button, "RIGHT", -8, contentY)
	-- A header is no geoset row: drop the row data and tooltip a pooled
	-- button may still carry, and show the whole name when it is cut short.
	button.entry = nil
	button:SetScript("OnEnter", function(self)
		if self._headerLabel and self._headerLabel:IsTruncated() then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(self._headerLabel:GetText(), 1, 1, 1, 1, true)
			GameTooltip:Show()
		end
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	button._expandBtn:SetScript("OnClick", function()
		node:ToggleCollapsed()
		updateExpandButton(button, node:IsCollapsed())
	end)
	-- Whole header row also toggles collapse
	button:SetScript("OnClick", function()
		node:ToggleCollapsed()
		updateExpandButton(button, node:IsCollapsed())
	end)
end

-- Character geoset row text: centred between equal insets, so a name too
-- long for the row is cut short with "..." instead of running past the
-- toggle's edges (the tooltip shows it whole).
local CHAR_GEOSET_TEXT_INSET = 8
local CHAR_GEOSET_ARROW_INSET = 28
local function fitCharGeosetText(button, inset)
	button.Text:SetWordWrap(false)
	button.Text:ClearAllPoints()
	button.Text:SetPoint("LEFT", button, "LEFT", inset, 0)
	button.Text:SetPoint("RIGHT", button, "RIGHT", -inset, 0)
end

-- Reset arrow inside the right end of a set row's bar: sends that row back to
-- the character's own state. Only the arrow does this (no right-click).
local CHAR_GEOSET_RESET_TEXTURE = "Interface\\Buttons\\UI-RefreshButton"
local CHAR_GEOSET_RESET_SIZE = 16
local CHAR_GEOSET_RESET_RIGHT = 7
-- Text inset while the arrow shows: arrow + its margin + a small gap.
local CHAR_GEOSET_RESET_INSET = CHAR_GEOSET_RESET_RIGHT + CHAR_GEOSET_RESET_SIZE + 5

local resetCharGeosetRow -- defined below the row helpers

local function ensureCharGeosetResetButton(button)
	if button._resetBtn then
		return button._resetBtn
	end
	local btn = CreateFrame("Button", nil, button)
	btn:SetSize(CHAR_GEOSET_RESET_SIZE, CHAR_GEOSET_RESET_SIZE)
	btn:SetPoint("RIGHT", button, "RIGHT", -CHAR_GEOSET_RESET_RIGHT, 0)
	local tex = btn:CreateTexture(nil, "ARTWORK")
	tex:SetAllPoints()
	tex:SetTexture(CHAR_GEOSET_RESET_TEXTURE)
	tex:SetVertexColor(NORMAL_FONT_COLOR:GetRGB())
	btn.texture = tex
	btn:SetScript("OnEnter", function(self)
		self.texture:SetVertexColor(1, 1, 1)
		local entry = button.entry
		if not entry then
			return
		end
		local own = characterOwnState(entry.geosetId, entry.kind == "submesh" and entry.submeshId or nil)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(("Back to the character's (%s)"):format(shownWord(own)), 1, 1, 1)
		GameTooltip:AddLine("This ensemble stops setting this row.", nil, nil, nil, true)
		GameTooltip:Show()
	end)
	btn:SetScript("OnLeave", function(self)
		self.texture:SetVertexColor(NORMAL_FONT_COLOR:GetRGB())
		GameTooltip_Hide()
	end)
	btn:SetScript("OnClick", function()
		resetCharGeosetRow(button)
	end)
	button._resetBtn = btn
	return btn
end

-- Text inset for a character geoset row: clear of the expand arrow at the
-- left end and of the reset arrow at the right end (equal insets keep the
-- text centred on the toggle).
local function charGeosetTextInset(entry)
	local inset = CHAR_GEOSET_TEXT_INSET
	if entry.kind == "geoset" and entry.submeshCount and entry.submeshCount > 0 then
		inset = CHAR_GEOSET_ARROW_INSET
	end
	if showsCharGeosetReset(entry) then
		inset = math.max(inset, CHAR_GEOSET_RESET_INSET)
	end
	return inset
end

-- Draw a character geoset row from its data: on/off, fade and gold text,
-- reset arrow.
local function applyCharGeosetRow(button, entry)
	button:SetChecked(entry.active)
	fitCharGeosetText(button, charGeosetTextInset(entry))
	applyCharGeosetFade(button, entry.overridden)
	if showsCharGeosetReset(entry) then
		ensureCharGeosetResetButton(button):Show()
	elseif button._resetBtn then
		button._resetBtn:Hide()
	end
end

-- Bring a geoset's rows (the geoset and its submeshes) in line with what the
-- ensemble now stores, and redraw those on screen. No full-list rebuild:
-- that would collapse the tree.
local function syncCharGeosetRows(ens, geosetId)
	local geo = charGeosetRowsById[geosetId]
	if geo then
		local stored
		for _, ov in ipairs(ens.data.characterGeosets or {}) do
			if ov.id == geosetId then
				stored = ov
				break
			end
		end
		geo.overridden = stored ~= nil
		if stored then
			geo.active = stored.active
		else
			geo.active = characterOwnState(geosetId)
		end
		showWornBarberPiece(geo, Data.GetWornBarberChoices(ens.data.characterGeosets,
			createWindow and createWindow.charGeosetLabels))
		for _, sub in ipairs(geo.submeshes or {}) do
			local storedSub
			for _, ovSub in ipairs(stored and stored.submeshes or {}) do
				if ovSub.id == sub.submeshId then
					storedSub = ovSub
					break
				end
			end
			sub.overridden = storedSub ~= nil
			if storedSub then
				sub.active = storedSub.active
			else
				sub.active = characterOwnState(geosetId, sub.submeshId)
			end
		end
	end
	local scrollBox = createWindow and createWindow.Page2.CharacterGeosetList.scrollFrame
	if scrollBox and scrollBox.ForEachFrame then
		scrollBox:ForEachFrame(function(frame)
			local entry = frame.entry
			if frame._mode == "entry" and entry and entry.context == "character" and entry.geosetId == geosetId then
				applyCharGeosetRow(frame, entry)
			end
		end)
	end
end

-- A change to a barber shop piece can change what the other pieces of its
-- option show (only the worn one is on): bring all of them in line.
local function syncCharGeosetOption(ens, geosetId)
	local labels = createWindow and createWindow.charGeosetLabels
	local optionId = Data.GetBarberPieceOption(geosetId, labels)
	if not optionId then
		syncCharGeosetRows(ens, geosetId)
		return
	end
	for id in pairs(charGeosetRowsById) do
		if id == geosetId or Data.GetBarberPieceOption(id, labels) == optionId then
			syncCharGeosetRows(ens, id)
		end
	end
end

-- Wear a barber shop piece: it is on in the ensemble, and the ensemble's
-- other pieces of its option are not (cleared, or turned off on a DLL that
-- cannot clear a row), so the game wears this one.
local function wearBarberPiece(ens, geosetId, actor)
	local function storedOn()
		for _, ov in ipairs(ens.data.characterGeosets or {}) do
			if ov.id == geosetId then
				return ov.active
			end
		end
		return false
	end
	-- A new row is seeded from the character, so it can take two toggles.
	for _ = 1, 2 do
		if storedOn() then
			break
		end
		ens:ToggleCharacterGeoset(geosetId, actor)
	end
	local labels = createWindow and createWindow.charGeosetLabels
	for _, id in ipairs(Data.GetOtherBarberPiecesOn(ens.data.characterGeosets, geosetId, labels)) do
		if Ensemble.CanClearCharacterGeoset and Ensemble.CanClearCharacterGeoset() then
			ens:ClearCharacterGeoset(id)
		else
			ens:ToggleCharacterGeoset(id, actor)
		end
	end
end

-- Show the row's tooltip again after a change while the mouse is on it.
local function refreshCharGeosetTooltip(button)
	if button:IsMouseOver() and button.entry then
		geosetRowTooltip(button, button.entry)
	end
end

resetCharGeosetRow = function(button)
	local entry = button.entry
	local ens = currentEnsemble
	if not entry or not ens or entry.context ~= "character" then
		return
	end
	if entry.kind == "geoset" then
		ens:ClearCharacterGeoset(entry.geosetId)
	else
		ens:ClearCharacterGeoset(entry.geosetId, entry.submeshId)
		-- A submesh click also stores its geoset, as shown. Once that geoset
		-- holds no submesh and matches the character's own state it changes
		-- nothing, so it goes too and the geoset row is the character's again.
		for _, ov in ipairs(ens.data.characterGeosets or {}) do
			if ov.id == entry.geosetId then
				if #(ov.submeshes or {}) == 0 and ov.active == characterOwnState(entry.geosetId) then
					ens:ClearCharacterGeoset(entry.geosetId)
				end
				break
			end
		end
	end
	GameTooltip_Hide()
	syncCharGeosetOption(ens, entry.geosetId)
	refreshCharGeosetTooltip(button)
	EpsilonEnsembles:EquipPreview(ens)
end

local function charGeosetEntryInitializer(button, data, node)
	if button._mode ~= "entry" then
		-- Switching from header or another pool (geoView): force full re-init
		if button._headerLabel then
			button._headerLabel:Hide()
		end
		if button._headerBg then
			button._headerBg:Hide()
		end
		if button._pageBreak then
			button._pageBreak:Hide()
		end
		if button._expandBtn then
			button._expandBtn:ClearAllPoints()
			button._expandBtn:SetPoint("LEFT", 2, 0)
		end
		-- Clear any stale textures from cross-pool recycling
		local nt = button:GetNormalTexture()
		if nt then
			nt:SetTexture(nil)
		end
		local ct = button:GetCheckedTexture()
		if ct then
			ct:SetTexture(nil)
		end
		button:SetNormalTexture(nil)
		button:SetCheckedTexture(nil)
		if button.Text then
			button.Text:SetText("")
		end
		button._init = nil
		button._mode = "entry"
	end
	if not button._init then
		button._init = true
		-- Toggle textures (same as EpsiLib_GeosetCheckButtonTemplate)
		local nt = button:CreateTexture(nil, "BACKGROUND")
		nt:SetTexture("Interface\\AddOns\\EpsilonLib\\Resources\\EpsiLib_Toggle_Off.blp")
		nt:SetTexCoord(0.05, 0.95, 0.1, 0.9)
		nt:SetAllPoints()
		button:SetNormalTexture(nt)

		local ct = button:CreateTexture(nil, "BACKGROUND")
		ct:SetTexture("Interface\\AddOns\\EpsilonLib\\Resources\\EpsiLib_Toggle_On.blp")
		ct:SetTexCoord(0.05, 0.95, 0.1, 0.9)
		ct:SetAllPoints()
		button:SetCheckedTexture(ct)

		local label = button:CreateFontString(nil, "OVERLAY", "EpsilonEnsemblesTableFont")
		button.Text = label
		-- Creation default; re-anchored per row in the initializer body
		-- (geoset rows with expand arrows sit further right).
		label:SetPoint("LEFT", 30, 0)

		-- Apply mixin OnClick logic directly. Clicking the row toggles the
		-- geoset/submesh active state; the expand arrow (if present) is a
		-- separate child button that collapses the node instead.
		button:SetScript("OnClick", function(self)
			local entry = self.entry
			if not entry then
				return
			end
			local ens = currentEnsemble
			if not ens then
				return
			end

			if entry.context == "character" then
				-- A barber shop model this ensemble puts on (a hair style,
				-- say) goes back to the character's own, like the reset arrow.
				if charGeosetClickAction(entry) == "back" then
					resetCharGeosetRow(self)
					return
				end
				local actor = EpsilonEnsembles:GetPreviewActor()
				-- A barber shop piece that is not on: wear it. The game wears
				-- one choice per option, so the last pick is the one on.
				if entry.kind == "geoset" and not entry.active
					and Data.GetBarberPieceOption(entry.geosetId, createWindow and createWindow.charGeosetLabels) then
					wearBarberPiece(ens, entry.geosetId, actor)
					syncCharGeosetOption(ens, entry.geosetId)
					refreshCharGeosetTooltip(self)
					EpsilonEnsembles:EquipPreview(ens)
					return
				end
				local function toggle()
					if entry.kind == "geoset" then
						ens:ToggleCharacterGeoset(entry.geosetId, actor)
					else
						ens:ToggleCharacterSubmesh(entry.geosetId, entry.submeshId, actor)
					end
				end
				-- What the ensemble now holds for this row: listed, and on or off (nil = no state).
				local function stored()
					for _, ov in ipairs(ens.data.characterGeosets or {}) do
						if ov.id == entry.geosetId then
							if entry.kind == "geoset" then
								return true, ov.active
							end
							for _, sub in ipairs(ov.submeshes or {}) do
								if sub.id == entry.submeshId then
									return true, sub.active
								end
							end
							return true, nil
						end
					end
					return false, nil
				end
				local shown = entry.active
				toggle()
				local _, state = stored()
				-- A new override is seeded from the model, which can differ from what this
				-- row showed. One click always flips the row.
				if state ~= nil and state == shown then
					toggle()
				end
				-- Show what the ensemble holds, not a local guess, on this row and
				-- the rest of its geoset (a submesh click stores the geoset too),
				-- and on the other pieces of a barber shop piece's option.
				syncCharGeosetOption(ens, entry.geosetId)
				refreshCharGeosetTooltip(self)
			else
				if entry.kind == "geoset" then
					ens:ToggleGeoset(entry.componentIndex, entry.geosetIndex)
				else
					ens:ToggleSubmesh(entry.componentIndex, entry.geosetIndex, entry.submeshIndex)
				end
				EpsilonEnsembles:RefreshGeosetList()
			end
			EpsilonEnsembles:EquipPreview(ens)
		end)
	end
	button.entry = data
	button:SetScript("OnEnter", function(self)
		geosetRowTooltip(self, self.entry)
	end)
	button:SetScript("OnLeave", GameTooltip_Hide)
	if data.kind == "submesh" then
		button.Text:SetText("Submesh " .. tostring(data.id))
		if button._expandBtn then
			button._expandBtn:Hide()
		end
	else
		button.Text:SetText(geosetLabelFor(data))
		-- Show expand arrow only when this geoset has submesh children
		if data.submeshCount and data.submeshCount > 0 then
			ensureExpandButton(button)
			button._expandBtn:Show()
			updateExpandButton(button, node:IsCollapsed())
			button._expandBtn:SetScript("OnClick", function()
				node:ToggleCollapsed()
				updateExpandButton(button, node:IsCollapsed())
			end)
		elseif button._expandBtn then
			button._expandBtn:Hide()
		end
	end
	button.Text:SetJustifyH("CENTER")
	-- Text centred on the toggle between equal insets, clear of the expand
	-- arrow (LEFT 2 + 24 wide) and the reset arrow. ClearAllPoints first (in
	-- fitCharGeosetText): the label is created with a LEFT anchor in its
	-- _init block, and a second LEFT anchor is what pushed the text out of
	-- the button on the left.
	applyCharGeosetRow(button, data)
end

-- ===========================================================================
--  Public API (called by MainFrame + mixins)
-- ===========================================================================

--------------------------------------------------------------------------
-- Cross-file accessors for currentEnsemble + selected component.
-- `currentEnsemble` is the single source of truth; MainFrame reads it via
-- these getters so it needs no ensemble-local of its own.
--------------------------------------------------------------------------
function EpsilonEnsembles:GetCurrentEnsemble()
	return currentEnsemble
end

function EpsilonEnsembles:SetCurrentEnsemble(ensemble)
	currentEnsemble = ensemble
end

function EpsilonEnsembles:GetSelectedComponent()
	return createWindow and createWindow.selectedEntry or nil
end

--------------------------------------------------------------------------
-- Bottom button row per tab. Page 1: Add Item + Remove Component, Export
-- right of them. Page 2: Reset Geosets left of Export instead. All anchors
-- are static (set in XML); only visibility changes here.
--------------------------------------------------------------------------
-- Colour swatch: shows the editor's chosen entry colour, or the default
-- border blue when none is set.
function EpsilonEnsembles:UpdateColourSwatch()
	local swatch = createWindow and createWindow.Page1.ColourSwatch
	if not swatch then return end
	swatch.tex:SetVertexColor(EpsilonEnsembles.HexToRGB(createWindow.entryColour))
end

function EpsilonEnsembles:UpdateBottomButtons(page)
	if not createWindow then
		return
	end
	local isComponents = page == 1
	createWindow.AddItemButton:SetShown(isComponents)
	createWindow.RemoveComponentButton:SetShown(isComponents)
	createWindow.ReloadGeosetsButton:SetShown(not isComponents)
	createWindow.ResetGeosetsButton:SetShown(not isComponents)
end

--------------------------------------------------------------------------
-- Initialize the create window with an ensemble (new or imported).
--------------------------------------------------------------------------
function EpsilonEnsembles:InitCreateWindow(ensemble)
	EpsilonEnsembles.DebugLog(("InitCreateWindow: id=%d models=%d textures=%d charGeosets=%d")
		:format(ensemble.data.ensembleId, #ensemble.data.modelComponents,
			#ensemble.data.textureComponents, #ensemble.data.characterGeosets))
	EpsilonEnsembles:SetCurrentEnsemble(ensemble)
	createWindow.selectedEntry = nil
	updateRemoveButtonState()
	-- Every item group starts expanded when an ensemble is opened.
	wipe(collapsedLooks)

	createWindow.Page1.NameEditBox:SetText(ensemble.data.name or "")
	createWindow.iconFileID = ensemble.data.icon
	-- Save gate: an ensemble that already carries an icon (edit / import)
	-- passes without touching the picker; otherwise the user must pick an
	-- icon explicitly (questionmark included) so the default is a conscious
	-- decision. Unset icons are stored as 0 server-side.
	createWindow.iconPicked = (ensemble.data.icon or 0) ~= 0
	if ensemble.data.icon then
		createWindow.Page1.IconButton.NormalTexture:SetTexture(ensemble.data.icon)
	else
		createWindow.Page1.IconButton.NormalTexture:SetTexture("Interface/Icons/inv_misc_questionmark")
	end
	createWindow.entryColour = EpsilonEnsembles.GetEntryColour(ensemble.data.ensembleId)
	EpsilonEnsembles:UpdateColourSwatch()

	-- Inventory type of the ensemble item, read at save time like the name
	-- + icon. The server never sends an existing item's type, so the
	-- ensemble's own value reads 0 for it. The item itself is asked next.
	-- A new ensemble falls back to the default (Neck). An existing one whose
	-- type stays unknown shows "Unchanged" instead of a type it may not
	-- have. Either way an existing item's type is only sent on save once
	-- the user has picked one here (see OnSave): sending the shown default
	-- turned every re-saved item into a necklace and took it off.
	local invType = ensemble.data.inventoryType
	if not inventoryTypeName(invType) then
		invType = itemInventoryType(ensemble.data.itemId)
	end
	if not inventoryTypeName(invType) then
		invType = ensemble.data.ensembleId == 0 and DEFAULT_INVENTORY_TYPE or nil
	end
	createWindow.inventoryType = invType
	createWindow.inventoryTypePicked = false
	createWindow.Page1.InventoryTypeButton:SetText(inventoryTypeName(invType) or INVENTORY_TYPE_UNCHANGED_TEXT)

	EpsilonEnsembles:RefreshComponentList(ensemble)
	geosetDataProvider:Flush()
	stopGeosetRecheck()
	-- Reset to page 1 on (re)init.
	PanelTemplates_SetTab(createWindow, 1)
	createWindow.Page1:Show()
	createWindow.Page2:Hide()
	EpsilonEnsembles:UpdateBottomButtons(1)
	EpsilonEnsembles:UpdateDiscardButton()
	-- The main window's list arrow follows the page (see OnTabClick).
	EpsilonEnsembles:UpdateWindowLayout()
	EpsilonEnsembles:EquipPreview(ensemble)
end

--------------------------------------------------------------------------
-- Refresh the component list from the given ensemble's current data.
-- Flushes + rebuilds entirely (#4): one header per item group, with the
-- group's components under it. Collapsed groups and the scroll position
-- are put back, so a rebuild (it also follows selecting a model) does not
-- move the list.
--------------------------------------------------------------------------
function EpsilonEnsembles:RefreshComponentList(ensemble)
	if not ensemble then
		return
	end
	ensureComponentList()
	local groups, entries = Data.BuildComponentGroups(ensemble.data)
	componentGroups = groups
	EpsilonEnsembles.DebugLog(("RefreshComponentList: id=%d -> %d entries in %d groups")
		:format(ensemble.data.ensembleId, #entries, #groups))
	-- Rebuild creates new entry tables; re-match the stored selection by
	-- stable identity (componentIndex + isTexture) so the highlight (and
	-- GetSelectedComponent) survive.
	local sel = createWindow and createWindow.selectedEntry
	if sel then
		for _, entry in ipairs(entries) do
			if entry.isTexture == sel.isTexture and entry.componentIndex == sel.componentIndex then
				createWindow.selectedEntry = entry
				break
			end
		end
	end
	updateRemoveButtonState()
	local scrollBox = createWindow and createWindow.Page1.ComponentBox.List.scrollFrame
	local lockUpdates = scrollBox and scrollBox.GetView and scrollBox:GetView() ~= nil
	local scrollPercentage = lockUpdates and scrollBox.GetScrollPercentage and scrollBox:GetScrollPercentage()
	componentDataProvider:Flush()
	-- Every Insert invalidates the provider, and a node inserted expanded
	-- would create its rows before it is collapsed: build first, then let
	-- one refresh create the rows (see RefreshCreateCharacterGeosets).
	if lockUpdates then
		scrollBox:SetUpdateLocked(true)
	end
	for _, group in ipairs(groups) do
		local groupNode = componentDataProvider:Insert(group)
		groupNode:SetCollapsed(collapsedLooks[group.displayId] == true)
		for _, entry in ipairs(group.entries) do
			groupNode:Insert(entry)
		end
	end
	if lockUpdates then
		scrollBox:SetUpdateLocked(false)
		scrollBox:FullUpdate(true)
		if scrollPercentage and scrollPercentage > 0 then
			scrollBox:SetScrollPercentage(scrollPercentage, true)
		end
	end
	if createWindow and createWindow.AddItemWindow then
		createWindow.AddItemWindow:UpdateLimitMessage(ensemble)
	end
end

--------------------------------------------------------------------------
-- Select a component entry → populate the geoset list (model components only).
-- Model entries additionally re-query the ensemble: freshly added components
-- carry an empty geosets array until the async skin-load discovery fills it
-- (C_Ensemble-API.md "Async gotcha"), so the local snapshot is stale.
--------------------------------------------------------------------------
function EpsilonEnsembles:SelectComponent(entry)
	createWindow.selectedEntry = entry
	updateRemoveButtonState()
	EpsilonEnsembles:RefreshCreateGeosetList(currentEnsemble, entry)
	updateComponentListColors()
	if entry.isModel and currentEnsemble then
		EpsilonEnsembles:RequerySelectedComponent()
	end
end

--------------------------------------------------------------------------
-- Re-query the ensemble for the selected model component and display its
-- fresh geosets. Scratch (id 0) and cached ensembles answer Query
-- synchronously; when the query is not served (nil) the list populated by
-- SelectComponent stays as-is. The fresh snapshot replaces currentEnsemble
-- (single source of truth) and the component list is rebuilt so the
-- selection re-matches by identity and its componentIndex stays valid for
-- the toggle handlers.
--------------------------------------------------------------------------
-- @param queried EnsembleClass|nil  a snapshot the caller has queried already
function EpsilonEnsembles:RequerySelectedComponent(queried)
	local ens = currentEnsemble
	if not ens then
		return
	end
	queried = queried or Ensemble.Query(ens.data.ensembleId)
	if not queried then
		return
	end
	-- The save-result cache stub carries metadata only; replacing the
	-- current ensemble with it would wipe the component list mid-edit.
	-- Re-query until the cache holds real content.
	local stub = #ens.data.modelComponents > 0
		and #queried.data.modelComponents == 0
	if stub then
		return
	end
	EpsilonEnsembles:SetCurrentEnsemble(queried)
	EpsilonEnsembles:RefreshComponentList(queried)
	local sel = createWindow and createWindow.selectedEntry
	if sel and sel.isModel then
		EpsilonEnsembles:RefreshCreateGeosetList(queried, sel)
	end
end

--------------------------------------------------------------------------
-- The Toggle Geosets list already shows these rows (the same piece, and the
-- same switch, geoset and submesh rows in the same order) and only their
-- states can differ: the states are set on the rows that are there, and
-- true is returned. Nothing is taken out of the list for that, so it keeps
-- its scroll position, its row frames and the tooltip of the row under the
-- pointer. An emptied list has nothing to scroll, which sends the scroll
-- box back to its beginning (ScrollBoxBaseMixin:FullUpdateInternal).
-- False when the list shows other rows, or none.
--------------------------------------------------------------------------
local function showGeosetStatesInPlace(entries)
	if geosetDataProvider:GetSize() ~= #entries then
		return false
	end
	for index, shown in geosetDataProvider:Enumerate() do
		local entry = entries[index]
		if shown.kind ~= entry.kind or shown.id ~= entry.id or shown.componentIndex ~= entry.componentIndex
			or shown.geosetIndex ~= entry.geosetIndex or shown.submeshIndex ~= entry.submeshIndex then
			return false
		end
	end
	for index, shown in geosetDataProvider:Enumerate() do
		shown.active = entries[index].active
	end
	local scrollBox = createWindow and createWindow.Page1.GeosetBox.List.scrollFrame
	if scrollBox and scrollBox.ForEachFrame then
		scrollBox:ForEachFrame(function(button)
			if button.entry then
				button:SetChecked(button.entry.active)
			end
		end)
	end
	return true
end

--------------------------------------------------------------------------
-- Looking again. A piece's geosets arrive when its model's skin has loaded,
-- and whether its model has particles or lights is known once the DLL has
-- seen the model loaded: all can be later than the click that lists the
-- piece. While any is awaited the list is read again every
-- GEOSET_RECHECK_INTERVAL seconds, so the geosets and the switches come in
-- by themselves.
--
-- One re-check at most, for the piece that is selected. It ends when nothing
-- is awaited any more, when the piece is no longer the selected one, when
-- the editor closes, and GEOSET_RECHECK_LIMIT seconds after it began (a
-- model that never loads; picking the piece again begins a new one). It
-- changes nothing while the pointer is over the list: it waits for the
-- pointer to leave.
--------------------------------------------------------------------------
local GEOSET_RECHECK_INTERVAL = 0.5
local GEOSET_RECHECK_LIMIT = 60
local geosetRecheck -- { componentIndex, deadline, timer } while one is under way
local recheckGeosetList

function stopGeosetRecheck()
	if geosetRecheck and geosetRecheck.timer then
		geosetRecheck.timer:Cancel()
	end
	geosetRecheck = nil
end

-- Begins the re-check for a listed piece when something is awaited, leaves
-- the one that is under way for that piece alone (it keeps its time limit),
-- and ends it when nothing is awaited.
local function watchGeosetList(componentIndex, comp)
	if not geosetListAwaited(comp) then
		stopGeosetRecheck()
		return
	end
	if geosetRecheck and geosetRecheck.componentIndex == componentIndex then
		return
	end
	stopGeosetRecheck()
	geosetRecheck = { componentIndex = componentIndex, deadline = GetTime() + GEOSET_RECHECK_LIMIT }
	geosetRecheck.timer = C_Timer.NewTimer(GEOSET_RECHECK_INTERVAL, recheckGeosetList)
end

function recheckGeosetList()
	local watch = geosetRecheck
	if not watch then
		return
	end
	watch.timer = nil
	-- The selection is found by its place among the pieces: its entry
	-- object is a new one after every rebuild of the component list.
	local sel = createWindow and createWindow:IsVisible() and createWindow.selectedEntry
	if not sel or not sel.isModel or sel.componentIndex ~= watch.componentIndex or not currentEnsemble then
		geosetRecheck = nil
		return
	end
	if not createWindow.Page1.GeosetBox:IsMouseOver() then
		local comp = currentEnsemble.data.modelComponents[watch.componentIndex]
		local queried
		if comp and Data.CountComponentGeosets(comp) == 0 then
			queried = Ensemble.Query(currentEnsemble.data.ensembleId)
			if not queried then
				-- Not served: asking again would ask the server again.
				geosetRecheck = nil
				return
			end
		end
		local fresh = queried and queried.data.modelComponents[watch.componentIndex]
		if fresh and Data.CountComponentGeosets(fresh) > 0 then
			-- The geosets have arrived: both lists are read anew, as after
			-- a click on the piece.
			EpsilonEnsembles:RequerySelectedComponent(queried)
		else
			EpsilonEnsembles:RefreshCreateGeosetList(currentEnsemble, createWindow.selectedEntry)
		end
		-- That was the last look when the time is up.
		if geosetRecheck == watch and GetTime() >= watch.deadline then
			geosetRecheck = nil
		end
	end
	if geosetRecheck == watch then
		watch.timer = C_Timer.NewTimer(GEOSET_RECHECK_INTERVAL, recheckGeosetList)
	end
end

-- The piece whose rows the Toggle Geosets list shows (its place among the
-- model pieces), whether they start with the particle switch and whether
-- they hold the light switch (the first row, or the second behind the
-- particle switch). Nothing for an empty list.
local function shownGeosetPiece()
	local first = geosetDataProvider:Find(1)
	if first then
		local particles = first.kind == "particles"
		local lightsRow = particles and geosetDataProvider:Find(2) or first
		return first.componentIndex, particles, (lightsRow and lightsRow.kind == "lights") and true or false
	end
end

--------------------------------------------------------------------------
-- Refresh the geoset list from the selected component. Component context.
-- Re-finds the component by index in the current (post-mutation) data.
-- A refresh that finds the piece's rows already listed (after a toggle, or
-- the re-query that follows a click on the piece) only updates their states
-- and does not move the list. Any other list is built anew: another
-- piece's from its top; the same piece's with other rows (its geosets or
-- a switch came in, or one went) with the rows that were in view left
-- where they are.
-- @param keepRows boolean|nil  true after a toggle: the particle and light
--   switches are neither brought in nor taken away under the pointer,
--   whatever is known about the model by now. That is left to the next look
--   at the piece.
--------------------------------------------------------------------------
function EpsilonEnsembles:RefreshCreateGeosetList(ensemble, entry, keepRows)
	-- Texture components have no geosets.
	local comp = entry and entry.isModel and ensemble and ensemble.data.modelComponents[entry.componentIndex]
	if not comp or not comp.geosets then
		geosetDataProvider:Flush()
		stopGeosetRecheck()
		return
	end
	-- The list starts with the piece's particle switch when the DLL has one
	-- and the piece's model has particles (see showParticleSwitch), then its
	-- light switch by the same rule (see lightSwitch.shown).
	local shownIndex, shownParticles, shownLights = shownGeosetPiece()
	local samePiece = shownIndex == entry.componentIndex
	local withParticles, withLights
	if keepRows and samePiece then
		-- A re-check that is under way goes on: it is what brings the
		-- rows up to date once the pointer has left.
		withParticles, withLights = shownParticles, shownLights
	else
		withParticles, withLights = showParticleSwitch(comp), lightSwitch.shown(comp)
		watchGeosetList(entry.componentIndex, comp)
	end
	local entries = Data.BuildGeosetEntries(comp, entry.componentIndex, withParticles, withLights)
	for _, e in ipairs(entries) do
		e.context = "component"
	end
	if showGeosetStatesInPlace(entries) then
		return
	end
	-- Other rows for the piece that is listed: where the list is scrolled
	-- to is kept across the rebuild. The switches are the first rows, so what
	-- the list grows or shrinks by lies above the rows in view, and the
	-- offset moves by as much. A list at its top stays at its top and shows
	-- what came in.
	local scrollBox = createWindow and createWindow.Page1.GeosetBox.List.scrollFrame
	local offset, extent = 0, 0
	if samePiece and scrollBox and scrollBox.GetDerivedScrollOffset then
		offset, extent = scrollBox:GetDerivedScrollOffset(), scrollBox:GetDerivedExtent()
	end
	geosetDataProvider:Flush()
	for _, geosetEntry in ipairs(entries) do
		geosetDataProvider:Insert(geosetEntry)
	end
	if offset > 0 then
		local range = scrollBox:GetDerivedScrollRange()
		if range > 0 then
			offset = offset + scrollBox:GetDerivedExtent() - extent
			scrollBox:SetScrollPercentage(math.max(0, math.min(1, offset / range)), true)
		end
	end
end

--------------------------------------------------------------------------
-- Character geosets (page 2). Fetch catalog once, then merge the active
-- ensemble's characterGeosets overrides so checkbuttons reflect current state.
--------------------------------------------------------------------------
-- Names for the character geosets from the customization DB2s, read by the
-- DLL for the previewed model (nil when the DLL or EpsilonLib lacks the call:
-- the fixed type names are used).
local function getCharGeosetLabels()
	if Ensemble.GetCharacterGeosetLabels then
		return Ensemble.GetCharacterGeosetLabels(EpsilonEnsembles:GetPreviewActor())
	end
end

function EpsilonEnsembles:LoadCreateCharacterGeosets()
	createWindow.charGeosetCatalog = Ensemble.GetCharacterGeosets(EpsilonEnsembles:GetPreviewActor())
	createWindow.charGeosetLabels = getCharGeosetLabels()
	EpsilonEnsembles:RefreshCreateCharacterGeosets(currentEnsemble, createWindow.charGeosetCatalog)
end

function EpsilonEnsembles:RefreshCreateCharacterGeosets(ensemble, catalog)
	charGeosetDataProvider:Flush()
	charGeosetRowsById = {}
	if not catalog then
		return
	end
	-- Every Insert below invalidates the provider and the ScrollBox validates
	-- synchronously, so without the update lock each row is created (arrow
	-- included) before its node is collapsed — those arrows came out pointing
	-- down. Build first, then let one refresh create every row from the final
	-- collapsed state.
	local scrollBox = createWindow and createWindow.Page2.CharacterGeosetList.scrollFrame
	local lockUpdates = scrollBox and scrollBox.GetView and scrollBox:GetView() ~= nil
	if lockUpdates then
		scrollBox:SetUpdateLocked(true)
	end
	local overrides = ensemble and ensemble.data.characterGeosets or {}
	local merged = Ensemble.MergeCharacterGeosets(catalog, overrides)
	local groups = Data.BuildCharacterGeosetGroups(merged, createWindow and createWindow.charGeosetLabels)
	local worn = Data.GetWornBarberChoices(overrides, createWindow and createWindow.charGeosetLabels)
	for _, group in ipairs(groups) do
		group.context = "character"
		local headerNode = charGeosetDataProvider:Insert(group)
		headerNode:SetCollapsed(true) -- collapsed by default
		for _, geo in ipairs(group.geosets) do
			geo.context = "character"
			showWornBarberPiece(geo, worn)
			charGeosetRowsById[geo.geosetId] = geo
			local geoNode = headerNode:Insert(geo)
			geoNode:SetCollapsed(true) -- collapsed by default
			for _, sub in ipairs(geo.submeshes) do
				sub.context = "character"
				geoNode:Insert(sub)
			end
		end
	end
	if lockUpdates then
		scrollBox:SetUpdateLocked(false)
		scrollBox:FullUpdate(true)
	end
end

--------------------------------------------------------------------------
-- ScrollBox dressing: hide the built-in upper/lower shadow gradients and
-- re-anchor the inner scroll frame so it spans the container's full height
-- (the EpsiLib template insets it by 12px top and bottom; the scrollbar
-- already spans the full container via TOPRIGHT/BOTTOMRIGHT anchors).
--------------------------------------------------------------------------
local EDITOR_SCALE = 0.8
local BUTTON_SCALE = 0.9
local BOTTOM_BUTTON_GAP = 8       -- px between two bottom buttons (button units)
local RELOAD_GEOSETS_WIDTH = 113  -- Reload Geosets, in Add Item's slot

--------------------------------------------------------------------------
-- Name box: the Epsilon Viewer's Keywords search bar art (ViewerSearchbar,
-- 19px end caps on a 512px strip) in place of the InputBoxTemplate pieces.
--------------------------------------------------------------------------
local NAME_BOX_HEIGHT = 34
local NAME_LABEL_X = 10     -- Name: label, px in from the Components table's left edge
local HEADER_ROW_Y = 36     -- header row centre, px above the tables' top edge
local COLOUR_SWATCH_W = 96  -- InterfaceSwatch art is 4:1
local TYPE_BUTTON_W = 120
local COLOUR_SWATCH_H = 24
local SWATCH_TEXTURE = "Interface\\AddOns\\EpsilonLib\\Resources\\InterfaceSwatch"
local ICON_RIGHT_X = 3     -- px from a table's edge out to its border's outer edge
local NAME_LABEL_SIZE = 16
local NAME_TEXT_SIZE = 18
local SEARCHBAR_TEXTURE = "Interface\\AddOns\\EpsilonLib\\Resources\\ViewerSearchbar"

local function StyleNameBox(editBox)
	if not editBox or editBox.BorderMiddle then return end
	for _, key in ipairs({ "Left", "Middle", "Right" }) do
		if editBox[key] then editBox[key]:Hide() end
	end
	editBox:SetHeight(NAME_BOX_HEIGHT)
	editBox:SetTextInsets(6, 8, 0, 0)
	local h = NAME_BOX_HEIGHT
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

local function DressScrollList(container)
	local sf = container.scrollFrame
	local upper = sf.GetUpperShadowTexture and sf:GetUpperShadowTexture()
	if upper then
		upper:Hide()
	end
	local lower = sf.GetLowerShadowTexture and sf:GetLowerShadowTexture()
	if lower then
		lower:Hide()
	end
	sf:ClearAllPoints()
	sf:SetPoint("TOPLEFT", container, "TOPLEFT", 12, 0)
	sf:SetPoint("BOTTOMRIGHT", container, "BOTTOMRIGHT", -30, 0)
	EpsilonEnsembles_UseViewerScrollBar(container)
	-- Scrollbar hugs the container's right edge, leaving a gap between it
	-- and the list text (the Type column on page 1 gets its own room).
	local slider = container.viewerSlider
	if slider then
		slider:ClearAllPoints()
		slider:SetPoint("TOPRIGHT", container, "TOPRIGHT", 0, 0)
		slider:SetPoint("BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0)
	end
end

--------------------------------------------------------------------------
-- Component list (page 1): a tree of item group headers and their
-- components, with dynamic row visuals. Set up on the first refresh, when
-- the window is on screen, like the Page 2 tree (see OnTabClick).
-- The view's own indent is 0: headers and components span the same width,
-- so the Type column lines up; the rows indent their own content.
-- No fixed element extent: a fixed extent would override the calculator
-- that makes room for the page break above a group header.
--------------------------------------------------------------------------
function ensureComponentList()
	if componentListReady or not createWindow then
		return
	end
	componentListReady = true
	local list = createWindow.Page1.ComponentBox.List
	local compView = CreateScrollBoxListTreeListView(0)
	ScrollUtil.InitScrollBoxListWithScrollBar(list.scrollFrame, list.scrollBar, compView)
	compView:SetElementFactory(function(factory, node)
		local button = factory("Button")
		local data = node:GetData()
		if data.kind == "group" then
			componentGroupInitializer(button, data, node)
		else
			componentEntryInitializer(button, data)
		end
	end)
	compView:SetElementExtentCalculator(componentRowExtent)
	compView:SetDataProvider(componentDataProvider)
	DressScrollList(list)
end

-- ===========================================================================
--  Inline save status
-- ===========================================================================
--  Save feedback shown directly above the Save button — in context, at the
--  point of action (UIUXSuggestions.md: no screen-center warnings, no chat
--  prints). The font string is created in OnLoad once the window exists.

local SAVE_STATUS_HOLD = 3   -- seconds at full alpha
local SAVE_STATUS_FADE = 0.5 -- seconds fading to transparent

--- Show (or restart) the inline status. Cancels any running hold/fade so
--- repeated messages neither stack nor cut the fade short.
local function ShowSaveStatus(msg)
	local status = createWindow and createWindow.saveStatus
	if not status then
		return
	end
	status.fade:Stop()
	if status.holdTimer then
		status.holdTimer:Cancel()
		status.holdTimer = nil
	end
	status.text:SetText(msg)
	status:SetAlpha(1)
	status:Show()
	status.holdTimer = C_Timer.NewTimer(SAVE_STATUS_HOLD, function()
		status.holdTimer = nil
		status.fade:Play()
	end)
end

--- The same status line for the other files (the import).
function EpsilonEnsembles:ShowEditorStatus(msg)
	ShowSaveStatus(msg)
end

-- ===========================================================================
--  Page 1 chrome: plain gold box border, dividers, type column
-- ===========================================================================
--  EpsilonGoldBorderFrameTemplateNoPortrait is a *window* border: its top
--  corners and its top edge carry the title row (a second band plus the
--  close-button ornament), which is wrong around a list. This layout builds a
--  plain box out of the same art family using only the plain (bottom) corner
--  and bottom-edge tiles, mirrored into the top half through texcoords
--  (txt > txb flips a piece vertically). Measured on the source tiles: the
--  plain band is 7px, at cols 11-17 / rows 124-130 of the 132px corner tile.
--  The x/y offsets put the band 2px outside / 4px inside the frame edge, the
--  same straddle the window borders use.

local BORDER_ASSETS = "Interface/AddOns/EpsilonLib/Resources/"
local CORNER_TILES = BORDER_ASSETS .. "frame_border_corners"
local HORZ_TILES = BORDER_ASSETS .. "frame_border_horizontal"
local VERT_TILES = BORDER_ASSETS .. "frame_border_vertical"
local PIECE_SIZE = 132

local function setupBorderPiece(_, piece, _, pieceLayout)
	piece:SetTexture(pieceLayout.tex, true, true)
	piece:SetHorizTile(pieceLayout.tilesHorizontally or false)
	piece:SetVertTile(pieceLayout.tilesVertically or false)
	-- 4-arg SetTexCoord: left > right / top > bottom mirror the piece.
	piece:SetTexCoord(pieceLayout.txl or 0, pieceLayout.txr or 1,
		pieceLayout.txt or 0, pieceLayout.txb or 1)
	piece:SetSize(pieceLayout.width or PIECE_SIZE, pieceLayout.height or PIECE_SIZE)
end

NineSliceUtil.AddLayout("EpsilonGoldBorderBoxTemplate", {
	setupPieceVisualsFunction = setupBorderPiece,
	-- Plain bottom-left / bottom-right art, flipped vertically for the top
	-- corners so no title row is drawn.
	TopLeftCorner = { tex = CORNER_TILES, txl = 0.00195312, txr = 0.259766, txt = 0.259766, txb = 0.00195312, x = -13, y = 3 },
	TopRightCorner = { tex = CORNER_TILES, txl = 0.392578, txr = 0.521484, txt = 0.259766, txb = 0.00195312, x = 4, y = 3, width = PIECE_SIZE / 2 },
	BottomLeftCorner = { tex = CORNER_TILES, txl = 0.00195312, txr = 0.259766, txt = 0.00195312, txb = 0.259766, x = -13, y = -3 },
	BottomRightCorner = { tex = CORNER_TILES, txl = 0.392578, txr = 0.521484, txt = 0.00195312, txb = 0.259766, x = 4, y = -3, width = PIECE_SIZE / 2 },
	TopEdge = { tex = HORZ_TILES, txl = 0, txr = 1, txt = 0.259766, txb = 0.00195312, tilesHorizontally = true },
	BottomEdge = { tex = HORZ_TILES, txl = 0, txr = 1, txt = 0.00195312, txb = 0.259766, tilesHorizontally = true },
	LeftEdge = { tex = VERT_TILES, txl = 0.00195312, txr = 0.259766, txt = 0, txb = 1, tilesVertically = true },
	RightEdge = { tex = VERT_TILES, txl = 0.263672, txr = 0.521484, txt = 0, txb = 1, tilesVertically = true },
})

-- Epsilon Always box: the plain bottom corners and bottom edge of the Always
-- window art (uiframemetal*), mirrored for the top, drawn at half size.
-- Measured on the 190x200 corner tile: the band runs 30-40px in from the
-- left and 14-26px up from the bottom, so at half size its centre sits ~17px
-- in and ~10px up; the offsets below centre the band on the box edge.
local ALWAYS_CORNERS = BORDER_ASSETS .. "uiframemetal2xc60"
local ALWAYS_HORZ = BORDER_ASSETS .. "uiframemetalhorizontal2xc60"
local ALWAYS_VERT = BORDER_ASSETS .. "uiframemetalvertical2xc60"
local ALWAYS_SCALE = 0.5
local ALWAYS_CORNER_W, ALWAYS_CORNER_H = 190 * ALWAYS_SCALE, 200 * ALWAYS_SCALE
-- The corner tiles carry a small notch in their vertical band ~90px up from
-- the bottom; only the bottom 96 rows (the corner itself) are used, and the
-- plain edge tiles fill the rest.
local ALWAYS_CORNER_ROWS = 96
local ALWAYS_CORNER_CROP_H = ALWAYS_CORNER_ROWS * ALWAYS_SCALE
local CORNER_BL_TOP = (1 + 200 - ALWAYS_CORNER_ROWS) / 512
local CORNER_BL_BOTTOM = 0.392578125
local CORNER_BR_TOP = (203 + 200 - ALWAYS_CORNER_ROWS) / 512
local CORNER_BR_BOTTOM = 0.787109375
local ALWAYS_BAND_X, ALWAYS_BAND_Y = 16, 9
-- The right-hand tiles are not mirrors of the left: their band sits 10px from
-- the tile's right edge (5px at half size), so the right side needs its own
-- offset to land the band on the box edge.
local ALWAYS_BAND_X_RIGHT = 4

NineSliceUtil.AddLayout("EpsilonAlwaysBoxTemplate", {
	setupPieceVisualsFunction = setupBorderPiece,
	TopLeftCorner = { tex = ALWAYS_CORNERS, txl = 0.0009765625, txr = 0.1865234375, txt = CORNER_BL_BOTTOM, txb = CORNER_BL_TOP, width = ALWAYS_CORNER_W, height = ALWAYS_CORNER_CROP_H, x = -ALWAYS_BAND_X, y = ALWAYS_BAND_Y },
	TopRightCorner = { tex = ALWAYS_CORNERS, txl = 0.0009765625, txr = 0.1865234375, txt = CORNER_BR_BOTTOM, txb = CORNER_BR_TOP, width = ALWAYS_CORNER_W, height = ALWAYS_CORNER_CROP_H, x = ALWAYS_BAND_X_RIGHT, y = ALWAYS_BAND_Y },
	BottomLeftCorner = { tex = ALWAYS_CORNERS, txl = 0.0009765625, txr = 0.1865234375, txt = CORNER_BL_TOP, txb = CORNER_BL_BOTTOM, width = ALWAYS_CORNER_W, height = ALWAYS_CORNER_CROP_H, x = -ALWAYS_BAND_X, y = -ALWAYS_BAND_Y },
	BottomRightCorner = { tex = ALWAYS_CORNERS, txl = 0.0009765625, txr = 0.1865234375, txt = CORNER_BR_TOP, txb = CORNER_BR_BOTTOM, width = ALWAYS_CORNER_W, height = ALWAYS_CORNER_CROP_H, x = ALWAYS_BAND_X_RIGHT, y = -ALWAYS_BAND_Y },
	TopEdge = { tex = ALWAYS_HORZ, txl = 0, txr = 1, txt = 0.392578125, txb = 0.001953125, height = ALWAYS_CORNER_H, tilesHorizontally = true },
	BottomEdge = { tex = ALWAYS_HORZ, txl = 0, txr = 1, txt = 0.001953125, txb = 0.392578125, height = ALWAYS_CORNER_H, tilesHorizontally = true },
	LeftEdge = { tex = ALWAYS_VERT, txl = 0.001953125, txr = 0.373046875, txt = 0, txb = 1, width = ALWAYS_CORNER_W, tilesVertically = true },
	RightEdge = { tex = ALWAYS_VERT, txl = 0.376953125, txr = 0.748046875, txt = 0, txb = 1, width = ALWAYS_CORNER_W, tilesVertically = true },
})

local BOX_BACKGROUND_ALPHA = 0.8
local CHAR_BOX_BORDER_SCALE = 0.7 -- character geosets frame: thinner gold edges

local LABEL_ROW_HEIGHT = 38  -- px from a box's top edge down to the label rule
local BOX_TOP_BAND = 3        -- px of the box top band visible inside the box
local LABEL_CENTER_Y = (BOX_TOP_BAND + LABEL_ROW_HEIGHT) / 2 -- header text centre, px below the box top
local LIST_INSET = 10        -- px between a list and its box edge (matches the XML anchors)
local TYPE_COLUMN = 120      -- px reserved for the type column, from the list's right edge

-- Divider art: thin crops out of the border band itself, so a divider has
-- exactly the band's colour and shading. The band sits at rows 126-130 of
-- frame_border_horizontal and cols 12-16 of frame_border_vertical.
-- Always band crops (rows 173-189 of uiframemetalhorizontal2xc60, cols
-- 28-44 of uiframemetalvertical2xc60), drawn at the box's half scale.
local H_RULE_HEIGHT = 8
local H_RULE_TEX_TOP = 173 / 512
local H_RULE_TEX_BOTTOM = 189 / 512
local V_RULE_WIDTH = 8
local V_RULE_TEX_LEFT = 28 / 512
local V_RULE_TEX_RIGHT = 44 / 512

-- ===========================================================================
--  Create window mixin
-- ===========================================================================

EpsilonEnsemblesCreateWindowMixin = {}

function EpsilonEnsemblesCreateWindowMixin:OnLoad()
	ButtonFrameTemplate_HidePortrait(self)
	ButtonFrameTemplate_HideAttic(self)
	ButtonFrameTemplate_HideButtonBar(self)

	-- The editor is part of the main window, which grows to hold it and
	-- draws the border, title bar, close button and background around both
	-- (MainFrame.lua, window layout). The template's own chrome is hidden,
	-- and with no background of its own the editor leaves dragging to the
	-- main window.
	self.NineSlice:Hide()
	self.Bg:Hide()
	self.TitleBg:Hide()
	self.TitleText:Hide()
	self.CloseButton:Hide()
	self.Inset:Hide()
	-- Contents 20% smaller than the XML sizes; the tabs keep their normal
	-- size. Scaled children keep their anchor offsets, which then shrink
	-- with them.
	self:SetSize(self:GetWidth() * EDITOR_SCALE, self:GetHeight() * EDITOR_SCALE)
	for _, key in ipairs({ "Page1", "Page2" }) do
		if self[key] then self[key]:SetScale(EDITOR_SCALE) end
	end
	-- Bottom buttons ~12% larger than the rest of the contents; at this scale
	-- a gap of about 10px remains between Export and Discard Changes.
	for _, key in ipairs({ "AddItemButton", "RemoveComponentButton", "ExportButton",
		"ResetGeosetsButton", "ReloadGeosetsButton", "DiscardChangesButton", "SaveButton" }) do
		if self[key] then self[key]:SetScale(BUTTON_SCALE) end
	end
	-- Character Geosets tab: Reload / Reset take the place of Add Item /
	-- Remove Component, so Export keeps its gap on both tabs. Reload is a
	-- little wider than Add Item so its label fits; Reset ends where Remove
	-- Component ends.
	self.ReloadGeosetsButton:ClearAllPoints()
	self.ReloadGeosetsButton:SetPoint("BOTTOMLEFT", self.AddItemButton, "BOTTOMLEFT")
	self.ReloadGeosetsButton:SetSize(RELOAD_GEOSETS_WIDTH, self.AddItemButton:GetHeight())
	self.ResetGeosetsButton:ClearAllPoints()
	self.ResetGeosetsButton:SetPoint("LEFT", self.ReloadGeosetsButton, "RIGHT", BOTTOM_BUTTON_GAP, 0)
	self.ResetGeosetsButton:SetPoint("RIGHT", self.RemoveComponentButton, "RIGHT")
	self.ResetGeosetsButton:SetHeight(self.RemoveComponentButton:GetHeight())
	-- Greyed out, Discard Changes still says why on hover.
	self.DiscardChangesButton:SetMotionScriptsWhileDisabled(true)
	-- Save Ensemble ends on the Toggle Geosets table's outer border edge:
	-- Page1 sits 10 units in from the window, the table 5 more, and the border
	-- reaches ICON_RIGHT_X back out (all in Page1's scaled units).
	local saveRight = -(10 + 5 - ICON_RIGHT_X) * EDITOR_SCALE / BUTTON_SCALE
	self.SaveButton:ClearAllPoints()
	self.SaveButton:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", saveRight, 10)
	StyleNameBox(self.Page1.NameEditBox)
	-- Icon selector: the Viewer's gold icon frame (same 49:40 ratio as the
	-- ensemble list icons) and a glowing square while hovered.
	local iconButton = self.Page1.IconButton
	local iconFrame = iconButton:CreateTexture(nil, "OVERLAY")
	iconFrame:SetTexture("Interface\\AddOns\\EpsilonLib\\Resources\\ViewerIconFrame")
	local frameSize = iconButton:GetWidth() * 49 / 40
	iconFrame:SetSize(frameSize, frameSize)
	iconFrame:SetPoint("CENTER")
	iconButton.IconFrame = iconFrame
	iconButton:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	iconButton:GetHighlightTexture():SetAllPoints()
	-- Larger Name label and box text (the window is drawn at 80%).
	local labelFont, _, labelFlags = self.Page1.NameLabel:GetFont()
	if labelFont then self.Page1.NameLabel:SetFont(labelFont, NAME_LABEL_SIZE, labelFlags) end
	local boxFont, _, boxFlags = self.Page1.NameEditBox:GetFont()
	if boxFont then self.Page1.NameEditBox:SetFont(boxFont, NAME_TEXT_SIZE, boxFlags) end

	-- One plain gold box per table on page 1 (label row + list).
	local componentBox = self.Page1.ComponentBox
	local geosetBox = self.Page1.GeosetBox
	for _, box in ipairs({ componentBox, geosetBox }) do
		-- Header text centred between the box's top band and the label rule.
		local _, _, _, labelX = box.Label:GetPoint(1)
		box.Label:ClearAllPoints()
		box.Label:SetPoint("LEFT", box, "TOPLEFT", labelX or 22, -LABEL_CENTER_Y)
		NineSliceUtil.ApplyLayoutByName(box.NineSlice, "EpsilonAlwaysBoxTemplate")
		local background = box:CreateTexture(nil, "BACKGROUND", nil, -8)
		background:SetColorTexture(0, 0, 0, BOX_BACKGROUND_ALPHA)
		background:SetPoint("TOPLEFT", 2, -2)
		background:SetPoint("BOTTOMRIGHT", -2, 2)
		box.Background = background
	end

	-- Dividers live on their own frame: below the band (level 500) so their
	-- ends tuck under the border, above the list rows. They reuse the border
	-- art so their colour matches the band exactly.
	local rules = CreateFrame("Frame", nil, self.Page1)
	rules:SetAllPoints(self.Page1)
	rules:SetFrameLevel(componentBox.NineSlice:GetFrameLevel() - 10)

	-- Horizontal rule between each box's label row and its list, running the
	-- full box width.
	for _, box in ipairs({ componentBox, geosetBox }) do
		local rule = rules:CreateTexture(nil, "OVERLAY", nil, 2)
		rule:SetTexture(ALWAYS_HORZ)
		rule:SetHorizTile(true)
		rule:SetTexCoord(0, 1, H_RULE_TEX_TOP, H_RULE_TEX_BOTTOM)
		rule:SetHeight(H_RULE_HEIGHT)
		rule:SetPoint("TOPLEFT", box, "TOPLEFT", 0, -LABEL_ROW_HEIGHT)
		rule:SetPoint("TOPRIGHT", box, "TOPRIGHT", 0, -LABEL_ROW_HEIGHT)
	end

	-- Vertical rule between a component's name and its type: the full box
	-- height, drawn beneath the horizontal rule and the box border.
	local typeRule = rules:CreateTexture(nil, "OVERLAY", nil, 1)
	typeRule:SetTexture(ALWAYS_VERT)
	typeRule:SetVertTile(true)
	typeRule:SetTexCoord(V_RULE_TEX_LEFT, V_RULE_TEX_RIGHT, 0, 1)
	typeRule:SetWidth(V_RULE_WIDTH)
	typeRule:SetPoint("TOP", componentBox, "TOPRIGHT", -(TYPE_COLUMN + LIST_INSET), 0)
	typeRule:SetPoint("BOTTOM", componentBox, "BOTTOMRIGHT", -(TYPE_COLUMN + LIST_INSET), 0)

	-- Type column header, in the components label row.
	local typeHeader = rules:CreateFontString(nil, "OVERLAY", "EpsilonEnsemblesTableFont")
	typeHeader:SetText("Type")
	typeHeader:SetPoint("LEFT", componentBox, "TOPRIGHT",
		-(TYPE_COLUMN + LIST_INSET - V_RULE_WIDTH / 2 - TYPE_TEXT_GAP), -LABEL_CENTER_Y)

	-- Page 2: the character geoset list in the same table setup, with a
	-- thinner gold frame (the NineSlice drawn at CHAR_BOX_BORDER_SCALE).
	local charBox = self.Page2.CharacterBox
	charBox.NineSlice:SetScale(CHAR_BOX_BORDER_SCALE)
	NineSliceUtil.ApplyLayoutByName(charBox.NineSlice, "EpsilonAlwaysBoxTemplate")
	local charBg = charBox:CreateTexture(nil, "BACKGROUND", nil, -8)
	charBg:SetColorTexture(0, 0, 0, BOX_BACKGROUND_ALPHA)
	charBg:SetPoint("TOPLEFT", 2, -2)
	charBg:SetPoint("BOTTOMRIGHT", -2, 2)
	local charRule = charBox:CreateTexture(nil, "OVERLAY")
	charRule:SetTexture(ALWAYS_HORZ)
	charRule:SetHorizTile(true)
	charRule:SetTexCoord(0, 1, H_RULE_TEX_TOP, H_RULE_TEX_BOTTOM)
	charRule:SetHeight(H_RULE_HEIGHT * CHAR_BOX_BORDER_SCALE)
	charRule:SetPoint("TOPLEFT", charBox, "TOPLEFT", 0, -LABEL_ROW_HEIGHT)
	charRule:SetPoint("TOPRIGHT", charBox, "TOPRIGHT", 0, -LABEL_ROW_HEIGHT)
	local charLabel = self.Page2.CharacterGeosetsLabel
	-- Parented to the box so it draws above the box's black background.
	charLabel:SetParent(charBox)
	charLabel:SetDrawLayer("OVERLAY", 7)
	charLabel:ClearAllPoints()
	charLabel:SetPoint("LEFT", charBox, "TOPLEFT", 22, -LABEL_CENTER_Y)
	-- Legend at the right end of the title line: a faded bar for rows that
	-- come from the character, a bright one (gold caption) for rows this
	-- ensemble sets, drawn like the rows themselves.
	do
		local legendFont, _, legendFlags = charLabel:GetFont()
		local function sample(alpha)
			local tex = charBox:CreateTexture(nil, "OVERLAY")
			tex:SetTexture("Interface\\AddOns\\EpsilonLib\\Resources\\EpsiLib_Toggle_On.blp")
			tex:SetTexCoord(0.05, 0.95, 0.1, 0.9)
			tex:SetSize(CHAR_LEGEND_SAMPLE_W, CHAR_LEGEND_SAMPLE_H)
			tex:SetAlpha(alpha)
			return tex
		end
		local function caption(text, r, g, b)
			local fs = charBox:CreateFontString(nil, "OVERLAY", "EpsilonEnsemblesTableFont")
			fs:SetFont(legendFont, CHAR_LEGEND_FONT_SIZE, legendFlags)
			fs:SetTextColor(r, g, b)
			fs:SetText(text)
			return fs
		end
		local setCaption = caption("Set by this ensemble", NORMAL_FONT_COLOR:GetRGB())
		setCaption:SetPoint("RIGHT", charBox, "TOPRIGHT", -22, -LABEL_CENTER_Y)
		local setSample = sample(1)
		setSample:SetPoint("RIGHT", setCaption, "LEFT", -5, 0)
		local fromCaption = caption("From the character", 1, 1, 1)
		fromCaption:SetPoint("RIGHT", setSample, "LEFT", -12, 0)
		local fromSample = sample(CHAR_GEOSET_FADE_ALPHA)
		fromSample:SetPoint("RIGHT", fromCaption, "LEFT", -5, 0)
	end

	createWindow = self

	-- Header "Type" label + inventory type button, between the name input
	-- and the icon. The label is created in Lua so it can chain-anchor to
	-- the editbox (XML layer FontStrings cannot forward-reference sibling
	-- frames); the button then anchors to the label so its width stays
	-- dynamic, and the icon anchors to the button in XML.
	local typeLabel = self.Page1:CreateFontString(nil, "OVERLAY", "EpsilonEnsemblesTableFont")
	typeLabel:SetText("Type:")
	-- Same face, size and colour as the Name: label.
	typeLabel:SetFont(self.Page1.NameLabel:GetFont())
	typeLabel:SetTextColor(self.Page1.NameLabel:GetTextColor())
	self.Page1.typeLabel = typeLabel

	-- Header, one row above the tables, every piece on one vertical centre
	-- with one gap between neighbours, in the order Name, Type, Icon, Colour:
	--   Name: [Name box ..........] Type: [Type button] [icon] [swatch]
	-- Laid out from the right: the swatch ends on the Toggle Geosets table's
	-- outer edge, and the Name box stretches to fill up to Type:. The gap is
	-- the space between the two tables' outer border edges.
	local page = self.Page1
	local _, _, _, tableGap = page.GeosetBox:GetPoint(1)
	local gap = (tableGap or 12) - 2 * ICON_RIGHT_X
	local iconFrameOverhang = (page.IconButton:GetWidth() * 49 / 40 - page.IconButton:GetWidth()) / 2

	local swatch = CreateFrame("Button", nil, page)
	swatch:SetSize(COLOUR_SWATCH_W, COLOUR_SWATCH_H)
	swatch:SetPoint("RIGHT", page.GeosetBox, "TOPRIGHT", ICON_RIGHT_X, HEADER_ROW_Y)
	swatch.tex = swatch:CreateTexture(nil, "ARTWORK")
	swatch.tex:SetAllPoints()
	swatch.tex:SetTexture(SWATCH_TEXTURE)
	local swatchHighlight = swatch:CreateTexture(nil, "HIGHLIGHT")
	swatchHighlight:SetAllPoints()
	swatchHighlight:SetTexture(SWATCH_TEXTURE)
	swatchHighlight:SetBlendMode("ADD")
	swatchHighlight:SetAlpha(0.35)
	swatch:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	swatch:SetScript("OnClick", function(_, mouseButton)
		if mouseButton == "RightButton" then
			createWindow.entryColour = nil
			EpsilonEnsembles:UpdateColourSwatch()
			return
		end
		if not EpsilonLibColourPicker_Open then
			print("|cff33ff99Epsilon Ensembles:|r The colour picker needs EpsilonLib.")
			return
		end
		EpsilonLibColourPicker_Open(function(hex)
			createWindow.entryColour = hex
			EpsilonEnsembles:UpdateColourSwatch()
		end, nil, true, true)
	end)
	swatch:SetScript("OnEnter", function(btn)
		GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
		GameTooltip:SetText("Ensemble Colour")
		GameTooltip:AddLine("Tints this ensemble's panel in the list.", 1, 1, 1, true)
		GameTooltip:AddLine("Right-click to reset", 0.67, 0.67, 0.67)
		GameTooltip:Show()
	end)
	swatch:SetScript("OnLeave", GameTooltip_Hide)
	page.ColourSwatch = swatch

	page.NameLabel:ClearAllPoints()
	page.NameLabel:SetPoint("LEFT", page.ComponentBox, "TOPLEFT", NAME_LABEL_X, HEADER_ROW_Y)
	page.NameEditBox:ClearAllPoints()
	page.NameEditBox:SetPoint("LEFT", page.NameLabel, "RIGHT", gap, 0)
	page.IconButton:ClearAllPoints()
	page.IconButton:SetPoint("RIGHT", swatch, "LEFT", -(gap + iconFrameOverhang), 0)
	page.InventoryTypeButton:ClearAllPoints()
	page.InventoryTypeButton:SetWidth(TYPE_BUTTON_W)
	page.InventoryTypeButton:SetPoint("RIGHT", page.IconButton, "LEFT", -(gap + iconFrameOverhang), 0)
	typeLabel:ClearAllPoints()
	typeLabel:SetPoint("RIGHT", page.InventoryTypeButton, "LEFT", -gap, 0)
	page.NameEditBox:SetPoint("RIGHT", typeLabel, "LEFT", -gap, 0)
	EpsilonEnsembles:UpdateColourSwatch()

	-- Inventory type is a forge-internal concept: explain it on hover
	-- (UIUXSuggestions.md).
	self.Page1.InventoryTypeButton:SetScript("OnEnter", function(btn)
		GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
		GameTooltip:SetText("Ensemble Item Type")
		GameTooltip:AddLine("Determines the equip slot of the ensemble item created when saving.", nil, nil, nil, true)
		GameTooltip:Show()
	end)
	self.Page1.InventoryTypeButton:SetScript("OnLeave", GameTooltip_Hide)

	-- Inline save status: red text shown by ShowSaveStatus (validation +
	-- save errors). One line, centred in the strip between the tables and
	-- the bottom buttons and ending at Save Ensemble's right edge, so it
	-- stays inside the window. Kept above the table borders, which would
	-- otherwise cover it if a larger font ever reached them.
	local status = CreateFrame("Frame", nil, self)
	status:SetScale(EDITOR_SCALE)
	status:SetPoint("TOPLEFT", self.Page1.ComponentBox, "BOTTOMLEFT")
	status:SetPoint("BOTTOMRIGHT", self.SaveButton, "TOPRIGHT")
	status:SetFrameLevel(self.Page1.ComponentBox.NineSlice:GetFrameLevel() + 1)
	status.text = status:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	status.text:SetPoint("LEFT")
	status.text:SetPoint("RIGHT")
	status.text:SetJustifyH("RIGHT")
	status.text:SetWordWrap(false)
	status.text:SetTextColor(1, 0.35, 0.35)
	status.fade = status:CreateAnimationGroup()
	status.fade:SetToFinalAlpha(true)
	local fadeAnim = status.fade:CreateAnimation("Alpha")
	fadeAnim:SetFromAlpha(1)
	fadeAnim:SetToAlpha(0)
	fadeAnim:SetDuration(SAVE_STATUS_FADE)
	status.fade:SetScript("OnFinished", function() status:Hide() end)
	status:Hide()
	self.saveStatus = status

	-- Remove needs a selection; kept disabled otherwise.
	self.RemoveComponentButton:SetEnabled(false)

	-- Tabs via Blizzard PanelTemplates library.
	PanelTemplates_SetNumTabs(self, 2)
	PanelTemplates_SetTab(self, 1)
	EpsilonEnsembles_UseViewerTabs(self)
	-- The tabs hang from the right end of the bottom edge, which is also
	-- the main window's right end; the list's own tabs sit under the list.
	-- Laid out from the right, because the tabs size themselves to their
	-- text.
	self.tab2:ClearAllPoints()
	self.tab2:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", -20, -31)
	self.tab1:ClearAllPoints()
	self.tab1:SetPoint("RIGHT", self.tab2, "LEFT", -2, 0)

	-- The component list (page 1) is set up on its first refresh: see
	-- ensureComponentList.
	-- Its item group headers name their item; redraw them when the client
	-- finishes loading a name it did not have yet.
	self:RegisterEvent("GET_ITEM_INFO_RECEIVED")
	self:SetScript("OnEvent", function(_, _, itemId, success)
		if itemId and pendingItemNames[itemId] then
			pendingItemNames[itemId] = nil
			if success then
				refreshComponentGroupTitles()
			end
		end
	end)

	-- Geoset list (page 1): checkbutton with dynamic visuals.
	-- 2px between toggle rows (top, bottom, left, right padding, spacing).
	local geoView = CreateScrollBoxListLinearView(0, 0, 0, 0, 2)
	ScrollUtil.InitScrollBoxListWithScrollBar(
		self.Page1.GeosetBox.List.scrollFrame,
		self.Page1.GeosetBox.List.scrollBar,
		geoView
	)
	geoView:SetElementFactory(function(factory, elementData)
		local button = factory("CheckButton")
		if button._mode then
			-- Cross-pool recycle from character-geoset view; force full re-init
			button._init = nil
			button._mode = nil
		end
		geosetEntryInitializer(button, elementData)
	end)
	geoView:SetElementExtent(GEOSET_ROW_HEIGHT)
	geoView:SetDataProvider(geosetDataProvider)
	DressScrollList(self.Page1.GeosetBox.List)
	-- Toggle rows run from just inside the table's left border to just short
	-- of the scrollbar (the list sits 10 units in from the box; its slider
	-- takes the right-most 15).
	do
		local list = self.Page1.GeosetBox.List
		local sf = list.scrollFrame
		sf:ClearAllPoints()
		sf:SetPoint("TOPLEFT", list, "TOPLEFT", GEOSET_ROW_LEFT, 0)
		sf:SetPoint("BOTTOMRIGHT", list, "BOTTOMRIGHT", -GEOSET_ROW_RIGHT, 0)
	end
end

--------------------------------------------------------------------------
-- Tab click: switch pages + lazy-load character geosets on first visit.
-- Page 2 ScrollBox is lazy-initialized here because it requires a visible
-- parent for proper layout; OnLoad runs while Page 2 is hidden.
--------------------------------------------------------------------------
function EpsilonEnsemblesCreateWindowMixin:OnTabClick(id)
	PanelTemplates_SetTab(self, id)
	if id == 1 then
		self.Page1:Show()
		self.Page2:Hide()
		EpsilonEnsembles:UpdateBottomButtons(1)
	else
		self.Page1:Hide()
		self.Page2:Show()
		if not page2ScrollBoxReady then
			page2ScrollBoxReady = true
			local cgView = CreateScrollBoxListTreeListView()
			ScrollUtil.InitScrollBoxListWithScrollBar(
				self.Page2.CharacterGeosetList.scrollFrame,
				self.Page2.CharacterGeosetList.scrollBar,
				cgView
			)
			cgView:SetElementExtent(CHAR_ROW_HEIGHT)
			if cgView.SetElementExtentCalculator then
				cgView:SetElementExtentCalculator(charGeosetRowExtent)
			end
			cgView:SetElementFactory(function(factory, node)
				local button = factory("CheckButton")
				local data = node:GetData()
				if data.kind == "header" then
					charGeosetHeaderInitializer(button, data, node)
				else
					charGeosetEntryInitializer(button, data, node)
				end
			end)
			cgView:SetDataProvider(charGeosetDataProvider)
			DressScrollList(self.Page2.CharacterGeosetList)
		end
		if not createWindow.charGeosetCatalog then
			EpsilonEnsembles:LoadCreateCharacterGeosets()
		else
			EpsilonEnsembles:RefreshCreateCharacterGeosets(currentEnsemble, createWindow.charGeosetCatalog)
		end
		EpsilonEnsembles:UpdateBottomButtons(2)
	end
	-- The main window's list arrow sits in a different spot on each page.
	EpsilonEnsembles:UpdateWindowLayout()
end

--------------------------------------------------------------------------
-- The main window's list arrow. While the list is hidden the arrow sits at
-- the editor's top left corner: left of "Name:" on page 1, and at the start
-- of the table's label row on page 2 (the table reaches up to where page 1
-- has its header row). The label next to it moves right to make room.
--------------------------------------------------------------------------
local LIST_ARROW_ROOM_NAME = 25   -- px the "Name:" label moves right (page units)
local LIST_ARROW_ROOM_LABEL = 21  -- px the "Character Geosets" label moves right

--- Arrow position: its top left corner from the editor's top left corner,
--- in the main window's units.
---@return number x, number y
function EpsilonEnsembles:GetEditorListArrowOffset()
	if createWindow and createWindow.selectedTab == 2 then
		return 14, -34.4
	end
	return 8, -34.4
end

---@param reserved boolean  true while the arrow sits in the editor
function EpsilonEnsembles:SetEditorListArrowRoom(reserved)
	if not createWindow then
		return
	end
	local page = createWindow.Page1
	page.NameLabel:SetPoint("LEFT", page.ComponentBox, "TOPLEFT",
		NAME_LABEL_X + (reserved and LIST_ARROW_ROOM_NAME or 0), HEADER_ROW_Y)
	local page2 = createWindow.Page2
	page2.CharacterGeosetsLabel:SetPoint("LEFT", page2.CharacterBox, "TOPLEFT",
		22 + (reserved and LIST_ARROW_ROOM_LABEL or 0), -LABEL_CENTER_Y)
end

function EpsilonEnsemblesCreateWindowMixin:OnShow()
	EpsilonEnsembles:UpdateWindowLayout()
end

function EpsilonEnsemblesCreateWindowMixin:OnNameChanged()
	-- Name lives in the EditBox; read at save time (sole source of truth).
end

function EpsilonEnsemblesCreateWindowMixin:OnAddIcon()
	local returnFunc = function(_, _, fileID)
		if not createWindow then
			return
		end
		createWindow.iconFileID = fileID
		-- Any pick — questionmark included — satisfies the save gate.
		createWindow.iconPicked = true
		createWindow.Page1.IconButton.NormalTexture:SetTexture(fileID)
	end
	EpsilonLibIconPicker_Open(returnFunc, true)
end

-------------------------------------------------------------------------------
-- Inventory type dropdown: scrollable menu below the button, current
-- selection checked. Selection lives on createWindow (like iconFileID) and
-- is read at save time.
-------------------------------------------------------------------------------
function EpsilonEnsemblesCreateWindowMixin:OnInventoryTypeClick()
	-- Toggle: clicking the button while its menu is open closes it (same
	-- pattern as LibScrollableDropdown:AttachToButton).
	if LibScrollableDropdown.currentParent == self then
		LibScrollableDropdown:CloseAll()
		return
	end
	local menuData = {}
	for _, opt in ipairs(INVENTORY_TYPE_OPTIONS) do
		menuData[#menuData + 1] = LibScrollableDropdown:CreateButton(opt.name, function()
			createWindow.inventoryType = opt.value
			createWindow.inventoryTypePicked = true
			createWindow.Page1.InventoryTypeButton:SetText(opt.name)
		end, opt.value == createWindow.inventoryType)
	end
	LibScrollableDropdown:Open(self, menuData, "TOPLEFT", "BOTTOMLEFT", 0, 0)
end

function EpsilonEnsemblesCreateWindowMixin:OnAddItem()
	local win = createWindow and createWindow.AddItemWindow
	if not win then
		return
	end
	if win:IsVisible() then
		win:Hide()
	else
		win:Show()
	end
end

-- Closing the create window closes its Add Item child, keeping the
-- OnAddItem toggle in sync. A close not caused by a successful save leaves
-- the scratch ensemble (slot 0) with its content; the create button then
-- offers to continue it instead of silently wiping on the next click. The
-- label is only changed for a close of the scratch editor: closing an
-- existing ensemble's editor must not show "Resume unsaved work" (same
-- gate the resume popup uses).
function EpsilonEnsemblesCreateWindowMixin:OnHide()
	stopGeosetRecheck()
	if self.AddItemWindow then
		self.AddItemWindow:Hide()
	end
	if savedHide then
		savedHide = false
	elseif EpsilonEnsembles:ScratchHasContent() then
		EpsilonEnsembles:SetCreateButtonUnsavedText()
	end
	-- The main window returns to its list-only size.
	EpsilonEnsembles:UpdateWindowLayout()
end

--------------------------------------------------------------------------
-- Reset Geosets (page 2): toggles all character geoset overrides off by
-- calling ToggleCharacterGeoset with the ensemble id only, no geoset id.
--------------------------------------------------------------------------
function EpsilonEnsemblesCreateWindowMixin:OnResetGeosets()
	if not currentEnsemble then
		return
	end
	currentEnsemble = currentEnsemble:ToggleCharacterGeoset()
	EpsilonEnsembles:RefreshCreateCharacterGeosets(currentEnsemble, createWindow.charGeosetCatalog)
	EpsilonEnsembles:EquipPreview(currentEnsemble)
end

--------------------------------------------------------------------------
-- Reload Geosets (page 2): re-query the live player model via
-- C_Ensemble.GetCharacterGeoset and repopulate the whole tree. The refresh
-- flushes the data provider and re-inserts every node, merged with the
-- ensemble's current overrides.
--------------------------------------------------------------------------
function EpsilonEnsemblesCreateWindowMixin:OnReloadGeosets()
	if not createWindow.charGeosetCatalog then
		return
	end
	createWindow.charGeosetCatalog = Ensemble.GetCharacterGeosets(EpsilonEnsembles:GetPreviewActor())
	createWindow.charGeosetLabels = getCharGeosetLabels()
	EpsilonEnsembles:RefreshCreateCharacterGeosets(currentEnsemble, createWindow.charGeosetCatalog)
end

function EpsilonEnsemblesCreateWindowMixin:OnExport()
	local ens = EpsilonEnsembles:GetCurrentEnsemble()
	if not ens then
		return
	end
	local payload = Api.Export(ens.data)
	if not payload then
		return
	end
	EpsilonEnsembles.Ui.ImportExport.ShowExport(ens.data.name, payload)
end

function EpsilonEnsemblesCreateWindowMixin:OnRemoveComponent()
	if not currentEnsemble or not createWindow.selectedEntry then
		return
	end
	local entry = createWindow.selectedEntry
	currentEnsemble = currentEnsemble:RemoveComponent(entry.componentIndex, entry.isTexture)
	createWindow.selectedEntry = nil
	updateRemoveButtonState()
	geosetDataProvider:Flush()
	stopGeosetRecheck()
	EpsilonEnsembles:RefreshComponentList(currentEnsemble)
	-- Re-equip the updated ensemble; EquipPreview recreates the dressing
	-- room so the removed component cannot leak through.
	EpsilonEnsembles:EquipPreview(currentEnsemble)
end

-- ===========================================================================
--  Re-wear after a save
--
--  The server sends an ensemble's definition to the other players only when
--  its item is put on (or when a player enters the phase); a save is answered
--  to the saver alone. So after a save of an ensemble whose item is worn, the
--  item is taken off into a bag and put back into the same slot. That is what
--  makes the others see the change.
--
--  The addon is never told the save's result: Api.SaveEnsemble reports an
--  update as done in the frame it is sent. That is enough here. The save is
--  on its way before the first item move is, and the item only goes back on
--  after the server answered that move.
--
--  Both item moves put the item on the cursor inside the client:
--  PickupInventoryItem shows it there, and EquipItemByName passes it over the
--  cursor on its way to the slot. The client crashes when the first thing put
--  on the cursor in a session has an icon that is not 32 or 64 pixels a side,
--  and an ensemble's icon comes from the icon picker, so it can be one. The
--  re-wear therefore only runs when the DLL says it guards the cursor icon
--  (Ensemble.IsCursorIconGuarded). Without the guard nothing is moved and the
--  player is told to take the item off and put it back on.
-- ===========================================================================

local REWEAR_STEP_TIMEOUT = 3 -- seconds the item may take to leave its slot, and then to be back in it
local REWEAR_POLL = 0.1       -- seconds between two looks at the slot
-- A save that changes the Type makes the server take the item off itself (it
-- no longer fits its slot). Nothing tells the addon when that has happened,
-- so a save that sent a Type waits this long before it looks at the slot.
local REWEAR_TYPE_SETTLE = 1
local REWEAR_SKIPPED_TEXT = "|cff33ff99Epsilon Ensembles:|r Saved. Others will see the change once you take the item off and put it back on."
local REWEAR_STUCK_TEXT = "|cff33ff99Epsilon Ensembles:|r Saved, but the item could not be put back on. It is in your bags: put it on by hand."

-- True when the DLL guards the client's cursor icon code, so the addon may
-- move an item by itself. False with a DLL that has no guard or does not
-- answer true, and with an EpsilonLib that cannot ask.
local function cursorIconGuarded()
	return Ensemble.IsCursorIconGuarded ~= nil and Ensemble.IsCursorIconGuarded()
end

-- The equipment slot the item is worn in, nil when it is not worn.
local function wornItemSlot(itemId)
	if not itemId or itemId == 0 then
		return nil
	end
	for slot = INVSLOT_FIRST_EQUIPPED, INVSLOT_LAST_EQUIPPED do
		if GetInventoryItemID("player", slot) == itemId then
			return slot
		end
	end
	return nil
end

-- The first bag with room that takes any item (bag family 0, as the stock
-- free slot count reads it); the backpack is bag 0.
local function bagWithRoom()
	for bag = BACKPACK_CONTAINER, NUM_BAG_SLOTS do
		local free, family = GetContainerNumFreeSlots(bag)
		if family == 0 and (free or 0) > 0 then
			return bag
		end
	end
	return nil
end

-- Takes the worn item off and puts it back into its slot. Does nothing when
-- the item is not worn. Says so in chat when it cannot be done now, or when
-- the item came off and did not go back on.
local function rewearItem(itemId)
	local slot = wornItemSlot(itemId)
	if not slot then
		return
	end
	if not cursorIconGuarded() then
		print(REWEAR_SKIPPED_TEXT)
		return
	end
	local bag = bagWithRoom()
	if not bag or InCombatLockdown() or GetCursorInfo() or IsInventoryItemLocked(slot) then
		print(REWEAR_SKIPPED_TEXT)
		return
	end
	local link = GetInventoryItemLink("player", slot)
	-- Off, the way the stock equipment manager unequips: pick the item up,
	-- then hand it to the bag.
	PickupInventoryItem(slot)
	if bag == BACKPACK_CONTAINER then
		PutItemInBackpack()
	else
		PutItemInBag(bag + CONTAINER_BAG_OFFSET)
	end
	if GetCursorInfo() then
		-- The bag did not take it. Letting go leaves the item where it was.
		ClearCursor()
		print(REWEAR_SKIPPED_TEXT)
		return
	end
	-- On again once the slot is seen empty, which is the server's answer to
	-- the move above. EquipItemByName takes the item over the cursor as well,
	-- inside the client (it is the call behind the /equipslot command).
	local takenOff = false
	local deadline = GetTime() + REWEAR_STEP_TIMEOUT
	local function watch()
		local worn = GetInventoryItemID("player", slot) == itemId
		if not takenOff and not worn then
			takenOff = true
			deadline = GetTime() + REWEAR_STEP_TIMEOUT
			EquipItemByName(link or itemId, slot)
		elseif takenOff and worn then
			return
		elseif GetTime() >= deadline then
			print(takenOff and REWEAR_STUCK_TEXT or REWEAR_SKIPPED_TEXT)
			return
		end
		C_Timer.After(REWEAR_POLL, watch)
	end
	C_Timer.After(REWEAR_POLL, watch)
end

function EpsilonEnsemblesCreateWindowMixin:OnSave()
	if not currentEnsemble then
		return
	end
	if self.saving then
		return
	end
	local name = strtrim(createWindow.Page1.NameEditBox:GetText())
	local icon = createWindow.iconFileID
	local inventoryType = createWindow.inventoryType or DEFAULT_INVENTORY_TYPE
	-- An existing item keeps its type unless the user picked one in this
	-- editor session: 0 is the server's "no change". The button only shows
	-- what the client could find out about the item, which may be nothing.
	if currentEnsemble.data.ensembleId ~= 0 and not createWindow.inventoryTypePicked then
		inventoryType = 0
	end

	-- Require a non-empty name and a consciously picked icon (questionmark
	-- counts, but only when selected from the icon picker; opening the picker
	-- and closing it without a pick does not). Feedback inline + focus the
	-- offending control so the fix is one click away (error recovery,
	-- UIUXSuggestions.md).
	local missing = {}
	if name == "" then
		missing[#missing + 1] = "set a name"
	end
	if not createWindow.iconPicked then
		missing[#missing + 1] = "pick an icon"
	end
	if #missing > 0 then
		ShowSaveStatus("Please " .. table.concat(missing, " and ") .. ".")
		if name == "" then
			createWindow.Page1.NameEditBox:SetFocus()
		else
			self:OnAddIcon()
		end
		return
	end

	-- Saving state: the save call can block the main thread for a moment
	-- (To-Do freeze bug); disabling + relabeling before a one-frame delay
	-- lets the "Saving…" state actually paint (visibility of system status).
	-- self is the SaveButton here (OnClick method dispatch), so the button
	-- must be reached via createWindow.
	self.saving = true
	createWindow.SaveButton:Disable()
	createWindow.SaveButton:SetText("Saving…")
	EpsilonEnsembles:UpdateDiscardButton()
	-- Only an ensemble that existed before this save has an item that can be
	-- worn: a new one's item is forged by the save.
	local rewearItemId = currentEnsemble.data.ensembleId ~= 0 and currentEnsemble.data.itemId or nil
	local function finishSave(ok, ens)
		self.saving = false
		createWindow.SaveButton:Enable()
		createWindow.SaveButton:SetText("Save Ensemble")
		EpsilonEnsembles:UpdateDiscardButton()
		if not ok then
			return
		end
		if rewearItemId then
			-- In a timer, so nothing in it can stop the editor from closing.
			C_Timer.After(inventoryType ~= 0 and REWEAR_TYPE_SETTLE or 0, function()
				rewearItem(rewearItemId)
			end)
		end
		if ens then
			EpsilonEnsembles.Store(ens.data)
		end
		local savedId = (ens and ens.data.ensembleId) or (currentEnsemble and currentEnsemble.data.ensembleId)
		EpsilonEnsembles.SetEntryColour(savedId, createWindow.entryColour)
		EpsilonEnsembles:RefreshEnsemblesList()
		-- The close below is save-caused: OnHide must not flag the scratch
		-- as unsaved (the service wipes the scratch on the save result).
		savedHide = true
		EpsilonEnsembles:ResetCreateButtonText()
		createWindow:Hide()
	end
	C_Timer.After(0, function()
		Api.SaveEnsemble(currentEnsemble,
			function(ens) finishSave(true, ens) end,
			function(msg)
				finishSave(false)
				ShowSaveStatus("Save failed: " .. tostring(msg))
			end,
			name, icon, inventoryType)
	end)
end

-- ===========================================================================
--  Discard Changes
-- ===========================================================================
--  The editor changes the cached ensemble in place, so only the server still
--  has it as it was last saved. Discard Changes asks the server for that
--  copy again (C_Ensemble.Reload) and opens the editor on it, which drops
--  every change since the last save: pieces, geosets, name, icon, item type
--  and colour. A new ensemble has no saved copy, so the button is greyed out
--  until it is saved.

local DISCARD_POLL = 0.2   -- seconds between two looks for the saved copy
local DISCARD_TIMEOUT = 5  -- seconds before giving up on it

local discarding = false

local function discardAvailable()
	return Ensemble.CanReload ~= nil and Ensemble.CanReload()
end

local function canDiscard()
	return discardAvailable() and currentEnsemble ~= nil and currentEnsemble.data.ensembleId ~= 0
end

function EpsilonEnsembles:UpdateDiscardButton()
	local button = createWindow and createWindow.DiscardChangesButton
	if not button then
		return
	end
	button:SetEnabled(canDiscard() and not discarding and not createWindow.SaveButton.saving)
end

function EpsilonEnsemblesCreateWindowMixin:OnDiscardChangesEnter()
	GameTooltip:SetOwner(self, "ANCHOR_TOP")
	GameTooltip:SetText("Discard Changes")
	local line
	if not discardAvailable() then
		line = "Not available in this version."
	elseif not currentEnsemble or currentEnsemble.data.ensembleId == 0 then
		line = "This ensemble has not been saved yet."
	else
		line = "Undoes every change since this ensemble was last saved."
	end
	GameTooltip:AddLine(line, nil, nil, nil, true)
	GameTooltip:Show()
end

--- Asks the server for the saved copy and reopens the editor on it, on the
--- tab that was open. Gives up after DISCARD_TIMEOUT, and quietly when the
--- editor is closed or moves on to another ensemble meanwhile.
function EpsilonEnsembles:DiscardChanges()
	if discarding or not canDiscard() or createWindow.SaveButton.saving then
		return
	end
	local ensembleId = currentEnsemble.data.ensembleId
	if not Ensemble.Reload(ensembleId) then
		ShowSaveStatus("The saved ensemble could not be fetched. Try again.")
		return
	end
	discarding = true
	EpsilonEnsembles:UpdateDiscardButton()

	local waited = 0
	local function finish()
		discarding = false
		EpsilonEnsembles:UpdateDiscardButton()
	end
	local function watch()
		if not createWindow:IsShown() or not currentEnsemble
			or currentEnsemble.data.ensembleId ~= ensembleId then
			finish()
			return
		end
		if not Ensemble.IsReloading(ensembleId) then
			local saved = Ensemble.Query(ensembleId)
			if saved then
				local onGeosets = createWindow.selectedTab == 2
				discarding = false
				EpsilonEnsembles:InitCreateWindow(saved)
				if onGeosets then
					createWindow:OnTabClick(2)
				end
				return
			end
		end
		waited = waited + DISCARD_POLL
		if waited >= DISCARD_TIMEOUT then
			finish()
			ShowSaveStatus("The saved ensemble did not arrive. Try again.")
			return
		end
		C_Timer.After(DISCARD_POLL, watch)
	end
	C_Timer.After(DISCARD_POLL, watch)
end

function EpsilonEnsemblesCreateWindowMixin:OnDiscardChanges()
	if not canDiscard() then
		return
	end
	local name = currentEnsemble.data.name
	local hasName = name and name ~= ""
	EpsilonLib.Utils.GenericDialogs.CustomConfirmation({
		text = hasName and "Discard every change to %s since it was last saved?"
			or "Discard every change to this ensemble since it was last saved?",
		text_arg1 = hasName and name or nil,
		acceptText = "Discard Changes",
		cancelText = "Cancel",
		callback = function()
			EpsilonEnsembles:DiscardChanges()
		end,
	})
end
