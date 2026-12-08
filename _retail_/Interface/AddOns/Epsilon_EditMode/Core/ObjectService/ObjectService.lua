local _, EditMode = ...
local W=EditMode.ObjectServiceWire
local Service={}
EditMode.ObjectServiceClass=Service
-- Exact-GUID identity reads carry this permit: they may retry a lost greeting at once and are
-- shared under their own key.
local IdentityRead={}
local retryableGreeting={timeout=true,["queue-full"]=true,["transport-unavailable"]=true,Busy=true,Stale=true}
-- A status poll answered with these means the server no longer holds the operation.
local forgottenOperation={UnknownOperation=true,ReplayExpired=true}
local GreetingRetrySeconds=5
-- Busy means the server asks for a pause: its share of the tick or the account's budget is spent, or a
-- job is still running. Nothing was applied. A read or a set request backs off from a quarter second to
-- two seconds between tries, and gives up after this long. So does a set job, since Busy can also mean
-- its set is still in use, and the editor then rebuilds the set.
local BusyRetrySeconds=30
-- A change waits longer, from a tenth of a second between tries: the server delays work when it is
-- loaded, and the change stays queued meanwhile.
local ChangeBusyRetrySeconds=600
-- A change that has waited this long is reported to the player, and again each time as long passes.
local BehindSeconds=120
local function copyGuid(guid)
    if type(guid)~="table" or #guid~=4 then return end
    local copy,any={},false
    for i=1,4 do
        local n=guid[i]
        if type(n)~="number" or n~=n or n<0 or n>4294967295 or n~=math.floor(n) then return end
        copy[i]=n;any=any or n~=0
    end
    return any and copy or nil
end
local function sameGuid(a,b)
    if not a or not b then return false end
    for i=1,4 do if a[i]~=b[i] then return false end end
    return true
end
local function statusName(status)
    for name,value in pairs(W.Status) do if value==status then return name end end
    return "Unknown"
end
-- Request deadlines need a clock that advances within a frame. Keep snapshot
-- timestamps on options.now: existing snapshot consumers use that clock domain.
local function requestTime(service)
    return (service.options.requestNow or service.options.now)()
end
-- The delay before the next try of a Busy request, or nil once it has waited long enough.
local function busyDelay(service,state,limit,first)
    local now=requestTime(service)
    state.busySince=state.busySince or now
    if now-state.busySince>=(limit or BusyRetrySeconds) then return nil end
    local delay=state.busyDelay or first or .25
    state.busyDelay=math.min(2,delay*2)
    return delay
end
-- MODIFY, EDIT and DOODAD change the world; the server runs one of them per session at a time.
local function mutating(verb) return verb==3 or verb==6 or verb==8 end
local flushPagedReads -- Below, with the operation log's record of a read of several pages.
function Service.New(options)
    return setmetatable({options=options,pending={},waiting={},snapshots={},reads={},ready=false}, {__index=Service})
end
function Service:Reset(reason)
    local pending,waiting,held=self.pending,self.waiting,self.mutations
    self.pending,self.waiting,self.snapshots,self.reads,self.mutations={}, {}, {}, {}, {}
    self.ready,self.hello,self.unavailable=false,nil,false
    self.behindWarned,self.quietRetry,self.quietRetried=nil,nil,nil
    self.context,self.unavailableReason,self.greetedAt=nil,nil,nil
    -- The fourth argument marks a retired request: no later callback arrives.
    for _,p in pairs(pending) do p.callback(nil,mutating(p.verb) and "unknown" or "cancelled",reason,true) end
    -- A held mutation was never sent, so it cannot have changed anything.
    for _,item in ipairs(held or {}) do item.callback(nil,"cancelled",reason,true) end
    for _,callback in ipairs(waiting) do callback(false,reason) end
    -- No timing of the old connection follows: the reads it ended are logged now.
    flushPagedReads(self)
    self.readTimings=nil
end
-- The server runs one mutation per session: a MODIFY or EDIT that arrives while an earlier one is
-- still waiting for its database commit is answered Busy. The editor finishes an edit at its applied
-- reply, so the next one can come before that commit; later mutations wait here, in order, and
-- each is sent once the one before it has its final reply.
function Service:MutationInFlight()
    for _,request in pairs(self.pending) do
        if mutating(request.verb) then return true end
    end
    return false
end
function Service:FlushMutations()
    local queue=self.mutations
    while queue and queue[1] and not self:MutationInFlight() do
        local item=table.remove(queue,1)
        if item.send()=="retry" then table.insert(queue,1,item); return end
    end
end
function Service:NextId()
    local low,high=self.options.nextId()
    return low and high and W.U64(low,high)
end
-- stamp: the time an entry held back until later describes (OperationLog.Stamp).
local function trace(verb,id,status,detail,reason,reply,stamp)
    if EditMode.OperationLog then pcall(EditMode.OperationLog.Service,verb,id,status,detail,reason,reply,stamp) end
end
local function describe(options,snapshot)
    if not EditMode.OperationLog then return end
    local ok,value=pcall(EditMode.OperationLog.ServiceDetail,options,snapshot)
    return ok and value or nil
end
local function logStamp()
    local log=EditMode.OperationLog
    if not (log and log.Stamp) then return end
    local ok,value=pcall(log.Stamp)
    return ok and value or nil
end
-- A read of several pages is one operation log line, written when it ends (OperationLog.PagedRead).
-- With the server's Timing feature, the cost it reports for each page is added to that line instead
-- of a line per page. The server sends it just after the page's reply, so the line waits for the
-- last page's for a moment (Tick).
local PagedReadGrace=.25
local function beginPagedRead(service,detail,started)
    return {detail=detail,started=started or requestTime(service),pages=0,ids={},timed=0,worldUs=0,longestUs=0}
end
local function trackPage(service,book,id)
    service.readTimings=service.readTimings or {}
    service.readTimings[id]=book
    book.ids[#book.ids+1]=id
end
-- Whether the server may still report the cost of one of the read's pages.
local function timingDue(service,book)
    local timings=service.readTimings
    if not timings or not W.Has(service.capabilities and service.capabilities.features or 0,W.Feature.Timing) then return false end
    for _,id in ipairs(book.ids) do if timings[id]==book then return true end end
    return false
end
local function writePagedRead(service,book)
    if book.written then return end
    book.written=true
    local timings=service.readTimings or {}
    for _,id in ipairs(book.ids) do if timings[id]==book then timings[id]=nil end end
    local log=EditMode.OperationLog
    if log and log.PagedRead then pcall(log.PagedRead,book) end
end
local function endPagedRead(service,book,records,status,reason)
    local now=requestTime(service)
    book.records,book.status,book.reason=records,status,reason
    book.seconds,book.endedAt=math.max(0,now-book.started),now
    if not timingDue(service,book) then writePagedRead(service,book) end
end
-- Applies a timing message to the read of several pages it belongs to. False for any other.
local function pagedReadTiming(service,timing)
    local book=service.readTimings and service.readTimings[timing.id]
    if not book then return false end
    service.readTimings[timing.id]=nil
    local cost=tonumber(timing.worldUs) or 0
    book.timed,book.worldUs,book.longestUs=book.timed+1,book.worldUs+cost,math.max(book.longestUs,cost)
    if book.endedAt and not timingDue(service,book) then writePagedRead(service,book) end
    return true
end
-- Writes the line of each read that ended at least grace seconds ago (every one without grace).
function flushPagedReads(service,now,grace)
    local timings=service.readTimings
    if not timings or not next(timings) then return end
    local due={}
    for _,book in pairs(timings) do
        if book.endedAt and (not grace or now-book.endedAt>=grace) then due[book]=true end
    end
    for book in pairs(due) do writePagedRead(service,book) end
end
-- kind and body name the request for the runtime, which builds and sends it: Hello,
-- OperationStatus (body is the operation's id), Query, Modify, Set or Edit with its option table.
-- note, when given, writes this request's operation log lines instead (a read of several pages).
function Service:Send(verb,kind,context,body,callback,detail,permit,note)
    note=note or trace
    local function reject(reason,why)
        -- why: the runtime's reason for a request it refused to build, for the operation log.
        note(verb,nil,"rejected",type(why)=="string" and ((detail or "").." ("..why..")") or detail,reason)
        return nil,reason
    end
    local count=0
    for _ in pairs(self.pending) do count=count+1 end
    -- A timed-out mutation keeps its original slot. Reserve one of the eight
    -- slots for result recovery so a full queue cannot starve status queries.
    if count>=(verb==4 and 8 or 7) then return reject("queue-full") end
    local id=self:NextId(); if not id then return reject("transport-unavailable") end
    local request
    local function result(reply,status,reason,final)
        local loggedDetail=detail
        local now=requestTime(self)
        if reason=="timeout" then
            loggedDetail=(detail or "")..(" wait=%.3fs idle=%.3fs"):format(
                math.max(0,now-request.started),math.max(0,now-request.last))
        elseif reply then
            -- Every answered request logs its round trip from sending to this reply.
            loggedDetail=(detail or "")..(" rtt=%dms"):format(math.floor(math.max(0,now-request.started)*1000+.5))
        end
        note(verb,request.id,status,loggedDetail,reason,reply)
        return callback(reply,status,reason,final)
    end
    local started=requestTime(self)
    -- kind, context and body are kept: a change answered Busy is asked again from them (ResendBusy).
    request={id=id,verb=verb,callback=result,started=started,last=started,kind=kind,context=context,body=body}
    -- The request is pending before it leaves, so that its reply always finds it.
    self.pending[id]=request
    local sent,reason,why=self.options.request(kind,id,context,body)
    if not sent then
        self.pending[id]=nil
        if reason=="invalid-request" then return reject(reason,why) end
        return reject(reason or "transport-unavailable")
    end
    note(verb,id,"sending",detail)
    return request
end
function Service:Hello(permit)
    if self.hello or self.ready or self.unavailable then return end
    local function complete(reply,status,reason)
        -- Reset already detached the old waiters and opened a new context.
        -- Cancelling the old greeting must not poison that new negotiation.
        if status=="cancelled" then return end
        self.hello=nil
        if not reply or status~="confirmed" then
            self.unavailable,self.unavailableReason=true,reason or "unsupported"
            -- Without the runtime nothing could be sent; with it, the server did not greet. While the
            -- runtime is starting nothing is said, and the next demand greets again at once.
            local missing=EditMode.RuntimeRunning and not EditMode.RuntimeRunning()
            local text=missing and EditMode.RuntimeMissingText()
            -- The tick's own greeting, which no action waits for (at login or after a phase change,
            -- while the server is still placing the player), is asked once more before a lost or busy
            -- answer is reported (see Tick). A greeting an action waits for, a second loss, or a
            -- refusal is reported at once.
            local quiet=#self.waiting==0 and not self.quietRetried and retryableGreeting[self.unavailableReason]
            if missing and not text then self.greetedAt=nil
            elseif quiet then self.quietRetry=true
            elseif EditMode.GameObjectTransport then
                EditMode.GameObjectTransport.Warn(text or "Edit Mode can't change objects on this realm right now.")
            end
            local waiting=self.waiting; self.waiting={}
            for _,callback in ipairs(waiting) do callback(false,reason or "unsupported") end
            return
        end
        self.context,self.capabilities,self.ready=reply.context,reply,true
        self.unavailableReason=nil
        local waiting=self.waiting; self.waiting={}
        for _,callback in ipairs(waiting) do callback(true) end
    end
    self.greetedAt,self.quietRetry=requestTime(self),nil
    local request,reason=self:Send(1,"Hello",W.Zero,nil,complete,nil,permit)
    self.hello=request
    if not request then complete(nil,"rejected",reason) end
end
function Service:Ensure(callback,permit)
    if permit==IdentityRead and (not self.epoch or self.epoch==0) then
        callback(false,"transport-unavailable");return false
    end
    if self.ready then callback(true); return true end
    if self.unavailable then
        local due=not self.greetedAt or requestTime(self)-self.greetedAt>=GreetingRetrySeconds
        if retryableGreeting[self.unavailableReason] and (permit==IdentityRead or due) then
            -- A new demand may recover a lost/busy greeting; other callers at most once
            -- per interval. Tick retries only its own lost greeting, once, and an unsupported or
            -- denied contract remains terminal.
            self.unavailable,self.unavailableReason=false,nil
        else callback(false,self.unavailableReason or "unsupported");return false end
    end
    if #self.waiting>=8 then callback(false,"queue-full"); return false end
    self.waiting[#self.waiting+1]=callback; self:Hello(permit); return true
end
-- reply: a reply as the runtime read it (ObjectServiceWire's Poll).
function Service:Receive(reply)
    if type(reply)~="table" then return false end
    if reply.verb==7 then
        -- The server's cost of a request it has already answered, for the operation log.
        if reply.context~=self.context then return false end
        if pagedReadTiming(self,reply) then return true end
        if EditMode.OperationLog and EditMode.OperationLog.ServiceTiming then
            pcall(EditMode.OperationLog.ServiceTiming,reply)
        end
        return true
    end
    local request=self.pending[reply.id]
    if not request or request.verb~=reply.verb then return false end
    if reply.verb~=1 and reply.context~=self.context then
        if reply.status==W.Status.ContextChanged then self:Reset("context-changed") end
        return false
    end
    if reply.verb==4 and reply.status==0 then
        trace(4,reply.id,"confirmed")
        self.pending[reply.id]=nil
        if request.operation and reply.operation.id==request.operation then
            -- The nested response is already decoded. Deliver it against its original request.
            self:Deliver(reply.operation)
        end
        return true
    end
    self:Deliver(reply)
    return true
end
function Service:Deliver(reply)
    local request=self.pending[reply.id]
    if not request or request.verb~=reply.verb or (reply.verb~=1 and reply.context~=self.context) then return end
    if reply.status==W.Status.AppliedQueued then
        request.last=requestTime(self);request.lastReply=request.last
        if not request.applied then request.applied=true; request.callback(reply,"applied","persistence-pending") end
        return
    end
    if reply.status==W.Status.Busy and mutating(request.verb) and self:RetryBusy(request) then return end
    self.pending[reply.id]=nil
    request.callback(reply,reply.status==W.Status.Ok and "confirmed" or reply.status==W.Status.Partial and "unknown" or "rejected",statusName(reply.status),true)
    if mutating(request.verb) then self:FlushMutations() end
end
-- A change refused as Busy before the server queued it was not applied, so it can be asked again. It
-- keeps its place ahead of the held changes and goes out as a new request after a pause, since the server
-- may keep the refusal on record under the old id. It is retried for as long as it could still apply
-- (request.fresh) and at most ChangeBusyRetrySeconds. Only then, or without timers, is Busy its final
-- answer. A job that was queued and then ended Busy is finished: that answer stands.
function Service:RetryBusy(request)
    if request.applied or not request.kind then return false end
    if not (C_Timer and C_Timer.After) then return false end
    if request.fresh and not request.fresh() then return false end
    request.busy=request.busy or {}
    local delay=busyDelay(self,request.busy,request.setTarget and BusyRetrySeconds or ChangeBusyRetrySeconds,.1)
    if not delay then return false end
    local context,now=self.context,requestTime(self)
    -- Until it is asked again the change waits on this client, not on a reply (see Tick).
    request.last,request.retryAt=now,now+delay
    if not request.busyTraced then request.busyTraced=true; trace(request.verb,request.id,"waiting",nil,"Busy") end
    C_Timer.After(delay,function()
        if self.context==context then self:ResendBusy(request) end
    end)
    return true
end
-- Asks a change that waits after Busy again, as a new request. Its timer does this, and the tick when
-- the timer is late.
function Service:ResendBusy(request)
    if self.pending[request.id]~=request or not request.retryAt then return end
    request.retryAt=nil
    local id=self:NextId()
    local previous=request.id
    self.pending[previous]=nil
    local sent=false
    if id then
        -- Pending under its new id before it leaves, as in Send.
        request.id=id; self.pending[id]=request
        sent=self.options.request(request.kind,id,request.context,request.body)
        if not sent then self.pending[id]=nil; request.id=previous end
    end
    if not sent then
        request.callback(nil,"rejected","transport-unavailable",true)
        self:FlushMutations()
        return
    end
    local now=requestTime(self)
    -- The change has waited since it was first sent (WaitingSince); the round trip and the reply
    -- timeout are this request's.
    request.queuedAt=request.queuedAt or request.started
    request.started,request.last=now,now
end
-- When the oldest change still waiting was made: one held behind another, one the server keeps
-- answering Busy, or one whose job is still running. Nil when no change waits.
function Service:WaitingSince()
    local oldest
    for _,request in pairs(self.pending) do
        local since=request.queuedAt or request.started
        if mutating(request.verb) and (not oldest or since<oldest) then oldest=since end
    end
    for _,item in ipairs(self.mutations or {}) do
        if item.queuedAt and (not oldest or item.queuedAt<oldest) then oldest=item.queuedAt end
    end
    return oldest
end
-- Tells the player once a change has waited BehindSeconds, and again each time as long passes while
-- one still has. The change stays queued; this only says why nothing seems to happen.
function Service:CheckBehind(now)
    local oldest=self:WaitingSince()
    if not oldest or now-oldest<BehindSeconds then self.behindWarned=nil; return false end
    if self.behindWarned and now-self.behindWarned<BehindSeconds then return false end
    self.behindWarned=now
    local text="The server is slow. Your changes are still queued and will go through."
    if self.options.behind then self.options.behind(text,now-oldest)
    elseif EditMode.Feedback and EditMode.Feedback.Warning then pcall(EditMode.Feedback.Warning,text) end
    return true
end
function Service:OperationStatus(request)
    local pending=self.pending[request.id]
    if pending~=request then return false end
    for _,poll in pairs(self.pending) do
        if poll.verb==4 and poll.operation==request.id then return false end
    end
    local poll=self:Send(4,"OperationStatus",self.context,request.id,
        function(_,status,reason)
            if status~="rejected" or self.pending[request.id]~=request then return end
            if forgottenOperation[reason] then
                -- No later poll can answer it; retire the slot with an unconfirmed outcome.
                self.pending[request.id]=nil; request.callback(nil,"unknown",reason,true)
            elseif not request.warned then
                request.warned=true; request.callback(nil,"unknown",reason)
            end
        end)
    if poll then poll.operation=request.id end
    return poll~=nil
end
-- Handle a burst of waiting replies in one tick, in arrival order, up to this budget.
local RepliesPerTick=16
-- Between ticks, waiting replies are read every frame, for at most this long per frame.
local DrainSeconds=.004
-- Reads waiting replies in arrival order. False when the connection is gone.
local function receive(self,deadline)
    for _=1,RepliesPerTick do
        -- Check the connection and local context before each reply, as a single poll did.
        local epoch,reply=self.options.poll()
        local localContext=self.options.context()
        if self.epoch~=epoch or self.localContext~=localContext then
            self:Reset("context-changed"); self.epoch,self.localContext=epoch,localContext
        end
        if not epoch or epoch==0 then return false end
        if reply==nil then break end
        -- false: a reply the runtime could not read and dropped. The next one may be fine.
        if reply then self:Receive(reply) end
        if deadline and (not next(self.pending) or requestTime(self)>=deadline) then break end
    end
    return true
end
-- A reply need not wait for the next tick while requests wait for one. Expiry, status polls and
-- HELLO stay on the tick.
function Service:Drain()
    if not next(self.pending) then return end
    receive(self,requestTime(self)+DrainSeconds)
end
function Service:Tick()
    -- Learn the runtime's bits as soon as it answers, so a later world change finds them known.
    if self.runtimeFeatures==nil then self:RuntimeFeatures() end
    if not receive(self) then return end
    if self.quietRetry and self.unavailable and requestTime(self)-(self.greetedAt or 0)>=GreetingRetrySeconds then
        -- The one quiet retry of a lost greeting that no action waited for (see Hello).
        self.quietRetry,self.quietRetried,self.unavailable,self.unavailableReason=nil,true,false,nil
    end
    if not self.ready and not self.unavailable then self:Hello() end
    local now=requestTime(self); local expired,late={}, {}
    for _,request in pairs(self.pending) do
        -- A change waiting to be asked again after Busy has no reply to wait for, so it cannot time out.
        -- Its timer asks it again; one a second late is asked here.
        if request.retryAt then
            if now>=request.retryAt+1 then late[#late+1]=request end
        elseif now-request.last>=3 then expired[#expired+1]=request end
    end
    for _,request in ipairs(late) do self:ResendBusy(request) end
    table.sort(expired,function(a,b)
        -- Retire expired reads/polls first, then recover the longest-waiting
        -- mutation. Successful polls must not monopolize the reserved slot.
        if mutating(a.verb)~=mutating(b.verb) then return not mutating(a.verb) end
        if a.last~=b.last then return a.last<b.last end
        return a.id<b.id
    end)
    for _,request in ipairs(expired) do
        if self.pending[request.id]==request then
            if mutating(request.verb) then
                -- A set transform runs in server-side slices after its applied reply; quiet
                -- polling follows its progress instead of reporting it as lost.
                if not request.warned and not (request.setJob and request.applied) then
                    request.warned=true; request.callback(nil,"unknown","timeout")
                end
                -- A mutation whose polls still answer that it is applied and pending stays tracked;
                -- only silence since its last answer (or its dispatch) retires it.
                if self.pending[request.id]==request then
                    if now-(request.applied and request.lastReply or request.started)<(self.capabilities and self.capabilities.resultSeconds or 300) then
                        if self:OperationStatus(request) then request.last=now end
                    else self.pending[request.id]=nil; request.callback(nil,"unknown","result-expired",true) end
                end
            else self.pending[request.id]=nil; request.callback(nil,"rejected","timeout",true) end
        end
    end
    -- A mutation retired by a status poll or its result lifetime releases the next held one.
    self:FlushMutations()
    self:CheckBehind(now)
    flushPagedReads(self,now,PagedReadGrace)
end
-- The loaded runtime's feature bits, nil until it has answered once. They never change while the game
-- runs, but the runtime answers only for the world it last published: during a zone, phase or map change
-- it says nothing until it publishes the new one. Its last answer stands for that moment, so a world
-- change is not taken for an older runtime.
function Service:RuntimeFeatures()
    local bits=self.options.features and self.options.features()
    if type(bits)=="number" then self.runtimeFeatures=bits end
    return self.runtimeFeatures
end
function Service:Feature(feature)
    if self.options.features and not W.Has(self:RuntimeFeatures() or 0,feature) then
        return false,"This action needs a newer version of Edit Mode."
    end
    if not W.Has(self.capabilities and self.capabilities.features or 0,feature) then
        return false,"This isn't available on this realm yet."
    end
    return true
end
-- The loaded native runtime alone; client-side features such as group previews need no server bit.
function Service:Runtime(feature)
    return W.Has(self:RuntimeFeatures() or 0,feature)
end
-- The server alone, for its own behavior that the runtime takes no part in.
function Service:ServerFeature(feature)
    return W.Has(self.capabilities and self.capabilities.features or 0,feature)
end
-- Exact and group reads with the same targets and sections can share one request.
local function readKey(options,context)
    if options.nearby or options.nearest or options.snapshot then return end
    local key={tostring(context),tostring(options.sections or 191)..":"..tostring(options.includeGroupSummary==true)}
    if options.group then key[3]="group "..tostring(options.group)
    elseif options.targets then
        for _,target in ipairs(options.targets) do
            local g=target.guid or {0,0,0,0}
            key[#key+1]=tostring(target.spawn or "0").." "..table.concat({g[1],g[2],g[3],g[4]}," ")
        end
    else return end
    return table.concat(key,"|")
end
function Service:Identity(guid,callback)
    local exact=copyGuid(guid)
    if not exact then callback(nil,"rejected","invalid-guid");return nil end
    -- Establish the current native connection/context before registering the shared read or
    -- sending HELLO. A context reset cannot discard this new read's subscribers, and another
    -- demand may share the same greeting/query.
    self:Tick()
    -- Keep this object's existing group membership for copy/delete Undo. This is
    -- a single-object projection, without group selectors or group summaries.
    return self:Query({targets={{guid=exact}},sections=191},callback,IdentityRead)
end
-- Selection preparation shares one frozen membership capture for all exact GUIDs.
function Service:Identities(guids,callback)
    if type(guids)~="table" or #guids<1 or #guids>W.MaxTargets then
        callback(nil,"rejected","invalid-guid");return nil
    end
    local targets,seen={},{}
    for _,guid in ipairs(guids) do
        local exact=copyGuid(guid)
        if not exact then callback(nil,"rejected","invalid-guid");return nil end
        local key=table.concat(exact,":")
        if not seen[key] then targets[#targets+1]={guid=exact};seen[key]=true end
    end
    self:Tick()
    return self:Query({targets=targets,sections=191},callback,IdentityRead)
end
function Service:Query(options,callback,permit)
    local key=readKey(options,self.options.context and self.options.context())
    if key and permit==IdentityRead then key="identity|"..key end
    if not key then return self:Read(options,callback,permit) end
    -- A caller that joins an identical read in flight gets the same result. Each caller has its
    -- own handle, so cancelling one detaches only that caller; the shared read still completes.
    local handle,callers={},self.reads[key]
    if callers then callers[#callers+1]={handle=handle,callback=callback}; return handle end
    callers={{handle=handle,callback=callback}}
    self.reads[key]=callers
    self:Read(options,function(value,status,reason,final)
        if self.reads[key]==callers then self.reads[key]=nil end
        for _,caller in ipairs(callers) do
            if not caller.handle.cancelled then caller.callback(value,status,reason,final) end
        end
    end,permit,function()
        for _,caller in ipairs(callers) do if not caller.handle.cancelled then return true end end
        return false
    end)
    return handle
end
-- A read too large for one reply continues from the snapshot the server froze for it: any page of
-- it, by offset, until its lease ends. Once a wide read's first page has said how many records
-- there are and how many fit in a page, the rest are asked for together: at most ParallelPages
-- at a time, which leaves room for other requests in Send's seven slots, each ParallelStride of a
-- page past the one before. Records vary in size, so a page can hold fewer than the first: one that
-- stops short of where the next began leaves a gap, which is asked for next, and records two pages
-- share are kept once. The records reach the caller in offset order, in one callback. A Busy page, a
-- page at another offset or a full request queue turns the read back to one page at a time, from
-- the first record still missing, with the same pause after Busy. Identity and legacy reads keep
-- one page at a time.
Service.ParallelPages,Service.ParallelStride=4,.9
function Service:Read(options,callback,permit,wanted)
    local query={records={},cancelled=false}
    self:Ensure(function(ready,reason)
        if not ready then callback(nil,"rejected",reason);return end
        if query.cancelled or (wanted and not wanted()) then callback(nil,"cancelled","cancelled");return end
        if permit==IdentityRead and options.sections~=191 then
            callback(nil,"rejected","identity-projection");return
        end
        -- Optional Nearby metadata degrades to the original projection on older
        -- servers/runtimes. Explicit summary reads must be supported at both ends.
        local sections=options.sections or 191
        local supported,why=self:Feature(8)
        local permitted=W.Has(self.capabilities and self.capabilities.sections or 0,256)
        if options.includeGroupSummary and supported and permitted and not W.Has(sections,256) then
            sections=sections+256
        end
        if W.Has(sections,256) and (not supported or not permitted) then
            callback(nil,"rejected",not supported and why or "You can't view group details here.");return
        end
        local original=options;options={}
        for k,v in pairs(original) do options[k]=v end
        options.sections=sections;query.sections=sections
        options.wide=self:Feature(W.Feature.WideCounts) and true or false
        if options.nearby or options.nearest then
            local supported,why=self:Feature(4)
            if not supported then callback(nil,"rejected",why); return end
        end
        -- Legacy pages retain the first-page deadline. The server renews a wide read's lease on each
        -- page it answers, so its age counts from the last page: the first page's reply, or the
        -- sending of a later page, which the server answered no earlier than that.
        local context,started=self.context,self.options.now()
        local latest
        local busy={}
        -- Records by position, how many are held, and the first position not held yet.
        local slots,filled,contiguous={},0,0
        -- Pages still to ask for and pages asked for that have not answered.
        local plan,inFlight,waiting={},0,false
        local parallel=options.wide and permit~=IdentityRead
        local sequential,finished=false,false
        local book,held,readStarted -- The operation log's record of a read of several pages.
        local function finish(value,status,why,final)
            if finished then return end
            finished=true
            if book then endPagedRead(self,book,filled,status,why) end
            callback(value,status,why,final)
        end
        local function stopped() return query.cancelled or (wanted and not wanted()) end
        -- The rest is asked for one page at a time, from the first record still missing.
        local function fallback(why)
            if sequential then return end
            sequential,plan=true,{}
            if book then book.fallback=why end
        end
        -- A read of one page logs its request and reply as any request does. A read of several logs
        -- one line when it ends (OperationLog.PagedRead), and its pages only when one fails.
        local function note(info)
            return function(verb,id,status,detail,why,reply)
                if info.first and not book then
                    if status=="sending" then held={verb,id,detail,logStamp()};return end
                    if status=="confirmed" and reply and reply.offset==0 and type(reply.records)=="table" and
                        type(reply.total)=="number" and #reply.records<reply.total then
                        held=nil
                        book=beginPagedRead(self,describe(options),readStarted)
                        trackPage(self,book,id)
                        return
                    end
                    if held then trace(held[1],held[2],"sending",held[3],nil,nil,held[4]);held=nil end
                elseif status=="sending" or status=="confirmed" then return end
                trace(verb,id,status,detail,why,reply)
            end
        end
        local advance,receive
        -- info.first: the read's first request, which names what is read. Any other asks for the
        -- page at info.offset of the server's snapshot; info.stop, for a page asked alongside
        -- others, is where the next one began.
        local function request(info)
            if self.context~=context then finish(nil,"cancelled","context-changed",true);return false end
            local body=info.first and options or
                {snapshot=query.snapshot,offset=info.offset,sections=options.sections,wide=options.wide}
            readStarted=readStarted or requestTime(self)
            info.sentAt=self.options.now()
            inFlight=inFlight+1
            local sent,why=self:Send(2,"Query",context,body,function(reply,status,error,final)
                inFlight=inFlight-1
                receive(info,reply,status,error,final)
            end,describe(body),permit,note(info))
            if not sent then
                inFlight=inFlight-1
                -- Other reads hold the request slots for now: wait for this read's own pages.
                if why=="queue-full" and info.stop and not sequential then fallback("queue-full");advance();return false end
                finish(nil,"rejected",why)
                return false
            end
            if book then trackPage(self,book,sent.id) end
            return true
        end
        local function complete(final)
            for i=1,query.total do query.records[i]=slots[i] end
            query.context,query.created,query.group=context,options.wide and latest or started,options.group
            finish(query,"confirmed",nil,final)
        end
        receive=function(info,reply,status,error,final)
            if finished then return end
            if stopped() then finish(nil,"cancelled","cancelled");return end
            if status~="confirmed" then
                -- Busy pages of a read already waiting to ask again are asked again with it.
                if error=="Busy" and waiting then return end
                local delay=error=="Busy" and permit~=IdentityRead and C_Timer and C_Timer.After and
                    self.context==context and busyDelay(self,busy)
                if delay then
                    fallback("Busy")
                    waiting=true
                    C_Timer.After(delay,function()
                        waiting=false
                        if finished then return end
                        if stopped() or self.context~=context then finish(nil,"cancelled","context-changed",true)
                        else advance() end
                    end)
                else finish(nil,status,error,final) end
                return
            end
            busy.busySince,busy.busyDelay=nil,nil
            if permit==IdentityRead then
                if reply.total~=#options.targets then finish(nil,"rejected","identity-mismatch");return end
                for i,record in ipairs(reply.records) do
                    local expected=options.targets[reply.offset+i]
                    if not expected or record.spawn=="0" or not sameGuid(record.guid,expected.guid) then
                        finish(nil,"rejected","identity-mismatch");return
                    end
                end
            end
            if query.snapshot and (query.snapshot~=reply.snapshot or query.total~=reply.total) then
                finish(nil,"rejected","invalid-page");return
            end
            local offset=info.first and 0 or info.offset
            if reply.offset~=offset then
                -- A page asked alongside others that answers another offset is set aside.
                if info.stop then fallback("a misplaced page");advance();return end
                finish(nil,"rejected","invalid-page");return
            end
            local count=#reply.records
            if (count==0 and reply.total>0) or offset+count>reply.total then finish(nil,"rejected","invalid-page");return end
            for _,record in ipairs(reply.records) do
                if permit==IdentityRead then
                    for _,section in ipairs({1,2,4,8,16,32,64,128,256}) do
                        if W.Has(record.sections,section) and not W.Has(options.sections,section) then
                            finish(nil,"rejected","identity-projection");return
                        end
                    end
                end
                if W.Has(record.sections,256) and not W.Has(options.sections,256) then
                    finish(nil,"rejected","unexpected-group-summary");return
                end
            end
            -- Two pages that share records must agree on them; each is kept once.
            for i,record in ipairs(reply.records) do
                local at=offset+i
                local kept=slots[at]
                if not kept then slots[at]=record;filled=filled+1
                elseif kept.spawn~=record.spawn then finish(nil,"rejected","invalid-page");return end
            end
            query.snapshot,query.total=reply.snapshot,reply.total
            if options.wide then latest=math.max(latest or 0,info.first and self.options.now() or info.sentAt) end
            if book then book.pages,book.total=book.pages+1,query.total end
            if filled>=query.total then complete(final);return end
            if info.first and parallel then
                -- Each page asked alongside others is answerable for the records up to where the
                -- next begins, a little less than a full page apart.
                local stride=math.max(1,math.floor(Service.ParallelStride*count))
                local at=count
                while at<query.total do
                    local stop=math.min(query.total,at+stride)
                    plan[#plan+1]={offset=at,stop=stop}
                    at=stop
                end
            elseif info.stop and not sequential and offset+count<info.stop then
                -- This page held fewer records than that: ask for the rest of its share next.
                table.insert(plan,1,{offset=offset+count,stop=info.stop})
            end
            advance()
        end
        advance=function()
            if finished or waiting then return end
            if not query.snapshot then
                -- The first page again, after Busy.
                if inFlight==0 then request({first=true}) end
                return
            end
            if filled>=query.total then complete(true);return end
            if not parallel or sequential then
                if inFlight>0 then return end
                while slots[contiguous+1] do contiguous=contiguous+1 end
                request({offset=contiguous})
                return
            end
            while not finished and not sequential and inFlight<Service.ParallelPages and plan[1] do
                if not request(table.remove(plan,1)) then return end
            end
            -- Every page asked for has answered and records are still missing.
            if not finished and not sequential and inFlight==0 and not plan[1] then fallback("a gap");advance() end
        end
        request({first=true})
    end,permit)
    return query
end
-- Mutations waiting for the one in flight (see MutationInFlight). More are refused as queue-full.
Service.MaxHeldMutations=64
-- Edits above this many objects that create or recreate them go to the server as paged jobs.
-- A restore batch of exactly this many values stays one request.
Service.PagedMinimum=32
-- Creating, copying and deleting objects, and patches of a field that recreates each member:
-- position, rotation, scale, entry, visibility or collision. Appearance-only patches, activation
-- and state keep their single request.
local RecreatingFields={1,2,4,8,256,512}
-- Reasons a paged job's result read went unanswered that say nothing about the result itself.
local RetryResult={["queue-full"]=true,timeout=true,["transport-unavailable"]=true}
local function recreates(options)
    local action=options.action
    if action=="Create" or action=="Copy" or action=="Delete" then return true end
    if action~="Patch" then return false end
    for _,field in ipairs(RecreatingFields) do
        if W.Has(options.fields or 0,field) then return true end
    end
    return false
end
function Service:Modify(snapshot,options,callback)
    local detail=describe(options,snapshot)
    local function reject(reason)
        trace(3,nil,"rejected",detail,reason)
        return nil,reason
    end
    if not self.ready then return reject("unsupported") end
    if options.action~="Create" and (not snapshot or snapshot.context~=self.context or
        self.options.now()-snapshot.created>=self.capabilities.snapshotSeconds) then return reject("stale") end
    if options.displayId then
        local supported,why=self:Feature(2)
        if not supported then return reject(why) end
    end
    if options.restore then
        local supported,why=self:Feature(W.Feature.DeleteRestore)
        if not supported then return reject(why) end
    end
    if options.setTarget then
        local transform=options.action=="Patch" and (options.fields or 0)%8~=0
        local supported,why=self:Feature(transform and W.Feature.Sets or W.Feature.SetActions)
        if not supported then return reject(why) end
        -- SetGroupAdd: every member of the set joins the group options.leader (a spawn) leads or
        -- will lead. Only a runtime that can encode the request and a server that reads it.
        if options.action=="GroupAdd" then
            supported,why=self:Feature(W.Feature.SetGroupAdd)
            if not supported then return reject(why) end
            if options.leader==nil then return reject("invalid-request") end
        end
    end
    local body={}
    for k,v in pairs(options) do body[k]=v end
    body.snapshot=snapshot and snapshot.snapshot
    -- A set GroupAdd names its leader as spawns are named everywhere else: decimal text.
    if options.setTarget and options.action=="GroupAdd" then body.leader=tostring(options.leader) end
    -- SelectCreate is a request, not a requirement: without both ends the object is created as before.
    body.select=options.select and self:Feature(W.Feature.SelectCreate) and true or nil
    -- A snapshot too large for one reply becomes a paged job, and so does every edit that creates
    -- or recreates more than PagedMinimum objects, so the server applies it in bounded slices
    -- instead of in one call. A paged result names a snapshot only when it created or patched
    -- objects; other outcomes follow from the request.
    local count=options.action=="Create" and options.values and #options.values or
        snapshot and snapshot.records and #snapshot.records or 0
    body.paged=not options.setTarget and (count>W.MaxTargets or (count>Service.PagedMinimum and recreates(options))) and
        self:Feature(W.Feature.PagedJobs) and true or false
    local deliver=callback
    if body.paged then
        callback=function(reply,status,reason,final)
            -- A job is queued before its members are checked: its applied reply is provisional,
            -- and its final status can still refuse the whole edit.
            if reply and status=="applied" then reply.provisional=true end
            if reply and final and reply.resultSnapshot and reply.resultSnapshot~=W.Zero then
                -- The result read changes nothing. One the client could not send, or that went
                -- unanswered, is sent again for as long as a Busy read would be, so a finished job
                -- is not reported as unconfirmed for a full request queue.
                local context,wait=self.context,{}
                local function readResult()
                    self:Read({snapshot=reply.resultSnapshot,sections=options.sections or 191},function(result,readStatus,why)
                        if result then reply.records=result.records;deliver(reply,status,reason,true);return end
                        local delay=RetryResult[why] and self.context==context and C_Timer and C_Timer.After and busyDelay(self,wait)
                        if not delay then deliver(reply,"unknown",why,true);return end
                        C_Timer.After(delay,function()
                            if self.context~=context then deliver(reply,"unknown","context-changed",true) else readResult() end
                        end)
                    end)
                end
                readResult()
            else deliver(reply,status,reason,final) end
        end
    end
    -- The snapshot may age while the request waits, held here or answered Busy.
    local function current()
        return options.action=="Create" or self.options.now()-snapshot.created<self.capabilities.snapshotSeconds
    end
    local function send()
        local request,why=self:Send(3,"Modify",self.context,body,callback,detail)
        if request and (options.setTarget or body.paged) then
            request.setJob=true
            -- A large deletion runs on after its applied reply; changes made meanwhile wait for it.
            if options.action=="Delete" then request.deleting=true end
        end
        if request then request.fresh,request.setTarget=current,options.setTarget and true or nil end
        return request,why
    end
    return self:Lane(3,send,callback,detail,current)
end
-- Sends a mutation now, or holds it until the mutation in flight has its final reply (see
-- MutationInFlight). The caller gets a handle at once; the real request joins it when it is sent.
-- current, when given, says whether a held mutation is still valid to send.
function Service:Lane(verb,send,callback,detail,current)
    self.mutations=self.mutations or {}
    if not self:MutationInFlight() and #self.mutations==0 then return send() end
    if #self.mutations>=Service.MaxHeldMutations then
        trace(verb,nil,"rejected",detail,"queue-full")
        return nil,"queue-full"
    end
    -- A change held behind a deletion the server is still working through says once why it waits.
    for _,request in pairs(self.pending) do
        if request.deleting and request.applied and not request.heldNotice then
            request.heldNotice=true
            if EditMode.Feedback and EditMode.Feedback.Info then
                pcall(EditMode.Feedback.Info,"This change is sent when the server finishes the deletion it is working on.")
            end
            break
        end
    end
    local held,context={queued=true,verb=verb},self.context
    local queuedAt=requestTime(self)
    self.mutations[#self.mutations+1]={callback=callback,queuedAt=queuedAt,send=function()
        if self.context~=context then callback(nil,"cancelled","context-changed",true);return end
        if current and not current() then
            trace(verb,nil,"rejected",detail,"stale");callback(nil,"rejected","stale",true);return
        end
        local request,why=send()
        -- Read requests can fill the local queue for a moment; the mutation keeps its place.
        if not request and why=="queue-full" then return "retry" end
        -- The change has waited since it was made, not since it could be sent (WaitingSince).
        if request then held.request,held.sentAt,request.queuedAt=request,self.options.now(),queuedAt
        else callback(nil,"rejected",why,true) end
    end}
    trace(verb,nil,"held",detail)
    return held
end
-- DirectEdits: moves, turns or scales the snapshot's objects by spawn with one EDIT. The snapshot
-- is the editor's own record of them (snapshot.direct), not a server token: the server freezes
-- each object when the edit arrives, so nothing it holds can make the edit stale. An object the
-- server could not edit while it edited others leaves the outcome unconfirmed.
function Service:Edit(snapshot,options,callback)
    local detail=describe(options,snapshot)
    local function reject(reason)
        trace(6,nil,"rejected",detail,reason)
        return nil,reason
    end
    if not self.ready then return reject("unsupported") end
    -- EDIT carries no action: whatever it is asked, it moves, turns or scales the named objects.
    if options.action~=nil and options.action~="Patch" then return reject("unsupported") end
    if not snapshot or not snapshot.records or snapshot.context~=self.context then return reject("stale") end
    local supported,why=self:Feature(W.Feature.DirectEdits)
    if not supported then return reject(why) end
    local body={sections=options.sections,fields=options.fields,values=options.values,targets={}}
    for i,record in ipairs(snapshot.records) do body.targets[i]={spawn=record.spawn} end
    local deliver=callback
    callback=function(reply,status,reason,final)
        local left=reply and reply.unedited and reply.unedited[1]
        if left and (status=="confirmed" or status=="unknown") then
            reply.uneditedReason=statusName(left.status)
            status,reason,final="unknown",reply.uneditedReason,true
        end
        deliver(reply,status,reason,final)
    end
    local function send() return self:Send(6,"Edit",self.context,body,callback,detail) end
    return self:Lane(6,send,callback,detail)
end
-- Doodads: deletes, imports or restores map doodads of the phase by unique ID (op Delete, Import or
-- Restore). The server looks them up before it changes them, so the first reply is applied and the final
-- one lists each doodad in reply.doodads: its unique ID, status and, for an import, the new object's spawn.
function Service:Doodad(op,uids,callback)
    local detail="doodad "..tostring(op).." "..table.concat(type(uids)=="table" and uids or {},",")
    local function reject(reason)
        trace(8,nil,"rejected",detail,reason)
        return nil,reason
    end
    if not self.ready then return reject("unsupported") end
    if not self:Runtime(W.Feature.Doodads) then return reject("runtime-too-old") end
    if not self:ServerFeature(W.Feature.Doodads) then return reject("server-too-old") end
    if op~="Delete" and op~="Import" and op~="Restore" then return reject("invalid-request") end
    if type(uids)~="table" or #uids==0 or #uids>W.MaxDoodadTargets then return reject("invalid-request") end
    local body={op=op,uids=uids}
    local function send() return self:Send(8,"Doodad",self.context,body,callback,detail) end
    return self:Lane(8,send,callback,detail)
end
-- Set requests that change membership or its recorded baselines; reads are never held.
local membershipOps={Add=true,AddGroup=true,Remove=true,Close=true,Refresh=true}
-- Selection-set membership and pages. The set token is opaque, like a snapshot token.
-- A Busy request was not applied. Once the caller's handle is cancelled it is not sent again,
-- so it cannot change the set after the caller has moved on.
function Service:Set(options,callback,handle)
    self:Ensure(function(ready,reason)
        if not ready then callback(nil,"rejected",reason);return end
        local supported,why=self:Feature(W.Feature.Sets)
        if not supported then callback(nil,"rejected",why);return end
        if options.op=="Identities" then
            local supported,missing=self:Feature(W.Feature.SetIdentities)
            if not supported then callback(nil,"rejected",missing);return end
        end
        local context=self.context
        local busy={}
        local send
        send=function(fromLane)
            if self.context~=context then callback(nil,"cancelled","context-changed",true);return end
            if handle and handle.cancelled then callback(nil,"cancelled","cancelled",true);return end
            -- A membership change waits behind held and in-flight mutations, in order, so a set action
            -- already requested acts on the members it was prepared with (see MutationInFlight).
            local held=self.mutations or {}
            if not fromLane and membershipOps[options.op] and (self:MutationInFlight() or #held>0) then
                if #held>=Service.MaxHeldMutations then callback(nil,"rejected","queue-full",true);return end
                self.mutations=held
                held[#held+1]={callback=callback,queuedAt=requestTime(self),send=function() send(true) end}
                return
            end
            local sent,failure=self:Send(5,"Set",context,options,function(reply,status,error,final)
                local delay=error=="Busy" and not (handle and handle.cancelled) and C_Timer and C_Timer.After and busyDelay(self,busy)
                if delay then C_Timer.After(delay,send);return end
                if status=="confirmed" and reply.op~=W.SetOp[options.op] then callback(nil,"rejected","invalid-set-reply",true);return end
                callback(reply,status,error,final)
            end,"set "..tostring(options.op))
            if not sent then callback(nil,"rejected",failure) end
        end
        send()
    end)
end
local function native(operation,...)
    local bridge=EpsilonEditMode_ObjectService
    if type(bridge)~="function" then return end
    -- The bridge revision is asked without a world, so that a world that is not ready yet is
    -- not taken for a missing runtime.
    if operation==15 then return bridge(15) end
    local world=tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0
    if world>0 then return bridge(operation,world,...) end
end
EditMode.ObjectService=Service.New({
    now=function() return GetTime() end,
    requestNow=function()
        if type(GetTimePreciseSec)=="function" then return GetTimePreciseSec() end
        return GetTime()
    end,
    context=function() return EditMode.GetOperationContext and EditMode.GetOperationContext() end,
    features=function() return native(6) end,
    nextId=function() return native(2) end,
    request=function(kind,id,context,body) return W.Request(native,kind,id,context,body) end,
    poll=function() return W.Poll(native) end,
})
if CreateFrame then
    local frame=(EditMode.DriverFrame or CreateFrame)("Frame"); local elapsed=0
    frame:SetScript("OnUpdate",function(_,dt)
        elapsed=elapsed+dt
        local service=EditMode.ObjectService
        if elapsed>=.05 then elapsed=0; service:Tick()
        elseif next(service.pending) then service:Drain() end
    end)
end
