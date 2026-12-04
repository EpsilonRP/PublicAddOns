local _, EditMode = ...
local Mode = {}
EditMode.LiteMode = Mode

local keepKeys = {"tools", "spawnWithGrab", "camera", "movement", "wmoInteriors", "extendedZoom"}
local knownKey = {}
for _, key in ipairs(keepKeys) do knownKey[key] = true end

local function Preferences()
    local db = EpsilonEditModeDB
    if not db then return end
    if type(db.liteKeepWhenClosed) ~= "table" then db.liteKeepWhenClosed = {} end
    return db.liteKeepWhenClosed
end

function Mode.KeepWhenClosed(key)
    local preferences = Preferences()
    return knownKey[key] == true and preferences ~= nil and preferences[key] == true
end

function Mode.AllKeptWhenClosed()
    local all, any = true, false
    for _, key in ipairs(keepKeys) do
        local keep = Mode.KeepWhenClosed(key)
        all, any = all and keep, any or keep
    end
    return all, any
end

local function Changed()
    if Mode.RefreshActivity then Mode.RefreshActivity() end
    if EditMode.LiteNoclip then EditMode.LiteNoclip.RefreshActivity() end
    if EditMode.SpawnWithGrab then EditMode.SpawnWithGrab.Tick() end
    if EditMode.RefreshLiteSettings then EditMode.RefreshLiteSettings() end
end

function Mode.SetKeepWhenClosed(key, value)
    local preferences = Preferences()
    if not preferences or not knownKey[key] then return end
    preferences[key] = value and true or false
    -- Retain the old public tools field for addons that display it.
    EpsilonEditModeDB.liteKeepToolsWhenClosed = preferences.tools == true
    Changed()
end

function Mode.SetAllKeepWhenClosed(value)
    local preferences = Preferences()
    if not preferences then return end
    for _, key in ipairs(keepKeys) do preferences[key] = value and true or false end
    EpsilonEditModeDB.liteKeepToolsWhenClosed = preferences.tools
    Changed()
end

function Mode.IsToolsActive()
    if EditMode.IsEditMode() then return true end
    if EditMode.IsLiteMode() then return true end
    return Mode.KeepWhenClosed("tools")
end

function Mode.SetKeepToolsWhenClosed(value)
    Mode.SetKeepWhenClosed("tools", value)
end

function Mode.IsSpawnWithGrabActive()
    local db = EditMode.db
    if EditMode.IsEditMode() then return db ~= nil and db.spawnWithGrabInEditMode ~= false end
    return db ~= nil and db.spawnWithGrab == true
end

function Mode.IsNativeActive()
    local spawn = EditMode.SpawnWithGrab
    return Mode.IsToolsActive() or (spawn and spawn.NeedsNativeActivity()) or false
end

function Mode.IsSelectionActive(data)
    if EditMode.IsReleasingSelection and EditMode.IsReleasingSelection() then return false end
    local spawn = EditMode.SpawnWithGrab
    return Mode.IsToolsActive() or (spawn and spawn.OwnsNativeSelection(data)) or false
end

-- The gizmo shows only where it can edit: the character can build here and the object service is
-- ready (BuildPermission.GizmoAllowed). selected names the selection that wants it.
function Mode.GizmoAllowed(selected)
    local permission = EditMode.BuildPermission
    return not permission or permission.GizmoAllowed(selected) == true
end

-- Shared activity and cleanup; each host owns its actual mode transition.
function Mode.New(host)
    local toolsWereActive = false
    function Mode.RefreshActivity()
        local toolsActive = Mode.IsToolsActive()
        local toolsClosed = toolsWereActive and not toolsActive
        toolsWereActive = toolsActive
        if toolsClosed then
            -- Native retirement may publish a delayed deselect. Retain only the
            -- selection that belonged to this active Lite session.
            EditMode.liteSuspendedSelection = {
                context=EditMode.GetOperationContext(), generation=EditMode.GetSelectionToken(),
            }
            if EditMode.SpawnWithGrab then
                EditMode.SpawnWithGrab.OnNativeSuspended(EditMode.liteSuspendedSelection)
            end
        end
        EPSILON_EDIT_MODE_LITEACTIVE = Mode.IsNativeActive() and 1 or 0
        if not EditMode.IsEditMode() then
            -- A queued exact-spawn adoption needs activity before the native pump,
            -- but must never expose the previous selection while waiting for it.
            local selectionActive = OPLastSelectedObjectData and OPLastSelectedObjectData[1]
                and Mode.IsSelectionActive(OPLastSelectedObjectData)
            if not selectionActive then EPSILON_EDIT_MODE_ACTIVE = 0
            elseif not toolsActive then
                EPSILON_EDIT_MODE_ACTIVE = Mode.GizmoAllowed(OPLastSelectedObjectData[1]) and 1 or 0
            end
            -- Ordinary tools keep the host's bridge-availability check before
            -- activation. Only the exact background handoff publishes early.
        end
        if toolsClosed then
            if host.onDisabled then host.onDisabled() end
        end
    end
    -- Full routes compatibility entry points through its world-editing transition.
    if host.setMode then return host.setMode end
    return function(enabled)
        enabled = enabled and true or false
        if enabled == host.enabled() then return end
        if enabled and EditMode.Session then EditMode.Session:Poll() end
        local button = host.button()
        host.setEnabled(enabled)
        Mode.RefreshActivity()
        if EditMode.LiteNoclip then EditMode.LiteNoclip.SetLiteActive(enabled) end
        if button then button:SetChecked(enabled) end
        if EditMode.DockUI then EditMode.LiteUI.SetMenuShown(enabled)
        else host.frame:SetShown(enabled) end
    end
end
