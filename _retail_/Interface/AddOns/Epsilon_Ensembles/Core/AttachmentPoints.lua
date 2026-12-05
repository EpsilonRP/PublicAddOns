-- ===========================================================================
--  Core/AttachmentPoints.lua — named M2 attach points + texture sections
--
--  Pure constants + helpers, no frame access. The attach point values are
--  the raw M2 attachment-point indices accepted by C_Ensemble.AddItem
--  (-2 = body item). Used by the AddItem window dropdowns and the component
--  list labels.
-- ===========================================================================

local _, EpsilonEnsembles = ...

local AttachmentPoints = {}
EpsilonEnsembles.Core = EpsilonEnsembles.Core or {}
EpsilonEnsembles.Core.AttachmentPoints = AttachmentPoints

-------------------------------------------------------------------------------
-- Named M2 attachment points (M2AttachmentId). -2 = body item (chest/legs/
-- boots/...), routed through the character-equipped-collection path.
-------------------------------------------------------------------------------
AttachmentPoints.ATTACH_POINTS = {
    [-2] = "Body Item",
    [0]  = "Shield / MountMain",
    [1]  = "HandRight",
    [2]  = "HandLeft",
    [3]  = "ElbowRight",
    [4]  = "ElbowLeft",
    [5]  = "ShoulderRight",
    [6]  = "ShoulderLeft",
    [7]  = "KneeRight",
    [8]  = "KneeLeft",
    [9]  = "HipRight",
    [10] = "HipLeft",
    [11] = "Helm",
    [12] = "Back",
    [13] = "ShoulderFlapRight",
    [14] = "ShoulderFlapLeft",
    [15] = "ChestBloodFront",
    [16] = "ChestBloodBack",
    [17] = "Breath",
    [18] = "PlayerName",
    [19] = "Base",
    [20] = "Head",
    [21] = "SpellLeftHand",
    [22] = "SpellRightHand",
    [23] = "Special1",
    [24] = "Special2",
    [25] = "Special3",
    [26] = "SheathMainHand",
    [27] = "SheathOffHand",
    [28] = "SheathShield",
    [29] = "PlayerNameMounted",
    [30] = "LargeWeaponLeft",
    [31] = "LargeWeaponRight",
    [32] = "HipWeaponLeft",
    [33] = "HipWeaponRight",
    [34] = "Chest",
    [35] = "HandArrow",
    [36] = "Bullet",
    [37] = "SpellHandOmni",
    [38] = "SpellHandDirected",
    [39] = "VehicleSeat1",
    [40] = "VehicleSeat2",
    [41] = "VehicleSeat3",
    [42] = "VehicleSeat4",
    [43] = "VehicleSeat5",
    [44] = "VehicleSeat6",
    [45] = "VehicleSeat7",
    [46] = "VehicleSeat8",
    [47] = "LeftFoot",
    [48] = "RightFoot",
    [49] = "ShieldNoGlove",
    [50] = "SpineLow",
    [51] = "AlteredShoulderR",
    [52] = "AlteredShoulderL",
    [53] = "BeltBuckle",
    [54] = "SheathCrossbow",
    [55] = "HeadTop",
    [56] = "VirtualSpellDirected",
    [57] = "Backpack",
}

-------------------------------------------------------------------------------
-- Named texture body sections (sectionId of texture components).
-------------------------------------------------------------------------------
AttachmentPoints.TEXTURE_SECTIONS = {
    [0]  = "Arms Upper",
    [1]  = "Arms Lower",
    [2]  = "Hands",
    [3]  = "Torso Upper",
    [4]  = "Torso Lower",
    [5]  = "Legs Upper",
    [6]  = "Legs Lower",
    [7]  = "Feet",
    [8]  = "Accessory",
    -- The DLL files a cloak's texture under 9. The client's own name for
    -- that section is Scalp Upper, which no item paints.
    [9]  = "Cloak",
    [10] = "Scalp Lower",
}

-------------------------------------------------------------------------------
-- Friendly display labels (UIUXSuggestions.md appendix). The raw M2 names
-- above stay authoritative; these are what the UI shows by default.
-------------------------------------------------------------------------------
AttachmentPoints.FRIENDLY_LABELS = {
    [-2] = "Body (armor)",
    [0]  = "Shield / Off-Hand",
    [1]  = "Right Hand",
    [2]  = "Left Hand",
    [3]  = "Right Elbow",
    [4]  = "Left Elbow",
    [5]  = "Right Shoulder",
    [6]  = "Left Shoulder",
    [7]  = "Right Knee",
    [8]  = "Left Knee",
    [9]  = "Right Hip",
    [10] = "Left Hip",
    [11] = "Helm",
    [12] = "Back / Cloak",
    [13] = "Shoulder Flap (Right)",
    [14] = "Shoulder Flap (Left)",
    [15] = "Chest Effect (front)",
    [16] = "Chest Effect (back)",
    [17] = "Breath",
    [18] = "Name (character)",
    [19] = "Base (ground)",
    [20] = "Head",
    [21] = "Spell Effect (Left Hand)",
    [22] = "Spell Effect (Right Hand)",
    [23] = "Special 1",
    [24] = "Special 2",
    [25] = "Special 3",
    [26] = "Sheathed (Main Hand)",
    [27] = "Sheathed (Off-Hand)",
    [28] = "Sheathed (Shield)",
    [29] = "Name (mounted)",
    [30] = "Large Weapon (Left)",
    [31] = "Large Weapon (Right)",
    [32] = "Hip Weapon (Left)",
    [33] = "Hip Weapon (Right)",
    [34] = "Chest",
    [35] = "Arrow (held)",
    [36] = "Bullet (held)",
    [37] = "Spell Effect (omni)",
    [38] = "Spell Effect (directed)",
    [47] = "Left Foot",
    [48] = "Right Foot",
    [49] = "Shield (no glove)",
    [50] = "Lower Back",
    [51] = "Shoulder (altered, right)",
    [52] = "Shoulder (altered, left)",
    [53] = "Belt",
    [54] = "Sheathed (Crossbow)",
    [55] = "Head (top)",
    [57] = "Backpack",
}

-------------------------------------------------------------------------------
-- Curated dropdown order (UIUXSuggestions.md appendix). Common entries are
-- offered by default; More entries sit behind a "More…" expander. Indices in
-- neither list (VehicleSeats, VirtualSpellDirected) are never offered in the
-- picker but stay valid here, so stored ensembles keep resolving. Common
-- entry 6 is the mirrored shoulder-pair entry (AddItemWindow: stored as
-- attachPoint 6 + pairShoulder, mirrors 6 <-> 5 via ShoulderPair for
-- two-slot items); More lists 5/6 as individual shoulders.
-- Mirrored pair base must be 6 (native: slot 0 = left model at attach 6,
-- slot 1 = right model at attach 5).
-------------------------------------------------------------------------------
AttachmentPoints.DROPDOWN_COMMON = { -2, 20, 11, 6, 1, 2, 12, 34, 53, 50, 0, 26 }
AttachmentPoints.DROPDOWN_MORE = {
    3, 4, 7, 8, 9, 10, 13, 14, 47, 48, 19, 55, 57, 27, 28, 54,
    30, 31, 32, 33, 51, 52, 21, 22, 37, 38, 35, 36, 49, 15, 16,
    17, 23, 24, 25, 18, 29, 5, 6,
}

-------------------------------------------------------------------------------
-- A stored component reports the body item point as the unsigned 16-bit
-- value 65534; AddItem takes the same point as -2. The tables above use -2.
local BODY_ITEM_STORED = 65534

---@param id number
---@return number
function AttachmentPoints.Normalize(id)
    if id == BODY_ITEM_STORED then return -2 end
    return id
end

-------------------------------------------------------------------------------
---@param id number
---@return string
function AttachmentPoints.GetAttachPointName(id)
    id = AttachmentPoints.Normalize(id)
    return AttachmentPoints.ATTACH_POINTS[id] or ("Attach Point %d"):format(id)
end

-------------------------------------------------------------------------------
--- Friendly label first, raw M2 name as fallback, numeric last resort.
---@param id number
---@return string
function AttachmentPoints.GetAttachPointLabel(id)
    id = AttachmentPoints.Normalize(id)
    return AttachmentPoints.FRIENDLY_LABELS[id]
        or AttachmentPoints.ATTACH_POINTS[id]
        or ("Attach Point %d"):format(id)
end

-------------------------------------------------------------------------------
---@param id number
---@return string
function AttachmentPoints.GetSectionName(id)
    return AttachmentPoints.TEXTURE_SECTIONS[id] or ("Section %d"):format(id)
end

-------------------------------------------------------------------------------
-- Mirror a shoulder attach point (5 <-> 6); other points pass through.
---@param point number
---@return number
function AttachmentPoints.ShoulderPair(point)
    if point == 5 then return 6 end
    if point == 6 then return 5 end
    return point
end

-------------------------------------------------------------------------------
-- Default attach point per item equip loc (the INVTYPE_* string returned by
-- GetItemInfo). Body-type slots route through the body-item path (-2).
local EquipLocDefaults = {
    INVTYPE_HEAD           = 11,
    INVTYPE_SHOULDER       = 6,
    INVTYPE_WEAPON         = 1,
    INVTYPE_2HWEAPON       = 1,
    INVTYPE_RANGED         = 1,
    INVTYPE_RANGEDRIGHT    = 1,
    INVTYPE_THROWN         = 1,
    INVTYPE_RELIC          = 1,
    INVTYPE_WEAPONMAINHAND = 1,
    INVTYPE_SHIELD         = 0,
    INVTYPE_WEAPONOFFHAND  = 0,
    INVTYPE_HOLDABLE       = 0,
    INVTYPE_CLOAK          = 12,
    INVTYPE_CHEST          = -2,
    INVTYPE_ROBE           = -2,
    INVTYPE_BODY           = -2,
    INVTYPE_LEGS           = -2,
    INVTYPE_FEET           = -2,
    INVTYPE_WAIST          = 53,
    INVTYPE_WRIST          = -2,
    INVTYPE_HAND           = -2,
}

-------------------------------------------------------------------------------
---@param equipLoc string|nil  INVTYPE_* from GetItemInfo
---@return number
function AttachmentPoints.DefaultAttachPointForEquipLoc(equipLoc)
    return EquipLocDefaults[equipLoc] or -2
end
