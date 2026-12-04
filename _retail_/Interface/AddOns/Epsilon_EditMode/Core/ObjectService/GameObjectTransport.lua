local _, E = ...
local Transport = {blockedCommands=0, commandExceptions=0}
E.GameObjectTransport = Transport

-- Edit Mode always edits gameobjects through the server's object service;
-- bootstrapDB drops the saved value of the former Commands choice. The Catalogue asks Opcodes to
-- tell the editor's object service from its own command spawning without the editor.
function Transport.Opcodes() return true end
function Transport.Warn(reason)
    local now=GetTime()
    if Transport.lastWarning==reason and now<(Transport.warningUntil or 0) then return end
    Transport.lastWarning,Transport.warningUntil=reason,now+3
    if E.Feedback then E.Feedback.Warning(reason) end
end
-- Niche utilities keep their established command handlers. Require an explicit
-- spawn ID so they never read or change the server's command selection.
function Transport.CommandException(command)
    if type(command)~="string" or command:find("[%z\001-\031\127]") then return false end
    local family,args=command:lower():match("^%s*[.!]?(%a+)%s+(.+)$")
    if not family or (family~="gameobject" and not (#family>=3 and ("gobject"):sub(1,#family)==family)) then return false end
    local spawn=args:match("^go%s+(%d+)%s*$") or args:match("^group%s+go%s+(%d+)%s*$")
    spawn=spawn and E.ObjectRecords and E.ObjectRecords.Decimal(spawn)
    return spawn~=nil and spawn~="0"
end
-- Checks a command the editor is about to send. Commands typed in chat that the editor does not
-- take over still reach the server unchanged.
function Transport.CheckCommand(command, initiatedCommand)
    local family=type(command)=="string" and command:lower():match("^%s*[.!]?(%a+)")
    if family and (family=="gameobject" or (#family>=3 and ("gobject"):sub(1,#family)==family)) then
        if Transport.CommandException(command) then
            Transport.commandExceptions=Transport.commandExceptions+1
            return true
        end
        -- Forward an explicit external spawn/copy once. This is not permission for
        -- editor-generated commands, dependent tails, cleanup, or opcode fallback.
        local spawn=E.SpawnWithGrab
        if command==initiatedCommand and not command:find("[%z\001-\031\127]")
            and spawn and (spawn.Command(command) or spawn.BlueprintCommand and spawn.BlueprintCommand(command)) then return true end
        -- Select (SelectPick.lua) sends the one `gobject select <spawn>` it was asked for: the
        -- object service never changes the server's command selection.
        local pick=E.SelectPick
        if command==initiatedCommand and pick and pick.Sends(command) then return true end
        -- Save as a blueprint (InspectorActions.lua) sends the leader select, group select and
        -- blueprint save it queued itself, and nothing else.
        local actions=E.InspectorActions
        if actions and actions.BlueprintSends and actions.BlueprintSends(command) then return true end
        local reason="Edit Mode didn't send that command."
        Transport.blockedCommands=Transport.blockedCommands+1
        Transport.lastBlockedCommand=command
        Transport.Warn(reason)
        return false,reason
    end
    return true
end
function Transport.StatusText()
    local service=E.ObjectService
    local state=type(EpsilonEditMode_ObjectService)~="function" and "UNAVAILABLE"
        or service and service.ready and "READY"
        or service and not service.unavailable and "WAITING FOR HELLO" or "OBJECT SERVICE UNAVAILABLE"
    return "SERVER: "..state
end
