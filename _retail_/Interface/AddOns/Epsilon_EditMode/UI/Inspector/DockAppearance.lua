local _, E = ...
local A={}
E.DockAppearance=A
-- A code in plain words (E.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if E.ReasonText then return E.ReasonText(reason, context, rest) end
    return reason
end
local R=E.ObjectRecords
local function number(value,low,high)
    value=tonumber(value)
    return value and value==value and value>=low and value<=high and value or nil
end
function A.SpellID(text,allowZero)
    local value=number(text,allowZero and 0 or 1,2147483647)
    return value and value==math.floor(value) and value or nil
end
function A.Read(record)
    local raw=record and record.raw
    if not raw then return end
    local mode=tonumber(raw[12])
    if mode==0 then
        local spell=A.SpellID(raw[17] or 0,true)
        return spell and {mode=0,spell=spell} or nil
    end
    if mode~=1 and mode~=2 then return end
    local color={}
    for i,index in ipairs({13,14,15,21,16}) do
        color[i]=number(raw[index],0,100)
        if not color[i] then return end
    end
    return {mode=mode,color=color,spell=0}
end
function A.Same(a,b)
    if not a or not b or a.mode~=b.mode then return false end
    if a.mode==0 then return a.spell==b.spell end
    for i=1,5 do if math.abs(a.color[i]-b.color[i])>.001 then return false end end
    return true
end
-- What a selection's members share, field by field: mode, spell, rgb (the colour's three
-- channels together), s (saturation) and t (transparency). A field the members disagree on is listed in mixed; a member
-- without a tint or overlay has no colour, so it mixes the colour fields of those that do.
-- A counter holds each member's part (Set) and how many members have each value of each
-- field, so a selection whose records change a few at a time recounts only those members.
local SHARED={"mode","spell","rgb","s","t"}
local function part(record)
    local a=A.Read(record)
    if not a then return false end
    local p={mode=a.mode,spell=a.spell,painted=a.mode~=0 or a.spell>0}
    if a.mode~=0 then p.rgb,p.s,p.t=a.color[1]..":"..a.color[2]..":"..a.color[3],a.color[4],a.color[5] end
    return p
end
local Counter={}
Counter.__index=Counter
function A.SummaryCounter()
    local values,distinct={},{}
    for _,key in ipairs(SHARED) do values[key],distinct[key]={},0 end
    return setmetatable({parts={},count=0,unreadable=0,painted=0,colored=0,values=values,distinct=distinct},Counter)
end
function Counter:Count(p,step)
    if p==nil then return end
    self.count=self.count+step
    if not p then self.unreadable=self.unreadable+step;return end
    if p.painted then self.painted=self.painted+step end
    if p.rgb then self.colored=self.colored+step end
    for _,key in ipairs(SHARED) do
        local value=p[key]
        if value~=nil then
            local seen=self.values[key];local n=(seen[value] or 0)+step
            if n==0 then n=nil;self.distinct[key]=self.distinct[key]-1 elseif n==step and step>0 then self.distinct[key]=self.distinct[key]+1 end
            seen[value]=n
        end
    end
end
-- The member at index has this record now (nil for a member still being read).
function Counter:Set(index,record)
    self:Count(self.parts[index],-1)
    local p=part(record);self.parts[index]=p
    self:Count(p,1)
end
function Counter:Summary()
    local s={count=self.count,painted=self.painted,colored=self.colored,mixed={},color={}}
    if self.unreadable>0 then
        s.unreadable=true;for _,key in ipairs(SHARED) do s.mixed[key]=true end
    else
        for _,key in ipairs(SHARED) do
            local n=self.distinct[key]
            if n>1 then s.mixed[key]=true elseif n==1 then s[key]=next(self.values[key]) end
        end
    end
    if s.colored>0 and s.colored<s.count then s.mixed.rgb,s.mixed.s,s.mixed.t=true,true,true;s.rgb,s.s,s.t=nil,nil,nil end
    if s.rgb then
        local r,g,b=s.rgb:match("^([^:]+):([^:]+):([^:]+)$")
        s.color[1],s.color[2],s.color[3]=tonumber(r),tonumber(g),tonumber(b)
    end
    s.color[4],s.color[5]=s.s,s.t
    s.any=next(s.mixed)~=nil
    return s
end
function A.Summary(records)
    local counter=A.SummaryCounter()
    -- records.n counts members whose record is still missing (a gap in the list).
    for i=1,records.n or #records do counter:Set(i,records[i]) end
    return counter:Summary()
end
-- A short description of a summary for the Inspector's appearance line.
function A.SummaryText(s)
    if not s or s.count==0 then return "" end
    if s.mixed.mode then return ("Mixed: %d of %d painted"):format(s.painted,s.count) end
    if s.mode==0 then
        if s.mixed.spell then return "Mixed spells" end
        return s.spell and s.spell>0 and ("Spell "..s.spell) or "No tint or spell"
    end
    local label=s.mode==2 and "Overlay" or "Tint"
    return (s.mixed.rgb or s.mixed.s or s.mixed.t) and (label.." · mixed values") or label
end
-- A whole-selection edit changes only the fields the user set (fields: mode, rgb, s for
-- saturation, t for transparency); each member keeps its own value of the others. A
-- spell or a removal replaces the whole appearance, and a member without a tint or overlay
-- takes the edited appearance whole.
function A.Merge(own,desired,fields)
    if not fields or not desired or desired.mode==0 or not own or own.mode==0 then return desired end
    local color={}
    for i=1,5 do
        local key=i<=3 and "rgb" or i==4 and "s" or "t"
        color[i]=fields[key] and desired.color[i] or own.color[i]
    end
    return A.Normalize({mode=fields.mode and desired.mode or own.mode,color=color}) or desired
end
-- The server stores RGB in steps of 5, saturation/transparency in steps of 20.
-- Canonicalize before dispatch so both transports and history agree on the result.
function A.Normalize(desired)
    if type(desired)~="table" then return end
    if desired.mode==0 then
        local id=A.SpellID(desired.spell,true)
        return id and {mode=0,spell=id} or nil
    end
    if desired.mode~=1 and desired.mode~=2 then return end
    local color={}
    for i=1,5 do
        local value=desired.color and number(desired.color[i],0,100)
        if not value or value~=math.floor(value) then return end
        color[i]=value
    end
    if color[4]<=10 then
        if desired.mode==2 then return {mode=0,spell=0} end
        return nil,"Tint saturation must be at least 20%."
    end
    if color[5]>=90 then return {mode=1,color={100,100,100,100,100},spell=0} end
    for i=1,3 do color[i]=math.floor(color[i]/5+.5)*5 end
    color[4]=100-math.floor(5-color[4]/20+.5)*20
    color[5]=math.floor(color[5]/20+.5)*20
    if desired.mode==1 and color[1]==100 and color[2]==100 and color[3]==100
        and color[4]==100 and color[5]==0 then return {mode=0,spell=0} end
    return {mode=desired.mode,color=color,spell=0}
end
local function current(owner)
    return E.ContextMatches(owner.context) and E.Session.world==owner.world
end
-- A history replay (bySpawn) accepts whatever incarnation the spawn has now: a move recreates
-- the object. Its appearance must still be the one the replay expects.
local function exact(owner,record,expected,bySpawn)
    return current(owner) and record and record.spawn==owner.spawn and record.context==owner.context
        and (bySpawn or R.SameGuid(owner.guid,record.guid)) and A.Same(A.Read(record),expected)
end
local function wireColor(desired)
    local color=desired.color and {unpack(desired.color)}
    -- A stored white tint is distinct from no tint. 99 rounds to 100 without
    -- triggering the command/service neutral-color removal shortcut.
    if color and desired.mode==1 and color[1]==100 and color[2]==100 and color[3]==100
        and color[4]==100 and color[5]==0 then color[1]=99 end
    return color
end
-- A final "unknown" (the request was retired unanswered) ends the edit as a failure
-- whose outcome is unconfirmed; it is reported once and never retried.
local unconfirmed="The server did not confirm the appearance change. Check the object in the world."
-- The edit validates a fresh observation before mutation. An uncertain result stays attached
-- to its original request and is never automatically retried.
function A.Apply(owner,desired,expected,done,bySpawn)
    if A.pending or not current(owner) or InCombatLockdown() then return false,"Appearance can't be changed right now." end
    local marker={owner=owner};A.pending=marker;A.status="Waiting for the server..."
    local ended=false
    local function finish(success,reason,uncertain,record,unknown)
        if ended or A.pending~=marker then return end
        if not current(owner) then success=false;uncertain=false;reason="Editing context changed." end
        if success and (not record or record.spawn~=owner.spawn or record.context~=owner.context
            or not record.guid or not A.Same(A.Read(record),desired)) then
            success=false;uncertain=false;reason="The server returned a different appearance; refresh the selection before editing again."
            if E.History then E.History:Invalidate(reason) end
        end
        if not uncertain then ended=true;if A.pending==marker then A.pending=nil end end
        A.status=not success and (plainReason(reason) or "The appearance change didn't go through.") or nil
        done(success,A.status,uncertain,record,unknown)
    end
    local fields=desired.mode==0 and 64 or desired.mode==2 and 32 or 16
    local operation,reason=E.ObjectEditing.Edit({targets={{spawn=owner.spawn}}},
        {action="Patch",fields=fields,values={{spell=desired.spell,color=wireColor(desired)}},
         validate=function(snapshot) return #snapshot.records==1 and exact(owner,snapshot.records[1],expected,bySpawn) end},
        function(tx,status)
            if status=="confirmed" then finish(true,nil,false,tx.records and tx.records[1])
            elseif status=="unknown" and tx.finished then finish(false,unconfirmed,false,nil,true)
            elseif status=="unknown" then finish(false,"Still waiting for the server.",true)
            elseif status=="rejected" or status=="cancelled" then finish(false,tx.reason,false) end
        end)
    marker.operation=operation
    if not operation and not ended then finish(false,reason,false) end
    return operation~=nil,reason
end
local function history(owner,before,after,record)
    local action={context=owner.context,world=owner.world,spawn=owner.spawn,before=before,after=after,owner=owner,
        objects={{spawn=owner.spawn,name=R.Name(record)}},label="Change appearance"}
    owner.guid={unpack(record.guid)}
    local function replay(desired,expected,done)
        if E.CustomizeController then E.CustomizeController.CancelPendingApply() end
        return A.Apply(owner,desired,expected,function(ok,reason,uncertain,observed,unknown)
            if ok then owner.guid={unpack(observed.guid)} end
            -- An unconfirmed replay leaves history unverifiable: History clears it.
            done(ok,reason,uncertain,unknown)
        end,true)
    end
    action.undo=function(done) return replay(before,after,done) end
    action.redo=function(done) return replay(after,before,done) end
    E.History:Record(action)
end
-- A picked object is queried by exact GUID before reaching this entry point.
-- Do not transfer its identity to whatever happens to be selected later.
function A.SubmitExact(record,desired,callback)
    local reason
    desired,reason=A.Normalize(desired)
    if not desired then A.status=reason or "Enter a valid appearance value.";return false end
    local before=A.Read(record)
    if A.pending or A.batch or not before or not record.guid or not record.spawn or not E.Session
        or not E.ContextMatches(record.context) or InCombatLockdown() then return false end
    local owner={spawn=record.spawn,context=record.context,world=record.world or E.Session.world,
        guid={unpack(record.guid)}}
    if not current(owner) then return false end
    if A.Same(before,desired) then if callback then callback(true,record,owner) end;return true end
    return A.Apply(owner,desired,before,function(ok,reason,uncertain,observed,unknown)
        if ok then history(owner,before,desired,observed)
        elseif unknown and E.History then E.History:Invalidate("History cleared because an appearance change could not be confirmed.") end
        if callback then callback(ok,observed,owner,uncertain) end
        if not ok and not uncertain and E.Feedback then E.Feedback.Warning(plainReason(reason)) end
    end)
end
function A.Submit(desired,callback)
    local state=E.DockState.Snapshot()
    local target,record=state.target,state.record
    if target and target.isGroup then
        local capture=A.CaptureSelection()
        return capture and A.SubmitSelection(capture,desired,callback) or false
    end
    if not target or target.isGroup or state.multiCount>1 or state.busy or state.placing or state.carrying
        or InCombatLockdown() or not target.guid or not record
        or record.spawn~=target.spawn or record.context~=target.context
        or not R.SameGuid(record.guid,target.guid) or target.world~=E.Session.world then return false end
    return A.SubmitExact(record,desired,callback)
end
-- Session:HasPending for every member at once (EditSession.PendingCheck); nil when none is live.
local function pendingCheck(session)
    local class=E.EditSession
    if class and class.PendingCheck then return class.PendingCheck(session) end
    return function(spawn) return session:HasPending(spawn) end
end
-- A batch keeps its original ordered roster even when service readbacks advance
-- the visible selection. No delayed callback adopts a newly selected object.
function A.CaptureSelection()
    local state=E.DockState.Snapshot();local session=E.Session
    if state.target and state.target.isGroup then
        local inspector=E.InspectorActions and E.InspectorActions.Capture(state)
        if not inspector or not E.InspectorActions.Ready(inspector) then return end
        local snapshot=E.InspectorActions.KnownGroup(inspector.leader,inspector)
        if not snapshot or #snapshot.records==0 then return end
        local capture={world=session.world,context=inspector.context,group=inspector,members={}}
        local pending=pendingCheck(session)
        for i,r in ipairs(snapshot.records) do
            if not r.guid or not A.Read(r) or r.context~=inspector.context or (r.groupLeader and r.groupLeader~=inspector.leader)
                or (pending and pending(r.spawn)) then return end
            capture.members[i]={spawn=r.spawn,guid={unpack(r.guid)},context=r.context,world=session.world,record=r,
                readAt=snapshot.created}
        end
        return capture
    end
    if not session or state.multiCount<2 or state.busy or state.placing or state.carrying or InCombatLockdown()
        or tonumber(EPSILON_EDIT_MODE_MULTIWORLD)~=session.world then return end
    local context=E.GetOperationContext();local capture={world=session.world,context=context,
        revision=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0,members={}}
    local seen={}
    local pending=session.HasPending and pendingCheck(session)
    local key=E.DockInspector and E.DockInspector.GenerationKey
    for i=1,state.multiCount do
        local generation=tonumber(_G[key and key(i) or "EPSILON_EDIT_MODE_MULTI"..i.."_GEN"])
        local target=generation and session.targets[generation]
        local record=target and target.spawn and session.observations[target.spawn]
        if not target or target.isGroup or target.rejected or target.world~=capture.world or target.context~=context
            or not target.guid or not record or not A.Read(record) or record.context~=context or record.spawn~=target.spawn
            or not R.SameGuid(target.guid,record.guid) or seen[target.spawn]
            or (pending and pending(target.spawn)) then return end
        seen[target.spawn]=true
        capture.members[i]={spawn=target.spawn,context=context,world=capture.world,generation=generation,
            guid={unpack(target.guid)},record=record}
    end
    return capture
end
function A.SelectionCurrent(capture)
    if capture and capture.group then
        return current(capture) and E.InspectorActions.Current(capture.group)
    end
    if not capture or not current(capture) or tonumber(EPSILON_EDIT_MODE_MULTIWORLD)~=capture.world or capture.revision~=(tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0)
        or #capture.members~=(tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0) then return false end
    -- The open panel asks every frame. Rebinding, pruning or replacing a target changes the
    -- session's target version, so an unchanged one keeps a checked roster current.
    local session=E.Session;local version=session.targetsVersion
    if type(version)=="number" and capture.checkedVersion==version and capture.checkedTargets==session.targets then return true end
    local key=E.DockInspector and E.DockInspector.GenerationKey
    for i,member in ipairs(capture.members) do
        local generation=tonumber(_G[key and key(i) or "EPSILON_EDIT_MODE_MULTI"..i.."_GEN"])
        local target=generation and session.targets[generation]
        if not target or target.generation~=member.generation or target.spawn~=member.spawn or target.world~=member.world
            or target.context~=member.context or not R.SameGuid(target.guid,member.guid) then return false end
    end
    if type(version)=="number" then capture.checkedVersion,capture.checkedTargets=version,session.targets end
    return true
end
-- records is indexed like members; a batch that stopped partway leaves gaps for the members
-- it did not change, and only the changed ones join the Undo step.
local function batchHistory(members,before,after,records)
    local owners,old,new,objects={},{},{},{}
    for i=1,#members do
        local record=records[i]
        if record then
            local n=#owners+1
            owners[n]={spawn=members[i].spawn,context=members[i].context,world=members[i].world,guid={unpack(record.guid)}}
            old[n],new[n]=before[i],after[i];objects[n]={spawn=record.spawn,name=R.Name(record)}
        end
    end
    if #owners==0 then return end
    local action={context=owners[1].context,world=owners[1].world,label="Change appearance on "..#owners.." objects",objects=objects,owners=owners}
    -- A move recreates objects, so a replay follows each member by spawn: to the incarnation the
    -- session last observed, or, when the server knows none of those, to whatever each spawn is
    -- now (members without an incarnation are read by spawn).
    local function replay(desired,expected,done)
        if E.CustomizeController then E.CustomizeController.CancelPendingApply() end
        local settled
        local function attempt(bySpawn)
            local seen=not bySpawn and E.Session and E.Session.observations
            for _,owner in ipairs(owners) do
                local r=seen and seen[owner.spawn]
                owner.guid=r and r.spawn==owner.spawn and r.context==owner.context and not r.cached and r.guid and {unpack(r.guid)} or nil
            end
            return A.ApplyBatch(owners,desired,expected,function(ok,why,uncertain,observed,unknown)
                if settled then return end
                local changed=observed and next(observed)
                -- Nothing changed yet: try once more with every member read by spawn.
                if not ok and not bySpawn and not uncertain and not unknown and not changed and
                    (why=="Stale" or why=="stale" or why=="Missing") and (attempt(true) or settled) then return end
                if not uncertain then settled=true end
                if ok then for i,r in ipairs(observed) do owners[i].guid={unpack(r.guid)} end
                elseif not uncertain and not unknown and changed and E.History then
                    E.History:Invalidate("Undo history was cleared: only some objects changed appearance.")
                end
                done(ok,why,uncertain,unknown)
            end,true)
        end
        return attempt(false)
    end
    action.undo=function(done) return replay(old,new,done) end
    action.redo=function(done) return replay(new,old,done) end
    E.History:Record(action)
end
function A.Interrupt(reason)
    if A.batch then A.batch.interrupted=true end
    local marker=A.pending
    if marker and marker.operation and E.InteractionLifecycle then
        E.InteractionLifecycle.CancelOperation(marker.operation,reason)
    end
end
-- MULTIBUSY is shared with other owners. Keep it raised only while one of them still
-- holds it: restoring a saved value could leak it after that owner already finished.
local function releaseBusy()
    local inspector,multi=E.InspectorActions,E.MultiSelection
    local held=(inspector and inspector.busy) or (E.DockInspector and E.DockInspector.groupRequest) or (multi and multi.request)
    EPSILON_EDIT_MODE_MULTIBUSY=held and 1 or 0
end
-- Members that end with the same appearance share one whole-set request, where the server does
-- each member's work. Beyond PartitionLimit distinct values (an Undo that restores many
-- different colours) each kind of appearance is one request whose members carry their own
-- values. Parts keep the members' order of first appearance.
A.PartitionLimit=8
local function fieldsOf(value) return value.mode==0 and 64 or value.mode==2 and 32 or 16 end
local function partitions(desired)
    local parts={}
    for i=1,#desired do
        local part
        for _,p in ipairs(parts) do if A.Same(p.value,desired[i]) then part=p;break end end
        if not part then
            if #parts==A.PartitionLimit then parts=nil;break end
            part={value=desired[i],fields=fieldsOf(desired[i]),common=true,indices={}};parts[#parts+1]=part
        end
        part.indices[#part.indices+1]=i
    end
    if parts then return parts end
    parts={};local byFields={}
    for i=1,#desired do
        local fields=fieldsOf(desired[i]);local part=byFields[fields]
        if not part then part={fields=fields,common=false,indices={}};byFields[fields]=part;parts[#parts+1]=part end
        part.indices[#part.indices+1]=i
    end
    return parts
end
A.Partitions=partitions
function A.ApplyBatch(members,desired,expected,done,bySpawn)
    if A.pending or A.batch or #members<1 or InCombatLockdown() then return false end
    for i,owner in ipairs(members) do if not current(owner) or not desired[i] or not expected[i] then return false end end
    local marker={members=members,records={}};A.batch=marker
    EPSILON_EDIT_MODE_MULTIBUSY=1
    local ended=false
    local function finish(ok,why,uncertain,records,unknown)
        if ended or A.batch~=marker then return end
        if not current(members[1]) then ok=false;why="Editing context changed.";uncertain=false end
        if not uncertain then
            ended=true;if A.batch==marker then A.batch=nil end
            if A.pending==marker then A.pending=nil end
            releaseBusy()
        end
        A.status=not ok and (plainReason(why) or "The appearance change didn't go through.") or nil
        done(ok,A.status,uncertain,records or marker.records,unknown)
    end
    A.pending=marker;A.status="Waiting for the server..."
    -- Patch's field mask and a common value are shared by one request, so the members are
    -- sent in parts, one after another; the first rejected or unconfirmed part stops the rest.
    local parts=partitions(desired)
    local index,applied=0,0
    local function send()
        if marker.interrupted then finish(false,"Appearance editing cancelled.",false);return end
        index=index+1;local part=parts[index]
        if not part then finish(true,nil,false,marker.records);return end
        local targets,values,held,now={},{},{},nil
        for n,i in ipairs(part.indices) do
            local owner=members[i]
            targets[n]={spawn=owner.spawn,guid=owner.guid}
            values[n]={spell=desired[i].spell,color=wireColor(desired[i]),mode=desired[i].mode}
            -- A saved group's member the session holds no record of is checked against the
            -- group's own read, while that read is as recent as a known group (55 seconds).
            local record=owner.record
            local at=owner.readAt and record and math.min(owner.readAt,record.readAt or owner.readAt)
            if at then now=now or GetTime() end
            if at and now>=at and now-at<55 then held[n]=record end
        end
        local op,why=E.ObjectEditing.Edit({targets=targets,held=held},{action="Patch",fields=part.fields,
            values=part.common and {values[1]} or values,common=part.common,historyReplay=true,
            validate=function(snapshot)
                if not current(members[1]) or #snapshot.records~=#part.indices then return false end
                for n,record in ipairs(snapshot.records) do
                    local i=part.indices[n];if not exact(members[i],record,expected[i],bySpawn) then return false end
                end
                return true
            end},function(tx,status)
                if status=="unknown" and tx.finished then finish(false,unconfirmed,false,nil,true)
                elseif status=="unknown" then finish(false,"Still waiting for the server.",true)
                elseif status=="confirmed" then
                    local records=tx.records or {};local valid=#records==#part.indices
                    for n,record in ipairs(records) do
                        local i=part.indices[n];local owner=members[i]
                        if not owner or record.spawn~=owner.spawn or record.context~=owner.context or not record.guid
                            or not A.Same(A.Read(record),desired[i]) then valid=false;break end
                    end
                    if valid then
                        for n,record in ipairs(records) do marker.records[part.indices[n]]=record end
                        applied=applied+#records;send()
                    else if E.History then E.History:Invalidate("Undo history was cleared: the appearance change couldn't be checked.") end
                        finish(false,"The server returned a different appearance. Refresh before editing again.",false) end
                elseif status=="rejected" or status=="cancelled" then
                    finish(false,applied>0 and ("Applied to "..applied.." of "..#members.." objects. "..(tx.reason or "")) or tx.reason,false)
                end
            end)
        marker.operation=op;if not op then finish(false,why,false) end
        return op~=nil,why
    end
    return send()
end
-- fields, when given, names the fields the user set (see A.Merge); every other field keeps
-- each member's own value. Without it the whole desired appearance applies to every member.
-- A fieldwise edit normalizes each member's merged appearance, never the panel's whole value
-- first: a mixed colour shows the Paint colour, and white at full saturation alone is no tint.
function A.SubmitSelection(capture,desired,callback,onlyMode,fields)
    if not fields or type(desired)~="table" or desired.mode==0 then
        local reason;desired,reason=A.Normalize(desired);fields=nil
        if not desired then A.status=reason or "Enter a valid appearance value.";return false end
    end
    local state=E.DockState.Snapshot()
    if A.pending or A.batch or not A.SelectionCurrent(capture) or InCombatLockdown() or state.busy or state.placing or state.carrying then return false end
    local members,before,after={},{},{}
    for _,owner in ipairs(capture.members) do
        local record=E.Session.observations[owner.spawn] or capture.group and owner.record
        local appearance=A.Read(record)
        if not appearance or not exact(owner,record,appearance)
            or (E.Session.HasPending and E.Session:HasPending(owner.spawn)) then return false end
        local applies=not onlyMode or (onlyMode=="spell" and appearance.mode==0) or (onlyMode=="color" and appearance.mode~=0)
        local wanted,reason=desired,nil
        if fields then wanted,reason=A.Normalize(A.Merge(appearance,desired,fields)) end
        if not wanted then A.status=reason or "Enter a valid appearance value.";return false end
        if applies and (capture.group or not A.Same(appearance,wanted)) then
            members[#members+1]=owner;before[#before+1]=appearance;after[#after+1]=wanted
        end
    end
    if #members==0 then if callback then callback(true,{},capture,false) end;return true end
    return A.ApplyBatch(members,after,before,function(ok,why,uncertain,records,unknown)
        if unknown then
            if E.History then E.History:Invalidate("History cleared because an appearance change could not be confirmed.") end
        elseif not uncertain and records and next(records) then batchHistory(members,before,after,records) end
        if callback then callback(ok,records,capture,uncertain) end
        if not ok and not uncertain and E.Feedback then E.Feedback.Warning(plainReason(why)) end
    end)
end
function A.ClearSelection(capture,kind,callback)
    if kind~="spell" and kind~="color" then return false end
    return A.SubmitSelection(capture,{mode=0,spell=0},callback,kind)
end
function A.Favorites()
    local preferences=E.DockState.Preferences()
    if type(preferences.spellFavorites)~="table" then preferences.spellFavorites={} end
    return preferences.spellFavorites
end
function A.Favorite(id,name)
    id=A.SpellID(id)
    if not id then return false end
    local favorites=A.Favorites()
    local count=0;for _ in pairs(favorites) do count=count+1 end
    if not favorites[tostring(id)] and count>=64 then return false end
    name=tostring(name or ""):gsub("|",""):gsub("%c"," "):sub(1,60)
    favorites[tostring(id)]=name~="" and name or ("Spell "..id)
    return true
end
function A.RemoveFavorite(id)
    id=A.SpellID(id);if id then A.Favorites()[tostring(id)]=nil end
end
local lifecycle=CreateFrame("Frame")
local whenAwake = E.WhenAwake or function(fn) fn() end
whenAwake(function() lifecycle:RegisterEvent("PLAYER_LEAVING_WORLD") end)
lifecycle:SetScript("OnEvent",function()
    -- A dropped batch never reaches its own finish; release the busy flag it raised.
    local batch=A.batch
    A.pending=nil;A.batch=nil;A.status=nil
    if batch then releaseBusy() end
end)
