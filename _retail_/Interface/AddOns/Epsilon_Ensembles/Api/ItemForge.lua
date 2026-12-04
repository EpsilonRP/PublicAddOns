-- ===========================================================================
--  Api/ItemForge.lua — side-effect: forge a new item via chat commands
--
--  Replica of the PhaseToolkit forge-create flow, independent of PhaseToolkit:
--    1. Snapshot bag contents.
--    2. Send ".forge item create <name>" via GUILD chat (required so BAG_UPDATE
--       fires). Name folds into create; no separate `set name` step.
--    3. On BAG_UPDATE, diff vs. snapshot -> detect the new itemID.
--    4. GetItemInfo -> itemLink (modern-format fallback link if nil).
--    5. Sequential forge commands (1s gap):
--         "forge item set icon <link> <icon>"
--         "forge item set class <link> 4"        (armor)
--         "forge item set inventorytype <link> 2" (necklace placeholder)
--    6. onComplete(itemId, itemLink)
--
--  Uses EpsilonLib.AddonCommands for the set-chain. ".forge item create"
--  goes through SendChatMessage because the addon-command system does not
--  trigger the BAG_UPDATE detection path.
-- ===========================================================================

local _, EpsilonEnsembles = ...

local ItemForge = {}
EpsilonEnsembles.Api = EpsilonEnsembles.Api or {}
EpsilonEnsembles.Api.ItemForge = ItemForge

local sendCmd, sendCmdChain
if EpsilonLib and EpsilonLib.AddonCommands then
    sendCmd, sendCmdChain = EpsilonLib.AddonCommands.Register("EpsilonEnsembles", false)
end

-- Minimal modern item link. 19 payload fields / 18 colons; common quality.
-- Format: |cnIQ1|Hitem:<id>:[18 colons -> linkLevel:spec... filled]|h[<text>]|h|r
local minItemLink = "|cnIQ1|Hitem:%d::::::::60:250::::::::|h[%s]|h|r"

-- Delay (seconds) between sequential forge item set commands. Increase if
-- the server isn't ready for the next command when the prior one completes.
local COMMAND_DELAY = 1.0

-- Debug print helper. Prefix tags all output so it can be grep / filtered.
local DEBUG = false
local function dprint(...)
    if DEBUG then print("[EpsiEns][Forge]", ...) end
end

--------------------------------------------------------------------------
-- Send a list of forge commands sequentially, waiting COMMAND_DELAY seconds
-- after each ack before sending the next. Bypasses sendCmdChain's zero-gap
-- next-frame scheduling.
-- @param commands string[]
-- @param onAllDone function(success, allReturnMessages)
--------------------------------------------------------------------------
local function sendForgeCommandChain(commands, onAllDone)
    local allReturnMessages = {}
    local index = 1

    local function sendNext()
        if index > #commands then
            dprint("chain complete: " .. (#commands) .. " commands ok")
            if onAllDone then onAllDone(true, allReturnMessages) end
            return
        end
        local command = commands[index]
        dprint(("sending command %d/%d: %s"):format(index, #commands, command))
        sendCmd(command, function(success, returnMessages)
            allReturnMessages[index] = returnMessages
            dprint(("command %d result: success=%s"):format(index, tostring(success)))
            if returnMessages then
                for _, m in ipairs(returnMessages) do
                    dprint(("  reply: %s"):format(m))
                end
            end
            if not success then
                
                if onAllDone then onAllDone(false, allReturnMessages) end
                return
            end
            index = index + 1
            -- Delay before next command so server settles.
            C_Timer.After(COMMAND_DELAY, sendNext)
        end, false)
    end

    sendNext()
end

--------------------------------------------------------------------------
-- Exposed to other modules (publish flow): send a list of forge commands
-- sequentially with the COMMAND_DELAY gap between acks.
-- @param commands string[]
-- @param onAllDone function(success, allReturnMessages)
--------------------------------------------------------------------------
function ItemForge.SendCommandChain(commands, onAllDone)
    if not sendCmd then
        dprint("aborted: sendCmd nil - EpsilonLib.AddonCommands registration failed, nothing sent")
        if onAllDone then onAllDone(false) end
        return
    end
    sendForgeCommandChain(commands, onAllDone)
end

--------------------------------------------------------------------------
-- Snapshot current bag item ids.
-- @return number[]
--------------------------------------------------------------------------
local function snapshotBags()
    local items = {}
    for bagID = 0, NUM_BAG_SLOTS do
        for slot = 1, GetContainerNumSlots(bagID) do
            local itemID = GetContainerItemID(bagID, slot)
            if itemID then items[#items + 1] = itemID end
        end
    end
    return items
end

--------------------------------------------------------------------------
-- Forge a new item with the given name and icon.
-- @param name string
-- @param iconFileId number  icon fileID
-- @param onComplete function(itemId, itemLink)  called on success
-- @param onError    function(msg)               called on failure/timeout
--------------------------------------------------------------------------
function ItemForge.Forge(name, iconFileId, onComplete, onError)
    
    if not sendCmd then
        
        if onError then onError("EpsilonLib.AddonCommands unavailable") end
        return
    end

    -- Guard: `forge item create` needs a non-empty name; with no name the server
    -- would create an item with a generic "Item ID" name and the follow-up
    -- chain has nothing to correct (set name step was removed).
    if not name or name == "" then
        
        if onError then onError("forge requires a non-empty name") end
        return
    end

    -- Guard: `forge item create` is routed through GUILD chat (required for the
    -- BAG_UPDATE detection path); fail early instead of waiting out the 10s
    -- timeout when the player is not in a guild.
    local inGuild
    if C_GuildInfo and C_GuildInfo.IsMember then
        inGuild = C_GuildInfo.IsMember()
    else
        inGuild = PlayerIsInGuild()
    end
    if not inGuild then
        dprint("aborted: player is not in a guild")
        if onError then onError("forge item create requires guild membership (command is sent via GUILD chat)") end
        return
    end

    local previous = snapshotBags()
    
    local listener  = CreateFrame("Frame")
    local timedOut  = false
    local resolved  = false

    -- Timeout: if no new item appears within 10s, abort.
    C_Timer.After(10, function()
        if not resolved then
            timedOut = true
            listener:UnregisterEvent("BAG_UPDATE")
            
            if onError then onError("forge item create timed out") end
        end
    end)

    listener:RegisterEvent("BAG_UPDATE")
    listener:SetScript("OnEvent", function(_, _, bagArg)
        
        if timedOut or resolved then return end
        -- Debounce: the bag update for the forged item may arrive slightly
        -- after the event. Wait a short tick for the item to be queryable.
        C_Timer.After(0.5, function()
            if resolved or timedOut then return end
            local current = snapshotBags()
            
            for _, itemID in ipairs(current) do
                local isNew = true
                for _, old in ipairs(previous) do
                    if old == itemID then isNew = false break end
                end
                if isNew then
                    resolved = true
                    listener:UnregisterEvent("BAG_UPDATE")
                    local _, itemLink = GetItemInfo(itemID)
                    if not itemLink then
                        itemLink = minItemLink:format(itemID, name or "TempLink")
                    end

                    local link = " " .. itemLink .. " "
                    local commands = {}
                    -- Name already set via `forge item create <name>`; only
                    -- icon + class + inventorytype remain (server accepts
                    -- bare ids for these).
                    if iconFileId then
                        commands[#commands + 1] = "forge item set icon " .. link .. iconFileId
                    end
                    -- class 4 = armor; placeholder until real type is chosen.
                    commands[#commands + 1] = "forge item set class " .. link .. "4"
                    -- inventorytype 2 = necklace (placeholder, will be changed).
                    commands[#commands + 1] = "forge item set inventorytype " .. link .. "2"

                    if #commands == 0 then
                        if onComplete then onComplete(itemID, itemLink) end
                        return
                    end

                    sendForgeCommandChain(commands, function(success, msgs)
                        if success then
                            if onComplete then onComplete(itemID, itemLink) end
                        else
                            if onError then onError("forge item set chain failed") end
                        end
                    end)
                    return
                end
            end
        end)
    end)

    -- Name folds into create (syntax: .forge item create [$name]). Spaces ok.
    local createCmd = ".forge item create " .. name
    SendChatMessage(createCmd, "GUILD")
end
