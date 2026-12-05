local _, EditMode = ...
local MEDIA = EditMode.MEDIA
-- Packed images are drawn from their sprite sheet (the Catalogue's Core/Sheets.lua); the rest from their own files.
local function SheetButton(button, kind, file, blend) local s = EditMode.Sheets; if s then return s.Button(button, kind, file, blend) end if blend ~= nil then return button["Set" .. kind .. "Texture"](button, file, blend) end return button["Set" .. kind .. "Texture"](button, file) end

-- Exact retail HousingDecorControls sheet. Keeping the whole power-of-two BLP lets this top rail
-- reuse additional housing control icons later without adding one padded texture per button.
local HOUSING_CONTROLS_TEXTURE = MEDIA .. "housing-decor-controls.blp"
local HOUSING_CONTROLS_W, HOUSING_CONTROLS_H = 512, 128
local function SetHousingControlsTexture(texture, left, top, right, bottom)
    texture:SetTexture(HOUSING_CONTROLS_TEXTURE)
    texture:SetTexCoord(left / HOUSING_CONTROLS_W, right / HOUSING_CONTROLS_W,
                        top / HOUSING_CONTROLS_H, bottom / HOUSING_CONTROLS_H)
end
EditMode.SetHousingControlsTexture = SetHousingControlsTexture
-- The art the Edit Mode button and the tray button draw. tools/build_edit_mode_button_art.py puts
-- each cell in the middle of its own 256x256 slot with a full mip chain, so trilinear filtering keeps
-- a button sharp at 52 and 36 px. Boxes are left, top, right, bottom in texels.
local EDIT_MODE_BUTTON_ARTS = {
    -- The button T made for Epsilon.
    -- icon is T's original 128x128 art, the middle of the active cell, which the tray draws alone.
    t = {
        texture = MEDIA .. "edit-mode-button/t-button.blp", width = 1024, height = 256,
        cells = {
            inactive = {53, 53, 203, 203},
            active = {309, 53, 459, 203},
            pressed = {565, 53, 715, 203},
            icon = {320, 64, 448, 192},
        },
    },
}
-- Which art each button draws.
local EDIT_MODE_BUTTON = EDIT_MODE_BUTTON_ARTS.t
local TRAY_BUTTON = EDIT_MODE_BUTTON_ARTS.t
EditMode.EditModeButtonArt = EDIT_MODE_BUTTON
EditMode.TrayButtonArt = TRAY_BUTTON
local function SetButtonArtTexture(art, texture, cell)
    local box = art.cells[cell]
    texture:SetTexture(art.texture, nil, nil, "TRILINEAR")
    texture:SetTexCoord(box[1] / art.width, box[3] / art.width, box[2] / art.height, box[4] / art.height)
end
function EditMode.SetEditModeButtonTexture(texture, cell) SetButtonArtTexture(EDIT_MODE_BUTTON, texture, cell) end
function EditMode.SetTrayButtonTexture(texture, cell) SetButtonArtTexture(TRAY_BUTTON, texture, cell) end
local MODES = {
    { key = 1, bindingId = "move",   name = "Move",   base = "move"   },
    { key = 2, bindingId = "rotate", name = "Rotate", base = "rotate" },
    { key = 3, bindingId = "scale",  name = "Scale",  base = "scale"  },
}
local toolButtons = {}

local function RefreshToolVisuals()
    -- Modal tools replace the gizmo: while any is on, no transform tool is current
    -- and no gizmo is drawn, so leaving one lit would misrepresent what a click will do.
    local modal = EPSILON_EDIT_MODE_GRABMODE == 1 or EPSILON_EDIT_MODE_TINTMODE == 1
        or EPSILON_EDIT_MODE_DELETEMODE == 1
    for _, b in ipairs(toolButtons) do
        b:SetChecked(not modal and b.egKey == EPSILON_EDIT_MODE_MODE)
        if EditMode.LiteButtonSkin then EditMode.LiteButtonSkin.Refresh(b) end
    end
end
-- A tool is a setting the next gesture reads, not an edit of a target, so a switch never waits on
-- the action queue or the selection. Released edits carry their own tool in the commit (TOOL).
-- The runtime reads the tool every frame and finishes a gizmo drag with whatever is current at
-- release, so a press during a drag, carry or placement is kept until that ends.
local deferredTool
local function ToolSwitchHeld()
    if EPSILON_EDIT_MODE_DRAGGING == 1 or EPSILON_EDIT_MODE_CARRYACTIVE == 1
        or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 then return true end
    local state = EditMode.DockState
    if state and state.Placing() then return true end
    -- Leaving a click mode also drops the selection, which would cut short an interaction.
    local modal = EPSILON_EDIT_MODE_GRABMODE == 1 or EPSILON_EDIT_MODE_TINTMODE == 1
        or EPSILON_EDIT_MODE_DELETEMODE == 1
        or EPSILON_EDIT_MODE_CLICKNONE == 1 or EPSILON_EDIT_MODE_PAINTPICK == 1
    local actions = EditMode.LiteActions
    return modal and actions and actions.Interacting() or false
end
local function SetTool(k, ready)
    if not ready and EditMode.LiteMode.IsToolsActive() and ToolSwitchHeld() then
        deferredTool = k
        return true
    end
    deferredTool = nil
    EPSILON_EDIT_MODE_MODE = k
    EPSILON_EDIT_MODE_GRABMODE = 0   -- choosing a tool leaves every mutually-exclusive modal tool
    EPSILON_EDIT_MODE_TINTMODE = 0
    EPSILON_EDIT_MODE_DELETEMODE = 0
    local gb = _G["EpsilonEditModeGrabButton"]; if gb then gb:SetChecked(false) end
    local tb = _G["EpsilonEditModeTintButton"]; if tb then tb:SetChecked(false) end
    local db = _G["EpsilonEditModeDeleteButton"]; if db then db:SetChecked(false) end
    if EditMode.HideTintPanel then EditMode.HideTintPanel() end
    if EditMode.UpdateInstructions then EditMode.UpdateInstructions() end
    RefreshToolVisuals()
    -- With housing sounds on, the tool change plays retail's sub-mode sound instead.
    if EditMode.HousingSounds then EditMode.HousingSounds.Legacy(856) elseif PlaySound then PlaySound(856) end
    return true
end
EditMode.RefreshToolVisuals = RefreshToolVisuals

-- Runs every frame (LiteActions.Tick). The kept press belongs to no selection, so changing the
-- selection meanwhile does not lose it; leaving the tools or entering combat does.
local function ApplyDeferredTool()
    local k = deferredTool
    if not k then return end
    if not EditMode.LiteMode.IsToolsActive() or InCombatLockdown() then deferredTool = nil; return end
    if ToolSwitchHeld() then return end
    deferredTool = nil
    if EditMode.IsEditMode() and EditMode.LayoutFrames and EditMode.LayoutFrames.Active() then
        EditMode.LayoutsRuntime.SetTool(MODES[k].bindingId)
    else SetTool(k, true) end
end

-- A tool button: retail expert icon + a keybind number tag in the corner.
local function MakeToolButton(parent, m, size, showKey)
    local b = CreateFrame("CheckButton", nil, parent)
    b.egKey = m.key
    b:SetSize(size, size)
    local pfx = MEDIA .. m.base .. "-"
    SheetButton(b, "Normal", pfx .. "default.tga")
    SheetButton(b, "Pushed", pfx .. "pressed.tga")
    SheetButton(b, "Checked", pfx .. "active.tga")
    b:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    if showKey then
        -- The tag scales with the button: a fixed 14px shade that looked right on a 50px button
        -- reads as a speck on a 64px one, and retail's keybind numbers are prominent.
        local shade = math.max(14, math.floor(size * 0.28 + 0.5))
        local tag = b:CreateFontString(nil, "OVERLAY",
            size >= 56 and "NumberFontNormal" or "NumberFontNormalSmall")
        tag:SetPoint("BOTTOMRIGHT", -2, 3)
        tag:SetText(EditMode.FormatBindingKey(EditMode.GetBinding(m.bindingId)))
        b.bindingTag = tag
        b.bindingId = m.bindingId
        local sh = b:CreateTexture(nil, "ARTWORK")
        sh:SetColorTexture(0, 0, 0, 0.5)
        sh:SetPoint("BOTTOMRIGHT", 1, 1); sh:SetSize(shade, shade)
        tag:SetParent(b)  -- keep number above the shade
    end
    b:SetScript("OnClick", function() SetTool(m.key) end)
    b:SetScript("OnEnter", function(s)
        GameTooltip:SetOwner(s, "ANCHOR_TOP")
        GameTooltip:SetText(m.name, 1, 1, 1)
        if showKey then GameTooltip:AddLine("Key " .. EditMode.FormatBindingKey(EditMode.GetBinding(m.bindingId)), 0.8, 0.8, 0.8) end
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    table.insert(toolButtons, b)
    return b
end

local function SetPivotSpace(space, ready)
    if not ready and EditMode.LiteMode.IsToolsActive() and EditMode.LiteActions then
        return EditMode.LiteActions.Run(function() SetPivotSpace(space, true) end, false)
    end
    space = space == 1 and 1 or 0
    local changed = EPSILON_EDIT_MODE_SPACE ~= space
    EPSILON_EDIT_MODE_SPACE = space
    -- Saved whenever it is set (the dial sets it outside Edit Mode too) and applied at load.
    if EpsilonEditModeDB then EpsilonEditModeDB.litePivot = space end
    if EditMode.RefreshLiteControls then EditMode.RefreshLiteControls() end
    if changed then
        if EditMode.HousingSounds then EditMode.HousingSounds.Legacy(856) elseif PlaySound then PlaySound(856) end
    end
    if EditMode.UpdateInstructions then EditMode.UpdateInstructions() end
end
EditMode.SetPivotSpace = SetPivotSpace
local function TogglePivotSpace()
    local function toggle() SetPivotSpace((EPSILON_EDIT_MODE_SPACE == 0) and 1 or 0, true) end
    if EditMode.LiteMode.IsToolsActive() and EditMode.LiteActions then
        return EditMode.LiteActions.Run(toggle, false)
    end
    toggle()
end
function EditMode.RunLiteTool(action)
    if not EditMode.LiteMode.IsToolsActive() then return end
    if action == "cycleGizmo" then
        -- Continue from a tool still waiting for a release, so repeated presses keep cycling.
        SetTool((deferredTool or EPSILON_EDIT_MODE_MODE or 0) % 3 + 1)
    elseif action == "move" then SetTool(1)
    elseif action == "rotate" then SetTool(2)
    elseif action == "scale" then SetTool(3)
    elseif action == "pivot" and OPLastSelectedObjectData and OPLastSelectedObjectData[1] then TogglePivotSpace() end
end

EditMode.Tools = { modes=MODES, buttons=toolButtons, SetTool=SetTool, Held=ToolSwitchHeld,
    ApplyDeferred=ApplyDeferredTool, CancelDeferred=function() deferredTool = nil end,
    Refresh=RefreshToolVisuals, MakeButton=MakeToolButton, TogglePivot=TogglePivotSpace }
