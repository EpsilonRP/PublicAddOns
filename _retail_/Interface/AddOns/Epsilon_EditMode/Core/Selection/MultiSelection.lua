local _, EditMode = ...
local Multi = {}
EditMode.MultiSelection = Multi
local Feedback, Records = EditMode.Feedback, EditMode.ObjectRecords
EPSILON_EDIT_MODE_MULTIBUSY = 0
-- The runtime keeps these counters across a /reload, and a fresh Lua state does not have them
-- yet: the first value seen is history, so a notice from before the reload is not shown again.
Multi.limitSequence = tonumber(EPSILON_EDIT_MODE_MULTILIMITSEQ)
Multi.nonUniformSequence = tonumber(EPSILON_EDIT_MODE_MULTINONUNIFORMSEQ)
Multi.boxResultSequence = tonumber(EPSILON_EDIT_MODE_BOXRESULTSEQ)
-- True when the counter in Multi[field] moved since a value was first seen.
local function advanced(field, value)
    value = tonumber(value)
    if value == nil or value == Multi[field] then return false end
    local seen = Multi[field] ~= nil
    Multi[field] = value
    return seen
end

function Multi.Capacity()
    local value=tonumber(EPSILON_EDIT_MODE_MULTICAPACITY)
    return value and value==math.floor(value) and value>=32 and value<=4294967295 and value or 32
end
function Multi.Limit()
    local value=tonumber(EPSILON_EDIT_MODE_MULTILIMIT)
    local capacity=Multi.Capacity()
    -- Zero is no limit: the runtime's whole capacity, never the 32-object minimum.
    if value==0 then return capacity end
    return value and value==math.floor(value) and value>=32 and value<=capacity and value or 32
end

function Multi.Count()
    local count = tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0
    return count >= 0 and count <= Multi.Capacity() and count == math.floor(count) and count or 0
end

-- Selected objects the runtime set aside while they are out of range: still selected, and back in
-- the selection on their own once they are loaded again.
function Multi.Aside()
    local aside = tonumber(EPSILON_EDIT_MODE_MULTIASIDE) or 0
    return aside >= 0 and aside <= Multi.Capacity() and aside == math.floor(aside) and aside or 0
end

-- The readout above the toolbar. Objects out of range go on a second line, so each line stays
-- within the three mode buttons it sits over.
function Multi.CountText(count, aside)
    if aside > 0 and count > 0 then
        return ("%d %s selected\n%d out of range"):format(count, count == 1 and "object" or "objects", aside)
    end
    return count > 1 and ("%d objects selected"):format(count) or ""
end

function Multi.BlockSingleObjectAction()
    -- A deletion the server has taken whole runs on without the selection (Multi.Tick).
    if Multi.request and not Multi.request.released then
        Feedback.Info("Wait for the selected objects to finish deleting.")
        return true
    end
    if Multi.Count() < 2 then return false end
    Feedback.Info("Use Move, Rotate, Scale, or Delete for this selection. Click one object to use individual tools.")
    return true
end

-- Summary counts prove the complete saved membership in one exact read. Older
-- peers omit that projection; enumerate those groups through the base protocol.
local changedSelection = "The selected objects changed. Select them again before deleting."
local partialGroup = "Select every member of the saved group before deleting its leader. No objects were deleted."
local function validCount(count)
    return type(count)=="number" and count==count and count>=1 and count==math.floor(count) and count<math.huge
end
-- LeaderSuccession: the server hands a deleted leader's group to the nearest member the deletion
-- keeps, or removes the group when it keeps fewer than two, so no group membership needs proof.
local function leaderSuccession()
    local service=EditMode.ObjectService
    return service and service.ServerFeature and service:ServerFeature(EditMode.ObjectServiceWire.Feature.LeaderSuccession) or false
end
local function sameSelection(snapshot, members)
    local records=snapshot and snapshot.records
    if not records or #records~=#members then return changedSelection end
    for i,record in ipairs(records) do
        local member=members[i]
        if not Records.SameGuid(record.guid,member.guid) or (member.spawn and record.spawn~=member.spawn) then
            return changedSelection
        end
    end
end
local function deletionGroups(snapshot, members)
    local records=snapshot and snapshot.records
    if not records or #records~=#members then return nil,changedSelection end
    local counts,groups,needsRoster={},{},false
    for i,record in ipairs(records) do
        local member=members[i]
        if not Records.SameGuid(record.guid,member.guid) or (member.spawn and record.spawn~=member.spawn) then
            return nil,changedSelection
        end
        local leader=Records.Decimal(record.groupLeader)
        if leader and leader~="0" then counts[leader]=(counts[leader] or 0)+1 end
    end
    for _,record in ipairs(records) do
        if record.groupLeader==record.spawn then
            local count=record.groupCount
            if count==nil then needsRoster=true
            elseif not validCount(count) then
                return nil,"Couldn't check the groups in your selection. Nothing was deleted."
            elseif counts[record.spawn]~=count then return nil,partialGroup end
            groups[record.spawn]=counts[record.spawn]
        end
    end
    if next(groups) then
        for _,record in ipairs(records) do
            local leader=Records.Decimal(record.groupLeader)
            if not leader then return nil,"Couldn't check the groups in your selection. Nothing was deleted." end
            if groups[leader] then
                if record.groupCount==nil then needsRoster=true
                elseif record.groupCount~=groups[leader] then
                    return nil,"Couldn't check the groups in your selection. Nothing was deleted."
                end
            end
        end
    end
    return groups,nil,needsRoster
end

-- A group read can have a different order, but it cannot expand the frozen
-- selection. Group snapshots also retain the server's loaded-membership check.
local function deletionRoster(snapshot, plan)
    if not snapshot or snapshot.group~=plan.leader or not snapshot.records then return nil,changedSelection end
    if #snapshot.records~=#plan.members then return nil,partialGroup end
    local selected,seen={},{}
    for _,member in ipairs(plan.members) do selected[member.spawn]=member end
    for _,record in ipairs(snapshot.records) do
        local member=selected[record.spawn]
        if not member or seen[record.spawn] or not Records.SameGuid(record.guid,member.guid) or
            record.groupLeader~=plan.leader then return nil,changedSelection end
        if record.groupCount~=nil and (not validCount(record.groupCount) or record.groupCount~=#plan.members) then
            return nil,partialGroup
        end
        -- Exact multi-delete checks each object's edit rights. Preserve that
        -- requirement even though the group mutation also checks group rights.
        if not EditMode.ObjectServiceWire.Has(record.actions or 0,2^EditMode.ObjectServiceWire.Action.Delete) then
            return nil,"You can't delete some of these objects, so nothing was deleted."
        end
        seen[record.spawn]=true
    end
    return true
end

-- Whether Multi.Delete would take the selection now, without saying why not: Clean Up's box and lasso
-- (CleanupArea.lua) wait for their objects to arrive before they delete them.
function Multi.DeleteReady(owner, world, revision)
    local session, count = EditMode.Session, Multi.Count()
    if Multi.request or count < 2 or not session or world ~= session.world or
        owner ~= EditMode.GetSelectionToken() or
        revision ~= tonumber(EPSILON_EDIT_MODE_MULTIREVISION) then return false end
    if EPSILON_EDIT_MODE_DRAGGING == 1 or EPSILON_EDIT_MODE_CARRYACTIVE == 1 or
        EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 then return false end
    if (tonumber(EPSILON_EDIT_MODE_SEQ) or 0) ~= (tonumber(EPSILON_EDIT_MODE_COMMITACK) or 0) then return false end
    if session.CaptureMultiSelection then session:CaptureMultiSelection() end
    local context, seen, knownSpawns = EditMode.GetOperationContext(), {}, {}
    for index = 1, count do
        local generation = tonumber(_G["EPSILON_EDIT_MODE_MULTI"..index.."_GEN"])
        local target = generation and session.targets[generation]
        if not target or not target.guid or target.rejected or target.interrupted or target.world ~= world or
            target.context ~= context or target.isGroup or seen[generation] or
            (target.spawn and (knownSpawns[target.spawn] or session:HasPending(target.spawn))) then return false end
        seen[generation] = true
        if target.spawn then knownSpawns[target.spawn] = true end
    end
    return true
end

-- Capture the physical Delete request before any asynchronous command can change
-- selection. Freeze identities now; fetch missing Undo records only for this
-- explicit action, and finish all reads before sending the first deletion.
function Multi.Delete(owner, world, revision)
    local session, count = EditMode.Session, Multi.Count()
    -- The server works through one deletion at a time.
    if Multi.request and Multi.request.released then
        Feedback.Info("The last deletion is still being finished. Delete these when it is done.")
        return false
    end
    if Multi.request or count < 2 or not session or world ~= session.world or
        owner ~= EditMode.GetSelectionToken() or
        revision ~= tonumber(EPSILON_EDIT_MODE_MULTIREVISION) then return false end
    if EPSILON_EDIT_MODE_DRAGGING == 1 or EPSILON_EDIT_MODE_CARRYACTIVE == 1 or
        EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 then return false end
    if session.CaptureMultiSelection then session:CaptureMultiSelection() end
    local context, members, seen, knownSpawns = EditMode.GetOperationContext(), {}, {}, {}
    for index = 1, count do
        local generation = tonumber(_G["EPSILON_EDIT_MODE_MULTI"..index.."_GEN"])
        local target = generation and session.targets[generation]
        local record = target and target.spawn and session.observations[target.spawn]
        if not target or not target.guid or target.rejected or target.interrupted or target.world ~= world or
            target.context ~= context or target.isGroup or seen[generation] or
            (target.spawn and (knownSpawns[target.spawn] or session:HasPending(target.spawn))) or
            (tonumber(EPSILON_EDIT_MODE_SEQ) or 0) ~= (tonumber(EPSILON_EDIT_MODE_COMMITACK) or 0) then
            Feedback.Info("Wait for all selected objects and their pending edits before deleting.")
            return false
        end
        seen[generation] = true
        if target.spawn then knownSpawns[target.spawn] = true end
        if not record or record.context ~= context or record.spawn ~= target.spawn or
            not Records.SameGuid(record.guid, target.guid) then record = nil end
        members[#members + 1] = {spawn=target.spawn, record=record, target=target, generation=generation,
            guid={target.guid[1],target.guid[2],target.guid[3],target.guid[4]}}
    end
    -- historyBatch collects every confirmed member into one Undo entry.
    Multi.request = {owner=owner, world=world, revision=revision, context=context,
        members=members, prepare=1, next=1, deleted=0, identityDeadline=GetTime()+60, historyBatch={}}
    for _, member in ipairs(members) do
        if not member.spawn then member.target.identityRequest = Multi.request end
    end
    EPSILON_EDIT_MODE_MULTIBUSY = 1
    local request=Multi.request; request.inFlight=true; request.objectService=true
    request.deletedGroups={};request.handedGroups={};request.unknownGroups={}
    for _,member in ipairs(members) do
        -- Delete owns the identity read now. Retire background lookups so a
        -- delayed selection reply cannot republish an object after deletion.
        if member.target.identification and member.target.identification.objectService then
            EditMode.ObjectEditing.Cancel(member.target.identification)
            member.target.identification=nil
        end
        member.target.identityRequest=request
    end
    local function current()
        return Multi.request==request and not request.completed
    end
    local function fail(reason)
        if not current() then return end
        request.completed=true;request.failed=true;request.inFlight=false
        if reason and request.deleted>0 then reason=reason:gsub(" No objects were deleted%.$",""):gsub(" Nothing was deleted%.$","") end
        local plain=EditMode.KnownReasonText and EditMode.KnownReasonText(reason,nil,request.deleted>0)
        if plain then reason="Couldn't delete the selection. "..plain end
        Feedback.Warning(reason or "The selected objects could not be deleted.")
    end
    local function valid()
        if not current() or request.interrupted or not EditMode.ContextMatches(context) or session.world~=world or
            owner~=EditMode.GetSelectionToken() or revision~=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or
            (tonumber(EPSILON_EDIT_MODE_SEQ) or 0)~=(tonumber(EPSILON_EDIT_MODE_COMMITACK) or 0) then return false end
        for _,member in ipairs(members) do
            local target=member.target
            if session.targets[member.generation]~=target or target.rejected or target.interrupted or
                not Records.SameGuid(target.guid,member.guid) or
                (target.spawn and session:HasPending(target.spawn)) then return false end
        end
        return true
    end
    local read
    read=function(options,callback,retries,deadline)
        if not valid() then fail("Deletion cancelled before it was sent.");return end
        deadline=deadline or GetTime()+60
        local step={};request.readStep=step;request.operation=nil;request.inFlight=true
        local query=EditMode.ObjectEditing.Query(options,function(snapshot,status,reason)
            if not current() or request.readStep~=step then return end
            request.readStep=nil
            if not valid() then fail("Deletion cancelled before it was sent.");return end
            if status=="rejected" and (reason=="Busy" or reason=="queue-full") then
                retries=(retries or 0)+1
                local retryAt=GetTime()+math.min(30,2^(retries-1))
                if retryAt<deadline then
                    request.inFlight=false;request.retryAt=retryAt
                    request.advance=function() read(options,callback,retries,deadline) end
                    return
                end
            end
            if status~="confirmed" then fail(reason);return end
            callback(snapshot)
        end)
        if query then query.objectService=true end
        -- Synchronous callbacks may have started the next read or mutation.
        if request.readStep==step then
            request.operation=query
            if not query then fail("The selected objects could not be read.") end
        end
    end
    local function later(callback)
        request.inFlight=false;request.advance=callback
    end
    -- Copies of the records the session holds of these exact incarnations that can stand in
    -- for a read, indexed like members (nil where none can), or nil when the server needs the
    -- read of every member.
    local function reusable()
        local service,W=EditMode.ObjectService,EditMode.ObjectServiceWire
        if not (leaderSuccession() and service.Feature and service:Feature(W.Feature.SetActions) and
            service:Feature(W.Feature.DeleteRestore)) then return end
        local lifetime=service.capabilities and tonumber(service.capabilities.snapshotSeconds)
        if not lifetime or lifetime<=0 then return end
        local rights=service.capabilities.sections or 191
        -- A record read before the latest group-structure edit can name a leader that no longer leads it.
        local now,held,regrouped=GetTime(),{},EditMode.ObjectEditing.GroupsChangedAt
        for i,member in ipairs(members) do
            local record=member.record
            local full=record and not record.cached and not record.partial and record.source=="EPSILON_OBJ_INFO" and
                record.raw and type(record.readAt)=="number" and now>=record.readAt and now-record.readAt<lifetime and
                (not regrouped or record.readAt>regrouped)
            if full then
                for _,bit in ipairs({1,2,4,8,16,32,128}) do
                    if W.Has(rights,bit) and not W.Has(record.sections or 0,bit) then full=false;break end
                end
            end
            if full then
                local copy={};for k,v in pairs(record) do copy[k]=v end
                held[i]=copy
            end
        end
        return held
    end
    local function submit(snapshot,groups,after,succession)
        if not valid() then fail("Deletion cancelled before it was sent.");return end
        request.inFlight=true
        local finished=false
        local function onStatus(tx,status)
            if not current() or finished then return end
            if status=="confirmed" then
                finished=true
                local records=tx.records or {}
                for leader,count in pairs(groups) do request.deletedGroups[leader]=count end
                if succession then
                    -- A deleted leader's group passed on (the reply names its new leader) or went.
                    -- Beyond the successions one reply lists, where a group went is unknown.
                    -- A partial deletion's records are only the members it deleted.
                    local heirs,gone=tx.heirs or {},{}
                    for _,r in ipairs(records) do gone[r.spawn]=true end
                    for _,r in ipairs(snapshot.records) do
                        if r.groupLeader==r.spawn and gone[r.spawn] then
                            if heirs[r.spawn] then request.handedGroups[r.spawn]=true
                            elseif tx.heirsComplete==false then request.unknownGroups[r.spawn]=true
                            else request.deletedGroups[r.spawn]=true end
                        end
                    end
                    request.handedTotal=(request.handedTotal or 0)+(tx.heirsTotal or 0)
                end
                -- Members the server found changed while it deleted the rest stay in place.
                request.skipped=(request.skipped or 0)+(tx.skipped or 0)
                -- Settle the request first: an error while recording one object
                -- must not leave the selection busy with no completion report.
                request.deleted=request.deleted+#records
                request.inFlight=false
                if after and not request.interrupted then later(after)
                else
                    request.completed=true;request.next=#members+1;request.prepare=#members+1
                end
                local deletes=EditMode.DeleteUndo
                local function report()
                    local nearby={}
                    for _,record in ipairs(records) do
                        local undo=deletes:Snapshot(record)
                        -- Every member was selected: Undo selects the ones it restores again.
                        if undo then undo.selected=true end
                        -- The deleted leader cannot be joined when putting back
                        -- an individual object. Retain surviving groups instead: a
                        -- handed-on group's records name its new leader.
                        if undo and (groups[undo.groupLeader] or request.deletedGroups[undo.groupLeader] or
                            request.unknownGroups[undo.groupLeader]) then undo.groupLeader=nil end
                        deletes:ReportDeleted(undo,context,world,request.historyBatch)
                        if EditMode.IdentityCache then EditMode.IdentityCache.Forget(record.spawn,context,world) end
                        nearby[#nearby+1]={spawn=record.spawn,guid=record.guid}
                    end
                    -- One pass over the Nearby rows for the whole reply.
                    if EditMode.NearbyObjects then EditMode.NearbyObjects.OnDeletedMany(nearby,context) end
                end
                if deletes.Batch then deletes:Batch(report) else report() end
            elseif status=="rejected" or status=="cancelled" then
                finished=true;fail(tx.reason)
            elseif status=="unknown" and tx.finished then
                -- Final: nothing more will arrive. Release the request and MULTIBUSY;
                -- Tick reports the unconfirmed remainder once.
                finished=true
                request.completed=true;request.failed=true;request.inFlight=false;request.unconfirmed=true
            elseif status=="unknown" and not request.warned then
                request.warned=true
                Feedback.Warning("The deletion result is unconfirmed. No deletion will be retried automatically.")
            elseif status=="applied" and not after then
                -- The server has taken the last part of the deletion, and the runtime hides its
                -- objects from this reply on (ObjectEditing hideDeleting). The editor gets the
                -- selection back at the next tick instead of when the server finishes.
                request.release=true
            end
        end
        -- A checked baseline goes to the set route as its records; the set is prepared from it.
        local edit=snapshot.baseline and {targets=snapshot.targets,baseline=snapshot.records} or snapshot
        local operation,error=EditMode.ObjectEditing.Edit(edit,{action="Delete",
            force=not snapshot.group and (next(groups)~=nil or succession==true),
            validate=function() return valid() end},onStatus)
        request.operation=operation
        if not operation then fail(error) end
    end
    local targets={}
    for _,member in ipairs(members) do targets[#targets+1]={spawn=member.spawn,guid=member.guid} end
    -- With LeaderSuccession, SetActions and DeleteRestore the session's records can be the set
    -- deletion's baseline: the set Add is exact, the server checks every member, and Undo
    -- recreates the server's archive. The records still name each object's group for its
    -- rejoin on Undo, so only a full record the server reported within its snapshot
    -- lifetime is used; the others are read as before (an unbound member by its GUID).
    local held=reusable()
    if held then
        local missing,refs={},{}
        for i,member in ipairs(members) do
            if not held[i] then missing[#missing+1]=i;refs[#refs+1]=targets[i] end
        end
        local function send()
            local records,exact={},{}
            for i,record in ipairs(held) do records[i]=record;exact[i]={spawn=record.spawn,guid=record.guid} end
            submit({records=records,targets=exact,baseline=true},{},nil,true)
        end
        if #missing==0 then send();return true end
        local missingMembers={};for n,i in ipairs(missing) do missingMembers[n]=members[i] end
        read({targets=refs,includeGroupSummary=true},function(snapshot)
            local why=sameSelection(snapshot,missingMembers)
            if why then fail(why);return end
            for n,i in ipairs(missing) do held[i]=snapshot.records[n] end
            send()
        end)
        return true
    end
    read({targets=targets,includeGroupSummary=true},function(snapshot)
        if leaderSuccession() then
            local why=sameSelection(snapshot,members)
            if why then fail(why);return end
            submit(snapshot,{},nil,true);return
        end
        local groups,why,needsRoster=deletionGroups(snapshot,members)
        if not groups then fail(why);return end
        if not needsRoster then submit(snapshot,groups);return end
        local plans,byLeader,individuals={},{},{members={},targets={}}
        for i,record in ipairs(snapshot.records) do
            local leader=record.groupLeader
            local member={spawn=record.spawn,guid=members[i].guid,groupLeader=leader}
            if groups[leader] then
                local plan=byLeader[leader]
                if not plan then
                    plan={leader=leader,members={}};byLeader[leader]=plan;plans[#plans+1]=plan
                end
                plan.members[#plan.members+1]=member
            else
                individuals.members[#individuals.members+1]=member
                individuals.targets[#individuals.targets+1]={spawn=member.spawn,guid=member.guid}
            end
        end
        local groupCount=#plans
        if #individuals.members>0 then plans[#plans+1]=individuals end
        local preflight,index=1,1
        local execute,prepare
        local function checkedGroup(plan,callback)
            -- A group known to have other than the selected number of loaded members is not wholly
            -- selected: refused without reading it.
            local actions=EditMode.InspectorActions
            local known=actions and actions.KnownCount and actions.KnownCount(plan.leader,{})
            if known and known~=#plan.members then fail(partialGroup);return end
            read({group=plan.leader,includeGroupSummary=true},function(groupSnapshot)
                local ok,why=deletionRoster(groupSnapshot,plan)
                if not ok then fail(why);return end
                callback(groupSnapshot)
            end)
        end
        execute=function()
            local plan=plans[index]
            local function send(nextSnapshot)
                index=index+1
                submit(nextSnapshot,plan.leader and {[plan.leader]=#plan.members} or {},
                    index<=#plans and execute or nil)
            end
            if plan.leader then
                -- One group can consume its preflight snapshot immediately.
                -- Mixed selections re-read each chunk just before deletion,
                -- so the four-snapshot server cache never loses a later chunk.
                if #plans==1 then send(plan.snapshot) else checkedGroup(plan,send) end
            else
                read({targets=plan.targets},function(exact)
                    local checked,why=deletionGroups(exact,plan.members)
                    if not checked then fail(why);return end
                    for i,record in ipairs(exact.records) do
                        if record.groupLeader~=plan.members[i].groupLeader then fail(changedSelection);return end
                    end
                    if next(checked) then fail(changedSelection);return end
                    send(exact)
                end)
            end
        end
        prepare=function()
            local plan=plans[preflight]
            checkedGroup(plan,function(groupSnapshot)
                plan.snapshot=groupSnapshot;preflight=preflight+1
                -- Finish every membership check before sending any deletion.
                if preflight<=groupCount then later(prepare) else execute() end
            end)
        end
        prepare()
    end)
    return true
end

local function releaseIdentityRequests(request)
    for _, member in ipairs(request.members) do
        if member.target.identityRequest == request then member.target.identityRequest = nil end
    end
end

function Multi.Interrupt(reason)
    local request=Multi.request
    -- A released deletion no longer owns the selection; clearing it (its own release does) or a
    -- new selection leaves the job and its report alone.
    if not request or request.released then return end
    request.interrupted=true
    request.failed=true
    releaseIdentityRequests(request)
    if request.operation and EditMode.InteractionLifecycle then
        EditMode.InteractionLifecycle.CancelOperation(request.operation,reason)
    end
    if request.operation and request.operation.cancelled then request.inFlight=false end
end

function Multi.Tick()
    -- The runtime names only the reason, not the shape, so the texts fit a box and a lasso.
    if advanced("boxResultSequence", EPSILON_EDIT_MODE_BOXRESULTSEQ) then
        local reason = tonumber(EPSILON_EDIT_MODE_BOXRESULTREASON) or 0
        if reason == 1 then
            Feedback.Info("The selection is still updating. Try again in a moment.")
        elseif reason == 2 then
            Feedback.Info("Some objects changed or are still loading. Draw the selection again.")
        elseif reason == 3 then
            Feedback.Info("The selection didn't finish. Try again.")
        elseif reason == 4 then
            -- A Shift or Alt shape over a selected saved group: its members replace it, and the
            -- shape drawn again changes them (InspectorActions.SplitGroupForShape says so).
            local actions = EditMode.InspectorActions
            if not (actions and actions.SplitGroupForShape and actions.SplitGroupForShape()) then
                Feedback.Info("Saved groups can't be combined with other objects. Select the group on its own.")
            end
        end
    end
    if advanced("limitSequence", EPSILON_EDIT_MODE_MULTILIMITSEQ) then
        local limit = tonumber(Multi.Limit())
        if limit and limit < 4294967295 then
            Feedback.Info(("You can select up to %.0f objects at once."):format(limit))
        end
    end
    if advanced("nonUniformSequence", EPSILON_EDIT_MODE_MULTINONUNIFORMSEQ) then
        Feedback.Info("Restore uniform scale on this object before adding it to a selection.")
    end
    local request = Multi.request
    if not request then return end
    -- A released request no longer owns MULTIBUSY: another action may hold it by now.
    if not EditMode.ContextMatches(request.context) or EditMode.Session.world ~= request.world then
        releaseIdentityRequests(request)
        Multi.request = nil
        if not request.released then EPSILON_EDIT_MODE_MULTIBUSY = 0 end
        return
    end
    -- A deletion the server has taken whole gives the selection back while it runs: its objects
    -- are hidden, and the server deletes them at its own pace (about 110 to 125 a second on live).
    -- The request follows the job to the end and reports it then.
    if request.release and not request.released then
        request.released=true
        EPSILON_EDIT_MODE_MULTIBUSY = 0
        releaseIdentityRequests(request)
        if EditMode.GetSelectionToken() == request.owner and
            tonumber(EPSILON_EDIT_MODE_MULTIREVISION) == request.revision then EditMode.DropSelection() end
    end
    if request.inFlight then return end
    if request.failed or request.next > #request.members then
        releaseIdentityRequests(request)
        Multi.request = nil
        if not request.released then EPSILON_EDIT_MODE_MULTIBUSY = 0 end
        if request.unconfirmed then
            Feedback.Warning("The deletion result is unconfirmed. Check the world before deleting again.")
        end
        if request.deleted > 0 then
            if not request.released and EditMode.GetSelectionToken() == request.owner and
                tonumber(EPSILON_EDIT_MODE_MULTIREVISION) == request.revision then EditMode.DropSelection() end
            local message=("Deleted %d of %d selected objects."):format(request.deleted, #request.members)
            -- Edit History links one token of the request's entry. Its [Undo] runs the same
            -- Undo as Ctrl-Z, for every object the request deleted.
            local deletes=EditMode.DeleteUndo
            local token=request.historyBatch and request.historyBatch.token
            if token and deletes and deletes.UndoLink then message=message.." "..deletes:UndoLink(token) end
            if (request.skipped or 0)>0 then
                message=message..(" %d changed while they were being deleted and were left in place."):format(request.skipped)
            end
            local handed=0
            for _ in pairs(request.handedGroups or {}) do handed=handed+1 end
            -- The reply's total also counts the successions it had no room to list.
            handed=math.max(handed,request.handedTotal or 0)
            if handed==1 then message=message.." The nearest remaining member now leads the group whose leader was deleted."
            elseif handed>1 then message=message..(" %d groups whose leader was deleted are now led by their nearest remaining member."):format(handed) end
            if (request.deletedGroups and next(request.deletedGroups)) or (request.unknownGroups and next(request.unknownGroups)) then
                message=message.." Undo restores objects individually, without their saved groups."
            end
            if EditMode.DeleteUndo and EditMode.DeleteUndo.Chat then EditMode.DeleteUndo:Chat(message)
            else Feedback.Info(message) end
        end
        return
    end
    if request.retryAt and GetTime()<request.retryAt then return end
    request.retryAt=nil
    local advance=request.advance;request.advance=nil
    if advance then advance() end
end

if not CreateFrame then return end

-- Reuse the toolbar's native typography; this readout never captures world input.
local frame = CreateFrame("Frame", nil, EpsilonEditModeEditBar)
frame:SetHeight(16)
frame:SetPoint("BOTTOMLEFT", EpsilonEditModeGrabButton, "TOPLEFT", 0, 2)
frame:SetPoint("BOTTOMRIGHT", EpsilonEditModeDeleteButton, "TOPRIGHT", 0, 2)
local countText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
countText:SetPoint("BOTTOM", 0, 0)
frame:SetScript("OnUpdate", function()
    local lastButton = EpsilonEditModeDeleteButton
    if frame.lastButton ~= lastButton then
        frame.lastButton = lastButton
        frame:SetPoint("BOTTOMRIGHT", lastButton, "TOPRIGHT", 0, 2)
    end
    local count, aside = Multi.Count(), Multi.Aside()
    if frame.lastCount ~= count or frame.lastAside ~= aside then
        frame.lastCount, frame.lastAside = count, aside
        countText:SetText(Multi.CountText(count, aside))
    end
end)
