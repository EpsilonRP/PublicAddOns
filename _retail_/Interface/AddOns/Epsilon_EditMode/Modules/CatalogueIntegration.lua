local ADDON, EditMode = ...
-- The catalogue is required by full Edit Mode and optional in Lite. This adapter is the
-- editor-owned boundary: the catalogue owns its panel, settings, records, and module bus.
local function catalogue()
    return _G.EpsilonGameobjectCatalogue
end

local function attach()
    local service = catalogue()
    if not (service and type(service.RegisterEditor) == "function") then return false end
    service.RegisterEditor(EditMode)
    return true
end

local function call(module, method, ...)
    local service = catalogue()
    local owner = service and service.Cat and service.Cat[module]
    local fn = owner and owner[method]
    if type(fn) ~= "function" then return end
    local ok, err = pcall(fn, ...)
    if not ok then geterrorhandler()(err) end
end
-- The expanded panel, not its collapsed drawer.
local function panelShown()
    local service = catalogue()
    local panel = service and service.Cat and service.Cat.Panel
    if not (panel and type(panel.IsShown) == "function") then return false end
    local ok, shown = pcall(panel.IsShown)
    return ok and shown == true
end

-- Edit Mode needs DirectX 11. The Catalogue's GraphicsApi.lua tells when the game runs DirectX 12
-- and offers the switch.
function EditMode.RunsDirectX12()
    local service = catalogue()
    return service ~= nil and type(service.RunsDirectX12) == "function" and service.RunsDirectX12() == true
end
function EditMode.OfferDirectX11()
    local service = catalogue()
    return service ~= nil and type(service.OfferDirectX11) == "function" and service.OfferDirectX11("editmode") == true
end

function EditMode.ToggleCatalogue()
    if not attach() then
        local feedback = EditMode.Feedback or _G.EpsilonFeedback
        if feedback and type(feedback.Info) == "function" then
            feedback.Info("Enable Epsilon Gameobject Catalogue to browse and spawn objects.")
        end
        return false
    end
    local panel=catalogue().Cat and catalogue().Cat.Panel
    if EditMode.DockState and EditMode.DockState.Enabled() and panel and type(panel.ToggleExpanded)=="function" then
        call("Panel", "ToggleExpanded")
    else call("Panel", "Toggle") end
    return true
end
-- Outside Edit Mode the Catalogue closes, unless the player keeps it open: the Gizmo Dial's
-- Catalogue switch, saved on its own (not one of the keep-when-closed switches). The switch
-- follows what is on screen: opening or closing the Catalogue outside Edit Mode sets it.
function EditMode.CatalogueOutside()
    local db = EpsilonEditModeDB
    return type(db) == "table" and db.catalogueOutsideEditMode == true
end
function EditMode.CatalogueOpen()
    local service = catalogue()
    local panel = service and service.Cat and service.Cat.Panel
    return panel ~= nil and type(panel.IsOpen) == "function" and panel.IsOpen() or false
end
local syncing = false
function EditMode.SetCatalogueOutside(value)
    value = value and true or false
    local db = EpsilonEditModeDB
    if type(db) ~= "table" then return false end
    if value and not attach() then return EditMode.ToggleCatalogue() end
    -- Opening it here needs DirectX 11, as the Catalogue's own toggles do.
    local service = catalogue()
    if value and not EditMode.IsEditMode() and not EditMode.CatalogueOpen()
        and type(service.OfferDirectX11) == "function" and service.OfferDirectX11("catalogue") then
        return false
    end
    db.catalogueOutsideEditMode = value
    if not EditMode.IsEditMode() then
        syncing = true
        if value and not EditMode.CatalogueOpen() then
            call("Data", "SetForeground", true)
            call("Data", "EnsureBuilt")
            call("Panel", "ShowForEditMode")
        elseif not value and EditMode.CatalogueOpen() then
            call("Spawn", "AbortPlacement")
            call("Data", "SetForeground", false)
            call("Panel", "HideAll")
        end
        syncing = false
    end
    return true
end
local loggedIn = false
local function followOpen(open)
    if syncing or not loggedIn or EditMode.IsEditMode() then return end
    local db = EpsilonEditModeDB
    if type(db) == "table" then db.catalogueOutsideEditMode = open and true or false end
end
EditMode.slash.cat = EditMode.ToggleCatalogue
EditMode.slash.catalogue = EditMode.ToggleCatalogue

EditMode.RegisterEditModeCallback(function()
    if not attach() then return end
    call("Data", "SetForeground", true)
    call("Data", "EnsureBuilt")
    call("Panel", "ShowForEditMode")
    -- Entering Edit Mode is the cue to prepare the catalogue's native search index, which no
    -- longer builds at login. A shown panel's first listing query already does that work;
    -- data that is still loading prepares it on DATA_READY, while Data stays in the foreground.
    if not panelShown() then call("Searcher", "PrepareNativeIndex") end
end, function()
    -- Only the Catalogue switch keeps it open; "Keep gizmos and keys" does not.
    -- A placement started in Edit Mode ends with it; outside, the outside Grab switch decides.
    call("Spawn", "AbortPlacement")
    if EditMode.CatalogueOutside() then return end
    syncing = true
    call("Data", "SetForeground", false)
    call("Panel", "HideAll")
    syncing = false
end)
-- The catalogue's world hover tooltip driver runs while Edit Mode is on, and
-- while Select from the Gizmo Dial waits outside it (SelectPick.lua).
EditMode.RegisterEditModeCallback(function()
    if attach() then call("Data", "SetWorldHoverActive", true) end
end, function()
    call("Data", "SetWorldHoverActive", false)
end)
function EditMode.SetWorldHoverOutside(active)
    if EditMode.IsEditMode and EditMode.IsEditMode() then return end
    if not active then call("Data", "SetWorldHoverActive", false)
    elseif attach() then call("Data", "SetWorldHoverActive", true) end
end

attach()
-- The Catalogue sleeps until Edit Mode wakes it (Core.lua); Dormancy.Wake calls this first.
function EditMode.WakeCatalogue()
    if not attach() then return end
    local service = catalogue()
    if type(service.Wake) == "function" then service.Wake() end
end
local whenAwake = EditMode.WhenAwake or EditMode.RegisterLoginCallback
whenAwake(function()
    attach()
    local service = catalogue()
    if service and service.Cat and type(service.Cat.On) == "function" then
        service.Cat.On("CATALOGUE_OPEN_CHANGED", followOpen)
    end
    -- The login restore of the Catalogue's own saved state is not a choice by the player.
    if C_Timer and C_Timer.After then C_Timer.After(0, function() loggedIn = true end) else loggedIn = true end
end)
local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(_, _, name)
    -- The host's SavedVariables become available after the entrypoint's bootstrap. Calling
    -- the idempotent handshake here registers the editor and syncs its catalogue options before
    -- login restore.
    if name == ADDON or name == "Epsilon_GameobjectCatalogue" then attach() end
end)
