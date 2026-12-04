local ADDON, Catalogue = ...

-- The catalogue owns its data, UI and lifetime. Editors may register services,
-- but neither their addon nor their native host is needed to browse or spawn.
_G.EpsilonGameobjectCatalogue = Catalogue
Catalogue.MEDIA = "Interface/AddOns/" .. ADDON .. "/media/"
Catalogue.CHAT_SENTINEL = "|cff4594c1[Epsilon Catalogue]|r"
Catalogue.Cat = {}
Catalogue.slash = {}
local bus, loginCallbacks = {}, {}
local loggedIn, loaded = false, false
-- Asleep until Edit Mode wakes it (Catalogue.Wake; Edit Mode's Dormancy.lua): at login under
-- DirectX 11, never under DirectX 12. On its own it wakes at login. Nothing of it runs while asleep.
local awake, wakeAsked = false, false
local editor, rawSend
local worldEpoch = 0

local function safe(fn, ...)
    local ok, result = pcall(fn, ...)
    if not ok then geterrorhandler()(result) end
    return ok, result
end

function Catalogue.Cat.On(event, fn)
    if type(event) ~= "string" or type(fn) ~= "function" then return end
    bus[event] = bus[event] or {}
    bus[event][#bus[event] + 1] = fn
    return fn
end

function Catalogue.Cat.Fire(event, ...)
    local listeners = bus[event]
    if not listeners then return end
    for i = 1, #listeners do safe(listeners[i], ...) end
end

-- fn runs once the Catalogue wakes, which is always after login.
function Catalogue.RegisterLoginCallback(fn)
    if type(fn) ~= "function" then return end
    if awake then safe(fn) else loginCallbacks[#loginCallbacks + 1] = fn end
end
function Catalogue.IsAwake() return awake end
function Catalogue.Wake()
    if awake then return end
    if not loggedIn then wakeAsked = true; return end
    awake = true
    local callbacks = loginCallbacks
    loginCallbacks = {}
    for i = 1, #callbacks do safe(callbacks[i]) end
end

function Catalogue.InitializeSavedVariables()
    if loaded then return Catalogue.db end
    if type(EpsilonGameobjectCatalogueDB) ~= "table" then EpsilonGameobjectCatalogueDB = {} end
    Catalogue.db = EpsilonGameobjectCatalogueDB
    if type(Catalogue.db.catalogue) ~= "table" then Catalogue.db.catalogue = {} end
    if type(Catalogue.db.options) ~= "table" then Catalogue.db.options = {} end
    loaded = true
    return Catalogue.db
end

function Catalogue.RegisterEditor(host)
    if type(host) ~= "table" then return false end
    -- The first editor to register keeps native placement.
    if editor and editor ~= host then return false end
    editor = host
    host.Cat, host.AssetStream = Catalogue.Cat, Catalogue.AssetStream
    Catalogue.SyncEditorOptions()
    return true
end

function Catalogue.GetEditor() return editor end
-- A short code from the editor's object service ("Missing"), in the editor's plain words; a sentence
-- as it is.
function Catalogue.PlainReason(reason, context)
    if editor and type(editor.ReasonText) == "function" then return editor.ReasonText(reason, context) end
    return reason
end
-- Retail player housing's catalogue sounds come from the editor's Housing sounds while it is
-- present and they are on. Otherwise the catalogue keeps the plain click it always made.
function Catalogue.UISound(cue, fallbackKit, minGap)
    local sounds = editor and editor.HousingSounds
    if sounds and type(sounds.Cue) == "function"
        and pcall(sounds.Cue, cue, fallbackKit, { anywhere = true, minGap = minGap }) then return end
    if fallbackKit and type(PlaySound) == "function" then pcall(PlaySound, fallbackKit) end
end
-- A plain click for something Edit Mode's housing sounds cover in its own way (a tile click
-- picks the object up, which plays the pickup sound), so it is skipped while they play.
function Catalogue.UIClick(kit)
    local sounds = editor and editor.HousingSounds
    if sounds and type(sounds.Legacy) == "function" and pcall(sounds.Legacy, kit) then return end
    if type(PlaySound) == "function" then pcall(PlaySound, kit) end
end
-- Each Grab new spawns switch chooses the cursor preview: nothing is spawned until the click, so a
-- cancel leaves nothing behind. Outside Edit Mode a still right-click cancels the preview too.
function Catalogue.CanUseCursorPlacement()
    if editor == nil then return false end
    local db = editor.db
    if EPSILON_EDIT_MODE_EDITMODE == 1 then
        return not (db and db.spawnWithGrabInEditMode == false)
    end
    return db ~= nil and db.spawnWithGrab == true
end
function Catalogue.WantsSpawnCarry()
    local spawn = editor and editor.SpawnWithGrab
    if spawn and type(spawn.IsActive) == "function" then return spawn.IsActive() end
    return editor and editor.SpawnWithGrab and editor.SpawnWithGrab.enabled == true
        and editor.IsLiteMode and editor.IsLiteMode() == true or false
end
function Catalogue.DelegateSpawnWithGrab(command, callback, options)
    local service = editor and editor.SpawnWithGrab
    if not (service and type(service.RequestCatalogue) == "function") then
        return false, "Spawn with Grab isn't available right now."
    end
    return service.RequestCatalogue(command, callback, options)
end

-- Optional editor services are looked up at use time, including late-loaded tools.
setmetatable(Catalogue, { __index = function(_, key)
    if key == "SelectionFilter" or key == "HandleDeleteUndoLink"
        or key == "ObjectEditing" or key == "GameObjectTransport" then
        return editor and editor[key]
    end
end })

function Catalogue.GetOperationContext()
    if editor and editor.GetOperationContext then return editor.GetOperationContext() end
    local phase = C_Epsilon and C_Epsilon.GetPhaseId and C_Epsilon.GetPhaseId() or 0
    return tostring(worldEpoch) .. ":" .. tostring(phase)
end
function Catalogue.ContextMatches(context) return context == Catalogue.GetOperationContext() end
function Catalogue.GetSelectionToken()
    return editor and editor.GetSelectionToken and editor.GetSelectionToken() or 0
end
function Catalogue.SetPendingAdoption(...)
    if editor and editor.SetPendingAdoption then return editor.SetPendingAdoption(...) end
end
function Catalogue.AdoptSpawn(...)
    if editor and editor.AdoptSpawn then return editor.AdoptSpawn(...) end
end
function Catalogue.ExtractCreatedSpawnId(...)
    if editor and editor.ExtractCreatedSpawnId then return editor.ExtractCreatedSpawnId(...) end
end
function Catalogue.fnum(value)
    if editor and editor.fnum then return editor.fnum(value) end
    return string.format("%.6f", tonumber(value) or 0):gsub(",", ".")
end
local optionDefaults = {
    catalogueQuickAssign = false,
    catalogueQuickCollectionAssign = true,
    catalogueTileSize = 100,
}
-- The tile size belongs to the catalogue alone: the editor keeps no mirror.
local catalogueOnly = { catalogueTileSize = true }
-- Tile size is a whole percentage of the Medium tile, set on the slider under the tiles or the one in
-- Settings > Catalogue > Previews, which holds the same range and step. Saves from before the
-- sliders name one of three sizes; each reads as the nearest step.
Catalogue.TILE_SIZE_MIN, Catalogue.TILE_SIZE_MAX, Catalogue.TILE_SIZE_STEP = 70, 140, 5
local namedTileSizes = { small = 80, medium = 100, large = 120 }
-- The value to keep for an option, or nil when it is not one.
local function optionValue(key, value)
    if key == "catalogueTileSize" then
        if type(value) ~= "number" or value ~= value then return nil end
        value = math.floor(value + .5)
        if value < Catalogue.TILE_SIZE_MIN or value > Catalogue.TILE_SIZE_MAX then return nil end
        return value
    end
    if type(value) ~= type(optionDefaults[key]) then return nil end
    return value
end
function Catalogue.GetOption(key)
    if optionDefaults[key] == nil then return nil end
    local options = Catalogue.db and Catalogue.db.options
    local saved = options and options[key]
    if key == "catalogueTileSize" and type(saved) == "string" then saved = namedTileSizes[saved] end
    saved = optionValue(key, saved)
    if saved ~= nil then return saved end
    -- Defaults are not saved.
    return optionDefaults[key]
end
function Catalogue.SyncEditorOptions()
    local options = editor and editor.db and editor.db.options
    if type(options) ~= "table" then return end
    for key in pairs(optionDefaults) do
        if not catalogueOnly[key] then options[key] = Catalogue.GetOption(key) end
    end
end
-- The tile size sliders send every step they pass. The first change re-lays the window at once;
-- later ones wait until a fifth of a second has passed since the last re-layout, so a drag
-- re-lays it a few times a second and always ends on the slider's last value.
local TILE_RELAYOUT_GAP = 0.2
local tileRelaidAt, tileRelayoutQueued
local function now() return type(GetTime) == "function" and GetTime() or 0 end
local function relayTiles()
    tileRelayoutQueued, tileRelaidAt = nil, now()
    local panel = Catalogue.Cat.Panel
    if panel and panel.ApplyTileSize then panel.ApplyTileSize() end
end
local function queueTileRelayout()
    if tileRelayoutQueued then return end
    local wait = tileRelaidAt and tileRelaidAt + TILE_RELAYOUT_GAP - now() or 0
    if wait <= 0 or not (C_Timer and C_Timer.After) then relayTiles(); return end
    tileRelayoutQueued = true
    C_Timer.After(wait, relayTiles)
end
function Catalogue.SaveOption(key, value, fromEditor)
    if optionDefaults[key] == nil or not Catalogue.db then return false end
    value = optionValue(key, value)
    if value == nil then return false end
    Catalogue.db.options[key] = value
    if key == "catalogueTileSize" then queueTileRelayout()
    elseif not fromEditor and editor and editor.SaveOption then editor.SaveOption(key, value) end
    return true
end

local function initializeTransport()
    if rawSend then return end
    local commands = EpsilonLib and EpsilonLib.AddonCommands
    if commands and type(commands.Register) == "function" then
        local ok, sender = pcall(commands.Register, "EpsilonGameobjectCatalogue")
        if ok and type(sender) == "function" then rawSend = sender end
    end
    Catalogue.sendIsFallback = not rawSend
end
function Catalogue.IsFallbackTransport()
    if editor then return editor.sendIsFallback == true end
    initializeTransport()
    return not rawSend
end
function Catalogue.send(command, callback, showMessages, options)
    if editor and editor.send then return editor.send(command, callback, showMessages, options) end
    initializeTransport()
    if rawSend then return rawSend(command, callback, showMessages) end
    -- EpsiBuilder uses the normal SAY command route without EpsilonLib. There is
    -- no acknowledgement on this path, so the UI reports sent, never confirmed.
    if type(SendChatMessage) ~= "function" then return nil, "Couldn't reach the server. Try again." end
    SendChatMessage("." .. command, "SAY")
end

Catalogue.Feedback = {}
for _, kind in ipairs({ "Info", "Success", "Warning", "Error" }) do
    local method = kind
    Catalogue.Feedback[method] = function(message)
        local feedback = editor and editor.Feedback or _G.EpsilonFeedback
        if feedback and type(feedback[method]) == "function" then return feedback[method](message) end
        if UIErrorsFrame and UIErrorsFrame.AddMessage then
            UIErrorsFrame:AddMessage(tostring(message), 1, method == "Error" and 0.1 or 0.82, 0)
        elseif DEFAULT_CHAT_FRAME then
            DEFAULT_CHAT_FRAME:AddMessage(Catalogue.CHAT_SENTINEL .. " " .. tostring(message))
        end
    end
end

function Catalogue.Toggle()
    local panel = Catalogue.Cat.Panel
    if panel and panel.Toggle then panel.Toggle() end
end
SLASH_EPSILONGAMEOBJECTCATALOGUE1 = "/gocatalogue"
SLASH_EPSILONGAMEOBJECTCATALOGUE2 = "/catalogue"
SlashCmdList.EPSILONGAMEOBJECTCATALOGUE = function(message)
    local verb, rest = tostring(message or ""):match("^%s*(%S*)%s*(.-)%s*$")
    if verb == "" then return Catalogue.Toggle() end
    -- Asleep under DirectX 12 (with Edit Mode), a verb only offers the switch, as opening does.
    if not awake then return Catalogue.Toggle() end
    local fn = Catalogue.slash[verb:lower()]
    if fn then return fn(rest) end
    Catalogue.Feedback.Info("Use /gocatalogue to open the object catalogue.")
end

local lifecycle = CreateFrame("Frame")
lifecycle:RegisterEvent("ADDON_LOADED")
lifecycle:RegisterEvent("PLAYER_LOGIN")
lifecycle:RegisterEvent("PLAYER_LEAVING_WORLD")
lifecycle:SetScript("OnEvent", function(_, event, name)
    if event == "ADDON_LOADED" then
        if name == ADDON then Catalogue.InitializeSavedVariables(); initializeTransport()
        elseif name == "EpsilonLib" then initializeTransport() end
    elseif event == "PLAYER_LOGIN" then
        loggedIn = true
        -- An editor wakes the Catalogue itself, right after this.
        if wakeAsked or not editor then Catalogue.Wake() end
    elseif event == "PLAYER_LEAVING_WORLD" then
        worldEpoch = worldEpoch + 1
    end
end)
