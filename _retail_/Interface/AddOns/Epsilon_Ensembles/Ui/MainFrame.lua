-- ===========================================================================
--  Ui/MainFrame.lua — main frame controller
--
--  Owns the three scroll lists (my ensembles, public stub, character
--  geosets), tab switching, ensemble selection + preview equip, and the
--  create / share / equip button handlers.
--
--  Side-effect boundary: calls Ensemble class + EnsembleApi. Pure data
--  transforms go through Core.Data.
-- ===========================================================================

local _, EpsilonEnsembles               = ...

local Ensemble                          = EpsilonLib.Classes.Ensemble
local Api                               = EpsilonEnsembles.Api.EnsembleApi
local Data                              = EpsilonEnsembles.Core.Data

-- ===========================================================================
--  Module state
-- ===========================================================================

local mainFrame

-- Share / Get Item stay visible on the My Ensembles tab and are greyed out
-- until a saved ensemble (one with a carrier item) is selected. The Public
-- tab uses their strip for the search box, so they hide there. They belong
-- to the list's top strip and hide with the list (see the window layout).
local function updateSelectionButtonsShown()
	if not mainFrame then return end
	local shown = mainFrame.activeTab ~= 2 and mainFrame.rightPanel:IsShown()
	mainFrame.shareButton:SetShown(shown)
	mainFrame.getItemButton:SetShown(shown)
end

local function setSelectionButtons(enabled)
	if not mainFrame then return end
	updateSelectionButtonsShown()
	for _, btn in ipairs({ mainFrame.shareButton, mainFrame.getItemButton }) do
		btn:SetEnabled(enabled and true or false)
	end
end
local ensembleDataProvider              = CreateDataProvider()
local publicDataProvider                = CreateDataProvider()

-- Create button labels: normal state, and the state shown after the create
-- window was closed without saving (the scratch ensemble still has content).
local CREATE_BUTTON_TEXT_NEW            = "New Ensemble"
local CREATE_BUTTON_TEXT_UNSAVED        = "Resume"

-- Share / Get Item strip above the ensemble list: gap between the two buttons
-- and to the first list entry, and their common height.
local SELECTION_BUTTON_GAP              = 6
local SELECTION_BUTTON_HEIGHT           = 24

-- selectedEnsembleId lives on mainFrame (frame field) to avoid file-wide
-- mutable state.

-- Active main-frame tab: 1 = my ensembles, 2 = public. Stored on mainFrame
-- (frame field) alongside selectedEnsembleId.

-- Animation used to freeze the preview model on a still pose. 0 = stand;
-- the template also sets it at actor creation, but the async model load
-- restarts the idle animation (see resetDressingRoom).
local STAND_ANIMATION                   = 0
-- The model scene sits inside the metal border's band (inner edge 17px in
-- from the border art's edge) so the 3D render is clipped at the band; the
-- border frame extends BORDER_PAD past the scene on every side. The border's
-- outer edge keeps the 5px padding to the window.
local BORDER_PAD = 17
local SCENE_INSET = 5 + BORDER_PAD
-- Poses offered by the dressing room's animation dropdown (AnimationData ids).
local PREVIEW_ANIMATIONS = {
	{ text = "Stand", id = 0 },
	{ text = "Stop", id = 3 },
	{ text = "FacePose", id = 808 },
	-- WA* ids: each pose is followed by its Fly variant, so they step by 2.
	{ text = "WAGuardStand01", id = 1240 },
	{ text = "WAGuardStand02", id = 1242 },
	{ text = "WAGuardStand03", id = 1244 },
	{ text = "WAGuardStand04", id = 1246 },
	{ text = "WALean01", id = 1260 },
	{ text = "WALean02", id = 1262 },
	{ text = "WALean03", id = 1264 },
}

-- ===========================================================================
--  Entry mixins
-- ===========================================================================

EpsilonEnsemblesEnsembleEntryMixin      = {}

-- Textures used to indicate the selected state of an ensemble list entry.
-- Mirrors the normal/pushed textures defined on EpsiLib_IconListEntryTemplate.
local ENSEMBLE_ENTRY_TEXTURE_UNSELECTED =
"Interface/AddOns/Epsilon_Ensembles/Assets/Ensembles_Cell_Border_Unselected.blp"
local ENSEMBLE_ENTRY_TEXTURE_SELECTED   =
"Interface/AddOns/Epsilon_Ensembles/Assets/Ensembles_Cell_Border_Selected.blp"

-- Entry border: the Epsilon Viewer catalogue panel art (ViewerPanelBorder
-- with ViewerPanelCorner bottom-left and ViewerPanelCornerTop top-right),
-- all white so they take the ensemble's colour. Uncoloured ensembles use
-- EpsilonEnsembles.DEFAULT_ENTRY_COLOUR. A selected entry shows the original
-- prismatic border (Ensembles_Cell_Border_Selected) instead.
local ENTRY_ASSETS = "Interface\\AddOns\\EpsilonLib\\Resources\\"
local ENTRY_CORNER_ASPECT = 128 / 64
local ENTRY_SELECTED_ALPHA = 0.22
local PRISM_LEFT = 120 / 512
local PRISM_RIGHT = 392 / 512

local function setEntryBorder(button, selected)
	if not button or not button.border then return end
	local r, g, b = EpsilonEnsembles.HexToRGB(EpsilonEnsembles.GetEntryColour(button.ensembleId))
	button.border:SetVertexColor(r, g, b)
	button.corner:SetVertexColor(r, g, b)
	button.cornerTop:SetVertexColor(r, g, b)
	-- Selected: the original prismatic border art replaces the tinted panel
	-- border, untinted.
	selected = selected and true or false
	button.border:SetShown(not selected)
	button.corner:SetShown(not selected)
	button.cornerTop:SetShown(not selected)
	button.selectedBg:Hide()
	local prism = button.normalTexture
	if prism then
		prism:SetTexture(ENSEMBLE_ENTRY_TEXTURE_SELECTED)
		prism:SetVertexColor(1, 1, 1)
		-- Crop so the prismatic side lines (cols 120-392 of 512) sit on the
		-- panel's edges, matching the Viewer border's width.
		prism:SetTexCoord(PRISM_LEFT, PRISM_RIGHT, 0.2, 0.8)
		prism:SetAlpha(selected and 1 or 0)
	end
end

local function buildEntryBorder(button, height)
	if button.border then return end
	-- Draw order: panel art (BORDER) < icon (ARTWORK 1) < icon frame
	-- (OVERLAY). The prismatic border is the button's normal texture.
	if button.normalTexture then
		button.normalTexture:SetAlpha(0)
		button.normalTexture:SetDrawLayer("BORDER", 3)
	end
	if button.icon then button.icon:SetDrawLayer("ARTWORK", 1) end
	if button.iconFrame then button.iconFrame:SetDrawLayer("OVERLAY", 1) end
	button.selectedBg = button:CreateTexture(nil, "BORDER")
	button.selectedBg:SetAllPoints()
	button.selectedBg:Hide()
	button.border = button:CreateTexture(nil, "BORDER", nil, 1)
	button.border:SetTexture(ENTRY_ASSETS .. "ViewerPanelBorder")
	button.border:SetAllPoints()
	button.border:SetTexCoord(0, 1, 1, 0) -- flipped vertically
	local cornerW = height * ENTRY_CORNER_ASPECT
	button.corner = button:CreateTexture(nil, "BORDER", nil, 2)
	button.corner:SetTexture(ENTRY_ASSETS .. "ViewerPanelCorner")
	button.corner:SetTexCoord(0, 1, 1, 0)
	button.corner:SetSize(cornerW, height)
	button.corner:SetPoint("BOTTOMLEFT")
	button.cornerTop = button:CreateTexture(nil, "BORDER", nil, 2)
	button.cornerTop:SetTexture(ENTRY_ASSETS .. "ViewerPanelCornerTop")
	button.cornerTop:SetTexCoord(0, 1, 1, 0)
	button.cornerTop:SetSize(cornerW, height)
	button.cornerTop:SetPoint("TOPRIGHT")
end

-- Drop the inherited pushed texture (which flashes on mousedown); the
-- selected look is now driven by the entry's normal texture so it persists
-- until a different entry is clicked.
-- Entries are 56px tall. The framed icon is 46px (5px above and below):
-- ViewerIconFrame's visible art spans 60 of its 64px, so it is drawn at 49px,
-- and the icon's edge sits under the middle of the gold band (52 of 64px).
local ENTRY_HEIGHT = 56
local ENTRY_FRAME_SIZE = 49
local ENTRY_ICON_SIZE = 40
local ENTRY_ICON_LEFT = 12
local ENTRY_LABEL_SIZE = 15
local ANIM_DROPDOWN_WIDTH = 130
local ANIM_DROPDOWN_IDLE_ALPHA = 0.3
local ANIM_DROPDOWN_X = 6    -- UIDropDownMenu has ~16px of empty left padding
local ANIM_DROPDOWN_Y = 20   -- clears the dressing room's 32px border art
local ENTRY_LABEL_GAP = 12   -- px between the icon and the name
local ENTRY_LABEL_RIGHT = 34 -- px kept clear on the right for the delete icon

function EpsilonEnsemblesEnsembleEntryMixin:OnLoad()
	self:SetPushedTexture(nil)
	buildEntryBorder(self, ENTRY_HEIGHT)
	self.icon:ClearAllPoints()
	self.icon:SetSize(ENTRY_ICON_SIZE, ENTRY_ICON_SIZE)
	self.icon:SetPoint("LEFT", self, "LEFT", ENTRY_ICON_LEFT, 0)
	self.iconFrame:ClearAllPoints()
	self.iconFrame:SetSize(ENTRY_FRAME_SIZE, ENTRY_FRAME_SIZE)
	self.iconFrame:SetPoint("CENTER", self.icon, "CENTER")
	-- Larger name; long names wrap onto a second line. The label is centred
	-- vertically, so a wrapped name grows upwards and downwards evenly.
	local label = self.label
	if label then
		label:ClearAllPoints()
		label:SetPoint("LEFT", self.icon, "RIGHT", ENTRY_LABEL_GAP, 0)
		label:SetPoint("RIGHT", self, "RIGHT", -ENTRY_LABEL_RIGHT, 0)
		local font, _, flags = label:GetFont()
		label:SetFont(font or "Fonts\\FRIZQT__.TTF", ENTRY_LABEL_SIZE, flags)
		label:SetJustifyH("LEFT")
		label:SetJustifyV("MIDDLE")
		label:SetWordWrap(true)
		label:SetNonSpaceWrap(true)
		if label.SetMaxLines then label:SetMaxLines(2) end
	end
end

function EpsilonEnsemblesEnsembleEntryMixin:OnClick()
	EpsilonEnsembles:SelectEnsemble(self.ensembleId)

	-- First reset every entry back to the unselected texture, then mark the
	-- clicked entry as selected. Cycles through the scroll box's acquired
	-- frames so pooled/reused buttons do not retain a stale selection.
	-- Both lists (my + public) run through the same entry template, so both
	-- are reset: only one selection can be active at a time.
	local scrollBoxes = {
		mainFrame.rightPanel.ensemblesScroll.scrollFrame,
		mainFrame.rightPanel.publicScroll.scrollFrame,
	}
	for _, scrollBox in ipairs(scrollBoxes) do
		local frames = scrollBox:GetFrames() or {}
		for _, frame in ipairs(frames) do
			setEntryBorder(frame, false)
		end
	end
	setEntryBorder(self, true)
end

-- Delete asset for the per-entry delete button (bottom-right of each
-- ensemble list entry).
local DELETE_BUTTON_TEXTURE =
"Interface/AddOns/Epsilon_Ensembles/Assets/Delete.blp"
local DELETE_BUTTON_SIZE = 24

local DEFAULT_ENSEMBLE_ICON = "Interface/Icons/inv_misc_questionmark"

-- Public badge drawn over the ensemble icon of owned public ensembles.
local PUBLIC_BADGE_TEXTURE =
"Interface/AddOns/Epsilon_Ensembles/Assets/EnsemblesPublic.blp"

-- ===========================================================================
--  List setup
-- ===========================================================================

--------------------------------------------------------------------------
-- Per-entry delete button: created on demand inside a list entry and
-- anchored to its bottom-right corner. Pooled entries reuse the button.
-- The confirm popup's callback deletes this entry's ensemble id — not the
-- currently selected one, so the button always matches the entry it sits on.
--------------------------------------------------------------------------
local function entryDeleteButtonOnClick(self)
	local button = self:GetParent()
	local ensembleId = button.ensembleId
	if not ensembleId or ensembleId == 0 then return end

	EpsilonLib.Utils.GenericDialogs.CustomConfirmation({
		text = "Delete this ensemble? This cannot be undone.",
		acceptText = "Confirm",
		cancelText = "Cancel",
		callback = function()
			Api.DeleteEnsemble(ensembleId)
			if mainFrame.selectedEnsembleId == ensembleId then
				mainFrame.selectedEnsembleId = nil
				setSelectionButtons(false)
				EpsilonEnsembles:UnequipPreview()
			end
		end,
	})
end

local function entryDeleteButtonOnEnter(self)
	GameTooltip:SetOwner(self, "ANCHOR_TOP")
	GameTooltip:SetText("Delete this ensemble")
	GameTooltip:Show()
end

local function updateEntryDeleteButton(button)
	local btn = button.deleteButton
	if not btn then return end
	btn:SetShown(button.deleteAllowed == true and button:IsMouseOver())
end

local function entryDeleteButtonOnLeave(self)
	GameTooltip_Hide()
	updateEntryDeleteButton(self:GetParent())
end

local function ensureEntryDeleteButton(button)
	if button.deleteButton then return button.deleteButton end
	button:HookScript("OnEnter", updateEntryDeleteButton)
	button:HookScript("OnLeave", updateEntryDeleteButton)
	local btn = CreateFrame("Button", nil, button)
	btn:SetSize(DELETE_BUTTON_SIZE, DELETE_BUTTON_SIZE)
	btn:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -6, 2)
	btn:SetNormalTexture(DELETE_BUTTON_TEXTURE)
	btn:GetNormalTexture():SetAllPoints()
	btn:SetScript("OnClick", entryDeleteButtonOnClick)
	btn:SetScript("OnEnter", entryDeleteButtonOnEnter)
	btn:SetScript("OnLeave", entryDeleteButtonOnLeave)
	button.deleteButton = btn
	return btn
end

--------------------------------------------------------------------------
-- Per-entry public badge: plain texture anchored to the top edge of the
-- entry's icon, as wide as the icon, created on demand. No click handling —
-- purely informational. Pooled entries reuse the texture.
--------------------------------------------------------------------------
local function ensureEntryPublicBadge(button)
	if button.publicBadge then return button.publicBadge end
	local tex = button:CreateTexture(nil, "OVERLAY", nil, 2)
	tex:SetTexture(PUBLIC_BADGE_TEXTURE)
	-- Same placement relative to the icon as before the icon was centred:
	-- the badge hangs above the icon and its lower part layers over it.
	local size = button.icon:GetWidth()
	tex:SetSize(size, size)
	tex:SetPoint("BOTTOMLEFT", button.icon, "TOPLEFT", 0, -size * 35 / 60)
	button.publicBadge = tex
	return tex
end

--------------------------------------------------------------------------
-- Resolve the ensemble icon from its bound itemId via C_Item. Ensembles do
-- not carry an icon property; the item's icon fileID is looked up here.
--------------------------------------------------------------------------
local function ensembleEntryInitializer(button, data)
	-- Public search entries carry no icon field; resolve it from the
	-- carrier item (the lookup reply includes its itemId).
	local icon = data.icon
	if not icon and data.itemId and data.itemId ~= 0 then
		icon = GetItemIcon(data.itemId)
	end
	button.icon:SetTexture(icon or DEFAULT_ENSEMBLE_ICON)
	button.label:SetText(data.name)
	button.ensembleId = data.id
	-- Per-entry delete button: only owned ensembles (my list) may be
	-- deleted; public search entries get none. data.mine is set by
	-- Data.BuildEnsembleListEntries and absent on lookup entries.
	local deleteBtn = ensureEntryDeleteButton(button)
	button.deleteAllowed = data.mine == true
	updateEntryDeleteButton(button)
	-- Public badge: only owned public ensembles carry it.
	local publicBadge = ensureEntryPublicBadge(button)
	publicBadge:SetShown(data.mine == true and data.isPublic == true)
	-- Reflect the current selection: pooled frames are reused on scroll / list
	-- refresh, so an entry that was previously selected must not visually carry
	-- that state over into a different ensemble.
	setEntryBorder(button, mainFrame and mainFrame.selectedEnsembleId == data.id)
end

-- ===========================================================================
--  Dressing room reset
-- ===========================================================================

--------------------------------------------------------------------------
-- Pause. A ticked Pause freezes the whole preview scene, body animation and
-- particle effects alike, at the moment it is ticked; unticking carries on
-- from that moment. A preview that was just rebuilt, or given another
-- animation, first plays for PREVIEW_PAUSE_SETTLE seconds, so its particle
-- effects are out when it freezes, always at the same point.
--------------------------------------------------------------------------
local PREVIEW_PAUSE_SETTLE = 1.5

local function setPreviewScenePaused(scene, paused)
	if scene and scene.SetPaused then
		scene:SetPaused(paused and true or false)
	end
end

-- Start the chosen animation on a preview scene's actor from its beginning.
local function restartPreviewAnimation(scene)
	local actor = scene and scene.actor
	if not mainFrame or not actor or not actor.SetAnimation then
		return
	end
	-- A newer restart, or a click on Pause, makes a waiting freeze void.
	scene.pauseRequest = (scene.pauseRequest or 0) + 1
	local request = scene.pauseRequest
	setPreviewScenePaused(scene, false)
	-- Third argument is the animation speed.
	actor:SetAnimation(mainFrame.previewAnimation or STAND_ANIMATION, 0, 1)
	if not mainFrame.previewPaused then
		return
	end
	C_Timer.After(PREVIEW_PAUSE_SETTLE, function()
		if mainFrame
			and mainFrame.dressingRoom == scene
			and mainFrame.previewPaused
			and scene.pauseRequest == request then
			setPreviewScenePaused(scene, true)
		end
	end)
end

--------------------------------------------------------------------------
-- Recreate the dressing room ModelScene from its template and return the
-- new scene's preview actor.
--
-- Two dead ends force scene-level recreation:
--  * C_Ensemble exposes no unequip API: an equipped ensemble (body items,
--    M2 attachments, character geoset overrides) lives on the actor's
--    frame-local character component and cannot be selectively un-applied.
--  * This client cannot remove an actor from a ModelScene: old actors
--    keep rendering after ClearModel/SetAlpha (observed in-game), so
--    per-actor resets stack multiple models in the scene.
-- A brand-new scene yields a guaranteed-fresh actor on a fresh, naked
-- copy of the player model (the template OnLoad undresses it). The old
-- scene is hidden, its camera OnUpdate detached, and left to GC.
-- Returns nil while the main frame is not loaded yet.
--------------------------------------------------------------------------
local function resetDressingRoom()
	if not mainFrame or not mainFrame.dressingRoom then return nil end

	local old = mainFrame.dressingRoom
	local oldLevel = old and old:GetFrameLevel() or 0

	-- Snapshot the old camera so the recreated scene keeps the user's view
	-- (left-drag yaw/pitch, right-drag pan, scroll zoom). Read via getters
	-- with raw-field fallback: getter availability on this client build is
	-- not guaranteed, but the fields are the same ones the setters write.
	local savedCamera
	if old and old.camera then
		local c = old.camera
		-- GetTarget returns x, y, z as three values (matching SetTarget's
		-- signature); fall back to the stored target vector otherwise.
		local tx, ty, tz
		if c.GetTarget then
			tx, ty, tz = c:GetTarget()
		else
			local t = c.target
			if t then
				if t.GetXYZ then
					tx, ty, tz = t:GetXYZ()
				else
					tx, ty, tz = t.x, t.y, t.z
				end
			end
		end
		savedCamera = {
			yaw   = c.GetYaw and c:GetYaw() or c.yaw,
			pitch = c.GetPitch and c:GetPitch() or c.pitch,
			zoom  = c.GetZoomDistance and c:GetZoomDistance() or c.zoomDistance,
			tx    = tx,
			ty    = ty,
			tz    = tz,
			panX  = c.panningXOffset,
			panY  = c.panningYOffset,
		}
	end

	if old then
		if old.camera then old.camera.OnUpdate = nil end
		old.actor = nil
		old:Hide()
	end

	-- Fresh scene from the dressing room template; its OnLoad sets up
	-- lights, camera and a naked player-model actor.
	local scene = CreateFrame("ModelScene", nil, mainFrame,
		"EpsilonEnsembles_DressingRoomCodeTemplate")
	-- Match the anchor setup of the static instance in MainFrame.xml (the
	-- template's own anchors differ slightly) and keep it below the right
	-- panel despite being created after it. Offsets keep the 10px gap to
	-- the frame borders on the left, top and bottom (5px).
	scene:ClearAllPoints()
	scene:SetPoint("TOPLEFT", mainFrame.Inset, "TOPLEFT", SCENE_INSET, -SCENE_INSET)
	scene:SetPoint("BOTTOMLEFT", mainFrame.Inset, "BOTTOMLEFT", SCENE_INSET, SCENE_INSET)
	scene:SetFrameLevel(oldLevel)
	mainFrame.dressingRoom = scene

	-- The XML border frame is anchored to the ORIGINAL scene by its
	-- name token; after recreation that name still points at the hidden
	-- old scene. Re-glue the border to the new scene so it keeps
	-- covering it (and stays above the new scene's 3D content).
	if mainFrame.dressingRoomBorder then
		local border = mainFrame.dressingRoomBorder
		border:ClearAllPoints()
		border:SetPoint("TOPLEFT", scene, "TOPLEFT", -BORDER_PAD, BORDER_PAD)
		border:SetPoint("BOTTOMRIGHT", scene, "BOTTOMRIGHT", BORDER_PAD, -BORDER_PAD)
		border:SetFrameLevel(scene:GetFrameLevel() + 10)
	end

	-- Re-apply the pre-reset view so the swap is invisible to the user.
	-- Order mirrors the template OnLoad: target first, then angles/zoom,
	-- then snap so the camera does not lerp to the restored state.
	if savedCamera and scene.camera then
		local c = scene.camera
		if savedCamera.tx and savedCamera.ty and savedCamera.tz then
			c:SetTarget(savedCamera.tx, savedCamera.ty, savedCamera.tz)
		end
		-- Yaw can be nil: the template never sets it on a fresh camera, and
		-- the default view is the correct restore in that case.
		if savedCamera.yaw then c:SetYaw(savedCamera.yaw) end
		if savedCamera.pitch then c:SetPitch(savedCamera.pitch) end
		if savedCamera.zoom then c:SetZoomDistance(savedCamera.zoom) end
		c.panningXOffset = savedCamera.panX
		c.panningYOffset = savedCamera.panY
		c:SnapToTargetInterpolationTarget()
		c:SynchronizeCamera()
	end

	-- Re-assert the chosen animation after the async model load has settled
	-- (SetModelByUnit and equip both restart the default idle, so the
	-- template's own SetAnimation is lost). With Pause ticked the scene
	-- then freezes (see restartPreviewAnimation). If this client exposes a
	-- dedicated character-create stand pose, swap STAND_ANIMATION for that
	-- id.
	local actor = scene.actor
	C_Timer.After(0.5, function()
		if mainFrame and mainFrame.dressingRoom == scene then
			restartPreviewAnimation(scene)
		end
	end)

	return actor
end

-- ===========================================================================
--  Public API on EpsilonEnsembles (called by mixins + create window)
-- ===========================================================================

--------------------------------------------------------------------------
-- Current dressing-room preview actor, or nil when no dressing room (or
-- actor) exists. Passed to C_Ensemble geoset calls so the DLL seeds
-- find-or-create overrides and the geoset catalog from the model the user
-- actually sees, not the live player's (whose mask can differ).
--------------------------------------------------------------------------
function EpsilonEnsembles:GetPreviewActor()
	local mf = EpsilonEnsembles.MainFrame
	local dr = mf and mf.dressingRoom
	return dr and dr.actor or nil
end

--------------------------------------------------------------------------
-- Equip the given ensemble to the dressing room preview actor. The whole
-- dressing room is recreated first, so the preview always starts from a
-- fresh, naked copy of the player model and no previously equipped
-- ensemble can leak through.
--------------------------------------------------------------------------
function EpsilonEnsembles:EquipPreview(ensemble)
	if not ensemble then return end
	EpsilonEnsembles.DebugLog(("EquipPreview: id=%d"):format(ensemble.data.ensembleId))
	local actor = resetDressingRoom()
	if not actor then return end
	ensemble:EquipOnActor(actor)
end

--------------------------------------------------------------------------
-- Unequip the preview: recreate the dressing room with a fresh, naked
-- copy of the current player model (no equip, no ensembles).
--------------------------------------------------------------------------
function EpsilonEnsembles:UnequipPreview()
	resetDressingRoom()
end

--------------------------------------------------------------------------
-- Select an ensemble from the list: query (async-poll) + equip preview,
-- then open the create editor preloaded with the selected ensemble.
--------------------------------------------------------------------------
function EpsilonEnsembles:SelectEnsemble(ensembleId)
	mainFrame.selectedEnsembleId = ensembleId
	Api.QueryEnsemble(ensembleId, function(queried)
		if mainFrame.selectedEnsembleId ~= ensembleId then
			return -- stale
		end
		-- After a save the client cache holds a metadata-only stub, and
		-- Query answers from that cache without a server refetch
		-- (C_Ensemble-API.md). The stored snapshot keeps the components,
		-- so it wins whenever the query is unserved or content-free.
		local stored = EpsilonEnsembles.GetStored(ensembleId)
		local function hasContent(data)
			return data and (#data.modelComponents > 0
				or #data.textureComponents > 0
				or #data.characterGeosets > 0)
		end
		local ensemble = queried
		if stored and (not queried or not hasContent(queried.data)) then
			if queried then
				stored.itemId = queried.data.itemId
				stored.isPublic = queried.data.isPublic
			end
			ensemble = Ensemble:FromData(stored)
		end
		if not ensemble then
			return
		end
		EpsilonEnsembles.DebugLog(("SelectEnsemble(%d): init window (itemId=%d, models=%d, textures=%d, charGeosets=%d)")
			:format(ensembleId, ensemble.data.itemId, #ensemble.data.modelComponents,
				#ensemble.data.textureComponents, #ensemble.data.characterGeosets))
		EpsilonEnsembles:SetCurrentEnsemble(ensemble)
		EpsilonEnsembles:EquipPreview(ensemble)
		-- Publish (share) is only possible once the ensemble has a carrier
		-- item (i.e. has been saved at least once). Tab 2 keeps the strip
		-- for the search box, so the buttons stay hidden there.
		setSelectionButtons(ensemble.data.itemId and ensemble.data.itemId ~= 0)
		mainFrame.CreateNewWindow:Show()
		EpsilonEnsembles:InitCreateWindow(ensemble)
	end)
end

-- ===========================================================================
--  Public ensembles search (tab 2)
-- ===========================================================================

--------------------------------------------------------------------------
-- Run ".lookup ensemble <term>" and fill the public list. First page only;
-- the list stays empty until the user searches.
--------------------------------------------------------------------------
function EpsilonEnsembles:SearchPublicEnsembles(term)
	term = (term or ""):match("^%s*(.-)%s*$")
	if term == "" then return end
	Api.LookupEnsembles(term, function(entries)
		publicDataProvider:Flush()
		for _, entry in ipairs(entries) do
			publicDataProvider:Insert(entry)
		end
	end)
end

--------------------------------------------------------------------------
-- Refresh the my-ensembles list from the DB.
--------------------------------------------------------------------------
function EpsilonEnsembles:RefreshEnsemblesList()
	local stored = EpsilonEnsembles.GetStoredList()
	local entries = Data.BuildEnsembleListEntries(stored)
	ensembleDataProvider:Flush()
	for _, entry in ipairs(entries) do
		ensembleDataProvider:Insert(entry)
	end
end

--------------------------------------------------------------------------
-- Fetch the owned-ensemble list from the server, cross-reference it with the
-- saved ensembles and reconcile both ways: entries the server no longer
-- reports are removed from the DB; server ids the DB has no data for are
-- queried (same limited-retry path as clicking an entry) to fill in
-- name/icon/id. Rendering then comes entirely from the saved data.
--------------------------------------------------------------------------
function EpsilonEnsembles:RefreshFromServer()
	Api.RefreshList(function(ids, changed)
		local owned = {}
		for _, id in ipairs(ids) do
			owned[id] = true
		end

		-- Prune only against a fresh server answer. An identical list needs
		-- no pruning anyway; a timed-out pre-request snapshot is not
		-- authoritative and must not delete saved entries.
		if changed then
			for id in pairs(EpsilonEnsembles.DB) do
				if not owned[id] then
					EpsilonEnsembles.DB[id] = nil
				end
			end
		else
		end

		-- Fill queries always run: the server answers with a full-replace
		-- snapshot, so "unchanged" does not mean "no server reply" — the DB
		-- may still be missing entries the server owns.
		for _, id in ipairs(ids) do
			if not EpsilonEnsembles.GetStored(id) then
				Api.QueryEnsemble(id, function(ens)
					if ens then
						EpsilonEnsembles.Store(ens.data)
						EpsilonEnsembles:RefreshEnsemblesList()
					else
					end
				end)
			end
		end

		local storedCount = 0
		for _ in pairs(EpsilonEnsembles.DB) do storedCount = storedCount + 1 end
		EpsilonEnsembles:RefreshEnsemblesList()
	end)
end

--------------------------------------------------------------------------
-- Refresh the geoset list (component context) after a toggle. Delegates to
-- the create window which owns the selected component. The rows stay the
-- rows they are (keepRows): only their states are read anew.
--------------------------------------------------------------------------
function EpsilonEnsembles:RefreshGeosetList()
	if EpsilonEnsembles.RefreshCreateGeosetList then
		EpsilonEnsembles:RefreshCreateGeosetList(
			EpsilonEnsembles:GetCurrentEnsemble(),
			EpsilonEnsembles:GetSelectedComponent(),
			true)
	end
end

-- ===========================================================================
--  Window layout
-- ===========================================================================
--  The ensemble editor (CreateWindow) is part of this window. While it is
--  open the window grows to the right and the editor sits beside the
--  preview; the ensemble list can be hidden to bring the two together, and
--  shown again with the arrow button. The window keeps its top left corner,
--  so the preview stays where it is.
--
--    list only:            [ preview | list ]            652 wide
--    editing, list hidden: [ preview | editor ]          920 wide
--    editing, list shown:  [ preview | list | editor ]  1192 wide

local LIST_WINDOW_WIDTH = 652     -- preview + list: the window's XML width
local EDITOR_X_LIST_SHOWN = 640   -- editor's left edge, from the window's left
local EDITOR_X_LIST_HIDDEN = 368  -- just right of the preview's border
local TITLE_BUTTON_STEP = 24      -- title bar button spacing (EpsilonLib's button borders)
local LIST_ARROW_SIZE = 24
local LIST_ARROW_TEXTURE = "Interface\\AddOns\\Epsilon_Ensembles\\Assets\\EpsiIndexButtonDropDown.blp"
local TITLE_DIVIDER_TEXTURE = "Interface/AddOns/EpsilonLib/Resources/commonframedivider2xc60"

local function showListWhileEditing()
	return EpsilonEnsembles.GetSetting("showListWhileEditing") == true
end

-- Change the window's width without moving its top left corner. The frame
-- starts centred, and a drag can leave it anchored by any corner, so it is
-- re-anchored by its top left corner first.
local function setWindowWidth(width)
	if math.abs(mainFrame:GetWidth() - width) < 0.5 then return end
	local left, top = mainFrame:GetLeft(), mainFrame:GetTop()
	if left and top then
		mainFrame:ClearAllPoints()
		mainFrame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
	end
	mainFrame:SetWidth(width)
end

-- The source art points down. Texcoords turn it (8-arg order: UL, LL, UR,
-- LR), as the editor's expand arrows do: SetRotation would scale the art.
local function setListArrowDirection(tex, pointsLeft)
	if pointsLeft then
		tex:SetTexCoord(0, 1, 1, 1, 0, 0, 1, 0)
	else
		tex:SetTexCoord(1, 0, 0, 0, 1, 1, 0, 1)
	end
end

local function updateWindowLayout()
	if not mainFrame then return end
	local editor = mainFrame.CreateNewWindow
	local editing = editor:IsShown()
	local listShown = not editing or showListWhileEditing()

	local editorX = listShown and EDITOR_X_LIST_SHOWN or EDITOR_X_LIST_HIDDEN
	setWindowWidth(editing and (editorX + editor:GetWidth()) or LIST_WINDOW_WIDTH)
	editor:ClearAllPoints()
	editor:SetPoint("TOPLEFT", mainFrame, "TOPLEFT", editorX, 0)

	-- The list, its tabs and the buttons of its top strip show and hide
	-- together.
	mainFrame.rightPanel:SetShown(listShown)
	mainFrame.tab1:SetShown(listShown)
	mainFrame.tab2:SetShown(listShown)
	updateSelectionButtonsShown()

	-- Arrow that hides and shows the list while editing. With the list
	-- shown it ends the list's top strip; with the list hidden it sits at
	-- the editor's top left corner, and the editor makes room for it.
	local arrow = mainFrame.listArrow
	arrow:SetShown(editing)
	arrow:ClearAllPoints()
	if listShown then
		arrow:SetPoint("TOPLEFT", mainFrame.rightPanel, "TOPLEFT", 260.5, -2)
	else
		arrow:SetPoint("TOPLEFT", editor, "TOPLEFT", EpsilonEnsembles:GetEditorListArrowOffset())
	end
	setListArrowDirection(arrow.texture, listShown)
	EpsilonEnsembles:SetEditorListArrowRoom(editing and not listShown)

	-- Second title bar button: closes the editor. The title bar's tint
	-- stops at the left-most button's divider.
	mainFrame.closeEditorButton:SetShown(editing)
	mainFrame.closeEditorDivider:SetShown(editing)
	if mainFrame.TitleBg then
		mainFrame.TitleBg:SetPoint("TOPRIGHT", mainFrame, "TOPRIGHT",
			-25 - (editing and TITLE_BUTTON_STEP or 0), -3)
	end

	-- The Share window opens beside the list-only window. Beside the wider
	-- editing window it would leave the screen, so it opens over the editor.
	local publish = mainFrame.publishWindow
	publish:ClearAllPoints()
	if editing then
		publish:SetPoint("CENTER", editor, "CENTER")
	else
		publish:SetPoint("LEFT", mainFrame, "RIGHT", 8, 0)
	end
end

--- Called by the editor when it opens, closes or changes page.
function EpsilonEnsembles:UpdateWindowLayout()
	updateWindowLayout()
end

-- EpsilonLib draws the window background 1:1 from a 1024px texture and takes
-- the window to be narrower than that. With the list shown beside the
-- editor the window is wider, so the far coordinates are set from the size
-- instead (the texture wraps). Runs after EpsilonLib's own update.
local BACKGROUND_TEXTURE_SIZE = 1024
local function keepWideBackgroundUnstretched(frame, bg)
	frame:HookScript("OnUpdate", function()
		local width, height = frame:GetWidth(), frame:GetHeight()
		if width <= BACKGROUND_TEXTURE_SIZE and height <= BACKGROUND_TEXTURE_SIZE then return end
		local left, top = bg:GetTexCoord()
		bg:SetTexCoord(left, left + width / BACKGROUND_TEXTURE_SIZE,
			top, top + height / BACKGROUND_TEXTURE_SIZE)
	end)
end

-- Title bar and list controls of the window layout.
local function createLayoutControls(self)
	local level = self.NineSlice:GetFrameLevel() + 2

	local arrow = CreateFrame("Button", nil, self)
	arrow:SetSize(LIST_ARROW_SIZE, LIST_ARROW_SIZE)
	arrow:SetFrameLevel(level)
	arrow.texture = arrow:CreateTexture(nil, "ARTWORK")
	arrow.texture:SetAllPoints()
	arrow.texture:SetTexture(LIST_ARROW_TEXTURE)
	arrow:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
	arrow:SetScript("OnClick", function()
		EpsilonEnsembles.SetSetting("showListWhileEditing", not showListWhileEditing())
		updateWindowLayout()
	end)
	arrow:SetScript("OnEnter", function(btn)
		GameTooltip:SetOwner(btn, "ANCHOR_TOP")
		GameTooltip:SetText(showListWhileEditing() and "Hide the ensemble list" or "Show the ensemble list")
		GameTooltip:Show()
	end)
	arrow:SetScript("OnLeave", GameTooltip_Hide)
	arrow:Hide()
	self.listArrow = arrow

	-- Stock "smaller window" button, one step left of the close button
	-- (which EpsilonEnsembles_ApplyAlwaysFrame puts at TOPRIGHT 4, 9).
	local closeEditor = CreateFrame("Button", nil, self)
	closeEditor:SetSize(32, 32)
	closeEditor:SetPoint("TOPRIGHT", self, "TOPRIGHT", 4 - TITLE_BUTTON_STEP, 9)
	closeEditor:SetFrameLevel(level)
	closeEditor:SetNormalTexture("Interface\\Buttons\\UI-Panel-SmallerButton-Up")
	closeEditor:SetPushedTexture("Interface\\Buttons\\UI-Panel-SmallerButton-Down")
	closeEditor:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight", "ADD")
	closeEditor:SetScript("OnClick", function()
		self.CreateNewWindow:Hide()
	end)
	closeEditor:SetScript("OnEnter", function(btn)
		GameTooltip:SetOwner(btn, "ANCHOR_TOP")
		GameTooltip:SetText("Close the editor")
		GameTooltip:AddLine("Back to the ensemble list. Unsaved work can be resumed.", 1, 1, 1, true)
		GameTooltip:Show()
	end)
	closeEditor:SetScript("OnLeave", GameTooltip_Hide)
	closeEditor:Hide()
	self.closeEditorButton = closeEditor

	-- Its divider: the piece EpsilonLib's AddEpsilonAlwaysButtonBorders draws
	-- left of the close button, one step further left. Made here because it
	-- is only shown while the editor is open.
	local corner = self.NineSlice.TopRightCorner
	local divider = self.NineSlice:CreateTexture(nil, "OVERLAY")
	divider:SetTexture(TITLE_DIVIDER_TEXTURE)
	divider:SetTexCoord(0.03125, 0.71875, 0.0078125, 0.7890625)
	divider:SetSize(22 * 100 / 190, 24)
	if corner then
		local layer, sublayer = corner:GetDrawLayer()
		divider:SetDrawLayer(layer, (sublayer or 0) + 1)
		divider:SetPoint("TOPRIGHT", corner, "TOPRIGHT", -2 * TITLE_BUTTON_STEP, -16)
	else
		divider:SetPoint("TOPRIGHT", self, "TOPRIGHT", -2 * TITLE_BUTTON_STEP, 0)
	end
	divider:Hide()
	self.closeEditorDivider = divider
end

-- ===========================================================================
--  MainFrame mixin
-- ===========================================================================

EpsilonEnsemblesMainFrameMixin = {}

function EpsilonEnsemblesMainFrameMixin:OnLoad()
	self:SetClampedToScreen(true)
	self:RegisterForDrag("LeftButton")
	ButtonFrameTemplate_HidePortrait(self)
	ButtonFrameTemplate_HideAttic(self)
	ButtonFrameTemplate_HideButtonBar(self)

	-- Frame chrome as in Epsilon Phase Codex: gold nine-slice border over the
	-- shared MainBG art, which is drawn 1:1 in screen pixels (never scaled)
	-- and re-cropped while the window moves. The template's own inset
	-- background would dim it, so it is hidden.
	EpsilonEnsembles_ApplyAlwaysFrame(self, "Epsilon Ensembles")
	EpsilonLib.Utils.NineSlice.SetBackgroundAsViewport(self, self.Bg)
	keepWideBackgroundUnstretched(self, self.Bg)
	self.Inset.Bg:Hide()

	mainFrame = self
	EpsilonEnsembles.MainFrame = self
	createLayoutControls(self)
	-- Above the editor, which it opens over while editing.
	self.publishWindow:SetFrameStrata("DIALOG")

	-- Both lists fill their whole panel; the strip at the top of each holds
	-- Share / Get Item (tab 1) and the search box (tab 2). The scroll frames
	-- start below that strip, so the first entry sits 6px under the buttons
	-- instead of behind them, while the scrollbar still runs the full height.
	-- The insets (12 left, 30 right for the scrollbar, 12 bottom) repeat the
	-- EpsiLib_ScrollListTemplate values because those two points have to be
	-- re-set together with the shifted top. (Done here because the XML
	-- name-token resolver cannot follow deep parentKey chains.)
	local ensScroll = self.rightPanel.ensemblesScroll
	local ensScrollFrame = ensScroll.scrollFrame
	ensScrollFrame:ClearAllPoints()
	ensScrollFrame:SetPoint("TOPLEFT", ensScroll, "TOPLEFT", 12, -32)
	-- The bottom stops above the New button (5px + 28px + 6px gap) so the
	-- rows never scroll in front of it.
	ensScrollFrame:SetPoint("BOTTOMRIGHT", ensScroll, "BOTTOMRIGHT", -30, 39)
	-- New Ensemble and Import share the entry column under the list, like
	-- Get Item / Share above it: New on its left edge, Import on its right
	-- edge, widths set by layoutSelectionButtons below.
	local createButton = self.rightPanel.createButton
	local importButton = self.rightPanel.importButton
	createButton:SetFrameLevel(ensScroll:GetFrameLevel() + 20)
	importButton:SetFrameLevel(ensScroll:GetFrameLevel() + 20)
	createButton:ClearAllPoints()
	createButton:SetPoint("BOTTOMLEFT", ensScroll, "BOTTOMLEFT", 12, 5)
	importButton:ClearAllPoints()
	importButton:SetPoint("BOTTOMRIGHT", ensScroll, "BOTTOMRIGHT", -30, 5)
	createButton:SetText(CREATE_BUTTON_TEXT_NEW)

	local pubScroll = self.rightPanel.publicScroll
	local pubScrollFrame = pubScroll.scrollFrame
	pubScrollFrame:ClearAllPoints()
	pubScrollFrame:SetPoint("TOPLEFT", pubScroll, "TOPLEFT", 12, -32)
	pubScrollFrame:SetPoint("BOTTOMRIGHT", pubScroll, "BOTTOMRIGHT", -30, 12)

	-- Share / Get Item, and New Ensemble / Import under the list, split the
	-- entry column evenly, SELECTION_BUTTON_GAP apart: each takes half of
	-- (list width - template insets - gap). Widths are computed so each pair
	-- always spans the column exactly, and recomputed when the list is
	-- resized. Left / bottom / right edges come from their anchors.
	local function layoutSelectionButtons(width)
		if width <= 0 then return end
		local buttonWidth = math.floor(
			(width - 12 - 30 - SELECTION_BUTTON_GAP) / 2)
		self.shareButton:SetWidth(buttonWidth)
		self.getItemButton:SetWidth(buttonWidth)
		createButton:SetWidth(buttonWidth)
		importButton:SetWidth(buttonWidth)
	end
	ensScroll:SetScript("OnSizeChanged", function(_, width)
		layoutSelectionButtons(width)
	end)
	layoutSelectionButtons(ensScroll:GetWidth())

	-- Share's right edge on the entry column's right edge, Get Item's left
	-- edge on the column's left edge. Both hang above the scroll frame's top
	-- edge by the gap, so the buttons clear the first entry; one anchor per
	-- button pins the 24px height from its XML size.
	local buttonBottom = SELECTION_BUTTON_GAP
	local buttonTop = SELECTION_BUTTON_GAP + SELECTION_BUTTON_HEIGHT
	self.shareButton:ClearAllPoints()
	self.shareButton:SetPoint("BOTTOMRIGHT", ensScrollFrame, "TOPRIGHT", 0, buttonBottom)
	self.getItemButton:ClearAllPoints()
	self.getItemButton:SetPoint("TOPLEFT", ensScrollFrame, "TOPLEFT", 0, buttonTop)

	-- My ensembles list
	local ensView = CreateScrollBoxListLinearView()
	ScrollUtil.InitScrollBoxListWithScrollBar(
		self.rightPanel.ensemblesScroll.scrollFrame,
		self.rightPanel.ensemblesScroll.scrollBar, ensView)
	ensView:SetElementInitializer("Button", "EpsilonEnsemblesEnsembleEntryTemplate",
		ensembleEntryInitializer)
	ensView:SetElementExtent(ENTRY_HEIGHT)
	ensView:SetDataProvider(ensembleDataProvider)
	EpsilonEnsembles_UseViewerScrollBar(self.rightPanel.ensemblesScroll)

	-- Public ensembles list (tab 2): same entry template + extent, own
	-- provider; populated only by search.
	local pubView = CreateScrollBoxListLinearView()
	ScrollUtil.InitScrollBoxListWithScrollBar(
		self.rightPanel.publicScroll.scrollFrame,
		self.rightPanel.publicScroll.scrollBar, pubView)
	pubView:SetElementInitializer("Button", "EpsilonEnsemblesEnsembleEntryTemplate",
		ensembleEntryInitializer)
	pubView:SetElementExtent(ENTRY_HEIGHT)
	pubView:SetDataProvider(publicDataProvider)
	EpsilonEnsembles_UseViewerScrollBar(self.rightPanel.publicScroll)

	-- Search box (tab 2): fills the strip above the public list, the band
	-- Share / Get Item occupy on tab 1. The left edge keeps its 16px
	-- clearance from the dressing room (4px inside the entry column, since
	-- the right panel overlaps the dressing room by 12px).
	local searchBox = self.rightPanel.searchBox
	searchBox:ClearAllPoints()
	searchBox:SetPoint("BOTTOMLEFT", pubScrollFrame, "TOPLEFT", 4, 6)
	searchBox:SetPoint("BOTTOMRIGHT", pubScrollFrame, "TOPRIGHT", 0, 6)
	searchBox:SetJustifyH("LEFT")

	-- Tabs via Blizzard PanelTemplates library.
	PanelTemplates_SetNumTabs(self, 2)
	PanelTemplates_SetTab(self, 1)
	EpsilonEnsembles_UseViewerTabs(self)
	self.activeTab = self.activeTab or 1
	setSelectionButtons(false)

	-- Animation dropdown in the bottom-left corner of the actor frame. It is
	-- parented to the main frame (the dressing room is recreated on every
	-- preview) and sits above the dressing room border.
	-- Border above the scene so the 3D model never draws over the band.
	if self.dressingRoomBorder and self.dressingRoom then
		self.dressingRoomBorder:SetFrameLevel(self.dressingRoom:GetFrameLevel() + 10)
	end
	self.previewAnimation = STAND_ANIMATION
	local animDropdown = CreateFrame("Frame", "EpsilonEnsemblesAnimationDropdown", self, "UIDropDownMenuTemplate")
	animDropdown:SetPoint("BOTTOMLEFT", self.dressingRoomBorder or self.dressingRoom, "BOTTOMLEFT", ANIM_DROPDOWN_X, ANIM_DROPDOWN_Y)
	animDropdown:SetFrameLevel((self.dressingRoomBorder or self.dressingRoom):GetFrameLevel() + 5)
	UIDropDownMenu_SetWidth(animDropdown, ANIM_DROPDOWN_WIDTH)
	UIDropDownMenu_JustifyText(animDropdown, "LEFT")
	local function selectAnimation(_, id, text)
		self.previewAnimation = id
		UIDropDownMenu_SetText(animDropdown, text)
		CloseDropDownMenus()
		restartPreviewAnimation(self.dressingRoom)
	end
	UIDropDownMenu_Initialize(animDropdown, function(_, level)
		for _, anim in ipairs(PREVIEW_ANIMATIONS) do
			local info = UIDropDownMenu_CreateInfo()
			info.text = anim.text
			info.arg1 = anim.id
			info.arg2 = anim.text
			info.func = selectAnimation
			info.checked = self.previewAnimation == anim.id
			UIDropDownMenu_AddButton(info, level)
		end
	end)
	UIDropDownMenu_SetText(animDropdown, PREVIEW_ANIMATIONS[1].text)
	self.animationDropdown = animDropdown
	self.previewPaused = false -- the preview plays; Pause is hidden below
	local pauseCheck = CreateFrame("CheckButton", nil, self, "UICheckButtonTemplate")
	pauseCheck:SetSize(22, 22)
	pauseCheck:SetPoint("LEFT", animDropdown, "RIGHT", -10, 2)
	pauseCheck:SetFrameLevel(animDropdown:GetFrameLevel())
	local pauseLabel = pauseCheck.text or pauseCheck.Text
	if pauseLabel then pauseLabel:SetText("Pause") end
	pauseCheck:SetChecked(false)
	pauseCheck:SetScript("OnClick", function(btn)
		self.previewPaused = btn:GetChecked() and true or false
		-- Freeze or release the scene where it stands; nothing restarts.
		local scene = self.dressingRoom
		if scene then
			scene.pauseRequest = (scene.pauseRequest or 0) + 1
			setPreviewScenePaused(scene, self.previewPaused)
		end
	end)
	self.pauseCheck = pauseCheck
	-- Hidden for now: every edit rebuilds the preview scene, so a paused
	-- preview replayed its pose before freezing again.
	pauseCheck:Hide()
	-- Faded until the actor window (or the dropdown / its open menu, or the
	-- Pause checkbox) is hovered. The checkbox is not a child of the
	-- dropdown, so it is faded along with it here.
	animDropdown:SetAlpha(ANIM_DROPDOWN_IDLE_ALPHA)
	pauseCheck:SetAlpha(ANIM_DROPDOWN_IDLE_ALPHA)
	animDropdown:SetScript("OnUpdate", function(dd)
		local scene = self.dressingRoomBorder or self.dressingRoom
		local menuOpen = DropDownList1 and DropDownList1:IsShown()
			and UIDROPDOWNMENU_OPEN_MENU == dd
		local hovered = menuOpen or dd:IsMouseOver() or pauseCheck:IsMouseOver()
			or (scene and scene:IsMouseOver())
		local alpha = hovered and 1 or ANIM_DROPDOWN_IDLE_ALPHA
		dd:SetAlpha(alpha)
		pauseCheck:SetAlpha(alpha)
	end)

	-- Create button: left-click = create, right-click = import window
	self.rightPanel.createButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")

	-- Load ensembles from SavedVariable
	EpsilonEnsembles:RefreshEnsemblesList()

	updateWindowLayout()
end

---------------------------------------------------------------------------
-- Recreate the dressing room (fresh, naked player model) whenever the
-- MainFrame is shown. Deferred to the next frame so the ModelScene is
-- fully initialized.
---------------------------------------------------------------------------
function EpsilonEnsemblesMainFrameMixin:OnShow()
	C_Timer.After(0, function()
		EpsilonEnsembles:UnequipPreview()
	end)
end

---------------------------------------------------------------------------
-- Closing the window closes the editor with it, so the window opens on the
-- list again, matching the fresh preview OnShow sets up. Done a frame
-- later: the editor's own OnHide fires because its parent hides, and must
-- run first (it keeps the "Resume" label for unsaved work).
---------------------------------------------------------------------------
function EpsilonEnsemblesMainFrameMixin:OnHide()
	C_Timer.After(0, function()
		if not self:IsShown() then
			self.CreateNewWindow:Hide()
			updateWindowLayout()
		end
	end)
end

--------------------------------------------------------------------------
-- Tab switching (bottom right, CreateWindow pattern). Tab 1: my ensembles
-- list + New Ensemble / Import + selection buttons (Share / Get Item / Equip).
-- Tab 2: public list + search box; populated only by search. Share / Get
-- Item hide on tab 2 — the search box occupies their strip — and come back
-- on tab 1 when the current ensemble has a carrier item.
--------------------------------------------------------------------------
function EpsilonEnsemblesMainFrameMixin:OnTabClick(id)
	PanelTemplates_SetTab(self, id)
	self.activeTab = id
	local isMine = id == 1
	self.rightPanel.ensemblesScroll:SetShown(isMine)
	self.rightPanel.publicScroll:SetShown(not isMine)
	self.rightPanel.searchBox:SetShown(not isMine)
	self.rightPanel.createButton:SetShown(isMine)
	self.rightPanel.importButton:SetShown(isMine)
	local ens = EpsilonEnsembles:GetCurrentEnsemble()
	setSelectionButtons(ens and ens.data.itemId and ens.data.itemId ~= 0)
end

--------------------------------------------------------------------------
-- Search (tab 2): Enter runs the lookup. Focus is kept so the term can be
-- edited and re-run; Escape clears and defocuses.
--------------------------------------------------------------------------
function EpsilonEnsemblesMainFrameMixin:OnSearchEnter()
	EpsilonEnsembles:SearchPublicEnsembles(self:GetText())
	self:SetFocus()
end

function EpsilonEnsemblesMainFrameMixin:OnSearchEscape()
	self:SetText("")
	self:ClearFocus()
end

function EpsilonEnsemblesMainFrameMixin:OnEquipClick()
	EpsilonEnsembles:EquipPreview(EpsilonEnsembles:GetCurrentEnsemble())
end

function EpsilonEnsemblesMainFrameMixin:OnImportButtonEnter()
	GameTooltip:SetOwner(self, "ANCHOR_TOP")
	GameTooltip:SetText("Import")
	GameTooltip:AddLine("Make an ensemble from a code someone shared.", 1, 1, 1, true)
	GameTooltip:Show()
end

function EpsilonEnsemblesMainFrameMixin:OnImportButtonLeave()
	GameTooltip_Hide()
end

function EpsilonEnsemblesMainFrameMixin:OnShareClick()
	if mainFrame.publishWindow:IsShown() then
		mainFrame.publishWindow:Hide()
	else
		mainFrame.publishWindow:Show()
	end
end

--------------------------------------------------------------------------
-- Get Item (next to Share): add the selected ensemble's carrier item to
-- the bags via .additem. The button is only shown for ensembles with a
-- carrier item (same gate as Share), the id-0 check is just a guard.
--------------------------------------------------------------------------
function EpsilonEnsemblesMainFrameMixin:OnGetItemClick()
	local ens = EpsilonEnsembles:GetCurrentEnsemble()
	local itemId = ens and ens.data.itemId
	if not itemId or itemId == 0 then
		print("|cffff0000Save the ensemble first - it needs an ensemble item.|r")
		return
	end
	EpsilonEnsembles.Api.ItemForge.SendCommandChain(
		{ "additem " .. itemId .. " 1" },
		function(success)
			if success then
				print(("Epsilon Ensembles: ensemble item %d added to your bags."):format(itemId))
			else
				print("|cffff0000Epsilon Ensembles: additem command failed.|r")
			end
		end)
end

---------------------------------------------------------------------------
-- Create new ensemble (left-click) / import (right-click, same as the
-- Import button). Left-click resumes an unsaved scratch ensemble when one
-- exists.
---------------------------------------------------------------------------
function EpsilonEnsemblesMainFrameMixin:OnCreateNewClick(mouseButton)
	if mouseButton == "RightButton" then
		EpsilonEnsembles:ContinueOrImport()
	else
		EpsilonEnsembles:ContinueOrCreateNew()
	end
end

function EpsilonEnsemblesMainFrameMixin:OnImportClick()
	EpsilonEnsembles:ContinueOrImport()
end

--------------------------------------------------------------------------
-- True when the server scratch ensemble (slot 0) carries any content: at
-- least one model component, texture component or character geoset.
-- The scratch is always cached, so Query(0) answers synchronously.
--------------------------------------------------------------------------
-- Public: also gates the "Resume unsaved work" label in CreateWindow's
-- OnHide (Main file boundary: CreateWindow must not reach into the save
-- flow). The scratch is always cached, so Query(0) answers synchronously.
function EpsilonEnsembles:ScratchHasContent()
	local ens = Ensemble.Query(0)
	if not ens then return false end
	local d = ens.data
	return #d.modelComponents > 0
		or #d.textureComponents > 0
		or #d.characterGeosets > 0
end

--------------------------------------------------------------------------
-- Left-click on the create button. The scratch ensemble (slot 0) survives
-- the create window closing, so if it holds unsaved content ask whether to
-- continue editing it or wipe it and start fresh.
--------------------------------------------------------------------------
function EpsilonEnsembles:ContinueOrCreateNew()
	if not self:ScratchHasContent() then
		EpsilonEnsembles:StartCreateNew()
		return
	end
	EpsilonLib.Utils.GenericDialogs.CustomConfirmation({
		text = "The unsaved ensemble still has components. Continue working on it, or discard it and start a new one?",
		acceptText = "Continue",
		-- Destructive action labeled as such (UIUXSuggestions.md suggestion 5)
		cancelText = "Discard and New",
		callback = function()
			EpsilonEnsembles:ContinueUnsavedEnsemble()
		end,
		cancelCallback = function()
			EpsilonEnsembles:StartCreateNew()
		end,
	})
end

--------------------------------------------------------------------------
-- Import button (and right-click on the create button). An import
-- rebuilds the scratch ensemble, so unsaved content gets the same
-- question as New Ensemble first. Nothing is discarded until a code is
-- imported: closing the paste box keeps the unsaved ensemble.
--------------------------------------------------------------------------
function EpsilonEnsembles:ContinueOrImport()
	if not self:ScratchHasContent() then
		EpsilonEnsembles.Ui.ImportExport.ShowImport()
		return
	end
	EpsilonLib.Utils.GenericDialogs.CustomConfirmation({
		text = "The unsaved ensemble still has components. Continue working on it, or discard it and import?",
		acceptText = "Continue",
		cancelText = "Discard and Import",
		callback = function()
			EpsilonEnsembles:ContinueUnsavedEnsemble()
		end,
		cancelCallback = function()
			EpsilonEnsembles.Ui.ImportExport.ShowImport()
		end,
	})
end

--------------------------------------------------------------------------
-- Reopen the create window on the unsaved scratch ensemble (slot 0).
--------------------------------------------------------------------------
function EpsilonEnsembles:ContinueUnsavedEnsemble()
	local ens = Ensemble.Query(0)
	if not ens then
		-- Scratch gone (e.g. wiped server-side): fall back to a new one.
		EpsilonEnsembles:StartCreateNew()
		return
	end
	mainFrame.CreateNewWindow:Show()
	EpsilonEnsembles:InitCreateWindow(ens)
end

--------------------------------------------------------------------------
-- Create button label resets: after a successful save or a wipe of the
-- scratch ensemble (normal), and after closing the create window without
-- saving (unsaved).
--------------------------------------------------------------------------
function EpsilonEnsembles:ResetCreateButtonText()
	if mainFrame then
		mainFrame.rightPanel.createButton:SetText(CREATE_BUTTON_TEXT_NEW)
	end
end

function EpsilonEnsembles:SetCreateButtonUnsavedText()
	if mainFrame then
		mainFrame.rightPanel.createButton:SetText(CREATE_BUTTON_TEXT_UNSAVED)
	end
end

--------------------------------------------------------------------------
-- Start creating a new ensemble: wipe the scratch ensemble, open the
-- create window. InitCreateWindow stores it as currentEnsemble; its
-- EquipPreview call recreates the dressing room (fresh naked model).
--------------------------------------------------------------------------
function EpsilonEnsembles:StartCreateNew()
	EpsilonEnsembles:ResetCreateButtonText()
	setSelectionButtons(false)
	-- Wipe the server scratch ensemble and edit it directly; falls back to a
	-- client-only object when the DLL is absent.
	local ens = Ensemble.NewEnsemble() or Ensemble:Create("", 0)
	mainFrame.CreateNewWindow:Show()
	EpsilonEnsembles:InitCreateWindow(ens)
end

--------------------------------------------------------------------------
-- Open the create window on an imported ensemble. Same as StartCreateNew
-- without the wipe: the import has already rebuilt the scratch ensemble.
--------------------------------------------------------------------------
function EpsilonEnsembles:OpenImportedEnsemble(ens)
	EpsilonEnsembles:ResetCreateButtonText()
	setSelectionButtons(false)
	mainFrame.CreateNewWindow:Show()
	EpsilonEnsembles:InitCreateWindow(ens)
end
