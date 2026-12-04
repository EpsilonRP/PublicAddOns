local _, E = ...
local Visibility = {}
E.AddonVisibility = Visibility

local addons = {trpToolbar="totalRP3", arcanumBooks="SpellCreator"}
local active = false
local parked, parents = {}, {}
local watcher = CreateFrame("Frame", "EpsilonEditModeAddonVisibility", UIParent)
watcher:Hide()

function Visibility.Available(key)
    local loaded = IsAddOnLoaded or (C_AddOns and C_AddOns.IsAddOnLoaded)
    return addons[key] ~= nil and loaded ~= nil and loaded(addons[key]) and true or false
end

function Visibility.AvailabilityKey()
    return tostring(Visibility.Available("trpToolbar"))..":"..tostring(Visibility.Available("arcanumBooks"))
end

-- Forbidden frames, such as the Shop's SimpleCheckout among UIParent's children,
-- refuse every method except IsForbidden when addon code calls them, so check
-- that before reading anything else from a frame.
local function readBook(frame)
    if frame.IsForbidden and frame:IsForbidden() then return false end
    local name = frame.GetName and frame:GetName()
    return name and name:match("^SCForgeQuickcast%d+$") ~= nil
end
-- OwnsFrame also sees whatever other addons list in UISpecialFrames, which need not
-- be a frame: a plain table can inherit frame methods that throw when called on it.
local function book(frame)
    if type(frame) ~= "table" then return false end
    local ok, found = pcall(readBook, frame)
    return ok and found or false
end

function Visibility.OwnsFrame(frame)
    return frame == _G.TRP3_Toolbar or book(frame)
end

-- Whether a frame another addon named can be hidden and shown again.
function Visibility.Hideable(frame)
    if type(frame) ~= "table" then return false end
    local ok, usable = pcall(function()
        if frame.IsForbidden and frame:IsForbidden() then return false end
        frame:IsShown()
        return true
    end)
    return ok and usable
end

local function wanted(key)
    local db = EpsilonEditModeDB
    return active and Visibility.Available(key) and db and db.hideEditUIElements
        and db.hideEditUIElements[key] == true
end

local function canReparent(frame)
    return not (InCombatLockdown() and frame.IsProtected and frame:IsProtected())
end

local function park(frame, key)
    if not frame or parked[frame] or not canReparent(frame) then return end
    local parent = frame:GetParent()
    if not parent then return end
    local hidden = parents[parent]
    if not hidden then
        hidden = CreateFrame("Frame", nil, parent)
        hidden:SetAllPoints(parent)
        hidden:SetFrameLevel(parent:GetFrameLevel())
        hidden:Hide()
        parents[parent] = hidden
    end
    -- Preserve IsShown, anchors and addon preferences. In particular, Arcanum's
    -- ToggleVisible saves IsShown immediately after SetShown. Re-hiding in an
    -- OnShow hook would accidentally save the book as disabled for this character.
    parked[frame] = {parent=parent, hidden=hidden, key=key, level=frame:GetFrameLevel()}
    frame:SetParent(hidden)
end

function Visibility.Refresh()
    for frame, state in pairs(parked) do
        if not wanted(state.key) and canReparent(frame) then
            -- Respect an addon that deliberately moved the frame elsewhere.
            if frame:GetParent() == state.hidden then
                frame:SetParent(state.parent)
                frame:SetFrameLevel(state.level)
            end
            parked[frame] = nil
        end
    end
    if wanted("trpToolbar") then park(_G.TRP3_Toolbar, "trpToolbar") end
    if wanted("arcanumBooks") then
        -- Books are named UIParent children in SpellCreator. Do not walk global
        -- indices: deleting a book can leave holes or reuse a name. This also
        -- discovers books created through either the manager or the public API.
        local children = {UIParent:GetChildren()}
        for _, frame in ipairs(children) do
            if book(frame) then park(frame, "arcanumBooks") end
        end
    end
    watcher:SetShown(wanted("trpToolbar") or wanted("arcanumBooks") or next(parked) ~= nil)
end

function Visibility.SetActive(value)
    active = value == true
    Visibility.Refresh()
end

-- Only scan while an enabled option needs it (or a combat-deferred restore is
-- pending). Existing books stay hidden even when their addon calls Show again.
local elapsed = 0
watcher:SetScript("OnUpdate", function(_, delta)
    elapsed = elapsed + delta
    if elapsed < .5 then return end
    elapsed = 0
    Visibility.Refresh()
end)
watcher:RegisterEvent("ADDON_LOADED")
watcher:SetScript("OnEvent", function(_, _, name)
    if name ~= "totalRP3" and name ~= "SpellCreator" then return end
    Visibility.Refresh()
    if E.DockSettings then E.DockSettings.Refresh() end
    if E.RefreshOptions then E.RefreshOptions() end
end)
