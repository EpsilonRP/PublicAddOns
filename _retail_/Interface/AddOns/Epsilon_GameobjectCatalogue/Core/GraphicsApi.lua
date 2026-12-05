local _, Catalogue = ...

-- Edit Mode's native side starts inside the game's DirectX 11 renderer and never starts under
-- DirectX 12, so Edit Mode's tools and the Catalogue's previews stay off there. Opening either
-- asks the player to switch the game to DirectX 11, which takes effect at the next game start.
-- The switch only saves the setting: changing the renderer while the game runs can crash it.
-- Without the DLL, DirectX 11 would not help: the Catalogue opens as it is, and Edit Mode says its
-- runtime is not running.
local POPUP = "EPSILON_GAMEOBJECT_CATALOGUE_DIRECTX11"
local SUBJECT = { editmode = "Edit Mode", catalogue = "The Catalogue" }
local DIRECTX11 = { D3D11 = true, D3D11_LEGACY = true }
local switched = false -- set to DirectX 11 this session, which still runs what it started with

local function upper(value) return type(value) == "string" and value:upper() or "" end

-- The renderers this computer offers, as the game's Graphics API setting names them. The list
-- is read once: the Gizmo Dial asks on every change it watches.
local offeredList
local function offered()
    if offeredList then return offeredList end
    local list = {}
    if type(GetGraphicsAPIs) ~= "function" then return list end
    local result = { pcall(GetGraphicsAPIs) }
    if not result[1] then return list end
    for i = 2, #result do list[upper(result[i])] = true end
    if next(list) then offeredList = list end
    return list
end

local function setting()
    if type(GetCVar) ~= "function" then return "" end
    local ok, value = pcall(GetCVar, "gxApi")
    return ok and upper(value) or ""
end

-- Edit Mode's native side publishes these once it has started.
local function nativeStarted()
    return type(_G.EpsilonEditMode_ObjectService) == "function"
        or type(_G.EpsilonEditMode_CatalogueViewBegin) == "function"
end

-- The DLL registers C_Epsilon.PatchCatalogue_GetSnapshot as the game starts, before the graphics
-- API matters and whether or not its native side then starts. Only Edit Mode's DLL registers it
-- (another Epsilon DLL registers C_Epsilon alone), so it tells a DLL whose native side did not
-- start from no DLL at all.
local function dllLoaded()
    return type(C_Epsilon) == "table" and type(C_Epsilon.PatchCatalogue_GetSnapshot) == "function"
end
-- Edit Mode's EditMode.RUNTIME_MISSING; the Catalogue also runs without Edit Mode.
local RUNTIME_MISSING = "Edit Mode didn't start. Restart the game from the Epsilon launcher."

-- "switch" while the DLL is loaded and the game runs DirectX 12 with DirectX 11 on offer,
-- "restart" once the switch waits for the next game start, "missing" where the switch would be
-- offered but no DLL is loaded, nil otherwise.
function Catalogue.DirectX11Need()
    if switched then return not nativeStarted() and "restart" or nil end
    local apis = offered()
    if not apis.D3D11 then return nil end
    local current = setting()
    if DIRECTX11[current] then return nil end
    local need
    -- A computer without DirectX 12 runs DirectX 11 whatever the setting says.
    if current == "D3D12" then need = apis.D3D12 and "switch" or nil
    -- The game chose for itself: Edit Mode's native side shows whether DirectX 11 is running.
    elseif not nativeStarted() then need = "switch" end
    if need and not dllLoaded() then return "missing" end
    return need
end

-- True while the game is known to run DirectX 12 with DirectX 11 on offer, and after a switch
-- that waits for the next game start. Edit Mode's button, the Gizmo Dial key and a Catalogue left
-- open stay away then. A setting the game chooses for itself counts only as something opens.
function Catalogue.RunsDirectX12()
    if switched then return true end
    local apis = offered()
    return apis.D3D11 == true and apis.D3D12 == true and setting() == "D3D12"
end

local function switch()
    if type(SetCVar) ~= "function" then return end
    pcall(SetCVar, "gxApi", "D3D11")
    if setting() ~= "D3D11" then
        Catalogue.Feedback.Error("The game kept its Graphics API. Choose DirectX 11 in System > Advanced.")
        return
    end
    switched = true
    Catalogue.Feedback.Success("DirectX 11 is set for your next game start.")
end

local dialogs = StaticPopupDialogs
if type(dialogs) == "table" then dialogs[POPUP] = {
    text = "%s needs DirectX 11, and the game is running DirectX 12.\n\n"
        .. "Switch to DirectX 11? It takes effect the next time you start the game.",
    button1 = "Switch to DirectX 11",
    button2 = "Not now",
    OnAccept = switch,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
} end

-- Called as Edit Mode or the Catalogue opens. True means it answered instead, and the opening
-- stops there.
function Catalogue.OfferDirectX11(subject)
    local need = Catalogue.DirectX11Need()
    if need == "restart" then
        Catalogue.Feedback.Warning("Restart the game to finish switching to DirectX 11.")
    elseif need == "missing" then
        -- The Catalogue browses without the DLL; only Edit Mode needs its runtime.
        if subject ~= "editmode" then return false end
        Catalogue.Feedback.Warning(RUNTIME_MISSING)
    elseif need == "switch" and type(StaticPopup_Show) == "function" then
        StaticPopup_Show(POPUP, SUBJECT[subject] or SUBJECT.catalogue)
    end
    return need ~= nil
end
