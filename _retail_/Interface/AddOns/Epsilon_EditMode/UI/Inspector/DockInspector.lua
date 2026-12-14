local _, EditMode = ...
local Inspector = {}
EditMode.DockInspector = Inspector
-- A code in plain words (EditMode.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if EditMode.ReasonText then return EditMode.ReasonText(reason, context, rest) end
    return reason
end
local Skin, State = EditMode.DockSkin, EditMode.DockState
local function clean(value)
    return tostring(value or ""):gsub("|", "||"):gsub("%c", " ")
end
local poseKeys={"x","y","z","rx","ry","rz","scale"}
-- Comparisons are false for NaN, so no separate test is needed.
local function finite(v) return type(v)=="number" and v>-1000000 and v<1000000 end
-- Display previews independently of the server observations used to authorize edits.
Inspector.PreviewColor={.55,.80,1}
-- finite for each key, written out: every member of a selection is copied at least once.
local function copyPose(source)
    if not source then return end
    local x,y,z,rx,ry,rz,scale=source.x,source.y,source.z,source.rx,source.ry,source.rz,source.scale
    if type(x)~="number" or type(y)~="number" or type(z)~="number" or type(rx)~="number" or type(ry)~="number"
        or type(rz)~="number" or type(scale)~="number" or not (x>-1000000 and x<1000000 and y>-1000000 and y<1000000
        and z>-1000000 and z<1000000 and rx>-1000000 and rx<1000000 and ry>-1000000 and ry<1000000
        and rz>-1000000 and rz<1000000 and scale>.0001 and scale<=50) then return end
    return {x=x,y=y,z=z,rx=rx,ry=ry,rz=rz,scale=scale}
end
-- context is the operation context when the caller already has it.
local function currentTarget(target,context)
    local session=EditMode.Session
    return target and session and session.targets[target.generation]==target and not target.interrupted
        and not target.rejected and target.world==session.world
        and target.world==tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD)
        and target.context==(context or EditMode.GetOperationContext())
end
local function ownedRecord(target,record)
    return record and record.spawn==target.spawn and record.context==target.context
        and EditMode.ObjectRecords.SameGuid(record.guid,target.guid) and record or nil
end
-- Roster global names for each member index, built once instead of on every refresh.
local memberPrefix=setmetatable({},{__index=function(names,index)
    local name="EPSILON_EDIT_MODE_MULTI"..index.."_";names[index]=name;return name end})
local memberGeneration=setmetatable({},{__index=function(names,index)
    local name=memberPrefix[index].."GEN";names[index]=name;return name end})
function Inspector.GenerationKey(index) return memberGeneration[index] end
local function nativePose(target,index)
    if not currentTarget(target) or tonumber(EPSILON_EDIT_MODE_MULTIWORLD)~=target.world
        or index>(tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0) then return end
    local prefix=memberPrefix[index]
    if tonumber(_G[prefix.."GEN"])~=target.generation or tonumber(_G[prefix.."WORLD"])~=target.world
        or tonumber(_G[prefix.."POSEVALID"])~=1 then return end
    for i,suffix in ipairs({"LOW_LO","LOW_HI","HIGH_LO","HIGH_HI"}) do
        if not target.guid or tonumber(_G[prefix.."GUID_"..suffix])~=target.guid[i] then return end
    end
    if target.spawn then
        local low,high=EditMode.ObjectRecords.Words(target.spawn)
        if not low or tonumber(_G[prefix.."SPAWN_LO"])~=low or tonumber(_G[prefix.."SPAWN_HI"])~=high then return end
    end
    local out={};for _,key in ipairs(poseKeys) do out[key]=tonumber(_G[prefix..key:upper()]) end
    return copyPose(out)
end
local function changed(key,a,b)
    if not finite(b) then return true end
    local difference=math.abs(a-b)
    if key:sub(1,1)=="r" then difference=math.abs((a-b+180)%360-180) end
    return difference>.00005
end
-- A native matrix can encode the same orientation with slightly different or
-- completely different Euler angles. Keep the current authoritative/draft
-- angles when the quaternion difference is only float conversion noise.
local function sameRotation(a,b)
    if not a or not b then return false end
    for _,key in ipairs({"rx","ry","rz"}) do if not finite(a[key]) or not finite(b[key]) then return false end end
    local function quaternion(p)
        local x,y,z=math.rad(p.rx)/2,math.rad(p.ry)/2,math.rad(p.rz)/2
        local sx,cx,sy,cy,sz,cz=math.sin(x),math.cos(x),math.sin(y),math.cos(y),math.sin(z),math.cos(z)
        return {sx*cy*cz-cx*sy*sz,cx*sy*cz+sx*cy*sz,cx*cy*sz-sx*sy*cz,cx*cy*cz+sx*sy*sz}
    end
    local qa,qb=quaternion(a),quaternion(b)
    local dot=0;for i=1,4 do dot=dot+qa[i]*qb[i] end
    local sign=dot<0 and -1 or 1
    local distance=0;for i=1,4 do distance=distance+(qa[i]-sign*qb[i])^2 end
    return distance<=(math.rad(.0002)/2)^2
end
local tools={ [1]={"x","y","z"},[2]={"rx","ry","rz"},[3]={"scale"},[4]=poseKeys,[5]={"x","y","z","rx","ry","rz"} }
local function matches(op,target)
    return op and op.kind==1 and op.generation==target.generation and op.world==target.world
        and op.context==target.context and (op.spawn or op.expectedSpawn)==target.spawn
end
-- Lays source's keys over out, which starts as a copy of base the first time anything is laid
-- over it (until then the pose is base itself). Returns out.
local function overlay(out,pending,base,source,keys,unconfirmed)
    local pose=copyPose(source);if not pose then return out end
    out=out or copyPose(base) or {}
    for _,key in ipairs(keys or poseKeys) do
        out[key]=pose[key];pending[key]=unconfirmed and changed(key,pose[key],base and base[key]) or nil
    end
    return out
end
-- context is the operation context when the caller already has it.
function Inspector.TransformPose(target,record,index,context)
    context=context or EditMode.GetOperationContext()
    if not currentTarget(target,context) then
        local session=EditMode.Session
        if target and session and target.world==session.world and target.context==context
            and not target.interrupted and not target.rejected then return copyPose(ownedRecord(target,record)),{} end
        return nil,{}
    end
    local session=EditMode.Session
    local base=copyPose(ownedRecord(target,record)) or copyPose(ownedRecord(target,target.proof))
    local latest
    -- The session indexes each target's newest transform; walk the operations only in the rare
    -- case that one does not match this target.
    local indexed=session.latestTransform and session.latestTransformOrder==session.order
    local newest=indexed and session.latestTransform[target.generation]
    if newest and session.operations[newest.id]==newest and matches(newest,target) then latest=newest
    elseif newest or not indexed then
        for i=#(session.order or {}),1,-1 do
            local op=session.operations[session.order[i]]
            if matches(op,target) then latest=op;break end
        end
    end
    if latest then
        local observed=ownedRecord(target,latest.observed)
        if observed and (not record or (observed.receivedAt or 0)>=(record.receivedAt or 0)) then base=copyPose(observed) or base end
        base=base or copyPose(latest.historyBefore) or copyPose(latest.baseline)
    end
    -- base is always a copy, so while nothing is laid over it, it is the pose itself.
    local out,pending=nil,{}
    local recovering=latest and (latest.failureStatus or latest.previewRestorePublished
        or latest.status=="recovering" or latest.status=="rejected" or latest.status=="cancelled" or latest.selectionDropped)
    if latest and not recovering then
        if not latest.terminal then out=overlay(out,pending,base,latest.pose,tools[latest.tool],true)
        elseif latest.status=="confirmed" and not latest.observed and
            (not record or (record.receivedAt or 0)<(latest.confirmedAt or math.huge)) then
            -- Command success can precede the replacement record. Keep the acknowledged
            -- changed values until that readback arrives, without changing the server cache.
            out=overlay(out,pending,base,latest.pose,tools[latest.tool],false)
            base=copyPose(out or base) or base
        end
    end
    local controls=EditMode.LiteControls
    local draft=controls and controls.TransformPreview and controls.TransformPreview(target)
    if draft then out=overlay(out,pending,base,draft,nil,true) end
    local nudge=EditMode.DockNudge and EditMode.DockNudge.active
    local owner=nudge and not nudge.multi and not nudge.placement and nudge.owner
    if owner and owner.generation==target.generation and owner.spawn==target.spawn and owner.world==target.world
        and owner.context==target.context and EditMode.ObjectRecords.SameGuid(owner.guid,target.guid) then
        out=overlay(out,pending,base,nudge.pose,nil,true)
    end
    local g=session.globals or _G
    local commit=tonumber(g.EPSILON_EDIT_MODE_COMMITOPID)
    if commit and not (session.operations or {})[commit] and g.EPSILON_EDIT_MODE_SEQ~=g.EPSILON_EDIT_MODE_COMMITACK
        and g.EPSILON_EDIT_MODE_COMMITKIND==1 and g.EPSILON_EDIT_MODE_COMMITWORLD==target.world
        and g.EPSILON_EDIT_MODE_COMMITTARGETGEN==target.generation then
        local exact=true
        for i,suffix in ipairs({"LOW_LO","LOW_HI","HIGH_LO","HIGH_HI"}) do
            if not target.guid or g["EPSILON_EDIT_MODE_COMMITGUID_"..suffix]~=target.guid[i] then exact=false end
        end
        if exact then
            local pose={};for _,key in ipairs(poseKeys) do pose[key]=g["EPSILON_EDIT_MODE_"..key:upper()] end
            out=overlay(out,pending,base,pose,tools[g.EPSILON_EDIT_MODE_TOOL],true)
        end
    end
    -- A mailbox can still contain the rejected pose until native consumes RESULT.
    -- Use native values only while a current gesture owns them, after rollback settles.
    local rollingBack=latest and recovering and (not latest.terminal or not latest.resultAcknowledged)
    if not rollingBack and (EPSILON_EDIT_MODE_DRAGGING==1 or EPSILON_EDIT_MODE_CARRYACTIVE==1) then
        local pose=nativePose(target,index or 1)
        local shown=out or base
        if sameRotation(pose,shown) then
            pose.rx,pose.ry,pose.rz=shown.rx,shown.ry,shown.rz
        end
        out=overlay(out,pending,base,pose,nil,true)
    end
    out=out or base
    return out and next(out) and out or nil,pending
end
function Inspector.Value(key,state,members)
    state=state or State.Snapshot()
    if state.multiCount>1 then return Inspector.Shared(key,members or Inspector.Members(state)) end
    local pose,pending=Inspector.TransformPose(state.target,state.record,1)
    return pose and pose[key],pending[key]==true
end
-- The members are rebuilt only when something they read changes, so an idle refresh (every
-- 0.1 s) reuses them. While a drag moves the native preview, a selection of more than 256
-- follows it at most twice a second. Callers treat the list as read-only.
local membersCache
-- Make a group's member-by-member answer (RefreshCanGroup).
local groupCheck
-- Counts Inspector.Refresh calls; refreshing is the one running now (see Members).
local refreshPass,refreshing=0,nil
local function clock() return type(GetTime)=="function" and GetTime() or 0 end
-- A member's distance follows the player, so it is worked out when read, not cached.
local memberMeta={__index=function(member,key) if key=="distance" then return Inspector.Distance(member) end end}
-- The values a refresh compares to learn whether the members may have changed.
local function readStamp(state,session,out)
    local g=session.globals or _G
    out[1],out[2],out[3],out[4]=state.multiCount,EPSILON_EDIT_MODE_MULTIREVISION,session.world,EditMode.GetOperationContext()
    out[5],out[6],out[7],out[8]=session.targetsVersion,session.observationSerial,session.operationOrdinal,session.statusSerial
    out[9],out[10]=g.EPSILON_EDIT_MODE_SEQ,g.EPSILON_EDIT_MODE_COMMITACK
    out[11],out[12]=EPSILON_EDIT_MODE_DRAGGING,EPSILON_EDIT_MODE_CARRYACTIVE
    out[13],out[14]=session.liveCount,session.liveEpoch
    return out
end
local function sameStamp(a,b)
    for i=1,14 do if a[i]~=b[i] then return false end end
    return true
end
-- What each member is built from: its roster entry, its target, the target's record and the
-- target's newest transform with the state of that edit. A new stamp builds again only the
-- members whose inputs changed, and keeps the list itself when none did, so the answers kept
-- for a list (shared values, capture, member rows, Make a group) survive the records, edits and
-- statuses of other objects. A member's inputs are one array: 1 the generation, 2 the target,
-- 3 to 10 the target's spawn, guid, rejected, interrupted, world, context, isGroup and proof,
-- 11 its record, 12 its newest transform, 13 whether a Dock transform waits on it, 14 to 17 the
-- GUID's words and 18 to 29 the state of the transform.
local function readInputs(session,i,input,latest,preview)
    local generation=tonumber(_G[memberGeneration[i]])
    local target=generation and session.targets[generation] or nil
    local changed=input[1]~=generation or input[2]~=target
    input[1],input[2]=generation,target
    if not target then return changed end
    local spawn,guid=target.spawn,target.guid
    local rejected,interrupted,world,context,isGroup,proof=target.rejected,target.interrupted,target.world,target.context,
        target.isGroup,target.proof
    if input[3]~=spawn or input[4]~=guid or input[5]~=rejected or input[6]~=interrupted or input[7]~=world
        or input[8]~=context or input[9]~=isGroup or input[10]~=proof then
        input[3],input[4],input[5],input[6],input[7],input[8],input[9],input[10]=spawn,guid,rejected,interrupted,world,context,isGroup,proof
        changed=true
    end
    if guid and (input[14]~=guid[1] or input[15]~=guid[2] or input[16]~=guid[3] or input[17]~=guid[4]) then
        input[14],input[15],input[16],input[17]=guid[1],guid[2],guid[3],guid[4];changed=true
    end
    local observation=spawn and session.observations[spawn] or nil
    if input[11]~=observation then input[11]=observation;changed=true end
    local op=latest and latest[generation] or nil
    if input[12]~=op then input[12]=op;changed=true end
    if op then
        -- An entry that is not this target's own transform sends TransformPose through every
        -- operation, so such a member is built again each time.
        if session.operations[op.id]~=op or op.kind~=1 or op.generation~=generation or op.world~=world
            or op.context~=context or (op.spawn or op.expectedSpawn)~=spawn then changed=true end
        local status,terminal,observed,confirmedAt,resultAcknowledged,failureStatus=op.status,op.terminal,op.observed,
            op.confirmedAt,op.resultAcknowledged,op.failureStatus
        local restored,dropped,before,baseline,opSpawn,expected=op.previewRestorePublished,op.selectionDropped,
            op.historyBefore,op.baseline,op.spawn,op.expectedSpawn
        if input[18]~=status or input[19]~=terminal or input[20]~=observed or input[21]~=confirmedAt
            or input[22]~=resultAcknowledged or input[23]~=failureStatus or input[24]~=restored or input[25]~=dropped
            or input[26]~=before or input[27]~=baseline or input[28]~=opSpawn or input[29]~=expected then
            input[18],input[19],input[20],input[21],input[22],input[23]=status,terminal,observed,confirmedAt,resultAcknowledged,failureStatus
            input[24],input[25],input[26],input[27],input[28],input[29]=restored,dropped,before,baseline,opSpawn,expected
            changed=true
        end
    end
    -- Without TransformPreviewGeneration, ask whether a Dock transform waiting its turn previews
    -- on this target.
    if preview then
        local drafted=preview(target)~=nil
        if drafted or input[13] then changed=true end
        input[13]=drafted
    end
    return changed
end
-- The inputs of a member built for a new roster, read without comparing (readInputs' slots).
local NO_OP={}
local function newInputs(session,i,latest,preview)
    local generation=tonumber(_G[memberGeneration[i]])
    local target=generation and session.targets[generation] or nil
    local t=target or NO_OP
    local spawn,guid=t.spawn,t.guid
    local op=target and latest and latest[generation] or nil
    local o=op or NO_OP
    return {generation,target,spawn,guid,t.rejected,t.interrupted,t.world,t.context,t.isGroup,t.proof,
        spawn and session.observations[spawn] or nil,op,target and preview and preview(target)~=nil or false,
        guid and guid[1],guid and guid[2],guid and guid[3],guid and guid[4],
        o.status,o.terminal,o.observed,o.confirmedAt,o.resultAcknowledged,o.failureStatus,
        o.previewRestorePublished,o.selectionDropped,o.historyBefore,o.baseline,o.spawn,o.expectedSpawn}
end
local function buildMember(session,i,input,revision,context)
    local generation,target=input[1],input[2]
    local valid=target and target.guid and not target.rejected and target.world==session.world
        and target.context==context
    local record=valid and target.spawn and session.observations[target.spawn]
    if record and (record.context~=target.context or record.spawn~=target.spawn
        or not EditMode.ObjectRecords.SameGuid(record.guid,target.guid)) then record=nil end
    local pose,pending=Inspector.TransformPose(valid and target or nil,record,i,context)
    return setmetatable({target=valid and target or nil,record=record,generation=generation,
        revision=revision,world=session.world,index=i,name=EditMode.ObjectRecords.Name(record,"Resolving selected object..."),
        guid=valid and {unpack(target.guid)} or nil,pose=pose,previewFields=pending},memberMeta)
end
function Inspector.Members(state)
    state=state or State.Snapshot();local session=EditMode.Session
    if not session then return {} end
    local cache=membersCache
    if not cache or cache.session~=session then
        cache={session=session,stamp={},scratch={},serial=0};membersCache=cache
    end
    local stamp=readStamp(state,session,cache.scratch)
    local moving=EPSILON_EDIT_MODE_DRAGGING==1 or EPSILON_EDIT_MODE_CARRYACTIVE==1
    if cache.members and cache.count==state.multiCount then
        if not moving then
            if sameStamp(cache.stamp,stamp) then return cache.members end
        elseif cache.moving and (refreshing and cache.pass==refreshing and sameStamp(cache.stamp,stamp)
            or state.multiCount>32 and clock()-cache.at<.5) then
            -- The readers of one refresh share one build of the dragged members, and the shared
            -- values of more than 32 members are shown twice a second while a drag lasts.
            return cache.members
        end
    end
    cache.scratch,cache.stamp=cache.stamp,stamp
    cache.serial=cache.serial+1
    local count,revision,context=state.multiCount,tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0,EditMode.GetOperationContext()
    -- A new roster, world, context or session table builds every member, as does a drag (the
    -- native preview moves them all) and the first stamp after one.
    local indexed=session.latestTransform and session.latestTransformOrder==session.order
    local keep=cache.members and indexed and not moving and not cache.moving and cache.count==count
        and cache.revision==revision and cache.world==session.world and cache.context==context
        and cache.targets==session.targets and cache.observations==session.observations
        and cache.latest==session.latestTransform
    local previous=keep and cache.members or nil
    local inputs=keep and cache.inputs or {}
    -- The single-object nudge and the commit mailbox each show on one member's pose: build the
    -- members they show on now and showed on before.
    local nudge=EditMode.DockNudge and EditMode.DockNudge.active
    local owner=nudge and not nudge.multi and not nudge.placement and nudge.owner
    local nudged=owner and owner.generation or nil
    local g=session.globals or _G
    local committed=tonumber(g.EPSILON_EDIT_MODE_COMMITOPID) and g.EPSILON_EDIT_MODE_SEQ~=g.EPSILON_EDIT_MODE_COMMITACK
        and g.EPSILON_EDIT_MODE_COMMITTARGETGEN or nil
    -- So does a Dock transform waiting its turn (LiteControls.TransformPreview).
    local controls=EditMode.LiteControls
    local draftedBy=controls and controls.TransformPreviewGeneration
    local drafted=draftedBy and draftedBy() or nil
    local preview=not draftedBy and controls and controls.TransformPreview or nil
    local wasNudged,wasCommitted,wasDrafted=cache.nudged,cache.committed,cache.drafted
    local latest=session.latestTransform
    local out,changed=not previous and {} or nil,nil
    for i=1,count do
        local input,dirty=inputs[i],true
        if input then dirty=readInputs(session,i,input,latest,preview)
        else input=newInputs(session,i,latest,preview);inputs[i]=input end
        local generation=input[1]
        if generation~=nil and (generation==nudged or generation==committed or generation==drafted
            or generation==wasNudged or generation==wasCommitted or generation==wasDrafted) then dirty=true end
        if not previous then out[i]=buildMember(session,i,input,revision,context)
        elseif dirty then
            if not out then
                out,changed={},{}
                for k=1,count do out[k]=previous[k] end
            end
            out[i]=buildMember(session,i,input,revision,context);changed[#changed+1]=i
        end
    end
    if out then cache.previous,cache.changed,cache.members=previous,changed,out end
    cache.inputs,cache.count,cache.revision,cache.world,cache.context=inputs,count,revision,session.world,context
    cache.targets,cache.observations,cache.latest=session.targets,session.observations,session.latestTransform
    cache.nudged,cache.committed,cache.drafted,cache.at,cache.moving=nudged,committed,drafted,clock(),moving
    cache.pass=refreshing
    return cache.members
end
-- Which members changed between two lists Members returned one after the other, so a reader
-- that kept an answer for the earlier list can update it. Nil when that is not known.
function Inspector.MemberChanges(members,since)
    local cache=membersCache
    if not cache or not since or cache.members~=members or cache.previous~=since then return end
    return cache.changed
end
-- The key of answers that also read the members' pending edits (Make a group): false while no
-- edit is live, so none can be pending; otherwise the members' stamp, which every new or
-- finished edit changes. Asked after Members.
function Inspector.PendingKey(session)
    local class=EditMode.EditSession
    if class and session.HasPending==class.HasPending and not session.liveHead then return false end
    local cache=membersCache
    return cache and cache.session==session and cache.serial or {}
end
-- Session:HasPending for every member at once (EditSession.PendingCheck); nil when none is live.
local function pendingCheck(session)
    local class=EditMode.EditSession
    if class and class.PendingCheck then return class.PendingCheck(session) end
    return function(spawn) return session:HasPending(spawn) end
end
-- The player's distance to a member, worked out only for rows that are shown.
function Inspector.Distance(member)
    local pose=member and rawget(member,"pose")
    if not pose or type(UnitPosition)~="function" then return end
    local px,py,pz=UnitPosition("player")
    if finite(pose.x) and finite(pose.y) and finite(pose.z) and finite(px) and finite(py) and finite(pz) then
        return math.sqrt((pose.x-px)^2+(pose.y-py)^2+(pose.z-pz)^2)
    end
end
local wmoTypes={ [14]=true,[15]=true,[33]=true,[38]=true,[43]=true,[54]=true }
-- "wmo" or "m2" when the catalogue names the file's family, else nil. A row with neither family
-- (a custom file the listfile does not name, whose family is not proven yet) is no answer:
-- Data.IsWMO is false for it, which does not make it an M2. ask has the DLL read such a file's
-- family (Data.RequestAssetFamily, deduplicated), so a later call can answer.
local function catalogueFamily(fileID,ask)
    local catalogue=_G.EpsilonGameobjectCatalogue
    local data=catalogue and catalogue.Cat and catalogue.Cat.Data
    if not (data and fileID and type(data.GetIndexByFileID)=="function") then return nil end
    local ok,index=pcall(data.GetStoredIndexByFileID or data.GetIndexByFileID,fileID)
    index=ok and tonumber(index)
    if not index or index<=0 then return nil end
    local wmo,m2=false,false
    if type(data.IsWMO)=="function" then local okWmo,value=pcall(data.IsWMO,index);wmo=okWmo and value==true end
    if type(data.IsM2)=="function" then local okM2,value=pcall(data.IsM2,index);m2=okM2 and value==true end
    if wmo~=m2 then return wmo and "wmo" or "m2" end
    if ask and not wmo and type(data.RequestAssetFamily)=="function" then pcall(data.RequestAssetFamily,index) end
end
Inspector.CatalogueFamily=catalogueFamily
-- The second value says whether the catalogue classified the record's model, an answer that
-- stays the same for the record. Without one the object's type decides, so a WMO the catalogue
-- has not classified is never taken for an M2.
local function isWmo(record)
    if not record then return false,true end
    local family=catalogueFamily(record.fileID)
    if family then return family=="wmo",true end
    return wmoTypes[tonumber(record.objType or (record.raw and record.raw[20]))]==true,false
end
Inspector.IsWmo=isWmo
-- What the members' appearances share, worked out once per member list (an idle refresh
-- reuses it). A list that changed in some members after the one counted recounts only those.
local appearanceMemo,hasAppearanceMemo={},{}
function Inspector.AppearanceSummary(state)
    local members=Inspector.Members(state)
    if appearanceMemo.summaryMembers==members then return appearanceMemo.summary end
    local appearance=EditMode.DockAppearance
    local changes=Inspector.MemberChanges(members,appearanceMemo.summaryMembers)
    local counter=appearanceMemo.counter
    if counter and changes then
        for _,i in ipairs(changes) do counter:Set(i,members[i].record) end
    elseif appearance.SummaryCounter then
        counter=appearance.SummaryCounter()
        for i=1,#members do counter:Set(i,members[i].record) end
    else
        local records={n=#members}
        for i,member in ipairs(members) do records[i]=member.record end
        appearanceMemo.summaryMembers,appearanceMemo.counter,appearanceMemo.summary=members,nil,appearance.Summary(records)
        return appearanceMemo.summary
    end
    appearanceMemo.summaryMembers,appearanceMemo.counter,appearanceMemo.summary=members,counter,counter:Summary()
    return appearanceMemo.summary
end
function Inspector.HasAppearance(state)
    state=state or State.Snapshot()
    if state.target and state.target.isGroup then
        local actions=EditMode.InspectorActions
        local snapshot=actions and actions.DisplayGroup(state.target)
        local records=snapshot and snapshot.records
        -- A leader alone cannot establish the model types of the whole group.
        if not records or #records==0 then return true end
        for _,record in ipairs(records) do if not isWmo(record) then return true end end
        return false
    end
    if state.multiCount>1 then
        local members=Inspector.Members(state)
        if #members~=state.multiCount then return true end
        -- Kept for the member list once the catalogue classified the members that decide it.
        if hasAppearanceMemo.members==members then return hasAppearanceMemo.value end
        local final=true
        for _,member in ipairs(members) do
            local wmo,classified=isWmo(member.record)
            final=final and classified
            if not wmo then
                if classified then hasAppearanceMemo.members,hasAppearanceMemo.value=members,true end
                return true
            end
        end
        if final then hasAppearanceMemo.members,hasAppearanceMemo.value=members,false end
        return false
    end
    return not isWmo(state.record)
end
-- A key's shared value: the first member's, while every member has it (within .00005), else
-- "Mixed". Counted as the first member's value, the members that differ from it or have none,
-- and the members showing the key unconfirmed, so a list that changed in a few members updates
-- the count for those alone.
local abs=math.abs
-- Rotations compare as angles: 0 and 360, or -90 and 270, are the same facing.
local angleKey={rx=true,ry=true,rz=true}
local function apart(key,first,value)
    local d=first-value
    if angleKey[key] then d=(d+180)%360-180 end
    return abs(d)>.00005
end
local function differs(first,member,key)
    local value=member.pose and member.pose[key]
    return (not finite(first) or not finite(value) or apart(key,first,value)) and 1 or 0
end
local function unconfirmed(member,key) return member.previewFields and member.previewFields[key] and 1 or 0 end
-- differs and unconfirmed for every member and key, written out for the whole-list count.
local function sharedCounts(members)
    local counts,firsts,valid={},{},{}
    local pose=members[1] and members[1].pose
    for k=1,7 do
        local key=poseKeys[k];local first=pose and pose[key]
        counts[key]={first=first,odd=0,pending=0};firsts[k]=first;valid[k]=finite(first)
    end
    for i=1,#members do
        local m=members[i];pose=m.pose;local fields=m.previewFields
        for k=1,7 do
            local key=poseKeys[k];local value=pose and pose[key];local first=firsts[k]
            local d=valid[k] and finite(value) and first-value
            if d and k>=4 and k<=6 then d=(d+180)%360-180 end
            if not d or abs(d)>.00005 then local c=counts[key];c.odd=c.odd+1 end
            if fields and fields[key] then local c=counts[key];c.pending=c.pending+1 end
        end
    end
    return counts
end
local function sharedValue(count)
    return count.odd==0 and finite(count.first) and count.first or "Mixed",count.pending>0
end
function Inspector.Shared(key,members)
    return sharedValue(sharedCounts(members or Inspector.Members())[key])
end
function Inspector.SelectMember(member,op)
    if not member or not member.guid or not EditMode.LayoutsRuntime or not EditMode.Session
        or member.world~=EditMode.Session.world or member.revision~=(tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0) then return false end
    local target=EditMode.Session.targets[member.generation]
    if not target or not EditMode.ObjectRecords.SameGuid(target.guid,member.guid) then return false end
    local ok,why=EditMode.LayoutsRuntime.Selection(op,member.guid)
    if not ok and why and EditMode.Feedback then EditMode.Feedback.Info(why) end
    return ok
end
-- The shared values come only from the member list, so they are worked out once per list (an
-- idle refresh reuses both), and a list that changed in some members after the one counted
-- recounts only those (unless the first changed, which every count compares with). Callers
-- treat them as read-only.
local valuesMemo={}
function Inspector.Values(state)
    state=state or State.Snapshot()
    if state.multiCount<=1 then
        local pose,pending=Inspector.TransformPose(state.target,state.record,1)
        return {pose=pose or {},pending=pending}
    end
    local members=Inspector.Members(state)
    if valuesMemo.members==members then return valuesMemo.values end
    local changes=Inspector.MemberChanges(members,valuesMemo.members)
    local counts,before=valuesMemo.counts,valuesMemo.members
    if not counts or not changes or changes[1]==1 then counts=sharedCounts(members)
    else
        for _,key in ipairs(poseKeys) do
            local count=counts[key]
            for _,i in ipairs(changes) do
                count.odd=count.odd-differs(count.first,before[i],key)+differs(count.first,members[i],key)
                count.pending=count.pending-unconfirmed(before[i],key)+unconfirmed(members[i],key)
            end
        end
    end
    local values={pose={},pending={}}
    for _,key in ipairs(poseKeys) do values.pose[key],values.pending[key]=sharedValue(counts[key]) end
    valuesMemo.members,valuesMemo.values,valuesMemo.counts=members,values,counts
    return values
end
local function coordinate(value)
    return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end
function Inspector.RestorePosition()
    local f = Inspector.frame
    if not f or f.moving then return end
    local layout=EditMode.LayoutFrames
    if not layout or not layout.Active() then return end
    local layer=layout.Ensure();f:SetParent(layer);f:SetScale(1);f:ClearAllPoints()
    local scale=layer:GetEffectiveScale()/UIParent:GetEffectiveScale()
    local pos=EditMode.db.dock1.inspectorPos
    local saved=layout.Preferences().positions.inspector
    local w,h=f:GetWidth(),f:GetHeight();local x,y
    -- Save the header in UIParent units. Bottom offsets depend on the view's
    -- height and cannot be restored against the initial frame after reload.
    if type(pos)=="table" and coordinate(pos.x) and coordinate(pos.y) then
        x,y=pos.x/scale,(UIParent:GetHeight()+pos.y)/scale-h
    elseif type(saved)=="table" and coordinate(saved.x) and coordinate(saved.y) then
        x,y=saved.x,saved.y
        EditMode.db.dock1.inspectorPos={x=x*scale,y=(y+h)*scale-UIParent:GetHeight()}
    else x,y=layout.InspectorPosition(w,h) end
    x,y=layout.ClampPosition(x,y,w,h,layer:GetWidth(),layer:GetHeight())
    f:SetPoint("TOPLEFT",layer,"BOTTOMLEFT",x,y+h)
    local item=layout.frames.inspector
    if item and item.frame==f then item.x,item.y=x,y end
    return x,y
end
local function finishDrag(f)
    if not f.moving then return end
    f:StopMovingOrSizing(); f.moving = nil
    local left, top = f:GetLeft(), f:GetTop()
    if coordinate(left) and coordinate(top) then
        local scale = f:GetEffectiveScale() / UIParent:GetEffectiveScale()
        EditMode.db.dock1.inspectorPos = {x=left*scale, y=top*scale-UIParent:GetHeight()}
        if EditMode.LayoutFrames and EditMode.LayoutFrames.Active() then
            local ratio=f:GetEffectiveScale()/EditMode.LayoutFrames.Ensure():GetEffectiveScale()
            EditMode.LayoutFrames.Preferences().positions.inspector={x=left*ratio,y=(top-f:GetHeight())*ratio}
        end
    end
    -- StartMoving can choose a bottom/center anchor; always restore a top anchor
    -- before the next selection, Grab or placing card changes the window height.
    Inspector.RestorePosition()
end
function Inspector.ResetPosition()
    local f = Inspector.frame
    if f then finishDrag(f) end
    EditMode.db.dock1.inspectorPos = nil
    if EditMode.LayoutFrames and EditMode.LayoutFrames.Preferences() then EditMode.LayoutFrames.Preferences().positions.inspector=nil end
    Inspector.RestorePosition()
end
function Inspector.Ensure()
    if Inspector.frame then return end
    local f = Skin.Frame("EpsilonEditModeInspector", UIParent, 348, 493, "Selection")
    Inspector.frame=f
    if EditMode.LayoutFrames then EditMode.LayoutFrames.Register("inspector",f,{title="Inspector",movable=false,
        restorePosition=Inspector.RestorePosition}) end
    f:SetMovable(true); f:SetToplevel(true)
    Inspector.RestorePosition()
    local drag = CreateFrame("Button", nil, f)
    f.dragHandle = drag
    drag:SetPoint("TOPLEFT", 6, -2); drag:SetPoint("TOPRIGHT", -32, -2); drag:SetHeight(28)
    drag:SetFrameLevel(f:GetFrameLevel()+2); drag:RegisterForDrag("LeftButton")
    local function hideTitleTooltip()
        if GameTooltip:IsOwned(drag) then GameTooltip:Hide() end
    end
    drag:HookScript("OnMouseDown",function(_,button)
        if button=="LeftButton" then hideTitleTooltip() end
    end)
    drag:HookScript("OnHide",hideTitleTooltip)
    Skin.Tooltip(drag,function() return clean(EditMode.ObjectRecords.Name(State.Snapshot().record)) end,nil,function()
        local state=State.Snapshot()
        return state.target and not state.target.isGroup and state.multiCount<=1
            and state.record and state.record.name and state.record.name~=""
            and not f.moving and not IsMouseButtonDown("LeftButton")
    end)
    drag:SetScript("OnDragStart", function()
        hideTitleTooltip()
        if InCombatLockdown() then return end
        f.moving = true; f:StartMoving()
    end)
    drag:SetScript("OnDragStop", function() finishDrag(f) end)
    f:SetScript("OnHide", function()
        finishDrag(f)
        EditMode.ReleaseLiteNudges(true); EditMode.DockNudge.Cancel()
    end)
    f:Hide()
end
-- The answers kept for the last multi-selection's member list (Members, Values, the appearance
-- summary, Make a group and the Layouts list) name every member's target and record. They go
-- once there is no multi-selection; the next one builds them again.
function Inspector.ForgetMembers()
    membersCache=nil;valuesMemo={};appearanceMemo,hasAppearanceMemo={},{};groupCheck=nil
    local v=Inspector.frame and Inspector.frame.layoutsView
    if v then v.selectionMemo=nil end
end
local function refresh(state)
    Inspector.Ensure();state=state or State.Snapshot()
    if state.multiCount<=1 and (membersCache or groupCheck or valuesMemo.members or appearanceMemo.summaryMembers
        or hasAppearanceMemo.members) then Inspector.ForgetMembers() end
    local f=Inspector.frame
    if not State.Enabled() or not state.open then f:Hide();return end
    local carrying=state.placing or state.carrying or state.tool=="grab"
    local multiple=state.multiCount>1;local selected=state.target~=nil
    -- Pickup, placement and idle Grab guidance stays in the corner hints.
    if carrying or (not selected and not multiple) then f:Hide();return end
    f:Show()
    local layout=EditMode.LayoutFrames
    if layout and f:GetParent()~=layout.Ensure() then Inspector.RestorePosition() end
    f:SetScale(1)
    if EditMode.LayoutsInspector then return EditMode.LayoutsInspector.Refresh(f,state) end
end
function Inspector.Refresh(state)
    refreshPass=refreshPass+1;refreshing=refreshPass
    refresh(state)
    refreshing=nil
end

-- Grouping needs exact identities and membership, independently of appearance.
-- Missing inspection records are read when the action starts, not on every UI tick.
function Inspector.CaptureGroupSelection(state)
    state=state or State.Snapshot();local session=EditMode.Session
    if Inspector.groupRequest then return nil,"Waiting for the group operation to finish." end
    if InCombatLockdown() then return nil,"You can't group objects in combat." end
    if state.busy or (EditMode.DockAppearance and EditMode.DockAppearance.batch) then
        return nil,"Wait for the current edit to finish before making a group."
    end
    if state.placing or state.carrying then return nil,"Finish placing or carrying the object first." end
    if not session or state.multiCount<2 then return nil,"Select at least two objects." end
    if tonumber(EPSILON_EDIT_MODE_MULTIWORLD)~=session.world then return nil,"Waiting for the selection to update." end
    local context=EditMode.GetOperationContext()
    local captured={world=session.world,context=context,revision=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0,members={}}
    local seen={}
    local pending=session.HasPending and pendingCheck(session)
    for i=1,state.multiCount do
        local generation=tonumber(_G[memberGeneration[i]])
        local target=generation and session.targets[generation]
        if not target or target.rejected or target.world~=session.world or target.context~=context or not target.guid then
            return nil,"Waiting for the selected objects to load."
        end
        if target.isGroup then return nil,"Select individual objects. Existing groups cannot be merged here." end
        if target.spawn and pending and pending(target.spawn) then
            return nil,"Wait for the selected objects' pending edits to finish."
        end
        local identity=table.concat(target.guid,":")
        if seen[identity] or (target.spawn and seen[target.spawn]) then return nil,"The selection contains the same object twice. Reselect the objects." end
        seen[identity]=true;if target.spawn then seen[target.spawn]=true end
        local record=target.spawn and session.observations[target.spawn]
        if record and (record.cached or record.context~=context or record.spawn~=target.spawn
            or not EditMode.ObjectRecords.SameGuid(record.guid,target.guid)) then record=nil end
        captured.members[i]={spawn=target.spawn,context=context,world=session.world,generation=generation,
            guid={unpack(target.guid)},record=record}
    end
    return captured
end
function Inspector.GroupSelectionCurrent(captured)
    local session=EditMode.Session
    if not captured or not session or not EditMode.ContextMatches(captured.context) or session.world~=captured.world
        or tonumber(EPSILON_EDIT_MODE_MULTIWORLD)~=captured.world
        or (tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0)~=captured.revision
        or tonumber(EPSILON_EDIT_MODE_MULTICOUNT)~=#captured.members then return false end
    for i,owner in ipairs(captured.members) do
        local generation=tonumber(_G["EPSILON_EDIT_MODE_MULTI"..i.."_GEN"])
        local target=generation and session.targets[generation]
        if not target or generation~=owner.generation or target.rejected or target.isGroup
            or target.world~=owner.world or target.context~=owner.context
            or (owner.spawn and target.spawn and target.spawn~=owner.spawn)
            or not EditMode.ObjectRecords.SameGuid(owner.guid,target.guid) then return false end
    end
    return true
end
-- A fresh server record of the captured member owner, read in its context and world.
local function memberRecord(owner,record)
    return EditMode.ContextMatches(owner.context) and EditMode.Session.world==owner.world and record
        and record.spawn and record.spawn~="0" and (not owner.spawn or record.spawn==owner.spawn)
        and record.context==owner.context and not record.cached
        and EditMode.ObjectRecords.SameGuid(owner.guid,record.guid)
end
local function groupRecord(owner,record,group)
    return memberRecord(owner,record)
        and record.groupLeader~=nil and tostring(record.groupLeader)==tostring(group or "0")
end
-- The leader of the group a record says its object is in, or nil for none.
local function leaderOf(record)
    local id=record and record.groupLeader~=nil and tostring(record.groupLeader)
    return id and id~="0" and id or nil
end
-- What Make a group says for a capture of count members, grouped of them already in a group, the
-- first of those named first. Members in other groups leave them (Inspector.MakeGroup), so they
-- only change the help text: grouped and first come back after the answer.
local function groupAnswer(count,grouped,first)
    if count<2 then return false,"Select at least two objects." end
    return true,nil,grouped or 0,first
end
function Inspector.CanGroup(captured)
    if Inspector.groupRequest then return false,"Waiting for the group operation to finish." end
    if not captured then return groupAnswer(0) end
    local first,grouped
    for _,owner in ipairs(captured.members) do
        local record=owner.record
        if record and record.groupLeader~=nil and tostring(record.groupLeader)~="0" then
            first=first or clean(EditMode.ObjectRecords.Name(record,owner.spawn));grouped=(grouped or 0)+1
        end
    end
    return groupAnswer(#captured.members,grouped,first)
end
-- The Layouts refresh asks every 0.1 s whether Make a group is possible. Past its cheap gates
-- the answer is CanGroup(CaptureGroupSelection(state)): whether every member can be captured
-- (identified, not a saved group, no pending edit, no object
-- twice) and which members already belong to a group. That is kept member by member from the
-- member list (Members keeps it while the members are unchanged), so a list that changed in a
-- few members updates it for those alone, and so do the live edits' spawns (members whose spawn
-- entered or left them). The transport, the roster's world and SELACK (a selection update
-- reassigns a target's group flag without a new targets version and acknowledges it there)
-- count every member again, as does a new PendingKey for a session that answers HasPending
-- itself. GroupHelp and MakeGroup still capture fresh; MakeGroup changes its capture.
-- groupCheck is declared with membersCache, so ForgetMembers can drop it.
local NONE={}
-- The spawns with a live edit (an empty set for none), for a session that reads them from its
-- own edits (Session.PendingSpawns).
local function pendingSpawns(session)
    local class=EditMode.EditSession
    if class and class.PendingSpawns and session.HasPending==class.HasPending then return session:PendingSpawns() or NONE end
end
local function countKey(check,key,step)
    if key==nil then return end
    local before=check.keys[key] or 0;local after=before+step
    check.keys[key]=after~=0 and after or nil
    if before<2 and after>=2 then check.twice=check.twice+1 elseif before>=2 and after<2 then check.twice=check.twice-1 end
end
-- Which members have each spawn: an index, or a list of them for a spawn selected twice.
local function index(check,spawn,i,step)
    if spawn==nil then return end
    local at=check.bySpawn[spawn]
    if step>0 then
        if at==nil then check.bySpawn[spawn]=i
        elseif type(at)=="table" then at[#at+1]=i
        else check.bySpawn[spawn]={at,i} end
    elseif at==i then check.bySpawn[spawn]=nil
    elseif type(at)=="table" then
        for k=#at,1,-1 do if at[k]==i then table.remove(at,k) end end
        if #at==1 then check.bySpawn[spawn]=at[1] elseif #at==0 then check.bySpawn[spawn]=nil end
    end
end
local function countMember(check,i,step)
    if check.fails[i] then check.failing=check.failing+step end
    countKey(check,check.identity[i],step);countKey(check,check.spawn[i],step);index(check,check.spawn[i],i,step)
    if check.grouped[i] then
        check.groupedCount=check.groupedCount+step
        if step>0 then
            if check.first and i<check.first then check.first=i end
        elseif check.first==i then check.first=nil end
    end
end
local function readMember(check,i,m)
    local target=m.target
    local record=m.record;if record and record.cached then record=nil end
    local grouped=record and record.groupLeader~=nil and tostring(record.groupLeader)~="0"
    check.grouped[i]=grouped and clean(EditMode.ObjectRecords.Name(record,target and target.spawn)) or false
    if not target then
        check.fails[i],check.identity[i],check.spawn[i]=true,nil,nil
        return
    end
    local spawn,spawns=target.spawn,check.spawns
    local pending=spawn and (spawns and spawns[spawn] or not spawns and check.pending and check.pending(spawn))
    check.fails[i]=target.isGroup or pending or false
    check.identity[i],check.spawn[i]=table.concat(target.guid,":"),spawn
end
local function recount(check,i,members)
    countMember(check,i,-1);readMember(check,i,members[i]);countMember(check,i,1)
end
local function recountSpawn(check,spawn,members)
    local at=check.bySpawn[spawn]
    if type(at)=="table" then
        local list={unpack(at)}
        for _,i in ipairs(list) do recount(check,i,members) end
    elseif at then recount(check,at,members) end
end
function Inspector.RefreshCanGroup(state)
    state=state or State.Snapshot();local session=EditMode.Session
    if Inspector.groupRequest or InCombatLockdown() or state.busy or (EditMode.DockAppearance and EditMode.DockAppearance.batch)
        or state.placing or state.carrying or not session or state.multiCount<2 then
        return Inspector.CanGroup(Inspector.CaptureGroupSelection(state))
    end
    local g=session.globals or _G
    local members=Inspector.Members(state)
    local spawns=pendingSpawns(session);local pending=not spawns and Inspector.PendingKey(session) or false
    local acknowledged=g.EPSILON_EDIT_MODE_SELACK
    local check=groupCheck
    local kept=check and check.session==session and check.pendingKey==pending
        and check.acknowledged==acknowledged and (spawns~=nil)==(check.spawns~=nil)
    if not kept or check.members~=members or spawns~=check.spawns then
        local changes=kept and (check.members==members and NONE or Inspector.MemberChanges(members,check.members))
        if changes then
            local before=check.spawns
            check.spawns=spawns
            if not spawns then check.pending=session.HasPending and pendingCheck(session) end
            for _,i in ipairs(changes) do recount(check,i,members) end
            if spawns and spawns~=before then
                for spawn in pairs(spawns) do if not before[spawn] then recountSpawn(check,spawn,members) end end
                for spawn in pairs(before) do if not spawns[spawn] then recountSpawn(check,spawn,members) end end
            end
        else
            check={session=session,pendingKey=pending,acknowledged=acknowledged,spawns=spawns,
                pending=not spawns and session.HasPending and pendingCheck(session) or nil,
                fails={},identity={},spawn={},grouped={},keys={},bySpawn={},failing=0,twice=0,groupedCount=0}
            for i=1,#members do readMember(check,i,members[i]);countMember(check,i,1) end
            groupCheck=check
        end
        check.members,check.pending=members,nil
    end
    if check.failing>0 or check.twice>0 or tonumber(EPSILON_EDIT_MODE_MULTIWORLD)~=session.world then return groupAnswer(0) end
    if check.groupedCount==0 then return groupAnswer(#members) end
    if not check.first then
        for i=1,#members do if check.grouped[i] then check.first=i;break end end
    end
    return groupAnswer(#members,check.groupedCount,check.grouped[check.first])
end
function Inspector.GroupHelp()
    local captured,reason=Inspector.CaptureGroupSelection()
    local grouped
    if captured then local allowed;allowed,reason,grouped=Inspector.CanGroup(captured) end
    if not reason and grouped and grouped>0 then
        reason=grouped==1 and "1 selected object is in another group." or (grouped.." selected objects are in other groups.")
    end
    return (reason and (reason.."\n\n") or "")
        .."The first selected object leads the new group. Objects already in other groups leave them; those groups keep their other members. This clears Undo history."
end
local regroup
-- Every member ungrouped: one GroupAdd, the first member leading. A member the server reads in a
-- group turns this into the regroup plan before anything changes, unless settled: the plan has just
-- read every member ungrouped.
local function single(captured,settled)
    local members=captured.members;local leader=members[1];local marker={capture=captured,added=0};Inspector.groupRequest=marker
    EPSILON_EDIT_MODE_MULTIBUSY=1
    local function barrier()
        if Inspector.groupRequest~=marker or not EditMode.ContextMatches(captured.context) or EditMode.Session.world~=captured.world then return end
        if not marker.barrier then marker.barrier=true
            EditMode.History:Invalidate("History cleared after making a group.") end
    end
    local function finish(ok,why,uncertain,final)
        if Inspector.groupRequest~=marker then return end
        if not EditMode.ContextMatches(captured.context) or EditMode.Session.world~=captured.world then ok=false;uncertain=false;why="Editing context changed." end
        if uncertain and marker.mutationStarted then
            barrier()
            if not final then
                if not marker.warned then marker.warned=true;EditMode.Feedback.Warning("Still waiting for the server to make the group.") end
                return
            end
            -- A final unknown releases the request without assuming the group was made.
            Inspector.groupRequest=nil;EPSILON_EDIT_MODE_MULTIBUSY=0
            EditMode.Feedback.Warning("The server did not confirm the group. Check the objects in the world.")
            return
        end
        if ok then barrier() end
        Inspector.groupRequest=nil;EPSILON_EDIT_MODE_MULTIBUSY=0
        if ok then
            EditMode.Feedback.Info("Made a group led by "..clean(EditMode.ObjectRecords.Name(leader.record,leader.spawn))..". Group creation cannot be undone.")
            -- The created group replaces the captured roster through native adoption.
            -- Keep the lease until that handoff; a newer selection owns itself.
            EditMode.GroupEditing.Select(true,leader.spawn,false,{replaceSelection=true,
                valid=function() return Inspector.GroupSelectionCurrent(captured) end})
        elseif marker.regroup and not marker.mutationStarted then
            if Inspector.GroupSelectionCurrent(captured) then regroup(captured)
            else EditMode.Feedback.Warning("The selection changed. Try again.") end
        else EditMode.Feedback.Warning((marker.added>0 and ("Added "..marker.added.." objects before stopping. ") or "")..(plainReason(why) or "The group could not be made.")) end
    end
    local targets={};for i,m in ipairs(members) do targets[i]={spawn=m.spawn,guid=m.guid} end
    local op,why=EditMode.ObjectEditing.Edit({targets=targets},{action="GroupAdd",validate=function(snapshot)
        if Inspector.groupRequest~=marker or InCombatLockdown() or not Inspector.GroupSelectionCurrent(captured)
            or #snapshot.records~=#members then return false end
        for i,r in ipairs(snapshot.records) do
            if not groupRecord(members[i],r) then
                if not settled and memberRecord(members[i],r) and leaderOf(r) then marker.regroup=true
                else marker.reason="An object changed or left its group. Select them again." end
                return false
            end
            members[i].spawn=r.spawn;members[i].record=r
        end
        marker.mutationStarted=true
        return true
    end},function(tx,status)
        if status=="confirmed" then
            local valid=#(tx.records or {})==#members
            for i,r in ipairs(tx.records or {}) do
                if not members[i] or r.spawn~=members[i].spawn or tostring(r.groupLeader)~=leader.spawn then valid=false end
            end
            if valid then finish(true) else barrier();finish(false,"The group readback differed. Refresh before editing.") end
        elseif status=="unknown" then finish(false,nil,true,tx.finished)
        elseif status=="rejected" or status=="cancelled" then finish(false,marker.reason or tx.reason) end
    end)
    marker.operation=op;if not op then finish(false,why) end;return op~=nil
end

-- Regrouping (Make a group with members in other groups). The server moves no object from one
-- group to another and refuses a GroupAdd naming a grouped object, so those objects leave their
-- groups first, and the groups keep their other members. Everything is read and shown for
-- confirmation before anything changes. Then, in order: a group that keeps members but loses its
-- selected leader hands the lead to a loaded member that is not selected (one GroupPromote each);
-- every selected object but the leaders that stay alone leaves its group (one GroupRemove for all
-- of them); and the selection joins its first object's new group (GroupAdd). No group is cleared:
-- the server tells no group's full size (its group reads list loaded members only), and a group
-- ends by itself when its last other member leaves, which never touches members that are not
-- loaded. Each step reads the objects it names again and checks who leads them, in the same
-- phase and map; the selection itself may change meanwhile. A step that does not go through
-- stops the run and says what already changed.
local changedSelection="The selection changed. Try again."
local function plural(n,one,many) return n==1 and ("1 "..one) or (n.." "..many) end
local function sentence(text)
    text=tostring(text or "")
    if text=="" or text:find("[%.!?]$") then return text end
    return text.."."
end
local function nameOf(record,fallback) return clean(EditMode.ObjectRecords.Name(record,fallback)) end
local function exactRef(record) return {spawn=record.spawn,guid={unpack(record.guid)}} end
local function sameObject(a,b)
    return a and b and a.spawn==b.spawn and EditMode.ObjectRecords.SameGuid(a.guid,b.guid)
end
local function distanceSquared(a,b)
    if not a or not b or type(a.x)~="number" or type(b.x)~="number" then return 0 end
    local dx,dy,dz=a.x-b.x,(a.y or 0)-(b.y or 0),(a.z or 0)-(b.z or 0)
    return dx*dx+dy*dy+dz*dz
end
local function groupsChanged()
    local actions=EditMode.InspectorActions
    if actions and actions.InvalidateGroups then actions.InvalidateGroups() end
end
-- Whether the selection still holds exactly the captured objects, by identity, in any order and
-- whatever its revision and generations are now.
local function sameObjects(captured)
    local session=EditMode.Session
    local count=tonumber(EPSILON_EDIT_MODE_MULTICOUNT)
    if not session or not EditMode.ContextMatches(captured.context) or session.world~=captured.world
        or count~=#captured.members then return false end
    local wanted={}
    for _,m in ipairs(captured.members) do wanted[table.concat(m.guid,":")]=true end
    for i=1,count do
        local generation=tonumber(_G[memberGeneration[i]])
        local target=generation and session.targets[generation]
        if not target or target.rejected or target.isGroup or not target.guid then return false end
        local key=table.concat(target.guid,":")
        if not wanted[key] then return false end
        wanted[key]=nil
    end
    return next(wanted)==nil
end
-- One read: callback(snapshot) for a confirmed read while marker still holds the group request.
-- Anything else ends with stop and the reason.
local function planRead(marker,options,stop,callback)
    local query,why=EditMode.ObjectEditing.Query(options,function(snapshot,status,reason,final)
        if Inspector.groupRequest~=marker then return end
        if status=="confirmed" and snapshot and snapshot.records then callback(snapshot);return end
        if status=="unknown" and not final then return end
        stop(plainReason(reason) or "Couldn't read the selected objects. Try again.")
    end)
    if not query then stop(plainReason(why) or "Couldn't read the selected objects. Try again.") end
end
-- A group as the confirmation names it, with how many selected objects leave it and what happens
-- to the rest. A size the server gave (g.total) is named; otherwise only the loaded members are known.
local function describe(g)
    local who=g.leaderRecord or (EditMode.Session.observations or {})[g.id]
    local text=(who and (nameOf(who,g.id).."'s group") or ("the group led by "..g.id)).." ("
    local n=g.selected
    if g.leader and not g.heir then return text.."all "..n..(g.total and ", it ends)" or " here)") end
    text=text..n..(g.total and (" of "..g.total) or " of them")
    if g.heir then return text..", the rest stay grouped under "..nameOf(g.heir,g.heir.spawn)..")" end
    if not g.total then return text..")" end
    return text..(g.total-n<=1 and ", it ends)" or ", the rest stay grouped)")
end
local function runRegroup(captured,plan)
    local members=captured.members;local leader=members[1]
    local marker={capture=captured,left=0,led=0};Inspector.groupRequest=marker;EPSILON_EDIT_MODE_MULTIBUSY=1
    -- Steps check the objects they name, not the selection: only leaving this phase or map stops them.
    local function current()
        return Inspector.groupRequest==marker and EditMode.ContextMatches(captured.context)
            and EditMode.Session.world==captured.world
    end
    local function barrier()
        if marker.barrier or Inspector.groupRequest~=marker then return end
        marker.barrier=true;EditMode.History:Invalidate("History cleared after making a group.")
    end
    local function release() Inspector.groupRequest=nil;EPSILON_EDIT_MODE_MULTIBUSY=0 end
    -- tail: what to do next, after the reason.
    local function stop(why,context,tail)
        if Inspector.groupRequest~=marker then return end
        release()
        local done=marker.left>0 and plural(marker.left,"object left its group","objects left their groups")
            or marker.led>0 and plural(marker.led,"group got a new leader","groups got new leaders")
        if not EditMode.ContextMatches(captured.context) or EditMode.Session.world~=captured.world then
            why="You left this phase or map before it finished."
        end
        why=sentence(plainReason(why,context,done and true or nil) or "The group could not be made.")
        if done then why="Stopped after "..done..". "..why.." "..(tail or "Select them and Make a group again to finish.") end
        EditMode.Feedback.Warning(why)
    end
    local nextStep
    -- One step: check(records) judges its fresh read (and may name the reason it refuses),
    -- done(tx) follows its confirmation and partial(tx) counts what a step sent in parts changed
    -- before it stopped.
    local function send(targets,options,check,done,partial)
        marker.reason,marker.tail=nil,nil
        options.validate=function(snapshot)
            if not current() then return false end
            if check(snapshot and snapshot.records or {}) then return true end
            marker.reason=marker.reason or "An object changed or left its group. Select them again.";return false
        end
        local op,why=EditMode.ObjectEditing.Edit(targets,options,function(tx,status)
            if Inspector.groupRequest~=marker then return end
            if status=="confirmed" then barrier();groupsChanged();done(tx);return end
            if status=="applied" then barrier();return end
            if status=="unknown" and not tx.finished then
                barrier()
                if not marker.warned then marker.warned=true;EditMode.Feedback.Warning("Still waiting for the server to make the group.") end
                return
            end
            local sent=(tx.confirmedCount or 0)>0
            if partial and sent then partial(tx) end
            if status=="unknown" or sent then barrier();groupsChanged() end
            if status=="unknown" then stop("The server did not confirm the change. Check the objects in the world.");return end
            local reason=marker.reason or tx.reason
            if sent and type(reason)=="string" then reason=reason:gsub("^Only %d+ objects changed%. ","") end
            stop(reason,tx,marker.tail)
        end)
        if not op then stop(why) end
    end
    local function promote(g)
        local heir=g.heir
        send({targets={exactRef(heir)}},{action="GroupPromote"},function(records)
            return #records==1 and sameObject(records[1],heir) and leaderOf(records[1])==g.id
        end,function() marker.led=marker.led+1;nextStep() end)
    end
    -- The selected objects leaving their groups, across all of them in one edit (sent in parts past
    -- one request's limit). After a promotion its group's objects follow the new leader.
    local function remove()
        local list=plan.remove;local targets={}
        for i,item in ipairs(list) do targets[i]=exactRef(item.record) end
        send({targets=targets},{action="GroupRemove"},function(records)
            if #records~=#list then return false end
            for i,item in ipairs(list) do
                if not sameObject(records[i],item.record) or leaderOf(records[i])~=item.leader then return false end
            end
            return true
        end,function() marker.left=marker.left+#list;nextStep() end,
        function(tx) marker.left=marker.left+tx.confirmedCount end)
    end
    local function add()
        local targets={};for i,m in ipairs(members) do targets[i]={spawn=m.spawn,guid=m.guid} end
        local function join(baseline)
            send({targets=targets,baseline=baseline},{action="GroupAdd"},function(records)
                if #records~=#members then return false end
                for i,r in ipairs(records) do
                    if not groupRecord(members[i],r) then
                        -- A selected leader whose other loaded members all left still leads members that
                        -- are not loaded here.
                        local g=plan.alone[r.spawn]
                        if g and memberRecord(members[i],r) and leaderOf(r)==r.spawn then
                            marker.reason=nameOf(r,r.spawn).." still leads objects of its group that aren't loaded here."
                            marker.tail="Come closer to them, or select that whole group, and Make a group again."
                        end
                        return false
                    end
                    members[i].spawn,members[i].record=r.spawn,r
                end
                return true
            end,function(tx)
                release()
                local valid=#(tx.records or {})==#members
                for i,r in ipairs(tx.records or {}) do
                    if not members[i] or r.spawn~=members[i].spawn or tostring(r.groupLeader)~=leader.spawn then valid=false end
                end
                if not valid then EditMode.Feedback.Warning("The group readback differed. Refresh before editing.");return end
                EditMode.Feedback.Info("Made a group led by "..nameOf(leader.record,leader.spawn)..". Group creation cannot be undone.")
                -- The new group replaces the selection only while it still holds these objects.
                if sameObjects(captured) then
                    EditMode.GroupEditing.Select(true,leader.spawn,false,{replaceSelection=true,
                        valid=function() return sameObjects(captured) end})
                end
            end)
        end
        local W=EditMode.ObjectServiceWire
        if #members<=(W and W.MaxTargets or 256) then join();return end
        -- Past one request the members join as a set, checked against the records the editor holds,
        -- which the steps above changed: they are read again first.
        planRead(marker,{targets=targets},stop,function(snapshot) join(snapshot.records) end)
    end
    local steps={}
    for _,g in ipairs(plan.promote) do steps[#steps+1]=function() promote(g) end end
    if #plan.remove>0 then steps[#steps+1]=remove end
    local index=0
    nextStep=function()
        if Inspector.groupRequest~=marker then return end
        index=index+1
        local step=steps[index]
        if step then step() else add() end
    end
    nextStep()
end
-- Reads every member, then each group whose leader is selected for a member to lead it on, and asks
-- to confirm the plan. Nothing changes until the player accepts.
regroup=function(captured)
    local members=captured.members
    local marker={capture=captured,planning=true};Inspector.groupRequest=marker;EPSILON_EDIT_MODE_MULTIBUSY=1
    local function release()
        if Inspector.groupRequest==marker then Inspector.groupRequest=nil;EPSILON_EDIT_MODE_MULTIBUSY=0 end
    end
    local function stop(why)
        if Inspector.groupRequest~=marker then return end
        release();EditMode.Feedback.Warning(why)
    end
    local targets={};for i,m in ipairs(members) do targets[i]={spawn=m.spawn,guid=m.guid} end
    planRead(marker,{targets=targets,includeGroupSummary=true},stop,function(snapshot)
        local records=snapshot.records
        if #records~=#members or not Inspector.GroupSelectionCurrent(captured) then stop(changedSelection);return end
        local groups,byId,selected={},{},{}
        for i,r in ipairs(records) do
            if not memberRecord(members[i],r) then stop(changedSelection);return end
            members[i].spawn,members[i].record=r.spawn,r;selected[r.spawn]=true
            local id=leaderOf(r)
            if id then
                local g=byId[id]
                if not g then g={id=id,members={}};byId[id]=g;groups[#groups+1]=g end
                g.members[#g.members+1]=i
                if r.spawn==id then g.leader=i;g.leaderRecord=r end
                if type(r.groupCount)=="number" and r.groupCount>=1 then g.total=r.groupCount end
            end
        end
        if #groups==0 then release();single(captured,true);return end
        local function propose()
            local plan={promote={},remove={},alone={}}
            local leaving=0
            for _,g in ipairs(groups) do
                g.selected=#g.members;leaving=leaving+g.selected
                local expected=g.id
                if g.heir then
                    plan.promote[#plan.promote+1]=g;expected=g.heir.spawn
                elseif g.leader then
                    -- Every loaded member is selected. A leader selected alone, or one whose group the
                    -- server says is larger, still leads members that are not loaded here.
                    if g.selected==1 or (g.total and g.total>g.selected) then
                        stop(nameOf(g.leaderRecord,g.id).." leads a group whose other members aren't loaded here."
                            .." Come closer to them, or select that whole group.")
                        return
                    end
                    -- Its other members leave; the group ends with the last of them.
                    plan.alone[g.id]=g
                end
                for _,i in ipairs(g.members) do
                    if members[i].spawn~=g.id or g.heir then
                        plan.remove[#plan.remove+1]={record=members[i].record,leader=expected}
                    end
                end
            end
            local names={}
            for k,g in ipairs(groups) do if k<=2 then names[k]=describe(g) end end
            local list=names[1]
            if #groups==2 then list=names[1].." and "..names[2]
            elseif #groups>2 then list=names[1]..", "..names[2].." and "..(#groups-2).." more" end
            local first=members[1]
            local message="These "..#members.." objects become one group led by "..nameOf(first.record,first.spawn)..". "
                ..(leaving==#members and "All" or leaving).." of them leave "..(#groups==1 and "their group" or "their groups")
                .." first: "..list..". This can't be undone and clears Undo history."
            release()
            local prompt=EditMode.BarMenus and EditMode.BarMenus.Prompt
            if not prompt then EditMode.Feedback.Warning("The group could not be made.");return end
            prompt("Make a group",message,nil,function()
                if Inspector.groupRequest then EditMode.Feedback.Warning("Waiting for the group operation to finish.");return end
                if InCombatLockdown() then EditMode.Feedback.Warning("You can't group objects in combat.");return end
                if not Inspector.GroupSelectionCurrent(captured) then EditMode.Feedback.Warning(changedSelection);return end
                runRegroup(captured,plan)
            end,{acceptText="Make group"})
        end
        local index=0
        local function nextGroup()
            if Inspector.groupRequest~=marker then return end
            index=index+1
            local g=groups[index]
            if not g then return propose() end
            -- Only a group losing its selected leader is read: for a loaded member to lead it on.
            if not g.leader then return nextGroup() end
            planRead(marker,{group=g.id,includeGroupSummary=true},stop,function(group)
                local best,bestDistance
                for _,r in ipairs(group.records) do
                    if r.spawn and r.guid and not selected[r.spawn] and leaderOf(r)==g.id then
                        local d=distanceSquared(g.leaderRecord,r)
                        if not best or d<bestDistance then best,bestDistance=r,d end
                    end
                end
                g.heir=best
                nextGroup()
            end)
        end
        nextGroup()
    end)
    return true
end
function Inspector.MakeGroup()
    local captured,reason=Inspector.CaptureGroupSelection()
    local allowed,why=Inspector.CanGroup(captured)
    if not allowed or not Inspector.GroupSelectionCurrent(captured) then
        EditMode.Feedback.Warning(reason or why or "The selection changed. Try again.");return false
    end
    for _,m in ipairs(captured.members) do
        if leaderOf(m.record) then return regroup(captured) end
    end
    return single(captured)
end
local lifecycle=CreateFrame("Frame")
local whenAwake = EditMode.WhenAwake or function(fn) fn() end
whenAwake(function() lifecycle:RegisterEvent("PLAYER_LEAVING_WORLD") end)
lifecycle:SetScript("OnEvent",function()
    if Inspector.groupRequest then Inspector.groupRequest=nil;EPSILON_EDIT_MODE_MULTIBUSY=0 end
end)
