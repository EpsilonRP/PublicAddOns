local _, EditMode = ...

-- Compatibility entry points open the editor's shared snapping controls.
function EditMode.ToggleSnapping()
    if EditMode.DockState and EditMode.DockState.Enabled() then
        EditMode.SetMenuOpen(true)
        -- Nothing to show when Edit Mode stayed closed (no build rights here).
        if EditMode.IsEditMode and not EditMode.IsEditMode() then return end
        if EditMode.LayoutsSnapping then
            return EditMode.LayoutsSnapping.Toggle(EditMode.BarUI and EditMode.BarUI.frame)
        end
    end
end
EditMode.slash.snapping = EditMode.ToggleSnapping

local bar = _G.EpsilonEditModeEditBar
if bar then
    local button = CreateFrame("Button", "EpsilonEditModeSnappingButton", bar)
    button:SetSize(64, 38)
    button:SetPoint("RIGHT", bar, "BOTTOMRIGHT", -8, 48)
    EditMode.LiteButtonSkin.Apply(button, "watch", 11)
    button:SetText("Snapping")
    button:SetScript("OnClick", EditMode.ToggleSnapping)
end

local function say(message) EditMode.Feedback.Info(message) end
local function set(field, globalName, value) EditMode.SetSnapSetting(field, globalName, value) end
local function number(text, low, high)
    local value = tonumber(text)
    if not value or value ~= value or math.abs(value) == math.huge or value <= 0 then return end
    return math.max(low, math.min(high, value))
end
EditMode.slash.snap = function() return EditMode.LiteControls.ToggleSnap() end
EditMode.slash.snapmode = function()
    local controls = EditMode.LiteControls
    local config=EpsilonEditModeDB and EpsilonEditModeDB.liteSnap
    if config and config.layoutsSnapSchema then return controls.SetSnapType(config.snapType==1 and 0 or 1) end
    controls.SetSnapType(1)
    controls.SetMode(EPSILON_EDIT_MODE_LITESIZEMODE == 2 and 3 or 2)
end
EditMode.slash.snapgrid = function(rest)
    local value = number(rest, .05, 500)
    if not value then return say("Usage: /editmode snapgrid <size>") end
    set("grid", "EPSILON_EDIT_MODE_SNAPGRID", value)
end
EditMode.slash.snapmult = function(rest)
    local value = tonumber(rest)
    if not ({[.25]=true,[.5]=true,[1]=true,[2]=true,[4]=true})[value] then
        return say("Adjust per-axis movement steps in Edit Mode Settings.")
    end
    -- The menu's custom steps replace the old object-size multiplier. Do not
    -- silently turn a live object-size grid into dimensions sampled once.
    local config = EpsilonEditModeDB.liteSnap
    if config.mode == 2 then return say("Choose Custom movement steps in Edit Mode Settings before applying a multiplier.") end
    local previous = tonumber(EpsilonEditModeDB.snap.mult) or 1
    for axis = 1, 3 do EditMode.LiteControls.SetNumber("step", axis, config.step[axis] / previous * value) end
    EpsilonEditModeDB.snap.mult = value
    say("Custom movement steps scaled by "..tostring(value / previous)..".")
end
EditMode.slash.snaprot = function(rest)
    local value = number(rest, .1, 180)
    if not value then return say("Usage: /editmode snaprot <degrees>") end
    set("rot", "EPSILON_EDIT_MODE_SNAPROT", value)
end
EditMode.slash.vsnap = function()
    set("vsnap", "EPSILON_EDIT_MODE_VSNAP", EPSILON_EDIT_MODE_VSNAP == 1 and 0 or 1)
end
EditMode.slash.vsnaprad = function(rest)
    local value = number(rest, 8, 80)
    if not value then return say("Usage: /editmode vsnaprad <pixels>") end
    set("vrad", "EPSILON_EDIT_MODE_VSNAPRAD", value)
end
