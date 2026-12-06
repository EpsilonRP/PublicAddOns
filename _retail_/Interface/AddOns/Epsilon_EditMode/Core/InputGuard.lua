local _, EditMode = ...

-- Keyboard ownership is intentionally independent from override-binding installation. Binding
-- APIs are protected in combat, while focus can change at any time. Keep the bindings installed
-- and reject their dispatch instead.
local explicitCaptures = {}
local escapeCaptures = {}
local lastBlocked = nil

local function HasExplicitCapture()
    return next(explicitCaptures) ~= nil
end

local function ReadKeyboardFocus()
    if GetCurrentKeyBoardFocus then return GetCurrentKeyBoardFocus(), true end
    -- This exact 9.2.7 client provides GetCurrentKeyBoardFocus. If it ever disappears, callers fail
    -- closed instead of allowing native editing keys to run while focus ownership is unknowable.
    return nil, false
end

-- A left press Edit Mode keeps from the game (a selection click, a box or lasso, a marker, T and
-- click, Clean Up) raises no GLOBAL_MOUSE_DOWN, so the game's focus rule (UIParent.lua) never runs
-- and a text field keeps the keyboard. The runtime counts those presses in WORLDPRESSSEQ; apply
-- the rule here and close an open Catalogue menu, as an outside click would.
local lastWorldPress
local function ApplyKeptPressRule()
    local sequence = tonumber(EPSILON_EDIT_MODE_WORLDPRESSSEQ)
    local pressed = sequence ~= nil and lastWorldPress ~= nil and sequence ~= lastWorldPress
    lastWorldPress = sequence
    if not pressed then return end
    local mouseFocus = GetMouseFocus and GetMouseFocus()
    local catalogue = EpsilonGameobjectCatalogue and EpsilonGameobjectCatalogue.Cat
    if catalogue and catalogue.Style and catalogue.Style.CloseMenu then catalogue.Style.CloseMenu() end
    if IsModifierKeyDown and IsModifierKeyDown() then return end
    local focus = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
    if focus and not (focus.IsForbidden and focus:IsForbidden()) and focus.ClearFocus and focus ~= mouseFocus
        and not (focus.HasStickyFocus and focus:HasStickyFocus()) then
        focus:ClearFocus()
    end
end

local PublishEscapeFocus
function EditMode.RefreshKeyboardInputProtection()
    ApplyKeptPressRule()
    if PublishEscapeFocus then PublishEscapeFocus() end
    local focus, focusKnown = ReadKeyboardFocus()
    -- In 9.2.7 ChatEdit_OnEditFocusLost deliberately leaves ACTIVE_CHAT_EDIT_BOX assigned when the
    -- draft is non-empty. It marks the retained chat session, not current keyboard ownership.
    local chatFocused = focusKnown and focus ~= nil and focus == ACTIVE_CHAT_EDIT_BOX
    local blocked = HasExplicitCapture() or not focusKnown or focus ~= nil
    EPSILON_EDIT_MODE_KEYBOARD_FOCUS = blocked and 1 or 0
    EPSILON_EDIT_MODE_CHAT_FOCUS = chatFocused and 1 or 0
    if blocked ~= lastBlocked then
        EPSILON_EDIT_MODE_KEYBOARD_FOCUS_GEN = (EPSILON_EDIT_MODE_KEYBOARD_FOCUS_GEN or 0) + 1
        lastBlocked = blocked
    end
    return blocked
end

function EditMode.IsKeyboardInputProtected()
    return EditMode.RefreshKeyboardInputProtection()
end

-- The vertex snap key is held while it can snap or pick a pivot, and not typed into a text field.
-- The Catalogue's world hover name reads this every frame, to stay off the snap points.
function EditMode.VertexSnapKeyDown()
    local key = EditMode.GetBinding and EditMode.GetBinding("vertexSnap")
    return type(key) == "string" and key ~= "" and IsKeyDown(key)
        and (EPSILON_EDIT_MODE_VSNAP == 1 or EPSILON_EDIT_MODE_VPIVOT == 1)
        and not EditMode.IsKeyboardInputProtected()
end

-- Keyboard-enabled Frames (unlike EditBoxes) are invisible to GetCurrentKeyBoardFocus. Owners use
-- this shared capture registry so binding capture and other modal key readers receive
-- the same Lua/native protection as chat.
function EditMode.SetKeyboardCapture(owner, active)
    if owner == nil then return end
    explicitCaptures[owner] = active and true or nil
    EditMode.RefreshKeyboardInputProtection()
end

-- A popup owns Escape only while it is on screen. A frame shown or hidden while its parent is
-- hidden runs no OnShow or OnHide, so its claim can outlive it: the Catalogue tour, built hidden,
-- kept Escape from clearing the selection and from cancelling a placement.
-- Owners that are not frames count as shown.
local function OnScreen(owner)
    if type(owner) ~= "table" or type(owner.IsVisible) ~= "function" then return true end
    local ok, visible = pcall(owner.IsVisible, owner)
    return not ok or visible and true or false
end

-- The first popup other than exceptOwner that owns Escape now, for the frame log.
function EditMode.EscapeCaptureOwner(exceptOwner)
    for owner in pairs(escapeCaptures) do
        if owner ~= exceptOwner and OnScreen(owner) then return owner end
    end
end

-- The runtime reads this before it cancels a placement with Escape. RefreshKeyboardInputProtection
-- republishes it every editor tick, so a popup that left the screen unseen releases the key.
PublishEscapeFocus = function()
    EPSILON_EDIT_MODE_ESCAPE_FOCUS = EditMode.EscapeCaptureOwner() ~= nil and 1 or 0
end

-- Ordinary popups consume Escape, but propagate action-bar and editor shortcuts.
-- Publish that one key separately so native placement cancellation cannot steal it.
function EditMode.SetEscapeCapture(owner, active)
    if owner == nil then return end
    escapeCaptures[owner] = active and true or nil
    PublishEscapeFocus()
end

function EditMode.IsEscapeInputProtected(exceptOwner)
    return EditMode.EscapeCaptureOwner(exceptOwner) ~= nil
end

-- Use only for hidden override-binding proxies. Visible toolbar buttons keep their ordinary mouse
-- behavior even when an EditBox happens to retain focus.
function EditMode.SetProtectedBindingHandler(button, handler)
    button.epsilonEditModeProtectedBinding = true
    button:SetScript("OnClick", function(self, ...)
        if EditMode.RefreshKeyboardInputProtection() then return end
        -- When a key last ran an action: housing sounds use the shortcut variant for it.
        EditMode.lastBindingAt = GetTime and GetTime() or nil
        return handler(self, ...)
    end)
end

local whenAwake = EditMode.WhenAwake or function(fn) fn() end
whenAwake(function()
    if not hooksecurefunc then return end
    if ChatEdit_OnEditFocusGained then
        hooksecurefunc("ChatEdit_OnEditFocusGained", EditMode.RefreshKeyboardInputProtection)
    end
    if ChatEdit_OnEditFocusLost then
        hooksecurefunc("ChatEdit_OnEditFocusLost", EditMode.RefreshKeyboardInputProtection)
    end
    if ChatEdit_ActivateChat then
        hooksecurefunc("ChatEdit_ActivateChat", EditMode.RefreshKeyboardInputProtection)
    end
    if ChatEdit_DeactivateChat then
        hooksecurefunc("ChatEdit_DeactivateChat", EditMode.RefreshKeyboardInputProtection)
    end
end)

EPSILON_EDIT_MODE_ESCAPE_FOCUS = 0
EditMode.RefreshKeyboardInputProtection()
