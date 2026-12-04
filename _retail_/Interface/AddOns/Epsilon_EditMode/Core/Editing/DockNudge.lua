local _, EditMode = ...
local Nudge = {}
EditMode.DockNudge = Nudge
local REPEAT_INTERVAL = EditMode.InputCollection.REPEAT_INTERVAL
local function freeRate(kind)
    local controls = EditMode.LiteControls
    local step = kind == "rotation" and controls.GetWheelTurn()
        or controls.GetWheelScale() - 1
    return step / REPEAT_INTERVAL
end
local function placementInput(gesture, rotation, scale, snapTurn)
    local ok, result = pcall(EpsilonEditMode_CursorPoseNudge, gesture.nativeWorld,
        gesture.owner and gesture.owner.generation or 0, gesture.preview or 0, rotation, scale, snapTurn or 0)
    return ok and result == 1
end
local definitions = {
    nudgeTurnLeft={kind="rotation",index=3,key="rz",sign=1,channel=0},
    nudgeTurnRight={kind="rotation",index=3,key="rz",sign=-1,channel=1},
    nudgeScaleDown={kind="scale",index=1,key="scale",sign=-1,channel=2},
    nudgeScaleUp={kind="scale",index=1,key="scale",sign=1,channel=3},
}
function Nudge.MultiReady()
    return type(EpsilonEditMode_SelectionNudgeHold)=="function"
end
-- A saved group turns and scales as one piece, about its gizmo's pivot. Runtimes without this
-- LAYOUTCAPS bit refuse its keys.
function Nudge.GroupReady()
    return type(EpsilonEditMode_NudgePoseHeldInput)=="function" and EditMode.LayoutsRuntime~=nil
        and EditMode.LayoutsRuntime.Has(2147483648)
end
local function selectedRotationAxis(state)
    local fn=EpsilonEditMode_RotationGizmoAxis
    if type(fn)~="function" or not state.target or state.target.isGroup and not Nudge.GroupReady()
        or state.tool~="rotate" or state.world~=true
        or not EditMode.LayoutsRuntime or EditMode.LayoutsRuntime.Behavior()~="select" then return end
    local ok,index,space=pcall(fn,EPSILON_EDIT_MODE_BRIDGEWORLD,state.target.generation)
    if not ok or type(index)~="number" or index<0 or index>2 or index%1~=0 or space~=0 and space~=1 then return end
    return {index=index,space=space}
end
local function native(gesture,op)
    local ok,result,why=pcall(EpsilonEditMode_SelectionNudgeHold,op,gesture.nativeWorld,gesture.revision,gesture.token,
        gesture.rotationAxis and "gizmoPose" or "pose",gesture.rotationAxis and gesture.rotationAxis.index or 2,
        gesture.rotation or 0,gesture.scale or 0)
    return ok and result==1,ok and why or "Selection changed."
end
local function unifiedEdge(gesture, id, down)
    local snapped=EditMode.db.liteSnap.enabled==true
    if EditMode.ModifierBindingDown("tempSnap") then snapped=not snapped end
    local fn=EpsilonEditMode_NudgePoseHeldInput
    if type(fn)~="function" then return false end
    local ok,result=pcall(fn,gesture.nativeWorld,gesture.owner.generation,
        id and definitions[id].channel or 4,down and 1 or 0,snapped and 1 or 0,
        EditMode.LiteControls.GetWheelTurn(),EditMode.LiteControls.GetWheelScale()-1,
        gesture.rotationAxis and gesture.rotationAxis.index or 3)
    return ok and result==1
end
local function resumes(gesture)
    local fn=EpsilonEditMode_CanResumeNudgeInput
    if type(fn)~="function" then return false end
    local ok,result=pcall(fn,gesture.nativeWorld,gesture.owner.generation)
    return ok and result==1
end
local function same(owner, target)
    return owner and target and owner.spawn == target.spawn and owner.context == target.context
        and owner.world == target.world and owner.generation == target.generation
        and EditMode.ObjectRecords.SameGuid(owner.guid, target.guid)
end
-- The same selection, which may have moved to the incarnation its last edit created: a hold
-- started while that edit was saving keeps going when the server recreates the object.
local function follows(owner, target)
    return owner and target and owner.spawn == target.spawn and owner.context == target.context
        and owner.world == target.world and owner.generation == target.generation
end
local function current(gesture)
    local state = EditMode.DockState.Snapshot()
    if gesture.rotationAxis then
        local axis=selectedRotationAxis(state)
        if not axis or axis.index~=gesture.rotationAxis.index or axis.space~=gesture.rotationAxis.space then return false,state end
    end
    if gesture.unified then
        return follows(gesture.owner,state.target) and state.world==true and state.open~=false
            and state.multiCount==gesture.count and not state.carrying and not state.placing
            and not InCombatLockdown() and not EditMode.IsKeyboardInputProtected()
            and (not state.holds or resumes(gesture)),state
    end
    if gesture.placement then
        local active = gesture.preview and state.placing and EPSILON_EDIT_MODE_PREVIEWACTIVE == 1
            and gesture.preview == tonumber(EPSILON_EDIT_MODE_PLACEBEGINSEQ)
            or not gesture.preview and state.carrying and same(gesture.owner, state.target)
        return active and gesture.nativeWorld == EPSILON_EDIT_MODE_BRIDGEWORLD
            and state.open ~= false and state.world == gesture.world
            and not InCombatLockdown() and not EditMode.IsKeyboardInputProtected(), state
    end
    if gesture.multi then
        local token=tonumber(EPSILON_EDIT_MODE_LAYOUTNUDGETOKEN) or 0
        return Nudge.MultiReady() and EditMode.Session and EditMode.Session.world==gesture.nativeWorld
            and (tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0)==gesture.revision
            and state.multiCount==gesture.count and state.open~=false and state.world==gesture.world
            and not state.carrying and not state.placing and not InCombatLockdown()
            and not EditMode.IsKeyboardInputProtected() and (token==0 or token==gesture.token)
            and not ((tonumber(EPSILON_EDIT_MODE_LAYOUTNUDGEACK) or 0)==gesture.token
                and (tonumber(EPSILON_EDIT_MODE_LAYOUTNUDGESTATUS) or 0)>=3), state
    end
    return same(gesture.owner, state.target) and state.record and not state.busy
        and state.open ~= false and state.world == gesture.world
        and state.multiCount < 2 and not state.carrying and not state.placing and not InCombatLockdown()
        and not EditMode.IsKeyboardInputProtected(), state
end
local function preview(gesture, pose)
    local raw = gesture.record.raw
    local fn = C_Epsilon and C_Epsilon.RotateObject
    if type(fn) ~= "function" or not raw or type(raw[22]) ~= "string" or type(raw[23]) ~= "string" then return end
    pcall(fn, raw[22], raw[23], pose.rx, pose.ry, pose.rz, pose.scale)
end
function Nudge.Cancel()
    local gesture = Nudge.active
    Nudge.active = nil
    if not gesture then return end
    if gesture.placement then return end
    if gesture.unified then unifiedEdge(gesture,nil,false);return end
    if gesture.multi then if Nudge.MultiReady() then native(gesture,"cancel") end;return end
    local session = EditMode.Session
    local record = session and session.observations[gesture.owner.spawn]
    -- Restore only this exact object in this exact context. A fresh authoritative
    -- observation wins over the preview's old base pose.
    if record and EditMode.ContextMatches(gesture.owner.context) and record.context == gesture.owner.context
        and EditMode.ObjectRecords.SameGuid(record.guid, gesture.owner.guid) then
        gesture.record = record
        preview(gesture, record)
    end
end
local function anyInput(gesture)
    return next(gesture.inputs) ~= nil
end
function Nudge.Step()
    local gesture = Nudge.active
    if not gesture then return false end
    if not current(gesture) then Nudge.Cancel(); return false end
    local now = GetTime()
    if gesture.unified then
        for id in pairs(gesture.inputs) do
            if not unifiedEdge(gesture,id,true) then Nudge.Cancel();return false end
        end
        if anyInput(gesture) then gesture.collection:Touch(now,true) end
        return true
    end
    local snap = EditMode.db.liteSnap
    local snapped = snap.enabled == true
    if EditMode.ModifierBindingDown("tempSnap") then snapped = not snapped end
    local rotation, scale, snapTurns = 0, 0, 0
    for id, input in pairs(gesture.inputs) do
        local definition = definitions[id]
        local elapsed = math.max(0, now - input.updated)
        input.updated = now
        local amount
        if snapped then
            local count = 0
            if input.snapped ~= true then
                input.elapsed, input.nextRepeat = 0, REPEAT_INTERVAL
                count = 1
            else
                input.elapsed = input.elapsed + elapsed
                if input.elapsed >= input.nextRepeat then
                    count = math.floor((input.elapsed - input.nextRepeat) / REPEAT_INTERVAL) + 1
                    input.nextRepeat = input.nextRepeat + count * REPEAT_INTERVAL
                end
            end
            if definition.kind == "rotation" then snapTurns = snapTurns + definition.sign * count end
            -- A snapped scale step is Precision's (Snap has no scale step of its own).
            amount = count * (definition.kind == "rotation" and snap.rotationStep
                or EditMode.LiteControls.GetScaleStep())
        else amount = freeRate(definition.kind) * elapsed end
        input.snapped = snapped
        if definition.kind == "rotation" then rotation = rotation + definition.sign * amount
        else scale = scale + definition.sign * amount end
    end
    if anyInput(gesture) then gesture.collection:Touch(now, true) end
    if snapTurns ~= 0 and gesture.pose then
        -- The native collector owns World/Local rings. This compatibility path
        -- turns a single object's yaw and follows the same directional notches.
        local step, origin = snap.rotationStep, tonumber(snap.gridRotationZ) or 0
        local before = gesture.record.rz + gesture.rotation
        local coordinate = (before - origin) / step
        local nearest = math.floor(coordinate + .5)
        if math.abs(coordinate - nearest) < 1e-6 then coordinate = nearest end
        local target = origin + (snapTurns > 0 and math.floor(coordinate) + snapTurns
            or math.ceil(coordinate) + snapTurns) * step
        rotation = target - before + rotation - snapTurns * step
    end
    gesture.rotation = gesture.rotation + rotation
    gesture.scale = gesture.scale + scale
    if gesture.scaleBase then
        local value=gesture.scaleBase+gesture.scale
        local clamped=math.max(.001,math.min(50,value))
        if clamped~=value then gesture.scale=clamped-gesture.scaleBase end
    end
    if gesture.placement then
        if (rotation ~= 0 or scale ~= 0) and not placementInput(gesture, rotation, scale, snapTurns * snap.rotationStep) then
            Nudge.Cancel(); return false
        end
    elseif gesture.multi then
        -- Also keep the native preview lease alive throughout the quiet window.
        local ok,why=native(gesture,"update")
        if not ok and why ~= "busy" then Nudge.Cancel(); return false end
    else
        gesture.pose.rz = (gesture.record.rz + gesture.rotation) % 360
        gesture.pose.scale = math.max(.001, math.min(50, gesture.record.scale + gesture.scale))
        -- Clamp the accumulator too, so reversing at the limit responds immediately.
        gesture.scale = gesture.pose.scale - gesture.record.scale
        if rotation ~= 0 or scale ~= 0 then preview(gesture, gesture.pose) end
    end
    gesture.value = gesture.pose and gesture.pose[gesture.definition.key] or gesture.rotation
    gesture.amount = gesture.definition.kind == "rotation" and gesture.rotation or gesture.scale
    return true
end
function Nudge.Begin(id)
    local definition = definitions[id]
    if not definition then return false end
    if Nudge.active then
        if Nudge.active.ending then return false end
        if not Nudge.Step() then return false end
        if Nudge.active.inputs[id] then return true end
    else
        local state = EditMode.DockState.Snapshot()
        local rotationAxis=selectedRotationAxis(state)
        if state.carrying or (state.placing and EPSILON_EDIT_MODE_PREVIEWACTIVE == 1) then
            if type(EpsilonEditMode_CursorPoseNudge) ~= "function" or InCombatLockdown()
                or EditMode.IsKeyboardInputProtected() then return false end
            local target = state.carrying and state.target
            local owner = target and {spawn=target.spawn,context=target.context,world=target.world,
                generation=target.generation,guid={unpack(target.guid)}}
            local preview = not state.carrying and tonumber(EPSILON_EDIT_MODE_PLACEBEGINSEQ)
            if state.carrying and not owner or not state.carrying and (not preview or preview == 0) then return false end
            Nudge.active = {placement=true, nativeWorld=EPSILON_EDIT_MODE_BRIDGEWORLD,
                owner=owner, preview=preview, world=state.world, rotation=0, scale=0,
                inputs={}, collection=EditMode.InputCollection.New()}
            if not placementInput(Nudge.active, 0, 0) then Nudge.active=nil; return false end
        elseif type(EpsilonEditMode_NudgePoseHeldInput)=="function" and state.world==true
            and state.target and (not state.target.isGroup or Nudge.GroupReady())
            and (not EditMode.LayoutsRuntime or EditMode.LayoutsRuntime.Behavior()=="select") then
            if InCombatLockdown() or EditMode.IsKeyboardInputProtected() then return false end
            local owner=state.target
            local gesture={unified=true,nativeWorld=EPSILON_EDIT_MODE_BRIDGEWORLD,count=state.multiCount,
                owner={spawn=owner.spawn,context=owner.context,world=owner.world,generation=owner.generation,
                    guid={unpack(owner.guid)}},rotationAxis=rotationAxis,inputs={},collection=EditMode.InputCollection.New()}
            if state.holds and not resumes(gesture) then return false end
            Nudge.active=gesture
        elseif state.multiCount > 1 or rotationAxis then
            -- The layout hold cannot start from edits still saving, so it waits for them.
            if not Nudge.MultiReady() or not EditMode.Session or state.busy or state.carrying or state.placing
                or InCombatLockdown() or EditMode.IsKeyboardInputProtected() then return false end
            Nudge.token=math.max(Nudge.token or 0,tonumber(EPSILON_EDIT_MODE_LAYOUTNUDGEACK) or 0,
                tonumber(EPSILON_EDIT_MODE_LAYOUTNUDGETOKEN) or 0)+1
            local gesture={multi=true,nativeWorld=EditMode.Session.world,
                revision=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0,token=Nudge.token,
                count=state.multiCount,world=state.world,rotationAxis=rotationAxis,rotation=0,scale=0,inputs={},
                scaleBase=rotationAxis and state.multiCount<2 and state.record and state.record.scale or nil,
                collection=EditMode.InputCollection.New()}
            local ok,why=native(gesture,"begin")
            if not ok then if EditMode.Feedback then EditMode.Feedback.Info(why) end;return false end
            Nudge.active=gesture
        else
            -- A rounded legacy record waits for the exact read it started.
            if not state.target or state.target.isGroup or not state.record or state.record.rounded or state.busy
                or state.carrying or state.placing or InCombatLockdown() or EditMode.IsKeyboardInputProtected() then return false end
            local pose={}
            for _, key in ipairs({"x","y","z","rx","ry","rz","scale"}) do
                local value = state.record[key]
                if type(value) ~= "number" or value ~= value or math.abs(value) > 1000000 then return false end
                pose[key]=value
            end
            local owner = state.target
            Nudge.active = {owner={spawn=owner.spawn, context=owner.context,world=owner.world,
                generation=owner.generation, guid={unpack(owner.guid)}},record=state.record,world=state.world,
                pose=pose,rotation=0,scale=0,inputs={},collection=EditMode.InputCollection.New()}
        end
    end
    local gesture=Nudge.active
    gesture.id,gesture.definition=id,definition
    gesture.inputs[id]={updated=GetTime()}
    gesture.collection:Touch(GetTime(),true)
    return Nudge.Step()
end
function Nudge.Finish(id)
    local gesture = Nudge.active
    if not gesture or not gesture.inputs[id] or gesture.ending then return false end
    if not Nudge.Step() then return false end
    if gesture.unified then unifiedEdge(gesture,id,false) end
    gesture.inputs[id]=nil
    gesture.collection:Touch(GetTime(),anyInput(gesture))
    return true
end
local function commit(gesture)
    if gesture.unified then
        -- The shared native collector owns the quiet window and one final commit.
        Nudge.active=nil
    elseif gesture.placement then
        -- Grab/placement owns the final server operation, including these offsets.
        Nudge.active = nil
    elseif gesture.multi then
        local ok,why=native(gesture,"end")
        if not ok and why=="busy" then gesture.ending=true;return end
        Nudge.active=nil
        if not ok and EditMode.Feedback then EditMode.Feedback.Info(why) end
    else
        local pose,owner = gesture.pose,gesture.owner
        local changed=false
        for _,key in ipairs({"rz","scale"}) do
            changed=changed or math.floor(pose[key]*10000+.5)~=math.floor(gesture.record[key]*10000+.5)
        end
        if not changed then Nudge.Cancel();return end
        local tool = gesture.scale ~= 0 and 3 or 2
        Nudge.active=nil
        -- Keep the final preview until the shared service takes over its display.
        local accepted=EditMode.LiteControls.SetPose(pose,owner,tool)
        if not accepted then Nudge.active=gesture;Nudge.Cancel() end
    end
end
function Nudge.Run(id, down)
    if down == false then return Nudge.Finish(id) end
    return Nudge.Begin(id)
end
function Nudge.Attach(button, id)
    button:SetScript("OnClick", nil)
    button:SetScript("OnMouseDown", function(_, mouse)
        if mouse == "LeftButton" and Nudge.Begin(id) then Nudge.active.inputs[id].mouse = true end
    end)
    button:SetScript("OnMouseUp", function(_, mouse) if mouse == "LeftButton" then Nudge.Finish(id) end end)
    button:SetScript("OnHide", Nudge.Cancel)
end
local driver = (EditMode.DriverFrame or CreateFrame)("Frame")
for _, definition in ipairs(EditMode.bindingDefinitions or {}) do
    if definitions[definition.id] or definition.id == "undo" or definition.id == "redo" then
        local id = definition.id
        local proxy = CreateFrame("Button", definition.button, UIParent)
        proxy:RegisterForClicks("AnyDown", "AnyUp")
        EditMode.SetProtectedBindingHandler(proxy, function(_, _, down)
            if not EditMode.IsEditMode() or InCombatLockdown() then return end
            if definitions[id] then Nudge.Run(id, down)
            elseif down ~= false then EditMode.DockState.Run(id) end
        end)
    end
end
local whenAwake = EditMode.WhenAwake or function(fn) fn() end
whenAwake(function()
    driver:RegisterEvent("PLAYER_REGEN_DISABLED")
    driver:RegisterEvent("PLAYER_LEAVING_WORLD")
end)
driver:SetScript("OnEvent", Nudge.Cancel)
driver:SetScript("OnUpdate", function()
    local gesture = Nudge.active
    if not gesture then return end
    if gesture.ending then
        if current(gesture) then commit(gesture) else Nudge.Cancel() end
        return
    end
    for id,input in pairs(gesture.inputs) do
        if input.mouse and not IsMouseButtonDown("LeftButton") then Nudge.Finish(id) end
    end
    if not Nudge.Step() then return end
    if gesture.collection:Ready(GetTime()) then commit(gesture) end
end)
