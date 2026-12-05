local _, EditMode = ...

-- These held gestures use native key polling, rather than WoW binding commands.
EditMode.modifierBindingDefinitions = {
    {id="duplicate", label="Copy / Repeat Placement", default="SHIFT", nativeGlobal="EPSILON_EDIT_MODE_KEY_DUPLICATE"},
    {id="tempSnap", label="Temporarily Invert Snap", default="CTRL", nativeGlobal="EPSILON_EDIT_MODE_KEY_TEMP_SNAP"},
    {id="grabScale", label="Grab Scroll Scale", default="ALT", nativeGlobal="EPSILON_EDIT_MODE_KEY_GRAB_SCALE"},
}
local definitions = {}
for _, definition in ipairs(EditMode.modifierBindingDefinitions) do definitions[definition.id] = definition end
local VK = {
    SHIFT=0x10, CTRL=0x11, ALT=0x12, SPACE=0x20, TAB=0x09, BACKSPACE=0x08,
    PAGEUP=0x21, PAGEDOWN=0x22, END=0x23, HOME=0x24,
    LEFT=0x25, UP=0x26, RIGHT=0x27, DOWN=0x28, INSERT=0x2D, DELETE=0x2E,
    NUMPADMULTIPLY=0x6A, NUMPADPLUS=0x6B, NUMPADMINUS=0x6D, NUMPADDECIMAL=0x6E, NUMPADDIVIDE=0x6F,
    [";"]=0xBA, ["="]=0xBB, [","]=0xBC, ["-"]=0xBD, ["."]=0xBE, ["/"]=0xBF,
    ["`"]=0xC0, ["["]=0xDB, ["\\"]=0xDC, ["]"]=0xDD, ["'"]=0xDE,
}
for code = string.byte("A"), string.byte("Z") do VK[string.char(code)] = code end
for code = string.byte("0"), string.byte("9") do VK[string.char(code)] = code end
for i = 0, 9 do VK["NUMPAD"..i] = 0x60 + i end
for i = 1, 12 do VK["F"..i] = 0x6F + i end
local aliases = {LSHIFT="SHIFT", RSHIFT="SHIFT", LCTRL="CTRL", RCTRL="CTRL",
    LALT="ALT", RALT="ALT", DEL="DELETE", PGUP="PAGEUP", PGDOWN="PAGEDOWN"}

function EditMode.NormalizeModifierKey(raw)
    local key = type(raw) == "string" and raw:upper() or ""
    key = aliases[key] or key
    if key == "ESCAPE" then return nil, "cancel" end
    if not VK[key] then return nil, "Press one keyboard key, including Ctrl, Alt or Shift." end
    return key
end

function EditMode.GetModifierBinding(id)
    local definition = definitions[id]
    if not definition then return nil end
    local bindings = EpsilonEditModeDB and EpsilonEditModeDB.bindings
    local key = bindings and bindings[id]
    return VK[key] and key or definition.default
end

function EditMode.ModifierBindingDown(id)
    local key = EditMode.GetModifierBinding(id)
    if key == "SHIFT" then return IsShiftKeyDown() end
    if key == "CTRL" then return IsControlKeyDown() end
    if key == "ALT" then return IsAltKeyDown() end
    return key and IsKeyDown(key) or false
end

function EditMode.ModifierBindingsChanged()
    if EditMode.ReleaseLiteNudges then EditMode.ReleaseLiteNudges() end
    if EditMode.RefreshLiteModifierBindings then EditMode.RefreshLiteModifierBindings() end
    if EditMode.RefreshLiteSettings then EditMode.RefreshLiteSettings() end
end

function EditMode.PublishModifierBindings()
    for _, definition in ipairs(EditMode.modifierBindingDefinitions) do
        _G[definition.nativeGlobal] = VK[EditMode.GetModifierBinding(definition.id)]
    end
    EditMode.ModifierBindingsChanged()
end

function EditMode.SetModifierBinding(id, raw)
    if not definitions[id] then return false, "Invalid modifier action." end
    if InCombatLockdown() then return false, "You can't change Edit Mode keys in combat." end
    local key, reason = EditMode.NormalizeModifierKey(raw)
    if not key then return false, reason end
    -- Full Edit Mode owns its existing binding map and cross-action conflict checks.
    if EditMode.SetBinding then return EditMode.SetBinding(id, key) end
    if not EpsilonEditModeDB then return false, "Edit Mode settings are not loaded yet." end
    if type(EpsilonEditModeDB.bindings) ~= "table" then EpsilonEditModeDB.bindings = {} end
    local bindings, oldKey = EpsilonEditModeDB.bindings, EditMode.GetModifierBinding(id)
    for _, other in ipairs(EditMode.modifierBindingDefinitions) do
        if other.id ~= id and EditMode.GetModifierBinding(other.id) == key then
            bindings[other.id] = oldKey -- swap, so the two gestures never fire together
        end
    end
    bindings[id] = key
    EditMode.PublishModifierBindings()
    return true
end
