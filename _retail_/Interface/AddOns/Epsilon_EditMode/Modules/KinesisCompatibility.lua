local _, EditMode = ...

local movementBindings = { "nudgeForward", "nudgeBack", "nudgeLeft", "nudgeRight", "nudgeUp", "nudgeDown" }
local function MovementHeld(lite)
    if lite then
        -- Use accepted binding input, not a physical key that may belong to WoW.
        if EPSILON_EDIT_MODE_LITENUDGEOWNER ~= EditMode.GetSelectionToken() or
            EPSILON_EDIT_MODE_LITENUDGEWORLD ~= EPSILON_EDIT_MODE_BRIDGEWORLD then return false end
        for index = 1, 6 do
            if _G["EPSILON_EDIT_MODE_LITENUDGE"..index.."H"] == 1 then return true end
        end
    elseif EditMode.GetBinding and IsKeyDown then
        -- Full Edit Mode polls its configurable single physical keys natively.
        -- Match 9.2.7 KeyCommand's handling of bare modifier bindings.
        local modifiers = { SHIFT = IsShiftKeyDown, CTRL = IsControlKeyDown, ALT = IsAltKeyDown }
        for _, id in ipairs(movementBindings) do
            local key = EditMode.GetBinding(id)
            local modifier = modifiers[key]
            if key and (modifier and modifier() or not modifier and IsKeyDown(key)) then return true end
        end
    end
    return false
end

-- Claim Shift only while an operation uses it, never just for an idle selection
-- or an armed Grab tool. Kinesis settings and temporary-disable flags stay intact.
function EditMode.OwnsCopyShiftInput()
    local full = EditMode.IsEditMode and EditMode.IsEditMode()
    local lite = not full and EditMode.LiteMode.IsToolsActive()
    if not (lite or full) or InCombatLockdown() or EditMode.IsKeyboardInputProtected() then return false end
    if EditMode.GroupEditing and EditMode.GroupEditing.Current() then return false end

    local duplicateShift = (EPSILON_EDIT_MODE_KEY_DUPLICATE or 16) == 16
    if not duplicateShift then return false end
    if EPSILON_EDIT_MODE_CARRYACTIVE == 1 or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 then
        -- Carry/preview is a placement mode: the player can sprint while moving
        -- the object. Copy/repeat reads Shift when placing, so do not reserve it
        -- for the whole carry or fall through to drag/movement ownership below.
        return false
    end
    if not lite then
        if not duplicateShift or EPSILON_EDIT_MODE_TINTMODE == 1 or
            EPSILON_EDIT_MODE_DELETEMODE == 1 then return false end
        if EPSILON_EDIT_MODE_GRABMODE == 1 then return false end
    end

    local session = EditMode.Session
    local target = session and session.targets[EditMode.GetSelectionToken()]
    return EPSILON_EDIT_MODE_ACTIVE == 1 and target ~= nil and not target.isGroup and
        EditMode.ContextMatches(target.context) and
        -- Gizmo hooks swallow mouse edges before WoW receives them. Its Lua
        -- IsMouseButtonDown can stay false throughout a native drag. The bridge
        -- owns the gesture lifetime, including admission of its release pose.
        (MovementHeld(lite) or (duplicateShift and EPSILON_EDIT_MODE_DRAGGING == 1))
end

local installed = false
local function Install()
    if installed or not EnumerateFrames or type(Kinesis) ~= "table" or
        type(Kinesis.Sprint) ~= "table" or type(Kinesis.Sprint.IsSprinting) ~= "function" then return end

    -- Kinesis 1.0.1 exposes no input-filter API and keeps this frame anonymous.
    -- Its Sprint.lua owns these two methods and boolean state fields. Discover
    -- that unique frame once, after addon loading, without replacing global key
    -- queries or intercepting bindings belonging to WoW or other addons.
    local candidate
    local frame = EnumerateFrames()
    while frame do
        if type(frame) == "table" and type(rawget(frame, "sprintStart")) == "function" and
            type(rawget(frame, "sprintStop")) == "function" and
            type(rawget(frame, "isSprinting")) == "boolean" and
            type(rawget(frame, "isSprintingToggle")) == "boolean" and
            frame.GetScript and frame:GetScript("OnKeyDown") and frame:GetScript("OnKeyUp") then
            if candidate then return end -- do not guess if another addon has the same shape
            candidate = frame
        end
        frame = EnumerateFrames(frame)
    end
    if not candidate then return end
    installed = true
    local state = candidate.epsilonEditModeCopyInput
    if state then
        state.owners[#state.owners + 1] = EditMode.OwnsCopyShiftInput
        return
    end
    state = { owners = { EditMode.OwnsCopyShiftInput }, consumed = false }
    candidate.epsilonEditModeCopyInput = state
    local down, up = candidate:GetScript("OnKeyDown"), candidate:GetScript("OnKeyUp")
    local function OwnsShift()
        for _, owns in ipairs(state.owners) do if owns() then return true end end
        return false
    end
    local function BeginPress(self)
        if not state.press then state.press = { sprinting = self.isSprinting, changed = false } end
        return state.press
    end
    local function Consume(self)
        state.consumed = true
        local press = BeginPress(self)
        -- Undo only a change this press made before the editor took ownership.
        -- Kinesis's dual timer can clear isSprintingToggle after an earlier tap
        -- was released, so that flag cannot identify a sprint belonging to us.
        if press.changed then
            press.changed = false
            if press.sprinting then
                -- The original handler checks Kinesis enable/temporary-disable
                -- settings before restoring a toggle stopped by this press.
                if not self.isSprinting then down(self, "LSHIFT") end
            elseif self.isSprinting then
                self:sprintStop()
            end
        end
        self:SetPropagateKeyboardInput(true)
    end
    candidate:SetScript("OnKeyDown", function(self, key, ...)
        if key == "LSHIFT" and (state.consumed or OwnsShift()) then
            Consume(self)
            return
        end
        if key == "LSHIFT" then
            local press = BeginPress(self)
            down(self, key, ...)
            press.changed = self.isSprinting ~= press.sprinting
            return
        end
        return down(self, key, ...)
    end)
    candidate:SetScript("OnKeyUp", function(self, key, ...)
        -- The bridge may acquire the drag between key-down and key-up without
        -- our OnUpdate running in between (for example a quick copy tap).
        if key == "LSHIFT" and not state.consumed and OwnsShift() then Consume(self) end
        local consumed = state.consumed
        if key == "LSHIFT" then
            state.consumed = false
            state.press = nil
        end
        -- Kinesis treats every key-up as a possible sprint release. Do not let
        -- a movement key release stop a prior sprint during an owned Shift press.
        if consumed then
            self:SetPropagateKeyboardInput(true)
            return
        end
        return up(self, key, ...)
    end)
    local guard = CreateFrame("Frame")
    guard:SetScript("OnUpdate", function()
        if not IsLeftShiftKeyDown() then
            -- Focus loss can hide the release event. Never carry a claim into
            -- the next physical press after that release.
            state.press = nil
            if state.consumed then
                state.consumed = false
                candidate:SetPropagateKeyboardInput(true)
            end
        elseif not state.consumed and OwnsShift() then
            Consume(candidate)
        end
    end)
end

local events = CreateFrame("Frame")
events:SetScript("OnEvent", Install)
-- Kinesis's key handlers are wrapped only once Edit Mode wakes.
local whenAwake = EditMode.WhenAwake or function(fn) fn() end
whenAwake(function()
    events:RegisterEvent("ADDON_LOADED")
    events:RegisterEvent("PLAYER_LOGIN")
    Install()
end)
