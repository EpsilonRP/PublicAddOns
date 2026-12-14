local _, E = ...
-- Exact selection snapshots and collective cursor handoff. Single objects stay in
-- Clipboard.lua; assemblies use the checked object-service batch.
local S = {}
-- A code in plain words (E.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if E.ReasonText then return E.ReasonText(reason, context, rest) end
    return reason
end
E.SelectionClipboard = S
local R = E.ObjectRecords
local poseKeys = {"x", "y", "z", "rx", "ry", "rz", "scale"}
local function warn(message) E.Feedback.Warning(message); return false end
local function limit() return E.MultiSelection and E.MultiSelection.Limit() or 32 end
function S.IsAssembly()
    return E.MultiSelection and E.MultiSelection.Count()>1 or
        E.GroupEditing and E.GroupEditing.Current()~=nil or false
end
local function sameContext(request) return E.ContextMatches(request.context) and E.Session.world==request.world end
local function current(request)
    return sameContext(request) and E.GetSelectionToken()==request.ownerToken
        and (tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0)==request.revision
end
local function snapshotRecord(r)
    local copy={}
    for _,k in ipairs(poseKeys) do
        local n=tonumber(r[k])
        if not n or n~=n or math.abs(n)==math.huge then return end
        copy[k]=n
    end
    if not r.spawn or not r.guid or not r.entry then return end
    copy.spawn,copy.entry,copy.name=r.spawn,r.entry,r.name
    copy.guid={unpack(r.guid)}
    return copy
end
-- Whether snapshotRecord would keep r, without copying it.
local function recordUsable(r)
    for _,k in ipairs(poseKeys) do
        local n=tonumber(r[k])
        if not n or n~=n or math.abs(n)==math.huge then return false end
    end
    return r.spawn~=nil and r.guid~=nil and r.entry~=nil
end
local function sameSource(r,m) return r~=nil and r.spawn==m.spawn and r.entry==m.entry and R.SameGuid(r.guid,m.guid) end
local function sameSources(source,records)
    if not records or #records~=#source.members then return false end
    for i,r in ipairs(records) do
        local m=source.members[i]
        if not sameSource(r,m) then return false end
        if source.isGroup and (r.groupLeader~=source.spawn or not E.ObjectEditing.SamePose(r,m)) then return false end
    end
    return true
end
function S.Copy(pasteAfter)
    local C,A=E.Clipboard,E.InspectorActions
    if C.copying or C.paste or C.adopting or E.HasPendingAdoption() then return warn("Finish the current object operation first.") end
    local capture=A.Capture()
    local ready,reason=A.Ready(capture)
    if not ready then return warn(plainReason(reason) or "Wait for the selected objects to load before copying.") end
    -- A group already known to be larger than the selection limit is refused without reading it.
    local known=capture.isGroup and A.KnownCount and A.KnownCount(capture.leader,capture)
    if known and known>limit() then
        return warn(("The copied selection has more than %d objects, the most Edit Mode can select at once."):format(limit()))
    end
    local request={capture=capture,context=capture.context,world=capture.world}
    C.copying=request
    local targets={}
    for _,m in ipairs(capture.members) do targets[#targets+1]={spawn=m.spawn,guid={unpack(m.guid)}} end
    request.query=E.ObjectEditing.Query(capture.isGroup and {group=capture.leader} or {targets=targets},function(snapshot,status,reason)
        if C.copying~=request then return end
        C.copying=nil
        if not A.Current(capture) or E.GetSelectionToken()~=capture.generation then return end
        if status~="confirmed" or not snapshot or not snapshot.records then warn(plainReason(reason) or "Couldn't read the selection. Select it again.");return end
        local records=snapshot.records
        if #records<1 or #records>limit() then warn(("The copied selection has more than %d objects, the most Edit Mode can select at once."):format(limit()));return end
        local source={phase=tonumber(C_Epsilon.GetPhaseId()),spawn=capture.leader,isGroup=capture.isGroup,members={}}
        local seen={}
        for i,r in ipairs(records) do
            local expected=capture.members[i]
            if capture.isGroup then
                expected=i==1 and capture.members[1] or nil
                if r.groupLeader~=capture.leader then warn("The group changed while copying. Try again.");return end
            elseif #records~=#capture.members then warn("The selection changed while copying. Try again.");return end
            if expected and (r.spawn~=expected.spawn or not R.SameGuid(r.guid,expected.guid)) then
                warn("The selected object's identity changed. Copy it again.");return
            end
            local member=snapshotRecord(r)
            if not member or seen[member.spawn] then warn("Couldn't read the selection. Select it again.");return end
            seen[member.spawn]=true;source.members[i]=member
        end
        -- Temporary selections keep the last member as primary, matching native order.
        local primary=source.members[capture.isGroup and 1 or #source.members]
        source.spawn,source.entry,source.name=primary.spawn,primary.entry,primary.name
        -- What pastes it in another phase, on another map or out of range (Clipboard:Snapshot).
        source.snapshot=C.Snapshot and C:Snapshot(records) or nil
        source.map=source.snapshot and source.snapshot.map or (C.CurrentMap and C.CurrentMap())
        C.source=source;C.pendingCopyGen=nil
        if PlaySound then PlaySound(856) end
        E.Feedback.Success(("Copied %d objects"):format(#source.members))
        if pasteAfter then E.PasteClipboard(true) end
    end)
    return true
end
local function refreshBehavior()
    if E.RefreshToolVisuals then E.RefreshToolVisuals() end
    if E.UpdateInstructions then E.UpdateInstructions() end
    if E.BarUI then E.BarUI.Refresh() end
end
local function armCarry()
    EPSILON_EDIT_MODE_CLICKNONE,EPSILON_EDIT_MODE_PAINTPICK=0,0
    EPSILON_EDIT_MODE_TINTMODE,EPSILON_EDIT_MODE_DELETEMODE=0,0
    if E.PaintBehavior then E.PaintBehavior.Arm(false) end
    if E.HideTintPanel then E.HideTintPanel() end
    EPSILON_EDIT_MODE_GRABMODE=1
    refreshBehavior()
end
-- The runtime picks the current selection up when this counter changes.
local function requestPickup() EPSILON_EDIT_MODE_GRABSPAWN=(EPSILON_EDIT_MODE_GRABSPAWN or 0)+1 end
local function beginCarry() armCarry();requestPickup() end
-- Pasted copies are picked up the way Grab picks up a selection: once the editor holds every copy
-- and the runtime reports the new roster ready. Grab is armed first and the pickup is requested a
-- moment later, because the runtime reads both on its own interval and a request it sees before Grab
-- is on is lost. Placing or cancelling turns Grab off, so a pickup that never starts, or ends while
-- Grab is still on, is requested again a few times; a click on a copy still picks them up meanwhile.
local handoff
local timing={ready=6,arm=.25,confirm=1.5,settle=1.5,lost=.4,requests=4}
local function finishHandoff(h,outcome,message)
    if handoff~=h then return end
    handoff,h.outcome=nil,outcome
    if E.Clipboard.adopting==h.transaction then E.Clipboard.adopting=nil end
    h.transaction,h.records=nil,nil -- S.lastHandoff keeps only the outcome, not the pasted records
    if message then E.Feedback.Info(message) end
end
function S.PumpHandoff()
    local h=handoff
    if not h then return end
    local C,now=E.Clipboard,GetTime()
    -- Any other selection replaces the roster and so changes its revision.
    if not (E.ContextMatches(h.context) and E.Session.world==h.world
        and (tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0)==h.revision
        and (tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0)==h.count
        and (E.IsEditMode() or E.LiteMode.IsToolsActive())) then finishHandoff(h,"selection");return end
    if h.stage=="ready" then
        if InCombatLockdown() then return end
        local A=E.InspectorActions
        local nativeReady=EPSILON_EDIT_MODE_MULTIREADY==1
        if not (nativeReady and A.Ready(A.Capture())) and now-h.at<timing.ready then return end
        armCarry()
        E.Feedback.Success(("Pasted %d objects. Click to place"):format(h.count))
        h.stage,h.at="armed",now
    elseif EPSILON_EDIT_MODE_GRABMODE~=1 then finishHandoff(h,"disarmed")
    elseif h.stage=="armed" then
        if now-h.at<timing.arm then return end
        requestPickup()
        h.stage,h.at,h.requests="requested",now,1
        if C.adopting==h.transaction then C.adopting=nil end
    elseif EPSILON_EDIT_MODE_CARRYACTIVE==1 then
        -- Only now do the copies have a placing click, which belongs to the paste's Undo step.
        if not h.carriedAt and E.History and E.History.MarkCarried then E.History:MarkCarried(h.records) end
        -- A carry of them that ends without that click removes them (S.WatchCarry).
        if not h.carriedAt then S.WatchCarry(h.records,{handoff=h,revision=h.revision,carrying=true}) end
        h.carriedAt,h.lostAt=h.carriedAt or now,nil
        if now-h.carriedAt>=timing.settle then finishHandoff(h,"carried") end
    else
        if h.carriedAt then
            h.lostAt=h.lostAt or now
            if now-h.lostAt<timing.lost then return end
        elseif now-h.at<timing.confirm then return end
        if h.requests>=timing.requests then
            finishHandoff(h,"unstarted","Click one of the pasted objects to pick them up.");return
        end
        requestPickup()
        h.at,h.requests,h.carriedAt,h.lostAt=now,h.requests+1,nil,nil
    end
end

-- A paste handed to the cursor makes new objects. A carry of them that ends without a drop (Escape,
-- a right-click, Delete, an interruption), or a selection that moves off them before they are picked
-- up, removes them, as a cancelled spawn is removed. Removing them takes them out of the paste's Undo
-- step (History:ObjectsDeleted), so history is as it was before the paste. A drop keeps them.
local CARRY_WAIT,DESELECT_GRACE=60,1
-- After a carry ends, how long its drop has to reach the session before the copies count as not
-- placed, and the longest a commit native has published but the session has not read holds that.
local DROP_WAIT,DROP_HOLD=.5,3
local DISCARD_ATTEMPTS,DISCARD_RETRY=3,1
local REMOVE_FAILED="Couldn't remove the pasted copies. Check where they were copied from."
local watch -- the paste whose copies are on, or on their way to, the cursor
S.discards={} -- removals under way, keyed by context and first copy
local function commitWaiting()
    local seq=tonumber(EPSILON_EDIT_MODE_SEQ) or 0
    return seq~=0 and seq~=(tonumber(EPSILON_EDIT_MODE_COMMITACK) or 0)
end
-- A drop the session refused, or cancelled before it was sent, placed nothing.
local function refusedDrop(op)
    return op.terminal and (op.status=="rejected" or op.status=="cancelled") and not op.outcomeUnknown
end
-- The move a drop commits for this carry: of any copy, or of the selection that carries them.
-- Polled first (unless the caller just saw the session): a click can publish its commit between Lua
-- updates, and placed copies stay.
local function placed(w,noPoll)
    local session=E.Session
    if not noPoll and session and session.Poll then session:Poll() end
    for _,op in pairs(session and session.operations or {}) do
        if op.context==w.context and op.kind==1 and op.tool==4 and not refusedDrop(op)
            and (w.set[op.spawn or op.expectedSpawn or ""] or (w.carryGeneration and op.generation==w.carryGeneration))
            and (op.ordinal or math.huge)>(w.carryOrdinal or 0) then return true end
    end
    return false
end
-- Whether the selection still names the copies.
local function holdsCopies(w)
    if w.group then
        local current=E.GroupEditing and E.GroupEditing.Current and E.GroupEditing.Current()
        return current~=nil and current.spawn==w.leader
    elseif w.revision then
        return (tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0)==w.revision
    end
    return E.GetCurrentSpawn and E.GetCurrentSpawn()==w.leader or false
end
local function startWatchedCarry(w)
    local session=E.Session
    w.state,w.carryGeneration="carrying",E.GetSelectionToken()
    w.carryOrdinal=session and session.operationOrdinal or 0
end

local sendDiscard
-- Deleted one at a time: a request naming one copy that is already gone is refused as Missing.
local function deleteEach(d,index,finish)
    local copy=d.copies[index]
    if not copy then finish(); return end
    local done=false
    local op=E.ObjectEditing.Edit({targets={{spawn=copy.spawn}}},{action="Delete",goesThrough=true,
        validate=function(snapshot)
            local record=snapshot and snapshot.records and snapshot.records[1]
            return not (record and copy.entry and tonumber(record.entry)~=copy.entry)
        end},function(tx,state)
            if done then return end
            local code=tx and (tx.statusCode or tx.reason)
            if state=="confirmed" or code=="Missing" then done=true;deleteEach(d,index+1,finish)
            elseif state=="rejected" or state=="cancelled" or (state=="unknown" and tx and tx.finished) then
                done=true;finish(REMOVE_FAILED)
            end
        end)
    if not op and not done then done=true;finish(REMOVE_FAILED) end
end
sendDiscard=function(d)
    if S.discards[d.key]~=d then return end
    local function finish(message)
        if S.discards[d.key]==d then S.discards[d.key]=nil end
        if message then warn(message) end
        -- The selection lets go of copies that are gone; a newer selection stays.
        if not message and d.dropSelection and d.dropSelection() and E.DropSelection then E.DropSelection() end
    end
    if not E.ContextMatches(d.context) then
        finish("The editing context changed. The pasted copies were left where they were copied from.");return
    end
    d.attempts=d.attempts+1
    local function again()
        if d.attempts>=DISCARD_ATTEMPTS then finish(REMOVE_FAILED)
        else C_Timer.After(DISCARD_RETRY,function() sendDiscard(d) end) end
    end
    local function answer(tx,state)
        local code=tx and (tx.statusCode or tx.reason)
        if state=="confirmed" then finish()
        elseif code=="Missing" then deleteEach(d,1,finish)
        elseif state=="unknown" then finish("Removing the pasted copies could not be confirmed. Check where they were copied from.")
        else again() end
    end
    if d.group then
        -- The copies of a saved group are a group of their own.
        local sent,why=false,nil
        if E.GroupEditing and E.GroupEditing.Discard then sent,why=E.GroupEditing.Discard(d.leader,function(status,tx) answer(tx,status) end) end
        if not sent and why=="pending" then finish() elseif not sent then again() end
        return
    end
    local targets,entries={},{}
    for i,copy in ipairs(d.copies) do targets[i],entries[i]={spawn=copy.spawn},copy.entry end
    local done=false
    -- Only the objects the paste made: a spawn that now holds another kind of object stops it.
    local op=E.ObjectEditing.Edit({targets=targets},{action="Delete",goesThrough=true,validate=function(snapshot)
        for n,record in ipairs(snapshot and snapshot.records or {}) do
            if entries[n] and tonumber(record.entry)~=entries[n] then return false end
        end
        return true
    end},function(tx,state)
        if done then return end
        if state=="confirmed" or state=="rejected" or state=="cancelled" or (state=="unknown" and tx and tx.finished) then
            done=true;answer(tx,state)
        end
    end)
    if not op and not done then done=true;again() end
end
local function discard(w)
    if watch==w then watch=nil end
    local d={key=w.context.."|"..w.leader,context=w.context,copies=w.copies,group=w.group,leader=w.leader,attempts=0,
        dropSelection=function() return holdsCopies(w) end}
    S.discards[d.key]=d
    sendDiscard(d)
end
-- The carry is over. A drop placed the copies; anything else left them unplaced on top of their
-- originals, and they are removed. Undecided while the multi-object handoff may pick them up again,
-- or while a commit may still be on its way.
local function endWatchedCarry(w)
    if w.handoff then
        if handoff==w.handoff then return end
        -- The handoff gave up and asked for a click on a copy: they stay, for the player to pick up.
        if w.handoff.outcome=="unstarted" then watch=nil;return end
    end
    if placed(w) then watch=nil;return end
    local now=GetTime()
    w.endedAt=w.endedAt or now
    local waited=now-w.endedAt
    if waited<DROP_WAIT then return end
    if commitWaiting() then
        -- Never removed while its drop may still arrive: past the hold they stay where they are.
        if waited>=DROP_HOLD then watch=nil end
        return
    end
    discard(w)
end
function S.TickCarry()
    local w=watch
    if not w then return end
    -- Another phase or map: they stay where they were copied from.
    if not (E.ContextMatches(w.context) and E.Session.world==w.world) then watch=nil;return end
    local now=GetTime()
    if w.state=="waiting" then
        local mine=holdsCopies(w)
        if mine and EPSILON_EDIT_MODE_CARRYACTIVE==1 then startWatchedCarry(w);return end
        if mine then w.seen,w.deselectedAt=true,nil
        elseif w.seen then
            -- Selected once, then something else was: the pickup was abandoned.
            w.deselectedAt=w.deselectedAt or now
            if now-w.deselectedAt>=DESELECT_GRACE then discard(w) end
            return
        end
        -- A pickup that never starts leaves them selected where they were copied from.
        if now-w.at>CARRY_WAIT then watch=nil end
    elseif EPSILON_EDIT_MODE_CARRYACTIVE==1 then
        -- Grab can stay armed and carry something else next: a drop admitted meanwhile settles this
        -- paste before the session lets go of it.
        local ordinal=E.Session and E.Session.operationOrdinal
        if ordinal and ordinal~=w.ordinalSeen then
            w.ordinalSeen=ordinal
            if placed(w,true) then watch=nil;return end
        end
        w.endedAt=nil
    else endWatchedCarry(w) end
end
-- records: the copies a paste handed to the cursor, first the group's leader for a saved group.
-- options: group (a saved group's copies), revision (a multi-object roster), handoff, carrying.
function S.WatchCarry(records,options)
    options=options or {}
    local copies,set={},{}
    for _,record in ipairs(records or {}) do
        if record.spawn and not set[record.spawn] then
            set[record.spawn]=true;copies[#copies+1]={spawn=record.spawn,entry=tonumber(record.entry)}
        end
    end
    if #copies==0 then return end
    -- The previous paste's carry has ended but was not settled yet: settle it now.
    local previous=watch
    if previous and previous.state=="carrying" and EPSILON_EDIT_MODE_CARRYACTIVE~=1 then
        if placed(previous) or commitWaiting() then watch=nil else discard(previous) end
    end
    local w={copies=copies,set=set,leader=copies[1].spawn,group=options.group or nil,revision=options.revision,
        handoff=options.handoff,context=E.GetOperationContext(),world=E.Session.world,state="waiting",at=GetTime()}
    watch=w
    if options.carrying then startWatchedCarry(w) end
    return w
end
-- Delete pressed while pasted copies are carried, or still on their way to the cursor, removes them
-- as a cancel does and leaves history as it was before the paste. status is native's Delete kind:
-- 0 one object (spawn), 3 a saved group (its leader), 4 the multi-object selection (its revision).
-- True when the paste owns that deletion. Copies a drop already placed are deleted as usual.
function S.DiscardOnDelete(status,spawn,revision)
    spawn=spawn and tostring(spawn)
    local w=watch
    if w and E.ContextMatches(w.context) then
        local mine
        if w.group then mine=status==3 and spawn==w.leader
        elseif w.revision then mine=status==4 and (revision==nil or revision==w.revision)
        else mine=status==0 and spawn==w.leader end
        if mine then
            if w.state=="carrying" and placed(w) then watch=nil;return false end
            discard(w);return true
        end
    end
    if spawn and S.discards[E.GetOperationContext().."|"..spawn] then return true end
    return false
end
-- Removes copies a paste made but could not finish, as a cancelled carry removes them.
function S.RemoveCopies(records)
    local copies,set={},{}
    for _,record in ipairs(records or {}) do
        if record.spawn and not set[record.spawn] then
            set[record.spawn]=true;copies[#copies+1]={spawn=record.spawn,entry=tonumber(record.entry)}
        end
    end
    if #copies==0 then return end
    discard({copies=copies,set=set,leader=copies[1].spawn,context=E.GetOperationContext(),world=E.Session.world})
end

-- Hands a paste's copies (records, in the copy's order: a saved group's leader first) to the
-- selection once the paste has let go of them: on the cursor, or selected where they stand at the
-- copied location (inPlace). A saved group's copies made from a snapshot are grouped first.
local function adoptGroup(transaction,records,inPlace)
    local leader=records[1]
    E.Session:SendEvent("ADOPT",{OWNERGEN=transaction.ownerToken,WORLD=transaction.world,
        spawn=leader.spawn,guid=leader.guid,GROUP=1,CARRY=inPlace and 0 or 1})
    if inPlace then refreshBehavior()
    else
        if E.History and E.History.MarkCarried then E.History:MarkCarried(records) end
        S.WatchCarry(records,{group=true})
    end
    E.Feedback.Success(inPlace and "Pasted group at the copied location" or "Pasted group. Click to place")
end
local function publish(records)
    -- One bulk publication: the clipboard and delete-undo caches settle once at its end.
    if E.ObjectEditing.PublishAll then E.ObjectEditing.PublishAll(records)
    else for _,r in ipairs(records) do E.ObjectEditing.Publish(r) end end
end
function S.HandOff(transaction,records,inPlace)
    local C=E.Clipboard
    local source=transaction.source
    if transaction.detached or not (E.IsEditMode() or E.LiteMode.IsToolsActive()) then return end
    if not current(transaction) then
        E.Feedback.Info((inPlace and "Pasted %d objects. The selection changed during the paste, so they were not selected."
            or transaction.fromSnapshot and "Pasted %d objects. The selection changed during the paste, so they were not picked up."
            or "Pasted %d objects on top of the originals. The selection changed during the paste, so they were not picked up.")
            :format(#records))
        return
    end
    -- Selection controls require Select behavior during the incremental handoff.
    EPSILON_EDIT_MODE_CLICKNONE,EPSILON_EDIT_MODE_PAINTPICK,EPSILON_EDIT_MODE_GRABMODE=0,0,0
    EPSILON_EDIT_MODE_TINTMODE,EPSILON_EDIT_MODE_DELETEMODE=0,0
    if E.PaintBehavior then E.PaintBehavior.Arm(false) end
    publish(records)
    if source.isGroup then
        local leader,grouped=records[1],true
        for _,r in ipairs(records) do grouped=grouped and r.groupLeader==leader.spawn end
        if grouped then adoptGroup(transaction,records,inPlace);return end
        if not transaction.fromSnapshot then warn("Copies were created, but the new group membership is unconfirmed.");return end
        -- Created one by one, the copies join a group of their own, led by the leader's copy, before
        -- they are picked up. Joining can recreate a copy, so each one's identity comes from the reply.
        local grouping=E.ObjectEditing.GroupCopies
        local settled=false
        C.adopting=transaction
        local function joined(list)
            if settled then return end
            settled=true
            if C.adopting~=transaction then return end
            C.adopting=nil
            if transaction.detached then return end
            if not current(transaction) then
                E.Feedback.Info(("Pasted %d objects. The selection changed during the paste, so they were not picked up."):format(#records))
                return
            end
            if list then
                local bySpawn={}
                for _,r in ipairs(list) do if r.spawn then bySpawn[r.spawn]=r end end
                local members={}
                for i,r in ipairs(records) do members[i]=bySpawn[r.spawn] or r end
                publish(members)
                adoptGroup(transaction,members,inPlace)
                return
            end
            -- They stay loose (GroupCopies said why): handed on like copies of a selection.
            S.HandOffSelection(transaction,records,inPlace)
        end
        if not (grouping and grouping(records,joined)) then joined(nil) end
        return
    end
    S.HandOffSelection(transaction,records,inPlace)
end
-- Temporary selections wait for every copied member before starting a carry.
function S.HandOffSelection(transaction,records,inPlace)
    local C,A=E.Clipboard,E.InspectorActions
    C.adopting=transaction
    local started=A.BeginAdoption(records,transaction,function(success)
        if C.adopting~=transaction then return end
        if success and inPlace then
            C.adopting=nil;refreshBehavior()
            E.Feedback.Success(("Pasted %d objects at the copied location"):format(#records))
        elseif success then
            -- The paste stays adopting until its pickup is requested.
            handoff={transaction=transaction,records=records,context=transaction.context,world=transaction.world,
                revision=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0,count=#records,stage="ready",at=GetTime()}
            S.lastHandoff=handoff
            S.PumpHandoff()
        else C.adopting=nil;warn("Copies were created, but their selection handoff was cancelled.") end
    end)
    transaction.adoption=A.adoption
    if not started then C.adopting=nil;warn("Copies were created, but are not available for selection yet.") end
end

local driver=(E.DriverFrame or CreateFrame)("Frame")
driver:SetScript("OnUpdate",function(_,elapsed)
    if not handoff and not watch then return end
    driver.elapsed=(driver.elapsed or 0)+elapsed
    if driver.elapsed<.05 then return end
    driver.elapsed=0
    if handoff then S.PumpHandoff() end
    if watch then S.TickCarry() end
end)
function S.Grab()
    if InCombatLockdown() then return false end
    local capture=E.InspectorActions.Capture()
    local ready,reason=E.InspectorActions.Ready(capture)
    if not ready then return warn(reason or "Wait for the selection before grabbing it.") end
    beginCarry()
    return true
end
-- inPlace leaves the copies selected where they were copied from, instead of on the cursor.
function S.Paste(inPlace)
    local C=E.Clipboard
    local source=C.source
    if #source.members>limit() then return warn(("This selection has more than %d objects, the most Edit Mode can select at once."):format(limit())) end
    local transaction={source=source,context=E.GetOperationContext(),world=E.Session.world,
        ownerToken=E.GetSelectionToken(),revision=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0}
    C.paste=transaction
    E.SetPendingAdoption(true,transaction.ownerToken)
    -- A saved group's paste copies the group by its leader: only a selection names each member.
    local targets,values={},{}
    if not source.isGroup then
        for i,m in ipairs(source.members) do
            targets[i]={spawn=m.spawn,guid={unpack(m.guid)}}
            values[i]={};for _,k in ipairs(poseKeys) do values[i][k]=m[k] end
        end
    end
    -- A paste larger than one packet goes in chunks, each read just before it is sent. The copied
    -- members stand in for a whole read first, and each chunk's read must still name its sources.
    local query=source.isGroup and {group=source.spawn} or {targets=targets}
    if not source.isGroup and #targets>E.ObjectServiceWire.MaxTargets then query.records=source.members end
    -- Originals that no longer match the copy (moved, replaced, or a group whose loaded members
    -- changed) let a portable copy paste from its snapshot instead (Clipboard:FallBack).
    local function changed(same)
        if not same and current(transaction) then transaction.sourcesChanged=true end
        return same
    end
    transaction.operation=E.ObjectEditing.Edit(query,
        {action="Copy",fields=source.isGroup and 0 or 7,common=source.isGroup,
            values=source.isGroup and {{}} or values,baselineMatches=function(r,m) return changed(sameSource(r,m)) end,
            validate=function(snapshot)
            if C.paste~=transaction or transaction.detached or InCombatLockdown() then return false end
            -- Until copies exist, the selection must be the one Paste was pressed with. A chunked
            -- paste with confirmed copies finishes even if the selection changes meanwhile, rather
            -- than stopping partway; only its cursor handoff needs the original selection.
            local operation=transaction.operation
            local started=operation and (operation.confirmedCount or 0)>0
            if not (current(transaction) or started and sameContext(transaction)) then return false end
            return changed(sameSources(source,snapshot.records))
        end},function(operation,status)
            if C.paste~=transaction then return end
            transaction.operation=operation
            if status=="applied" then transaction.applied=true end
            if status=="unknown" then
                transaction.status="unknown"
                if operation.finished and not operation.inFlight then
                    -- Final: no result will follow. Copies may exist, so creation history is unsafe;
                    -- release the paste and its adoption lease without retrying.
                    C:InvalidatePasteHistory(transaction)
                    C.paste=nil;E.SetPendingAdoption(false,transaction.ownerToken)
                    warn("Paste is unconfirmed. Check the world before pasting again; no copies will be retried.")
                    return
                end
                if not transaction.warned then
                    transaction.warned=true;warn("Waiting for the server to confirm the paste.")
                end
                return
            end
            if status=="rejected" and C:FallBack(transaction,operation) then return end
            if status=="rejected" or status=="cancelled" then C:FailPaste(transaction,operation.reason);return end
            if status~="confirmed" then return end
            local records=operation.records or {}
            local valid=#records==#source.members
            local old,new={},{}
            for _,m in ipairs(source.members) do old[m.spawn]=true end
            for i,r in ipairs(records) do
                local member=source.members[i]
                if not member or not recordUsable(r) or old[r.spawn] or new[r.spawn] or r.entry~=member.entry then
                    valid=false
                else new[r.spawn]=true end
            end
            if not valid then
                -- The confirmed operation is finished, so its unidentified copies are a final outcome.
                transaction.status="unknown";C:InvalidatePasteHistory(transaction)
                C.paste=nil;E.SetPendingAdoption(false,transaction.ownerToken)
                warn("The copies were made but couldn't all be selected. Check the world.");return
            end
            C.paste=nil;E.SetPendingAdoption(false,transaction.ownerToken)
            S.HandOff(transaction,records,inPlace)
        end)
    if not transaction.operation and C.paste==transaction then C:FailPaste(transaction) end
    -- A large paste takes several seconds; say so, so it is not mistaken for a paste that did nothing.
    if transaction.operation and C.paste==transaction and #source.members>E.ObjectServiceWire.MaxTargets then
        E.Feedback.Info((inPlace and "Pasting %d objects." or "Pasting %d objects. They follow your cursor when the paste finishes."):format(#source.members))
    end
    return transaction.operation~=nil
end
function S.Interrupt()
    local C=E.Clipboard
    if C.copying then
        if C.copying.query then C.copying.query.cancelled=true end
        C.copying=nil
    end
    local transaction=C.adopting
    C.adopting=nil
    if handoff then finishHandoff(handoff,"interrupted") end
    if transaction and E.InspectorActions.adoption==transaction.adoption then E.InspectorActions.adoption=nil end
end
