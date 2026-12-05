local _,E=...
local P={animationCache={},animationOrder={}};E.InspectorAppearance=P
local A,W=E.InspectorActions,E.ObjectServiceWire
P.Fields={animation=128,visibility=256,collision=512}
P.Labels={animation="Change animation",visibility="Change visibility range",collision="Change collision"}
P.VisibilityHelp="Default follows each player's view distance. Whole map shows the object to everyone on the map at any distance."
P.VisibilityChoices={{0,"Default"},{25,"25 yd"},{50,"50 yd"},{100,"100 yd"},{250,"250 yd"},{500,"500 yd"},{-1,"Whole map"},{"custom","Custom..."}}

function P.Records(c)
    if not c then return end
    if c.isGroup then local s=A.KnownGroup(c.leader,c);return s and s.records end
    local records={};for i,m in ipairs(c.members) do records[i]=m.record end;return records
end
function P.AllM2(c)
    if not c or c.isGroup or #c.members==0 then return false end
    for _,m in ipairs(c.members) do
        local r=m.record
        if not r then return false end
        local wmo,classified=E.DockInspector.IsWmo(r)
        if wmo or (not classified and type(r.objType)~="number") then return false end
    end
    return true
end
function P.Shared(c,key)
    local records=P.Records(c)
    if not records or #records==0 then return nil,"Reading..." end
    local first,mixed
    for i,r in ipairs(records) do
        if type(r[key])~="number" then return nil,"Reading..." end
        if i==1 then first=r[key] elseif first~=r[key] then mixed=true end
    end
    return not mixed and first or nil,mixed and "Mixed" or nil
end
function P.VisibilityText(c)
    local value,why=P.Shared(c,"visibility")
    if why then return why end
    return value==0 and "Default" or value==-1 and "Whole map" or (value.." yd")
end
-- leader names a saved group's leader. With the leader among the loaded members the edit goes
-- out as the group's set, which the server checks against the group rights only the leader's
-- record carries (groupFields); otherwise each member's own rights (fields) apply.
function P.RecordReason(records,key,value,leader)
    local field=P.Fields[key]
    if not field or not records or #records==0 then return "Waiting for the objects' details." end
    local head
    if leader then for _,r in ipairs(records) do if r.spawn==leader then head=r;break end end end
    if head then
        if type(head.groupFields)~="number" then return "Waiting for the objects' details." end
        if not W.Has(head.groupFields,field) then return "You don't have permission to change "..key.." for this group." end
    end
    for _,r in ipairs(records) do
        if type(r[key])~="number" or (not head and type(r.fields)~="number") then return "Waiting for the objects' details." end
        if not head and not W.Has(r.fields,field) then return "You don't have permission to change "..key.." for every selected object." end
        -- ObjectService WriteRecord sends the template type (special WMO types become 38).
        if key=="collision" and value==0 and r.objType~=5 then
            return "Collision can only be turned off for generic objects."
        end
    end
end
function P.Reason(c,key,value,records)
    local ok,why=A.Ready(c);if not ok then return why end
    ok,why=A.Allowed("Patch");if not ok then return why end
    if (key=="animation" or key=="collision") and not P.AllM2(c) then return "Select M2 objects only." end
    if key=="animation" and (c.multiple or #c.members~=1) then return "Select one M2 object." end
    return P.RecordReason(records or P.Records(c),key,value,c.isGroup and c.leader or nil)
end
function P.Collision(c)
    if not P.AllM2(c) then return end
    local value,mixed=P.Shared(c,"collision")
    local desired=value==0 and 1 or 0
    return {checked=value==1,mixed=mixed=="Mixed",value=desired,reason=P.Reason(c,"collision",desired)}
end
function P.ToggleCollision(c)
    local item=P.Collision(c);if not item then return false end
    return A.ChangeField("collision",item.value,c)
end
function P.Visibility(value,c)
    local n=tonumber(value)
    if not n or n~=math.floor(n) or n< -1 or n>2147483647 then
        E.Feedback.Warning("Enter a whole number from -1 to 2147483647.");return false
    end
    if c and c.isGroup then return A.Visibility(n,c) end
    return A.ChangeField("visibility",n,c)
end
-- The Visibility submenu's rows. The shared value is marked; a range no preset names marks Custom
-- and shows there. A mixed or unread selection marks none.
function P.VisibilityEntries(c)
    local value=P.Shared(c,"visibility")
    local entries,preset={},false
    for i,choice in ipairs(P.VisibilityChoices) do
        entries[i]={value=choice[1],text=choice[2],checked=choice[1]==value}
        preset=preset or entries[i].checked
    end
    if value and not preset then
        local custom=entries[#entries];custom.checked=true;custom.text="Custom ("..value.." yd)..."
    end
    return entries
end
function P.ChooseVisibility(value,c)
    if value~="custom" then return P.Visibility(value,c) end
    local current=P.Shared(c,"visibility")
    E.BarMenus.Prompt("Visibility range",P.VisibilityHelp.." Enter a whole number from -1 to 2147483647.",
        current and tostring(current) or "",function(v) return P.Visibility(v,c) end,{acceptText="Apply"})
end

-- 9.2.7 Blizzard_ArtifactPerks.xml's ArtifactsModelTemplate is a PlayerModel;
-- its OnModelLoaded calls HasAnimation(213). A transparent, mouse-free frame
-- stays shown while loading so hidden-widget update suppression cannot stall it.
-- One loader, bounded cache, and a small number of probes per frame keep opening
-- the Inspector independent of model loading and of large animation lists.
local ids={}
for id in pairs(E.InspectorAnimationNames or {}) do ids[#ids+1]=id end;table.sort(ids)
local function call(frame,method,...)
    if not frame or type(frame[method])~="function" then return false end
    return pcall(frame[method],frame,...)
end
local function finishProbe(result)
    local job=P.probe
    if not job then return end
    P.probe=nil;P.animationCache[job.fileID]=result or false
    P.animationOrder[#P.animationOrder+1]=job.fileID
    if #P.animationOrder>64 then P.animationCache[table.remove(P.animationOrder,1)]=nil end
    call(P.model,"Hide");call(P.model,"ClearModel")
end
local function pumpProbe()
    local job=P.probe;if not job then return end
    if GetTime()-job.started>10 then finishProbe();return end
    if not job.loaded then return end
    local ok,fileID=call(P.model,"GetModelFileID")
    if not ok then finishProbe();return end
    if fileID~=job.fileID then return end -- Includes late callbacks from a previous model.
    for _=1,64 do
        local id=ids[job.next]
        if id==nil then finishProbe(#job.result>1 and job.result or nil);return end
        job.next=job.next+1
        if id~=0 then
            local success,has=call(P.model,"HasAnimation",id)
            if not success then finishProbe();return end
            if has==true then job.result[#job.result+1]=id end
        end
    end
end
-- The probe's PlayerModel reads every file as an M2, and the client crashes reading a WMO root
-- that way. Only a file the catalogue names an M2 is probed. An unclassified one is not; the
-- DLL is asked to read its family, so a later refresh can offer its animations.
function P.PositiveM2(fileID)
    local inspector=E.DockInspector
    if not (inspector and type(inspector.CatalogueFamily)=="function") then return false end
    local ok,family=pcall(inspector.CatalogueFamily,fileID,true)
    return ok and family=="m2"
end
function P.Animations(fileID)
    fileID=tonumber(fileID)
    if not fileID or fileID<=0 or fileID%1~=0 then return end
    local known=P.animationCache[fileID]
    if known~=nil then return known or nil end
    if P.probe or P.animationAPIUnavailable or not P.PositiveM2(fileID) then return end
    if not P.model then
        local ok,model=pcall(CreateFrame,"PlayerModel",nil,UIParent)
        if not ok or not model then P.animationAPIUnavailable=true;return end
        P.model=model
        call(model,"SetSize",1,1);call(model,"SetPoint","TOPLEFT",UIParent,"BOTTOMLEFT",0,0)
        call(model,"SetAlpha",0);call(model,"EnableMouse",false)
        local loaded=call(model,"SetScript","OnModelLoaded",function()
            if P.probe then P.probe.loaded=true end
        end)
        local updated=call(model,"SetScript","OnUpdate",pumpProbe)
        if not loaded or not updated then P.animationAPIUnavailable=true;call(model,"Hide");return end
    end
    local model=P.model
    for _,method in ipairs({"SetModel","HasAnimation","GetModelFileID","SetScript"}) do
        if type(model[method])~="function" then P.animationAPIUnavailable=true;call(model,"Hide");return end
    end
    P.probe={fileID=fileID,started=GetTime(),next=1,result={0}}
    call(model,"Show")
    local ok,result=call(model,"SetModel",fileID)
    if not ok or result==false then finishProbe() end
end
function P.AnimationList(c)
    if not c or c.multiple or #c.members~=1 or not P.AllM2(c) then return end
    return P.Animations(c.members[1].record.fileID)
end
function P.AnimationText(id)
    if id==0 then return "Stand (default)" end
    return E.InspectorAnimationNames[id] or ("Animation "..tostring(id or "?"))
end
function P.Animation(value,c)
    local list=P.AnimationList(c)
    for _,id in ipairs(list or {}) do if id==value then return A.ChangeField("animation",id,c) end end
    return false
end
