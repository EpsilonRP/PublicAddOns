local _, E = ...
local Paint={queue={},serial=0,erasing=false}
-- A code in plain words (E.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if E.ReasonText then return E.ReasonText(reason, context, rest) end
    return reason
end
E.PaintBehavior=Paint
local P="EPSILON_EDIT_MODE_"
local function clamp(v,lo,hi) v=tonumber(v);return v and v==v and math.max(lo,math.min(hi,v)) end
function Paint.Preferences()
    local p=E.LayoutFrames.Preferences().paint
    if p.mode~="overlay" and p.mode~="spell" then p.mode="tint" end
    p.r=clamp(p.r,0,1) or 1;p.g=clamp(p.g,0,1) or 1;p.b=clamp(p.b,0,1) or 1
    p.saturation=math.floor((clamp(p.saturation,20,100) or 100)/20+.5)*20
    p.transparency=math.floor((clamp(p.transparency,0,100) or 0)/20+.5)*20
    p.spellID=math.floor(clamp(p.spellID,0,2147483647) or 0)
    p.pickup=not not p.pickup
    return p
end
function Paint.Available()
    if not E.ObjectEditing or not E.ObjectEditing.Ready() then return false,"Paint isn't available on this realm right now." end
    return true
end
function Paint.Set(key,value)
    local p=Paint.Preferences()
    if key=="mode" and (value=="tint" or value=="overlay" or value=="spell") then p.mode=value
    elseif key=="r" or key=="g" or key=="b" then p[key]=clamp(value,0,1) or p[key]
    elseif key=="saturation" then p[key]=clamp(value,20,100) or p[key]
    elseif key=="transparency" then p[key]=clamp(value,0,100) or p[key]
    elseif key=="spellID" then p[key]=clamp(value,0,2147483647) or p[key]
    elseif key=="pickup" then p[key]=not not value else return false end
    Paint.Publish();return true
end
function Paint.GetPickup() return Paint.Preferences().pickup end
-- Switching the eraser or Pick up starts a new request, so clicks and areas the runtime still
-- reports for the old one are dropped. An unsent area still needs its selection cleared; a
-- submitted one keeps that ownership until its final result arrives.
local function renew(changed)
    if changed then
        Paint.serial=Paint.serial+1
        _G[P.."PAINTREQUEST"]=Paint.serial
    end
    Paint.eraseDone=Paint.boxErase or Paint.eraseDone
    Paint.boxErase=nil
    Paint.boxSeen=tonumber(_G[P.."PAINTBOXSEQ"])
end
function Paint.SetPickup(value)
    value=not not value
    if value and Paint.erasing then Paint.SetErase(false) end
    if Paint.armed and value~=(Paint.GetPickup()==true) then renew(true) end
    Paint.Set("pickup",value);if E.RefreshLayoutsEscape then E.RefreshLayoutsEscape() end
end
function Paint.GetErase() return Paint.erasing==true end
-- The eraser works like Pick up: it is off whenever Paint is, and the two exclude each other.
function Paint.SetErase(value)
    value=value==true and Paint.armed==true
    renew(value~=Paint.erasing)
    Paint.erasing=value
    if value then Paint.Preferences().pickup=false end
    Paint.Publish()
    if E.RefreshLayoutsEscape then E.RefreshLayoutsEscape() end
    return value
end
function Paint.Desired()
    -- The eraser clears a tint and a spell effect together.
    if Paint.erasing then return {mode=0,spell=0} end
    local p=Paint.Preferences()
    if p.mode=="spell" then return {mode=0,spell=p.spellID} end
    return E.DockAppearance.Normalize({mode=p.mode=="overlay" and 2 or 1,
        color={math.floor(p.r*100+.5),math.floor(p.g*100+.5),math.floor(p.b*100+.5),p.saturation,p.transparency},spell=0})
end
function Paint.UseAppearance(a)
    if not a then return false end
    local p=Paint.Preferences()
    if a.mode==0 and (tonumber(a.spell) or 0)>0 then p.mode="spell";p.spellID=a.spell
    elseif a.mode==0 then
        -- An unpainted object picks up as white tint, its own look, not an empty spell.
        p.mode="tint";p.r,p.g,p.b=1,1,1;p.saturation,p.transparency=100,0
    else
        p.mode=a.mode==2 and "overlay" or "tint"
        p.r,p.g,p.b=a.color[1]/100,a.color[2]/100,a.color[3]/100
        p.saturation,p.transparency=a.color[4],a.color[5]
    end
    p.pickup=false;Paint.Publish();return true
end
function Paint.Publish()
    local p=Paint.Preferences()
    -- PAINTERASE (capability 262144) lets the runtime draw a box or lasso in Paint. Every Paint
    -- recipe takes an area; Pick up reads one object, so it takes clicks only.
    _G[P.."PAINTERASE"]=(Paint.armed and not p.pickup) and 1 or 0
    if Paint.picker and Paint.picker:IsShown() then Paint.picker.Refresh() end
    if E.BarUI and not E.BarUI.refreshing then E.BarUI.Refresh() end
    if E.DockSettings then E.DockSettings.Refresh() end
end
function Paint.Arm(value)
    value=not not value
    if value then
        local ok,reason=Paint.Available();if not ok then E.Feedback.Info(reason);return false end
    end
    if Paint.armed==value then return true end
    Paint.armed=value;Paint.serial=Paint.serial+1
    _G[P.."PAINTPICK"]=value and 1 or 0
    _G[P.."PAINTREQUEST"]=Paint.serial
    Paint.queue={}
    if not value then
        Paint.Preferences().pickup=false
        Paint.erasing,Paint.boxErase,Paint.boxPending,Paint.eraseDone=false,nil,nil,nil
        Paint.boxClear=nil
        if Paint.pending and not Paint.pending.sent and Paint.pending.query then Paint.pending.query.cancelled=true end
        if Paint.pending and not Paint.pending.sent then Paint.pending=nil end
    end
    Paint.Publish()
    return true
end
local function current(request)
    return request.world==E.Session.world and E.ContextMatches(request.context)
end
local function begin(request)
    Paint.pending=request
    local completed=false
    request.query=E.ObjectEditing.Query({targets={{guid=request.guid}}},function(snapshot,status,reason)
        completed=true
        if Paint.pending~=request or request.readDone then return end
        request.readDone=true
        local record=status=="confirmed" and snapshot and #snapshot.records==1 and snapshot.records[1]
        if not current(request) or not record or record.context~=request.context or not E.ObjectRecords.SameGuid(record.guid,request.guid) then
            Paint.pending=nil
            if current(request) then E.Feedback.Warning(reason or "That object's paint could not be read.") end
            return
        end
        if request.pickup then
            Paint.pending=nil
            if Paint.armed and request.arm==Paint.serial then Paint.UseAppearance(E.DockAppearance.Read(record)) end
            return
        end
        request.sent=true
        local ok,why=E.DockAppearance.SubmitExact(record,request.desired,function(success,observed,owner,uncertain)
            if uncertain then request.uncertain=true;return end
            if Paint.pending==request then Paint.pending=nil end
        end)
        if not ok then
            if Paint.pending==request then Paint.pending=nil end
            E.Feedback.Warning(plainReason(why) or "Couldn't paint that object.")
        end
    end)
    if not request.query and not completed then Paint.pending=nil;E.Feedback.Warning("Couldn't read that object's paint. Try again.") end
end
-- A box or lasso drawn in Paint selects its objects as usual. They take the current paint (or
-- the eraser) as one edit when their records are in, then the selection goes: Paint leaves
-- nothing selected.
local AREA_WAIT=6
local function boxSelectionCurrent(box)
    return box and Paint.armed and current(box)
        and box.world==tonumber(_G[P.."LITESELWORLD"])
        and box.generation==tonumber(_G[P.."LITESELGEN"])
        and box.roster==tonumber(_G[P.."LITESELROSTER"])
end
local function boxCurrent(box)
    return boxSelectionCurrent(box) and box.arm==Paint.serial
end
local function clearBoxSelection(box,reason)
    if Paint.boxPending or Paint.boxClear~=box then return end
    Paint.boxClear=nil
    if not boxSelectionCurrent(box) then return end
    -- DropSelection stops every input owner, including Paint. Keep this tool ready for
    -- another area, just as SetBehavior arms Paint after dropping the old selection.
    local queue,erasing,pickup=Paint.queue,Paint.erasing,Paint.GetPickup()
    E.DropSelection(reason)
    if E.IsEditMode() and current(box) and Paint.Arm(true) then
        Paint.Preferences().pickup=pickup
        Paint.SetErase(erasing);Paint.queue=queue
    end
end
local function paintSelection(box)
    local A,state=E.DockAppearance,E.DockState.Snapshot()
    local function done(_,_,_,uncertain)
        if uncertain then return end
        if Paint.boxPending==box then Paint.boxPending=nil end
        if Paint.boxClear==box then Paint.eraseDone=box end
    end
    -- The native roster can arrive before Lua's foreground and object records do.
    if tonumber(_G[P.."MULTIREVISION"])~=box.roster or tonumber(_G[P.."MULTIWORLD"])~=box.world then return false end
    local accepted
    if state.multiCount>1 then
        local capture=A.CaptureSelection()
        if not capture then return false end
        Paint.boxPending=box
        accepted=A.SubmitSelection(capture,box.desired,done)
    elseif state.target and state.target.generation==box.generation then
        Paint.boxPending=box
        accepted=A.Submit(box.desired,done)
    end
    if not accepted and Paint.boxPending==box then Paint.boxPending=nil end
    return accepted
end
local function pumpArea()
    -- The runtime keeps its count across a reload, so the first count seen is history.
    local seq=tonumber(_G[P.."PAINTBOXSEQ"])
    if seq and seq~=Paint.boxSeen then
        local fresh=Paint.boxSeen~=nil;Paint.boxSeen=seq
        if fresh and Paint.armed and not Paint.GetPickup() then
            -- As with a click, a Spell ID still being typed is used.
            if E.BarUI and E.BarUI.CommitPaintFields then E.BarUI.CommitPaintFields() end
            local p=Paint.Preferences()
            local box={at=GetTime(),context=E.GetOperationContext(),
                arm=tonumber(_G[P.."PAINTBOXREQUEST"]),world=tonumber(_G[P.."PAINTBOXWORLD"]),
                generation=tonumber(_G[P.."PAINTBOXGEN"]),roster=tonumber(_G[P.."PAINTBOXROSTER"]),
                erase=Paint.erasing,desired=Paint.Desired()}
            if boxCurrent(box) then
                Paint.boxClear=box
                if not box.erase and p.mode=="spell" and p.spellID<=0 then
                    -- Spell 0 is no spell: the area's selection just goes, with nothing painted.
                    E.Feedback.Info("Choose a spell first: type its ID in the Spell box, or pick a favorite.")
                    Paint.eraseDone=box
                else Paint.boxErase=box end
            end
        end
    end
    local A=E.DockAppearance
    if not Paint.boxErase and not Paint.eraseDone then return end
    if A.pending or A.batch or Paint.pending or Paint.boxPending then
        if Paint.boxErase then Paint.boxErase.at=GetTime() end
        return
    end
    if Paint.eraseDone then
        local done=Paint.eraseDone;Paint.eraseDone=nil
        clearBoxSelection(done,done.erase and "Paint erased the selection." or "Paint is done with the selection.")
    end
    local box=Paint.boxErase
    if not box then return end
    if not boxCurrent(box) then
        Paint.boxErase=nil
        if Paint.boxClear==box then Paint.boxClear=nil end
        E.Feedback.Warning("The selection changed before it could be "..(box.erase and "erased" or "painted")..". Draw the selection again.")
        return
    end
    if paintSelection(box) then Paint.boxErase=nil
    elseif GetTime()-box.at>AREA_WAIT then
        Paint.boxErase=nil
        E.Feedback.Warning("Some objects are still loading. Draw the selection again.")
        clearBoxSelection(box,box.erase and "Paint could not erase the selection." or "Paint could not paint the selection.")
    end
end
function Paint.Pump()
    if not Paint.armed then return end
    if not E.IsEditMode() or not Paint.Available() or InCombatLockdown() then Paint.Arm(false);return end
    pumpArea()
    local seq=tonumber(_G[P.."PAINTPICKSEQ"]) or 0
    if seq>0 and seq~=(tonumber(_G[P.."PAINTPICKACK"]) or 0) then
        -- The runtime keeps world clicks from the game, so a Spell ID still being typed keeps the
        -- keyboard. The click ends it as Enter would, and paints with the ID the box shows.
        if E.BarUI and E.BarUI.CommitPaintFields then E.BarUI.CommitPaintFields() end
        local guid={}
        for i,key in ipairs({"LOW_LO","LOW_HI","HIGH_LO","HIGH_HI"}) do guid[i]=tonumber(_G[P.."PAINTPICK_GUID_"..key]) end
        local valid=true
        for i=1,4 do local n=guid[i];if not n or n~=n or n<0 or n>=4294967296 or n~=math.floor(n) then valid=false end end
        if guid[1]==0 and guid[2]==0 and guid[3]==0 and guid[4]==0 then valid=false end
        local world=tonumber(_G[P.."PAINTPICKWORLD"])
        if valid and world==E.Session.world and tonumber(_G[P.."PAINTPICKREQUEST"])==Paint.serial then
            local pickup=not Paint.erasing and (Paint.GetPickup() or _G[P.."PAINTPICKALT"]==1)
            local p=Paint.Preferences()
            -- Spell 0 is no spell: painting with it would quietly do nothing, or wipe a tint.
            if not pickup and not Paint.erasing and p.mode=="spell" and p.spellID<=0 then
                E.Feedback.Info("Choose a spell first: type its ID in the Spell box, or pick a favorite.")
            elseif #Paint.queue<32 then
                Paint.queue[#Paint.queue+1]={guid=guid,world=world,context=E.GetOperationContext(),arm=Paint.serial,
                    pickup=pickup,desired=Paint.Desired()}
            else E.Feedback.Info("Finish the queued paint clicks before painting more objects.") end
        end
        _G[P.."PAINTPICKACK"]=seq
    end
    if not Paint.pending and not Paint.boxPending and not Paint.boxErase
        and not E.DockAppearance.pending and not E.DockAppearance.batch and #Paint.queue>0 then
        local request=table.remove(Paint.queue,1)
        if current(request) and (request.pickup or request.desired) then begin(request) end
    end
end
local function hsv(h,s,v)
    local sector=math.floor(h*6)%6;local f=h*6-math.floor(h*6)
    local p,q,t=v*(1-s),v*(1-f*s),v*(1-(1-f)*s)
    return unpack(({ {v,t,p},{q,v,p},{p,v,t},{p,q,v},{t,p,v},{v,p,q} })[sector+1])
end
local function rgb(r,g,b)
    local hi,lo=math.max(r,g,b),math.min(r,g,b);local d=hi-lo;local h=0
    if d>0 then if hi==r then h=((g-b)/d)%6 elseif hi==g then h=(b-r)/d+2 else h=(r-g)/d+4 end;h=h/6 end
    return h,hi==0 and 0 or d/hi,hi
end
function Paint.ToggleColor(anchor)
    local C=E.BarChips
    if not Paint.picker then
        local f=E.BarMenus.Popup("EpsilonEditModePaintColor",321,278,"Color");Paint.picker=f
        local sv=CreateFrame("Frame",nil,f);sv:SetPoint("TOPLEFT",13,-37);sv:SetSize(295,120);sv:EnableMouse(true);f.sv=sv
        local base=sv:CreateTexture(nil,"BACKGROUND");base:SetAllPoints()
        local white=sv:CreateTexture(nil,"ARTWORK");white:SetAllPoints();white:SetColorTexture(1,1,1)
        white:SetGradientAlpha("HORIZONTAL",1,1,1,1,1,1,1,0)
        local black=sv:CreateTexture(nil,"OVERLAY");black:SetAllPoints();black:SetColorTexture(0,0,0)
        black:SetGradientAlpha("VERTICAL",0,0,0,1,0,0,0,0)
        local marker=sv:CreateTexture(nil,"OVERLAY",nil,2);marker:SetTexture("Interface\\Buttons\\UI-ColorPicker-Buttons");marker:SetTexCoord(0,.15625,0,.625);marker:SetSize(12,12)
        local hue=CreateFrame("Frame",nil,f);hue:SetPoint("TOPLEFT",13,-163);hue:SetSize(295,10);hue:EnableMouse(true);f.hue=hue
        for i=0,5 do
            local a,b,c=hsv(i/6,1,1);local d,e,g=hsv((i+1)/6,1,1)
            local strip=hue:CreateTexture(nil,"ARTWORK");strip:SetSize(295/6+.3,10);strip:SetPoint("LEFT",i*295/6,0)
            strip:SetColorTexture(1,1,1);strip:SetGradientAlpha("HORIZONTAL",a,b,c,1,d,e,g,1)
        end
        local hueMarker=hue:CreateTexture(nil,"OVERLAY");hueMarker:SetColorTexture(1,1,1,1);hueMarker:SetSize(4,14);f.hueMarker=hueMarker
        local function drag(frame,kind)
            local function change()
                local x,y=GetCursorPosition();local scale=frame:GetEffectiveScale()
                local u=clamp((x/scale-frame:GetLeft())/frame:GetWidth(),0,1)
                local v=clamp((y/scale-frame:GetBottom())/frame:GetHeight(),0,1)
                if kind=="h" then f.h=u else f.s,f.v=u,v end
                local p=Paint.Preferences();p.r,p.g,p.b=hsv(f.h,f.s,f.v);Paint.Publish()
            end
            frame:SetScript("OnMouseDown",function(_,button) if button=="LeftButton" then frame.dragging=true;change() end end)
            frame:SetScript("OnMouseUp",function(_,button)
                if button=="LeftButton" and frame.dragging then change();frame.dragging=false end
            end)
            frame:SetScript("OnUpdate",function() if frame.dragging then if IsMouseButtonDown("LeftButton") then change() else frame.dragging=false end end end)
            frame:SetScript("OnHide",function() frame.dragging=false end)
        end
        drag(sv,"sv");drag(hue,"h")
        C.Label(f,"Hex",13,-185,11,nil,{.937,.898,.812})
        f.hex=CreateFrame("EditBox",nil,f,"InputBoxTemplate");f.hex:SetSize(106,21);f.hex:SetPoint("TOPLEFT",202,-181.5);f.hex:SetAutoFocus(false);f.hex:SetMaxLetters(7)
        E.DockSkin.PlainField(f.hex,{role="value"});f.hex:SetFont("Fonts\\FRIZQT__.TTF",11,"");f.hex:SetTextInsets(5,5,0,0)
        f.hex:SetScript("OnEnterPressed",function(self)
            local a,b,c=self:GetText():match("^#?(%x%x)(%x%x)(%x%x)$")
            if a then local p=Paint.Preferences();p.r,p.g,p.b=tonumber(a,16)/255,tonumber(b,16)/255,tonumber(c,16)/255 end
            self:ClearFocus();Paint.Publish()
        end)
        f.hex:SetScript("OnEscapePressed",function(self) self:ClearFocus();Paint.Publish() end)
        C.Label(f,"Red, green, blue",13,-211,11,nil,{.937,.898,.812})
        f.rgb=C.Label(f,"",190,-211,12,118,{.812,.769,.671});f.rgb:SetFont("Fonts\\ARIALN.TTF",12,"");f.rgb:SetJustifyH("RIGHT")
        f.palette=E.Palettes.Build(f,13,-241,295,function()
            local p=Paint.Preferences()
            return {mode=p.mode=="overlay" and 2 or 1,color={p.r*100,p.g*100,p.b*100,p.saturation,p.transparency},spell=0}
        end,Paint.UseAppearance)
        function f.Refresh()
            local p=Paint.Preferences();local h,s,v=rgb(p.r,p.g,p.b)
            -- Gray has no recoverable hue and black has no recoverable
            -- saturation. Keep the picker coordinates while dragging either.
            f.h,f.s,f.v=s==0 and (f.h or h) or h,v==0 and (f.s or s) or s,v
            base:SetColorTexture(hsv(f.h,1,1));marker:ClearAllPoints();marker:SetPoint("CENTER",sv,"BOTTOMLEFT",f.s*sv:GetWidth(),f.v*sv:GetHeight())
            hueMarker:ClearAllPoints();hueMarker:SetPoint("CENTER",hue,"LEFT",f.h*hue:GetWidth(),0)
            if not f.hex:HasFocus() then f.hex:SetText(("#%02X%02X%02X"):format(math.floor(p.r*255+.5),math.floor(p.g*255+.5),math.floor(p.b*255+.5))) end
            f.rgb:SetText(("%d  %d  %d"):format(math.floor(p.r*255+.5),math.floor(p.g*255+.5),math.floor(p.b*255+.5)))
            if f.palette and f.palette.Refresh then f.palette:Refresh() end
        end
    end
    E.BarMenus.Toggle(Paint.picker,anchor)
end
function Paint.ToggleSpells(anchor)
    local A=E.DockAppearance;local choices={};local favorites=A.Favorites()
    for id,name in pairs(favorites) do choices[#choices+1]={tonumber(id),name,"Spell "..id} end
    table.sort(choices,function(a,b)return a[2]<b[2] end)
    E.BarMenus.Choices(anchor,"Favorite spells",280,choices,function() return Paint.Preferences().spellID end,function(id) Paint.Set("spellID",id) end,
        {empty="No favorite spells. Keep spells in the Inspector's Spell panel."})
end
local events=CreateFrame("Frame")
local whenAwake = E.WhenAwake or function(fn) fn() end
whenAwake(function() events:RegisterEvent("PLAYER_LEAVING_WORLD") end)
events:SetScript("OnEvent",function() Paint.Arm(false);Paint.pending=nil;Paint.queue={} end)
