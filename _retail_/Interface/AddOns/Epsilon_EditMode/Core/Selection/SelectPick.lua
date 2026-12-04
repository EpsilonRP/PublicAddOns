local _, E = ...
-- Select, from the Gizmo Dial or its own key: the next click on a world object, in or out of Edit
-- Mode, makes that object the one selected with .gob select. One object, then Select ends; it
-- waits again only when chosen again.
-- The runtime names the clicked object (EPSILON_EDIT_MODE_SELECTPICK*), the
-- object service reads its spawn ID, and `gobject select <spawn>` selects it on the server, with
-- the highlight and chat lines that command always gives. Edit Mode's own selection is left alone.
local Pick = {serial = 0}
E.SelectPick = Pick
local P = "EPSILON_EDIT_MODE_"
local U32 = 4294967296
local COMBAT = "Edit Mode is unavailable in combat."
Pick.KEY_BUTTON = "EpsilonEditModeBindSelectPick"

local function feedback(kind, text)
    if E.Feedback and E.Feedback[kind] then E.Feedback[kind](text) end
end
local function refreshDial()
    if E.GizmoDial and E.GizmoDial.Refresh then E.GizmoDial.Refresh() end
end
-- While it waits outside Edit Mode the object under the pointer shows its name, as in Edit Mode
-- (the Catalogue's hover tooltip; CatalogueIntegration.lua).
local function worldHover(on)
    if E.SetWorldHoverOutside then E.SetWorldHoverOutside(on) end
end
-- The runtime names a clicked object, in or out of Edit Mode, once it is running.
function Pick.Supported()
    return E.RuntimeRunning()
end
function Pick.Armed() return Pick.active ~= nil end
local function canBuild()
    local permission = E.BuildPermission
    return not permission or (E.IsEditMode and E.IsEditMode()) or permission.CanBuildHere() == true
end
-- A Catalogue placement or a carried object keeps its own clicks.
local function placing()
    return _G[P.."CARRYACTIVE"] == 1 or _G[P.."PREVIEWACTIVE"] == 1
end

-- Esc ends a waiting Select; every other key passes through to the game. Keyboard passthrough can
-- only be arranged out of combat, and a fight ends Select anyway.
local keys
local function listen(on)
    if not keys and on then
        keys = CreateFrame("Frame", "EpsilonEditModeSelectPickKeys", UIParent)
        keys:SetFrameStrata("FULLSCREEN_DIALOG")
        keys:SetScript("OnKeyDown", function(self, key)
            local escape = key == "ESCAPE"
            if not InCombatLockdown() then self:SetPropagateKeyboardInput(not escape) end
            if escape then Pick.Cancel() end
        end)
        keys:SetScript("OnKeyUp", function(self)
            if not InCombatLockdown() then self:SetPropagateKeyboardInput(true) end
        end)
    end
    if not keys or InCombatLockdown() then return end
    if on then
        keys:Show(); keys:EnableKeyboard(true); keys:SetPropagateKeyboardInput(true)
    else
        keys:EnableKeyboard(false); keys:Hide()
    end
end

function Pick.Arm()
    if InCombatLockdown() then feedback("Info", COMBAT); return false end
    if not Pick.Supported() then
        local text = E.RuntimeMissingText()
        if text then feedback("Info", text) end
        return false
    end
    if not canBuild() then feedback("Info", "Select works in phases where you can build."); return false end
    if placing() then feedback("Info", "Place or cancel the object you're placing first."); return false end
    -- A new number for each wait. The runtime remembers the last one a click answered, so a
    -- number reused after /reload would wait for nothing; the client's clock only moves forward.
    local request = math.max(Pick.serial + 1, math.floor((GetTime() or 0) * 1000))
    Pick.serial = request
    Pick.active = {request = request, seen = tonumber(_G[P.."SELECTPICKSEQ"]) or 0,
        context = E.GetOperationContext and E.GetOperationContext()}
    _G[P.."SELECTPICK"] = request
    listen(true)
    worldHover(true)
    refreshDial()
    return true
end
function Pick.Cancel()
    if not Pick.active then return false end
    Pick.active = nil
    _G[P.."SELECTPICK"] = 0
    listen(false)
    worldHover(false)
    refreshDial()
    return true
end
function Pick.Toggle()
    if Pick.active then return Pick.Cancel() end
    return Pick.Arm()
end

-- The spawn the server's reply names as selected, if it names one.
function Pick.ReplySpawn(rows)
    if type(rows) ~= "table" then return nil end
    for _, row in ipairs(rows) do
        local spawn = type(row) == "string" and row:match("|Hgameobject_GUID:(%d+)|h")
        if spawn then return E.ObjectRecords and E.ObjectRecords.Decimal(spawn) or spawn end
    end
end
-- The first line of a reply, without its colour codes and links.
function Pick.ReplyText(rows)
    local row = type(rows) == "table" and rows[1]
    if type(row) ~= "string" then return nil end
    row = row:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h(.-)|h", "%1"):gsub("^%s+", ""):gsub("%s+$", "")
    return row ~= "" and row or nil
end

-- The editor sends no other gameobject command of its own (GameObjectTransport.CheckCommand), so
-- only the commands Select queued itself pass.
Pick.outgoing = {}
function Pick.Sends(command)
    return type(command) == "string" and command:match("^gobject select %d+$") ~= nil
        and Pick.outgoing[command] ~= nil
end

-- .gobject select matches its number against both entry IDs and spawn IDs, taking the nearest
-- match within 533 yards of the character, so a number only fits up to 32 bits. The reply says
-- which object it chose.
function Pick.Command(record)
    local Records = E.ObjectRecords
    local spawn = record and (Records and Records.Decimal(record.spawn) or tostring(record.spawn))
    if not spawn or spawn == "0" then
        feedback("Error", "Couldn't read that object. Choose Select and click it again."); return false
    end
    if #spawn > 10 or (tonumber(spawn) or U32) >= U32 then
        feedback("Error", "This object's ID is too large for .gob select."); return false
    end
    local editing = E.IsEditMode and E.IsEditMode()
    local command = "gobject select "..spawn
    Pick.outgoing[command] = (Pick.outgoing[command] or 0) + 1
    local function done()
        local count = (Pick.outgoing[command] or 1) - 1
        Pick.outgoing[command] = count > 0 and count or nil
    end
    local op, reason = E.Transactions:Submit({commands = {command}, single = true, initiatedCommand = command,
        kind = "select-object", context = record.context, override = false, callback = function(success, rows)
        done()
        if not success then
            local said = Pick.ReplyText(rows)
            feedback("Error", said and ("The server didn't select it: "..said)
                or "The server didn't select it. .gob select reaches 533 yards from your character.")
            return
        end
        local chosen = Pick.ReplySpawn(rows)
        if chosen and chosen ~= spawn then
            feedback("Warning", "The server selected a different object (GUID "..chosen.."), one nearer to you "
                .."with the same number.")
            return
        end
        -- Leaving Edit Mode brings back the object selected outside it; this one is that now.
        -- Success says nothing: the server's highlight and the gizmo show the selection.
        if editing and E.IsEditMode() and E.KeepOutsideSelection then
            E.KeepOutsideSelection({raw = record.raw, spawn = spawn, context = record.context})
        end
    end})
    if not op then
        done()
        feedback("Error", "Couldn't select it. Give it a moment and try again.")
        return false
    end
    return true
end

-- The clicked object's spawn ID comes from the object service, by its exact GUID.
function Pick.Select(guid, world, context)
    local editing = E.ObjectEditing
    if not (editing and editing.Identify) then return false end
    local token = {}
    Pick.pending = token
    local request = editing.Identify({guid = guid, world = world, context = context}, function(record)
        if Pick.pending ~= token then return end
        Pick.pending = nil
        Pick.Command(record)
    end, function()
        if Pick.pending ~= token then return end
        Pick.pending = nil
        feedback("Error", "Couldn't read that object. Choose Select and click it again.")
    end)
    if not request and Pick.pending == token then
        Pick.pending = nil
        feedback("Error", "Couldn't read that object. Choose Select and click it again.")
        return false
    end
    return true
end

local function words()
    local guid = {}
    for i, key in ipairs({"LOW_LO", "LOW_HI", "HIGH_LO", "HIGH_HI"}) do
        local value = tonumber(_G[P.."SELECTPICK_GUID_"..key])
        if not value or value < 0 or value >= U32 or value ~= math.floor(value) then return nil end
        guid[i] = value
    end
    if guid[1] == 0 and guid[2] == 0 and guid[3] == 0 and guid[4] == 0 then return nil end
    return guid
end
-- Every frame while Select waits: the answer, or what ends the wait.
function Pick.Tick()
    local active = Pick.active
    if not active then return end
    if InCombatLockdown() or placing() or not canBuild() or not Pick.Supported()
        or (E.ContextMatches and not E.ContextMatches(active.context)) then
        Pick.Cancel(); return
    end
    local sequence = tonumber(_G[P.."SELECTPICKSEQ"]) or 0
    if sequence == active.seen then return end
    active.seen = sequence
    if tonumber(_G[P.."SELECTPICKREQUEST"]) ~= active.request then return end
    local world, guid = tonumber(_G[P.."SELECTPICKWORLD"]), words()
    -- One click, then Select ends.
    Pick.Cancel()
    if guid and world == tonumber(_G[P.."BRIDGEWORLD"]) then Pick.Select(guid, world, active.context) end
end

-- Opening or closing Edit Mode ends a wait begun on the other side.
if E.RegisterEditModeCallback then E.RegisterEditModeCallback(function() Pick.Cancel() end, function() Pick.Cancel() end) end

if type(CreateFrame) == "function" then
    local proxy = CreateFrame("Button", Pick.KEY_BUTTON, UIParent)
    local function handler() Pick.Toggle() end
    if E.SetProtectedBindingHandler then E.SetProtectedBindingHandler(proxy, handler)
    else proxy:SetScript("OnClick", handler) end
    local driver = (E.DriverFrame or CreateFrame)("Frame")
    local whenAwake = E.WhenAwake or function(fn) fn() end
    whenAwake(function()
        driver:RegisterEvent("PLAYER_REGEN_DISABLED")
        driver:RegisterEvent("PLAYER_REGEN_ENABLED")
        driver:RegisterEvent("PLAYER_LEAVING_WORLD")
    end)
    driver:SetScript("OnEvent", function(_, event)
        -- A wait that ended during a fight lets go of the keyboard once the fight is over.
        if event == "PLAYER_REGEN_ENABLED" then
            if not Pick.active then listen(false) end
        else Pick.Cancel() end
    end)
    driver:SetScript("OnUpdate", function() Pick.Tick() end)
end
