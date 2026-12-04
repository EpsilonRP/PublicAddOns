local _, EditMode = ...
-- Under DirectX 12 Edit Mode can't start, so nothing of it runs: none of its hooks, events, timers
-- or keys, and the Catalogue sleeps too. Only the tray button and the Enter Edit Mode key stay, to
-- offer the switch to DirectX 11. Under DirectX 11 everything wakes at login, as it always ran.
local Dormancy = { awake = false }
EditMode.Dormancy = Dormancy

-- The runtime (the Arbiter DLL) registers its EpsilonEditMode_* functions on its first pump after
-- login or /reload. RuntimeRunning is false before that pump, under DirectX 12 and without the DLL.
EditMode.RUNTIME_MISSING = "Edit Mode didn't start. Restart the game from the Epsilon launcher."
function EditMode.RuntimeRunning() return type(_G.EpsilonEditMode_ObjectService) == "function" end

-- Frames whose OnUpdate drives Edit Mode sit under this root. It stays hidden, so none of them
-- runs, until Edit Mode wakes.
local root = CreateFrame("Frame")
root:Hide()
Dormancy.root = root

local queue = {}
local function run(fn)
    local ok, err = pcall(fn)
    if not ok then geterrorhandler()(err) end
end

-- fn runs once Edit Mode wakes, in the order registered; at once if it is awake already.
function EditMode.WhenAwake(fn)
    if type(fn) ~= "function" then return end
    if Dormancy.awake then run(fn) else queue[#queue + 1] = fn end
end
function EditMode.IsAwake() return Dormancy.awake end
-- A frame driving Edit Mode: its OnUpdate runs only once Edit Mode is awake. Modules call it as
-- (E.DriverFrame or CreateFrame)("Frame"), so a test that loads one file alone gets a plain frame.
function EditMode.DriverFrame(kind)
    return CreateFrame(kind or "Frame", nil, root)
end

-- atLogin: woken from PLAYER_LOGIN, before the character is in the world. A later wake (Edit Mode
-- entered once DirectX 12 no longer applies) is in the world already.
function Dormancy.Wake(atLogin)
    if Dormancy.awake then return end
    Dormancy.awake = true
    Dormancy.atLogin = atLogin == true
    root:Show()
    -- The Catalogue wakes first, as it logged in first when both started at login.
    if EditMode.WakeCatalogue then run(EditMode.WakeCatalogue) end
    local pending = queue
    queue = nil
    for i = 1, #pending do run(pending[i]) end
end

-- The DLL registers C_Epsilon.PatchCatalogue_GetSnapshot with the game's own functions, before any
-- addon loads. While it is there and the runtime has not pumped yet, the runtime is starting: until
-- the world has been entered and STARTING_GRACE seconds more. A click or key press always pumps
-- before the game sees it, so only login handlers, timers and frame drivers meet a starting runtime;
-- they wait quietly. A loaded DLL whose runtime is still not running after that did not start.
local STARTING_GRACE = 5
local enteredAt
function EditMode.RuntimeStarting()
    if EditMode.RuntimeRunning() then return false end
    if not (type(C_Epsilon) == "table" and type(C_Epsilon.PatchCatalogue_GetSnapshot) == "function") then
        return false
    end
    return enteredAt == nil or GetTime() - enteredAt < STARTING_GRACE
end
-- What an attempt that finds no runtime says: nil while the runtime is starting.
function EditMode.RuntimeMissingText()
    if EditMode.RuntimeRunning() or EditMode.RuntimeStarting() then return nil end
    return EditMode.RUNTIME_MISSING
end
local entered = CreateFrame("Frame")
entered:SetScript("OnEvent", function(self)
    enteredAt = GetTime()
    self:UnregisterAllEvents()
end)
EditMode.WhenAwake(function()
    -- Woken at login, the world is entered after; a later wake is in the world already.
    if Dormancy.atLogin then entered:RegisterEvent("PLAYER_ENTERING_WORLD") else enteredAt = GetTime() end
end)
