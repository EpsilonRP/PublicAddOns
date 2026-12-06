local _, E = ...
local Snap = {}
E.LayoutsSnapping = Snap
local axes, PREFIX = {"X", "Y", "Z"}, "EPSILON_EDIT_MODE_"
local function number(value)
    value=tonumber(value)
    if value and value==value and math.abs(value)<math.huge then return value end
end
local function preferences() return E.db and E.db.liteSnap end
local function combat() return type(InCombatLockdown)=="function" and InCombatLockdown() end
local function capability(bit)
    return math.floor((tonumber(_G[PREFIX.."LAYOUTCAPS"]) or 0)/bit)%2==1
end
local function copy(values) return {values[1],values[2],values[3]} end
-- Exactly three values: anything else the table held goes, as with a new table.
local function fill(values,a,b,c)
    for key in pairs(values) do if key~=1 and key~=2 and key~=3 then values[key]=nil end end
    values[1],values[2],values[3]=a,b,c
end
local function format(value) return ("%.4f"):format(value):gsub("0+$",""):gsub("%.$","") end

-- Keep both old profile records readable, but let them reference the one step set.
function Snap.Migrate(s)
    if type(s)~="table" then return end
    if not s.layoutsSnapSchema then
        local active=s.snapType==0 and s.incremental or s.grid
        local values=type(active)=="table" and active.step or s.step
        if type(values)~="table" then values={1,1,1} end
        s.step={}
        for i=1,3 do s.step[i]=math.min(50000,math.max(0,number(values[i]) or 1)) end
        local linked=s.mode==2 or type(active)=="table" and active.mode==2
        s.stepLink={not not linked,not not linked,not not linked}
        s.layoutsSnapSchema=1
    end
    s.step=type(s.step)=="table" and s.step or {1,1,1}
    s.stepLink=type(s.stepLink)=="table" and s.stepLink or {}
    for i=1,3 do
        s.step[i]=math.min(50000,math.max(0,number(s.step[i]) or 1))
        s.stepLink[i]=s.stepLink[i]==true
    end
    if s.layoutsSnapSchema~=2 then
        local linked=s.stepLink[1] or s.stepLink[2] or s.stepLink[3]
        s.stepMode=linked and "dynamic" or "uniform"
        s.stepScale=1
        s.uniformStep=linked and 1 or s.step[1]
        s.layoutsSnapSchema=2
    end
    s.stepMode=s.stepMode=="dynamic" and "dynamic" or "uniform"
    if s.stepScale~=.25 and s.stepScale~=.5 and s.stepScale~=1 then s.stepScale=1 end
    s.uniformStep=math.min(50000,math.max(0,number(s.uniformStep) or 1))
    -- Static (saved as "uniform") keeps its one step and, apart from it, a step for each axis.
    s.staticPerAxis=s.staticPerAxis==true
    if type(s.staticSteps)~="table" then s.staticSteps={} end
    for i=1,3 do s.staticSteps[i]=math.min(50000,math.max(0,number(s.staticSteps[i]) or s.uniformStep)) end
    -- The 0.1 s driver and every snapshot migrate. Fill the saved tables in place (the same
    -- three values a fresh table held) instead of replacing them each time.
    local linked=s.stepMode=="dynamic"
    fill(s.stepLink,linked,linked,linked)
    if not linked then
        local steps=s.staticSteps
        if s.staticPerAxis then fill(s.step,steps[1],steps[2],steps[3]) else fill(s.step,s.uniformStep,s.uniformStep,s.uniformStep) end
    end
    s.mode=3
    s.incremental=type(s.incremental)=="table" and s.incremental or {}
    s.grid=type(s.grid)=="table" and s.grid or {}
    s.incremental.mode,s.grid.mode=3,3
    s.incremental.step,s.grid.step=s.step,s.step
    return s
end

-- While placing from the Catalogue, Dynamic steps measure the object being placed (native), not
-- the selection.
function Snap.PlacementGeometry()
    local state=number(_G[PREFIX.."PLACEDIMSTATE"])
    if state==1 then return nil,"Measuring the placed object: the last steps stay.","placement-pending" end
    if state~=2 then return end
    local result={}
    for i,axis in ipairs(axes) do
        result[i]=number(_G[PREFIX.."PLACEDIM"..axis])
        if not result[i] or result[i]<0 or result[i]>50000 then return nil,"Measuring the placed object: the last steps stay.","placement-pending" end
    end
    return result,nil,"placement"
end

function Snap.Geometry()
    local placed,placedReason,placedSource=Snap.PlacementGeometry()
    if placedSource then return placed,placedReason,placedSource end
    local target=E.LiteActions and E.LiteActions.Target()
    if not target or not target.generation or (E.ContextMatches and not E.ContextMatches(target.context)) then
        return nil,"Nothing selected: the last steps stay.","empty"
    end
    local world,space,roster=number(_G[PREFIX.."BRIDGEWORLD"]),number(_G[PREFIX.."SPACE"]),number(_G[PREFIX.."MULTIREVISION"])
    local ready=world and space and roster and (not target.world or number(target.world)==world) and tonumber(_G[PREFIX.."LITESELVALID"])==1
        and number(_G[PREFIX.."LITESELGEN"])==number(target.generation)
        and number(_G[PREFIX.."LITESELWORLD"])==number(_G[PREFIX.."BRIDGEWORLD"])
        and number(_G[PREFIX.."LITESELSPACE"])==number(_G[PREFIX.."SPACE"])
        and number(_G[PREFIX.."LITESELROSTER"])==number(_G[PREFIX.."MULTIREVISION"])
    local result={}
    for i,axis in ipairs(axes) do
        result[i]=number(_G[PREFIX.."LITESELDIM"..axis])
        if not result[i] or result[i]<0 or result[i]>50000 then ready=false end
    end
    if ready then return result,nil,"selection" end
    return nil,"Measuring size: the last steps stay.","pending"
end

function Snap.UpdateLinkedSteps(s)
    -- Every snap setter publishes through here (LiteControls.Publish) or publish(): drop a
    -- snapshot the current refresh shares, so it is read again.
    Snap.shared=nil
    s=Snap.Migrate(s or preferences())
    if not s then return false end
    local dimensions=Snap.Geometry()
    local mask,changed=0,false
    for i,axis in ipairs(axes) do
        if s.stepLink[i] then
            mask=mask+2^(i-1)
            if dimensions and s.step[i]~=dimensions[i]*s.stepScale then s.step[i]=dimensions[i]*s.stepScale;changed=true end
        end
        _G[PREFIX.."LITESTEP"..axis]=s.step[i]
    end
    local useMask=capability(64) and (s.stepScale==1 or capability(2048))
    _G[PREFIX.."LITESTEPLINK"]=useMask and mask or 0
    _G[PREFIX.."LITESTEPLINKSCALE"]=s.stepScale
    s.incremental.step,s.grid.step=s.step,s.step
    return changed
end
local function publish()
    Snap.shared=nil
    local controls=E.LiteControls
    if controls and controls.Publish then controls.Publish() end
    if E.DockSettings then E.DockSettings.Refresh() end
    if Snap.frame and Snap.frame:IsShown() then E.DockSkin.Refresh(Snap.frame) end
end
function Snap.SetEnabled(value)
    local s=preferences();if not s or combat() then return false end
    s.enabled=not not value;publish();return true
end
function Snap.SetStep(axis,value)
    local index=type(axis)=="number" and axis or ({X=1,Y=2,Z=3})[axis]
    if not index or not axes[index] or combat() then return false end
    local result=E.LiteControls.SetNumber("step",index,value)
    if result then publish() end
    return result
end
function Snap.SetAllSteps(value)
    if combat() then return false end
    local result=E.LiteControls.SetMoveStep(value)
    if result then publish() end
    return result
end
function Snap.SetMode(mode)
    if combat() or (mode~="dynamic" and mode~="uniform") then return false end
    local s=Snap.Migrate(preferences());if not s then return false end
    s.stepMode=mode;Snap.UpdateLinkedSteps(s);publish();return true
end
-- Static is one step on every axis or a step for each axis; each keeps its own values.
function Snap.SetPerAxis(value)
    if combat() then return false end
    local s=Snap.Migrate(preferences());if not s then return false end
    value=not not value
    local steps=s.staticSteps
    -- Three equal steps are still one step, so the first split starts from the current one.
    if value and not s.staticPerAxis and steps[1]==steps[2] and steps[2]==steps[3] then
        for i=1,3 do steps[i]=s.uniformStep end
    end
    s.stepMode,s.staticPerAxis="uniform",value
    Snap.UpdateLinkedSteps(s);publish();return true
end
function Snap.ResetSteps()
    if combat() then return false end
    local s=Snap.Migrate(preferences());if not s then return false end
    s.staticSteps={1,1,1}
    return Snap.SetAllSteps(1)
end
function Snap.SetScale(value)
    value=number(value)
    if combat() or (value~=.25 and value~=.5 and value~=1) then return false end
    local s=Snap.Migrate(preferences());if not s then return false end
    s.stepScale=value;Snap.UpdateLinkedSteps(s);publish();return true
end
function Snap.StepScale(direction)
    local s=Snap.Migrate(preferences());direction=number(direction)
    if not s or not direction or direction==0 then return false end
    local values={.25,.5,1};local index=s.stepScale==.25 and 1 or s.stepScale==.5 and 2 or 3
    return Snap.SetScale(values[math.max(1,math.min(3,index+(direction>0 and 1 or -1)))])
end
-- Compatibility entry points now keep the single Dynamic/Static choice coherent.
function Snap.SetLinked(axis,value)
    if not axes[type(axis)=="number" and axis or ({X=1,Y=2,Z=3})[axis]] then return false end
    return Snap.SetMode(value and "dynamic" or "uniform")
end
function Snap.LinkAll(value)
    local s=Snap.Migrate(preferences());if not s then return false end
    if value==nil then value=s.stepMode~="dynamic" end
    return Snap.SetMode(value and "dynamic" or "uniform")
end
function Snap.GridShow()
    local d=E.DockConfig.Find("gridDrag")
    if d.get()~=true and d.get()~=1 then return "off" end
    return preferences().gridAlwaysOn and "always" or "snapping"
end
function Snap.SetGridShow(value)
    if combat() or (value~="off" and value~="snapping" and value~="always") then return false end
    E.DockConfig.Set(E.DockConfig.Find("gridDrag"),value~="off")
    E.DockConfig.Set(E.DockConfig.Find("gridAlwaysOn"),value=="always")
    publish();return true
end
function Snap.GridProjection()
    return preferences().gridProjection=="plane" and "plane" or "surface"
end
function Snap.SetGridProjection(value)
    if combat() or (value~="surface" and value~="plane") then return false end
    preferences().gridProjection=value;publish();return true
end
-- Height while placing from the Catalogue or carrying with Grab, with Snap on (runtime capability
-- 2097152). Grid: the grid sets the height as well. Surface: the object rests on the surface under
-- it and the grid lines it up only across.
function Snap.PlacementHeight()
    local s=preferences()
    return s and s.placementHeight=="surface" and "surface" or "grid"
end
function Snap.SetPlacementHeight(value)
    if combat() or (value~="grid" and value~="surface") then return false end
    local s=preferences();if not s then return false end
    s.placementHeight=value;publish();return true
end
-- Each Move and Height button explains its own choice when hovered.
local CHOICE_TEXT={
    moveMode={
        dynamic="With Snap on, moves go in steps of the selection's own size on each axis (or 0.25× or 0.5× of it), "..
            "so objects line up edge to edge. While you place from the Catalogue, the steps follow the object you're placing.",
        uniform="With Snap on, moves go in steps of a distance you set in yards: one step on every axis, "..
            "or a separate X, Y and Z step. A step of 0 moves smoothly."},
    placementHeight={
        grid="While you place from the Catalogue or carry with Grab with Snap on, the grid sets the height too, "..
            "even if that lifts the object off the ground or sinks it in.",
        surface="While you place from the Catalogue or carry with Grab with Snap on, the object rests on the surface "..
            "under it. The grid still lines it up across."}}
function Snap.ChoiceText(id,value)
    return CHOICE_TEXT[id] and CHOICE_TEXT[id][value]
end
function Snap.SurfaceStatusText()
    if Snap.GridProjection()=="plane" then return "Plane follows the selection's height." end
    local status=tonumber(EPSILON_EDIT_MODE_GRIDSURFACESTATUS)
    if status==nil and E.RuntimeMissingText() then return E.RUNTIME_MISSING end
    if status==1 then return "Surface follows floors, walls and objects." end
    if status==2 or status==9 then return "Surface grid unavailable in this view." end
    if status==4 then return "Surface grid unavailable with these graphics settings." end
    if status==7 or status==8 then return "Surface grid isn't available right now." end
    return "Surface grid is waiting for the current view."
end
function Snap.NudgeStep(axis,direction)
    local s=Snap.Snapshot();if not s then return false end
    direction=number(direction);if not direction or direction==0 then return false end
    local function nextValue(value)
        return math.max(0,math.min(50000,value+(direction>0 and 1 or -1)*(math.abs(value)<10 and .5 or 1)))
    end
    if axis then return Snap.SetStep(axis,nextValue(s.steps[axis])) end
    return Snap.SetAllSteps(nextValue(s.steps[1]))
end
function Snap.SetGridMode(value)
    if combat() or (value~=0 and value~=1) then return false end
    E.LiteControls.SetSnapType(value);publish();return true
end
function Snap.ReadPivot(target)
    if not target then return end
    local world,space,roster=number(_G[PREFIX.."BRIDGEWORLD"]),number(_G[PREFIX.."SPACE"]),number(_G[PREFIX.."MULTIREVISION"])
    if not world or not space or not roster or tonumber(_G[PREFIX.."LITEPIVOTVALID"])~=1
        or number(_G[PREFIX.."LITEPIVOTGEN"])~=number(target.generation)
        or number(_G[PREFIX.."LITEPIVOTWORLD"])~=world
        or target.world and number(target.world)~=world
        or number(_G[PREFIX.."LITEPIVOTSPACE"])~=space
        or number(_G[PREFIX.."LITEPIVOTROSTER"])~=roster then return end
    local sample={}
    for _,axis in ipairs(axes) do
        local value=number(_G[PREFIX.."LITEPIVOT"..axis])
        local rotation=number(_G[PREFIX.."LITEPIVOTROT"..axis])
        if not value or not rotation then return end
        sample[axis:lower()]=value;sample["r"..axis:lower()]=rotation
    end
    return sample
end
function Snap.SampleSelection()
    if combat() then return false end
    local result=E.LiteControls.AlignmentFromSelected()
    if result then publish() end
    return result
end
-- T while placing or carrying with Snap on lines the object up with another one (capability
-- 1048576). A Fixed grid takes that object as its sample, as Set from selection does; an
-- Incremental grid lines up with it in the runtime. The first sequence seen is only remembered,
-- so a reload never applies an old sample.
local alignSeen
local function alignedName(guid)
    local session=E.Session
    for spawn,record in pairs(session and session.observations or {}) do
        if E.ObjectRecords.SameGuid(record.guid,guid) then return record.name or ("Object "..tostring(spawn)) end
    end
    return "Object"
end
function Snap.PumpPlacementAlign()
    if not capability(1048576) then return end
    local seq=number(_G[PREFIX.."PLACEALIGNSEQ"]) or 0
    if alignSeen==nil or seq==alignSeen then alignSeen=seq;return end
    alignSeen=seq
    local s,controls=preferences(),E.LiteControls
    if not s or s.snapType~=1 or combat() or not (controls and controls.ApplyAlignmentSample) then return end
    local world=number(_G[PREFIX.."BRIDGEWORLD"])
    if not world or number(_G[PREFIX.."PLACEALIGNWORLD"])~=world then return end
    local x,y,z=number(_G[PREFIX.."PLACEALIGNX"]),number(_G[PREFIX.."PLACEALIGNY"]),number(_G[PREFIX.."PLACEALIGNZ"])
    local rx,ry,rz=number(_G[PREFIX.."PLACEALIGNRX"]),number(_G[PREFIX.."PLACEALIGNRY"]),number(_G[PREFIX.."PLACEALIGNRZ"])
    if not (x and y and z and rx and ry and rz) then return end
    local guid={number(_G[PREFIX.."PLACEALIGN_GUID_LOW_LO"]),number(_G[PREFIX.."PLACEALIGN_GUID_LOW_HI"]),
        number(_G[PREFIX.."PLACEALIGN_GUID_HIGH_LO"]),number(_G[PREFIX.."PLACEALIGN_GUID_HIGH_HI"])}
    if controls.ApplyAlignmentSample(x,y,z,rx,ry,rz,alignedName(guid)) then publish() end
end
function Snap.SampleText()
    local s=preferences() or {}
    local name=s.positionAnchorName
    if type(name)=="string" and name~="" then
        return "Last sample: "..name..(s.positionAnchorEdited and ", then edited" or "")
    end
    local changed=s.positionAnchorEdited
    for i=1,3 do
        changed=changed or (s.positionAnchor and tonumber(s.positionAnchor[i]) or 0)~=0
            or (tonumber(s["gridRotation"..axes[i]]) or 0)~=0
    end
    return changed and "Position and rotation entered by hand" or "At the world origin"
end
-- A bar refresh reads the snapshot for the bar, its hints and its field getters. While it
-- shares (BeginShare to EndShare, within one frame) they get one snapshot; any setter drops
-- it. A share left by an aborted refresh ends with its frame. Readers treat a snapshot as
-- read-only.
local function clock() return type(GetTime)=="function" and GetTime() or 0 end
function Snap.BeginShare() Snap.sharing,Snap.shared=clock(),nil end
function Snap.EndShare() Snap.sharing,Snap.shared=nil,nil end
function Snap.Snapshot()
    local sharing=Snap.sharing~=nil and Snap.sharing==clock()
    if sharing and Snap.shared then return Snap.shared end
    local s=Snap.Migrate(preferences());if not s then return end
    Snap.UpdateLinkedSteps(s)
    local dimensions,reason,source=Snap.Geometry()
    local perAxis=s.stepMode=="uniform" and s.staticPerAxis
    local snapshot={enabled=s.enabled,mode=s.stepMode,scale=s.stepScale,steps=copy(s.step),
        links=copy(s.stepLink),ready=dimensions~=nil,unavailableReason=reason,geometrySource=source,
        snapType=s.snapType,sampleText=Snap.SampleText(),uniform=s.stepMode=="uniform",perAxis=perAxis,
        stepsText=format(s.step[1]).." · "..format(s.step[2]).." · "..format(s.step[3]),
        chipText=s.stepMode=="dynamic" and "Dynamic" or perAxis and "Per axis" or format(s.uniformStep)}
    if sharing then Snap.shared=snapshot end
    return snapshot
end

-- The same geometry drives the plane artwork and pointer tests (270 x 190).
local planeDefs={
    {name="XZ",axis="Y",a=1,b=3,title="Wall (XZ)"},
    {name="YZ",axis="X",a=2,b=3,title="Wall (YZ)"},
    {name="XY",axis="Z",a=1,b=2,title="Ground (XY)"},
}
local function planePoint(plane,u,v)
    local xyz={0,0,0};xyz[plane.a]=u;xyz[plane.b]=v
    return 135+(xyz[1]-xyz[2])*.866*76,99+(xyz[1]+xyz[2])*.5*76-xyz[3]*76
end
for _,plane in ipairs(planeDefs) do
    plane.quad={}
    for _,uv in ipairs({{0,0},{1,0},{1,1},{0,1}}) do
        local x,y=planePoint(plane,uv[1],uv[2]);plane.quad[#plane.quad+1]={x,y}
    end
end
function Snap.PlaneAt(x,y)
    if not number(x) or not number(y) then return end
    -- Ground wins at shared edges, matching its place on top of the walls.
    for i=3,1,-1 do
        local q=planeDefs[i].quad;local positive,negative=false,false
        for j=1,4 do
            local a,b=q[j],q[j%4+1]
            local cross=(b[1]-a[1])*(y-a[2])-(b[2]-a[2])*(x-a[1])
            positive=positive or cross>1e-6;negative=negative or cross< -1e-6
        end
        if not (positive and negative) then return planeDefs[i],i end
    end
end
function Snap.ClickPlane(x,y)
    local plane=Snap.PlaneAt(x,y)
    if not plane or combat() then return false end
    local result=E.DockConfig.Set(E.DockConfig.Find("gridPlanes"),plane.axis)
    if result then publish() end
    return result
end
local function text(parent,value,x,y,size,width,role)
    local label=E.DockSkin.Text(parent,value,x,y,size or 11,width,role or "soft")
    label:SetFont("Fonts\\FRIZQT__.TTF",size or 11,"")
    label:SetTextColor(.937,.898,.812)
    if role=="muted" then label:SetTextColor(.663,.616,.518)
    elseif role=="faint" then label:SetTextColor(.490,.439,.353) end
    return label
end
-- A wrapping line under a control. The client reports only the lines a label's current height
-- holds, so new text is measured with room to wrap, then the label keeps the measured height.
-- The UI scale changes where lines break, so a new scale measures again.
local function fit(label,value)
    local scale=UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale() or 1
    if label.fitted~=value or label.fittedScale~=scale then
        label:SetText(value);label:SetHeight(200)
        local measured=label:GetStringHeight() or 0
        label:SetHeight(math.max(12,math.ceil(measured)))
        -- Measure again next time when the client could not lay the text out yet.
        label.fitted,label.fittedScale=measured>0 and value or nil,scale
    end
    return label:GetHeight()
end
local function note(parent,x,y,width,role)
    local label=text(parent,"",x,y,10,width,role)
    label:SetWordWrap(true);label:SetJustifyV("TOP")
    return label
end
-- Segments, quick values and buttons share one face, from the design's baked segment art.
-- Its hover member lost the rim when it was baked, so hover brightens the plain face instead.
-- Joined parts leave the plain face to their group, keep its rounded caps for the group's
-- ends, and divide with a rule.
local GOLD={1,.82,0}
local LABELS={segment={.812,.769,.671},preset={.902,.863,.776},button={.937,.898,.812}}
local HOVER={segment={1,1,1},preset={1,1,1},button={1,.953,.839}}
local function slices(owner,layer,sublevel)
    local pieces={}
    for i=1,3 do pieces[i]=owner:CreateTexture(nil,layer,nil,sublevel) end
    return pieces
end
local function paint(owner,pieces,name,first,last)
    local art=E.LayoutsArt;local r=name and art and art.members[name] or nil
    for i,t in ipairs(pieces) do t:SetShown(r~=nil and (i==2 or i==1 and first or i==3 and last)) end
    if not r then return end
    local w,h=owner:GetWidth(),owner:GetHeight()
    local cap=math.min(r[4]/2,w/2)
    local left,right=first and cap or 0,last and cap or 0
    pieces[1]:ClearAllPoints();pieces[1]:SetPoint("TOPLEFT");pieces[1]:SetSize(cap,h);art.Set(pieces[1],name,0,cap)
    pieces[3]:ClearAllPoints();pieces[3]:SetPoint("TOPRIGHT");pieces[3]:SetSize(cap,h);art.Set(pieces[3],name,r[3]-cap,r[3])
    pieces[2]:ClearAllPoints();pieces[2]:SetPoint("TOPLEFT",left,0);pieces[2]:SetSize(math.max(1,w-left-right),h)
    art.Set(pieces[2],name,cap,r[3]-cap)
end
local function polish(b,kind,first,last,grouped)
    if not b.layoutsSurface then return b end
    for _,t in ipairs(b.layoutsSurface) do t:Hide() end
    b.face=slices(b,"BACKGROUND",1);b.lit=slices(b,"BORDER",-1)
    for _,t in ipairs(b.lit) do t:SetBlendMode("ADD");t:SetAlpha(kind=="button" and .8 or .5) end
    if kind=="preset" then
        b.tint=b:CreateTexture(nil,"BACKGROUND",nil,2);b.tint:SetColorTexture(1,.82,0,.18)
        b.tint:SetPoint("TOPLEFT",first and 2 or 0,-1);b.tint:SetPoint("BOTTOMRIGHT",last and -2 or 0,1)
    end
    if grouped and not last then
        local rule=b:CreateTexture(nil,"BORDER");rule:SetColorTexture(.84,.70,.38,kind=="preset" and .3 or .25)
        rule:SetWidth(1);rule:SetPoint("TOPRIGHT",0,-1);rule:SetPoint("BOTTOMRIGHT",0,1)
    end
    function b:RefreshSurface()
        local enabled=self:IsEnabled();local on=self.layoutsSelected or self.layoutsOpen
        -- Both 0.1 s refreshes ask; repaint only when a state, the size or the art changed.
        local art,w,h=E.LayoutsArt,self:GetWidth(),self:GetHeight()
        local painted=self.segmentPainted
        if painted and painted.enabled==enabled and painted.selected==self.layoutsSelected and painted.open==self.layoutsOpen
            and painted.down==self.layoutsDown and painted.hover==self.layoutsHover and painted.w==w and painted.h==h
            and painted.art==art and painted.texture==(art and art.texture) then return end
        painted=painted or {};self.segmentPainted=painted
        painted.enabled,painted.selected,painted.open,painted.down,painted.hover=enabled,self.layoutsSelected,self.layoutsOpen,self.layoutsDown,self.layoutsHover
        painted.w,painted.h,painted.art,painted.texture=w,h,art,art and art.texture
        local down=enabled and self.layoutsDown;local hover=enabled and self.layoutsHover and not down
        local state=on and kind~="preset" and "selected" or down and "pressed" or not grouped and "default"
        paint(self,self.face,state and "segment-"..state,first,last)
        paint(self,self.lit,hover and "segment-default",first,last)
        if self.tint then self.tint:SetShown(on and true or false) end
        local color=on and GOLD or hover and HOVER[kind] or LABELS[kind]
        self.Label:SetTextColor(color[1],color[2],color[3])
        self.Label:ClearAllPoints();self.Label:SetPoint("CENTER",0,down and -1 or 0)
        self:SetAlpha(enabled and 1 or .4)
    end
    b:RefreshSurface()
    return b
end
-- One group frame draws the plain face; its parts are buttons over it.
local function joined(group,x,y,height,kind,items,callback)
    local container=CreateFrame("Frame",nil,group);container:SetPoint("TOPLEFT",x,y);container.widgets={}
    local width=0;for _,item in ipairs(items) do width=width+item[2] end
    container:SetSize(width,height)
    paint(container,slices(container,"BACKGROUND",0),"segment-default",true,true)
    container.Refresh=function() E.DockSkin.Refresh(container) end
    group.widgets[#group.widgets+1]=container
    local buttons,bx={},0
    for i,item in ipairs(items) do
        local b=E.DockSettings.ActionButton(container,item[1],bx,0,item[2],height,function() callback(i) end,"segment")
        buttons[i]=polish(b,kind,i==1,i==#items,true);bx=bx+item[2]
    end
    return buttons,container
end

-- "on every axis" and "for each axis" are muted words that open a two-line menu. It sits
-- above the Snapping popover and the Settings window, so choosing closes neither.
local wordMenu
-- Every way out (a choice, Escape, a click elsewhere, the words hiding) closes through here.
local function closeWords()
    local menu=wordMenu;if not menu then return false end
    local owner,shown=menu.anchor,menu:IsShown()
    menu.anchor=nil;menu:Hide()
    if owner then owner.open=false;owner.Refresh() end
    return shown and true or false
end
Snap.CloseWords=closeWords
local function openWords(anchor)
    local menu=wordMenu
    -- Edit Mode's layer is hidden outside Edit Mode, where the Gizmo Dial's panels can be open.
    local layer=E.LayoutFrames and E.LayoutFrames.Ensure()
    local host=layer and layer:IsShown() and layer or UIParent
    if not menu then
        menu=CreateFrame("Frame",nil,host);wordMenu=menu;Snap.wordMenu=menu
        menu:SetSize(140,52);menu:SetFrameStrata("FULLSCREEN_DIALOG");menu:SetClampedToScreen(true);menu:EnableMouse(true)
        menu.widgets={};menu.rows={}
        if E.BarChips.Panel then E.BarChips.Panel(menu) end
        for i,item in ipairs({{false,"on every axis"},{true,"for each axis"}}) do
            local row=E.BarChips.Button(menu,item[2],4,-4-(i-1)*22,132,function() closeWords();Snap.SetPerAxis(item[1]) end,
                {height=22,kind="row",fontSize=10.5,padding=8})
            row.value=item[1]
            row.Refresh=function()
                local on=(Snap.Snapshot() or {}).perAxis==item[1]
                row.Label:SetTextColor(on and 1 or .902,on and .82 or .863,on and 0 or .776)
            end
            menu.rows[i]=row
        end
        menu:RegisterEvent("GLOBAL_MOUSE_DOWN")
        menu:SetScript("OnEvent",function(self)
            if self:IsShown() and not MouseIsOver(self) and not (self.anchor and MouseIsOver(self.anchor)) then closeWords() end
        end)
        -- Hidden with Edit Mode's own layer: let go of the words as well.
        menu:SetScript("OnHide",function(self) if self.anchor then closeWords() end end)
        menu:Hide()
    end
    local reopen=menu.anchor~=anchor
    closeWords()
    if not reopen then return end
    if menu:GetParent()~=host then menu:SetParent(host);menu:SetFrameStrata("FULLSCREEN_DIALOG") end
    menu.anchor=anchor;anchor.open=true;anchor.Refresh()
    -- The popover shares this strata and its rows stack levels above it: a level the menu took
    -- from their common parent would leave it behind them, drawn over and unclickable.
    local level=anchor:GetFrameLevel()+50;menu:SetFrameLevel(level)
    for _,row in ipairs(menu.rows) do row:SetFrameLevel(level+1) end
    menu:SetScale(anchor:GetEffectiveScale()/menu:GetParent():GetEffectiveScale())
    menu:ClearAllPoints();menu:SetPoint("TOPLEFT",anchor,"BOTTOMLEFT",0,-3)
    E.DockSkin.Refresh(menu);menu:Show()
end
local function words(group,caption,x,y)
    local b=CreateFrame("Button",nil,group);b:SetPoint("TOPLEFT",x,y);b:SetHeight(18)
    b:RegisterForClicks("LeftButtonUp")
    b.Label=text(b,caption,4,-3,10.5);b.Label:SetWordWrap(false)
    b.Caret=E.BarChips.Glyph(b,"caret",10);b.Caret:ClearAllPoints();b.Caret:SetPoint("LEFT",b.Label,"RIGHT",4,-1)
    b.Rule=b:CreateTexture(nil,"ARTWORK");b.Rule:SetHeight(1);b.Rule:SetPoint("BOTTOMLEFT",2,0);b.Rule:SetPoint("BOTTOMRIGHT",-2,0)
    b:SetWidth((b.Label:GetStringWidth() or 0)+22)
    b.Refresh=function()
        local lit=b.open or b.hover
        local color=b.open and GOLD or b.hover and HOVER.segment or {.788,.733,.596}
        b.Label:SetTextColor(color[1],color[2],color[3])
        b.Caret:SetVertexColor(lit and 1 or .8,lit and 1 or .8,lit and 1 or .8);b.Caret:SetRotation(b.open and math.pi or 0)
        b.Rule:SetColorTexture(.84,.70,.38,lit and .7 or .35)
    end
    b:SetScript("OnEnter",function() b.hover=true;b.Refresh() end)
    b:SetScript("OnLeave",function() b.hover=false;b.Refresh() end)
    b:SetScript("OnClick",function() if not combat() then openWords(b) end end)
    b:HookScript("OnHide",function() b.hover=false;if wordMenu and wordMenu.anchor==b then closeWords() end end)
    b.Refresh();group.widgets[#group.widgets+1]=b
    return b
end
local function planes(parent,x,y)
    local frame=CreateFrame("Button",nil,parent);frame:SetSize(270,190);frame:SetPoint("TOPLEFT",x,y)
    frame:RegisterForClicks("LeftButtonUp")
    frame.pieces={};frame.labels={}
    local function piece(tile,layer,sublevel)
        local t=frame:CreateTexture(nil,layer,nil,sublevel);t:SetAllPoints(frame)
        t:SetTexture(E.MEDIA.."layouts-snapping-planes.tga")
        return t
    end
    local function tile(texture,index)
        local x0,y0=(index%3)*272+1,math.floor(index/3)*192+1
        texture:SetTexCoord(x0/1024,(x0+270)/1024,y0/1024,(y0+190)/1024)
    end
    for i,p in ipairs(planeDefs) do
        frame.pieces[i]=piece(0,"ARTWORK",i)
        local cx,cy=planePoint(p,.5,.5)
        local label=text(frame,p.name,0,0,11,30)
        label:ClearAllPoints();label:SetPoint("CENTER",frame,"TOPLEFT",cx,-cy);label:SetJustifyH("CENTER")
        frame.labels[i]=label
    end
    local axesArt=piece(12,"ARTWORK",4);tile(axesArt,12)
    local function coordinates()
        local cx,cy=GetCursorPosition();local scale=frame:GetEffectiveScale()
        local left,top=frame:GetLeft(),frame:GetTop()
        if not left or not top then return end
        return cx/scale-left,top-cy/scale
    end
    local function hover(plane)
        if frame.hovered==plane then return end
        frame.hovered=plane
        if not plane then GameTooltip:Hide();return end
        GameTooltip:SetOwner(frame,"ANCHOR_RIGHT");GameTooltip:SetText(plane.title,1,1,1)
        GameTooltip:AddLine(preferences()["gridAxis"..plane.axis] and "Shown. Click to hide." or "Hidden. Click to show.",.82,.82,.82,true)
        GameTooltip:Show()
    end
    frame.Refresh=function()
        -- Called every frame while shown: repaint only for a new grid display, plane or hover.
        local s=preferences();local off=Snap.GridShow()=="off"
        local x,y,z=s.gridAxisX==true,s.gridAxisY==true,s.gridAxisZ==true
        if frame.paintedOff==off and frame.paintedX==x and frame.paintedY==y and frame.paintedZ==z
            and frame.paintedHover==frame.hovered and frame.paintedReady then return end
        frame.paintedOff,frame.paintedX,frame.paintedY,frame.paintedZ=off,x,y,z
        frame.paintedHover,frame.paintedReady=frame.hovered,true
        frame:SetAlpha(off and .45 or 1)
        for i,p in ipairs(planeDefs) do
            local shown=preferences()["gridAxis"..p.axis]==true
            tile(frame.pieces[i],(i-1)*4+(shown and 1 or 0)+(frame.hovered==p and 2 or 0))
            frame.labels[i]:SetTextColor(shown and 1 or .549,shown and .847 or .510,shown and .447 or .439)
        end
    end
    frame:SetScript("OnUpdate",function()
        if frame:IsMouseOver() then local cx,cy=coordinates();hover(Snap.PlaneAt(cx,cy)) else hover(nil) end
        frame.Refresh()
    end)
    frame:SetScript("OnLeave",function() hover(nil);frame.Refresh() end)
    frame:SetScript("OnHide",function() hover(nil) end)
    frame:SetScript("OnClick",function()
        local cx,cy=coordinates()
        if Snap.ClickPlane(cx,cy) then local p=frame.hovered;frame.hovered=nil;hover(p);frame.Refresh() end
    end)
    frame.Refresh();parent.widgets[#parent.widgets+1]=frame
    return frame
end

-- DockSettings delegates these composite rows here. Both surfaces share controls,
-- validation and keyboard handling; only the Turn label differs.
function Snap.RenderRow(parent,d,x,y,width,options)
    local ids={moveMode=true,moveScale=true,moveStep=true,rotationStep=true,placementHeight=true,
        snapType=true,setManually=true,gridShow=true,gridSurface=true,gridPlanes=true}
    if not ids[d.id] then return end
    local Skin,Settings,Config=E.DockSkin,E.DockSettings,E.DockConfig
    options=options or {};width=width or 272
    local group=CreateFrame("Frame",nil,parent);group:SetPoint("TOPLEFT",x,y);group:SetWidth(width)
    group.widgets={};group.controls={};group.dockSetting=d.id
    local height,main=28
    local function set(value)
        local result=Config.Set(d,value);publish();return result
    end
    local function measure(caption,padding)
        local label=text(group,caption,0,0,10.5);label:Hide()
        return math.ceil(label:GetStringWidth() or 0)+padding
    end
    -- One joined control for a choice; each part shows the choice it sets.
    local function choices(bx,by,height,widths)
        local items={}
        for i,c in ipairs(d.choices) do items[i]={c[2],widths[i]} end
        local buttons=joined(group,bx,by,height,"segment",items,function(i) set(d.choices[i][1]) end)
        for i,b in ipairs(buttons) do
            local c=d.choices[i]
            b.Refresh=function() b:SetSelected(d.get()==c[1]) end
            local body=Snap.ChoiceText(d.id,c[1])
            if body then Skin.Tooltip(b,c[2],body) end
        end
        return buttons
    end
    local function presets(values,captions,bx,by,padding)
        local items={}
        for i,caption in ipairs(captions) do items[i]={caption,measure(caption,padding or 14)} end
        local buttons,container=joined(group,bx,by,21,"preset",items,function(i) set(values[i]) end)
        for i,b in ipairs(buttons) do b.Refresh=function() b:SetSelected(d.get()==values[i]) end end
        return buttons,bx+container:GetWidth()
    end
    local function edit(bx,by,w,unit,getter,setter,nudge,title)
        local f=Skin.Field(group,nil,bx,by,w,getter,setter,{height=21,maxLetters=16})
        Skin.PlainField(f,{role="value"});f:SetFont("Fonts\\FRIZQT__.TTF",11,"")
        f:SetJustifyH("RIGHT");f:SetTextInsets(4,unit~="" and 20 or 4,0,0)
        if unit~="" then
            local u=text(f,unit,0,0,10,nil,"muted");u:ClearAllPoints();u:SetPoint("RIGHT",-4,0)
        end
        if nudge then
            f:EnableMouseWheel(true);f:HookScript("OnMouseWheel",function(self,delta)
                if not combat() and self:IsEnabled() then nudge(delta);self:ClearFocus();self.Refresh() end
            end)
        end
        Skin.Tooltip(f,title or d.label,"Enter applies. Escape cancels.")
        return f
    end
    if d.id=="moveMode" then
        text(group,"Move",0,-5,11,40)
        local w=math.floor((width-46)/2)
        main={buttons=choices(46,0,22,{w,width-46-w})}
        height=28
    elseif d.id=="moveScale" then
        -- Slimmer presets leave the caption room beside them. A caption that still does not fit
        -- (the placed object's) takes its own line under the presets instead of being cut off.
        local buttons,bx=presets({.25,.5,1},{"0.25×","0.5×","1×"},46,0,10);main={buttons=buttons}
        local sizeLabel=text(group,"of selection's size",bx+6,-5,10,nil,"faint")
        sizeLabel:SetWordWrap(false);sizeLabel:SetJustifyV("TOP")
        sizeLabel:SetHeight(math.max(12,sizeLabel:GetStringHeight()))
        local effective=note(group,46,-27,width-46,"faint")
        group.widgets[#group.widgets+1]={Refresh=function()
            local s=Snap.Snapshot()
            local placing=s.geometrySource=="placement" or s.geometrySource=="placement-pending"
            sizeLabel:SetText(placing and "of placed object's size" or "of selection's size")
            local below=(sizeLabel:GetStringWidth() or 0)>width-bx-6
            sizeLabel:ClearAllPoints();sizeLabel:SetPoint("TOPLEFT",below and 46 or bx+6,below and -27 or -5)
            local top=below and 41 or 27
            effective:ClearAllPoints();effective:SetPoint("TOPLEFT",46,-top)
            local textHeight=fit(effective,s.ready and ("Now %.3g · %.3g · %.3g yd"):format(unpack(s.steps)) or s.unavailableReason)
            group:SetHeight(math.max(44,top+textHeight+5))
        end}
        height=44
    elseif d.id=="moveStep" then
        -- Static: one step on every axis, or a step for each axis. The words after the steps switch them.
        main=edit(46,0,52,"",d.get,Snap.SetAllSteps,function(delta) Snap.NudgeStep(nil,delta) end)
        local unit=text(group,"yd",102,-5,10,nil,"muted")
        local every=words(group,"on every axis",0,0);every:ClearAllPoints();every:SetPoint("LEFT",unit,"RIGHT",2,0)
        local each,fields={},{}
        for i,axis in ipairs(axes) do
            local ax=46+(i-1)*62
            local letter=text(group,axis,ax,-5,10.5,10);letter:SetJustifyH("CENTER");letter:SetTextColor(.812,.769,.671)
            fields[i]=edit(ax+12,0,44,"",function() return Snap.Snapshot().steps[i] end,function(value) return Snap.SetStep(i,value) end,
                function(delta) Snap.NudgeStep(i,delta) end,d.label..", "..axis)
            each[#each+1]=letter;each[#each+1]=fields[i]
        end
        each[#each+1]=text(group,"yd",232,-5,10,nil,"muted")
        local back=words(group,"for each axis",42,-26);each[#each+1]=back
        main.axes,main.every,main.each=fields,every,back
        local function arrange()
            local per=Snap.Snapshot().perAxis
            main:SetShown(not per);unit:SetShown(not per);every:SetShown(not per)
            for _,region in ipairs(each) do region:SetShown(per) end
            group:SetHeight(per and 50 or 28)
            return per
        end
        group.widgets[#group.widgets+1]={Refresh=arrange}
        height=arrange() and 50 or 28
    elseif d.id=="rotationStep" then
        -- Snap has no scale step: snapped scaling steps by Precision's scale per notch.
        text(group,options.compact and "Turn" or d.label,0,-5,11,options.compact and 40 or 90)
        local bx=options.compact and 46 or 96
        -- Unit lives beside the 40px field to preserve the full editable value width.
        main=edit(bx,0,40,"",d.get,set,function(delta)
            set(math.max(d.low,math.min(d.high,(tonumber(d.get()) or d.default)+delta)))
        end)
        text(group,"deg",bx+44,-5,10,nil,"muted")
        local buttons=presets({15,45,90},{"15","45","90"},bx+73,0)
        group.presets=buttons;height=26
    elseif d.id=="placementHeight" then
        -- Grid or Surface, for Grab and Catalogue placement. Each part has its own tooltip.
        -- The client measures Height wider than 40, so its label takes all the room before the buttons.
        text(group,options.compact and "Height" or d.label,0,-5,11,46)
        local w=math.floor((width-46)/2)
        main={buttons=choices(46,0,22,{w,width-46-w})}
        for _,b in ipairs(main.buttons) do
            local select=b.Refresh
            b.Refresh=function() b:SetEnabled(Config.Enabled(d));select() end
        end
        height=28
    elseif d.id=="snapType" then
        main={buttons={}}
        for i,c in ipairs({{0,"Incremental","From where each drag starts."},{1,"Fixed",""}}) do
            local yy=-(i-1)*40
            local b=Settings.ActionButton(group,c[2],0,yy,width,22,function() set(c[1]) end,"row")
            b.Label:ClearAllPoints();b.Label:SetPoint("LEFT",50,0);b.Label:SetWidth(width-50);b.Label:SetJustifyH("LEFT")
            local marker=b:CreateTexture(nil,"ARTWORK");marker:SetSize(12,12);marker:SetPoint("LEFT",6,0)
            if E.LayoutsArt then E.BarChips.Glyph(b,c[1]==0 and "incremental" or "fixed",16,26,0) end
            b.Refresh=function()
                local current=d.get()==c[1]
                if E.LayoutsArt then E.LayoutsArt.Set(marker,current and "radio-selected" or "radio-default") end
                b.Label:SetTextColor(current and 1 or .937,current and .82 or .898,current and 0 or .812)
            end
            if i==1 then
                text(group,c[3],50,yy-24,10,width-50,"muted"):SetWordWrap(false)
            else
                -- A long sample name wraps under Fixed and moves the rows below down.
                local description=note(group,50,yy-24,width-50,"muted")
                group.widgets[#group.widgets+1]={Refresh=function()
                    group:SetHeight(math.max(80,24-yy+fit(description,Snap.SampleText())+4))
                end}
            end
            main.buttons[i]=b
        end
        height=80
    elseif d.id=="setManually" then
        -- The Fixed grid's position and rotation are always shown, to type or to sample.
        local caption="Set From Selection"
        local b=polish(Settings.ActionButton(group,caption,50,0,measure(caption,18),22,Snap.SampleSelection,"segment"),"button",true,true,false)
        main={sample=b}
        b.Refresh=function() b:SetEnabled(Config.Enabled(Config.Find("setLines")));b:RefreshSurface() end
        local fields=CreateFrame("Frame",nil,group);fields:SetPoint("TOPLEFT",0,-32);fields:SetSize(width,51)
        fields.widgets={};fields.controls={};main.fields=fields
        local fieldWidth=(width-50-24-16)/3
        for line,kind in ipairs({"offset","gridRotation"}) do
            local yy=-(line-1)*30
            text(fields,line==1 and "Position" or "Rotation",0,yy-5,10,50)
            for i,axis in ipairs(axes) do
                local def=Config.Find(kind..axis)
                local f=Skin.Field(fields,nil,54+(i-1)*(fieldWidth+4),yy,fieldWidth,def.get,function(value)
                    local result=Config.Set(def,value);publish();return result
                end,{height=21,maxLetters=16})
                Skin.PlainField(f,{role="value"});f:SetFont("Fonts\\FRIZQT__.TTF",11,"")
                f:SetTextInsets(14,3,0,0);f:SetJustifyH("RIGHT")
                local name=text(f,axis,4,-6,9,10,"muted");name:SetTextColor(.85,.70,.35)
                Skin.Tooltip(f,def.label,"World coordinates. Enter applies. Escape cancels.")
                fields.controls[def.id]=f;parent.controls[def.id]=f
            end
            text(fields,line==1 and "yd" or "deg",width-24,yy-5,10,24,"muted")
        end
        group.widgets[#group.widgets+1]={Refresh=function()
            local fixed=preferences().snapType==1
            fields:SetAlpha(fixed and 1 or .45)
            for _,f in pairs(fields.controls) do f:SetEnabled(fixed and not combat()) end
            Skin.Refresh(fields)
        end}
        height=84
    elseif d.id=="gridShow" then
        local w=math.floor(width/3)
        main={buttons=choices(0,0,22,{w,w,width-2*w})}
        -- Help lines take the height their text wraps to, so they never reach the next control.
        local help=note(group,0,-29,width,"muted")
        group.widgets[#group.widgets+1]={Refresh=function()
            group:SetHeight(math.max(54,29+fit(help,"Snapping: while you move with Snap on. Always: around the selection, even with Snap off.")+7))
        end}
        height=54
    elseif d.id=="gridSurface" then
        local w=math.floor(width/2)
        main={buttons=choices(0,0,22,{w,width-w})}
        local help=note(group,0,-29,width,"muted")
        group.widgets[#group.widgets+1]={Refresh=function()
            group:SetHeight(math.max(54,29+fit(help,Snap.SurfaceStatusText())+7))
        end}
        height=54
    elseif d.id=="gridPlanes" then
        main=planes(group,(width-270)/2,0)
        text(group,"A click on a plane shows or hides its grid.",0,-194,10,width,"muted")
        height=214
    end
    group:SetHeight(height);group.main=main
    group.Refresh=function() Skin.Refresh(group) end
    parent.widgets=parent.widgets or {};parent.widgets[#parent.widgets+1]=group
    parent.controls=parent.controls or {};parent.controls[d.id]=main
    group.Refresh()
    return y-group:GetHeight(),group
end

function Snap.Build(parent,x,y,width)
    local Skin,Settings,Config=E.DockSkin,E.DockSettings,E.DockConfig
    width=width or 572
    local column=(width-28)/2
    local function section(title,bx)
        local heading=Skin.Section(parent,title,bx,y,column)
        heading.label:SetFont("Fonts\\FRIZQT__.TTF",10,"");heading.label:SetTextColor(.85,.70,.35)
        return heading
    end
    parent.snapSections={steps=section("STEPS",x),grid=section("GRID",x),display=section("GRID DISPLAY",x+column+28)}
    local rows={}
    for _,id in ipairs({"moveMode","moveScale","moveStep","rotationStep","placementHeight","snapType","setManually","gridShow","gridSurface","gridPlanes"}) do
        local _,row=Settings.RenderRow(parent,Config.Find(id),0,0,column,{barTags=false,help=false,compact=true})
        rows[id]=row
    end
    local divider=Skin.Divider(parent,x+column+14,y,280)
    local function place(frame,bx,by) frame:ClearAllPoints();frame:SetPoint("TOPLEFT",bx,by) end
    local function layout()
        local left=y-17
        for _,id in ipairs({"moveMode","moveScale","moveStep","rotationStep","placementHeight"}) do
            local row=rows[id];local visible=Config.Visible(Config.Find(id));row:SetShown(visible)
            if visible then place(row,x,left);left=left-row:GetHeight() end
        end
        left=left-8;place(parent.snapSections.grid,x,left);left=left-17
        for _,id in ipairs({"snapType","setManually"}) do
            place(rows[id],x,left);left=left-rows[id]:GetHeight()
        end
        local right=y-17
        for _,id in ipairs({"gridShow","gridSurface","gridPlanes"}) do
            place(rows[id],x+column+28,right);right=right-rows[id]:GetHeight()
        end
        local bottom=math.min(left,right)
        divider:SetHeight(y-bottom);parent:SetHeight(-bottom+12)
    end
    parent.widgets[#parent.widgets+1]={Refresh=layout}
    layout()
    return parent:GetHeight()-51
end

-- The Snapping popover's contents, and its Snap switch beside the title. The Gizmo Dial's Snapping
-- panel is the same.
function Snap.Fill(frame)
    frame.controls=frame.controls or {}
    local _,titleSnap=E.DockSettings.RenderRow(frame,E.DockConfig.Find("enabled"),504,-5,73,{barTags=false,help=false,compact=true})
    titleSnap:SetFrameLevel(frame:GetFrameLevel()+3)
    titleSnap.Label:SetFont("Fonts\\FRIZQT__.TTF",11.5,"")
    local height=Snap.Build(frame,14,-37,572)
    frame:SetHeight(height+51)
end
function Snap.Ensure()
    if Snap.frame then return Snap.frame end
    if not E.DockSkin or not E.DockSettings or not preferences() then return end
    local frame=E.BarMenus and E.BarMenus.Popup("EpsilonEditModeSnapping",600,389,"Snapping")
        or E.DockSkin.Frame("EpsilonEditModeSnapping",UIParent,600,389,"Snapping",true)
    frame.wheelPanel="snap"
    Snap.frame=frame
    if E.BarMenus then E.BarMenus.Adopt(frame) else E.DockUI.AdoptPopup(frame) end
    -- Escape closes the steps menu first, then the popover.
    function frame:Escape() return Snap.CloseWords() end
    if not frame.Close then E.DockSkin.Close(frame) end
    Snap.Fill(frame)
    frame:HookScript("OnHide",function() _G[PREFIX.."SELBOXVIZ"]=0 end)
    frame:HookScript("OnShow",function()
        _G[PREFIX.."SELBOXVIZ"]=1
        E.DockSkin.Refresh(frame)
    end)
    frame:Hide();return frame
end
function Snap.Toggle(anchor)
    local frame=Snap.Ensure();if not frame then return end
    if E.BarMenus then return E.BarMenus.Toggle(frame,anchor) end
    if frame:IsShown() then frame:Hide();return end
    E.DockUI.ClosePopup();E.DockUI.popup=frame
    frame:ClearAllPoints();frame:SetPoint("CENTER",UIParent,"CENTER",0,40);frame:Show()
end
local elapsed=0
local driver=(E.DriverFrame or CreateFrame)("Frame")
driver:SetScript("OnUpdate",function(_,dt)
    elapsed=elapsed+dt;if elapsed<.1 then return end;elapsed=0
    Snap.PumpPlacementAlign()
    local s=preferences();if not s or not s.layoutsSnapSchema then return end
    -- Only Dynamic steps follow the selection's size; every setter already publishes Static.
    if s.stepMode=="dynamic" and Snap.UpdateLinkedSteps(s) and E.LiteControls then E.LiteControls.Publish() end
    local frame=Snap.frame
    if frame and frame:IsShown() then
        -- The bar's refresh repaints its open popover every 0.1 s; repaint here only without it.
        local at=E.BarMenus and E.BarMenus.current==frame and frame.barRefreshedAt
        if not (at and clock()-at<.2) then E.DockSkin.Refresh(frame) end
    end
end)
