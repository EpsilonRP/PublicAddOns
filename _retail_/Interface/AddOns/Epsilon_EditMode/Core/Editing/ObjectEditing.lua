local _, EditMode = ...
-- A code in plain words (EditMode.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if EditMode.ReasonText then return EditMode.ReasonText(reason, context, rest) end
    return reason
end
local E, W, Records = {}, EditMode.ObjectServiceWire, EditMode.ObjectRecords
EditMode.ObjectEditing = E
local keys={"x","y","z","rx","ry","rz","scale"}
local fieldsByTool={1,2,4,7,3}
-- Edit Mode always edits through the object service; Ready says whether it has answered.
function E.Ready()
    return EditMode.ObjectService and EditMode.ObjectService.ready
end
-- Saved-group X/Y rotation needs only the runtime, which previews it; the server sees an ordinary batch.
function E.GroupRotationReady()
    return E.Ready() or false
end
-- Reads are safe to repeat. These failures gave no answer about the object: the request was not
-- admitted locally, was lost or dropped with its connection, or met a busy server or a group that
-- changed between pages.
local retryableRead={timeout=true,["queue-full"]=true,["transport-unavailable"]=true,
    ["context-changed"]=true,["invalid-page"]=true,Busy=true,Stale=true,["identity-changed"]=true}
local function native(op,...)
    if type(EpsilonEditMode_ObjectService)=="function" then
        return EpsilonEditMode_ObjectService(op,tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0,...)
    end
end
local function pose(source)
    local result={}; for _,k in ipairs(keys) do result[k]=source[k] end; return result
end
-- Runs fn inside one session batch, so per-member session work shares an index built once
-- instead of scanning every target for each member.
local function inBatch(session,fn,...)
    if not (session and session.BeginBatch) then return fn(...) end
    session:BeginBatch()
    local ok,err=pcall(fn,...)
    session:EndBatch()
    if not ok then error(err,0) end
end
-- Inside a bulk publication the clipboard and delete-undo caches take every record in order, but
-- copy only those they still hold when it ends: they keep only the newest 128 and 100. A paced
-- publication (below) is one bulk publication over several frames: the caches settle once its
-- whole queue has gone out, not at the end of each frame's slice.
local presentDepth=0
local publications,pumpScheduled,pumpToken={},false,0
local retireHead
-- settleOwed: a publication ended while paced records were still queued, so the caches settle
-- when the queue does.
local settleOwed=false
local function settlePresented()
    if presentDepth~=0 then return end
    if retireHead and retireHead() then settleOwed=true;return end
    settleOwed=false
    if EditMode.SettleClipboardRecords then EditMode.SettleClipboardRecords() end
    if EditMode.DeleteUndo and EditMode.DeleteUndo.Settle then EditMode.DeleteUndo:Settle() end
end
local function presenting(fn,...)
    presentDepth=presentDepth+1
    local ok,err=pcall(fn,...)
    presentDepth=presentDepth-1
    settlePresented()
    if not ok then error(err,0) end
end
-- Publishes records as one batch. Partial records carry no display data: they reach the
-- session's bindings and poses, never its displays.
local function publishAll(records)
    if not records or #records==0 then return end
    presenting(inBatch,EditMode.Session,function()
        for _,r in ipairs(records) do if r.partial then E.PublishIdentity(r) else E.Publish(r) end end
    end)
end
E.PublishAll=publishAll
-- A finished edit of more than E.CompleteSlice records (a saved group's members) publishes them over
-- several frames instead of all in the frame that finished it: in order, as many a frame as fit in
-- E.RecordBudget milliseconds, or E.CompleteSlice a frame without a clock. Each frame's records are
-- one bulk publication, and the clipboard and delete-undo caches settle once the last frame's has
-- gone out (settlePresented). These publications run one after another, oldest first. A smaller
-- one, or any without timers, publishes at once as before. As before, the edit's callbacks run
-- before its records are published.
local function publishOne(job)
    local i=job.next
    local r=job.records[i]
    -- Advance first: a record that fails to publish is not tried again.
    job.next=i+1
    if job.next>#job.records then job.done=true end
    if r.partial then E.PublishIdentity(r) else E.Publish(r) end
end
function retireHead()
    local job=publications[1]
    while job and (job.done or job.next>#job.records or not EditMode.ContextMatches(job.context)) do
        job.done=true
        table.remove(publications,1);job=publications[1]
    end
    return job
end
local function pumpPublications()
    if not retireHead() then return end
    local clock=type(debugprofilestop)=="function" and debugprofilestop
    local started,count=clock and clock(),0
    presenting(inBatch,EditMode.Session,function()
        local job=retireHead()
        while job do
            publishOne(job);count=count+1
            if clock then
                if count%16==0 and clock()-started>=E.RecordBudget then return end
            elseif count>=E.CompleteSlice then return end
            job=retireHead()
        end
    end)
end
local function schedulePublications()
    if pumpScheduled then return end
    pumpScheduled=true
    local token=pumpToken
    C_Timer.After(0,function()
        -- A timer from before the queue last went idle has been replaced.
        if token~=pumpToken then return end
        pumpScheduled=false
        -- A queue that ended without another slice (its last job retired or its context changed)
        -- settles the caches here.
        if not retireHead() then if settleOwed then settlePresented() end;return end
        -- The next frame is asked for before this one publishes, so a record that fails to publish
        -- cannot stop the rest.
        schedulePublications()
        pumpPublications()
    end)
end
-- owner: the edit whose records these are. A later reply of that edit publishes what is left first
-- (settlePublication), before it is handled. context: the editing context the records belong to,
-- when it may already have changed (a build that finished after a later reply); the current one
-- otherwise.
local function publishPaced(records,owner,context)
    if not records or #records==0 then return end
    if #records<=E.CompleteSlice or not (C_Timer and C_Timer.After) then publishAll(records);return end
    local job={records=records,next=1,context=context or EditMode.GetOperationContext()}
    if owner then owner.publication=job end
    local idle=retireHead()==nil
    -- With nothing under way, a timer still pending (or never run) must not hold up this one.
    if idle then pumpToken,pumpScheduled=pumpToken+1,false end
    publications[#publications+1]=job
    schedulePublications()
    -- The first records go out in this frame unless an earlier publication is still under way.
    if idle then pumpPublications() end
end
-- Publishes the rest of job's records now, and any begun before them, in order.
local function settleJob(job)
    if not job or job.done then return end
    presenting(inBatch,EditMode.Session,function()
        while not job.done do
            local head=retireHead()
            if not head then break end
            while not head.done do publishOne(head) end
        end
    end)
    job.done=true
end
-- Publishes the rest of owner's paced records now, and any begun before them, in order.
local function settlePublication(owner)
    settleJob(owner and owner.publication)
end
-- Publishes job's records up to position at now, and every publication queued before it.
local function settleUpTo(job,at)
    presenting(inBatch,EditMode.Session,function()
        while not job.done and job.next<=at do
            local head=retireHead()
            if not head then break end
            if head==job then publishOne(job) else while not head.done do publishOne(head) end end
        end
    end)
end
-- A new edit of an object whose record is still waiting in a paced publication publishes it first
-- (and everything queued before it), so the edit starts from that object's newest record. The rest
-- stays paced. Each job's index of positions is built only when an edit arrives while it is under way.
local function settleTargets(targets)
    for i=#publications,1,-1 do
        local job=publications[i]
        if not job.done then
            local positions=job.positions
            if not positions then
                positions={}
                for n,r in ipairs(job.records) do if r.spawn and not positions[r.spawn] then positions[r.spawn]=n end end
                job.positions=positions
            end
            local last
            for _,t in ipairs(targets) do
                local at=t.spawn and positions[t.spawn]
                if at and at>=job.next and (not last or at>last) then last=at end
            end
            if last then settleUpTo(job,last);return end
        end
    end
end
-- A large set move's records are computed from the members as read (moved records), which costs
-- far more than publishing them, so they are built over several frames too: build(i) for each
-- member in order, as many a frame as fit in E.RecordBudget milliseconds, or E.CompleteSlice a
-- frame without a clock, then finish() once. At most E.CompleteSlice members, or any build
-- without timers, is built at once, as before. A registered build (builds) is never dropped: a
-- later reply of its edit, or a new edit of one of its members, builds the rest at once first
-- (finishBuild). alive, when given, ends a build that is no longer wanted without finishing it.
local builds={}
local function retireBuild(job)
    job.done=true
    for i=#builds,1,-1 do if builds[i]==job then table.remove(builds,i) end end
end
-- Builds the rest of job now and finishes it.
local function finishBuild(job)
    if not job or job.done then return end
    while job.next<=job.count do
        local i=job.next
        job.next=i+1
        job.build(i)
    end
    retireBuild(job)
    job.finish()
end
local function buildSlice(job)
    local clock=type(debugprofilestop)=="function" and debugprofilestop
    local started,count=clock and clock(),0
    while job.next<=job.count do
        local i=job.next
        job.next=i+1
        job.build(i);count=count+1
        if job.next<=job.count then
            if clock then
                if count%16==0 and clock()-started>=E.RecordBudget then return false end
            elseif count>=E.CompleteSlice then return false end
        end
    end
    return true
end
-- spawnOf(i), for a registered build, names member i, so a new edit of it can find the build.
local function buildPaced(count,build,finish,options)
    options=options or {}
    local job={count=count,next=1,build=build,finish=finish,alive=options.alive,spawnOf=options.spawnOf}
    if count<=E.CompleteSlice or not (C_Timer and C_Timer.After) then finishBuild(job);return job end
    if options.register then builds[#builds+1]=job end
    local function step()
        if job.done then return end
        if job.alive and not job.alive() then retireBuild(job);return end
        if buildSlice(job) then retireBuild(job);job.finish()
        else C_Timer.After(0,step) end
    end
    -- The first members are built in this frame.
    step()
    return job
end
-- A new edit of an object whose moved record is still being built finishes that build first, so
-- the edit starts from the record the earlier edit left. Each build's index of members is made
-- only when an edit arrives while it is under way.
local function settleBuilds(targets)
    local pending={}
    for i,job in ipairs(builds) do pending[i]=job end
    for _,job in ipairs(pending) do
        if not job.done and job.spawnOf then
            local members=job.members
            if not members then
                members={}
                for i=1,job.count do local spawn=job.spawnOf(i);if spawn then members[spawn]=true end end
                job.members=members
            end
            for _,t in ipairs(targets) do
                if t.spawn and members[t.spawn] then finishBuild(job);break end
            end
        end
    end
end
-- Members orbit the leader when it rotates or scales, so their batch also writes positions.
local function batchFields(fields)
    if (W.Has(fields,2) or W.Has(fields,4)) and not W.Has(fields,1) then return fields+1 end
    return fields
end
-- Exact comparison includes incarnations; history replays need only the same spawns and poses.
local function sameMembers(a,b,exact)
    if not a or not b or #a~=#b then return false end
    for i,r in ipairs(a) do
        if r.spawn~=b[i].spawn or (exact and not Records.SameGuid(r.guid,b[i].guid)) or not E.SamePose(r,b[i]) then return false end
    end
    return true
end
-- A group move needs the previewed members, exact incarnations included, and its leader where the
-- gesture began: the leader is the pivot. A follower changed since then moves from where it now is.
local function sameCohort(a,b)
    if not a or not b or #a~=#b or #a==0 then return false end
    for i,r in ipairs(a) do
        if r.spawn~=b[i].spawn or not Records.SameGuid(r.guid,b[i].guid) then return false end
    end
    return E.SamePose(a[1],b[1])
end
-- Querying saved-group members as exact identities omits the group section, so the server
-- does not charge for their membership again.
local MemberSections=175
-- A batch reply carries one record per member sent, in the same order.
local function memberReply(members,records)
    if not members or not records or #records~=#members then return false end
    for i,r in ipairs(records) do
        if r.spawn~=members[i].spawn or not r.guid then return false end
    end
    return true
end
-- tostring(v), keeping the text of whole numbers: a record's entry, colors, modes and IDs repeat
-- across the members of a large edit, and formatting a number costs far more than a lookup. Zero
-- is formatted each time, because -0 and 0 are one table key but print differently.
local wholeText,wholeCount={},0
local function text(v)
    if type(v)~="number" or v==0 or v~=v or v%1~=0 or v>=2^31 or v<=-2^31 then return tostring(v) end
    local held=wholeText[v]
    if held then return held end
    held=tostring(v)
    if wholeCount>=4096 then wholeText,wholeCount={},0 end
    wholeText[v],wholeCount=held,wholeCount+1
    return held
end
-- A record's colour and its raw text fields (the legacy object message's layout) are built the
-- first time something reads them. Most records of a large read are never shown, published or
-- copied, and building both for each of them left 25 to 35 MiB of garbage a read. A published
-- record has its raw fields built on the way (present), so copies made of it keep them.
local function colorOf(r)
    local color,mode={100,100,100,100,0},0
    if r.tint and r.tint~=0 then
        if r.tint==122000 then color[5]=100; mode=1
        else
            mode=r.tint>=353526 and 2 or 1
            local n=r.tint-(mode==2 and 353526 or 122001)
            for i=1,3 do color[i]=(n%21)*5; n=math.floor(n/21) end
            color[4]=(5-n%5)*20; color[5]=math.floor(n/5)*20
        end
    end
    return color,mode
end
local recordFields={}
recordFields.color=function(r) return (colorOf(r)) end
recordFields.raw=function(r)
    local color,mode=colorOf(r)
    local raw={r.spawn,r.entry or 0,r.name or "",r.fileID or 0,r.x or 0,r.y or 0,r.z or 0,
        math.rad(r.rz or 0),r.rx or 0,r.ry or 0,r.rz or 0,mode,color[1],color[2],color[3],color[5],
        r.spell or 0,r.scale or 1,r.groupLeader or "0",r.objType or 0,color[4],
        W.Decimal(r.guid[1],r.guid[2]),W.Decimal(r.guid[3],r.guid[4]),(r.fields or 0)>0 and "1" or "0"}
    for i,v in ipairs(raw) do raw[i]=text(v) end
    return raw
end
local recordMeta={__index=function(r,key)
    local build=recordFields[key]
    if not build then return nil end
    local value=build(r)
    rawset(r,key,value)
    return value
end}
-- Whether E.Record has converted r (its raw fields may not be built yet).
local function converted(r) return getmetatable(r)==recordMeta or rawget(r,"raw")~=nil end
function E.Record(r,context)
    -- readAt: when the server last reported this object's values. A record computed from an
    -- earlier one (after a set move or appearance edit) keeps that record's time.
    r.readAt=r.readAt or GetTime()
    r.context,r.receivedAt,r.source=context,GetTime(),"EPSILON_OBJ_INFO"
    r.opcodePose=true
    -- Built again from the values the record now has when first read.
    rawset(r,"color",nil);rawset(r,"raw",nil)
    return setmetatable(r,recordMeta)
end
-- ObjectService hands every caller of one read the same snapshot, so its records convert once
-- (snapshot.conversion), for the first caller's operation context. A reply of more than
-- E.RecordSlice records converts within E.RecordBudget milliseconds a frame, then calls back; a
-- caller that cancelled is skipped, and a changed context ends it as context-changed. A smaller
-- reply converts and calls back at once.
E.RecordSlice=64
E.RecordBudget=4
-- At a low frame rate a fixed few milliseconds a frame converts a large read over many seconds
-- (9,534 records took 10 s at 10 fps), so a conversion's slice grows with the frame: E.RecordShare
-- of the time since its last slice, at least E.RecordBudget and at most E.RecordBudgetMax.
E.RecordShare,E.RecordBudgetMax=.25,25
local function sliceBudget(job,clock)
    local now=clock()
    local last=job.sliceAt
    job.sliceAt=now
    if not last or now<=last then return E.RecordBudget end
    return math.max(E.RecordBudget,math.min(E.RecordBudgetMax,(now-last)*E.RecordShare))
end
local function finishConversion(job,status,reason)
    local waiters=job.waiters
    job.waiters,job.done={},status==nil
    if status and job.snapshot.conversion==job then job.snapshot.conversion=nil end
    for _,w in ipairs(waiters) do
        if not w.cancelled() then
            if status then w.callback(nil,status,reason,w.final) else w.callback(job.snapshot,w.status,w.reason,w.final) end
        end
    end
end
local function convertSlice(job)
    local records=job.snapshot.records
    local paced=#records>E.RecordSlice and C_Timer and C_Timer.After
    local clock=paced and type(debugprofilestop)=="function" and debugprofilestop
    local budget=clock and sliceBudget(job,clock)
    local started=job.sliceAt
    local first=job.next
    local last=(not paced or clock) and #records or math.min(#records,first+E.RecordSlice-1)
    for i=first,last do
        E.Record(records[i],job.context);job.next=i+1
        if clock and i<#records and (i-first+1)%16==0 and clock()-started>=budget then return false end
    end
    return last>=#records
end
local function convertNext(job)
    if job.snapshot.conversion~=job or not EditMode.ContextMatches(job.context) then
        finishConversion(job,"cancelled","context-changed");return
    end
    local wanted=false
    for _,w in ipairs(job.waiters) do if not w.cancelled() then wanted=true;break end end
    if not wanted then job.snapshot.conversion=nil;return end
    if convertSlice(job) then finishConversion(job) else C_Timer.After(0,function() convertNext(job) end) end
end
local function convert(snapshot,context,waiter)
    local job=snapshot.conversion
    if job and job.context==context then
        if job.done then waiter.callback(snapshot,waiter.status,waiter.reason,waiter.final)
        else job.waiters[#job.waiters+1]=waiter end
        return
    end
    job={snapshot=snapshot,context=context,next=1,waiters={waiter}}
    snapshot.conversion=job
    while not convertSlice(job) do
        if C_Timer and C_Timer.After then C_Timer.After(0,function() convertNext(job) end);return end
    end
    finishConversion(job)
end
function E.Query(options,callback,parent)
    -- A packet is bounded, a logical exact read is not. Never reuse these old
    -- packet snapshots for a mutation: EditChunks re-reads each part just in time.
    if options.targets and #options.targets>W.MaxTargets then
        local query={records={},chunked=true,snapshot=W.Zero,context=EditMode.ObjectService.context,
            created=GetTime(),total=#options.targets}
        local context=EditMode.GetOperationContext()
        local function nextChunk(index)
            if query.cancelled then return end
            if not EditMode.ContextMatches(context) then callback(nil,"cancelled","context-changed",true);return end
            if index>#options.targets then callback(query,"confirmed",nil,true);return end
            local part={};for k,v in pairs(options) do part[k]=v end
            part.targets={}
            for i=index,math.min(#options.targets,index+W.MaxTargets-1) do part.targets[#part.targets+1]=options.targets[i] end
            query.request=E.Query(part,function(snapshot,status,reason,final)
                if query.cancelled then return end
                if status~="confirmed" then callback(nil,status,reason,final);return end
                for _,r in ipairs(snapshot.records) do query.records[#query.records+1]=r end
                nextChunk(index+#part.targets)
            end,query)
        end
        nextChunk(1);return query
    end
    local context=EditMode.GetOperationContext()
    -- The service's own handle: callers cancel it (handle.cancelled) and may mark it.
    local handle
    local function reply(snapshot,status,reason,final)
        if not snapshot then callback(snapshot,status,reason,final);return end
        convert(snapshot,context,{callback=callback,status=status,reason=reason,final=final,
            cancelled=function() return parent and parent.cancelled or handle and handle.cancelled end})
    end
    local service=EditMode.ObjectService
    -- options.fresh: a read sent now, never one already under way that it would otherwise share.
    if options.fresh and service.Read then
        local own={};for k,v in pairs(options) do own[k]=v end;own.fresh=nil
        handle=service:Read(own,reply)
    else handle=service:Query(options,reply) end
    return handle
end
-- Whole-set actions: one common value or no value, applied the same way to every member.
-- Per-member values, transforms (Dispatch sends those itself), creation, saved groups and
-- group structure keep their per-object requests.
local setActions={Delete=true,Activate=true,State=true}
-- Edits that change which group objects belong to or which object leads it.
local groupStructure={GroupAdd=true,GroupRemove=true,GroupClear=true,GroupPromote=true,GroupMerge=true}
local function setRoute(targets,options)
    local service=EditMode.ObjectService
    if options.setTarget or not targets or targets.group or not (service.Feature and service:Feature(W.Feature.SetActions)) then return false end
    local list=targets.snapshot and targets.records or targets.targets
    if type(list)~="table" or #list<2 then return false end
    for _,t in ipairs(list) do if not t.spawn or t.spawn=="0" or not t.guid then return false end end
    local fields=options.fields or 0
    if setActions[options.action] then return fields==0 end
    if options.action=="Copy" then return fields==0 and options.common==true end
    if options.action=="Patch" then
        return options.common==true and fields>0 and fields%8==0 -- no transform
    end
    return false
end
-- The session's service record of each exact incarnation, or a partial record (identity, plus
-- what the selection knows) when none is at hand. Partial records are published only as
-- identities (E.PublishIdentity). A caller can supply records of these incarnations, indexed
-- like list: baseline records it has checked come before the session's, held ones fill in only
-- where the session has none. A record read from legacy text (rounded, Records.Parse) is never
-- one of them: its pose is rounded to six significant digits.
local function given(record,t)
    return record and not record.partial and not record.rounded and record.spawn==t.spawn and
        Records.SameGuid(record.guid,t.guid) and record or nil
end
function E.KnownRecords(list,baseline,held)
    local session=EditMode.Session
    local out={}
    for i,t in ipairs(list) do
        local record=session and session.observations and session.observations[t.spawn]
        local checked=baseline and given(baseline[i],t)
        if checked then out[i]=checked
        elseif record and not record.cached and not record.rounded and record.source=="EPSILON_OBJ_INFO" and
            record.spawn==t.spawn and record.context==session.context and Records.SameGuid(record.guid,t.guid) then out[i]=record
        else out[i]=held and given(held[i],t) or {spawn=t.spawn,guid=t.guid,entry=t.entry,partial=true} end
    end
    return out
end
-- The record fields that one common appearance value sets, as the server's patch stores them.
local function commonChange(value,fields)
    local change={}
    if W.Has(fields,16) or W.Has(fields,32) then change.tint=W.ColorVisual(value.color,W.Has(fields,32));change.spell=0 end
    if W.Has(fields,64) then change.spell=value.spell;change.tint=0 end
    if W.Has(fields,128) then change.animation=value.animation end
    if W.Has(fields,256) then change.visibility=value.visibility end
    if W.Has(fields,512) then change.collision=(value.collision==true or value.collision==1) and 1 or 0 end
    return change
end
-- A record of the same object with changed values and, after a recreate, a new incarnation.
-- A partial baseline (no service record of that incarnation was at hand) stays partial: it
-- carries identity and pose for the session's binding and canonical pose, never display data.
local function moved(before,guid,change,context)
    local r={}
    for k,v in pairs(before) do r[k]=v end
    r.guid={guid[1],guid[2],guid[3],guid[4]}
    for k,v in pairs(change) do r[k]=v end
    r.raw=nil
    if before.partial then
        r.context,r.receivedAt,r.source,r.opcodePose=context,GetTime(),"EPSILON_OBJ_INFO",true
        return r
    end
    return E.Record(r,context)
end
-- SetGroupAdd: a GroupAdd of more objects than one request takes (targets.targets, leader first)
-- goes to the server as one set job when the runtime and the server both offer it: the set holds
-- the members and the request names the leader. Anything else keeps E.EditChunks: an older server,
-- a service that has not greeted yet, a caller's frozen records (which each chunk's read
-- is checked against), a member named twice or the leader named again among the members.
local function groupAddRoute(targets,options)
    local service=EditMode.ObjectService
    if options.action~="GroupAdd" or options.setTarget or not targets or targets.group or targets.snapshot or
        targets.records then return false end
    local list=targets.targets
    if type(list)~="table" or #list<=W.MaxTargets then return false end
    if not (E.Ready() and service.Feature and service:Feature(W.Feature.Sets) and
        service:Feature(W.Feature.SetActions) and service:Feature(W.Feature.SetGroupAdd)) then return false end
    local seen={}
    for _,t in ipairs(list) do
        if type(t)~="table" or not t.spawn or t.spawn=="0" or seen[t.spawn] then return false end
        seen[t.spawn]=true
    end
    return true
end
-- The record of a member after a set GroupAdd: the one the editor held of it, led by leader. The
-- job changes nothing else of a member and keeps its incarnation. A member the editor held no
-- record of stays partial, and one named by its spawn alone has no GUID here either.
local function joined(before,leader,context)
    if not before.guid then return {spawn=before.spawn,entry=before.entry,groupLeader=leader,partial=true} end
    local r=moved(before,before.guid,{groupLeader=leader},context)
    -- A summary of the group it was in (none) no longer describes it.
    rawset(r,"groupCount",nil);rawset(r,"groupName",nil)
    return r
end
-- Whether a GroupAdd of these targets (leader first) would go as one set job. A caller that sends
-- its own bounded requests otherwise (Furnish) asks before it builds them.
function E.GroupAddJoins(targets)
    return groupAddRoute({targets=targets},{action="GroupAdd"})
end
-- Arbitrary per-member values and group additions use sequential bounded packets.
-- Confirmed prefixes are retained; a rejected or uncertain chunk stops the tail.
local function sameBaseline(a,b)
    if not a or not b or a.spawn~=b.spawn or not Records.SameGuid(a.guid,b.guid) or not E.SamePose(a,b) then return false end
    for _,key in ipairs({"entry","tint","spell","animation","visibility","collision","state","objType","art","progress","flags","groupLeader"}) do
        if a[key]~=b[key] then return false end
    end
    return true
end
-- A caller's frozen records (targets.records) stand in for a whole read before the first chunk.
-- Each chunk's just-in-time read must still match them: by default the complete record, or the
-- caller's options.baselineMatches(read,frozen) when its records hold less (a clipboard snapshot).
function E.EditChunks(targets,options,callback)
    local operation={objectService=true,chunked=true,context=EditMode.GetOperationContext(),
        records={},confirmedCount=0,status="queued"}
    local input=targets and targets.records
    local matches=options.baselineMatches or sameBaseline
    local original,leader
    local function finish(status,reason,final)
        if operation.finished then return end
        operation.status,operation.reason=status,reason
        operation.outcomeUnknown=status=="unknown" and final==true or nil
        operation.finished=status=="confirmed" or status=="rejected" or status=="cancelled" or operation.outcomeUnknown
        operation.historyMutationSucceeded=operation.confirmedCount>0
        operation.historyMutationUncertain=status=="unknown"
        if operation.finished and operation.confirmedCount>0 and status~="confirmed" then
            operation.reason="Only "..operation.confirmedCount.." objects changed. "
                ..(reason and plainReason(reason,operation,true) or "The rest didn't go through.")
        end
        if callback then callback(operation,status) end
    end
    operation.cancelInteraction=function(reason)
        -- Like a command chain, a chunk already sent cannot be cancelled: the edit keeps its
        -- original requests and continues, so every sent chunk is reconciled. Between chunks,
        -- or while a chunk is still being read, it stops and reports the confirmed prefix.
        if operation.child and not operation.child.finished and not E.Cancel(operation.child) then return false end
        operation.stop=true
        if operation.query then operation.query.cancelled=true end
        finish("cancelled",reason or "cancelled",true);return true
    end
    local total=options.action=="Create" and #options.values or #(targets.records or targets.targets)
    -- Every chunk of one creation joins one Undo step.
    if options.action=="Create" or options.action=="Copy" then options.placementBatch=options.placementBatch or {} end
    local function step(index)
        if operation.finished then return end
        if operation.stop or not EditMode.ContextMatches(operation.context) then finish("cancelled","context-changed",true);return end
        if index>total then finish("confirmed",nil,true);return end
        if options.validate and not options.validate(original) then finish("rejected","stale",true);return end
        local add=options.action=="GroupAdd"
        local last=math.min(total,index+W.MaxTargets-(add and 2 or 1))
        local indices,refs={},{}
        if add then indices[1]=1;refs[1]={spawn=leader.spawn,guid=leader.guid} end
        for i=index,last do
            indices[#indices+1]=i
            if input then refs[#refs+1]={spawn=input[i].spawn,guid=input[i].guid} end
        end
        local part={};for k,v in pairs(options) do part[k]=v end
        part.baselineMatches=nil
        if options.values and not options.common then
            part.values={};for _,i in ipairs(indices) do part.values[#part.values+1]=options.values[i] end
        end
        part.validate=function(snapshot)
            if operation.stop or not EditMode.ContextMatches(operation.context) or
                (options.validate and not options.validate(original)) then return false end
            if input then for i,n in ipairs(indices) do
                if not matches(snapshot.records[i],add and n==1 and leader or input[n]) then return false end
            end end
            return true
        end
        local child,why=E.Edit(input and {targets=refs,sections=targets.sections} or nil,part,function(tx,status)
            if operation.finished then return end
            if status=="confirmed" then
                if not tx.records or #tx.records~=#indices then finish("unknown","invalid-chunk-result",true);return end
                for i,n in ipairs(indices) do operation.records[n]=tx.records[i] end
                if add then leader=tx.records[1] end
                operation.confirmedCount=last
                -- Continue on the next frame, even when a transport fixture answers synchronously.
                -- A busy server is waited out by the service's own retry, not by a fixed pause here.
                if C_Timer and C_Timer.After then C_Timer.After(0,function() step(last+1) end) else step(last+1) end
            elseif status~="applied" then finish(status,tx.reason,tx.finished==true) end
        end)
        operation.child=child
        if not child then finish("rejected",why,true) end
    end
    local function begin(snapshot,status,reason,final)
        if operation.finished then return end
        if status~="confirmed" then finish(status,reason,final);return end
        original=snapshot;input=snapshot and snapshot.records
        if input and #input~=total then finish("rejected","invalid-chunk-baseline",true);return end
        leader=input and input[1]
        step(options.action=="GroupAdd" and 2 or 1)
    end
    if options.action=="Create" then begin(nil,"confirmed")
    elseif input then begin(targets,"confirmed")
    else operation.query=E.Query(targets,begin) end
    return operation
end
-- LeaderSuccession: a deleted leader hands its group to the nearest member the deletion keeps.
-- Set and paged replies list those successions; an exact reply's records already name the member
-- each deleted member's group passed to, where the frozen snapshot named the deleted leader.
local function successions(reply,snapshot)
    if reply and reply.heirs then return reply.heirs end
    local before,heirs={}
    for _,r in ipairs(snapshot and snapshot.records or {}) do before[r.spawn]=r end
    for _,r in ipairs(reply and reply.records or {}) do
        local leader=before[r.spawn] and before[r.spawn].groupLeader
        if leader and leader~="0" and r.groupLeader and r.groupLeader~="0" and r.groupLeader~=leader then
            heirs=heirs or {}; heirs[leader]=r.groupLeader
        end
    end
    return heirs
end
-- Copies of a set or paged job's deleted records, each naming the member its group passed to.
local function followHeirs(records,heirs)
    if not heirs or not records then return records end
    local out={}
    for i,r in ipairs(records) do
        local heir=r.groupLeader and heirs[r.groupLeader]
        if heir then
            local copy={};for k,v in pairs(r) do copy[k]=v end
            copy.groupLeader,copy.groupCount,copy.groupName=heir,nil,nil
            if r.raw then copy.raw={};for k,v in pairs(r.raw) do copy.raw[k]=v end;copy.raw[19]=heir end
            out[i]=copy
        else out[i]=r end
    end
    return out
end
-- The public typed entry point covers every edit family. Read and mutation IDs are independent.
-- Passing a frozen snapshot preserves its original baseline; it is never silently replaced.
-- The object incarnations the server has deleted, with when it said so. A move, rotate or scale
-- released just before a Delete goes through (Session:GoesThrough) and would reach the server
-- after the object is gone, to come back Missing. When its records were read before the deletion,
-- it is dropped quietly at its send boundary instead. A read made since then found the object, so
-- it is edited as usual; an undone deletion recreates the object under a new GUID anyway.
local deleting,deletingCount={},0
local function serviceNow()
    local service=EditMode.ObjectService
    local now=service and service.options and service.options.now
    if type(now)=="function" then return now() end
    return GetTime()
end
local function guidKey(guid)
    if type(guid)~="table" or guid[1]==nil then return nil end
    return table.concat(guid,"/")
end
local function holdDeleting(records,held)
    local at=held and serviceNow()
    for _,r in ipairs(records or {}) do
        local key=guidKey(r.guid)
        if key and held and not deleting[key] then
            if deletingCount>=8192 then deleting,deletingCount={},0 end
            deleting[key]=at;deletingCount=deletingCount+1
        elseif key and not held and deleting[key] then
            deleting[key]=nil;deletingCount=deletingCount-1
        end
    end
end
-- The runtime hides the objects of a Delete the server has accepted until each one's destroy
-- arrives (native operation 16). The server deletes a large group or selection in slices, about
-- 110 to 125 objects a second, and each object used to stay in view until its turn. Objects the
-- Delete did not delete are given back. The lease is how many seconds they may stay hidden with
-- no further word: about twice the server's pace plus a minute while the job runs, and a short
-- grace for destroys still on their way once the reply has confirmed it. A runtime without the
-- operation answers nothing, and the objects go as each destroy arrives, as before.
local DeletedGrace,LeaseCap,HandOver=15,1800,65536
local function packedGuid(g)
    if type(g)~="table" then return nil end
    local a,b,c,d=g[1],g[2],g[3],g[4]
    if a==0 and b==0 and c==0 and d==0 then return nil end
    local ok,bytes=pcall(function() return W.U64(a,b)..W.U64(c,d) end)
    return ok and bytes or nil
end
local function hideDeleting(records,hide,lease)
    if type(records)~="table" or not records[1] then return end
    if hide and not lease then lease=math.min(LeaseCap,60+math.ceil(#records/50)) end
    local chunk={}
    local function handOver()
        if chunk[1] then native(16,table.concat(chunk),hide and 1 or 0,hide and lease or 0);chunk={} end
    end
    for _,r in ipairs(records) do
        local bytes=packedGuid(r.guid)
        if bytes then
            chunk[#chunk+1]=bytes
            if #chunk>=HandOver then handOver() end
        end
    end
    handOver()
end
E.HideDeleting=hideDeleting
-- Releases the held records a confirmed deletion did not delete (a set job can skip members).
local function keepDeleted(held,deleted)
    local gone={}
    for _,r in ipairs(deleted) do local key=guidKey(r.guid);if key then gone[key]=true end end
    local kept={}
    for _,r in ipairs(held or {}) do local key=guidKey(r.guid);if key and not gone[key] then kept[#kept+1]=r end end
    holdDeleting(kept,false)
    hideDeleting(kept,false)
end
-- True when any of these records, read at the time created, names an object deleted since.
function E.Deleting(records,created)
    if deletingCount==0 then return false end
    for _,r in ipairs(records or {}) do
        local key=guidKey(r.guid)
        local at=key and deleting[key]
        if at and not (type(created)=="number" and created>=at) then return true end
    end
    return false
end
-- Which saved groups a group-structure edit changed, by leader, and when. E.GroupsChangedAt stays
-- the time of the latest change to any group. A membership edit changes only the groups of the
-- objects it names (and, for an add or promote, the group led by its first object); a deletion
-- that may have handed on groups it could not name changes them all.
local groupChanges,groupChangeCount,anyGroupChangedAt={},0,nil
function E.GroupChangedSince(leader,at)
    if anyGroupChangedAt and anyGroupChangedAt>at then return true end
    local changed=leader and groupChanges[leader]
    return changed~=nil and changed>at
end
local function noteGroupChanges(action,snapshot,reply,leader)
    local time=GetTime()
    E.GroupsChangedAt=time
    if not action then anyGroupChangedAt=time;return end
    local function mark(leader)
        if not leader or leader=="0" then return end
        if not groupChanges[leader] then groupChangeCount=groupChangeCount+1 end
        groupChanges[leader]=time
    end
    local records=snapshot and snapshot.records or {}
    for _,r in ipairs(records) do mark(r.groupLeader) end
    for _,r in ipairs(reply and reply.records or {}) do mark(r.groupLeader) end
    -- A set GroupAdd names its leader apart from the set's members (leader).
    if leader then mark(leader)
    elseif (action=="GroupAdd" or action=="GroupPromote") and records[1] then mark(records[1].spawn) end
    if groupChangeCount>4096 then groupChanges,groupChangeCount,anyGroupChangedAt={},0,time end
end
-- The group a confirmed promote or merge handed to another leader, as {former leader = new leader},
-- from the records the edit was validated against: a promote hands its member's whole group to that
-- member (GameObjectGroup::Promote), and a merge the second leader's group to the first (MergeWith).
function E.HandedOn(action,snapshot)
    local records=snapshot and snapshot.records
    local first,second=records and records[1],records and records[2]
    local function leads(r) return r and r.spawn and r.groupLeader==r.spawn end
    if action=="GroupPromote" and first and first.spawn and first.groupLeader and first.groupLeader~="0" and
        first.groupLeader~=first.spawn then
        return {[first.groupLeader]=first.spawn}
    elseif action=="GroupMerge" and leads(first) and leads(second) and first.spawn~=second.spawn then
        return {[second.spawn]=first.spawn}
    end
end
-- The records the session holds of the former leaders' members, the former leaders among them,
-- name the new leaders (heirs: {former leader = new leader}), published as one batch. Copies,
-- so records retained by frozen reads or history keep what they said. The selected group is left
-- as it is: the action that handed it on selects the group again under its new leader.
function E.FollowLeader(heirs,context)
    local session=EditMode.Session
    if not heirs or not session or session.context~=context then return end
    local changed={}
    for _,record in pairs(session.observations or {}) do
        local leader=record.context==context and record.groupLeader and heirs[record.groupLeader]
        if leader then
            local updated={};for k,v in pairs(record) do updated[k]=v end
            updated.groupLeader,updated.groupCount,updated.groupName=leader,nil,nil
            if getmetatable(record)==recordMeta then
                -- Its raw fields are built again from the new leader when next read.
                rawset(updated,"raw",nil);setmetatable(updated,recordMeta)
            elseif record.raw then
                updated.raw={};for k,v in pairs(record.raw) do updated.raw[k]=v end
                updated.raw[19]=leader
            end
            changed[#changed+1]=updated
        end
    end
    publishAll(changed)
end
function E.Edit(targets,options,callback)
    -- Preparation can span frames. Freeze values so a later gesture cannot change the sent edit.
    local frozen={}; for k,v in pairs(options) do frozen[k]=v end
    if options.values then
        frozen.values={}
        for i,value in ipairs(options.values) do
            local copy={}; for k,v in pairs(value) do copy[k]=v end
            if value.pose then copy.pose={}; for k,v in pairs(value.pose) do copy.pose[k]=v end end
            frozen.values[i]=copy
        end
    end
    options=frozen
    options.setGroupAdd=nil
    local list=targets and (targets.records or targets.targets)
    if not options.setTarget and not setRoute(targets,options) and
        ((list and #list>W.MaxTargets and not targets.group) or
         (options.action=="Create" and options.values and #options.values>W.MaxTargets)) then
        if not groupAddRoute(targets,options) then return E.EditChunks(targets,options,callback) end
        options.setGroupAdd=true
    end
    -- A set GroupAdd's targets and the records held of them, leader first (see the route below).
    local joining
    -- goesThrough: a released edit (Session:GoesThrough) that clearing the selection or changing
    -- click mode does not cancel, also while it is still being prepared (InteractionLifecycle).
    local operation={context=EditMode.GetOperationContext(),status="queued",objectService=true,
        world=tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0,goesThrough=options.goesThrough or nil}
    -- What a refusal is about, so its code can be shown in plain words (EditMode.ReasonText).
    operation.reasonContext={action=options.action,restore=options.restore or nil,byDisplay=options.displayId or nil,
        nearest=options.nearest or nil,group=targets and targets.group and true or nil}
    local function deliver(reply,status,reason,final)
        if operation.finished then return end
        -- options.beforeReply(operation): work the caller still owes for an earlier reply, done
        -- before a later one changes this operation (a set move's records still being built).
        if options.beforeReply and status~="applied" then options.beforeReply(operation) end
        if operation.finished then return end
        if not EditMode.ContextMatches(operation.context) then
            if not operation.dispatched then reply,status,reason=nil,"cancelled","context-changed"
            else reply,status,reason=nil,"unknown","context-changed" end
        end
        operation.statusCode=reason
        if (options.setTarget or options.setRoute) and status=="rejected" and (reason=="Busy" or reason=="Stale") then
            E.ForgetSet()
        end
        if operation.dispatched and not options.setTarget and not operation.setForgotten then
            operation.setForgotten=true
            E.ForgetEdited(options.action,operation.snapshot and operation.snapshot.records)
        end
        if operation.dispatched and status=="rejected" and reason=="Busy" then
            reason="The server is busy. Try again in a moment."
        end
        operation.status,operation.reason=status,reason
        -- Objects the server has removed are held from the first reply that says so. The service
        -- sends one mutation at a time, so an edit queued behind this Delete is checked after it.
        -- A Delete that did not happen gives its objects back; a confirmed one keeps only the
        -- objects it deleted (a set job can skip members).
        -- The runtime hides them from the same reply on (hideDeleting).
        if options.action=="Delete" and operation.dispatched then
            local held=operation.snapshot and operation.snapshot.records
            if status=="rejected" or status=="cancelled" or (status=="unknown" and final) then
                holdDeleting(held,false);hideDeleting(held,false)
            elseif status=="applied" then holdDeleting(held,true);hideDeleting(held,true)
            elseif status=="confirmed" then
                holdDeleting(reply and reply.records or held,true)
                hideDeleting(reply and reply.records or held,true,DeletedGrace)
                if reply and reply.records then keepDeleted(held,reply.records) end
            end
        end
        -- Set and paged jobs report member counts instead of records.
        if reply and reply.total then
            operation.total,operation.applied,operation.skipped,operation.kept=reply.total,reply.applied,reply.skipped,reply.kept
        end
        if reply and reply.records then
            for _,r in ipairs(reply.records) do
                if not r.partial and not converted(r) then E.Record(r,operation.context) end
                if options.action=="Delete" and status=="confirmed" then
                    local service=EditMode.ObjectService
                    if service.Feature and service:Feature(W.Feature.DeleteRestore) then r.restoreSpawn=r.spawn end
                end
            end
            operation.records=reply.records; operation.observation=reply.records[1]
        end
        -- The server's report of handed-on groups is final even when some members were skipped.
        -- One reply lists at most 4,000; heirsTotal counts the groups it could not name as well.
        if options.action=="Delete" and status=="confirmed" and reply and EditMode.History and EditMode.History.ObjectsDeleted then EditMode.History:ObjectsDeleted(reply.records) end
        if options.action=="Delete" and reply and (status=="confirmed" or (status=="unknown" and final)) then
            operation.heirs=successions(reply,operation.snapshot)
            local listed=0
            for _ in pairs(reply.heirs or {}) do listed=listed+1 end
            operation.heirsTotal=reply.heirsTotal
            operation.heirsComplete=not reply.heirsTotal or reply.heirsTotal<=listed
            -- Only a confirmed result says which members are gone.
            if options.force then
                E.FollowSuccession(operation.heirs,operation.snapshot,operation.context,operation.heirsComplete,
                    status=="confirmed" and reply.records or nil)
            end
        end
        -- A final "unknown" retires the request: no later status arrives and the outcome stays unconfirmed.
        operation.outcomeUnknown=status=="unknown" and final==true or nil
        operation.finished=status=="confirmed" or status=="rejected" or status=="cancelled" or operation.outcomeUnknown==true
        if operation.finished and EditMode.InteractionLifecycle then EditMode.InteractionLifecycle.Untrack(operation) end
        -- A paged job's applied reply only says it was queued; its members are checked afterwards.
        operation.provisional=status=="applied" and reply and reply.provisional or nil
        operation.historyMutationSucceeded=status=="confirmed" or (status=="applied" and not operation.provisional)
        operation.historyMutationUncertain=status=="unknown"
        -- A promote or merge hands other members to a new leader, which the records the session
        -- holds of them do not show. Records read before any group-structure edit (from its applied
        -- reply on), or before a deletion that may have handed on or dissolved groups it could not
        -- name, stop standing in for a read (E.GroupsChangedAt).
        if groupStructure[options.action] and (status=="applied" or status=="confirmed" or status=="unknown") then
            noteGroupChanges(options.action,operation.snapshot,reply,options.setGroupAdd and options.leader or nil)
        elseif options.action=="Delete" and (operation.heirsComplete==false or (options.force and status=="unknown")) then
            noteGroupChanges()
        end
        if status=="confirmed" and options.action=="GroupClear" then
            local before=operation.snapshot and operation.snapshot.records and operation.snapshot.records[1]
            if before then E.ClearGroupMembership(before.groupLeader,operation.context) end
        end
        -- The reply of a promote or merge carries only the objects it named, so the members the
        -- session knows (the former leader among them) follow their new leader here. Otherwise the
        -- former leader, selected alone, still showed as the leader and could not be removed.
        if status=="confirmed" and (options.action=="GroupPromote" or options.action=="GroupMerge") then
            E.FollowLeader(E.HandedOn(options.action,operation.snapshot),operation.context)
        end
        if options.action=="Create" or options.action=="Copy" then
            operation.createdSpawn=operation.observation and operation.observation.spawn
            if EditMode.History and EditMode.History.CreationStatus and not options.historyReplay then EditMode.History:CreationStatus(operation,options,status) end
        end
        if callback then callback(operation,status) end
        -- A caller that finished the edit at its applied reply already published these records.
        -- A saved group's records publish over several frames (publishPaced).
        if status=="confirmed" and options.action~="Delete" and operation.records and not operation.publishedEarly then
            publishPaced(operation.records,operation)
        end
    end
    operation.cancel=function() deliver(nil,"cancelled","cancelled") end
    if EditMode.InteractionLifecycle and not EditMode.InteractionLifecycle.Track(operation) then return operation end
    local function validate(snapshot)
        if operation.cancelled then return false,"cancelled","cancelled" end
        if not EditMode.ContextMatches(operation.context) or
            operation.world~=(tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0) then return false,"cancelled","context-changed" end
        if options.validate and not options.validate(snapshot) then return false,"rejected","stale" end
        if options.action=="Patch" and snapshot and E.Deleting(snapshot.records,snapshot.created) then return false,"cancelled","deleted" end
        -- Caller validation may cancel this edit or change its context synchronously.
        if operation.cancelled then return false,"cancelled","cancelled" end
        if not EditMode.ContextMatches(operation.context) or
            operation.world~=(tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0) then return false,"cancelled","context-changed" end
        return true
    end
    local function dispatch(snapshot)
        if operation.dispatchStarted then return end
        operation.dispatchStarted=true
        local valid,status,reason=validate(snapshot)
        if not valid then deliver(nil,status,reason); return end
        operation.snapshot=snapshot
        -- With LeaderSuccession every deletion may include a leader: Force hands its group to the
        -- nearest member the deletion keeps, and changes nothing for other objects. A saved-group
        -- deletion removes the whole group instead.
        local service=EditMode.ObjectService
        if options.action=="Delete" and not (snapshot and snapshot.group) and
            service.ServerFeature and service:ServerFeature(W.Feature.LeaderSuccession) then options.force=true end
        operation.force=options.force
        -- Modify can deliver a reply synchronously. Cancellation and duplicate callbacks
        -- must already see that this one dispatch attempt has begun.
        operation.dispatched,operation.modifySentAt=true,GetTime()
        -- A set action changes what the set holds as each member's baseline: records read or computed
        -- before it no longer stand in for a read (E.HeldGroup).
        local sets=E.Sets.current
        if options.setTarget and sets and snapshot and snapshot.set==sets.set then sets.jobs=(sets.jobs or 0)+1 end
        local reply=deliver
        if options.setGroupAdd then
            -- The job reports counts. Every member the set held is in the leader's group once the
            -- status is OK: applied members joined it, and the only members an OK job skips were in
            -- it already. So each member's record is the one held, led by the leader (joined). The
            -- leader's own record is read once afterwards, by its spawn: it is no member of the set,
            -- the editor may hold no record of it, and a new group changes its leader field. Should
            -- that read fail, the record held of it stands in, led by itself. Counts that do not
            -- cover the set are reported like a set deletion's: unconfirmed. Either way the set is
            -- forgotten once the job has run; a job refused whole (Conflict, Limit) keeps it.
            reply=function(result,status,reason,final)
                -- The job is queued before its members are checked: its final status can refuse it.
                if result and status=="applied" then result.provisional=true end
                local settled=status=="confirmed" or (status=="unknown" and final)
                if not result or not settled then deliver(result,status,reason,final);return end
                local complete=status=="confirmed" and result.total==#snapshot.records and
                    (result.applied or 0)+(result.skipped or 0)==result.total
                if not complete then
                    E.ForgetSet()
                    deliver(result,"unknown",status=="confirmed" and "set-mismatch" or reason,true);return
                end
                -- The members are a group's now, and what is edited next is rarely just them. The set
                -- is forgotten, as after a GroupAdd sent object by object (E.ForgetEdited), so the
                -- next selection uploads fresh instead of first removing these members from the
                -- set, 2,048 a request.
                E.ForgetSet()
                local leader,context=options.leader,operation.context
                local records,answered={},false
                local function build(first)
                    records[1]=first
                    buildPaced(#snapshot.records,function(i)
                        records[i+1]=joined(snapshot.records[i],leader,context)
                    end,function()
                        result.records=records
                        deliver(result,status,reason,final)
                    end,{register=true,spawnOf=function(i) return snapshot.records[i] and snapshot.records[i].spawn end})
                end
                E.Query({targets={{spawn=leader}},fresh=true},function(read,readStatus,_,readFinal)
                    if answered or operation.finished then return end
                    if readStatus=="unknown" and not readFinal then return end
                    answered=true
                    local r=readStatus=="confirmed" and read and read.records and read.records[1]
                    if r and r.spawn==leader and r.guid then build(r);return end
                    build(joined(joining.known[1],leader,context))
                end)
            end
        elseif options.setRoute then
            -- A whole-set action reports counts. Deleted members are the prepared records.
            -- Activation, state and appearance keep each member's incarnation, so their new
            -- records follow from the request; members recreated by a visibility or collision
            -- change are only re-identified. A new entry changes template data and is read back.
            -- An incomplete result leaves the set unverified, so the next edit uploads it again.
            reply=function(result,status,reason,final)
                local settled=status=="confirmed" or (status=="unknown" and final)
                if not result or not settled then deliver(result,status,reason,final);return end
                local complete=status=="confirmed" and result.total==#snapshot.records and
                    result.applied==result.total and (result.skipped or 0)==0
                if options.action=="Delete" then
                    if complete then
                        E.ForgetMembers(snapshot)
                        result.records=followHeirs(snapshot.records,result.heirs);deliver(result,status,reason,final);return
                    end
                    -- A job that skipped members changed since it checked them still deleted the
                    -- rest, and those left the set: what it still holds tells which went. A set
                    -- holding other members than these deleted objects no record names, so that
                    -- result stays unconfirmed.
                    if status=="unknown" and result.total==#snapshot.records and (result.skipped or 0)>0 and
                        result.applied+result.skipped==result.total then
                        E.SettleDeletion(snapshot,result,function(deleted)
                            E.ForgetSet()
                            if deleted then result.records=followHeirs(deleted,result.heirs);deliver(result,"confirmed",reason,true)
                            else deliver(result,status,reason,final) end
                        end)
                        return
                    end
                    E.ForgetSet()
                    deliver(result,"unknown",status=="confirmed" and "set-mismatch" or reason,true);return
                end
                if not complete then E.ForgetSet() end
                if options.action~="Patch" or not complete then deliver(result,status,reason,final);return end
                local fields=options.fields or 0
                local function finished(records,_,why)
                    if records then result.records=records else status,reason,final="unknown",why,true end
                    deliver(result,status,reason,final)
                end
                if W.Has(fields,8) then E.ReadSetBack(snapshot,options.setTargets,finished);return end
                local change=commonChange(options.values[1],fields)
                if W.Has(fields,256) or W.Has(fields,512) then
                    E.SettleSet(snapshot,options.setTargets,result,function() return change end,finished);return
                end
                local records={}
                for i,before in ipairs(snapshot.records) do records[i]=moved(before,before.guid,change,operation.context) end
                finished(records)
            end
        elseif options.action=="Delete" then
            -- A paged delete reports counts only; the deleted members are this snapshot's records.
            reply=function(result,status,reason,final)
                if result and result.total and not result.records and (status=="confirmed" or status=="unknown") then
                    result.records=followHeirs(snapshot.records,result.heirs)
                end
                deliver(result,status,reason,final)
            end
        end
        local service,sent,reason=EditMode.ObjectService
        -- A direct snapshot is the editor's own record: the server takes the objects by spawn.
        if snapshot and snapshot.direct then sent,reason=service:Edit(snapshot,options,reply)
        else sent,reason=service:Modify(snapshot,options,reply) end
        operation.request=sent
        if not sent then deliver(nil,"rejected",reason) end
    end
    local function modify(snapshot)
        local service=EditMode.ObjectService
        if snapshot and snapshot.group and #snapshot.records>W.MaxTargets and
            not (service.Feature and service:Feature(W.Feature.PagedJobs)) then
            deliver(nil,"rejected","This group is too large to change in one go on this realm.",true);return
        end
        dispatch(snapshot)
    end
    if options.action=="Create" then
        EditMode.ObjectService:Ensure(function(ready,reason)
            if ready then modify(nil) else deliver(nil,"rejected",reason) end
        end)
    elseif options.setGroupAdd then
        -- The selection set holds the members; the request names the leader, which need not be in
        -- it. The members' baseline is the records the session holds of them (or the caller's:
        -- targets.baseline before them, targets.held after), partial where there is none. A caller
        -- that validates gets what the chunked route gave it, every record with the leader first:
        -- the members it holds no record of are read, and the leader always is, since the server
        -- checks members against the set but the leader only for whether it can lead.
        local list=targets.targets
        local known=E.KnownRecords(list,targets.baseline,targets.held)
        local members,records={},{}
        for i=2,#list do members[i-1]={spawn=list[i].spawn,guid=list[i].guid};records[i-1]=known[i] end
        joining={list=list,known=known}
        local callerValidate=options.validate
        options.setTarget,options.setTargets,options.leader,options.noContinuity=true,members,list[1].spawn,true
        if callerValidate then
            options.validate=function()
                return callerValidate({records=known,chunked=true,snapshot=W.Zero,total=#known,
                    context=EditMode.ObjectService.context,created=GetTime()})
            end
        end
        local function prepare()
            operation.query=E.PrepareSet(members,function(snapshot,status,reason,final)
                if status~="confirmed" then deliver(nil,status,reason,final);return end
                modify(snapshot)
            end,records)
        end
        local missing={}
        if callerValidate then
            missing[1]=1
            for i=2,#known do if known[i].partial then missing[#missing+1]=i end end
        end
        if #missing==0 then prepare()
        else
            local refs={}
            for n,i in ipairs(missing) do refs[n]={spawn=list[i].spawn,guid=list[i].guid} end
            operation.query=E.Query({targets=refs},function(snapshot,status,reason,final)
                if operation.finished or operation.cancelled then return end
                if status~="confirmed" then deliver(nil,status,reason,final);return end
                for n,i in ipairs(missing) do
                    local r=snapshot.records[n]
                    if not r or r.spawn~=list[i].spawn or (list[i].guid and not Records.SameGuid(r.guid,list[i].guid)) then
                        deliver(nil,"rejected","Stale",true);return
                    end
                    known[i]=r
                    if i>1 then records[i-1]=r;members[i-1].guid=r.guid end
                end
                prepare()
            end)
        end
    elseif setRoute(targets,options) then
        -- Several exact objects with one common action go to the server as one set request.
        -- A caller's frozen snapshot is the baseline; otherwise the session's own records are,
        -- with any the caller supplies (targets.baseline before them, targets.held after).
        local list,records=targets.targets,targets.snapshot and targets.records
        if records then
            list={}; for i,r in ipairs(records) do list[i]={spawn=r.spawn,guid=r.guid} end
        else records=E.KnownRecords(list,targets.baseline,targets.held) end
        options.setTarget,options.setRoute,options.setTargets=true,true,list
        local function prepare()
            local function prepared(snapshot,status,reason,final)
                if status~="confirmed" then deliver(nil,status,reason,final);return end
                modify(snapshot)
            end
            -- targets.setGroup names the leader of a saved group whose loaded members these are, as
            -- just read and leader first: one AddGroup request makes them the set, and a group
            -- whose members changed since has them sent instead.
            if targets.setGroup and list[1] and list[1].spawn==targets.setGroup then
                operation.query=E.PrepareGroupSet(targets.setGroup,list,prepared,records)
            else operation.query=E.PrepareSet(list,prepared,records) end
        end
        -- A caller that checks member values (an appearance edit and its Undo) needs a record of
        -- every member. Read only the members the session holds no record of; with every record
        -- known nothing is read, and the server still refuses a changed member as Stale.
        local missing={}
        if options.validate then for i,r in ipairs(records) do if r.partial then missing[#missing+1]=i end end end
        if #missing==0 then prepare()
        else
            local refs={}
            for n,i in ipairs(missing) do refs[n]={spawn=list[i].spawn,guid=list[i].guid} end
            operation.query=E.Query({targets=refs},function(snapshot,status,reason,final)
                if operation.finished or operation.cancelled then return end
                if status~="confirmed" then deliver(nil,status,reason,final);return end
                for n,i in ipairs(missing) do
                    local r=snapshot.records[n]
                    if not r or r.spawn~=list[i].spawn or not Records.SameGuid(r.guid,list[i].guid) then
                        deliver(nil,"rejected","Stale",true);return
                    end
                    records[i]=r
                end
                prepare()
            end)
        end
    elseif targets and targets.direct then modify(targets)
    elseif targets and targets.snapshot then
        local service=EditMode.ObjectService
        if targets.group and #targets.records>W.MaxTargets and not (service.Feature and service:Feature(W.Feature.PagedJobs)) then
            deliver(nil,"rejected","This group is too large to change in one go on this realm.",true)
        else modify(targets) end
    else operation.query=E.Query(targets,function(snapshot,status,reason,final)
        if status=="confirmed" then modify(snapshot) else deliver(nil,status,reason,final) end
    end) end
    return operation
end
-- Readback is read-only in opcode mode; it never borrows the server selection.
function E.Read(target,onStatus)
    if target.context and not EditMode.ContextMatches(target.context) then return nil,"context-changed" end
    local op={objectService=true,status="running",context=EditMode.GetOperationContext()}
    if onStatus then onStatus(op,"running") end
    op.query=E.Query(target.isGroup and {group=target.spawn} or {targets={{spawn=target.spawn}}},
        function(snapshot,status,reason)
            if op.cancelled then return end
            op.status,op.reason,op.finished=status,reason,true
            if snapshot then
                op.observation=snapshot.records[1]
                -- One bulk publication: the clipboard and delete-undo caches settle once at its end.
                -- Every record lands before onStatus, which confirms an edit from the leader's.
                publishAll(snapshot.records)
            end
            if onStatus then onStatus(op,status) end
        end)
    return op
end
function E.Cancel(operation)
    if not operation then return true end
    if operation.finished then return false end
    if operation.cancelInteraction then return operation.cancelInteraction("cancelled") end
    if operation.dispatched or operation.request then return false end -- Sent mutations remain tracked by their original IDs.
    operation.cancelled=true
    if operation.query then operation.query.cancelled=true end
    if operation.cancel then operation.cancel() end
    return true
end
function E.Identify(target,callback,onFailure)
    local request={objectService=true}
    local context=EditMode.GetOperationContext()
    request.query=EditMode.ObjectService:Identity(target.guid,function(snapshot,status,reason)
        if snapshot then for _,record in ipairs(snapshot.records) do E.Record(record,context) end end
        if request.closed then return end
        request.closed=true
        request.reason=reason
        if status=="confirmed" and snapshot and #snapshot.records==1 and Records.SameGuid(target.guid,snapshot.records[1].guid) and target.context==EditMode.GetOperationContext() and target.world==tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) then
            -- Identifying the leader is not a replacement for the group's enumeration.
            if E.Ready() and not target.isGroup then target.serviceSnapshot=snapshot end
            callback(snapshot.records[1])
            E.Publish(snapshot.records[1])
        elseif status~="confirmed" and retryableRead[reason] then
            -- The session asks again later. Answers such as Missing or Forbidden stay final.
            request.retry=true
        end
        if status~="confirmed" and onFailure then onFailure(reason,status,request.retry==true) end
    end)
    return request
end
-- Busy (the server's work budget is spent) and a full local request queue say nothing about the
-- members. Their read is held, the session pauses its whole identification queue, and the same
-- read is sent again when the pause ends, without spending one of any member's tries. Charges taken
-- before a Busy are not refunded, so a read across several large saved groups can cost more than
-- the whole budget: one still Busy after a pause long enough for a full refill is split in halves,
-- as a Missing member's is. A single target always fits.
E.IdentifyRefillSeconds=4
local pausingRead={Busy=true,["queue-full"]=true}
-- Each caller owns a cancellation handle. A shared snapshot is never installed as
-- a one-member mutation baseline: its server token still refers to the full roster.
function E.IdentifyBatch(jobs,session)
    local context=EditMode.GetOperationContext()
    local requests={}
    for i,job in ipairs(jobs) do
        local request=job.request or {objectService=true}
        request.query={}
        requests[i]=request
        local guid=type(job.target.guid)=="table" and job.target.guid or {}
        job.guid={guid[1],guid[2],guid[3],guid[4]}
    end
    local queue={jobs}
    local owner=session or EditMode.Session
    -- A member respawned, interrupted or dropped since this batch began is neither asked about
    -- nor published: its old GUID can only answer Missing, and a late answer for it would put
    -- the old incarnation back over a newer selection of the same spawn.
    local function retired(job)
        local target,current=job.target,EditMode.Session
        return target.interrupted or (current and owner and current~=owner) or
            (owner and target.generation and owner.targets[target.generation]~=target) or
            (type(target.guid)=="table" and not Records.SameGuid(target.guid,job.guid))
    end
    local function finish(job,record,status,reason)
        local request=job.request
        if request.closed or request.query.cancelled then return end
        if status=="confirmed" and retired(job) then status,reason,record="cancelled","identity-changed",nil end
        request.closed,request.reason=true,reason
        -- A session's identification pass sleeps while its reads are in flight; an answer wakes it.
        if owner then owner.identifyReplies=(owner.identifyReplies or 0)+1 end
        local target=job.target
        if status=="confirmed" and record and Records.SameGuid(target.guid,record.guid) and
            target.context==EditMode.GetOperationContext() and context==target.context and
            target.world==tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) then
            E.Record(record,context)
            job.callback(record)
            E.Publish(record)
        elseif status=="confirmed" then
            request.reason,request.retry="identity-changed",true
        elseif retryableRead[reason] then request.retry=true end
        if status~="confirmed" and job.onFailure then job.onFailure(reason,status,request.retry==true) end
    end
    for i,job in ipairs(jobs) do job.request=requests[i] end
    -- Only the session's own identification pass holds reads; it sends them again.
    local holder=session and session.HoldIdentification and session
    local held=false
    local function release()
        if held then held=false;holder:ReleaseIdentification(queue) end
    end
    local nextRead
    nextRead=function()
        local group=table.remove(queue,1)
        if not group then release();return end
        local active,guids={},{}
        for _,job in ipairs(group) do
            if not job.request.closed and not job.request.query.cancelled then
                if retired(job) then
                    finish(job,nil,"cancelled","identity-changed")
                else
                    active[#active+1]=job;guids[#guids+1]=job.guid
                end
            end
        end
        if #active==0 then nextRead();return end
        if context~=EditMode.GetOperationContext() then
            for _,job in ipairs(active) do finish(job,nil,"cancelled","context-changed") end
            nextRead();return
        end
        EditMode.ObjectService:Identities(guids,function(snapshot,status,reason)
            if holder and status=="rejected" and pausingRead[reason] then
                local now=holder.options.now()
                local since=group.busySince or now
                if #active>1 and now-since>=E.IdentifyRefillSeconds then
                    local left,right={},{}
                    for i,job in ipairs(active) do
                        local half=i<=math.floor(#active/2) and left or right
                        half[#half+1]=job
                    end
                    table.insert(queue,1,right);table.insert(queue,1,left)
                else
                    active.busySince=since;table.insert(queue,1,active)
                end
                held=true
                holder:HoldIdentification(queue,nextRead)
                return
            end
            release()
            if status=="rejected" and (reason=="Missing" or reason=="Stale" or reason=="invalid-guid") and #active>1 then
                -- One removed child must not deny identities to the surviving selection.
                -- Split only reads, sequentially.
                local left,right={},{}
                for i,job in ipairs(active) do
                    local half=i<=math.floor(#active/2) and left or right
                    half[#half+1]=job
                end
                table.insert(queue,1,right);table.insert(queue,1,left)
            else
                local records={}
                for _,record in ipairs(snapshot and snapshot.records or {}) do records[table.concat(record.guid,":")]=record end
                presenting(inBatch,EditMode.Session,function()
                    for _,job in ipairs(active) do
                        local record=status=="confirmed" and records[table.concat(job.guid,":")] or nil
                        finish(job,record,status,reason)
                    end
                end)
            end
            nextRead()
        end)
    end
    nextRead()
    return requests
end
-- Presents a record the session has already observed: selected-object data and the
-- clipboard and delete-undo caches.
local function present(session,record)
    local target=session.targets[session.foreground]
    if target and not target.interrupted and target.spawn==record.spawn and Records.SameGuid(target.guid,record.guid) and
        EditMode.GetSelectionToken()==target.generation then OPLastSelectedObjectData=record.raw end
    local deferred=presentDepth>0
    if EditMode.ObserveClipboardRecord then EditMode.ObserveClipboardRecord(record,deferred) end
    if EditMode.DeleteUndo then EditMode.DeleteUndo:Remember(record.raw,deferred) end
end
function E.Publish(record)
    local session=EditMode.Session
    if not session or record.context~=session.context then return end
    session:Observe(record)
    present(session,record)
end
-- A partial record (identity and pose, no display data) completes the session's bindings and
-- updates the pose of a record it holds of that incarnation; nothing displays it.
function E.PublishIdentity(record)
    local session=EditMode.Session
    if not session or record.context~=session.context or not session.ObserveIdentity then return end
    session:ObserveIdentity(record)
end
-- Records read for display only (a saved group's members) refresh the session's bounded
-- observation cache in one batch, without presenting them as the selection. They refresh the
-- records it holds and add others only while it has room: a display read never retires one.
-- selecting: the records are of objects about to join the selection, which would otherwise read
-- each of them again; they are all kept, as the session keeps the records it reads.
function E.ObserveAll(records,selecting)
    local session=EditMode.Session
    if not session or not session.Observe or not records or #records==0 then return end
    local held,room=session.observations or {},session.ObservationRoom
    inBatch(session,function()
        for _,r in ipairs(records) do
            if r.context==session.context and (selecting or held[r.spawn] or not room or room(session)>0) then session:Observe(r) end
        end
    end)
end
function E.CommitMetadata(op)
    -- Batch index and count are 32 bits wide.
    local bytes=native(3,op.id,1)
    if type(bytes)~="string" or #bytes~=44 then return end
    local r=W.Reader(bytes)
    op.batch=r:Take(8); op.batchIndex=r:UInt(4); op.batchCount=r:UInt(4)
    op.baseline={}
    for _,k in ipairs(keys) do op.baseline[k]=r:Float() end
    if op.batch==W.Zero then op.batch=nil end
end
local placeKeys={"x","y","z","scale"}
function E.SamePose(a,b)
    if not a or not b then return false end
    for _,k in ipairs(placeKeys) do
        local tolerance=k=="scale" and math.max(.0000001,math.abs(a[k] or 0)*.000001) or math.max(.002,math.abs(a[k] or 0)*.0000002)
        if not a[k] or not b[k] or math.abs(a[k]-b[k])>tolerance then return false end
    end
    if not a.rx or not b.rx then return false end
    local aa,bb={EditMode.e2q(a.rx,a.ry,a.rz)},{EditMode.e2q(b.rx,b.ry,b.rz)}
    local direct,opposite=0,0
    for i=1,4 do direct=direct+(aa[i]-bb[i])^2; opposite=opposite+(aa[i]+bb[i])^2 end
    return math.min(direct,opposite)<.00000001
end
-- Squared distance between the quaternions of two rotations (given in degrees), either sign.
local function turnDistance(a,b)
    local aa,bb={EditMode.e2q(a.rx,a.ry,a.rz)},{EditMode.e2q(b.rx,b.ry,b.rz)}
    local direct,opposite=0,0
    for i=1,4 do direct=direct+(aa[i]-bb[i])^2; opposite=opposite+(aa[i]+bb[i])^2 end
    return math.min(direct,opposite)
end
-- The server sends each object's rotation to clients packed, and near a half-turn (a piece
-- flipped 180 degrees, a wall stood on its side) the client draws it up to 0.16 degrees off
-- what is stored. Gestures start from what is drawn. A gesture that did not turn or scale its
-- objects therefore sends neither: each keeps its stored rotation and scale. Sending the drawn
-- rotation back re-saved every piece of a Grab at a slightly different angle, which opened gaps
-- between pieces that were flush. Below about 0.001 degrees a gesture has not turned anything.
local unturned=1e-10
local function keepStored(operations,values,fields,records)
    if not W.Has(fields,1) or not (W.Has(fields,2) or W.Has(fields,4)) then return fields end
    local turned,scaled=false,false
    for i,op in ipairs(operations) do
        local b,v,r=op.baseline,values[i],records and records[i]
        if not (b and v and r and b.rx and v.rx and r.rx and r.ry and r.rz and r.scale and b.scale and v.scale) then return fields end
        if turnDistance(b,v)>unturned then turned=true end
        if math.abs(v.scale-b.scale)>math.abs(b.scale)*.000001 then scaled=true end
    end
    turned,scaled=turned or not W.Has(fields,2),scaled or not W.Has(fields,4)
    for i,op in ipairs(operations) do
        local v,r,p=values[i],records[i],op.pose
        if not turned then v.rx,v.ry,v.rz=r.rx,r.ry,r.rz; if p then p.rx,p.ry,p.rz=r.rx,r.ry,r.rz end end
        if not scaled then v.scale=r.scale; if p then p.scale=r.scale end end
    end
    return fields-(turned and 0 or 2)-(scaled and 0 or 4)
end
E.KeepStored=keepStored
-- Selection sets. The server holds the multi-selection; a transform names the set and sends
-- one pivot pose, so a commit no longer lists every member or stops at the 256-target packet.
-- The cache mirrors the server set by spawn and incarnation, so an unchanged selection uploads
-- nothing before its next edit. The server checks every member against the world before a set
-- action changes anything, so no edit reads the set first. A completed move is computed here
-- with the server's own formula; only members recreated by it need their new incarnations read.
local Sets={current=nil}
E.Sets=Sets
-- The same text as table.concat of the four words, without a table per member.
local function guidKey(guid)
    if not guid then return "" end
    local a,b,c,d=guid[1],guid[2],guid[3],guid[4]
    if a and b and c and d then return a..":"..b..":"..c..":"..d end
    return table.concat({a,b,c,d},":")
end
function E.SetsReady()
    local service=EditMode.ObjectService
    return E.Ready() and service.Feature and service:Feature(W.Feature.Sets) or false
end
function E.ForgetSet() Sets.current=nil end
local groupActions={GroupAdd=true,GroupRemove=true,GroupClear=true,GroupPromote=true,GroupMerge=true}
-- A per-object edit changes its objects behind the server set, which keeps validating each member
-- as it captured it: joining a group changes every member's leader but not its incarnation, so
-- the next set action would be refused as Stale. Once such an edit is sent, its objects stop
-- matching the mirror, and the next preparation sends them again so the server recaptures them.
-- A group action can also change members it does not list, and a membership reply still in
-- flight would restore an entry, so either forgets the set instead.
function E.ForgetEdited(action,records)
    local state=Sets.current
    if not state then return end
    if groupActions[action] then E.ForgetSet();return end
    for _,r in ipairs(records or {}) do
        if state.members[r.spawn] then
            if (state.pending or 0)>0 then E.ForgetSet();return end
            state.members[r.spawn]="edited"
        end
    end
end
-- Reads every page of the set into a spawn-indexed map of service records.
local function readSet(state,callback)
    local service,context=EditMode.ObjectService,EditMode.GetOperationContext()
    local bySpawn,count={},0
    local function page(offset)
        service:Set({op="Read",set=state.set,offset=offset},function(reply,status,reason)
            if Sets.current~=state then callback(nil,"cancelled","set-replaced");return end
            if status~="confirmed" then callback(nil,status,reason);return end
            if reply.offset~=count then callback(nil,"rejected","invalid-page");return end
            state.total=reply.total
            for _,r in ipairs(reply.records) do
                E.Record(r,context); bySpawn[r.spawn]=r; count=count+1
            end
            if count<reply.total then page(count) else callback(bySpawn,"confirmed",nil,reply.total) end
        end)
    end
    page(0)
end
-- Aligns set records with the caller's targets and refreshes the cache's incarnations.
local function aligned(state,targets,bySpawn,total,exact)
    if total~=#targets then return end
    local records={}
    for i,t in ipairs(targets) do
        local r=bySpawn[t.spawn]
        if not r or (exact and not Records.SameGuid(r.guid,t.guid)) then return end
        records[i]=r
    end
    for _,r in ipairs(records) do state.members[r.spawn]=guidKey(r.guid) end
    return records
end
-- Reads the set's current incarnations: spawn and GUID only, in pages of 2,048.
local function readIdentities(state,callback)
    local service=EditMode.ObjectService
    local bySpawn,count,revision={},0,nil
    local function page(offset)
        service:Set({op="Identities",set=state.set,offset=offset},function(reply,status,reason)
            if Sets.current~=state then callback(nil,"cancelled","set-replaced");return end
            if status~="confirmed" then callback(nil,status,reason);return end
            if reply.offset~=count or (revision and reply.revision~=revision) then callback(nil,"rejected","invalid-page");return end
            revision,state.total=reply.revision,reply.total
            for _,r in ipairs(reply.identities) do bySpawn[r.spawn]=r.guid; count=count+1 end
            if count<reply.total then page(count) else callback(bySpawn,"confirmed",nil,reply.total) end
        end)
    end
    page(0)
end
-- Sends one membership request and applies its reply to the mirror, whoever sent it and whether
-- or not its sender still waits: a confirmed request changed the server set. Any other outcome
-- (no answer, a reset that dropped a reply the server already applied) leaves the mirror
-- unverified, so the next preparation starts a fresh set. apply, when given, replaces the
-- per-target update.
local function sendMembership(state,request,handle,onReply,apply)
    state.pending=(state.pending or 0)+1
    EditMode.ObjectService:Set(request,function(reply,status,reason)
        state.pending=state.pending-1
        if Sets.current==state then
            if status=="confirmed" then
                -- Counted, so a read under way can tell the set changed meanwhile (E.QueryGroup).
                state.set,state.total,state.changes=reply.set,reply.total,(state.changes or 0)+1
                if apply then apply(reply) else
                    local refused={}
                    for _,r in ipairs(reply.rejected or {}) do refused[r.spawn]=true end
                    for _,t in ipairs(request.targets) do
                        -- A spawn the server could not remove was not in the set either.
                        if request.op=="Remove" then state.members[t.spawn]=nil
                        elseif not refused[t.spawn] then state.members[t.spawn]=guidKey(t.guid) end
                    end
                end
            else state.unverified=true end
        end
        onReply(reply,status,reason)
        if state.pending==0 and state.waiting then
            local waiting=state.waiting; state.waiting=nil
            for _,resume in ipairs(waiting) do resume() end
        end
    end,handle)
end
-- Makes the server set hold exactly these targets, sending only the membership difference.
-- records (in target order) are the caller's baseline and become the snapshot's records; the
-- server refuses the action as Stale if any member no longer matches the world. A cancelled
-- preparation sends nothing more, but its requests in flight still reach the mirror, so the
-- next preparation waits for them before it diffs. The last reply's member count must equal
-- the targets; a mirror that disagrees is abandoned for a fresh set.
function E.PrepareSet(targets,callback,records,handle)
    local service=EditMode.ObjectService
    handle=handle or {cancelled=false}
    local state,fresh,begin
    local function fail(status,reason)
        if Sets.current==state then Sets.current=nil end
        callback(nil,status,reason)
    end
    local function finish()
        if handle.cancelled then return end
        if state.unverified or state.total~=#targets then
            if fresh then fail("rejected","stale");return end
            fresh=true
            state={members={},context=service.context}; Sets.current=state
            begin();return
        end
        callback({snapshot=state.set,set=state.set,context=state.context,created=service.options.now(),
            records=records or targets,total=#targets},"confirmed")
    end
    local function sync()
        local wanted,removes,adds={}, {}, {}
        for _,t in ipairs(targets) do
            wanted[t.spawn]=true
            if state.members[t.spawn]~=guidKey(t.guid) then adds[#adds+1]={spawn=t.spawn,guid=t.guid} end
        end
        for spawn in pairs(state.members) do if not wanted[spawn] then removes[#removes+1]={spawn=spawn} end end
        -- A set given other members no longer holds a saved group as AddGroup found it.
        if #removes>0 or #adds>0 then state.group=nil end
        local steps={}
        for i=1,#removes,W.MaxSetChunk do
            local chunk={}; for j=i,math.min(#removes,i+W.MaxSetChunk-1) do chunk[#chunk+1]=removes[j] end
            steps[#steps+1]={op="Remove",targets=chunk}
        end
        for i=1,#adds,W.MaxSetChunk do
            local chunk={}; for j=i,math.min(#adds,i+W.MaxSetChunk-1) do chunk[#chunk+1]=adds[j] end
            steps[#steps+1]={op="Add",targets=chunk}
        end
        local function step(index)
            if handle.cancelled then return end
            local request=steps[index]
            if not request then finish();return end
            if not state.set and request.op~="Add" then step(index+1);return end
            request.set=state.set
            sendMembership(state,request,handle,function(reply,status,reason)
                if handle.cancelled then return end
                if Sets.current~=state then callback(nil,"cancelled","set-replaced");return end
                if status~="confirmed" then fail(status,reason);return end
                local refused=request.op=="Add" and reply.rejected and reply.rejected[1]
                if refused then fail("rejected",W.Status.Forbidden==refused.status and "Forbidden" or "Missing");return end
                step(index+1)
            end)
        end
        step(1)
    end
    begin=function()
        if handle.cancelled then return end
        state=Sets.current
        if not state or state.context~=service.context or state.unverified then
            state={members={},context=service.context}; Sets.current=state
        end
        if (state.pending or 0)>0 then
            state.waiting=state.waiting or {}
            state.waiting[#state.waiting+1]=begin
            return
        end
        sync()
    end
    begin()
    return handle
end
-- Makes the server set hold a saved group's loaded members the way the gobject group commands
-- find them: one AddGroup request names the leader instead of sending every member. targets and
-- records are the group as just read, leader first. A server that refuses AddGroup, or a group
-- whose loaded members changed since that read, has the members sent instead.
function E.PrepareGroupSet(leader,targets,callback,records)
    local service=EditMode.ObjectService
    local state=Sets.current
    if state and state.context==service.context and state.set and not state.unverified and (state.pending or 0)==0 then
        -- The set already holds exactly this group: nothing to send.
        local held=0
        for _ in pairs(state.members) do held=held+1 end
        local exact=held==#targets
        for _,t in ipairs(targets) do if not exact then break end; exact=state.members[t.spawn]==guidKey(t.guid) end
        if exact then return E.PrepareSet(targets,callback,records) end
    end
    local handle={cancelled=false}
    -- group: the saved group the set holds, until other members are sent to it (PrepareSet).
    state={members={},context=service.context,group=leader}; Sets.current=state
    sendMembership(state,{op="AddGroup",leader=leader},handle,function(reply,status,reason)
        if handle.cancelled then return end
        if Sets.current~=state then callback(nil,"cancelled","set-replaced");return end
        if status=="confirmed" and not state.unverified then
            callback({snapshot=state.set,set=state.set,context=state.context,created=service.options.now(),
                records=records or targets,total=#targets},"confirmed")
            return
        end
        Sets.current=nil
        if status~="confirmed" and status~="rejected" then callback(nil,status,reason);return end
        -- The fallback shares this handle, so cancelling the group's preparation stops it too.
        handle.fallback=E.PrepareSet(targets,callback,records,handle)
    end,function(reply)
        -- The server found the loaded members itself; they are the ones just read only when it
        -- found as many and refused none.
        if reply.total==#targets and #(reply.rejected or {})==0 then
            for _,t in ipairs(targets) do state.members[t.spawn]=guidKey(t.guid) end
        else state.unverified=true end
    end)
    return handle
end
-- A saved group's records can stand in for a read before a move, Undo or Redo of the group while
-- the selection set still holds exactly those members and its baselines are no newer than the
-- records: a set action is then refused as Stale if any member changed since either, and nothing
-- moves. snapshot.groupSet names that set and snapshot.groupJobs how many set actions had been sent
-- through it. Both are set by a read sent after the set took its baselines (E.QueryGroup) and by the
-- records a set move or replay of the group computed, which are what the set holds after it. A set
-- replaced, forgotten or changed since (another selection's set, an edit of one member, a group
-- change, another set action) no longer matches, and the group is read again.
local function heldBySet(snapshot)
    local state=snapshot and snapshot.groupSet
    local service=EditMode.ObjectService
    if not state or Sets.current~=state or state.unverified or (state.pending or 0)>0 or not state.set or
        state.context~=service.context or snapshot.groupJobs~=(state.jobs or 0) then return false end
    local records=snapshot.records
    if type(records)~="table" or #records<2 or state.total~=#records then return false end
    local count=0
    for _ in pairs(state.members) do count=count+1 end
    if count~=#records then return false end
    local context=EditMode.GetOperationContext()
    for _,r in ipairs(records) do
        if r.partial or not r.guid or r.context~=context or state.members[r.spawn]~=guidKey(r.guid) then return false end
    end
    return true
end
-- Names the selection set as the one snapshot's records stand in for, when it holds exactly them.
function E.TagGroupSet(snapshot)
    local state=Sets.current
    if not snapshot or not state then return snapshot end
    snapshot.groupSet,snapshot.groupJobs=state,state.jobs or 0
    if not heldBySet(snapshot) then snapshot.groupSet,snapshot.groupJobs=nil,nil end
    return snapshot
end
-- The group records a target holds that can stand in for a read (heldBySet), newest first.
function E.HeldGroup(target,leader)
    if not target or target.interrupted or target.groupRetired or target.spawn~=leader then return end
    for _,snapshot in ipairs({target.serviceSnapshot or false,target.previewSnapshot or false}) do
        local first=snapshot and snapshot.group==leader and snapshot.records and snapshot.records[1]
        if first and first.spawn==leader and Records.SameGuid(first.guid,target.guid) and heldBySet(snapshot) then
            return snapshot
        end
    end
end
-- Reads a saved group's members with a read sent after the selection set took its baselines, so the
-- records are no older than those baselines. A set that already holds this group (state.group: from
-- an earlier AddGroup) took them before; otherwise AddGroup first makes a new set hold the group's
-- loaded members, captured as they are. The read is one of its own, never one already under way.
-- When the set holds exactly the members read, the snapshot is tagged (snapshot.groupSet); a new
-- set mirrors the read when AddGroup found as many members and refused none. A set changed during
-- the read, or a set action sent through it meanwhile, leaves the read untagged, as does an edit or
-- set preparation under way at the start (its set is not replaced): the group is then read plainly,
-- as without sets. The handle's query is the step under way, so cancelling the handle stops it.
function E.QueryGroup(options,callback)
    local service=EditMode.ObjectService
    local current=Sets.current
    if not options.group or not E.SetsReady() or type(service.Set)~="function" or
        (service.MutationInFlight and service:MutationInFlight()) or
        (service.mutations and #service.mutations>0) or (current and (current.pending or 0)>0) then
        return E.Query(options,callback)
    end
    local handle={cancelled=false}
    local function read(state,added)
        if handle.cancelled then return end
        local changes,jobs=state and state.changes,state and state.jobs or 0
        local own={};for k,v in pairs(options) do own[k]=v end;own.fresh=true
        handle.query=E.Query(own,function(snapshot,status,reason,final)
            if handle.cancelled then return end
            local records=status=="confirmed" and snapshot and snapshot.records
            if state and records and #records>0 and Sets.current==state and state.changes==changes and
                not state.unverified and (state.pending or 0)==0 and state.set then
                if added and added.total==#records and state.total==#records then
                    local members,valid={},true
                    for _,r in ipairs(records) do
                        if not r.spawn or not r.guid or members[r.spawn] then valid=false;break end
                        members[r.spawn]=guidKey(r.guid)
                    end
                    if valid then state.members=members end
                end
                snapshot.groupSet,snapshot.groupJobs=state,jobs
                if not heldBySet(snapshot) then snapshot.groupSet,snapshot.groupJobs=nil,nil end
            end
            callback(snapshot,status,reason,final)
        end,handle)
    end
    local edited=false
    if current and current.group==options.group then
        for _,key in pairs(current.members) do if key=="edited" then edited=true;break end end
    end
    if current and current.group==options.group and current.set and not current.unverified and not edited and
        current.context==service.context then
        read(current)
        return handle
    end
    local state={members={},context=service.context,group=options.group}; Sets.current=state
    local added
    handle.query={cancelled=false}
    sendMembership(state,{op="AddGroup",leader=options.group},handle.query,function(_,status)
        if handle.cancelled then return end
        read(status=="confirmed" and state or nil,added)
    end,function(reply)
        if #(reply.rejected or {})==0 then added={total=reply.total} else state.unverified=true end
    end)
    return handle
end
-- Reads the members' full records back in target order. Only an incomplete result or a server
-- without incarnation pages needs this; members that moved have new incarnations.
function E.ReadSetBack(snapshot,targets,callback)
    local state=Sets.current
    if not state or state.set~=snapshot.set then callback(nil,"cancelled","set-replaced");return end
    readSet(state,function(bySpawn,status,reason,total)
        if status~="confirmed" then
            if Sets.current==state then Sets.current=nil end
            callback(nil,status,reason);return
        end
        local records=aligned(state,targets,bySpawn,total,false)
        if not records and Sets.current==state then Sets.current=nil end
        callback(records,records and "confirmed" or "rejected",records and nil or "stale")
    end)
end
-- After a set action that may recreate its members (a move, or a visibility or collision change):
-- when every member was applied, compute each record from the request. A server that moves in
-- place reports when no member was recreated, so every incarnation is already known; otherwise
-- only the new incarnations are read. An incomplete result, or an older server, reads the full
-- records. changeOf(i) gives the fields that changed on member i, such as its final pose.
-- The records belong to the editing context, as every query's do. The set's own context is the
-- server connection's, which the session never publishes under.
function E.SettleSet(snapshot,targets,result,changeOf,callback)
    local state=Sets.current
    if not state or state.set~=snapshot.set then callback(nil,"cancelled","set-replaced");return end
    local service,context=EditMode.ObjectService,EditMode.GetOperationContext()
    local complete=result and result.total==#targets and result.applied==result.total and (result.skipped or 0)==0
    if complete and result.kept and service.ServerFeature and service:ServerFeature(W.Feature.MovesInPlace) then
        for i,t in ipairs(targets) do
            local before=snapshot.records[i]
            if not before or before.spawn~=t.spawn or not before.guid or state.members[t.spawn]~=guidKey(before.guid) then
                E.ReadSetBack(snapshot,targets,callback);return
            end
        end
        -- A large set's records are built over several frames (buildPaced).
        local records={}
        buildPaced(#targets,function(i)
            local before=snapshot.records[i]
            records[i]=moved(before,before.guid,changeOf(i) or {},context)
        end,function() callback(records,"confirmed") end,
            {register=true,spawnOf=function(i) return targets[i] and targets[i].spawn end})
        return
    end
    if not complete or not (service.Feature and service:Feature(W.Feature.SetIdentities)) then
        E.ReadSetBack(snapshot,targets,callback);return
    end
    local function forget(status,reason)
        if Sets.current==state then Sets.current=nil end
        callback(nil,status,reason)
    end
    readIdentities(state,function(guids,status,reason,total)
        if status~="confirmed" then forget(status,reason);return end
        if total~=#targets then forget("rejected","stale");return end
        local records={}
        for i,t in ipairs(targets) do
            local guid,before=guids[t.spawn],snapshot.records[i]
            if not guid or not before or before.spawn~=t.spawn then forget("rejected","stale");return end
            records[i]=moved(before,guid,changeOf(i) or {},context)
            state.members[t.spawn]=guidKey(guid)
        end
        callback(records,"confirmed")
    end)
end
-- A set transform replaces its members in server slices and reports only counts until its final
-- reply, which follows the database commit. The set's records name each member's new incarnation
-- as soon as the job replaces it, so they are read while the job runs: once every member names a
-- new incarnation, onAll receives the moved records and the edit can finish for the editor
-- (rebinding, results, history, highlights) without waiting for the commit. Reads back off from
-- E.SetWatchInterval seconds, at most E.SetWatchReads of them, because each costs the server a
-- page; a member the job leaves as it was (skipped or unchanged) leaves it to the final reply.
E.SetWatchInterval,E.SetWatchReads=.2,8
-- A set move of more members than this finishes for the editor over several frames, this many a
-- frame (Dispatch's completeMembers). A finished edit of more records than this publishes them
-- over several frames too (publishPaced).
E.CompleteSlice=256
function E.WatchSetIdentities(snapshot,targets,changeOf,onAll)
    local watch={}
    local state,service=Sets.current,EditMode.ObjectService
    if not state or state.set~=snapshot.set or not (C_Timer and C_Timer.After) or
        not (service.Feature and service:Feature(W.Feature.SetIdentities)) then return watch end
    local context,reads,delay=EditMode.GetOperationContext(),0,E.SetWatchInterval
    -- Each member's moved record is built on the first read that names its new incarnation, and
    -- kept: the reads while the job is still replacing members build the members replaced since
    -- the read before, so the read that finds every member replaced builds only the last of them
    -- instead of all of them in one frame. A read naming another incarnation builds it again.
    local built={}
    local read
    -- After a read's members are checked: every member replaced finishes the watch, otherwise
    -- the next read follows.
    local function conclude(replaced)
        if watch.stopped or Sets.current~=state then return end
        local records
        if replaced then
            -- The records carry the time they were all known, as when they were all built now.
            local now=GetTime()
            records={}
            for i in ipairs(targets) do
                local r,before=built[i],snapshot.records[i]
                r.receivedAt=now
                if not before.partial and before.readAt==nil then r.readAt=now end
                records[i]=r
            end
        end
        if records then
            watch.stopped=true
            for i,t in ipairs(targets) do state.members[t.spawn]=guidKey(records[i].guid) end
            onAll(records)
        elseif reads<E.SetWatchReads then
            C_Timer.After(delay,read);delay=delay*1.5
        end
    end
    read=function()
        if watch.stopped or Sets.current~=state or not EditMode.ContextMatches(context) then return end
        reads=reads+1
        readIdentities(state,function(guids,status,_,total)
            if watch.stopped or Sets.current~=state then return end
            local valid=status=="confirmed" and total==#targets
            local replaced=valid
            local function check(i)
                local t=targets[i]
                local guid,before=guids[t.spawn],snapshot.records[i]
                -- A member still naming the incarnation the move started from is not replaced yet.
                if not guid or not before or before.spawn~=t.spawn or not before.guid or Records.SameGuid(guid,before.guid) then
                    replaced=false
                elseif not (built[i] and Records.SameGuid(built[i].guid,guid)) then
                    built[i]=moved(before,guid,changeOf(i) or {},context)
                end
            end
            -- A read that finds many members replaced at once builds them over several frames. The
            -- watch only saves waiting for the final reply: once it stops (that reply came), an
            -- unfinished build is dropped, as a read still in flight would be.
            buildPaced(valid and #targets or 0,check,function() conclude(replaced) end,
                {alive=function() return not watch.stopped and Sets.current==state end})
        end)
    end
    read()
    return watch
end
-- A complete set deletion erased every member from the server set.
function E.ForgetMembers(snapshot)
    local state=Sets.current
    if not state or state.set~=snapshot.set then return end
    state.members,state.total={},0
end
-- After a partial set deletion, the members it deleted are the ones no longer in the set; the
-- ones it skipped are still there. callback gets those deleted records, in snapshot order, only
-- when the set agrees with the reply's counts.
function E.SettleDeletion(snapshot,result,callback)
    local state=Sets.current
    if not state or state.set~=snapshot.set then callback();return end
    local service=EditMode.ObjectService
    local read=service.Feature and service:Feature(W.Feature.SetIdentities) and readIdentities or readSet
    read(state,function(held,status,_,total)
        if status~="confirmed" or total~=result.skipped then callback();return end
        local deleted,kept={},0
        for _,r in ipairs(snapshot.records) do
            if held[r.spawn] then kept=kept+1 else deleted[#deleted+1]=r end
        end
        callback(kept==total and #deleted==result.applied and deleted or nil)
    end)
end
-- A set transform moves every member rigidly about one pivot. Use it only when the requested
-- poses are exactly that transform of their baselines, so the server's result is the preview.
-- Without Position the pivot must stay put: native rotates and scales about the primary.
local function rigidSet(operations,values,fields,records)
    local index=1
    if not W.Has(fields,1) then
        index=nil
        for i,op in ipairs(operations) do
            local b,v=op.baseline,values[i]
            if b and math.abs(b.x-v.x)<.002 and math.abs(b.y-v.y)<.002 and math.abs(b.z-v.z)<.002 then index=i;break end
        end
        if not index then return end
    elseif W.Has(fields,2) and records then
        -- The server turns every member by the difference between the pivot's new rotation and its
        -- stored one. A pivot drawn off (keepStored) would add that drawing error to the whole
        -- selection's turn, so the pivot is a member drawn as it is stored, when there is one.
        if type(records)=="function" then records=records() end
        for i,op in ipairs(operations) do
            local r,b=records[i],op.baseline
            if r and not r.partial and r.rx and r.ry and r.rz and b and b.rx and turnDistance(r,b)<=unturned then index=i;break end
        end
    end
    local pivot=operations[index].baseline
    if not pivot then return end
    local place=W.GroupTransform(pivot,values[index],fields)
    for i,op in ipairs(operations) do
        if not op.baseline then return end
        if not E.SamePose(place(op.baseline),values[i]) then return end
    end
    return index
end
-- A drag or nudge of one object reads it while the gesture is still held, so its edit can go out
-- the moment it is released instead of one round trip later. One read per incarnation: the
-- edit itself replaces the object, and the next gesture reads the new one.
function E.Prefreeze(session,target)
    if not target or target.isGroup or target.interrupted or not target.spawn or not target.guid then return end
    -- With DirectEdits the edit needs no server snapshot: a current record of this incarnation is
    -- its baseline, and only an object the editor holds no record of is read.
    local service=EditMode.ObjectService
    if service.Feature and service:Feature(W.Feature.DirectEdits) and
        not E.KnownRecords({{spawn=target.spawn,guid=target.guid}})[1].partial then return end
    local frozen=target.prefreeze
    -- A failed read of this incarnation is tried again only after a pause, not every frame.
    if frozen and Records.SameGuid(frozen.guid,target.guid) and (not frozen.retryAt or GetTime()<frozen.retryAt) then return end
    local failures=frozen and Records.SameGuid(frozen.guid,target.guid) and frozen.failures or 0
    frozen={guid={target.guid[1],target.guid[2],target.guid[3],target.guid[4]}}
    target.prefreeze=frozen
    frozen.query=E.Query({targets={{spawn=target.spawn,guid=target.guid}}},function(snapshot,status)
        if target.prefreeze~=frozen then return end
        if status=="confirmed" and snapshot then frozen.snapshot=snapshot
        else frozen.failures=failures+1;frozen.retryAt=GetTime()+math.min(30,2^failures) end
    end)
end
-- A frozen snapshot of exactly this incarnation, young enough for the server to accept: the
-- gesture's own read, or the inspection read taken when the object was selected. Used once.
local function frozenSnapshot(session,target,ref)
    if not target then return end
    local frozen=target.prefreeze and target.prefreeze.snapshot
    target.prefreeze=nil
    local service=EditMode.ObjectService
    local lifetime=(service.capabilities and service.capabilities.snapshotSeconds or 60)-5
    for _,snapshot in ipairs({frozen or false,target.serviceSnapshot or false}) do
        local record=snapshot and not snapshot.group and not snapshot.set and snapshot.records and snapshot.records[1]
        if record and #snapshot.records==1 and record.spawn==ref.spawn and Records.SameGuid(record.guid,ref.guid) and
            record.context==session.context and snapshot.context==service.context and snapshot.snapshot and
            snapshot.created and session.options.now()-snapshot.created<lifetime then
            if snapshot==target.serviceSnapshot then target.serviceSnapshot=nil end
            return snapshot
        end
    end
end
-- One line per edit in the Operation Log: where the time between release and saving went.
local function logTimeline(first,tx,status,members,merged)
    if first.timelineLogged or not EditMode.OperationLog then return end
    first.timelineLogged=true
    local function ms(from,to) return from and to and ("%d"):format(math.floor((to-from)*1000+.5)) or "?" end
    local request=tx.request
    local sentAt=request and request.queued and request.sentAt or tx.modifySentAt
    local now=GetTime()
    pcall(EditMode.OperationLog.Add,status=="confirmed" and "info" or "warning","Timeline",
        ("edit #%s spawn=%s members=%d merged=%d %s: release to read %s ms, read to send %s ms, send to applied %s ms, applied to saved %s ms%s")
        :format(tostring(first.id),tostring(first.spawn),members,merged or 0,tostring(status),ms(first.timelineStart or first.admittedAt,first.readAt),
            ms(first.readAt,sentAt),ms(sentAt,tx.appliedAt),ms(tx.appliedAt,now),
            first.direct and " (direct)" or first.prefrozen and " (read while held)" or
            first.heldGroup and " (group not read again)" or ""))
end
-- Fields of one tool, or of several merged edits.
local function unionFields(a,b)
    local out=0
    for _,bit in ipairs({1,2,4}) do if W.Has(a,bit) or W.Has(b,bit) then out=out+bit end end
    return out
end
-- A pose after one edit of tool, which sets only that tool's components.
local function afterTool(before,op)
    local after=pose(before)
    local t=op.tool
    for _,key in ipairs(keys) do
        if (key=="scale" and (t==3 or t==4)) or ((key=="x" or key=="y" or key=="z") and (t==1 or t==4 or t==5)) or
            ((key=="rx" or key=="ry" or key=="rz") and (t==2 or t==4 or t==5)) then after[key]=op.pose[key] end
    end
    return after
end
-- The copies of a saved group form a new group of their own, led by the copy of its leader (the
-- first record), as the server's group copy leaves them. A copy made member by member (a Grab
-- stamp, a copy carry's drop) comes back ungrouped, and one GroupAdd joins it. Copies whose reply
-- does not name their group are read first. The step that placed them records the group, so Redo
-- after Undo brings them back as one. Clearing the selection does not stop it.
local function copiedGroupState(records,leader)
    local led,loose=0,0
    for _,r in ipairs(records) do
        if r.groupLeader==nil then return "unknown" end
        local id=tostring(r.groupLeader)
        if id==leader then led=led+1 elseif id=="0" then loose=loose+1 end
    end
    return led==#records and "grouped" or loose==#records and "loose" or "mixed"
end
local quietGroupCopies={stale=true,Stale=true,Missing=true,cancelled=true,["context-changed"]=true}
-- done(records), when given, follows once: the grouped copies' records (joining can recreate a
-- copy), or nil when they stay loose. A false return has called it already.
function E.GroupCopies(records,done)
    local function finish(list) if done then local call=done;done=nil;call(list) end end
    if type(records)~="table" or #records<2 or type(records[1])~="table" then finish(nil);return false end
    local leader,targets=records[1].spawn,{}
    for i,r in ipairs(records) do
        if type(r)~="table" or not r.spawn or r.spawn=="0" or not r.guid then finish(nil);return false end
        targets[i]={spawn=r.spawn,guid=r.guid}
    end
    local function recorded()
        local history=EditMode.History
        if history and history.GroupPlacement then history:GroupPlacement(records) end
    end
    local state=copiedGroupState(records,leader)
    if state=="grouped" then recorded();finish(records);return true end
    if state=="mixed" then finish(nil);return false end
    -- A builder the server does not let make groups keeps loose copies, as before.
    local service=EditMode.ObjectService
    local caps=service and service.capabilities
    if caps and caps.actions and not W.Has(caps.actions,2^W.Action.GroupAdd) then finish(nil);return false end
    local already
    local op,why=E.Edit({targets=targets},{action="GroupAdd",goesThrough=true,validate=function(snapshot)
        local read=snapshot and snapshot.records
        if type(read)~="table" or #read~=#targets then return false end
        for i,r in ipairs(read) do
            if r.spawn~=targets[i].spawn or not Records.SameGuid(r.guid,targets[i].guid) then return false end
        end
        local now=copiedGroupState(read,leader)
        already=now=="grouped"
        return now=="loose"
    end},function(tx,status)
        if status=="confirmed" or (status=="rejected" and already) then
            recorded();finish(status=="confirmed" and tx.records or records);return
        end
        local final=status=="rejected" or status=="cancelled" or (status=="unknown" and tx.finished)
        if final then finish(nil) end
        if not final or quietGroupCopies[tx.reason or ""] then return end
        local feedback=EditMode.Feedback
        if feedback and feedback.Warning then
            feedback.Warning(status=="unknown" and "The server did not confirm grouping the copies. Check them in the world." or
                "The copies were placed, but couldn't be grouped.")
        end
    end)
    if not op and why and not quietGroupCopies[why] and EditMode.Feedback and EditMode.Feedback.Warning then
        EditMode.Feedback.Warning("The copies were placed, but couldn't be grouped.")
    end
    if not op then finish(nil) end
    return op~=nil
end
-- covered: earlier released edits of the same object that Session:Coalesce merged into this one.
-- The server receives only the newest pose; each covered edit still finishes with this one and
-- keeps its own history step and native result.
function E.Dispatch(session,first,target,covered)
    covered=covered or {}
    if covered[1] then first.timelineStart=covered[1].admittedAt end
    local operations={first}
    if first.batch then
        local batch=session.commitBatches and session.commitBatches[first.batch]
        local received,failed=0,false
        if batch then operations=batch.members;received=batch.received;failed=batch.failed
        else
            operations={}
            for _,id in ipairs(session.order) do
                local op=session.operations[id]
                if op.batch==first.batch then
                    operations[(op.batchIndex or 0)+1]=op;received=received+1
                    if op.terminal then failed=true end
                end
            end
        end
        -- The bridge drains a bounded number each tick. Only a stalled batch times out.
        if received~=(first.batchReceived or 0) then
            first.batchReceived=received;first.batchDeadline=session.options.now()+5
        end
        first.batchDeadline=first.batchDeadline or session.options.now()+5
        local incomplete=received<first.batchCount
        if failed or (incomplete and session.options.now()>=first.batchDeadline) then
            inBatch(session,function()
                for _,op in pairs(operations) do
                    if not op.terminal then op.reason="Not every selected object could be changed, so none were."; session:RestorePreview(op); session:Finish(op,2,"rejected") end
                end
            end)
            return
        end
        if incomplete then return end
    end
    local targets,values,capturedTargets={},{},{}
    for i,op in ipairs(operations) do
        local t=session.targets[op.generation]
        if not t or not t.spawn or op.dispatched then return end
        targets[i]={spawn=t.spawn,guid=t.guid}; values[i]=pose(op.pose)
        capturedTargets[i]=t
    end
    -- An object of this edit whose record from an earlier edit is still being built or published
    -- over several frames (buildPaced, publishPaced) gets it now, before this edit reads its baseline.
    if builds[1] then settleBuilds(targets) end
    if publications[1] then settleTargets(targets) end
    local setFields=first.kind==1 and fieldsByTool[first.tool] or 0
    local service=EditMode.ObjectService
    -- A released edit keeps going whatever happens to the selection meanwhile (Session:GoesThrough).
    local through=session.GoesThrough and session:GoesThrough(first) or nil
    local known
    local pivotIndex=#operations>1 and first.kind==1 and not first.isGroup and setFields>0 and
        E.SetsReady() and (not first.duplicate or service:Feature(W.Feature.SetActions)) and
        rigidSet(operations,values,setFields,W.Has(setFields,2) and W.Has(setFields,1) and #covered==0 and
            function() known=known or E.KnownRecords(targets); return known end) or nil
    local useSet=pivotIndex~=nil
    for _,list in ipairs({covered,operations}) do
        for _,op in ipairs(list) do
            op.dispatched,op.objectService,op.commandCompletesEdit=true,true,true
            op.spawn=session.targets[op.generation].spawn
            session:Status(op,"queued")
        end
    end
    -- kept: the edit went through. Its members stay drawn where the preview put them until the
    -- server moves each one, instead of going back first; a busy server moves a group in slices.
    local function retirePreview(op,kept)
        local current=session.targets[op.generation]
        if current and not current.interrupted and session.foreground==op.generation then native(5,0,kept and 1 or 0) end
    end
    local function ownsRecovery(op,index,record)
        local current=session.targets[op.generation]
        return op.kind==1 and not op.isGroup and not op.terminal and not op.selectionDropped and
            op.context==session.context and op.world==session.world and
            session.world==(tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0) and
            EditMode.ContextMatches(session.context) and session.operations[op.id]==op and
            current==capturedTargets[index] and not current.interrupted and not current.rejected and
            current.spawn==targets[index].spawn and record and not record.cached and record.opcodePose and
            record.context==session.context and record.spawn==targets[index].spawn and
            Records.SameGuid(current.guid,targets[index].guid) and Records.SameGuid(record.guid,targets[index].guid)
    end
    local completeMembers,readAgain,prefrozen,slices,finishSlice,reusedGroup
    local function complete(tx,status)
        -- Members of a sliced early finish (below) not finished yet finish now, as the early
        -- finish decided, before any later reply of this edit is handled.
        if slices then inBatch(session,finishSlice,slices,#operations) end
        -- So do the records of an early finish still being published over several frames.
        settlePublication(tx)
        -- A snapshot frozen while the gesture was held (E.Prefreeze) stood in for the read before
        -- this edit. If something changed the object meanwhile, the server refused the edit as
        -- Stale without applying it: read the object again and send the same edit once more.
        if prefrozen and tx.snapshot==prefrozen and status=="rejected" and
            (tx.statusCode=="Stale" or tx.statusCode=="stale") then
            prefrozen=nil
            readAgain()
            return
        end
        -- So with a saved group's held records (E.HeldGroup): a member changed since, or the set no
        -- longer holds them, and nothing moved. The group is read and the same move sent once more.
        local code=tx.statusCode or tx.reason
        if reusedGroup and not tx.finishedEarly and ((status=="rejected" and (code=="Stale" or code=="stale")) or
            (status=="cancelled" and code=="set-replaced")) then
            reusedGroup.groupSet,reusedGroup=nil,nil
            readAgain()
            return
        end
        inBatch(session,completeMembers,tx,status)
    end
    -- An unpaged edit's applied reply already carries every object's new incarnation and pose:
    -- the server has changed the world, and only its database commit remains. The editor
    -- finishes the edit then (RESULT, rebinding, history, highlights), so the next gesture, the
    -- Inspector and Undo do not wait for the commit. ObjectService holds the next mutation until
    -- this one has its final reply, as the server requires.
    local function appliedRecords(tx)
        if tx.provisional or tx.chunked or first.duplicate or not tx.records then return false end
        if first.isGroup then return memberReply(first.batchMembers,tx.records) end
        if #tx.records~=#operations then return false end
        for i,r in ipairs(tx.records) do
            -- A set move's records are computed from what the session knew, as its final settle does,
            -- so they can be partial (identity and pose).
            if (r.partial and not tx.setRecords) or r.spawn~=targets[i].spawn or not r.guid then return false end
        end
        return true
    end
    -- Covered edits finish first, in release order, so their history steps come before this one.
    local function settleCovered(tx,status)
        for _,op in ipairs(covered) do
            if session.operations[op.id]==op and not op.terminal and op.context==session.context then
                op.transaction,op.reason=tx,tx.reason
                if status=="applied" then
                    if not tx.provisional then op.historyMutationSucceeded=true end
                else
                    if status=="confirmed" then
                        op.historyMutationSucceeded=true
                        op.observed=tx.records and tx.records[1] or op.observed
                    elseif status=="unknown" then tx.historyMutationUncertain=true end
                    session:CommandStatus(op,tx,status)
                end
            end
        end
    end
    local function completeMember(tx,status,early,i,op)
        local status=early and "confirmed" or
            tx.chunked and not first.isGroup and i<=(tx.confirmedCount or 0) and "confirmed" or status
        if session.operations[op.id]==op and not op.terminal and op.context==session.context then
            op.transaction=tx
            op.reason=tx.reason
            if status=="applied" then
                -- An unpaged edit is applied when it says so. A paged job is only queued: a
                -- Forbidden or Stale can still refuse it, so only its final status counts.
                if not tx.provisional then op.historyMutationSucceeded=true end
            elseif status=="confirmed" then
                local record=tx.records and tx.records[i]
                op.historyMutationSucceeded=true
                if op.kind==1 and record then
                    op.observed,op.refreshRecord=record,record
                    session.refreshes[op.spawn]=op
                    op.refreshStartedAt=record.receivedAt
                end
                local current=session.targets[op.generation]
                if current and (op.kind==1 or not op.isGroup) then current.serviceSnapshot=nil; current.inspection=nil end
                if op.isGroup and op.kind==1 then
                    retirePreview(op,true); target.previewSnapshot=nil
                    -- The batch reply lists each member's new incarnation and pose in group order,
                    -- leader first. Arm the next preview from it instead of reading the group again.
                    -- After a set move these are what the set now holds, so the next move, Undo or
                    -- Redo can start from them too (E.HeldGroup).
                    if current and not current.interrupted and memberReply(op.batchMembers,tx.records) then
                        current.serviceSnapshot=E.TagGroupSet({group=op.spawn,records=tx.records,created=GetTime()})
                    end
                end
                session:CommandStatus(op,tx,"confirmed")
            elseif status=="unknown" then
                tx.historyMutationUncertain=true
                -- A group keeps its preview while the server is still being asked.
                if op.isGroup and (tx.finished or tx.outcomeUnknown) then retirePreview(op) end
                session:CommandStatus(op,tx,status)
            elseif status=="rejected" or status=="cancelled" then
                local stale=tx.reason=="Stale" or tx.reason=="stale"
                local recovery=stale and tx.recoveryRecords and tx.recoveryRecords[i]
                if recovery and ownsRecovery(op,i,recovery) then
                    -- This edit stays rejected. Only its exact, still-owned query baseline
                    -- is returned to native so the next gesture does not repeat the failure.
                    op.observed,op.opcodeBaselineRecovered=recovery,true
                    E.Publish(recovery)
                    local current=session.targets[op.generation]
                    if current then current.serviceSnapshot=nil; current.inspection=nil end
                end
                if op.copiedSpawns then
                    op.reason="The copies were made, but the originals didn't move."
                    -- A selection-set copy reports counts, not the new IDs.
                    if #op.copiedSpawns>0 then op.reason=op.reason.." Created object IDs: "..table.concat(op.copiedSpawns,", ") end
                    tx.reason=op.reason
                end
                if op.isGroup then
                    retirePreview(op)
                    -- A stale group snapshot would reject every later edit until its periodic
                    -- refresh. Drop it so the next edit or tick reads the group again.
                    local current=session.targets[op.generation]
                    if stale and current then current.serviceSnapshot=nil; current.previewSnapshot=nil; current.groupQuery=nil end
                    -- A chunked group move that stopped partway still moved its confirmed members.
                    -- Undo puts those back; the rest are recorded at their original poses.
                    if tx.chunked and (tx.confirmedCount or 0)>0 and op.kind==1 and op.historyMembers and EditMode.History then
                        local after={}
                        for n,before in ipairs(op.historyMembers) do after[n]=tx.records and tx.records[n] or before end
                        EditMode.History:RecordTransform(op,after,true)
                        if current then current.serviceSnapshot=nil; current.previewSnapshot=nil; current.groupQuery=nil end
                    end
                end
                session:CommandStatus(op,tx,status)
            end
        end
    end
    -- Finishes the next members of a sliced early finish, at most limit of them, then publishes
    -- their records: each slice's members are finished before its records are published.
    finishSlice=function(slice,limit)
        local last=math.min(#operations,slice.next+limit-1)
        local records={}
        for i=slice.next,last do
            completeMember(slice.tx,"applied",true,i,operations[i])
            records[#records+1]=slice.tx.records[i]
        end
        slice.next=last+1
        if slice.next>#operations and slices==slice then slices=nil end
        publishAll(records)
    end
    local function continueSlices(slice)
        if slices~=slice then return end
        inBatch(session,finishSlice,slice,E.CompleteSlice)
        if slices==slice then C_Timer.After(0,function() continueSlices(slice) end) end
    end
    -- A finished operation lets go of its rosters, transaction and history batch (completeMembers).
    local function releaseFinished()
        for _,list in ipairs({covered,operations}) do
            for _,op in ipairs(list) do
                if op.terminal then op.historyMembers,op.batchMembers,op.transaction,op.historyBatch=nil,nil,nil,nil end
            end
        end
    end
    -- The operations follow the request just sent. One that already finished (a request refused
    -- before E.Edit returned) keeps none: its transaction was let go above and stays let go.
    local function attach(tx)
        for _,op in ipairs(operations) do if not op.terminal then op.transaction=tx end end
    end
    completeMembers=function(tx,status)
        local early=status=="applied" and not tx.finishedEarly and appliedRecords(tx)
        if status=="applied" then tx.appliedAt=tx.appliedAt or GetTime() end
        if early then tx.finishedEarly=true end
        if #covered>0 then settleCovered(tx,early and "confirmed" or status) end
        if early and #operations>E.CompleteSlice and C_Timer and C_Timer.After then
            -- A large set move finishes for the editor in slices of E.CompleteSlice members, one a
            -- frame from the next and in order, instead of every member's results, rebinding,
            -- history and records in the frame that found them all replaced. Its later replies
            -- finish the rest first (complete above).
            tx.publishedEarly=true
            slices={tx=tx,next=1}
            local slice=slices
            C_Timer.After(0,function() continueSlices(slice) end)
            return
        end
        for i,op in ipairs(operations) do completeMember(tx,status,early,i,op) end
        if early then
            -- What the final reply would have published, published now that the edit is final
            -- for the editor. E.Edit does not publish the same records again. A saved group's
            -- members publish over several frames; a later reply publishes the rest first (complete).
            tx.publishedEarly=true
            publishPaced(tx.records,tx,tx.context)
        elseif status~="applied" and tx.finished then
            if tx.finishedEarly and status~="confirmed" then
                -- The objects already moved; only their database commit was not confirmed. History
                -- already shows the edit as done, so it may no longer describe what the realm keeps.
                if EditMode.History then
                    EditMode.History:Invalidate("History was cleared because the server could not confirm your last edit was saved.")
                end
                -- A set move that skipped members (changed or gone since it checked them) moved the
                -- rest: say how many stayed, since their records here show them moved.
                local skipped,total=tonumber(tx.skipped) or 0,tonumber(tx.total) or 0
                if EditMode.Feedback and EditMode.Feedback.Warning then
                    if skipped>0 and total>=skipped then
                        EditMode.Feedback.Warning(skipped==1 and
                            ("1 of %d objects did not move. Select it again to see where it is."):format(total) or
                            ("%d of %d objects did not move. Select them again to see where they are."):format(skipped,total))
                    else
                        EditMode.Feedback.Warning("The server applied your last edit but could not confirm it was saved. "..
                            "Check the object after a server restart.")
                    end
                end
            end
            logTimeline(first,tx,status,#operations,#covered)
        end
        -- The edit is final: its history step already holds what Undo needs, and the session keeps
        -- each operation (up to 256 of them) for its status alone. A saved group's member lists
        -- and its transaction hold whole rosters (the read before it and the records it made);
        -- a multi-selection's transaction holds every member's records and, through its
        -- callbacks, every other operation of the edit, and its history batch the Undo entry.
        -- Nothing reads them again, so they go now. So do those of one refused or cancelled
        -- before any final reply (a changed cohort, a failed set preparation, a request not sent).
        if not early and ((status~="applied" and tx.finished) or status=="rejected" or status=="cancelled") then
            releaseFinished()
        end
    end
    local function recoveryRecords(snapshot)
        if first.isGroup or #snapshot.records~=#operations then return end
        for i,op in ipairs(operations) do
            if not ownsRecovery(op,i,snapshot.records[i]) then return end
        end
        return snapshot.records
    end
    local function begin(snapshot,status,reason,final)
        if status~="confirmed" then
            complete({reason=reason,finished=final==true,outcomeUnknown=status=="unknown" and final==true or nil},status); return
        end
        first.readAt=first.readAt or GetTime()
        -- The members of one multi-object transform share one Undo entry.
        local historyBatch=#operations>1 and not first.isGroup and first.kind==1 and not first.duplicate and {} or nil
        -- A member whose drawn pose differs from the record the client holds still commits: the
        -- server applies the edit to the object as it really is, and the result is read back from
        -- it instead of being computed from a record that is already known to be wrong.
        local disagreed=0
        for i,op in ipairs(operations) do
            if op.context~=session.context or op.terminal then complete({reason="context-changed"},"cancelled"); return end
            local record=snapshot.records[i]
            if not record or record.spawn~=targets[i].spawn then
                complete({reason="stale",recoveryRecords=recoveryRecords(snapshot)},"rejected"); return
            end
            if op.baseline and not E.SamePose(record,op.baseline) then disagreed=disagreed+1 end
            -- A single copy-drag's move joins the Undo step of the copy it leaves behind.
            if (not op.duplicate or #operations==1) and op.kind==1 then
                op.historyBefore=pose(record); op.historyRecord=record; op.historyBatch=historyBatch
                if op.isGroup then op.historyMembers=snapshot.records end
            end
        end
        local fields=first.kind==3 and 0 or first.kind==2 and 7 or fieldsByTool[first.tool]
        if #covered>0 then
            -- Each merged edit's history step starts where the one before it ended.
            local before=pose(snapshot.records[1])
            for _,op in ipairs(covered) do
                op.historyBefore,op.historyRecord,op.historyBatch=before,snapshot.records[1],nil
                before=afterTool(before,op)
                fields=unionFields(fields,fieldsByTool[op.tool] or 0)
            end
            first.historyBefore=before
        end
        -- A Grab copy carry's drop (exact) lands as carried, like any Grab drop.
        if first.kind==2 and #operations==1 and EditMode.GrabTransform and not first.exact then
            local desired,why=EditMode.GrabTransform.PreparePose(first.pose)
            if not desired then complete({reason=why},"rejected"); return end
            values[1]=desired
        end
        -- Only what the gesture changed is sent (keepStored); a copy that was not turned or scaled
        -- keeps its original's stored rotation and scale. Merged edits keep every field they set.
        if (first.kind==1 or first.kind==2) and #covered==0 then fields=keepStored(operations,values,fields,snapshot.records) end
        local edit,groupSet=snapshot,nil
        if first.isGroup and fields~=0 then
            -- Saved groups commit like a multi-selection: the client computes each member's final
            -- pose and sends one per-object batch. The members must still be the previewed cohort.
            local cohort=target.previewSnapshot or target.serviceSnapshot
            -- A copy cannot be taken back, so it still requires every member's pose to be unchanged.
            local same=first.kind==1 and not first.duplicate and sameCohort or sameMembers
            if cohort and cohort.group and not same(snapshot.records,cohort.records,true) then
                complete({reason="stale"},"rejected"); return
            end
            -- With selection sets the server moves the members about the leader itself. A Grab
            -- stamp copies them: a set transform would move the group instead. Only the per-object
            -- batch needs each member's final pose, so the route is chosen before any is worked out.
            local setRoute=first.kind==1 and not first.duplicate and #snapshot.records>1 and E.SetsReady()
            local place=not setRoute and W.GroupTransform(snapshot.records[1],values[1],fields) or nil
            local poses,members={},{}
            for i,r in ipairs(snapshot.records) do
                if place then poses[i]=place(r) end
                members[i]={spawn=r.spawn,guid=r.guid}
            end
            first.batchMembers=members
            if setRoute then groupSet=members
            else values,fields,edit=poses,batchFields(fields),{targets=members,sections=MemberSections} end
        end
        local function apply()
            if snapshot.set then
                local tx,why=E.Edit(snapshot,{action="Patch",fields=fields,setTarget=true,pivot=targets[pivotIndex].spawn,desired=values[pivotIndex],
                    -- Moved records still being built from the applied reply are finished, and the
                    -- edit with them, before any later reply is handled, as when they were built at once.
                    beforeReply=function(result) finishBuild(result.building) end,
                    goesThrough=through,validate=function(objects)
                        for i,op in ipairs(operations) do
                            local current=session.targets[op.generation]
                            if session.operations[op.id]~=op or op.terminal or op.context~=session.context or
                                current~=capturedTargets[i] or current.spawn~=targets[i].spawn then return false end
                        end
                        return true
                    end},function(result,status)
                        -- An early finish's records still being published go out before this later
                        -- reply publishes newer ones.
                        if status~="applied" then settlePublication(result) end
                        -- The server moved every member with GroupPose about this pivot; compute the
                        -- same poses here. Only members it recreated have new incarnations to read.
                        local place=W.GroupTransform(snapshot.records[pivotIndex],values[pivotIndex],fields)
                        -- A server that moves in place keeps every member of a pose-only move: finish
                        -- when it applies, with the incarnations already held, instead of reading the
                        -- set until each member is replaced. Its final reply says Kept; if a member was
                        -- recreated after all (a transport, or a grid not loaded), it is read then.
                        if status=="applied" and disagreed==0 and not result.watch and not result.assumedKept and
                            not result.building and service.ServerFeature and service:ServerFeature(W.Feature.MovesInPlace) and
                            fields>0 and fields<8 then
                            -- A large set's records are built over several frames (buildPaced); the edit
                            -- finishes once they all are.
                            local context,records,members=EditMode.GetOperationContext(),{},snapshot.records
                            result.building=buildPaced(#members,function(i)
                                local r=members[i]
                                records[i]=moved(r,r.guid,place(r),context)
                            end,function()
                                result.records,result.setRecords,result.assumedKept=records,true,true
                                complete(result,"applied")
                            end,{register=true,spawnOf=function(i) return members[i] and members[i].spawn end})
                            return
                        end
                        if status=="applied" and disagreed==0 and not result.watch then
                            -- Finish once every member is replaced, while the job is still saving.
                            result.watch=E.WatchSetIdentities(snapshot,targets,function(i) return place(snapshot.records[i]) end,
                                function(records)
                                    if result.finished or result.finishedEarly then return end
                                    result.records,result.setRecords=records,true
                                    -- The early finish publishes the records (completeMembers).
                                    complete(result,"applied")
                                end)
                        end
                        if status=="applied" or not (status=="confirmed" or (status=="unknown" and result.outcomeUnknown)) then
                            if status~="applied" and result.watch then result.watch.stopped=true end
                            if status=="rejected" and (result.statusCode=="Stale" or result.statusCode=="Busy") then E.ForgetSet() end
                            complete(result,status);return
                        end
                        if result.watch then result.watch.stopped=true end
                        -- Finished early: the members' records are known, only the outcome remains.
                        if result.finishedEarly and result.records then
                            -- A job that did not end confirmed with every member applied leaves the set
                            -- not holding what those records say, so nothing may stand in for a read.
                            if status~="confirmed" or (result.skipped or 0)>0 then E.ForgetSet() end
                            if result.assumedKept and status=="confirmed" and not result.kept then
                                E.SettleSet(snapshot,targets,result,function(i) return place(snapshot.records[i]) end,
                                    function(records)
                                        if not records then return end
                                        for i,op in ipairs(operations) do if records[i] then op.observed=records[i] end end
                                        publishPaced(records)
                                    end)
                            end
                            complete(result,status);return
                        end
                        local function settled(records,readStatus,reason)
                            if records then
                                result.records=records
                            elseif status=="confirmed" then
                                -- The move succeeded; only learning its incarnations failed. Report it as uncertain.
                                result.reason=reason; status="unknown"; result.outcomeUnknown=true
                            end
                            -- Finish the members before publishing, so each observation meets no live edits.
                            complete(result,status)
                            publishPaced(records)
                        end
                        if disagreed>0 then E.ReadSetBack(snapshot,targets,settled)
                        else E.SettleSet(snapshot,targets,result,function(i) return place(snapshot.records[i]) end,settled) end
                    end)
                attach(tx)
                if not tx then complete({reason=why},"rejected") end
                return
            end
            -- A stamp or in-place copy of a saved group leaves its copies a group of their own.
            local copied=complete
            if first.kind~=1 and first.isGroup then
                copied=function(result,status)
                    complete(result,status)
                    if status=="confirmed" then E.GroupCopies(result.records) end
                end
            end
            -- Members of a native multi-object turn or scale orbit its pivot, so each also writes
            -- its position (on the set route above the server does this). A move writes positions alone.
            local tx,why=E.Edit(edit,{action=first.kind==1 and "Patch" or "Copy",
                fields=#operations>1 and not first.manual and batchFields(fields) or fields,values=values,
                common=first.isGroup and fields==0,goesThrough=through,validate=function(objects)
                    -- Preparation/activation can span frames after begin() checked these.
                    -- A retired caller, changed target or stale baseline commits nothing.
                    for i,op in ipairs(operations) do
                        local current=session.targets[op.generation]
                        if session.operations[op.id]~=op or op.terminal or op.context~=session.context or
                            current~=capturedTargets[i] or current.spawn~=targets[i].spawn or
                            (targets[i].guid and not Records.SameGuid(current.guid,targets[i].guid)) then return false end
                    end
                    return edit==snapshot or sameMembers(objects.records,snapshot.records,true)
                end},copied)
            attach(tx)
            if not tx then complete({reason=why},"rejected") end
        end
        if first.duplicate then
            -- Preserve command behavior: leave a copy at the original pose, then move the originals.
            -- A selection set copies every member in one request, then moves the originals in another.
            local copyOptions=snapshot.set and {action="Copy",fields=0,setTarget=true,goesThrough=through} or
                {action="Copy",fields=0,values={{}},common=true,goesThrough=through}
            -- Undo removes a single copy and moves its original back. Several originals' moves
            -- are not recorded yet, so removing their copies alone would leave them moved.
            if #operations==1 then copyOptions.placementDuplicate=first.id else copyOptions.placementUntracked=true end
            local copy,why=E.Edit(snapshot,copyOptions,function(tx,state)
                if state=="confirmed" then
                    local spawns={}; for _,r in ipairs(tx.records or {}) do spawns[#spawns+1]=r.spawn end
                    for _,op in ipairs(operations) do op.copiedSpawns=spawns end
                    -- The copy exists now: a refused move must never send it again.
                    prefrozen=nil
                    -- A copy-drag the builder released moves its originals even if the selection was
                    -- cleared since; only one that does not go through stops after the copy.
                    if first.selectionDropped and not through then complete({reason="The copy completed; the pending move was cancelled."},"cancelled")
                    else apply() end
                    -- A saved group's copies form a new group, led by the leader's copy.
                    if first.isGroup then E.GroupCopies(tx.records) end
                elseif state=="unknown" or state=="rejected" or state=="cancelled" then complete(tx,state) end
            end)
            attach(copy)
            if not copy then complete({reason=why},"rejected") end
        elseif groupSet then
            -- The group's loaded members, exactly as read, become the set and its baseline; the
            -- leader is the pivot. The server finds the members itself, as the group commands do.
            local prepared=E.PrepareGroupSet(groupSet[1].spawn,groupSet,function(set,status,reason)
                if status~="confirmed" then complete({reason=reason},status);return end
                snapshot,targets,pivotIndex=set,groupSet,1
                apply()
            end,snapshot.records)
            for _,op in ipairs(operations) do op.preparationQuery=prepared end
        else apply() end
    end
    -- A saved group is always read again: its loaded members can change after the preview began.
    -- A set move's baseline is each member's service record of this incarnation where the session
    -- holds one, otherwise its identity and native baseline pose.
    local query
    if useSet then
        local records=known or E.KnownRecords(targets)
        for i,r in ipairs(records) do
            if r.partial then
                r.entry=capturedTargets[i].entry
                for _,k in ipairs(keys) do r[k]=operations[i].baseline[k] end
            end
        end
        query=E.PrepareSet(targets,begin,records)
    else
        -- A saved group's move reads it behind the selection set (E.QueryGroup), so the moves, Undo
        -- and Redo after it can start from what it leaves. A Grab stamp copies, and reads as before.
        local readGroup=first.isGroup and first.kind==1 and function() return E.QueryGroup({group=first.spawn},begin) end
        readAgain=function()
            local read=readGroup and readGroup() or E.Query(first.isGroup and {group=first.spawn} or {targets=targets},begin)
            for _,op in ipairs(operations) do op.preparationQuery=read end
        end
        prefrozen=not first.isGroup and #operations==1 and frozenSnapshot(session,capturedTargets[1],targets[1]) or nil
        -- DirectEdits: a move, turn or scale of one object goes to the server by spawn, from the
        -- freshest record the editor holds of this incarnation (its read while the gesture was held,
        -- or the reply of its last edit), with no read before it and nothing for the server to find
        -- stale. A copy, a saved group or an object without such a record reads first, as before.
        -- A Grab stamp (kind 2) is a copy too: EDIT can only move the object it names.
        if not first.isGroup and not first.duplicate and first.kind==1 and #operations==1 and
            service.Feature and service:Feature(W.Feature.DirectEdits) then
            local records=prefrozen and prefrozen.records or E.KnownRecords(targets)
            if records[1] and not records[1].partial then
                prefrozen=nil
                first.direct=true
                begin({direct=true,records=records,context=service.context,created=session.options.now()},"confirmed")
                return
            end
        end
        if prefrozen then
            first.prefrozen=true
            begin(prefrozen,"confirmed")
            return
        end
        -- A saved group moved by its leader whose records the editor holds behind the selection set
        -- they were read after (E.HeldGroup) moves from those records, with no read first. The
        -- server refuses the move as Stale if any member changed since; the group is then read and
        -- the move sent again (complete). A copy still reads: its originals must be exactly as read.
        if first.isGroup and first.kind==1 and not first.duplicate and #covered==0 then
            local held=E.HeldGroup(capturedTargets[1],first.spawn)
            if held then
                reusedGroup,first.heldGroup=held,true
                begin(held,"confirmed")
                return
            end
        end
        query=readGroup and readGroup() or E.Query(first.isGroup and {group=first.spawn} or {targets=targets},begin)
    end
    for _,op in ipairs(operations) do op.preparationQuery=query end
end
-- Undo or redo of a saved-group transform restores each member's recorded pose in one batch.
function E.ReplayGroup(leader,fields,expected,desired,callback)
    if not expected or not desired or #expected~=#desired then return nil,"This group edit has no recorded member poses." end
    local operation={objectService=true}
    local function finish(tx,status)
        if operation.finished then return end
        operation.status=status
        operation.outcomeUnknown=status=="unknown" and tx.finished==true or nil
        operation.finished=status=="confirmed" or status=="rejected" or status=="cancelled" or operation.outcomeUnknown==true
        if operation.finished and EditMode.InteractionLifecycle then EditMode.InteractionLifecycle.Untrack(operation) end
        callback(tx,status)
    end
    operation.cancelInteraction=function(reason)
        if operation.edit then
            if EditMode.InteractionLifecycle then return EditMode.InteractionLifecycle.CancelOperation(operation.edit,reason) end
            return E.Cancel(operation.edit)
        end
        operation.cancelled=true
        if operation.query then operation.query.cancelled=true end
        finish({reason=reason or "cancelled"},"cancelled")
        return true
    end
    if EditMode.InteractionLifecycle and not EditMode.InteractionLifecycle.Track(operation) then return operation end
    local changed="The group changed outside this history. Select it and make a new edit before retrying."
    -- The group as the editor holds it behind the selection set (E.HeldGroup), when it is exactly as
    -- this step left it, replays with no read first. The server refuses the replay as Stale if any
    -- member changed since; the group is then read and the replay sent again.
    local proceed
    local function readGroup()
        operation.edit=nil
        operation.query=E.QueryGroup({group=leader},function(group,status,reason,final)
            if operation.cancelled or operation.finished then return end
            if status~="confirmed" then finish({reason=reason,finished=final==true},status); return end
            proceed(group,false)
        end)
    end
    proceed=function(group,held)
        if not sameMembers(group.records,expected) then finish({reason=changed},"rejected"); return end
        local members,values={},{}
        for i,r in ipairs(group.records) do
            if desired[i].spawn~=r.spawn then finish({reason=changed},"rejected"); return end
            members[i]={spawn=r.spawn,guid=r.guid}; values[i]=pose(desired[i])
        end
        -- A rigid replay turns the group back about one member through the selection set, as the
        -- move did: one request however large the group is.
        local pivot
        if #members>1 and E.SetsReady() then
            local baselines={}
            for i,r in ipairs(group.records) do baselines[i]={baseline=r} end
            pivot=rigidSet(baselines,values,fields)
        end
        if pivot then
            operation.query=E.PrepareGroupSet(leader,members,function(snapshot,setStatus,setReason,setFinal)
                if operation.cancelled or operation.finished then return end
                if setStatus~="confirmed" then
                    if held then readGroup();return end
                    finish({reason=setReason,finished=setFinal==true},setStatus); return
                end
                local pivotRecord,wanted=snapshot.records[pivot],values[pivot]
                local edit,why=E.Edit(snapshot,{action="Patch",fields=fields,setTarget=true,historyReplay=true,
                    pivot=members[pivot].spawn,desired=wanted,
                    validate=function(objects) return sameMembers(objects.records,group.records,true) end},
                    function(result,state)
                        if state=="applied" or not (state=="confirmed" or (state=="unknown" and result.outcomeUnknown)) then
                            local code=result.statusCode or result.reason
                            if state=="rejected" and (code=="Stale" or code=="Busy") then E.ForgetSet() end
                            if held and state=="rejected" and (code=="Stale" or code=="stale") then readGroup();return end
                            finish(result,state); return
                        end
                        local place=W.GroupTransform(pivotRecord,wanted,fields)
                        E.SettleSet(snapshot,members,result,function(i)
                            return place(snapshot.records[i])
                        end,function(records,_,settleReason)
                            if records then
                                result.records=records
                                if state=="confirmed" then E.HoldGroupRecords(leader,records) end
                            elseif state=="confirmed" then result.reason=settleReason; state="unknown"; result.outcomeUnknown=true end
                            finish(result,state)
                            publishPaced(records)
                        end)
                    end)
                operation.edit=edit
                if not edit then finish({reason=why,finished=true},"rejected") end
            end,group.records)
            return
        end
        local edit,why=E.Edit({targets=members,sections=MemberSections},{action="Patch",fields=batchFields(fields),
            values=values,validate=function(objects) return sameMembers(objects.records,group.records,true) end},finish)
        operation.edit=edit
        if not edit then finish({reason=why},"rejected") end
    end
    local held=E.HeldGroupOf(leader)
    if held and sameMembers(held.records,expected) then proceed(held,true) else readGroup() end
    return operation
end
-- The selected group the editor holds behind the selection set, wherever it is still held.
function E.HeldGroupOf(leader)
    local session=EditMode.Session
    if not session or not session.targets then return end
    local held=E.HeldGroup(session.targets[session.foreground],leader)
    if held then return held end
    for _,target in pairs(session.targets) do
        if target.isGroup and target.spawn==leader then
            held=E.HeldGroup(target,leader)
            if held then return held end
        end
    end
end
-- After an Undo or Redo of a saved group's move, the group's targets hold the members' new records,
-- as after the move itself: the next preview arms from them (an armed one shows the members where
-- they were, so it is ended), and the next move, Undo or Redo can start from them (E.HeldGroup).
function E.HoldGroupRecords(leader,records)
    local session=EditMode.Session
    local first=records and records[1]
    if not session or not session.targets or not first or first.spawn~=leader then return end
    for generation,target in pairs(session.targets) do
        if target.isGroup and target.spawn==leader and not target.interrupted and not target.groupRetired and
            target.context==first.context and Records.SameGuid(target.guid,first.guid) then
            target.serviceSnapshot=E.TagGroupSet({group=leader,records=records,created=GetTime()})
            if target.previewSnapshot and session.foreground==generation then native(5) end
        end
    end
end
-- Undo or redo of a multi-object transform returns every member to its recorded pose in one
-- replay. A rigid change goes back through the selection set in one request, as the move did;
-- otherwise each member gets its own pose in 256-object chunks. Every member must still be at
-- its expected pose; members are found by spawn, whatever incarnation they have now.
function E.ReplayMembers(members,tool,expected,desired,callback)
    local fields=fieldsByTool[tool]
    if not fields or #members==0 or #expected~=#members or #desired~=#members then
        return nil,"This edit has no recorded member poses."
    end
    local operation={objectService=true}
    local function finish(tx,status)
        if operation.finished then return end
        operation.status=status
        operation.outcomeUnknown=status=="unknown" and tx.finished==true or nil
        operation.finished=status=="confirmed" or status=="rejected" or status=="cancelled" or operation.outcomeUnknown==true
        if operation.finished and EditMode.InteractionLifecycle then EditMode.InteractionLifecycle.Untrack(operation) end
        callback(tx,status)
    end
    operation.cancelInteraction=function(reason)
        if operation.edit then
            if EditMode.InteractionLifecycle then return EditMode.InteractionLifecycle.CancelOperation(operation.edit,reason) end
            return E.Cancel(operation.edit)
        end
        operation.cancelled=true
        if operation.query then operation.query.cancelled=true end
        finish({reason=reason or "cancelled"},"cancelled")
        return true
    end
    if EditMode.InteractionLifecycle and not EditMode.InteractionLifecycle.Track(operation) then return operation end
    -- One check of the whole baseline serves every chunk that is validated against it.
    local checked
    local function current(records)
        if checked and checked==records then return true end
        if not records or #records~=#members then return false end
        for i,r in ipairs(records) do
            local m=members[i]
            if r.spawn~=m.spawn or (m.entry and r.entry and r.entry~=m.entry) or not E.SamePose(r,expected[i]) then return false end
        end
        checked=records
        return true
    end
    local pivot
    if #members>1 and E.SetsReady() then
        local baselines={}
        for i in ipairs(members) do baselines[i]={baseline=expected[i]} end
        pivot=rigidSet(baselines,desired,fields)
    end
    if pivot then
        -- Sends these incarnations through the set in one request. retry, when given, runs once
        -- when the server no longer holds one of them as it was recorded.
        local function viaSet(list,records,retry)
            operation.query=E.PrepareSet(list,function(snapshot,status,reason,final)
                if operation.finished then return end
                if status~="confirmed" then
                    if retry and status=="rejected" and (reason=="Missing" or reason=="Stale") then retry();return end
                    finish({reason=reason,finished=final==true},status);return
                end
                local pivotRecord,wanted=snapshot.records[pivot],desired[pivot]
                local edit,why=E.Edit(snapshot,{action="Patch",fields=fields,setTarget=true,historyReplay=true,
                    pivot=list[pivot].spawn,desired=pose(wanted),validate=function(objects) return current(objects.records) end},
                    function(result,state)
                        if state=="applied" or not (state=="confirmed" or (state=="unknown" and result.outcomeUnknown)) then
                            local code=result.statusCode
                            if state=="rejected" and (code=="Stale" or code=="Busy") then E.ForgetSet() end
                            -- Nothing moved: the server checks every member before it changes any.
                            if retry and state=="rejected" and (code=="Stale" or code=="stale") then operation.edit=nil;retry();return end
                            finish(result,state);return
                        end
                        local place=W.GroupTransform(pivotRecord,wanted,fields)
                        E.SettleSet(snapshot,list,result,function(i)
                            return place(snapshot.records[i])
                        end,function(records,_,why)
                            if records then result.records=records
                            elseif state=="confirmed" then result.reason=why;state="unknown";result.outcomeUnknown=true end
                            finish(result,state)
                            publishPaced(records)
                        end)
                    end)
                operation.edit=edit
                if not edit then finish({reason=why,finished=true},"rejected") end
            end,records)
        end
        -- Every move recreates its objects, so a later edit or replay leaves the recorded
        -- incarnations behind. Read each member by spawn, check it is still where this replay
        -- expects it, and send it as it is now. A member that moved since is refused.
        local function resolve()
            local targets={}
            for i,m in ipairs(members) do targets[i]={spawn=m.spawn} end
            operation.query=E.Query({targets=targets},function(read,status,reason,final)
                if operation.finished or operation.cancelled then return end
                if status~="confirmed" then finish({reason=reason,finished=final==true},status);return end
                if not current(read.records) then finish({reason="stale"},"rejected");return end
                local list={}
                for i,r in ipairs(read.records) do list[i]={spawn=r.spawn,guid=r.guid,entry=members[i].entry} end
                viaSet(list,read.records)
            end)
        end
        -- The first attempt sends, for each member the session has observed at exactly the pose
        -- this replay expects, that observed incarnation (a later move or replay recreated it),
        -- and the recorded one otherwise. Any of them changed since still fails the exact upload
        -- or the server's check, and the members are then read by spawn as above.
        local session=EditMode.Session
        local list,exact={},true
        for i,m in ipairs(members) do
            local seen=session and session.observations and session.observations[m.spawn]
            if seen and not seen.cached and not seen.partial and not seen.rounded and seen.source=="EPSILON_OBJ_INFO" and seen.spawn==m.spawn and
                seen.context==session.context and seen.guid and (not m.entry or not seen.entry or seen.entry==m.entry) and
                E.SamePose(seen,expected[i]) then
                list[i]={spawn=m.spawn,guid={seen.guid[1],seen.guid[2],seen.guid[3],seen.guid[4]},entry=m.entry}
            else list[i]=m;exact=exact and m.guid~=nil end
        end
        if not exact then resolve();return operation end
        local records=E.KnownRecords(list)
        for i,r in ipairs(records) do
            if r.partial then r.entry=members[i].entry; for _,k in ipairs(keys) do r[k]=expected[i][k] end end
        end
        viaSet(list,records,resolve)
        return operation
    end
    local targets,values={},{}
    for i,m in ipairs(members) do targets[i]={spawn=m.spawn}; values[i]=pose(desired[i]) end
    -- Members orbit the pivot when it turns or scales, so their poses include positions.
    local edit,why=E.Edit({targets=targets},{action="Patch",fields=batchFields(fields),values=values,
        historyReplay=true,validate=function(objects) return current(objects and objects.records) end},finish)
    if not edit then
        if EditMode.InteractionLifecycle then EditMode.InteractionLifecycle.Untrack(operation) end
        return nil,why
    end
    operation.edit=edit
    return operation
end

-- Sections a full read returns, limited by the session's rights from HELLO.
local function fullSections(record)
    local service=EditMode.ObjectService
    local rights=service.capabilities and service.capabilities.sections or 191
    for _,bit in ipairs({1,2,4,8,16,32,128}) do
        if W.Has(rights,bit) and not W.Has(record.sections or 0,bit) then return false end
    end
    return true
end
-- An observed service record of this exact incarnation can stand in for an inspection read.
-- It is display data only: every commit reads its targets again. A record read before a change to
-- its group's structure (E.GroupChangedSince) may name a former leader, so it is read again.
local function known(session,target)
    local record=session.observations and session.observations[target.spawn]
    if record and record.source=="EPSILON_OBJ_INFO" and not record.cached and record.spawn==target.spawn and
        record.context==session.context and Records.SameGuid(record.guid,target.guid) and fullSections(record) and
        not (type(record.readAt)=="number" and E.GroupChangedSince(record.groupLeader,record.readAt)) then
        return record
    end
end
local function inspectSelection(session,target,group)
    local field=group and "groupQuery" or "inspection"
    local pending,context={},session.context
    -- Publish ownership before Query: a full queue can fail synchronously. A group is read behind the
    -- selection set (E.QueryGroup), so its move, Undo or Redo can start from this read.
    target[field]=pending
    pending.query=(group and E.QueryGroup or E.Query)(group and {group=target.spawn} or {targets={{spawn=target.spawn,guid=target.guid}}},
        function(value,status,reason)
            if target.interrupted or target[field]~=pending or EditMode.Session~=session or session.context~=context
                or session.targets[target.generation]~=target then return end
            if status=="confirmed" then
                target.serviceSnapshot=value;target.serviceQueryRetry=nil;target.serviceQueryFailures=nil
                if group then target.groupQuery=nil;target.groupQueryFailure=nil
                else E.Publish(value.records[1]) end
            else
                if group then target.groupQueryFailure=reason end
                if retryableRead[reason] then
                    -- Double the delay per failure, up to 30 seconds, so a persistent failure cannot
                    -- drain the server work budget that edits share.
                    local failures=(target.serviceQueryFailures or 0)+1
                    target.serviceQueryFailures=failures
                    target[field]=nil;target.serviceQueryRetry=GetTime()+math.min(30,2^(failures-1))
                end
            end
        end)
end
-- A target no longer selected keeps its reads only for as long as it might be selected again; the
-- session keeps up to 256 targets. Session:Prune decides when (interrupted, or long behind a newer
-- selection) and that nothing it holds still needs the target; then the target lets go of its
-- reads, which for a saved group are whole rosters. Only the foreground target is shown,
-- previewed or read for, and an edit reads its objects itself, so one selected again reads again.
function E.ReleaseTarget(target)
    if not target then return end
    target.serviceSnapshot,target.previewSnapshot,target.groupDisplaySnapshot,target.previewEncoding=nil,nil,nil,nil
    target.inspection=nil
end
-- GroupClear confirms before the native selection roster publishes its replacement.
-- Retire this target now so that gap, or a delayed local adoption, cannot read the removed group.
function E.RetireGroup(target)
    if not target or not target.isGroup then return end
    target.groupRetired=true
    target.serviceSnapshot=nil;target.previewSnapshot=nil;target.groupDisplaySnapshot=nil;target.groupQuery=nil
end
-- The clear reply carries the former leader only. Correct known followers too,
-- without rewriting records retained by frozen queries or transform history.
function E.ClearGroupMembership(leader,context)
    local session=EditMode.Session
    if not leader or leader=="0" or not session or session.context~=context then return end
    for _,target in pairs(session.targets or {}) do
        if target.context==context and target.spawn==leader then E.RetireGroup(target) end
    end
    -- Gathered first, then published as one bulk publication (the clipboard and delete-undo
    -- caches settle once at its end), so publishing does not change the table being walked.
    local updates={}
    for _,record in pairs(session.observations or {}) do
        if record.context==context and record.groupLeader==leader then
            local updated={};for k,v in pairs(record) do updated[k]=v end
            updated.groupLeader,updated.groupCount="0",0
            if record.raw then
                updated.raw={};for k,v in pairs(record.raw) do updated.raw[k]=v end
                updated.raw[19]="0"
            end
            updates[#updates+1]=updated
        end
    end
    publishAll(updates)
end
-- LeaderSuccession: each leader a forced deletion took handed its group to a new leader, which
-- heirs names, or the group was removed. Known members that stay, the new leader among them,
-- follow it or leave the group, and the deleted leaders' group selections retire. deleted lists
-- the members known to be gone; an unconfirmed deletion names none, so only the listed
-- successions are followed. complete says heirs names every succession; when it does not, a
-- deleted leader it leaves out may have handed its group on, so that group's known members are
-- read again instead of being shown as ungrouped.
function E.FollowSuccession(heirs,snapshot,context,complete,deleted)
    local session=EditMode.Session
    if not session or session.context~=context then return end
    local led,gone,unknown={},{},{}
    for leader,heir in pairs(heirs or {}) do led[leader]=heir end
    for _,r in ipairs(deleted or {}) do gone[r.spawn]=true end
    for _,r in ipairs(snapshot and snapshot.records or {}) do
        if gone[r.spawn] and not led[r.spawn] and r.groupLeader and r.groupLeader~="0" and r.groupLeader==r.spawn then
            if complete then led[r.spawn]="0" else unknown[r.spawn]=true end
        end
    end
    if not next(led) and not next(unknown) then return end
    for _,target in pairs(session.targets or {}) do
        if target.context==context and (led[target.spawn] or unknown[target.spawn]) then E.RetireGroup(target) end
    end
    local changed,unread,affected={},{},{}
    for _,record in pairs(session.observations or {}) do
        local former=record.context==context and not gone[record.spawn] and record.groupLeader
        local leader=former and led[former]
        if leader then
            local updated={};for k,v in pairs(record) do updated[k]=v end
            updated.groupLeader,updated.groupName=leader,nil
            updated.groupCount=leader=="0" and 0 or nil
            if record.raw then
                updated.raw={};for k,v in pairs(record.raw) do updated.raw[k]=v end
                updated.raw[19]=leader
            end
            changed[#changed+1]=updated;affected[record.spawn]=true
        elseif former and unknown[former] then unread[#unread+1]={spawn=record.spawn};affected[record.spawn]=true end
    end
    -- The server set still records each member's former leader, so the next set action would be
    -- refused as Stale. A member this session holds no record of may be one of them.
    local state=Sets.current
    if state then
        for spawn in pairs(state.members) do
            local record=session.observations and session.observations[spawn]
            if affected[spawn] or not record or record.context~=context then E.ForgetSet();break end
        end
    end
    publishAll(changed)
    if #unread>0 then
        E.Query({targets=unread},function(read,status) if status=="confirmed" then publishAll(read.records) end end)
    end
    local inspector=EditMode.InspectorActions
    if inspector and inspector.InvalidateGroups then inspector.InvalidateGroups() end
end
-- A display-only enumeration survives preview retirement and read backoff. Never
-- use it to arm a transform or authorize a mutation: those require fresh proof.
function E.GroupDisplay(target)
    local session=EditMode.Session
    if not target or target.interrupted or not target.isGroup or target.groupRetired or not session or session.targets[session.foreground]~=target
        or target.world~=session.world or target.context~=session.context then return end
    local function matches(snapshot)
        local leader=snapshot and snapshot.records and snapshot.records[1]
        return snapshot and snapshot.group==target.spawn and leader and leader.spawn==target.spawn
            and leader.context==session.context and Records.SameGuid(leader.guid,target.guid)
    end
    if matches(target.serviceSnapshot) then target.groupDisplaySnapshot=target.serviceSnapshot end
    if matches(target.groupDisplaySnapshot) then return target.groupDisplaySnapshot end
end
function E.ClearGroupDisplay()
    -- The optional local flag also retires native membership display after a
    -- confirmed membership change.
    native(5,1)
end
-- A large saved group's preview is encoded over several ticks and offered to native only once the
-- encoding of the current snapshot is complete. Each tick encodes members within a time budget that
-- grows with the frame, as a read's conversion does (sliceBudget); each tick's members become one
-- string, joined at the end. Without a clock, E.PreviewSlice members a tick.
E.PreviewSlice=1024
-- Whether the gizmo shows for the selection with the editor closed: its tools are kept outside it
-- (the Gizmo Dial's gizmo and tools turn that on), or native shows the gizmo for a selection
-- (Spawn with Grab).
local function gizmoShown()
    local lite=EditMode.LiteMode
    return EPSILON_EDIT_MODE_ACTIVE==1 or (lite and lite.IsToolsActive and lite.IsToolsActive()) or false
end
-- Whether something is moving the selected group, or is about to, and so would use its preview: the
-- editor open; with it closed, the pointer on the gizmo (GIZMOHOVER names a Move or Rotate handle,
-- 1 to 11; 0 is none), a gizmo handle held (GIZMODRAG names its tool), or a drag, carry or
-- placement under way. The Scale gizmo reports no hover, so it counts from its drag. Nudge keys and
-- typed values need the editor. Without one of these a stale preview's read waits: a group command
-- typed in chat can move the leader any number of times, and the gizmo merely showing would not
-- use the read. A read once started is not stopped by the pointer leaving. An edit reads its group
-- itself (Dispatch), so it never waits for the preview.
function E.GroupPreviewWanted()
    if not EditMode.IsEditMode or EditMode.IsEditMode() then return true end
    if EPSILON_EDIT_MODE_DRAGGING==1 or (tonumber(EPSILON_EDIT_MODE_GIZMODRAG) or 0)>0 or
        EPSILON_EDIT_MODE_CARRYACTIVE==1 or EPSILON_EDIT_MODE_PREVIEWACTIVE==1 then return true end
    return gizmoShown() and (tonumber(EPSILON_EDIT_MODE_GIZMOHOVER) or 0)>0
end
-- Whether to arm a group's preview from the snapshot held. An armed preview also gives the group
-- its three-axis rotate gizmo (native's GroupRotationEnabled; unarmed, it turns about Z alone), so
-- it is armed whenever the gizmo shows, as well as when it is wanted. With nothing showing, a lease
-- that ends (runtime bit 32) is not renewed: the encoding of every member and native's copy of
-- them wait until the editor opens or the gizmo shows. The group's highlight and snapping lists
-- outlast the preview in native, and a member moved meanwhile makes the next arm stale.
function E.GroupPreviewArmable()
    return E.GroupPreviewWanted() or gizmoShown()
end
function E.Tick(session)
    if not E.Ready() then return end
    local target=session.targets[session.foreground]
    if not target or target.interrupted or not target.spawn or session:HasPending(target.spawn) or (target.isGroup and target.groupRetired) then return end
    -- A held drag or key nudge of one object: read it now, so the release sends its edit at once.
    if EPSILON_EDIT_MODE_DRAGGING==1 and not target.isGroup and (tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0)<2 then
        E.Prefreeze(session,target)
    end
    if target.serviceQueryRetry and GetTime()<target.serviceQueryRetry then return end
    if not target.isGroup then
        if not target.serviceSnapshot and not target.inspection then
            local record=known(session,target)
            if not record then inspectSelection(session,target,false)
            elseif EditMode.GetSelectionToken()==target.generation then
                target.inspection={reused=record}; present(session,record)
            end
        end
        return
    end
    -- The session can tick before GroupEditing sees the adoption ACK. Land its read first.
    local groups=EditMode.GroupEditing
    if groups and groups.request and groups.request.adoption then
        groups.Tick()
        if groups.request then return end
    end
    local snapshot=target.serviceSnapshot
    E.GroupDisplay(target)
    -- Native retirement (cancel, unload or an external pose change) must not leave
    -- Lua believing an old cohort is still armed.
    if target.previewSnapshot then
        local state=native(7,target.generation)
        if state==0 then target.previewSnapshot=nil
        elseif state==1 then
            if target.previewRefusals and GetTime()-(target.previewArmedAt or 0)>5 then target.previewRefusals=nil end
        elseif state==2 and target.serviceSnapshot~=target.previewSnapshot and E.HeldGroup(target,target.spawn)==target.serviceSnapshot then
            -- The leader moved by this editor's own Undo or Redo, whose records the target already
            -- holds (E.HoldGroupRecords): the next preview arms from them, with no read.
            target.previewSnapshot=nil
        elseif state==2 then
            target.serviceSnapshot=nil;target.previewSnapshot=nil;target.groupQuery=nil
            -- A leader that never passes refuses every fresh read the same way: say so once,
            -- and stop spending the server's read budget on the same answer.
            local refused=(target.previewRefusals or 0)+1
            target.previewRefusals=refused
            if refused==3 and EditMode.Feedback and EditMode.Feedback.Warning then
                EditMode.Feedback.Warning("This group can't be moved right now. You can still move its objects one at a time.")
            end
            target.serviceQueryRetry=GetTime()+(refused<3 and 1 or math.min(30,2^(refused-2)))
            return
        end
    end
    if snapshot and snapshot.group then
        local leader=snapshot.records[1]
        if session.RefreshExternalSelection and target.externalApplied~=leader then
            if not session.observations or session.observations[leader.spawn]~=leader then E.Publish(leader) end
            session:RefreshExternalSelection(leader,snapshot)
        end
        E.GroupDisplay(target)
    end
    -- An idle preview retires when its lease ends, and the arm below restores it from the same read.
    if (not snapshot or not snapshot.group) and not target.groupQuery then
        -- Read when something can use it (E.GroupPreviewWanted): the editor opening, the pointer
        -- reaching the gizmo, a drag starting. The selection stays meanwhile.
        if E.GroupPreviewWanted() then inspectSelection(session,target,true) end
    elseif snapshot and snapshot.group and target.previewSnapshot~=snapshot and E.GroupPreviewArmable() then
        -- Native may decline to arm for many frames; encode each snapshot once. A new snapshot starts
        -- the encoding again. Each member carries its spawn, and the 32-bit member count gives a saved
        -- group no fixed size.
        local encoded=target.previewEncoding
        if not encoded or encoded.snapshot~=snapshot then
            encoded={snapshot=snapshot,next=1,
                out={W.U64(target.generation%4294967296,math.floor(target.generation/4294967296)),W.UInt(#snapshot.records,4)}}
            target.previewEncoding=encoded
        end
        if not encoded.bytes then
            local records,out=snapshot.records,encoded.out
            local clock=type(debugprofilestop)=="function" and debugprofilestop
            local budget=clock and sliceBudget(encoded,clock)
            local started=encoded.sliceAt
            local first=encoded.next
            local last=clock and #records or math.min(#records,first+E.PreviewSlice-1)
            local chunk,i={},first
            while i<=last do
                local r=records[i]
                chunk[#chunk+1]=W.U64(r.guid[1],r.guid[2])..W.U64(r.guid[3],r.guid[4])
                chunk[#chunk+1]=W.Spawn(r.spawn)
                for _,k in ipairs(keys) do chunk[#chunk+1]=W.Float(r[k]) end
                i=i+1
                if clock and i<=last and (i-first)%32==0 and clock()-started>=budget then break end
            end
            encoded.next=i
            out[#out+1]=table.concat(chunk)
            if i<=#records then return end
            encoded.bytes,encoded.out=table.concat(out),nil
        end
        local accepted=native(4,encoded.bytes,1,1)
        if accepted==1 then target.previewSnapshot,target.previewEncoding,target.previewArmedAt=snapshot,nil,GetTime() end
    end
end

-- options.select asks the server to select the new object; ObjectService:Modify sends it only where
-- both ends support it, once the greeting has said so.
function E.Create(entry,placement,callback,options)
    entry=tonumber(entry)
    if not entry or entry==0 or entry~=math.floor(entry) or math.abs(entry)>4294967295 then return nil,"That ID isn't valid." end
    local value={entry=math.abs(entry)}; local fields=8+1+2
    for k,v in pairs(placement or {}) do value[k]=v end
    if value.x==nil and value.y==nil and value.z==nil then
        if not C_Epsilon or not C_Epsilon.GetPosition then return nil,"Your position isn't known yet. Try again." end
        value.x,value.y,value.z=C_Epsilon.GetPosition()
    end
    if value.x==nil or value.y==nil or value.z==nil then return nil,"Placement target was incomplete." end
    value.rx,value.ry,value.rz=value.rx or 0,value.ry or 0,value.rz or math.deg(GetPlayerFacing() or 0)
    if value.scale then
        -- The runtime and the server refuse these before anything is created; say why here.
        local scale=tonumber(value.scale)
        if not scale or scale~=scale or scale<=0 then return nil,"Scale must be above 0 and at most 50." end
        if scale>W.MaxScale then
            local Session=EditMode.EditSession
            return nil,Session and Session.ScaleLimitReason and Session.ScaleLimitReason(false)
                or "Objects can't be larger than scale 50."
        end
        value.scale=scale;fields=fields+4
    end
    -- An initial animation state (`.gobject anim`), such as the one that shows a model
    -- hidden in Stand. Zero means none, as the server stores it.
    if value.animation~=nil then
        local animation=tonumber(value.animation)
        if not animation or animation<0 or animation>65535 or animation~=math.floor(animation) then
            return nil,"That animation isn't valid."
        end
        if animation>0 then fields=fields+128;value.animation=animation else value.animation=nil end
    end
    -- A kept object's visibility range (`.gobject set visibility`). Zero is the default, which
    -- a creation need not ask for: the field has its own permission.
    if value.visibility~=nil then
        local visibility=tonumber(value.visibility)
        if not visibility or visibility<-1 or visibility>2147483647 or visibility~=math.floor(visibility) then
            return nil,"That visibility value isn't valid."
        end
        if visibility~=0 then fields=fields+256;value.visibility=visibility else value.visibility=nil end
    end
    if value.appearance then
        local appearance=EditMode.DockAppearance and EditMode.DockAppearance.Normalize(value.appearance)
        if not appearance then return nil,"This saved appearance can't be used." end
        value.appearance=nil
        if appearance.mode==1 or appearance.mode==2 then
            fields=fields+(appearance.mode==2 and 32 or 16);value.color={unpack(appearance.color)}
        elseif (appearance.spell or 0)>0 then fields=fields+64;value.spell=appearance.spell end
    end
    return E.Edit(nil,{action="Create",fields=fields,values={value},displayId=entry<0,
        select=options and options.select and true or nil},callback)
end
