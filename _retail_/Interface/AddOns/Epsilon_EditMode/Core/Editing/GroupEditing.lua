local _, EditMode = ...
local Groups = {}
EditMode.GroupEditing = Groups
local Records = EditMode.ObjectRecords
local Feedback = EditMode.Feedback
-- A code in plain words (EditMode.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if EditMode.ReasonText then return EditMode.ReasonText(reason, context, rest) end
    return reason
end

function Groups.Read(target, onStatus)
    return EditMode.ObjectEditing.Read({spawn=target.spawn,context=target.context,isGroup=true},onStatus)
end

local clearedGroupTarget
function Groups.Current()
    local session=EditMode.Session
    local target=session and session.targets[EditMode.GetSelectionToken()]
    return target and target ~= clearedGroupTarget and target.isGroup and target or nil
end

local function ClearGroupSelection(target)
    -- Retain session history for pending replies, but clear the group UI before
    -- the native selection-clear request is acknowledged on the next pump.
    clearedGroupTarget = target
    EditMode.DropSelection()
end

local function InvalidateDeletionHistory(context, request)
    if not EditMode.ContextMatches(context) or (request and request.historyInvalidated) then return end
    local history = EditMode.History
    if history and history.Invalidate then
        if request then request.historyInvalidated = true end
        history:Invalidate("History cleared after deleting a group. Group deletion cannot be undone here.")
    end
end

function Groups.ObserveDeletion(message)
    if type(message) ~= "string" then return false end
    local plain=message:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    local spawn=Records.Decimal(plain:match("^You have deleted group .-%(GUID: %d+ DBGUID: (%d+)%)%.$"))
    if spawn then
        local context = EditMode.GetOperationContext()
        local request = Groups.pendingDeletes and Groups.pendingDeletes[context.."|"..spawn]
        InvalidateDeletionHistory(context, request)
    end
    local target=Groups.Current()
    if not spawn or not target or target.spawn ~= spawn or not EditMode.ContextMatches(target.context) then return false end
    -- A newer selection or an in-progress handoff must not be cleared by the
    -- reply to a previous manual delete.
    local selected=OPLastSelectedObjectData
    if Groups.request or (selected and selected[1] and tostring(selected[1]) ~= spawn) then return false end
    ClearGroupSelection(target)
    return true
end

-- After a confirmed deletion nothing still names the group's members: its selection snapshots,
-- their identities and their Nearby rows go.
local function ForgetDeleted(target, records, context, world)
    if target and EditMode.ObjectEditing then EditMode.ObjectEditing.RetireGroup(target) end
    local deleted={}
    for _,record in ipairs(records or {}) do
        if EditMode.IdentityCache then EditMode.IdentityCache.Forget(record.spawn,context,world) end
        if EditMode.SpawnWithGrab then EditMode.SpawnWithGrab.OnDeleted(record.spawn,context) end
        deleted[#deleted+1]={spawn=record.spawn,guid=record.guid}
    end
    -- One pass over the Nearby rows for the whole group.
    if EditMode.NearbyObjects then EditMode.NearbyObjects.OnDeletedMany(deleted,context) end
end

-- Delete owns the key-down group identity.
function Groups.Delete(spawn, owner, world)
    -- A blueprint's group that Grab has not placed is removed as a cancelled carry is.
    local spawnGrab = EditMode.SpawnWithGrab
    if spawnGrab and spawnGrab.DiscardBlueprint and spawnGrab.DiscardBlueprint(spawn) then return true end
    -- So is a pasted saved group that has not been placed (SelectionClipboard.WatchCarry).
    local clip = EditMode.SelectionClipboard
    if clip and clip.DiscardOnDelete and clip.DiscardOnDelete(3, spawn) then return true end
    local session, target = EditMode.Session, Groups.Current()
    if not target or target.spawn ~= spawn or owner ~= EditMode.GetSelectionToken() or
        world ~= session.world or not EditMode.ContextMatches(target.context) then return false end
    if Groups.request or EPSILON_EDIT_MODE_DRAGGING == 1 or
        EPSILON_EDIT_MODE_CARRYACTIVE == 1 or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 or
        session:HasPending(spawn) then
        Feedback.Info("Finish the current edit before deleting the group.")
        return false
    end
    local context = target.context
    local key = context.."|"..spawn
    Groups.pendingDeletes = Groups.pendingDeletes or {}
    if Groups.pendingDeletes[key] then return false end
    local request = {}
    Groups.pendingDeletes[key] = request
    local function owns()
        return EditMode.ContextMatches(context) and session.world == world and
            EditMode.GetSelectionToken() == owner and Groups.Current() == target
    end
    local function onStatus(tx, status)
        if request.finished then return end
        if status == "confirmed" or status == "unknown" then InvalidateDeletionHistory(context, request) end
        if status == "unknown" and tx.finished then
            -- Final: stop tracking without assuming the group was or was not deleted.
            request.finished = true
            Groups.pendingDeletes[key] = nil
            Feedback.Warning("Group deletion could not be confirmed. Check the group in the world.")
        elseif status == "unknown" then
            if not request.warned then
                request.warned = true
                Feedback.Warning("Group deletion is unconfirmed. The same request is still being tracked.")
            end
        elseif status == "applied" and not request.released then
            -- The server has taken the deletion, and the runtime hides the members from this reply
            -- on (ObjectEditing hideDeleting). The group's selection and gizmo go now, at the next
            -- frame, instead of when the server finishes; the result is reported as before.
            request.released = true
            local function release() if not request.finished and owns() then ClearGroupSelection(target) end end
            if C_Timer and C_Timer.After then C_Timer.After(0, release) else release() end
        elseif status == "confirmed" or status == "rejected" or status == "cancelled" then
            request.finished = true
            Groups.pendingDeletes[key] = nil
            if status == "confirmed" then
                ForgetDeleted(target, tx.records, context, world)
                if owns() then ClearGroupSelection(target) end
                Feedback.Info("Deleted group. Group deletion cannot be undone in Edit Mode.")
            else
                Feedback.Error(tx.reason and ("Couldn't delete the group. "..plainReason(tx.reason, { group = true }))
                    or "The server could not confirm the group deletion.")
            end
        end
    end
    local operation, reason = EditMode.ObjectEditing.Edit({group=spawn},{action="Delete",
        validate=function() return owns() and not session:HasPending(spawn) end},onStatus)
    if not operation and not request.finished then onStatus({reason=reason}, "rejected") end
    return operation ~= nil
end

-- Removes a saved group the player never placed: a blueprint that never reached the cursor, or whose
-- Grab carry was cancelled. Its own placement step, if it has one, loses those objects once the
-- deletion is confirmed (History:ObjectsDeleted); unlike Delete it leaves the rest of history as it
-- is and reports nothing itself.
-- onResult(status, tx) once, with "confirmed", "rejected", "cancelled" or a final "unknown". Returns
-- false, and never calls onResult, when nothing was sent ("pending": a deletion of it is under way).
function Groups.Discard(spawn, onResult)
    local session = EditMode.Session
    local context, world = EditMode.GetOperationContext(), session and session.world
    local key = context.."|"..spawn
    Groups.pendingDeletes = Groups.pendingDeletes or {}
    if Groups.pendingDeletes[key] then return false, "pending" end
    local request = {discard=true}
    Groups.pendingDeletes[key] = request
    local target = Groups.Current()
    if target and target.spawn ~= spawn then target = nil end
    local function owns()
        return target ~= nil and EditMode.ContextMatches(context) and session.world == world and Groups.Current() == target
    end
    local function onStatus(tx, status)
        if request.finished then return end
        if status == "applied" and not request.released then
            -- As Delete does: the members are hidden from here on, so the selection goes now.
            request.released = true
            local function release() if not request.finished and owns() then ClearGroupSelection(target) end end
            if C_Timer and C_Timer.After then C_Timer.After(0, release) else release() end
        elseif status == "confirmed" or status == "rejected" or status == "cancelled" or
            (status == "unknown" and tx.finished) then
            request.finished = true
            Groups.pendingDeletes[key] = nil
            if status == "confirmed" then
                ForgetDeleted(target, tx.records, context, world)
                if owns() then ClearGroupSelection(target) end
            end
            onResult(status, tx)
        end
    end
    -- Goes through a deselection (its own selection is let go of first), which would otherwise
    -- cancel it before it is sent.
    local operation, reason = EditMode.ObjectEditing.Edit({group=spawn},{action="Delete",goesThrough=true},onStatus)
    -- An answer already given (a refusal before anything was sent) stands for the result.
    if not operation and not request.finished then
        request.finished = true
        Groups.pendingDeletes[key] = nil
        return false, reason
    end
    return true
end

function Groups.Observe(record)
    local request=Groups.request
    -- Polling OPLastSelectedObjectData restamps cached records. That does not
    -- turn an old inspection result into evidence of a newer user selection.
    if request and not record.cached and record.context == request.context and record.source == "EPSILON_OBJ_SEL" and
        record.receivedAt >= request.startedAt and record.spawn ~= request.initialSpawn and
        record.spawn ~= request.expectedSpawn then request.superseded = true end
    if request and record.context == request.context and record.spawn == request.expectedSpawn and
        record.receivedAt >= request.startedAt then request.expectedRecord = record end
    if request and record.context == request.context and record.spawn == request.leader and
        record.receivedAt >= request.startedAt then request.record=record end
end

local function FinishSelection(request, message, context)
    if Groups.request ~= request then return end
    Groups.request = nil
    if EditMode.SetPendingAdoption then EditMode.SetPendingAdoption(false, request.owner) end
    if message and not request.quiet then Feedback.Error(plainReason(message, context)) end
    if message and request.onFailed then request.onFailed() end
end

-- A Nearby group count describes saved membership, whereas a group read returns
-- loaded members. Only the fresh complete response may promise whole selection.
function Groups.CompleteSnapshot(snapshot, leader)
    local records=type(snapshot)=="table" and snapshot.records
    local first=type(records)=="table" and records[1]
    local count=type(first)=="table" and first.groupCount
    if type(leader)~="string" or leader=="0" or Records.Decimal(leader)~=leader or type(first)~="table"
        or first.spawn~=leader or first.groupLeader~=leader or type(count)~="number" or count~=count
        or count<1 or count~=math.floor(count) then
        return false,"Couldn't check who is in this group. Refresh Nearby."
    end
    if #records~=count then
        return false,string.format("Only %d of %d group members are loaded. Move closer before selecting the whole group.",#records,count)
    end
    local seen,guids={},{}
    for _,r in ipairs(records) do
        if type(r)~="table" or type(r.spawn)~="string" or r.spawn=="0" or Records.Decimal(r.spawn)~=r.spawn then
            return false,"A group member has no exact spawn identity."
        end
        local guid=r.guid;local any=false
        if type(guid)~="table" or #guid~=4 then return false,"A group member has no current client identity." end
        for i=1,4 do
            local v=guid[i]
            if type(v)~="number" or v~=v or v<0 or v>4294967295 or v~=math.floor(v) then
                return false,"A group member has no current client identity."
            end
            any=any or v~=0
        end
        local key=table.concat(guid,":")
        if not any or seen[r.spawn] or guids[key] or r.groupLeader~=leader or r.groupCount~=count then
            return false,"The group changed while reading its members. Refresh Nearby."
        end
        seen[r.spawn],guids[key]=true,true
    end
    return true
end

-- The session's record of the selected object, when it can name that object's group without
-- asking the server: a full service record of this exact incarnation in this context, read
-- within the server's snapshot lease and after the latest group-structure edit, naming a leader.
-- A group read then still has to list this object, so a record that has gone wrong costs only
-- the lookup it would have needed anyway.
local function KnownMember(session, target, spawn, context)
    local record = session and session.observations and session.observations[spawn]
    local service, W = EditMode.ObjectService, EditMode.ObjectServiceWire
    if not record or not target or target.spawn ~= spawn or not target.guid or not service or not W then return end
    local lease = tonumber(service.capabilities and service.capabilities.snapshotSeconds) or 60
    local regrouped = EditMode.ObjectEditing and EditMode.ObjectEditing.GroupsChangedAt
    local readAt, now = record.readAt, GetTime()
    if record.partial or record.cached or record.rounded or record.source ~= "EPSILON_OBJ_INFO" or not record.raw or
        record.spawn ~= spawn or record.context ~= context or (session.context and record.context ~= session.context) or
        not Records.SameGuid(record.guid, target.guid) or
        not (W.Has(record.sections or 0, 16) or W.Has(record.sections or 0, 256)) or
        type(readAt) ~= "number" or now < readAt or now - readAt >= lease or (regrouped and readAt <= regrouped) then return end
    local leader = record.groupLeader
    if type(leader) ~= "string" or leader == "0" or Records.Decimal(leader) ~= leader then return end
    return record, leader
end

-- Whether a group's read lists the known member as it was recorded, under that leader.
local function ListsMember(snapshot, record, leader)
    local records = type(snapshot) == "table" and snapshot.records
    local first = type(records) == "table" and records[1]
    if type(first) ~= "table" or first.spawn ~= leader or (first.groupLeader ~= nil and first.groupLeader ~= leader) then return false end
    for _, r in ipairs(records) do
        if r.spawn == record.spawn then return Records.SameGuid(r.guid, record.guid) end
    end
    return false
end

-- Whether a group can replace the selection now: no drag, carry, placement, unacknowledged
-- commit or deletion under way, and every selected object loaded with no edit still saving.
function Groups.ReplacementReady()
    local multi=EditMode.MultiSelection
    local session=EditMode.Session
    if not session then return false end
    if multi and multi.request or EPSILON_EDIT_MODE_DRAGGING==1 or EPSILON_EDIT_MODE_CARRYACTIVE==1
        or EPSILON_EDIT_MODE_PREVIEWACTIVE==1 or
        (tonumber(EPSILON_EDIT_MODE_SEQ) or 0)~=(tonumber(EPSILON_EDIT_MODE_COMMITACK) or 0) then return false end
    local prefix=EditMode.GetOperationContext().."|"
    for key in pairs(Groups.pendingDeletes or {}) do
        if key:sub(1,#prefix)==prefix then return false end
    end
    for i=1,multi and multi.Count() or 0 do
        local member=session.targets[tonumber(_G["EPSILON_EDIT_MODE_MULTI"..i.."_GEN"])]
        if not member or member.world~=session.world or member.context~=EditMode.GetOperationContext()
            or member.rejected or member.spawn and session:HasPending(member.spawn) then return false end
    end
    return true
end

-- options.quiet: a selection the player didn't ask for just now (Groups.RestoreOnEnter). If it can't be
-- made, it is dropped without a message.
function Groups.Select(asGroup, leader, nearestSelection, options)
    local quiet=options and options.quiet
    if options and options.requireComplete then
        local service=EditMode.ObjectService
        if not asGroup or not service or not service.Feature or not service:Feature(8) then
            Feedback.Info("Selecting whole groups isn't available on this realm yet.");return
        end
    end
    local multi=EditMode.MultiSelection
    -- Explicit Nearby replacement reads first and leaves the old roster intact.
    -- The normal single-object actions retain their existing multi-selection gate.
    if multi and (not (options and (options.requireComplete or options.replaceSelection)) or multi.request) then
        if quiet then
            if multi.request or multi.Count()>1 then return end
        elseif multi.BlockSingleObjectAction() then return end
    end
    if Groups.request then return end
    if not EditMode.RuntimeRunning() then
        local text=EditMode.RuntimeMissingText()
        if text and not quiet then Feedback.Error(text) end
        return
    end
    local session=EditMode.Session
    if not session then return end
    local revision=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0
    local replacementReady=Groups.ReplacementReady
    if options and (options.requireComplete or options.replaceSelection) and not replacementReady() then
        Feedback.Info("Finish the current selection's edits or deletion before selecting the group.");return
    end
    local token=EditMode.GetSelectionToken()
    local target=session and session.targets[token]
    local spawn=Records.Decimal(tostring(leader or (target and target.spawn) or ""))
    if spawn == "0" then spawn=nil end
    local nearest=nearestSelection == true or (nearestSelection == nil and asGroup and not leader and not spawn)
    if nearest then spawn=nil end
    if not spawn and not nearest then
        if not quiet then Feedback.Info("Select a group member first.") end
        return
    end
    if EPSILON_EDIT_MODE_DRAGGING == 1 or EPSILON_EDIT_MODE_CARRYACTIVE == 1 or
        EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 or (target and session:HasPending(target.spawn)) then
        if not quiet then Feedback.Info("Finish the current edit before changing group selection.") end
        return
    end
    -- options.carry hands the adopted group straight to Grab (a blueprint Spawn with Grab picks up).
    local request={context=EditMode.GetOperationContext(),owner=token,startedAt=GetTime(),asGroup=asGroup,
        initialSpawn=spawn,expectedSpawn=spawn,carry=asGroup and options and options.carry and true or nil,
        quiet=quiet,onFailed=options and options.onFailed}
    Groups.request=request
    -- Reading the leader changes OPLastSelectedObjectData before the group ACK.
    -- Hold the current native intent until the explicit group adoption completes;
    -- otherwise Lite automatically adopts that intermediate individual object.
    if EditMode.SetPendingAdoption then EditMode.SetPendingAdoption(true, token) end
    EPSILON_EDIT_MODE_RESOLVING = 1
    local function owns()
        if options and options.valid and not (options.replaceSelection and request.adoption) and not options.valid() then return false end
        if options and (options.requireComplete or options.replaceSelection) and not request.adoption and
            ((tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0)~=revision or not replacementReady()) then return false end
        if Groups.request ~= request or request.superseded or not EditMode.ContextMatches(request.context) then return false end
        local current = EditMode.GetSelectionToken()
        if current == request.owner then return true end
        local nextTarget, record = session.targets[current], request.expectedRecord
        -- FOREGROUNDGEN can arrive before its queued selection/identity record.
        -- This is not evidence of another user selection. Wait for that proof,
        -- and never send ADOPT with the old owner during the publication gap.
        if current > 0 and (not nextTarget or not nextTarget.spawn) and
            GetTime() - (request.adoptedAt or request.startedAt) < 10 then return nil end
        if nextTarget and record and record.guid and nextTarget.spawn == request.expectedSpawn and
            nextTarget.context == request.context and Records.SameGuid(nextTarget.guid, record.guid) then
            if EditMode.LiteActions then EditMode.LiteActions.RebindSelection(session.targets[request.owner], nextTarget) end
            if EditMode.SetPendingAdoption then
                EditMode.SetPendingAdoption(false, request.owner)
                EditMode.SetPendingAdoption(true, current)
            end
            request.owner = current
            return true
        end
        return false
    end
    request.owns = owns
    local function emptyGroup(record)
        EditMode.ObjectEditing.ClearGroupMembership(record.spawn,request.context)
        EditMode.ObjectEditing.Publish(record)
        FinishSelection(request)
        if not request.quiet then Feedback.Info("This object isn't in a group.") end
    end
    local function complete(tx,status)
        if owns() == false then
            FinishSelection(request)
            return
        end
        if status == "confirmed" then
            request.confirmed=true
            request.record=tx.observation or request.record
        elseif status == "rejected" or status == "cancelled" then
            FinishSelection(request, tx.reason or (asGroup and "No group found near you." or
                "No object found near you."), { group = asGroup, nearest = nearest or nil })
        elseif status == "unknown" and tx.finished then
            FinishSelection(request, "The server did not confirm the selection. Select the object again.")
        end
    end
    -- Selection stays local; the server's command selection is never changed.
    local function selectSnapshot(snapshot)
        request.snapshot,request.transaction=snapshot,nil
        request.record=snapshot.records[1]; request.expectedRecord=request.record
        -- options.landing: a reselect takes only a record it accepts (Groups.ReselectLeft).
        if options and options.landing and not options.landing(request.record) then
            FinishSelection(request, "The group is out of view range.")
            return
        end
        complete({observation=request.record},"confirmed")
    end
    local querySelection
    -- known: the selected object's record that named this leader without a lookup. The group read
    -- must list that object as recorded; otherwise the lookup runs as it would have.
    local function readGroup(leader,known)
        request.leader,request.expectedSpawn=leader,leader
        -- Read behind the selection set (ObjectEditing.QueryGroup), so moving the group can start
        -- from this read instead of reading it again.
        local editing=EditMode.ObjectEditing
        local groupQuery=(editing.QueryGroup or editing.Query)({group=leader,sections=options and options.requireComplete and 447 or nil},function(group,state,why)
            if owns()==false then FinishSelection(request); return end
            -- A group that does not list the member as recorded, or a read that failed, may mean
            -- the record was out of date: look the member up, as without the record.
            if known and state~="cancelled" and not (state=="confirmed" and ListsMember(group,known,leader)) then
                request.leader,request.expectedSpawn,request.transaction=nil,spawn,nil
                querySelection({targets={{spawn=spawn}}})
                return
            end
            if state~="confirmed" then FinishSelection(request,why,{ group = true }); return end
            if options and options.requireComplete then
                local complete,message=Groups.CompleteSnapshot(group,leader)
                if not complete then FinishSelection(request,message);return end
            end
            selectSnapshot(group)
        end)
        groupQuery.objectService=true
        -- Interrupt the group read, including its conversion, after the object read finishes.
        request.transaction=groupQuery
    end
    local function resolved(snapshot,status,reason)
        if owns()==false then FinishSelection(request); return end
        if status~="confirmed" then FinishSelection(request,reason); return end
        local record=snapshot.records[1]
        if asGroup and record and record.groupLeader=="0" then emptyGroup(record);return end
        local leader=record and (asGroup and record.groupLeader or record.spawn)
        if not leader or leader=="0" then FinishSelection(request,"This object isn't in a group."); return end
        if options and options.requireComplete and leader~=spawn then
            FinishSelection(request,"The group's leader changed. Refresh Nearby.");return
        end
        request.leader,request.expectedSpawn=leader,leader
        if not asGroup then selectSnapshot(snapshot); return end
        readGroup(leader)
    end
    querySelection=function(options)
        local query=EditMode.ObjectEditing.Query(options,resolved)
        query.objectService=true
        if not request.transaction then request.transaction=query end
    end
    -- A group selected from a member the session has just read needs no lookup of that member
    -- first: its record names the leader (Nearby asks for the leader itself).
    local known,knownLeader
    if asGroup and not nearest then known,knownLeader=KnownMember(session,target,spawn,request.context) end
    if known and not (options and options.requireComplete and knownLeader~=spawn) then readGroup(knownLeader,known)
    else querySelection(nearest and {nearest=true} or {targets={{spawn=spawn}}}) end
    return request
end

-- Entering Edit Mode picks up the group last selected by command (a blueprint spawn selects its group).
-- EpsilonLib keeps naming that group after it is deleted in Edit Mode, so this is quiet: a group that is
-- gone, out of reach or no longer a group is skipped without a message.
function Groups.RestoreOnEnter()
    local api=EpsilonLib and EpsilonLib.GameObject
    local selected=api and api.GetSelected and api:GetSelected()
    if selected and selected.isGroup and selected.leaderGUID then
        return Groups.Select(true,selected.leaderGUID,nil,{quiet=true})
    end
end

-- The DLL's GROUPLEFTSEQ: the selected saved group's objects left the client with no edit of ours
-- out. A .gob group turn, move or scale respawns every member under a new GUID and sends no record
-- to follow, so the group is selected again by its leader, without a message. Only a new incarnation
-- of the leader is taken: the server still naming the old GUID means the group left view range, and
-- the selection is dropped instead, as is one whose read fails or does not finish. The DLL asks once
-- per selection, and only for a group the client held, so this never repeats for one departure.
function Groups.ReselectLeft(generation)
    local session = EditMode.Session
    local token = EditMode.GetSelectionToken()
    local target = session and session.targets[token]
    if generation ~= token or not target or not target.isGroup or not target.spawn then return false end
    -- A selection already under way decides; the DLL drops this one after its wait if it stays.
    if Groups.request then return false end
    local oldGuid = target.guid
    local function drop() if EditMode.GetSelectionToken() == token then EditMode.DropSelection() end end
    local request = Groups.Select(true, target.spawn, false, {quiet = true, onFailed = drop,
        landing = function(record) return record and record.guid and not Records.SameGuid(record.guid, oldGuid) end})
    if not request then drop(); return false end
    return true
end

function Groups.Interrupt(reason)
    local request=Groups.request
    if not request then return end
    FinishSelection(request)
    if request.query then request.query.cancelled=true end
    if request.transaction then
        if EditMode.InteractionLifecycle then EditMode.InteractionLifecycle.CancelOperation(request.transaction,reason)
        elseif request.transaction.objectService then request.transaction.cancelled=true
        else EditMode.Transactions:Cancel(request.transaction,reason) end
    end
end

function Groups.Tick()
    local request=Groups.request
    if not request then return end
    local owned = request.owns()
    if owned == false then
        Groups.Interrupt("Selection changed.")
        return
    end
    if not owned then return end
    if request.adoption then
        local session = EditMode.Session
        local event, target = request.adoption, session.targets[request.owner]
        local acknowledged = event.sequence and
            tonumber((session.globals or _G).EPSILON_EDIT_MODE_ADOPTACK) == event.sequence
        if acknowledged and target and target.generation ~= event.payload.OWNERGEN and
            target.spawn == request.leader and Records.SameGuid(target.guid, request.record.guid) and
            (target.isGroup == true) == (request.asGroup == true) then
            if request.snapshot then target.serviceSnapshot=request.snapshot end
            FinishSelection(request)
        elseif GetTime() - request.adoptedAt > 10 then
            FinishSelection(request, "The group selection didn't finish. Select the group again.")
        end
        return
    end
    local record=request.record
    if request.confirmed and record and record.spawn == request.leader and record.guid and
        record.context == request.context then
        -- The explicit selection reply owns adoption. A later nearby record cannot steal it.
        local asGroup=request.asGroup
        if asGroup and record.groupLeader ~= request.leader then
            FinishSelection(request, "The group changed while selecting its leader.")
            return
        end
        -- A carried adoption keeps Grab: native turns it on for the carry and off after the drop.
        if not request.carry then EPSILON_EDIT_MODE_GRABMODE=0 end
        EPSILON_EDIT_MODE_TINTMODE=0
        EPSILON_EDIT_MODE_DELETEMODE=0
        EPSILON_EDIT_MODE_TINTPREVIEW=0
        if EditMode.HideTintPanel then EditMode.HideTintPanel() end
        if EditMode.RefreshToolVisuals then EditMode.RefreshToolVisuals() end
        request.adoptedAt = GetTime()
        request.adoption = EditMode.Session:SendEvent("ADOPT",{OWNERGEN=request.owner,WORLD=EditMode.Session.world,
            spawn=request.leader,guid=record.guid,GROUP=asGroup and 1 or 0,CARRY=request.carry and 1 or 0})
    elseif request.confirmed and GetTime()-request.startedAt > 10 then
        FinishSelection(request, "The group selection didn't finish. Select the group again.")
    elseif not request.confirmed and GetTime()-request.startedAt > 60 then
        -- Backstop only: the selection's reads and commands normally retire well before this.
        Groups.Interrupt("Group selection timed out.")
        if not request.quiet then Feedback.Error("The group selection did not complete. Select the group again.") end
    end
end

function Groups.BlockSingleObjectAction()
    if EditMode.MultiSelection and EditMode.MultiSelection.BlockSingleObjectAction() then return true end
    if not Groups.Current() and not Groups.request then return false end
    Feedback.Info("Use Move, Rotate, or Scale for groups. Choose Edit object for individual tools.")
    return true
end

if not CreateFrame then return end

-- Keep selection available below the Lite controls, including its empty state.
local liteSelectionButtons = {}
local function LiteSelectionState()
    local data = OPLastSelectedObjectData
    local hasSelection = (EditMode.LiteActions and EditMode.LiteActions.Target() ~= nil) or (data and data[1] ~= nil) or false
    local session = EditMode.Session
    local target = session and session.targets[EditMode.GetSelectionToken()]
    local busy = Groups.request or EPSILON_EDIT_MODE_DRAGGING == 1 or
        EPSILON_EDIT_MODE_CARRYACTIVE == 1 or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 or
        (target and session:HasPending(target.spawn))
    return hasSelection, busy
end

local function RefreshLiteSelectionButtons()
    local hasSelection, busy = LiteSelectionState()
    for action, button in pairs(liteSelectionButtons) do
        local enabled = (action ~= "deselect" or hasSelection) and
            (action ~= "group" or EditMode.RuntimeRunning())
        local highlighted = action == "group" and Groups.Current() ~= nil
        if button.available ~= enabled or button.highlighted ~= highlighted then
            button.available, button.highlighted = enabled, highlighted
            button:SetEnabled(enabled)
            EditMode.LiteButtonSkin.SetSelected(button, highlighted)
        end
    end
end

function Groups.RunLiteSelection(action, ready, selectedGroup)
    if not ready and EditMode.LiteActions then
        return EditMode.LiteActions.Run(function() Groups.RunLiteSelection(action, true, selectedGroup) end, action == "deselect")
    end
    local hasSelection, busy = LiteSelectionState()
    if busy or (action == "deselect" and not hasSelection) then return false end
    if action == "group" then
        if not EditMode.RuntimeRunning() then
            local text=EditMode.RuntimeMissingText()
            if text then Feedback.Error(text) end
            return false
        end
        Groups.Select(true,nil,not selectedGroup)
    elseif action == "select" then
        -- The nearest object may be the same leader, so its unchanged GUID
        -- cannot tell native to leave group mode. Explicitly adopt GROUP=0.
        Groups.Select(false,nil,true)
    elseif action == "deselect" then
        -- The server's command selection is never used, so clearing is local.
        EditMode.DropSelection()
    else
        return false
    end
    RefreshLiteSelectionButtons()
    return true
end

local function MakeLiteSelectionButton(action, label, x, width, tooltip)
    local button = CreateFrame("Button", nil, EpsilonEditModeBar)
    button:SetSize(width, 24); button:SetPoint("TOPLEFT", x, -115)
    EditMode.LiteButtonSkin.Apply(button, "watch", 11)
    button:SetText(label)
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(tooltip, 1, 1, 1)
        if action == "select" then GameTooltip:AddLine("Shift-click to browse nearby objects.", 0.82, 0.82, 0.82, true) end
        if action == "group" then
            GameTooltip:AddLine("Shift-click to select the current GameObject's group.", 0.82, 0.82, 0.82, true)
            GameTooltip:AddLine("Loaded group members preview before saving.", 0.82, 0.82, 0.82, true)
        end
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    button:SetScript("OnClick", function()
        if action == "select" and IsShiftKeyDown() and EditMode.NearbyObjects then
            EditMode.NearbyObjects.Toggle()
            return
        end
        Groups.RunLiteSelection(action,nil,action == "group" and IsShiftKeyDown())
    end)
    liteSelectionButtons[action] = button
end
MakeLiteSelectionButton("select", "Select", 16, 80, "Select the nearest GameObject")
MakeLiteSelectionButton("group", "Select Group", 102, 96, "Select the nearest group")
MakeLiteSelectionButton("deselect", "Unselect", 204, 80, "Clear the current selection")
RefreshLiteSelectionButtons()

local button, active, label
-- Match Selection's compact shelf button. SelectionFilter anchors the pair after it loads.
button=CreateFrame("Button","EpsilonEditModeGroupButton",EpsilonEditModeEditBar,"BackdropTemplate")
button:SetSize(64,38)
button:SetPoint("LEFT",EpsilonEditModeEditBar,"BOTTOMLEFT",8,48)
button:SetBackdrop({
    bgFile="Interface\\Buttons\\WHITE8X8",
    edgeFile="Interface\\Tooltips\\UI-Tooltip-Border",
    tile=true,tileSize=16,edgeSize=12,
    insets={left=3,right=3,top=3,bottom=3},
})
button:SetBackdropColor(0.055,0.05,0.04,0.96)
button:SetBackdropBorderColor(0.55,0.43,0.23,1)
button:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight","ADD")
active=button:CreateTexture(nil,"BACKGROUND")
active:SetColorTexture(0.45,0.28,0.06,0.62)
active:SetPoint("TOPLEFT",4,-4); active:SetPoint("BOTTOMRIGHT",-4,4); active:Hide()
label=button:CreateFontString(nil,"OVERLAY","GameFontNormalSmall")
label:SetPoint("CENTER"); label:SetText("Edit group"); label:SetScale(0.8)
button:SetScript("OnClick",function() Groups.Select(not Groups.Current()) end)
button:SetScript("OnEnter",function(self)
    GameTooltip:SetOwner(self,"ANCHOR_TOP")
    GameTooltip:SetText(Groups.Current() and "Edit the leader individually" or "Edit the selected object's group, or the nearest object's group if nothing is selected")
    GameTooltip:AddLine("Move, rotate around world Z, and scale using the group leader. Release to save changes.",1,1,1,true)
    GameTooltip:Show()
end)
button:SetScript("OnLeave",function() GameTooltip:Hide() end)
local frame=(EditMode.DriverFrame or CreateFrame)("Frame")
local shown={}
frame:SetScript("OnUpdate",function()
    Groups.Tick()
    local group=Groups.Current()
    if button then
    -- Write only changed state; this driver runs every frame.
    local text=Groups.request and "Selecting..." or group and "Edit object" or "Edit group"
    if shown.text~=text then shown.text=text; label:SetText(text) end
    local enabled=not Groups.request and EditMode.RuntimeRunning() and
        (not EditMode.MultiSelection or EditMode.MultiSelection.Count() < 2)
    if shown.enabled~=enabled then
        shown.enabled=enabled
        button:SetEnabled(enabled)
        label:SetAlpha(enabled and 1 or 0.5)
    end
    local highlighted=group~=nil
    if shown.active~=highlighted then
        shown.active=highlighted
        if highlighted then active:Show() else active:Hide() end
    end
    end
    if EditMode.LiteMode.IsToolsActive() then RefreshLiteSelectionButtons() end
end)
EditMode.slash.group=function(rest) Groups.Select(rest ~= "off") end

-- A group selected with a typed command (EpsilonLib's group notification) becomes the editor's
-- group selection, read through the object service.
if EpsilonLib and EpsilonLib.EventManager then
    EpsilonLib.EventManager:Register("EPSILON_OBJ_UPDATE",function(_,_,source,object)
        local leader=object and Records.Decimal(tostring(object.leaderGUID or ""))
        if source == "GROUP" and object and object.isGroup and
            (EPSILON_EDIT_MODE_EDITMODE == 1 or EditMode.LiteMode.IsToolsActive()) and
            leader and not Groups.request and
            (not Groups.Current() or Groups.Current().spawn ~= leader) then
            Groups.Select(true,leader)
        end
    end)
    if EpsilonLib.EventManager.RegisterSimpleCommandWatcher then
        EpsilonLib.EventManager:RegisterSimpleCommandWatcher("^You have deleted group ", function(_,_,message)
            Groups.ObserveDeletion(message)
        end)
    end
end
if EditMode.RegisterEditModeCallback then
    EditMode.RegisterEditModeCallback(Groups.RestoreOnEnter)
end
