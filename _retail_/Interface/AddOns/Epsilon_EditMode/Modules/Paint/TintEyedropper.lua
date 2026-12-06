local _, E = ...
local P={}
E.TintEyedropper=P
local Tint,A,R=E.CustomizeController,E.DockAppearance,E.ObjectRecords
local function snapshot()
    local state=E.DockState.Snapshot()
    local target=state.target
    local selection=E.DockCustomize and E.DockCustomize.selection
    if selection then
        if not E.IsEditMode() or EPSILON_EDIT_MODE_TINTMODE~=1 or InCombatLockdown()
            or state.busy or state.placing or state.carrying or A.pending or A.batch
            or not A.SelectionCurrent(selection) or selection.world~=tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) then return end
        local first=selection.members[1]
        return {spawn=first.spawn,context=first.context,world=first.world,generation=first.generation,
            guid=first.guid,selection=selection}
    end
    if not E.IsEditMode() or EPSILON_EDIT_MODE_TINTMODE~=1 or InCombatLockdown()
        or not target or target.isGroup or state.multiCount>1 or state.busy or state.placing or state.carrying
        or A.pending or not target.guid or not E.ContextMatches(target.context)
        or target.world~=tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) then return end
    return target
end
local function report(text)
    A.status=text
    if E.Feedback then E.Feedback.Warning(text) end
end
local PROMPT="Click another object to copy its tint color. Escape cancels."
function P.Cancel()
    local pick=P.active
    P.active=nil
    if pick and pick.query then pick.query.cancelled=true end
    -- The prompt goes with the pick; any other status (a refusal or a result) stays.
    if pick and A.status==PROMPT then A.status=nil end
end
local function current(pick)
    local target=snapshot()
    return P.active==pick and target and target.selection==pick.selection and target.spawn==pick.spawn and target.world==pick.world
        and target.context==pick.context and target.generation==pick.generation
        and R.SameGuid(target.guid,pick.guid) and Tint.mode==pick.mode
        and Tint.r==pick.r and Tint.g==pick.g and Tint.b==pick.b and Tint.s==pick.s and Tint.t==pick.t
        and EPSILON_EDIT_MODE_EYEDROP==1
end
function P.Begin(request)
    P.Cancel()
    if not E.ObjectEditing or not E.ObjectEditing.Ready() then
        report("Picking a tint isn't available on this realm right now.");return false
    end
    local target=snapshot()
    if not target then return false end
    P.active={request=request,spawn=target.spawn,context=target.context,world=target.world,selection=target.selection,
        generation=target.generation,guid={unpack(target.guid)},mode=Tint.mode,
        r=Tint.r,g=Tint.g,b=Tint.b,s=Tint.s,t=Tint.t}
    A.status=PROMPT
    return true
end
function P.Tick()
    if P.active and not current(P.active) then Tint.SetEyedropper(false) end
end
function P.Receive(request,world,words)
    local pick=P.active
    if not pick or pick.request~=request or pick.world~=world or pick.query or not current(pick) then return end
    local guid={}
    for i=1,4 do
        local value=tonumber(words and words[i])
        if not value or value~=value or value<0 or value>=4294967296 or value~=math.floor(value) then return end
        guid[i]=value
    end
    if guid[1]==0 and guid[2]==0 and guid[3]==0 and guid[4]==0 then return end
    if not pick.selection and R.SameGuid(guid,pick.guid) then report("Pick another object to copy its tint.");return end
    A.status="Reading the object's tint..."
    local pending={}
    pick.pending=pending
    pick.query=pending
    local query=E.ObjectEditing.Query({targets={{guid=guid}}},function(result,status)
        if not current(pick) or pick.pending~=pending then return end
        pick.query=nil;pick.pending=nil
        local record=status=="confirmed" and result and #result.records==1 and result.records[1]
        if not record or record.context~=pick.context or not R.SameGuid(guid,record.guid) then
            report("Couldn't read that object's tint. Click an object to try again.");return
        end
        local appearance=A.Read(record)
        if not appearance then report("That object's tint could not be read.");return end
        if appearance.mode==0 then
            report(appearance.spell>0 and "That object has a spell effect and no tint to copy."
                or "That object has no tint to copy.");return
        end
        -- Keep the destination's mode, saturation and transparency, as in the design.
        Tint.SetEyedropper(false)
        A.status=nil
        Tint.SetRGB(appearance.color[1],appearance.color[2],appearance.color[3],false)
        Tint.ServerCommit()
    end)
    -- A cached transport may answer synchronously; never resurrect a completed read.
    if pick.query==pending then pick.query=query end
end
