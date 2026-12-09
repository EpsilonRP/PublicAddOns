local _,E=...
local A={cache={},queries={}}
E.InspectorActions=A
local R,W=E.ObjectRecords,E.ObjectServiceWire
A.LeaderReason="This object leads the group. Make another member the leader first."
local function selectionLimit() return E.MultiSelection and E.MultiSelection.Limit() or 32 end
-- A code in plain words (E.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if E.ReasonText then return E.ReasonText(reason, context, rest) end
    return reason
end
local function warn(reason) if reason and E.Feedback then E.Feedback.Warning(plainReason(reason)) end;return false end
local function same(a,b) return a and b and a.spawn==b.spawn and R.SameGuid(a.guid,b.guid) end
-- Roster global names for each member index, built once.
local generationKey=setmetatable({},{__index=function(names,index)
    local name="EPSILON_EDIT_MODE_MULTI"..index.."_GEN";names[index]=name;return name end})
local function target(r) return {spawn=r.spawn,guid={unpack(r.guid)}} end
local function now() return GetTime() end
local function groupId(r) local id=r and tostring(r.groupLeader or "0");return id~="0" and id or nil end
A.GroupId=groupId
-- Session:HasPending for every member at once (EditSession.PendingCheck); nil when none is live.
local function pendingCheck(session)
    local class=E.EditSession
    if class and class.PendingCheck then return class.PendingCheck(session) end
    return function(spawn) return session:HasPending(spawn) end
end
-- A capture's entry for a member, shared by the captures of later lists that keep that member
-- (Members keeps unchanged members). Entries are read-only.
local captureEntries=setmetatable({},{__mode="k"})
local function usable(m) return m.target and m.record and not m.record.cached and not m.target.isGroup end
local function captureEntry(m)
    local entry=captureEntries[m]
    if not entry then
        entry={target=m.target,record=m.record,guid={unpack(m.guid)},spawn=m.record.spawn};captureEntries[m]=entry
    end
    return entry
end
function A.Allowed(action,group)
    local service=E.ObjectService;local caps=service and service.capabilities
    if not service or not service.ready or not caps then return false,"Waiting for the server." end
    if not W.Has(caps[group and "groupActions" or "actions"] or 0,2^W.Action[action]) then
        return false,"You don't have permission to do that here."
    end
    return true
end
function A.Capture(state)
    state=state or E.DockState.Snapshot()
    local s=E.Session
    if not s or state.carrying or state.placing or not state.target or not state.target.guid then return end
    local c={context=E.GetOperationContext(),world=s.world,revision=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0,
        generation=state.target.generation,leader=state.target.spawn,isGroup=state.target.isGroup==true,members={},target=state.target}
    -- The last multi-selection's capture names every member: it goes once there is none.
    if state.multiCount<=1 then A.captured=nil end
    if state.multiCount>1 then
        -- The same members (an idle refresh reuses them) give the same capture, built once.
        local inspector=E.DockInspector
        local members=inspector.Members(state)
        local known=A.captured
        local kept=known and known.target==state.target and known.context==c.context and
            known.world==c.world and known.revision==c.revision
        if kept and known.members==members then return known.capture or nil end
        -- Members that changed since the last capture replace their entries in it.
        local previous=kept and known.capture
        local changes=previous and inspector.MemberChanges and inspector.MemberChanges(members,known.members)
        A.captured={members=members,target=state.target,context=c.context,world=c.world,revision=c.revision,capture=false}
        local list=c.members
        if changes then
            for _,i in ipairs(changes) do if not usable(members[i]) then return end end
            for i=1,#previous.members do list[i]=previous.members[i] end
            for _,i in ipairs(changes) do list[i]=captureEntry(members[i]) end
            -- The roster check of the kept entries still holds while the target version does.
            if previous.checkedTargets==s.targets and previous.checkedVersion==s.targetsVersion then
                local current=true
                for _,i in ipairs(changes) do
                    local t=s.targets[tonumber(_G[generationKey[i]])]
                    if t~=list[i].target or not same(t,list[i]) then current=false;break end
                end
                if current then c.checkedVersion,c.checkedTargets=previous.checkedVersion,previous.checkedTargets end
            end
        else
            for _,m in ipairs(members) do
                if not usable(m) then return end
                list[#list+1]=captureEntry(m)
            end
        end
        c.multiple=true
        A.captured.capture=c
    elseif state.record and same(state.target,state.record) and not state.record.cached then
        c.members[1]={target=state.target,record=state.record,guid={unpack(state.target.guid)},spawn=state.target.spawn}
    else return end
    return c
end
function A.Current(c,forDisplay)
    local s=E.Session
    if not c or not s or not E.ContextMatches(c.context) or s.world~=c.world
        or (tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0)~=c.revision then return false end
    if c.multiple then
        if (tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0)~=#c.members then return false end
        -- Rebinding, pruning or replacing a target changes the session's target version, so an
        -- unchanged one keeps this capture current without walking every member again.
        if c.checkedVersion==s.targetsVersion and c.checkedTargets==s.targets then return true end
        for i,m in ipairs(c.members) do
            local t=s.targets[tonumber(_G[generationKey[i]])]
            if t~=m.target or not same(t,m) then return false end
        end
        c.checkedVersion,c.checkedTargets=s.targetsVersion,s.targets
    else
        local t=s.targets[s.foreground]
        if not t and forDisplay and s.ManualSelectionHold then t=s:ManualSelectionHold() end
        if t~=c.target or not same(t,c.members[1]) or (t.isGroup==true)~=c.isGroup then return false end
    end
    return true
end
function A.Ready(c)
    if not A.Current(c) then return false,"The selection changed. Try again." end
    if c.isGroup and c.target.groupRetired then return false,"The group was cleared. Select an object or another group." end
    if A.selection then return false,"Wait for the selection to finish." end
    if A.busy or A.adoption or E.DockInspector.groupRequest or E.GroupEditing.request or InCombatLockdown()
        or EPSILON_EDIT_MODE_MULTIBUSY==1 or E.DockState.Snapshot().busy or (E.DockAppearance and (E.DockAppearance.pending or E.DockAppearance.batch)) then
        return false,"Finish the current edit first."
    end
    local pending=pendingCheck(E.Session)
    if pending then for _,m in ipairs(c.members) do if pending(m.spawn) then return false,"Wait for the pending edits." end end end
    return true
end
-- An action that something passing holds up (an object still loading, a read or an edit still
-- saving) waits for it, up to this many seconds, instead of refusing. What the player holds (a
-- drag, a carried or placed object, combat) still refuses at once, and a selection that changes
-- meanwhile drops the action without a word. One action waits at a time; a newer one replaces it.
A.WaitLimit=5
local function playerHolds()
    local state=E.DockState.Snapshot()
    return InCombatLockdown() or EPSILON_EDIT_MODE_DRAGGING==1 or state.carrying or state.placing or false
end
function A.WhenReady(c,run,ready)
    ready=ready or A.Ready
    local ok,why=ready(c)
    if ok then A.waiting=nil;run();return true end
    if not A.Current(c) or playerHolds() then return warn(why) end
    A.waiting={capture=c,run=run,ready=ready,deadline=now()+A.WaitLimit}
    return true
end
function A.PumpWaiting()
    local w=A.waiting
    if not w then return end
    if not A.Current(w.capture) then A.waiting=nil;return end
    local ok,why=w.ready(w.capture)
    if ok then A.waiting=nil;w.run();return end
    if playerHolds() or now()>w.deadline then A.waiting=nil;warn(why) end
end
-- Group reads the Inspector made, by leader, for A.CacheSeconds: at most four, and of a group of
-- more than A.CachedRecords members only its count (a whole roster of a large group is tens of MiB
-- and is read again when an action needs it). An entry past its time goes when next looked at or
-- when a read is stored.
A.CacheSeconds,A.CachedRecords=55,1024
local function cached(id)
    local item=A.cache[id]
    if not item then return end
    if item.context~=E.GetOperationContext() or item.world~=(E.Session and E.Session.world) or now()-item.time>=A.CacheSeconds then
        A.cache[id]=nil;return
    end
    return item
end
local function remember(id,snapshot,context,world)
    for key in pairs(A.cache) do cached(key) end
    local count,oldest,age=0,nil,math.huge
    for k,v in pairs(A.cache) do count=count+1;if v.time<age then oldest,age=k,v.time end end
    if count>=4 and not A.cache[id] then A.cache[oldest]=nil end
    local records=snapshot.records
    A.cache[id]={snapshot=#records<=A.CachedRecords and snapshot or nil,count=#records,time=now(),context=context,world=world}
end
function A.KnownGroup(id,c)
    local t=c and c.target
    local snapshot=t and t.isGroup and t.spawn==id and t.serviceSnapshot
    if snapshot and snapshot.group==id and snapshot.records and #snapshot.records>0 then return snapshot end
    local item=cached(id)
    return item and item.snapshot
end
-- How many loaded members a group has, as far as the Inspector knows without reading it: a held
-- read's, or the count kept of a large one.
function A.KnownCount(id,c)
    local known=A.KnownGroup(id,c)
    if known then return #known.records end
    local item=cached(id)
    return item and item.count
end
function A.DisplayGroup(target)
    if E.ObjectEditing.GroupDisplay then return E.ObjectEditing.GroupDisplay(target) end
    return target and A.KnownGroup(target.spawn,{target=target})
end
function A.Groups(c)
    -- A capture's grouping does not change; only the group totals learned since are refreshed.
    local memo=c and c.groupsMemo
    if memo then
        for _,g in ipairs(memo.groups) do g.total=A.KnownCount(g.id,c) end
        return memo.groups,memo.ungrouped
    end
    local groups,ungrouped,by={},{},{}
    for _,m in ipairs(c and c.members or {}) do
        local id=groupId(m.record)
        if id then
            local g=by[id]
            if not g then g={id=id,members={}};groups[#groups+1]=g;by[id]=g end
            g.members[#g.members+1]=m
        else ungrouped[#ungrouped+1]=m end
    end
    for _,g in ipairs(groups) do g.total=A.KnownCount(g.id,c) end
    if c then c.groupsMemo={groups=groups,ungrouped=ungrouped} end
    return groups,ungrouped
end
-- A quiet caller (a background refresh) is not told when its selection changed meanwhile.
function A.ReadGroup(id,c,callback,force,quiet)
    if not A.Current(c) or (c.isGroup and c.target.groupRetired) then return false end
    local known=not force and A.KnownGroup(id,c)
    if known then callback(known);return true end
    local key=c.context..":"..c.world..":"..id
    local pending=A.queries[key]
    if pending then pending[#pending+1]={capture=c,callback=callback,quiet=quiet};return true end
    pending={{capture=c,callback=callback,quiet=quiet}};A.queries[key]=pending
    E.ObjectEditing.Query({group=id},function(snapshot,status,why)
        if A.queries[key]~=pending then return end
        A.queries[key]=nil
        -- Each waiter is judged by its own capture, not by the first caller's.
        local current,stale={},false
        for _,waiter in ipairs(pending) do
            if A.Current(waiter.capture) then current[#current+1]=waiter
            elseif not waiter.quiet then stale=true end
        end
        if status=="confirmed" and snapshot and #current>0 then
            -- Retain at most four enumerations, matching the service snapshot budget.
            remember(id,snapshot,c.context,c.world)
            for _,waiter in ipairs(current) do
                local w=waiter.capture
                if w.isGroup and w.leader==id then w.target.serviceSnapshot=snapshot end
            end
            -- Through the session's bounded observation path, never straight into its cache.
            E.ObjectEditing.ObserveAll(snapshot.records)
            for _,waiter in ipairs(current) do waiter.callback(snapshot) end
            if stale then warn("The selection changed before the group was read. Try again.") end
        elseif #current>0 then warn(why or "Couldn't load this group. Try again.")
        elseif stale then warn("The selection changed before the group was read. Try again.") end
    end)
    return true
end
function A.InvalidateGroups()
    A.cache={};A.queries={}
    local s=E.Session
    for _,t in pairs(s and s.targets or {}) do
        if t.isGroup then t.serviceSnapshot=nil;t.previewSnapshot=nil;t.groupDisplaySnapshot=nil;t.groupQuery=nil end
    end
    if E.ObjectEditing.ClearGroupDisplay then E.ObjectEditing.ClearGroupDisplay() end
end
-- Selection is published on the next native pump. Add one member per observed
-- revision, rather than passing an already stale revision to the second call.
local function rememberIdentity(record,context,world)
    if E.IdentityCache and E.IdentityCache.Store and record.context==context then
        E.IdentityCache.Store(record.guid,record.spawn,context,world)
    end
end
function A.Adopt(records,c)
    if not A.Current(c) or #records<1 or #records>selectionLimit() then return false end
    return A.BeginAdoption(records,c)
end
function A.BeginAdoption(records,c,callback)
    if A.adoption or not E.ContextMatches(c.context) or E.Session.world~=c.world or #records<1 or #records>selectionLimit()
        or (tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0)~=c.revision then return false end
    -- The authoritative roster/copy reply supplies every identity before the
    -- incremental native selection publishes new intents.
    for _,record in ipairs(records) do rememberIdentity(record,c.context,c.world) end
    A.adoption={records=records,context=c.context,world=c.world,revision=c.revision,index=1,deadline=now()+(callback and 60 or 10),callback=callback}
    A.PumpAdoption()
    return true
end
local function finishAdoption(a,success)
    if A.adoption~=a then return end
    A.adoption=nil
    if a.callback then a.callback(success) end
end
function A.PumpAdoption()
    local a=A.adoption
    if not a then return end
    if not E.ContextMatches(a.context) or E.Session.world~=a.world then finishAdoption(a,false);return end
    if now()>a.deadline then finishAdoption(a,false);warn("Those objects aren't ready to select yet. Try again in a moment.");return end
    local revision=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0
    if a.waiting then
        if revision==a.revision then return end
        local count=tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0
        local last=a.index+(a.batch or 1)-1
        if count~=last then finishAdoption(a,false);return end
        -- The runtime applied this step against the roster checked before it, so the members it
        -- added are the ones to check; a roster changed by anything else moves or drops them.
        for i=a.batch and a.index or 1,count do
            local t=E.Session.targets[tonumber(_G["EPSILON_EDIT_MODE_MULTI"..i.."_GEN"])]
            local r=a.records[i]
            -- The native roster can arrive before its generation's identity.
            -- Wait for missing data, but revoke a proven different selection.
            if t and (t.interrupted or t.rejected or t.isGroup or
                (t.world and t.world~=a.world) or (t.context and t.context~=a.context) or
                (t.guid and not R.SameGuid(t.guid,r.guid)) or (t.spawn and t.spawn~=r.spawn)) then
                finishAdoption(a,false);return
            end
            if not t or not t.guid or not t.spawn then return end
        end
        a.index=last+1;a.revision=revision;a.waiting=nil;a.batch=nil
        -- The bound is for a stall, not for the whole roster: members are added a roster
        -- update at a time, so each step that arrives renews it and a large group can finish.
        a.deadline=now()+(a.callback and 60 or 10)
        if a.index>#a.records then finishAdoption(a,true);return end
    elseif revision~=a.revision then finishAdoption(a,false);return end
    -- Identity/readback and queued native events can remain busy after roster
    -- publication. Keep the owned sequence pending without bypassing that guard.
    if E.LayoutsRuntime.ReadyToChange and not E.LayoutsRuntime.ReadyToChange() then return end
    -- Copy replies can precede the client objects becoming resident. Retry this
    -- local cache store when that member is ready; no server query is needed.
    -- A runtime that takes a packed list adds up to 2,048 members per roster update.
    local runtime=E.LayoutsRuntime
    local size=runtime.SelectionMany and runtime.Has and runtime.Has(32768) and math.min(2048,#a.records-a.index+1) or 1
    local guids={}
    for i=a.index,a.index+size-1 do rememberIdentity(a.records[i],a.context,a.world);guids[#guids+1]=a.records[i].guid end
    local ok,why
    if size>1 then ok,why=runtime.SelectionMany(a.index==1 and "set" or "add",guids)
    else ok,why=runtime.Selection(a.index==1 and "set" or "add",guids[1]) end
    if ok then a.waiting=true;a.batch=size>1 and size or nil
    elseif why~="unavailable" and why~="unloaded" and why~="busy" and why~="capacity-or-pending" then
        finishAdoption(a,false);warn(why)
    end
end
-- One key per client incarnation.
local function guidKey(guid)
    if type(guid)~="table" or #guid~=4 then return end
    return table.concat(guid,":")
end
-- The published roster as a set of keys, and its size; nil while a member has no client identity
-- yet. A selection with no published roster is its foreground object, or nothing.
local function rosterKeys()
    local s=E.Session
    if not s or not s.targets then return end
    local keys,count={},tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0
    if count<1 then
        if (s.foreground or 0)==0 then return keys,0 end
        local t=s.targets[s.foreground]
        local key=t and guidKey(t.guid)
        if not key then return end
        keys[key]=true;return keys,1
    end
    for i=1,count do
        local t=s.targets[tonumber(_G[generationKey[i]])]
        local key=t and guidKey(t.guid)
        if not key then return end
        keys[key]=true
    end
    return keys,count
end
local changedReason="The selection changed. Try again."
local unavailableReason="Those objects aren't ready to select yet. Try again in a moment."
local partReason="Some of these objects are not loaded nearby, so none were added."
-- "N of <whose> are not loaded nearby": the objects a partial add left out.
local function notLoaded(count,whose)
    return count==1 and ("1 of "..whose.." is not loaded nearby, so it was not selected.")
        or (count.." of "..whose.." are not loaded nearby, so they were not selected.")
end
-- What a caller with no callback of its own is told when the selection step ends.
local function report(ok,result)
    if not ok then
        if not result.changed then warn(result.reason) end
    elseif result.unloaded>0 and E.Feedback then E.Feedback.Info(notLoaded(result.unloaded,"these objects")) end
end
local function chunks(list,size)
    local batches={}
    for i=1,#list,size do
        local batch={}
        for n=i,math.min(#list,i+size-1) do batch[#batch+1]=list[n] end
        batches[#batches+1]=batch
    end
    return batches
end
-- Whether the client holds the object now, by the runtime's own check; true when the runtime can't
-- say, so its selection call decides instead.
local function resident(world,guid)
    local check=_G.EpsilonEditMode_ObjectResident
    if type(check)~="function" or tonumber(_G.EPSILON_EDIT_MODE_BRIDGEWORLD)~=world then return true end
    local ok,answer=pcall(check,world,unpack(guid))
    return not ok or answer==nil or tonumber(answer)==1
end
-- Added objects join with "include", which leaves the gizmo on the object it is on.
local function addOp()
    return "include"
end
-- Adds the objects of records (each with its guid and spawn) to the selection, keeping what it
-- holds; objects already selected are skipped, and the first step adds, never replaces. All or
-- nothing: a set that would pass the selection limit adds nothing, and when any object isn't
-- loaded the objects that already joined leave again and nothing is added. options.partial
-- leaves objects that aren't loaded out and adds the rest instead. Objects the client doesn't hold
-- are found before the first step: a partial add counts them out at once, so the rest join in one
-- step, and any other add refuses before anything joins. c, when given, names objects
-- that must still be selected (the guids of its members), in its context and world; a capture
-- (one with a revision) must also still be current. options.replace makes the objects replace
-- the selection instead, a saved group's too, and is always partial; options.valid() must then
-- hold until they do.
-- callback(ok,result) runs once the step ends: result.added counts the objects that joined,
-- result.unloaded those a partial add left out, result.reason says why when ok is false, and
-- result.changed is true when the selection changed meanwhile. With no callback the helper says
-- itself what went wrong (nothing when the selection changed) and what was left out.
-- Returns true when the step started (it may already have ended). Otherwise it returns false and
-- the reason, says nothing itself, and calls callback(false,result) when there is one.
function A.AddToSelection(records,c,callback,options)
    options=options or {}
    local replace=options.replace or false
    local function refuse(reason,changed)
        if callback then callback(false,{added=0,unloaded=0,reason=reason,changed=changed or nil}) end
        return false,reason
    end
    local s,runtime=E.Session,E.LayoutsRuntime
    if not s or not runtime or not E.RuntimeRunning() then
        return refuse(E.RuntimeMissingText())
    end
    if A.selection or A.adoption then return refuse("Wait for the current selection to finish.") end
    local context=E.GetOperationContext()
    if c and (c.context~=context or c.world~=s.world or (c.revision~=nil and not A.Current(c))) then
        return refuse(changedReason,true)
    end
    local keys,count=rosterKeys()
    if not keys then return refuse("Wait for the selection to finish loading.") end
    local kept={}
    if c and not replace then
        for _,m in ipairs(c.members or {}) do
            local key=guidKey(m.guid)
            if not key or not keys[key] then return refuse(changedReason,true) end
            kept[key]=true
        end
    end
    if replace then keys,count={},0 end
    local partial=options.partial or replace
    local limit=selectionLimit()
    local function tooMany(n) return refuse(("That would select %d objects, more than your limit of %d. Nothing was added."):format(n,limit)) end
    -- The objects not selected yet, before asking the runtime about each: a set that would pass the
    -- limit even with every object loaded is refused without checking any of them. A partial add
    -- leaves objects that aren't loaded out, so it checks them, but stops once it is over the limit.
    local fresh,seen={},{}
    for _,r in ipairs(records or {}) do
        local key=type(r)=="table" and guidKey(r.guid)
        if key and not seen[key] and not keys[key] then seen[key]=true;fresh[#fresh+1]=r end
    end
    if not partial and count+#fresh>limit then return tooMany(count+#fresh) end
    local list,unloaded={},0
    for _,r in ipairs(fresh) do
        -- Halving lists round an object the client doesn't hold took a step per piece, and
        -- each step moved the gizmo, so such objects are left out here instead.
        if resident(s.world,r.guid) then
            list[#list+1]=r
            if count+#list>limit then return tooMany(count+#fresh-unloaded) end
        elseif partial then unloaded=unloaded+1
        else return refuse(partReason) end
    end
    if #list==0 then
        if callback then callback(true,{added=0,unloaded=unloaded}) else report(true,{added=0,unloaded=unloaded}) end
        return true
    end
    for _,r in ipairs(list) do rememberIdentity(r,context,s.world) end
    local size=runtime.SelectionMany and runtime.Has(32768) and 2048 or 1
    A.selection={batches=chunks(list,size),size=size,kept=kept,joined={},context=context,world=s.world,
        replace=replace,partial=partial,valid=options.valid,callback=callback or report,
        added=0,unloaded=unloaded,deadline=now()+10,queued=options.queued or nil}
    A.PumpSelection()
    return true
end
-- The runtime takes a list only when every object in it is loaded, and offers an object for
-- selection only once it has seen it. A partial add halves a list it refuses for an unloaded
-- object until that object stands alone and is left out; a list it keeps saying is unavailable
-- is halved after these many seconds (the first time, then each half). An add that isn't
-- partial gives up there instead.
A.UnavailableWait,A.SplitWait=2,.5
local function halve(j,batch)
    local half=math.ceil(#batch/2);local first,second={},{}
    for i,r in ipairs(batch) do if i<=half then first[#first+1]=r else second[#second+1]=r end end
    table.insert(j.batches,1,second);table.insert(j.batches,1,first)
end
-- The objects that joined (and those of a step not yet seen to land) leave the selection again,
-- in steps like the ones that added them. False when none joined.
local function rollBack(j,reason)
    local list={}
    for _,r in ipairs(j.joined) do list[#list+1]=r;j.kept[guidKey(r.guid)]=nil end
    for _,r in ipairs(j.waiting or {}) do list[#list+1]=r;j.kept[guidKey(r.guid)]=nil end
    j.reason,j.waiting,j.joined,j.added=reason,nil,{},0
    if #list==0 then return false end
    j.batches,j.removing,j.stuck,j.halved,j.deadline=chunks(list,j.size),true,nil,nil,now()+10
    return true
end
function A.PumpSelection()
    local j=A.selection
    if not j then return end
    local s,runtime=E.Session,E.LayoutsRuntime
    local function finish(ok,reason,changed)
        if A.selection~=j then return end
        A.selection=nil
        j.callback(ok,{added=j.added,unloaded=j.unloaded,reason=reason,changed=changed or nil})
    end
    -- A step that can't go on undoes what joined first, unless the add is partial.
    local function fail(reason)
        if j.removing then return finish(false,j.reason) end
        if not j.partial and rollBack(j,reason) then return end
        return finish(false,reason)
    end
    if not s or not E.ContextMatches(j.context) or s.world~=j.world then return finish(false,changedReason,true) end
    local time=now()
    local keys=rosterKeys()
    if j.waiting then
        if not keys or (tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0)==j.revision then
            if time>j.deadline then return fail(unavailableReason) end
            return
        end
        if not j.removing then
            for _,r in ipairs(j.waiting) do
                local key=guidKey(r.guid)
                if keys[key] then j.added=j.added+1;j.kept[key]=true;j.joined[#j.joined+1]=r end
            end
        end
        -- Each step that lands renews the bound, so a large group can take longer in total.
        j.waiting,j.replace,j.deadline=nil,false,time+10
    end
    if not keys then
        if time>j.deadline then return fail(unavailableReason) end
        return
    end
    if j.replace and j.valid and not j.valid() then return finish(false,changedReason,true) end
    for key in pairs(j.kept) do if not keys[key] then return finish(false,changedReason,true) end end
    if runtime.ReadyToChange and not runtime.ReadyToChange() then
        if time>j.deadline then return fail(unavailableReason) end
        return
    end
    for _=1,16 do
        local batch=j.batches[1]
        if not batch then
            if j.removing then return finish(false,j.reason) end
            return finish(true)
        end
        local fresh,guids={},{}
        for _,r in ipairs(batch) do
            local present=keys[guidKey(r.guid)] or false
            if j.removing and present or not j.removing and (j.replace or not present) then
                fresh[#fresh+1]=r;guids[#guids+1]=r.guid
            end
        end
        if #fresh==0 then table.remove(j.batches,1);j.stuck=nil
        else
            local op=j.removing and "remove" or j.replace and "set" or addOp()
            -- The roster this step changes; the runtime publishes the next one on a later pump.
            local revision=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0
            local ok,why
            if #guids>1 then ok,why=runtime.SelectionMany(op,guids) else ok,why=runtime.Selection(op,guids[1]) end
            if ok then
                table.remove(j.batches,1);j.stuck=nil
                j.waiting,j.revision=fresh,revision
                return
            end
            if why=="unavailable" then j.stuck=j.stuck or time else j.stuck=nil end
            local missing=why=="unloaded" or (j.stuck and time-j.stuck>=(j.halved and A.SplitWait or A.UnavailableWait))
            if missing and not j.partial and not j.removing then return fail(partReason) end
            if missing then
                table.remove(j.batches,1);j.stuck=nil;j.deadline=time+10
                if #fresh>1 then j.halved=true;halve(j,fresh) elseif not j.removing then j.unloaded=j.unloaded+1 end
            elseif why=="unavailable" or why=="busy" or why=="capacity-or-pending" or why=="stale" then
                if time>j.deadline then return fail(unavailableReason) end
                return
            else return fail(why) end
        end
    end
end
-- Shift-click on another object while a saved group is selected. A saved group can't share the
-- runtime's selection, so the runtime selects the clicked object alone. The group's loaded
-- members then join it (in one step, the gizmo staying on the clicked object where the runtime
-- allows), so the selection holds the group and the object, and the Inspector's
-- Add to group adds the object. Shift counts as the click's when it was down this many seconds
-- or less before the selection changed.
A.ShiftWindow=.35
local watch={}
-- A group's records: those already read, or a fresh read. room: how many objects the selection can
-- take; a group known to have more is refused without reading it.
local function groupRecords(group,room,callback)
    local known=A.KnownGroup(group.spawn,{target=group})
    if known then callback(known.records);return end
    local count=A.KnownCount(group.spawn,{target=group})
    if count and count>room then
        warn(("That would select %d objects, more than your limit of %d. Nothing was added."):format(count+selectionLimit()-room,selectionLimit()))
        return
    end
    E.ObjectEditing.Query({group=group.spawn},function(snapshot,status,why)
        if status=="confirmed" and snapshot and snapshot.records and #snapshot.records>0 then
            E.ObjectEditing.ObserveAll(snapshot.records)
            callback(snapshot.records)
        elseif status~="cancelled" then warn(why or "Couldn't load this group. Try again.") end
    end)
end
-- Whether the selection may change on its own now: not while the player carries or places an
-- object, nor while another selection or group step is under way. queued: a Shift+Alt-click's
-- group waits its turn (A.groupAdds), so an earlier click's group still joining doesn't hold it.
local function selectionFree(queued)
    local state=E.DockState.Snapshot()
    local step=A.selection and not (queued and A.selection.queued)
    return not (state.carrying or state.placing or step or A.adoption or E.GroupEditing.request
        or (E.DockInspector and E.DockInspector.groupRequest) or (E.Clipboard and E.Clipboard.paste)
        or (E.HasPendingAdoption and E.HasPendingAdoption()))
end
function A.ExpandGroup(group,t)
    local s,runtime=E.Session,E.LayoutsRuntime
    if not s or not group or not t or not group.isGroup or t.isGroup or t.interrupted or t.rejected
        or group.groupRetired or group.generation==t.generation or not guidKey(t.guid) then return false end
    if not E.ContextMatches(group.context) or not E.ContextMatches(t.context) or group.world~=s.world
        or (t.world and t.world~=s.world) then return false end
    if not runtime or not runtime.Behavior or runtime.Behavior()~="select" or not selectionFree() then return false end
    local keep={context=E.GetOperationContext(),world=s.world,members={{guid={unpack(t.guid)}}}}
    groupRecords(group,selectionLimit()-1,function(records)
        A.AddToSelection(records,keep,function(ok,result)
            if not ok then
                if not result.changed then warn(result.reason) end
            elseif result.unloaded>0 and E.Feedback then E.Feedback.Info(notLoaded(result.unloaded,"the group's members")) end
        end,{partial=true})
    end)
    return true
end
-- Alt-click on an object in a saved group selects the whole group. The runtime selects the
-- clicked object as for any click; once its details are read, its group replaces it, as the
-- Inspector's Select group does (A.PumpAltClick). Alt counts as the click's within A.ShiftWindow,
-- as Shift does. Only in Select, inside Edit Mode, and not while a Box or Lasso key is held:
-- there the click is the shape's, and Alt takes objects out of it.
-- "Alt" here is the Select group click key (selectGroupClick), Alt unless changed in the key
-- settings. With no key it is never held. With Shift as well, the runtime adds the clicked object
-- to the selection, and its group joins it there (A.PumpAltClick).
-- In Grab, where a runtime that reads the key (EPSILON_EDIT_MODE_GRABGROUPCLICK) selects the clicked
-- object instead of picking it up, the group is selected and picked up. Shift
-- changes nothing there.
local function groupClickHeld()
    local key=E.GetBinding and E.GetBinding("selectGroupClick")
    if type(key)~="string" or key=="" then return false end
    if key=="ALT" then return IsAltKeyDown() and true or false end
    if key=="CTRL" then return IsControlKeyDown() and true or false end
    if E.IsKeyboardInputProtected and E.IsKeyboardInputProtected() then return false end
    return IsKeyDown and IsKeyDown(key) and true or false
end
local SHAPE_KEYS={"boxSelect","lasso"}
local function shapeKeyHeld()
    if not E.GetBinding or not IsKeyDown then return false end
    for _,id in ipairs(SHAPE_KEYS) do
        local key=E.GetBinding(id)
        if type(key)=="string" and key~="" and IsKeyDown(key) then return true end
    end
    return false
end
-- The runtime's foreground, as it published it. It publishes its count in the same step, but the
-- session takes the foreground on its own poll, which can come after this file's update in a
-- frame: read off the session, the count before a click could already be the click's own, and the
-- click's group then joined only at the next click.
local function publishedForeground(s)
    return tonumber(EPSILON_EDIT_MODE_FOREGROUNDGEN) or s.foreground or 0
end
-- How many objects are selected: the published roster, or the foreground object alone.
local function selectedCount(s)
    local count=tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0
    if count<1 then count=publishedForeground(s)~=0 and 1 or 0 end
    return count
end
-- The click mode an Alt-click acts in now ("select" or "grab"), or nil. queued: a Shift+Alt-click
-- (selectionFree).
local function altClickMode(queued)
    local runtime=E.LayoutsRuntime
    local behavior=runtime and runtime.Behavior and runtime.Behavior()
    if behavior~="select" and not (behavior=="grab" and EPSILON_EDIT_MODE_GRABGROUPCLICK==1) then return end
    if E.IsEditMode and not E.IsEditMode() then return end
    return selectionFree(queued and behavior=="select") and behavior or nil
end
-- Shift with the Alt-click: the runtime added the clicked object, and once its details are read its
-- group joins the selection (A.AddClickedGroup). Only the clicked object's details are waited for,
-- and they are asked for at the click (readClicked), not after the other selected objects' (right
-- after a large group joined, the first Shift+Alt-click often added only the
-- object). Each click's group joins in turn (A.groupAdds): a click while an earlier one still waits
-- doesn't replace it. With nothing else selected the group is selected, as for a click without
-- Shift. A click that took the object out (it was selected already), an object in no group, a group
-- an earlier click just added and the group a selected group's members just brought in leave it as
-- it is. Details that never come are said, once.
A.GroupAddWait=15
local function clickedRecord(t,s)
    local r=t and t.spawn and s.observations and s.observations[t.spawn]
    if r and not r.cached and r.spawn==t.spawn and R.SameGuid(r.guid,t.guid) then return r end
end
-- The clicked object's own read, by its GUID (so also before the session has bound it). The
-- session reads the other selected objects as well, and a large group that just joined can keep
-- those reads going for many seconds. The object service asks again itself after Busy; a full
-- request queue or a lost answer is asked again here.
local retryRead={["queue-full"]=true,timeout=true,["transport-unavailable"]=true}
local function readClicked(pending)
    local editing,t=E.ObjectEditing,pending.target
    if pending.read or pending.record or now()<(pending.readAt or 0) or not (editing.Ready and editing.Ready())
        or not guidKey(t.guid) then return end
    pending.read=true
    local guid=t.guid
    editing.Query({targets={{guid={guid[1],guid[2],guid[3],guid[4]}}}},function(snapshot,status,reason)
        local r=status=="confirmed" and snapshot and snapshot.records and snapshot.records[1]
        if r and R.SameGuid(r.guid,t.guid) and E.ContextMatches(r.context) then
            pending.record=r
            if editing.Publish then editing.Publish(r) end
        elseif status~="confirmed" and retryRead[reason] then
            pending.read,pending.readAt=nil,now()+.5
        end
    end)
end
function A.WatchSelection()
    local s=E.Session
    if not s or not s.targets then return end
    local time=now()
    if IsShiftKeyDown and IsShiftKeyDown() then watch.shiftAt=time end
    if groupClickHeld() then watch.altAt=time end
    -- The click is seen as the runtime publishes it, beside the count it published with it
    -- (publishedForeground); the session's foreground follows on its own poll.
    local published=publishedForeground(s)
    if published~=watch.published then
        watch.published=published
        watch.shifted=watch.shiftAt~=nil and watch.shiftAt>=time-A.ShiftWindow
        watch.alted=watch.altAt~=nil and watch.altAt>=time-A.ShiftWindow and not shapeKeyHeld()
        -- The count before this click: a Shift-click on a selected object takes it out, and the
        -- runtime then brings another selected object forward.
        watch.before=watch.count or 0
    end
    watch.count=selectedCount(s)
    local foreground=s.foreground or 0
    if foreground~=published then return end
    local t=foreground~=0 and s.targets[foreground] or nil
    -- A new generation's target can follow it by a poll; the group is remembered meanwhile.
    if foreground~=0 and not t then return end
    local isGroup=t and t.isGroup==true or false
    if t==watch.target and isGroup==watch.isGroup then return end
    watch.target,watch.isGroup=t,isGroup
    -- A newer selection replaces an Alt-click still waiting for its object's details. The groups of
    -- earlier Shift+Alt-clicks still to join (A.groupAdds) wait on through later Shift-clicks and a
    -- selected group's members joining the clicked object (A.ExpandGroup); any other selection
    -- drops them.
    A.altClick=nil
    if not (watch.shifted or A.selection) then A.groupAdds=nil end
    local mode=t and not isGroup and watch.alted and altClickMode(watch.shifted)
    if mode=="grab" then
        A.altClick={target=t,deadline=time+A.WaitLimit,grab=true}
    elseif mode and watch.shifted then
        local expanding=watch.group and not watch.group.interrupted and watch.group.spawn
        local adds=A.groupAdds or {joined={}}
        local last=adds[#adds]
        if last and last.target.generation==t.generation then adds[#adds]=nil end
        local pending={target=t,before=watch.before,expanding=expanding and tostring(expanding) or nil,
            deadline=time+A.GroupAddWait}
        adds[#adds+1]=pending;A.groupAdds=adds
        readClicked(pending)
    elseif mode then
        A.altClick={target=t,deadline=time+A.WaitLimit}
    end
    local group=watch.group
    if isGroup then watch.group=t;return end
    watch.group=nil
    if not group or not t or group.interrupted or not watch.shifted then return end
    A.ExpandGroup(group,t)
end
-- Whether a clicked object's group is still being read to join (A.AddClickedGroup). The selection
-- step that follows holds A.selection.
local function clickedGroupJoining()
    local run=A.addGroupsRun
    return run and run.clicked and not run.done and now()-run.at<A.GroupAddWait or false
end
-- The group of the first click whose details are in: "done" once its group joins or there is none
-- to add, "details" while they are still on the way, "busy" while the selection is changing (an
-- earlier click's group joining, say). It then waits up to A.GroupAddWait longer.
local function addGroup(pending,s,state,count,adds)
    local r=pending.added and (clickedRecord(pending.target,s) or pending.record)
    if not r then
        if now()<=pending.deadline then return "details" end
        adds.late=adds.late or pending.added
        return "done"
    end
    local c=selectionFree() and not clickedGroupJoining() and (count>1 or A.Capture(state))
    if not c then return now()>pending.deadline+A.GroupAddWait and "done" or "busy" end
    local id=groupId(r)
    if not id or id==pending.expanding or adds.joined[id] then return "done" end
    adds.joined[id]=true
    if count<=1 then A.SelectGroup(id,c) else A.AddClickedGroup(id,pending.target) end
    return "done"
end
local function pumpGroupAdds(adds)
    local s,runtime=E.Session,E.LayoutsRuntime
    local behavior=runtime and runtime.Behavior and runtime.Behavior()
    if not s or behavior~="select" then A.groupAdds=nil;return end
    local state,count=E.DockState.Snapshot(),selectedCount(s)
    -- Each click's count is checked as it comes: a click that took its object out is dropped.
    for i=#adds,1,-1 do
        local pending=adds[i]
        if not pending.added and count<pending.before then table.remove(adds,i)
        else
            pending.added=pending.added or count>pending.before or nil
            readClicked(pending)
        end
    end
    local i=1
    while adds[i] do
        local step=addGroup(adds[i],s,state,count,adds)
        if step=="done" then table.remove(adds,i) elseif step=="busy" then break else i=i+1 end
    end
    if adds.late then
        adds.late=nil
        warn("Couldn't read the clicked object in time, so its group wasn't added. Try again.")
    end
    if not adds[1] and A.groupAdds==adds then A.groupAdds=nil end
end
-- The Alt-clicked object's group, once its details are read. An object in no group stays
-- selected without a word. Another selection, a multi-selection or another click mode drops it,
-- and so do details that never come. In Grab the group is picked up as it is selected (Select
-- group's carry, as a blueprint's Spawn with Grab does), and an object in no group is picked up
-- on its own, as a Grab click picks it up.
function A.PumpAltClick()
    if A.groupAdds then pumpGroupAdds(A.groupAdds) end
    local pending=A.altClick
    if not pending then return end
    local s,runtime=E.Session,E.LayoutsRuntime
    local state=E.DockState.Snapshot()
    local behavior=runtime and runtime.Behavior and runtime.Behavior()
    if not s or behavior~=(pending.grab and "grab" or "select") then A.altClick=nil;return end
    if s.targets[s.foreground]~=pending.target or (tonumber(state.multiCount) or 0)>1 then A.altClick=nil;return end
    local c=state.target==pending.target and A.Capture(state)
    if not c then
        if now()>pending.deadline then A.altClick=nil end
        return
    end
    A.altClick=nil
    local groups=A.Groups(c)
    if pending.grab and #groups==0 then return E.SelectionClipboard.Grab() end
    if #groups==1 then A.SelectGroup(groups[1].id,c,pending.grab) end
end
-- A Shift or Alt box or lasso can't change a selected saved group. Its loaded members replace it
-- instead, so the same shape drawn again adds to them or takes from them.
function A.SplitGroupForShape()
    local group=E.GroupEditing and E.GroupEditing.Current()
    local s=E.Session
    if not group or not s or group.groupRetired or not E.ContextMatches(group.context) or group.world~=s.world then return false end
    if E.DockState.Snapshot().busy or not selectionFree() then return false end
    groupRecords(group,selectionLimit(),function(records)
        A.AddToSelection(records,nil,function(ok,result)
            if not ok then
                if not result.changed then warn(result.reason) end
                return
            end
            local text="The group's members are now selected on their own. Draw the selection again to add or remove objects."
            if result.unloaded>0 then text=text.." "..notLoaded(result.unloaded,"the group's members") end
            if E.Feedback then E.Feedback.Info(text) end
        end,{replace=true,partial=true,valid=function() return E.GroupEditing.Current()==group end})
    end)
    return true
end
-- Replacing a multi-selection with its group also waits for every member's edits and deletions.
local function replaceReady(c)
    local ok,why=A.Ready(c)
    local groups=E.GroupEditing
    if ok and groups.ReplacementReady and not groups.ReplacementReady() then
        return false,"Finish the current selection's edits or deletion before selecting the group."
    end
    return ok,why
end
function A.SelectGroup(id,c,carry)
    -- A single member uses the existing group-selection handshake. The replacement
    -- lease is only needed when explicitly replacing a multi-selection roster.
    local options=c.multiple and {replaceSelection=true,valid=function() return A.Current(c) end} or nil
    -- carry: the group is picked up once selected, Grab staying on (GroupEditing.Select).
    if carry then options=options or {};options.carry=true end
    return A.WhenReady(c,function() E.GroupEditing.Select(true,id,false,options) end,c.multiple and replaceReady or nil)
end
function A.SelectMember(r,c,remove)
    if not A.Current(c) then return false end
    local ok,why=E.LayoutsRuntime.Selection(remove and "remove" or "set",r.guid)
    if not ok then warn(why) end;return ok
end
local function mutation(c,query,options,callback,membership,history)
    local ok,why=A.Ready(c);if not ok then return warn(why) end
    ok,why=A.Allowed(options.action,query.group~=nil);if not ok then return warn(why) end
    local marker={priorBusy=EPSILON_EDIT_MODE_MULTIBUSY or 0};A.busy=marker;EPSILON_EDIT_MODE_MULTIBUSY=1
    local validate=options.validate
    options.validate=function(snapshot)
        return A.busy==marker and A.Current(c) and not InCombatLockdown() and (not validate or validate(snapshot))
    end
    local op,reason=E.ObjectEditing.Edit(query,options,function(tx,status)
        if A.busy~=marker then return end
        if status=="unknown" and tx.finished then
            -- Final: release without assuming the action did or did not happen.
            A.busy=nil;EPSILON_EDIT_MODE_MULTIBUSY=marker.priorBusy or 0
            if membership then
                A.InvalidateGroups();E.History:Invalidate("History cleared because a group membership change could not be confirmed.")
            end
            if history then E.History:Invalidate("History cleared because the server did not confirm the change. Check the objects in the world.") end
            warn("The server did not confirm the action. Check the objects in the world.")
            return
        end
        if status=="unknown" then warn("Still waiting for the server.");return end
        if status~="confirmed" and status~="rejected" and status~="cancelled" then return end
        A.busy=nil;EPSILON_EDIT_MODE_MULTIBUSY=marker.priorBusy or 0
        if status=="confirmed" then
            if membership then A.InvalidateGroups();E.History:Invalidate("History cleared after changing group membership.") end
            -- History belongs to the confirmed edit even if its recreated objects, or a later
            -- user selection, have retired the original capture. It never adopts a selection.
            if callback and (history or A.Current(c)) then callback(tx) end
        else
            if history and (tx.confirmedCount or 0)>0 then E.History:Invalidate("History cleared after a partial change. Check the objects in the world.") end
            local reason=tx.reason
            if options.fields==512 and (tx.statusCode=="BadRequest" or reason=="BadRequest") then
                reason="Collision can only be turned off for generic objects."
            end
            warn(reason or "The server refused the action.")
        end
    end)
    if not op and A.busy==marker then A.busy=nil;EPSILON_EDIT_MODE_MULTIBUSY=marker.priorBusy or 0;warn(reason) end
    return op~=nil
end
-- A promoted member leads the group now, which is selected again under it. A removed member leaves
-- the selected group's held read with nothing else changed, so the group is not read again for it.
function A.MemberAction(action,r,c)
    if action~="GroupPromote" and action~="GroupRemove" then return false end
    if groupId(r)==r.spawn then return warn(A.LeaderReason) end
    local id=groupId(r)
    if not id then return false end
    local known=c.isGroup and A.KnownGroup(c.leader,c)
    return mutation(c,{targets={target(r)}},{action=action,validate=function(s)
        return #s.records==1 and same(s.records[1],r) and groupId(s.records[1])==id
    end},function()
        if action=="GroupRemove" then A.RemovalStep(c,{{record=r,group=id}}) end
        if not c.isGroup then return end
        if action=="GroupPromote" then E.GroupEditing.Select(true,r.spawn);return end
        local t=c.target
        if known and t and not t.interrupted and not t.groupRetired and t.spawn==c.leader then
            local records={}
            for _,m in ipairs(known.records) do if m.spawn~=r.spawn then records[#records+1]=m end end
            t.serviceSnapshot={group=c.leader,records=records,created=now()};t.previewSnapshot=nil
        else A.ReadGroup(c.leader,c,function() end,true,true) end
    end,true)
end
-- The members of a multi-selection that can leave their groups, as {record, group}, those of one
-- group together: every grouped member but a group's leader, which leads it until another member
-- does. Also how many leaders are selected. A capture's grouping does not change, so it is worked
-- out once per capture.
function A.Leaving(c)
    local memo=c and c.leavingMemo
    if memo then return memo.items,memo.leaders end
    local items,leaders={},0
    for _,g in ipairs((A.Groups(c))) do
        for _,m in ipairs(g.members) do
            if m.record.spawn==g.id then leaders=leaders+1
            else items[#items+1]={record=m.record,group=g.id} end
        end
    end
    if c then c.leavingMemo={items=items,leaders=leaders} end
    return items,leaders
end
A.LeadersStay="Group leaders stay in their groups. Make another member the leader first to remove one."
-- Why Remove from group can't take any of the selection out of its group, or nil when it can.
function A.RemoveReason(c)
    local items,leaders=A.Leaving(c)
    if #items>0 then return nil end
    if leaders==1 then return A.LeaderReason end
    if leaders>1 then return "These objects lead their groups. Make other members the leaders first." end
    return "None of the selected objects is in a group."
end
-- Every selected member but a group's leader leaves its group in one request, which waits for an
-- object still loading or an edit still saving. One Undo step puts them all back.
function A.RemoveFromGroups(c)
    local items,leaders=A.Leaving(c)
    if #items==0 then return warn(A.RemoveReason(c)) end
    local targets={}
    for i,item in ipairs(items) do targets[i]=target(item.record) end
    return A.WhenReady(c,function()
        mutation(c,{targets=targets},{action="GroupRemove",validate=function(s)
            if #s.records~=#items then return false end
            for i,item in ipairs(items) do
                local r=s.records[i]
                if not same(r,item.record) or groupId(r)~=item.group then return false end
            end
            return true
        end},function()
            A.RemovalStep(c,items)
            if leaders>0 and E.Feedback then E.Feedback.Info(A.LeadersStay) end
        end,true,true)
    end)
end
-- How a history replay of a group membership change ended. A replay that changed some groups but
-- not all clears the history.
local function replayEnded(done,tx,status,partial)
    if status=="confirmed" then done(true)
    elseif status=="unknown" and tx.finished then
        done(false,"History was cleared because the server did not confirm the change. Check the objects in the world.",false,true)
    elseif status=="unknown" then done(false,"Still waiting for the server.",true)
    elseif status=="rejected" or status=="cancelled" then
        if partial or (tx.confirmedCount or 0)>0 then done(false,"History was cleared because only some of the objects were changed. Check them in the world.",false,true)
        elseif tx.reason=="stale" or tx.reason=="Stale" or tx.reason=="Missing" then done(false,"An object changed outside this history. Select it and make a new edit before retrying.")
        else done(false,plainReason(tx.reason,tx)) end
    end
end
-- One Undo step for objects taken out of their groups (items as A.Leaving lists them). Undo puts
-- each group's objects back under the leader they had, and Redo takes them out again. Every object
-- is named by its spawn, each group's leader just before its objects, so a placement Undo and Redo
-- that gives one a new spawn renames it here too.
function A.RemovalStep(c,items)
    local spawns,runs,objects,by={},{},{},{}
    for _,item in ipairs(items) do
        local run=by[item.group]
        if not run then
            spawns[#spawns+1]=item.group
            run={leader=#spawns,members={}};by[item.group]=run;runs[#runs+1]=run
        end
        spawns[#spawns+1]=item.record.spawn;run.members[#run.members+1]=#spawns
        if #objects<10 then objects[#objects+1]={spawn=item.record.spawn,name=item.record.name} end
    end
    local action={context=c.context,world=c.world,spawns=spawns,guids={},runs=runs,objects=objects,
        objectCount=#items,label="Remove from group"}
    local function edit(targets,options,callback)
        options.historyReplay=true
        local op,why=E.ObjectEditing.Edit({targets=targets},options,function(tx,status)
            if status=="applied" then return end
            -- Whatever the outcome, groups read before it no longer stand.
            A.InvalidateGroups();callback(tx,status)
        end)
        return op,why
    end
    action.undo=function(done)
        local index=0
        local function nextRun()
            index=index+1
            local run=action.runs[index]
            if not run then done(true);return true end
            local leader=action.spawns[run.leader]
            local targets={{spawn=leader}}
            for i,k in ipairs(run.members) do targets[i+1]={spawn=action.spawns[k]} end
            local op,why=edit(targets,{action="GroupAdd",validate=function(s)
                if not s.records or #s.records~=#targets then return false end
                local first=s.records[1]
                -- The group may have ended when its last other object left: its leader then leads a new one.
                if first.spawn~=leader or (groupId(first) and groupId(first)~=leader) then return false end
                for i=2,#targets do
                    local r=s.records[i]
                    if r.spawn~=targets[i].spawn or groupId(r) then return false end
                end
                return true
            end},function(tx,status)
                if status=="confirmed" then nextRun() else replayEnded(done,tx,status,index>1) end
            end)
            if not op then
                if index>1 then done(false,why or "History was cleared because only some of the objects were changed. Check them in the world.",false,true);return true end
                return false,why
            end
            return true
        end
        return nextRun()
    end
    action.redo=function(done)
        local targets,expected={},{}
        for _,run in ipairs(action.runs) do
            local leader=action.spawns[run.leader]
            for _,k in ipairs(run.members) do
                targets[#targets+1]={spawn=action.spawns[k]};expected[#targets]=leader
            end
        end
        local op,why=edit(targets,{action="GroupRemove",validate=function(s)
            if not s.records or #s.records~=#targets then return false end
            for i,r in ipairs(s.records) do
                if r.spawn~=targets[i].spawn or groupId(r)~=expected[i] then return false end
            end
            return true
        end},function(tx,status) replayEnded(done,tx,status,false) end)
        return op~=nil,why
    end
    return E.History:Record(action)
end
-- A group's leader record without reading its members: a read of the leader alone, by spawn, so
-- it names the leader's current incarnation. callback(record) only for a record that leads group id.
function A.ReadLeader(id,c,callback)
    if not A.Current(c) then return false end
    E.ObjectEditing.Query({targets={{spawn=id}}},function(snapshot,status,why)
        if not A.Current(c) or status=="cancelled" then return end
        local r=status=="confirmed" and snapshot and snapshot.records and snapshot.records[1]
        if r and r.spawn==id and r.guid and groupId(r)==id then callback(r)
        elseif r then warn("That object doesn't lead a group. Enter a group leader's GUID.")
        else warn(why or "Couldn't load this group. Try again.") end
    end)
    return true
end
-- Every ungrouped object of the selection joins group id in one request, then the group is
-- selected. Both steps wait for an object still loading or an edit still saving. Only the leader is
-- read: the request names it first.
function A.Add(id,c)
    local _,ungrouped=A.Groups(c);if #ungrouped==0 then return false end
    return A.ReadLeader(id,c,function(leader)
        local members={target(leader)}
        for _,m in ipairs(ungrouped) do members[#members+1]=target(m.record) end
        A.WhenReady(c,function()
            mutation(c,{targets=members},{action="GroupAdd",validate=function(s)
                if #s.records~=#members or groupId(s.records[1])~=id then return false end
                for i=2,#members do if not same(s.records[i],members[i]) or groupId(s.records[i]) then return false end end
                return true
            end},function() A.SelectGroup(id,c) end,true)
        end)
    end)
end
function A.GroupMembers(c,callback)
    if not c or not c.isGroup then return false end
    return A.ReadGroup(c.leader,c,callback,true)
end
local function tooManyMembers(count)
    return ("Select members supports %d objects at most; this group has "):format(selectionLimit())..count.."."
end
-- A group already known to be larger than the selection limit is refused without reading it.
function A.Disband(c)
    c=c or A.Capture()
    local ok,why=A.Ready(c);if not ok then return warn(why) end
    local count=c.isGroup and A.KnownCount(c.leader,c)
    if count and count>selectionLimit() then return warn(tooManyMembers(count)) end
    return A.GroupMembers(c,function(s)
        if #s.records>selectionLimit() then warn(tooManyMembers(#s.records))
        else A.Adopt(s.records,c) end
    end)
end
-- A group's loaded members as just read, leader first. The set route makes them its set with one
-- AddGroup request and takes the read's records where the session holds none.
local function groupTargets(c,s)
    local targets={};for i,r in ipairs(s.records) do targets[i]=target(r) end
    return {targets=targets,setGroup=c.leader,held=s.records}
end
-- Property edits return new incarnations without creating session transform operations.
-- Publish bindings for the captured selection, including background multi-selection members.
-- A later selection is never adopted. A prior chunk may already have rebound the foreground,
-- so compare the retained target generations rather than requiring the old GUID everywhere.
local function followFields(c,records)
    local s=E.Session
    if not c or not records or not s or type(s.Bind)~="function" or not E.ContextMatches(c.context) or s.world~=c.world then return end
    if c.multiple then
        if (tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0)~=#c.members then return end
        for i,m in ipairs(c.members) do if s.targets[tonumber(_G[generationKey[i]])]~=m.target then return end end
    elseif s.targets[s.foreground]~=c.target then return end
    local by={};for _,r in ipairs(records) do if r.context==c.context and r.guid then by[r.spawn]=r end end
    local known=c.isGroup and A.KnownGroup(c.leader,c)
    if s.BeginBatch then s:BeginBatch() end
    for _,m in ipairs(c.members) do
        local t,r=m.target,by[m.spawn]
        if r and not t.interrupted and t.spawn==m.spawn and (R.SameGuid(t.guid,m.guid) or R.SameGuid(t.guid,r.guid)) then
            s:Bind(t,r.spawn,r.guid)
            t.serviceSnapshot=nil;t.previewSnapshot=nil
        end
    end
    if s.EndBatch then s:EndBatch() end
    if known then
        local snapshot={group=c.leader,records={},created=GetTime()}
        for i,r in ipairs(known.records) do snapshot.records[i]=by[r.spawn] or r end
        c.target.groupDisplaySnapshot=snapshot
        remember(c.leader,snapshot,c.context,c.world)
        -- The group's records after the edit, as the edit reported them, stand for the selected
        -- group's read: its preview arms from them, and a move can start from them while the
        -- selection set holds them (ObjectEditing E.HeldGroup), instead of reading the group again.
        local t=c.target
        if c.isGroup and t and not t.interrupted and not t.groupRetired and t.spawn==c.leader and
            snapshot.records[1] and R.SameGuid(snapshot.records[1].guid,t.guid) then
            t.serviceSnapshot=E.ObjectEditing.TagGroupSet and E.ObjectEditing.TagGroupSet(snapshot) or snapshot
        end
    end
end
-- One Undo step for a scalar Patch. Replays follow spawns across recreations, validate the
-- expected value, and restore each member's own original value. Keep arrays indexed like spawns
-- so history's delete/restore remapping can also follow newly restored spawn IDs.
function A.FieldStep(c,records,value,reported,key,field,label)
    local after={}
    for _,r in ipairs(reported or {}) do
        if type(r[key])=="number" then after[r.spawn]=r[key] end
    end
    local spawns,before,now,objects={},{},{},{}
    for _,r in ipairs(records) do
        if type(r[key])~="number" then return end
        local range=after[r.spawn] or value
        -- A member already at this range did not change.
        if range~=r[key] then
            local n=#spawns+1
            spawns[n],before[n],now[n]=r.spawn,r[key],range
            if n<=10 then objects[n]={spawn=r.spawn,name=R.Name(r)} end
        end
    end
    if #spawns==0 then return end
    local action={context=c.context,world=c.world,spawns=spawns,guids={},objects=objects,objectCount=#spawns,
        label=label}
    local function replay(done,desired,expected)
        local capture=E.DockState and A.Capture()
        local targets,values,expect={},{},{}
        for i,spawn in ipairs(action.spawns) do
            targets[i],values[i],expect[spawn]={spawn=spawn},{[key]=desired(i)},expected(i)
        end
        local op,why=E.ObjectEditing.Edit({targets=targets},{action="Patch",fields=field,values=values,historyReplay=true,
            validate=function(s)
                -- Large histories are read and replayed in bounded chunks.
                if not s.records or #s.records==0 then return false end
                for _,r in ipairs(s.records) do if expect[r.spawn]==nil or r[key]~=expect[r.spawn] then return false end end
                return true
            end},function(tx,status)
                if status=="confirmed" then followFields(capture,tx.records);done(true)
                elseif status=="unknown" and tx.finished then
                    done(false,"History was cleared because the server did not confirm the change. Check the objects in the world.",false,true)
                elseif status=="unknown" then done(false,"Still waiting for the server.",true)
                elseif status=="rejected" or status=="cancelled" then
                    if (tx.confirmedCount or 0)>0 then done(false,"History was cleared because only some of the objects were changed. Check them in the world.",false,true)
                    elseif tx.reason=="stale" or tx.reason=="Stale" or tx.reason=="Missing" then done(false,"An object changed outside this history. Select it and make a new edit before retrying.")
                    else done(false,plainReason(tx.reason,tx)) end
                end
            end)
        return op~=nil,why
    end
    local function original(i) return before[i] end
    local function chosen(i) return now[i] end
    action.undo=function(done) return replay(done,original,chosen) end
    action.redo=function(done) return replay(done,chosen,original) end
    E.History:Record(action)
end
function A.VisibilityStep(c,records,value,reported)
    return A.FieldStep(c,records,value,reported,"visibility",256,"Change visibility range")
end
function A.ChangeField(key,value,c,records,query)
    local P=E.InspectorAppearance
    if not P or not P.Fields[key] then return false end
    records=records or P.Records(c)
    local why=P.Reason(c,key,value,records);if why then return warn(why) end
    local refs,expected,changed={},{},false
    for i,r in ipairs(records) do
        refs[i]=target(r);expected[r.spawn]=r;changed=changed or r[key]~=value
    end
    if not changed then return true end
    local leader=query and query.setGroup
    return mutation(c,query or {targets=refs,baseline=records},{action="Patch",fields=P.Fields[key],common=true,values={{[key]=value}},
        validate=function(s)
            if P.RecordReason(s.records,key,value,leader) then return false end
            for _,r in ipairs(s.records) do
                local before=expected[r.spawn]
                if not same(r,before) or r[key]~=before[key] or (key=="animation" and r.fileID~=before.fileID) then return false end
            end
            return true
        end},function(tx)
            followFields(c,tx.records)
            A.FieldStep(c,records,value,tx.records,key,P.Fields[key],P.Labels[key])
        end,false,true)
end
function A.Visibility(value,c)
    local n=tonumber(value)
    if not n or n~=math.floor(n) or n< -1 or n>2147483647 then return warn("Enter a whole number from -1 to 2147483647.") end
    return A.GroupMembers(c,function(s)
        A.ChangeField("visibility",n,c,s.records,groupTargets(c,s))
    end)
end
function A.Activate(c)
    return A.GroupMembers(c,function(s)
        mutation(c,groupTargets(c,s),{action="Activate"})
    end)
end
-- Only the two leaders are read: the request names them.
function A.Merge(value,c)
    local id=R.Decimal(tostring(value or ""))
    if not id or id=="0" or id==c.leader then return warn("Enter another group's leader GUID.") end
    if not c or not c.isGroup then return false end
    return A.ReadLeader(c.leader,c,function(source)
        A.ReadLeader(id,c,function(destination)
            -- The service calls MergeWith(objects[1], objects[0]): destination first.
            mutation(c,{targets={target(destination),target(source)}},
                {action="GroupMerge",validate=function(s)
                    return #s.records==2 and groupId(s.records[1])==id and groupId(s.records[2])==c.leader
                end},function() A.SelectGroup(id,c) end,true)
        end)
    end)
end
function A.Ungroup(c)
    return mutation(c,{targets={target(c.members[1].record)}},{action="GroupClear",validate=function(s) return #s.records==1 and groupId(s.records[1])==c.leader end},function(tx)
        E.ObjectEditing.RetireGroup(c.target)
        local r=tx.records and tx.records[1]
        if r then A.Adopt({r},c) end
    end,true)
end
function A.Transform(kind,index,value,c,reset)
    local ok,why=A.Ready(c);if not ok then return warn(why) end
    if not c.multiple then
        if reset then return E.LiteControls.ResetTransform(kind,index,c.target) end
        return E.LiteControls.SetTransform(kind,index,value,c.target)
    end
    if kind~="position" and kind~="rotation" then return false end
    local n=reset and 0 or tonumber(value)
    if not n or n~=n or math.abs(n)>1000000 or (index and (index<1 or index>3)) then return false end
    local edits={}
    for i,m in ipairs(c.members) do
        local record=E.Session.observations[m.spawn]
        if not same(record,m) or record.cached then return warn("The object's identity changed.") end
        -- Legacy text rounds poses; the member is being read again for its exact pose.
        if record.rounded then return warn("Another tool just changed these objects. Try again in a moment.") end
        local p={};for _,k in ipairs({"x","y","z","rx","ry","rz","scale"}) do p[k]=record[k] end
        for j,axis in ipairs({"x","y","z"}) do if not index or index==j then p[(kind=="rotation" and "r" or "")..axis]=n end end
        edits[i]={target=m.target,pose=p}
    end
    local result,reason=E.Session:AdmitManualTransforms(edits,kind=="position" and 1 or 2)
    if not result then warn(reason) end;return result~=nil
end
-- Catalogue collections hold models (FileIDs): the selection's distinct models, in member order.
local function collections()
    local catalogue=_G.EpsilonGameobjectCatalogue
    local C=catalogue and catalogue.Cat and catalogue.Cat.Collections
    if C and type(C.Flatten)=="function" and type(C.IsDirectMember)=="function" and type(C.SetMember)=="function" then return C end
end
function A.CollectionFiles(c)
    local files,seen={},{}
    for _,m in ipairs(c and c.members or {}) do
        local r=m.record;local fid=r and tonumber(r.fileID or (r.raw and r.raw[4]))
        if fid and fid>0 and fid==math.floor(fid) and not seen[fid] then seen[fid]=true;files[#files+1]=fid end
    end
    return files
end
function A.CollectionReason(c)
    local C=collections()
    if not C then return "Turn on the Gameobject Catalogue to use collections." end
    if type(C.IsAvailable)=="function" then
        local ok,available=pcall(C.IsAvailable)
        if not ok or not available then return "Catalogue collections aren't available right now." end
    end
    if #A.CollectionFiles(c)==0 then
        return c and c.multiple and "None of these objects' models are known yet." or "This object's model isn't known yet."
    end
end
-- The personal collections, in sidebar order, with how many of the selection's models each holds.
function A.CollectionRows(c)
    local C,files,rows=collections(),A.CollectionFiles(c),{}
    if not C or #files==0 then return rows,files end
    for _,row in ipairs(C.Flatten()) do
        if not (C.IsPatch and C.IsPatch(row.id)) then
            local count=0
            for _,fid in ipairs(files) do if C.IsDirectMember(row.id,fid) then count=count+1 end end
            rows[#rows+1]={id=row.id,name=row.name,depth=tonumber(row.depth) or 0,count=count,total=#files,
                checked=count==#files,path=C.PathString and C.PathString(row.id) or row.name}
        end
    end
    return rows,files
end
local collectionErrors={["invalid collection"]="That collection no longer exists.",
    ["patch collection"]="Patch collections can't be changed.",["blank name"]="Enter a collection name.",
    ["duplicate sibling name"]="A collection with that name already exists."}
local function collectionWarning(err)
    return warn(collectionErrors[err] or "Couldn't change the collection.")
end
-- One click: the selection's models join the collection, or leave it when all of them are in it.
function A.AssignCollection(id,c)
    if not A.Current(c) then return warn("The selection changed. Try again.") end
    local reason=A.CollectionReason(c);if reason then return warn(reason) end
    local C,files=collections(),A.CollectionFiles(c)
    local all=true
    for _,fid in ipairs(files) do if not C.IsDirectMember(id,fid) then all=false;break end end
    local ok,err
    if #files==1 or not C.SetMembers then
        for _,fid in ipairs(files) do
            ok,err=C.SetMember(id,fid,not all)
            if not ok and err~="unchanged" then break end
        end
    else ok,err=C.SetMembers(id,files,not all) end
    if err and err~="unchanged" then return collectionWarning(err) end
    return ok==true
end
-- A new root collection named by the player, holding the selection's models.
function A.NewCollection(name,c)
    if not A.Current(c) then return warn("The selection changed. Try again.") end
    local reason=A.CollectionReason(c);if reason then return warn(reason) end
    local C=collections()
    if type(C.Create)~="function" then return warn("Turn on the Gameobject Catalogue to use collections.") end
    -- A name already taken becomes the next free "Name (2)", as in the Catalogue's side panel.
    local wanted,renamed=name
    if type(C.FreeName)=="function" then
        local free,changed=C.FreeName(name);if free then name,renamed=free,changed end
    end
    local id,err=C.Create(name)
    if not id then return collectionWarning(err) end
    if renamed and E.Feedback then
        E.Feedback.Info(('There is already a "%s" at the top level, so this one is named "%s".')
            :format(tostring(wanted):match("^%s*(.-)%s*$"),name))
    end
    -- The collection exists now: the prompt closes even if the assignment itself is refused.
    A.AssignCollection(id,c);return true
end
-- "Add group to selection": the whole saved groups of the selected objects join the roster as
-- plain objects. A read can leave the four-group cache, so each capture keeps what its reads said;
-- a membership change replaces the cache, which retires those notes with it. A capture refers to
-- the cache it read through weakly, so a replaced cache's rosters do not stay with it.
local weakly={__mode="v"}
local function captureReads(c)
    local reads=c.addGroupReads
    if not reads or reads.cache[1]~=A.cache then
        reads={cache=setmetatable({A.cache},weakly),groups={},counts={},scanned={}};c.addGroupReads=reads
    end
    return reads
end
local function groupReads(c) return captureReads(c).groups end
-- A group's member count from its summary (record.groupCount), as the capture knows it: the count
-- a selected member's held record carries, or one a summary read brought. false when the server
-- gave none (an older one drops the summary) or the read failed; nil while unknown.
local function heldCount(c,id,members)
    local reads=captureReads(c)
    if reads.counts[id]~=nil or reads.scanned[id] then return reads.counts[id] end
    reads.scanned[id]=true
    local s=E.Session
    for _,m in ipairs(members or {}) do
        local r=s and s.observations and s.observations[m.spawn]
        if not (r and R.SameGuid(r.guid,m.guid)) then r=m.record end
        if r and groupId(r)==id and type(r.groupCount)=="number" then reads.counts[id]=r.groupCount;break end
    end
    return reads.counts[id]
end
local function isSelected(c,r)
    local by=c.memberBySpawn
    if not by then
        by={};c.memberBySpawn=by
        for _,m in ipairs(c.members) do by[m.spawn]=m end
    end
    local m=by[r.spawn]
    return m and R.SameGuid(m.guid,r.guid)
end
local function partialGroup(s)
    local count=s.records[1] and s.records[1].groupCount
    return type(count)=="number" and #s.records<count and count or nil
end
local function noteGroupRead(c,id,s)
    local whole=#s.records>0 and not partialGroup(s)
    if whole then for _,r in ipairs(s.records) do if not isSelected(c,r) then whole=false;break end end end
    groupReads(c)[id]={total=#s.records,whole=whole}
end
local function allSelectedText(count)
    return count>1 and "Every member of these groups is already selected." or "Every member of this group is already selected."
end
-- A group's total as the menus show it: its loaded members once read, else its summary's count.
function A.GroupTotal(id,c,members)
    local known=A.KnownCount(id,c)
    if known then return known end
    local read=groupReads(c)[id]
    if read then return read.total end
    return heldCount(c,id,members) or nil
end
-- Learns a group's total for the menus without reading a large group, then calls done: the count
-- a selected member's record carries, else a read of one selected member with its group summary
-- (one read per group, shared). Only a group no larger than its members selected here can be all
-- selected, so only that one is read whole. Without a summary the menus show the count here alone.
function A.CountGroup(id,members,c,done)
    if not A.Current(c) then return false end
    if A.KnownGroup(id,c) or groupReads(c)[id] then done();return true end
    local function counted(count)
        if count and count<=#members then
            return A.ReadGroup(id,c,function(s) noteGroupRead(c,id,s);done() end,nil,true)
        end
        done();return true
    end
    local count=heldCount(c,id,members)
    local m=members[1]
    if count~=nil or not m then return counted(count) end
    -- A.queries, so a membership change or a new context drops it with the group reads.
    local key="summary:"..c.context..":"..c.world..":"..id
    local pending=A.queries[key]
    if pending then pending[#pending+1]={capture=c,callback=counted};return true end
    pending={{capture=c,callback=counted}};A.queries[key]=pending
    E.ObjectEditing.Query({targets={{spawn=m.spawn,guid={unpack(m.guid)}}},includeGroupSummary=true},function(snapshot,status)
        if A.queries[key]~=pending then return end
        A.queries[key]=nil
        local r=status=="confirmed" and snapshot and snapshot.records and snapshot.records[1]
        local total=r and groupId(r)==id and type(r.groupCount)=="number" and r.groupCount or false
        for _,waiter in ipairs(pending) do
            if A.Current(waiter.capture) then captureReads(waiter.capture).counts[id]=total;waiter.callback(total) end
        end
    end)
    return true
end
-- The selection's groups with what is known of each: here, total (once read or counted) and whole.
function A.AddGroupChoices(c)
    local choices={}
    for i,g in ipairs((A.Groups(c))) do
        local known=A.KnownGroup(g.id,c)
        if known then noteGroupRead(c,g.id,known) end
        local read=groupReads(c)[g.id]
        choices[i]={id=g.id,here=#g.members,total=read and read.total or heldCount(c,g.id,g.members) or nil,
            whole=read and read.whole or false}
    end
    return choices
end
function A.AddGroupsReason(c)
    local ok,why=A.Ready(c);if not ok then return why end
    local choices=A.AddGroupChoices(c)
    for _,g in ipairs(choices) do if not g.whole then return end end
    return allSelectedText(#choices)
end
-- Quiet reads for the menu's counts (A.CountGroup), one group at a time, for as long as keep() holds.
function A.ReadAddGroups(c,keep,changed)
    if not A.Ready(c) then return end
    local groups,index=(A.Groups(c)),0
    local function readNext()
        index=index+1
        local g=groups[index]
        if not g or not keep() or not A.Current(c) then return end
        A.CountGroup(g.id,g.members,c,function() if keep() then changed();readNext() end end)
    end
    readNext()
end
-- The selection the group keys (Select group, Add groups to selection) work on: an object or
-- objects with at least one group among them. Otherwise nil, after saying why; a selected group
-- is left as it is without a word.
function A.GroupKeyCapture()
    local state=E.DockState.Snapshot()
    if state.placing or state.carrying then return warn("Finish placing or carrying the object first.") end
    if not state.target then return warn("Select an object in a group first.") end
    if state.target.isGroup then return end
    local c=A.Capture(state)
    if not c then
        return warn(state.multiCount>1 and "Waiting for every selected object's details." or "Waiting for the selected object.")
    end
    if #(A.Groups(c))==0 then
        return warn(c.multiple and "None of the selected objects is in a group." or "This object isn't in a group.")
    end
    return c
end
-- The Add groups to selection key runs the "..." menu's row for the selection. Objects from
-- several groups add all of them, as the row's All groups does.
function A.AddGroupsKey()
    local c=A.GroupKeyCapture();if not c then return end
    return A.Run("addGroups",c)
end
-- Every group is read afresh and judged before anything is added. A later click replaces an
-- unfinished one, and an edit still saving or a read still under way is waited for (A.WhenReady).
function A.AddGroups(ids,c)
    local ok,why=A.Ready(c);if not ok then return warn(why) end
    -- Groups whose counts are known and would take the selection past its limit are refused before
    -- any of them is read: a count is at least the members a read would find loaded.
    local total,here=#c.members,{}
    for _,g in ipairs((A.Groups(c))) do here[g.id]=g.members end
    for _,id in ipairs(ids) do
        local count=A.GroupTotal(id,c,here[id])
        if not count then total=nil;break end
        total=total+count-(here[id] and #here[id] or 0)
    end
    if total and total>selectionLimit() then
        return warn(("That would select %d objects, more than your limit of %d. Nothing was added."):format(total,selectionLimit()))
    end
    local run={};A.addGroupsRun=run
    local reads,index={},0
    local function finish()
        local missing,seen={},{}
        for i,s in ipairs(reads) do
            if #s.records==0 then return warn("Couldn't load group "..ids[i]..". Try again.") end
            local count=partialGroup(s)
            if count then
                return warn(("Only %d of %d members of Group %s are loaded. Move closer before adding the whole group."):format(#s.records,count,ids[i]))
            end
            for _,r in ipairs(s.records) do
                if not seen[r.spawn] and not isSelected(c,r) then seen[r.spawn]=true;missing[#missing+1]=r end
            end
        end
        if #missing==0 then
            if E.Feedback then E.Feedback.Info(allSelectedText(#ids)) end
            return false
        end
        return A.WhenReady(c,function()
            if A.addGroupsRun~=run then return end
            local added,reason=A.AddToSelection(missing,c)
            if not added then warn(reason) end
        end)
    end
    local function readNext()
        if A.addGroupsRun~=run then return end
        index=index+1
        local id=ids[index]
        if not id then return finish() end
        local started=A.ReadGroup(id,c,function(s)
            reads[index]=s;noteGroupRead(c,id,s);readNext()
        end,true)
        if not started then warn("The selection changed. Try again.") end
    end
    readNext()
    return true
end
-- Shift with the Alt-click (A.PumpAltClick): the clicked object's group is read afresh and its
-- members not selected yet join the selection, the clicked object staying selected. A group not all
-- loaded nearby is refused, as Add groups to selection refuses it. It needs no details of the other
-- selected objects, so it works on a selection of any size. The next click's group waits for it
-- (run.clicked). The members' details are kept as the selection's own, so the session doesn't read
-- them all again (which held up the next click's).
function A.AddClickedGroup(id,t)
    local s=E.Session
    if not s or not t or not guidKey(t.guid) then return false end
    local keep={context=E.GetOperationContext(),world=s.world,members={{guid={unpack(t.guid)}}}}
    local run={clicked=true,at=now()};A.addGroupsRun=run
    E.ObjectEditing.Query({group=id},function(snapshot,status,why)
        if A.addGroupsRun~=run then return end
        run.done=true
        if status=="cancelled" then return end
        if status~="confirmed" or not snapshot or not snapshot.records or #snapshot.records==0 then
            return warn(why or ("Couldn't load group "..id..". Try again."))
        end
        E.ObjectEditing.ObserveAll(snapshot.records,true)
        local count=partialGroup(snapshot)
        if count then
            return warn(("Only %d of %d members of Group %s are loaded. Move closer before adding the whole group."):format(#snapshot.records,count,id))
        end
        A.AddToSelection(snapshot.records,keep,function(ok,result)
            if not ok and not result.changed then warn(result.reason) end
        end,{queued=true})
    end)
    return true
end
-- "Link in chat": one selected object's Catalogue link, which the Catalogue builds and inserts.
local function chatLinks()
    local catalogue=_G.EpsilonGameobjectCatalogue
    local cell=catalogue and catalogue.Cat and catalogue.Cat.Cell
    if cell and type(cell.ChatLinkForFile)=="function" and type(cell.InsertChatLink)=="function" then return cell end
end
function A.LinkReason(c)
    local cell=chatLinks()
    if not cell then return "Turn on the Gameobject Catalogue to link objects." end
    local fid=A.CollectionFiles(c)[1]
    if not fid then return "This object's model isn't known yet." end
    local link,reason=cell.ChatLinkForFile(fid)
    return not link and reason or nil
end
function A.LinkInChat(c)
    if c.multiple or c.isGroup then return warn("Select one object to link it in chat.") end
    local reason=A.LinkReason(c);if reason then return warn(reason) end
    local cell=chatLinks()
    return cell.InsertChatLink((cell.ChatLinkForFile(A.CollectionFiles(c)[1])))
end
-- "Save as a blueprint" runs the server's own blueprint command. `.gobject blueprint new` saves the
-- group the server has selected, which Edit Mode's selection never changes, so the same command
-- chain first selects the group's leader with `.gobject select` and then the group with
-- `.gobject group select`. Both commands match their number against entry IDs too, taking the
-- nearest match within 533 yards of the character, so a leader ID only fits 32 bits, and a reply
-- that names another object or leader stops the chain before the save. GameObjectTransport lets
-- these three commands through only while a save has them queued.
local U32,BLUEPRINT_NAME_BYTES=4294967296,100
A.blueprintOutgoing={}
function A.BlueprintSends(command)
    return type(command)=="string" and A.blueprintOutgoing[command]~=nil
        and (command:match("^gobject select %d+$") or command:match("^gobject group select %d+$")
            or command:match("^gobject blueprint new [^%c|]+$"))~=nil
end
local function blueprintLeader(c)
    local leader=c and c.isGroup and R.Decimal(tostring(c.leader or ""))
    if not leader or leader=="0" or #leader>10 or (tonumber(leader) or U32)>=U32 then return nil end
    return leader
end
function A.BlueprintReason(c)
    if not blueprintLeader(c) then return "This group's ID is too large for .gob group select." end
end
-- The object a select reply names (for a group select, its leader), and a reply's first line as
-- plain text.
local function replySpawn(rows)
    for _,row in ipairs(type(rows)=="table" and rows or {}) do
        local spawn=type(row)=="string" and row:match("|Hgameobject_GUID:(%d+)|h")
        if spawn then return R.Decimal(spawn) or spawn end
    end
end
local function replyText(rows)
    local row=type(rows)=="table" and rows[1]
    if type(row)~="string" then return nil end
    row=row:gsub("|c%x%x%x%x%x%x%x%x",""):gsub("|r",""):gsub("|H.-|h(.-)|h","%1"):gsub("^%s+",""):gsub("%s+$","")
    return row~="" and row or nil
end
local function blueprintFailure(rows,result)
    result=type(result)=="table" and result or {}
    if result.outcomeUnknown then
        return "The server didn't confirm the blueprint. Check .lookup blueprint before saving it again."
    end
    if result.reason then return result.reason end
    local step=tonumber(result.step) or 1
    local said=replyText(type(rows)=="table" and type(rows[step])=="table" and rows[step] or rows)
    said=said and said:gsub("%.$","")
    if step==1 then
        return said and ("The server couldn't select the group's leader (%s). It must be loaded and within 533 yards of you."):format(said)
            or "The server couldn't select the group's leader. It must be loaded and within 533 yards of you."
    elseif step==2 then
        return said and ("The server couldn't select the group (%s). It must be loaded and within 533 yards of you."):format(said)
            or "The server couldn't select the group. It must be loaded and within 533 yards of you."
    end
    return said and ("The server didn't save the blueprint (%s)."):format(said) or "The server didn't save the blueprint."
end
function A.SaveBlueprint(name,c)
    local ok,why=A.Ready(c);if not ok then return warn(why) end
    if not c.isGroup then return warn("Select a saved group to save it as a blueprint.") end
    local leader=blueprintLeader(c);if not leader then return warn(A.BlueprintReason(c)) end
    name=tostring(name or ""):gsub("^%s+",""):gsub("%s+$","")
    if name=="" then return warn("Enter a name for the blueprint.") end
    if name:find("[%c|]") then return warn("Blueprint names can't contain the | character.") end
    if #name>BLUEPRINT_NAME_BYTES then return warn("That name is too long. Use a shorter one.") end
    -- The leader is selected on its own first. EpsilonLib's command watcher answers a "Selected
    -- gameobject group" reply for a leader it hasn't loaded with its own `gobject select` (its
    -- forceLoadLeaderGob), which clears the server's group selection before the save arrives.
    -- Selecting the leader first loads it into EpsilonLib, so it sends nothing and the group stays
    -- selected for the save.
    local steps={"gobject select "..leader,"gobject group select "..leader,"gobject blueprint new "..name}
    for _,command in ipairs(steps) do A.blueprintOutgoing[command]=(A.blueprintOutgoing[command] or 0)+1 end
    local released=false
    local function release()
        if released then return end
        released=true
        for _,command in ipairs(steps) do
            local count=(A.blueprintOutgoing[command] or 1)-1
            A.blueprintOutgoing[command]=count>0 and count or nil
        end
    end
    local op=E.sendChain(steps,function(success,rows,result)
        release()
        if success then
            if E.Feedback and E.Feedback.Success then E.Feedback.Success(("Saved blueprint %s"):format(name)) end
            return
        end
        warn(blueprintFailure(rows,result))
    end,false,{kind="save-blueprint",context=c.context,onStep=function(_,index,succeeded,rows)
        if index>2 or not succeeded then return end
        local chosen=replySpawn(rows)
        if not chosen or chosen==leader then return end
        if index==1 then
            return false,("The server selected a different object (GUID %s), one nearer to you with the same number. Nothing was saved."):format(chosen)
        end
        return false,("The server selected a different group (leader GUID %s), one nearer to you with the same number. Nothing was saved."):format(chosen)
    end})
    if not op then release();return false end
    return true
end
function A.More(c)
    local rows={}
    local ready,why=A.Ready(c)
    if not c then return rows end
    local function add(id,label,glyph,binding,action,group,reason)
        local allowed,denial=true,nil
        if action then allowed,denial=A.Allowed(action,group) end
        rows[#rows+1]={id=id,label=label,glyph=glyph,binding=binding,reason=reason or not ready and why or not allowed and denial or nil}
    end
    local function rule() rows[#rows+1]={rule=true} end
    local function visibility()
        local P=E.InspectorAppearance;if not P then return end
        add("visibility","Visibility","view",nil,nil,nil,P.Reason(c,"visibility"))
        rows[#rows].submenu,rows[#rows].detail="visibility",P.VisibilityText(c)
    end
    if c.isGroup then
        local known=A.KnownCount(c.leader,c)
        add("ungroup","Disband Group","group",nil,"GroupClear")
        rule()
        add("copy","Copy the group","copy","copy","Copy",true)
        add("go","Go to the group","nearest")
        visibility();add("activate","Activate","select",nil,"Activate")
        add("merge","Merge into","group",nil,"GroupMerge")
        add("disband","Select members","group","disbandGroup",nil,nil,
            known and known>selectionLimit() and tooManyMembers(known) or nil)
        add("blueprint","Save as a blueprint","folder",nil,nil,nil,A.BlueprintReason(c))
        rows[#rows].help="Saves the group as a blueprint. Spawn it again anywhere with .gob blueprint spawn and its name."
        rule()
        add("delete","Delete the group","delete","delete")
    else
        add("copy","Copy","copy","copy")
        if not c.multiple then
            add("go","Go to","nearest");add("guid","Copy GUID","copy")
            add("link","Link in chat","copy",nil,nil,nil,A.LinkReason(c))
            rows[#rows].help="Adds a link to this object to your chat message. Nothing is sent until you press Enter."
        end
        local choices=A.AddGroupChoices(c)
        if #choices==1 then
            add("addGroups","Add group to selection","group","addGroups",nil,nil,A.AddGroupsReason(c))
            rows[#rows].help="Adds every member of Group "..choices[1].id.." to the selection. What you have selected stays selected."
        elseif #choices>1 then
            add("addGroups","Add groups to selection","group","addGroups",nil,nil,A.AddGroupsReason(c));rows[#rows].submenu="addGroups"
        end
        add("collection","Assign to collection","folder",nil,nil,nil,A.CollectionReason(c));rows[#rows].submenu="collection"
        visibility()
        local collision=E.InspectorAppearance and E.InspectorAppearance.Collision(c)
        if collision then
            add("collision","Collision","select",nil,"Patch",nil,collision.reason)
            rows[#rows].checked,rows[#rows].mixed=collision.checked,collision.mixed
        end
        rule();add("delete",c.multiple and ("Delete all "..#c.members) or "Delete","delete","delete")
    end
    return rows
end
local function copyGuid(c)
    local guid=R.Decimal(c.leader)
    if c.multiple or c.isGroup or not guid or guid=="0" then return warn("Select one object to copy its GUID.") end
    E.BarMenus.Prompt("Copy GUID","",guid)
    return true
end
function A.Run(id,c)
    local ok,why=A.Ready(c);if not ok then return warn(why) end
    for _,row in ipairs(A.More(c)) do if row.id==id and row.reason then return warn(row.reason) end end
    local menus=E.BarMenus
    if id=="disband" then return A.Disband(c)
    elseif id=="addGroups" then
        local ids={};for i,g in ipairs(A.AddGroupChoices(c)) do ids[i]=g.id end
        return A.AddGroups(ids,c)
    elseif id=="copy" then return E.CopySelection()
    elseif id=="guid" then return copyGuid(c)
    elseif id=="link" then return A.LinkInChat(c)
    elseif id=="go" then E.sendChain({(c.isGroup and "gobject group go " or "gobject go ")..c.leader},nil,false,{kind="go-to-object",context=c.context})
    elseif id=="activate" then return A.Activate(c)
    elseif id=="blueprint" then
        menus.Prompt("Save as a blueprint","Name the blueprint. Spawn it later with .gob blueprint spawn and this name.","",
            function(v) return A.SaveBlueprint(v,c) end,{acceptText="Save"})
    elseif id=="collision" then return E.InspectorAppearance.ToggleCollision(c)
    elseif id=="merge" then menus.Prompt("Merge into another group","The other group's leader leads both. Its GUID:","",function(v) return A.Merge(v,c) end,{acceptText="Merge"})
    elseif id=="ungroup" then return A.Ungroup(c)
    elseif id=="delete" then
        if c.isGroup then
            local known=A.KnownCount(c.leader,c);local count=known and (tostring(known).." ") or ""
            menus.Prompt("Delete the group?","Deletes Group "..c.leader.."'s "..count.."loaded objects. This can't be undone.",nil,function()
                if not A.Current(c) then return warn("The selection changed. Close this dialog and try again.") end
                return E.GroupEditing.Delete(c.leader,c.generation,c.world)
            end,{acceptText="Delete"})
        else return E.DockState.Run("delete") end
    end
end
-- Once a second, group reads past their time or from another context or world go (cached), and
-- so does the capture of a multi-selection that has ended, instead of waiting to be replaced.
local cacheSweepAt=0
function A.PumpCache()
    local t=now()
    if t<cacheSweepAt then return end
    cacheSweepAt=t+1
    for id in pairs(A.cache) do cached(id) end
    local known=A.captured
    if known and ((tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0)<=1 or known.context~=E.GetOperationContext()
        or known.world~=(E.Session and E.Session.world)) then A.captured=nil end
end
local pump=(E.DriverFrame or CreateFrame)("Frame")
function A.ResetContext()
    if A.busy and A.busy.priorBusy~=nil then EPSILON_EDIT_MODE_MULTIBUSY=0 end
    local j=A.selection
    A.busy=nil;A.adoption=nil;A.selection=nil;A.waiting=nil;A.cache={};A.queries={};A.captured=nil;A.altClick=nil;A.groupAdds=nil
    if j then j.callback(false,{added=j.added,unloaded=j.unloaded,reason=changedReason,changed=true}) end
end
pump:SetScript("OnUpdate",function(_,elapsed)
    -- Every frame, so a Shift or Alt still down at the click is seen.
    A.WatchSelection()
    A.elapsed=(A.elapsed or 0)+elapsed
    if A.elapsed<.05 then return end;A.elapsed=0
    A.PumpAdoption()
    A.PumpSelection()
    A.PumpAltClick()
    A.PumpWaiting()
    A.PumpCache()
end)
local whenAwake = E.WhenAwake or function(fn) fn() end
whenAwake(function() pump:RegisterEvent("PLAYER_LEAVING_WORLD") end)
pump:SetScript("OnEvent",A.ResetContext)
