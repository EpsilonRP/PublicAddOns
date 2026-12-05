local _, E = ...
local C={mode="tint"}
E.DockCustomize=C
local Tint,A,Skin=E.CustomizeController,E.DockAppearance,E.DockSkin
local function owner()
    local state=E.DockState.Snapshot()
    return state.target,state.record,state
end
local function title(mode)
    return ({tint="Tint",overlay="Overlay",spell="Spell"})[mode]
        ..(C.selection and (" · "..#C.selection.members.." objects") or "")
end
local function same(a,b)
    return a and b and a.spawn==b.spawn and a.context==b.context and a.world==b.world
        and E.ObjectRecords.SameGuid(a.guid,b.guid)
end
local function ownsSelection()
    if C.selection and A.SelectionCurrent(C.selection) then return true end
    if not C.selection and C.captured and same(C.captured,owner()) then return true end
    Tint.CancelPendingApply()
    return false
end
-- A selection's fields: C.summary tells which the members share (A.Summary) and C.touched
-- which the user has set since the panel opened. A mixed field shows no single value until it
-- is set, and a commit changes only the set fields, so the others keep each member's value.
local function touch(field) if C.selection and C.touched then C.touched[field]=true end end
local function mixed(field)
    return C.selection and C.summary and C.summary.mixed[field] and not (C.touched and C.touched[field]) or false
end
C.Mixed=mixed
local function selectionSummary(capture)
    local records={}
    for i,member in ipairs(capture.members) do records[i]=E.Session.observations[member.spawn] or member.record end
    return A.Summary(records)
end
local function completed(ok,record,captured,uncertain)
    if C.selection then
        if captured~=C.selection then return end
        if ok then
            -- The new records are published after this callback; read them on the next update.
            C.resummarize=true
            Tint.StopPreview(true)
        elseif not uncertain then Tint.StopPreview(false) end
        C.Refresh();return
    end
    if not same(captured,owner()) then return end
    if ok then
        local appearance=A.Read(record)
        if appearance and appearance.mode==0 then E.ApplyTintPrefill(100,100,100,0,100,nil,0,appearance.spell)
        else Tint.PrefillFromRecord(record.raw) end
        Tint.StopPreview(true)
    elseif not uncertain then Tint.StopPreview(false) end
    C.Refresh()
end
local oldStopPreview=Tint.StopPreview
Tint.StopPreview=function(keepVisual)
    C.previewPacket,C.packetBuild,C.previewWanted=nil,nil,nil
    EPSILON_EDIT_MODE_TINTPREVIEW_GROUP=nil;EPSILON_EDIT_MODE_TINTPREVIEW_GROUPREV=nil
    return oldStopPreview(keepVisual)
end
-- Names each new group payload so native compares one number per frame, not the payload.
-- Session time keeps the revision unique across a /reload.
local function nextPreviewRevision()
    C.previewSerial=((C.previewSerial or 0)+1)%1000
    return math.floor((GetTime and GetTime() or 0)*1000)*1000+C.previewSerial+1
end
-- The group packet's header, or nil when this group cannot be previewed.
local function packetHeader(capture)
    local W=E.ObjectServiceWire
    local bridge=EpsilonEditMode_ObjectService
    if not capture.group or not W or type(bridge)~="function" or not A.SelectionCurrent(capture) then return end
    local ok,caps=pcall(bridge,6,capture.world)
    if not ok or not W.Has(tonumber(caps) or 0,64) then return end
    local map=tonumber(EPSILON_EDIT_MODE_MAPID)
    if not map or map<0 or map>65535 or map~=math.floor(map) then return end
    local wide=W.Has(caps,W.Feature.WideCounts)
    if not wide and #capture.members>256 then return end
    local count=wide and W.UInt(0,2)..W.UInt(#capture.members,4) or W.UInt(#capture.members,2)
    return W.UInt(capture.world,8)..W.UInt(capture.group.generation,8)..W.UInt(map,2)..count
end
-- One member's part of the packet from the record it reads now, with that record, or nil.
local function packetMember(capture,member)
    local W=E.ObjectServiceWire
    local record=E.Session.observations[member.spawn] or member.record
    if not record or record.context~=capture.context or not E.ObjectRecords.SameGuid(record.guid,member.guid) then return end
    local appearance=A.Read(record)
    if not appearance then return end
    local bytes={}
    for _,word in ipairs(member.guid) do bytes[#bytes+1]=W.UInt(word,4) end
    bytes[#bytes+1]=W.UInt(appearance.mode,1)
    for _,channel in ipairs(appearance.color or {100,100,100,100,0}) do bytes[#bytes+1]=W.UInt(math.floor(channel+.5),1) end
    bytes[#bytes+1]=W.UInt(appearance.spell or 0,4)
    return table.concat(bytes),record
end
-- A large group's packet is built over frames, this many members a frame. It is complete only
-- as the packet one build would make now: a member whose record changed since its slice is
-- encoded again. Returns the packet, false when the group cannot be previewed, or nil while
-- the build continues.
C.PacketSlice=1024
local function groupPreviewPacket(capture)
    local build=C.packetBuild
    if not build or build.capture~=capture then build={capture=capture,pieces={},records={},next=1};C.packetBuild=build end
    local header=packetHeader(capture)
    if not header then C.packetBuild=nil;return false end
    local members=capture.members
    local last=math.min(#members,build.next+C.PacketSlice-1)
    for i=build.next,last do
        local piece,record=packetMember(capture,members[i])
        if not piece then C.packetBuild=nil;return false end
        build.pieces[i],build.records[i]=piece,record
    end
    build.next=last+1
    if last<#members then return nil end
    for i,member in ipairs(members) do
        if (E.Session.observations[member.spawn] or member.record)~=build.records[i] then
            local piece,record=packetMember(capture,member)
            if not piece then C.packetBuild=nil;return false end
            build.pieces[i],build.records[i]=piece,record
        end
    end
    C.packetBuild=nil
    return header..table.concat(build.pieces)
end
local oldPublish=Tint.Publish
Tint.Publish=function()
    if C.selection then
        if not A.SelectionCurrent(C.selection) then Tint.StopPreview(false);return end
        if not C.previewPacket then
            local packet=groupPreviewPacket(C.selection)
            -- Still building: the panel's update publishes once the packet is complete.
            if packet==nil then C.previewWanted=true;return end
            C.previewPacket,C.previewWanted=packet or nil,nil
            C.previewRevision=C.previewPacket and nextPreviewRevision() or nil
        end
        if not C.previewPacket then Tint.StopPreview(false);return end
        EPSILON_EDIT_MODE_TINTPREVIEW_GROUP=C.previewPacket;EPSILON_EDIT_MODE_TINTPREVIEW_GROUPREV=C.previewRevision
    else EPSILON_EDIT_MODE_TINTPREVIEW_GROUP=nil;EPSILON_EDIT_MODE_TINTPREVIEW_GROUPREV=nil end
    return oldPublish()
end
-- A colour commit for a multi-selection applies only the fields the user set; a spell, one
-- object and a saved group take the whole appearance.
local function submit(desired)
    if C.selection then
        local fields
        if C.touched and desired.mode~=0 then fields={};for field in pairs(C.touched) do fields[field]=true end end
        return A.SubmitSelection(C.selection,desired,completed,nil,fields)
    end
    return A.Submit(desired,completed)
end
function C.OpenSelection()
    local captured=A.CaptureSelection()
    if not captured or not E.EnsureTintPanel then return false end
    if C.frame and C.frame:IsShown() then E.HideTintPanel() end
    local p=E.EnsureTintPanel()
    C.nextSelection=captured
    -- Each field shared by every member starts at that value; a mixed one starts at the
    -- paint defaults, which apply only once the user sets that field.
    local summary=selectionSummary(captured);C.nextSummary=summary
    local paint=E.PaintBehavior and E.PaintBehavior.Preferences()
    local color=paint and {math.floor(paint.r*100+.5),math.floor(paint.g*100+.5),math.floor(paint.b*100+.5),paint.saturation,paint.transparency} or {100,100,100,100,0}
    -- A saved group opens at a colour only when every member shares the whole appearance.
    local fieldwise=not captured.group or not summary.any
    if fieldwise then for i=1,5 do if summary.color[i] then color[i]=summary.color[i] end end end
    C.mode=fieldwise and summary.mode==2 and "overlay" or "tint"
    E.ApplyTintPrefill(color[1],color[2],color[3],color[5],color[4],C.mode,0,0)
    Tint.StopPreview(false)
    if E.PaintBehavior then E.PaintBehavior.Arm(false) end
    EPSILON_EDIT_MODE_TINTMODE=1;p:Show();return true
end
-- Every colour gesture (picker, hue, hex, RGB fields, palette and eyedropper) sets the RGB.
local oldSetRGB=Tint.SetRGB
Tint.SetRGB=function(...) touch("rgb");return oldSetRGB(...) end
local oldPointer=Tint.Pointer
Tint.Pointer=function(...) touch("rgb");return oldPointer(...) end
local oldCommit=Tint.ServerCommit
Tint.ServerCommit=function()
    if not E.DockState.Enabled() then return oldCommit() end
    if not ownsSelection() then return false end
    if C.selection then Tint.Publish() end
    local queued=submit({mode=Tint.mode=="overlay" and 2 or 1,spell=0,color={Tint.r,Tint.g,Tint.b,Tint.s,Tint.t}})
    if not queued then Tint.StopPreview(false) end
    return queued
end
function C.Clear()
    if not ownsSelection() then return false end
    if C.selection then return A.ClearSelection(C.selection,"color",completed) end
    local _,record=owner()
    local appearance=A.Read(record)
    return appearance and submit(appearance.mode==0 and appearance or {mode=0,spell=0})
end
function C.RemoveSpell()
    if not ownsSelection() then return false end
    if C.selection then return A.ClearSelection(C.selection,"spell",completed) end
    local _,record=owner()
    local appearance=A.Read(record)
    return appearance and submit(appearance.mode~=0 and appearance or {mode=0,spell=0})
end
function C.ApplySpell()
    if not ownsSelection() then return false end
    local id=A.SpellID(C.spell:GetText(),true)
    if not id then
        if E.Feedback then E.Feedback.Warning("Enter a whole spell ID, or 0 to remove it.") end
        return false
    end
    if id==0 then return C.RemoveSpell() end
    return submit({mode=0,spell=id})
end
function C.Select(mode,apply)
    if not C.frame or (mode~="tint" and mode~="overlay" and mode~="spell") then return false end
    -- The tab already shown sets nothing, so a click on it commits nothing.
    if mode==C.mode and not mixed("mode") then apply=false end
    C.mode=mode
    if apply and mode~="spell" then touch("mode") end
    C.frame.title:SetText(title(mode))
    if mode=="spell" then Tint.SetEyedropper(false);Tint.CancelPendingApply()
    else Tint.SetMode(mode,apply) end
    for _,widget in ipairs(C.colorWidgets) do widget:SetShown(mode~="spell") end
    C.spellBody:SetShown(mode=="spell")
    C.frame.PaintModeTabs();C.Refresh()
    return true
end
function C.Refresh()
    if not C.frame or not C.frame:IsShown() then return end
    local target,record,state=owner()
    local appearance=A.Read(record)
    local spellText=appearance and appearance.spell>0 and ("Current spell: "..appearance.spell) or "No spell applied"
    if C.current:GetText()~=spellText then C.current:SetText(spellText) end
    local active=not A.pending and not A.batch and not state.busy and not InCombatLockdown()
        and (C.selection and A.SelectionCurrent(C.selection) or not C.selection and target and appearance and not target.isGroup and state.multiCount<2)
    if C.selection then
        C.frame.title:SetText(title(C.mode))
        local count=#C.selection.members;local summary=C.summary
        C.current:SetText(summary and summary.mixed.spell and ("Spells differ · apply to "..count.." objects")
            or summary and summary.mode==0 and summary.spell and summary.spell>0 and ("Spell "..summary.spell.." on all "..count.." objects")
            or ("Apply to "..count.." objects"))
    end
    if C.palette then C.palette:Refresh() end
    C.frame.eye:SetEnabled(not not active)
    for _,button in ipairs(C.actions) do button:SetEnabled(not not active) end
    for _,widget in ipairs({C.frame.sv,C.frame.hue,C.frame.hex,C.frame.clear,C.frame.satS,C.frame.transS}) do
        if widget.EnableMouse then widget:EnableMouse(not not active) end
    end
    for _,field in ipairs(C.frame.rgb) do field:SetEnabled(not not active) end
    C.frame.hex:SetEnabled(not not active);C.spell:SetEnabled(not not active)
    C.frame.clear:SetEnabled(not not active)
    for _,slider in ipairs({C.frame.satS,C.frame.transS}) do
        local low,high=slider==C.frame.satS and 20 or 0,100;local value=slider:GetValue()
        slider:SetEnabled(not not active)
        slider.LeftArrow:SetEnabled(not not active and value>low)
        slider.RightArrow:SetEnabled(not not active and value<high)
    end
    for _,row in ipairs(C.favoriteRows or {}) do row.pick:SetEnabled(not not active) end
    C.PaintMixed()
    if C.favoriteID~=tonumber(C.spell:GetText()) then
        C.favoriteID=tonumber(C.spell:GetText())
        for _,row in ipairs(C.favoriteRows or {}) do Skin.SetSelected(row.pick,C.favoriteID==row.id) end
    end
end
-- A mixed field shows no single value: blank RGB fields, "Mixed" in Hex and beside a slider
-- whose thumb is hidden, no picker marks and no selected mode tab, until the user sets it.
function C.PaintMixed()
    local p=C.frame
    if not p or not p.satS then return end
    local rgb=mixed("rgb")
    if rgb or p.rgbMixedShown then
        if p.svMark then p.svMark:SetShown(not rgb) end
        if p.hueMark then p.hueMark:SetShown(not rgb) end
        p.rgbMixedShown=rgb
    end
    if rgb then
        if not p.hex:HasFocus() then p.hex:SetText("Mixed") end
        for _,field in ipairs(p.rgb) do if not field:HasFocus() then field:SetText("") end end
    end
    for field,slider in pairs({s=p.satS,t=p.transS}) do
        local unset=mixed(field)
        -- Once set, a slider shows its own value again, as it does for one object.
        if unset or slider.mixedShown then
            local thumb=slider:GetThumbTexture()
            if thumb then thumb:SetAlpha(unset and 0 or 1) end
            if slider.ValueText then
                slider.ValueText:SetText(unset and "Mixed" or (math.floor((tonumber(slider:GetValue()) or 0)+.5).."%"))
            end
            slider.mixedShown=unset
        end
    end
end
function C.Attach(p)
    if C.frame then return end
    C.frame=p
    local refresh=Tint.Refresh
    if refresh then Tint.Refresh=function(...) refresh(...);C.PaintMixed() end end
    if p.PaintModeTabs then
        local paintTabs=p.PaintModeTabs
        p.PaintModeTabs=function(...)
            paintTabs(...)
            if mixed("mode") and C.mode~="spell" then for _,tab in pairs(p.modeTabs or {}) do E.BarChips.SetSelected(tab,false) end end
        end
    end
    -- A slider press, an arrow press or a dragged value sets that field for every member.
    for field,slider in pairs({s=p.satS,t=p.transS}) do
        local function set()
            local wasMixed=mixed(field)
            touch(field)
            if wasMixed then C.PaintMixed() end
        end
        slider:HookScript("OnMouseDown",set)
        slider:HookScript("OnValueChanged",function() if not Tint.suppress then set() end end)
        if slider.LeftArrow then slider.LeftArrow:HookScript("OnMouseDown",set) end
        if slider.RightArrow then slider.RightArrow:HookScript("OnMouseDown",set) end
    end
    -- Enter in a blank (mixed) RGB field keeps every member's colour instead of applying zero.
    for _,field in ipairs(p.rgb or {}) do
        local enter=field:GetScript("OnEnterPressed")
        field:SetScript("OnEnterPressed",function(self,...)
            if mixed("rgb") and (self:GetText() or "")=="" then self:ClearFocus();C.PaintMixed();return end
            if enter then return enter(self,...) end
        end)
    end
    C.colorWidgets={p.sv:GetParent(),p.hue:GetParent(),p.hexLab,p.hex,p.eye,p.clear,p.satS.Group,p.transS.Group}
    if E.Palettes then
        C.palette=E.Palettes.Build(p,18,-187,232,function()
            return {mode=Tint.mode=="overlay" and 2 or 1,color={Tint.r,Tint.g,Tint.b,Tint.s,Tint.t},spell=0}
        end,function(value)
            if not ownsSelection() then return end
            Tint.SetRGB(value.color[1],value.color[2],value.color[3],false);Tint.ServerCommit()
        end)
        C.colorWidgets[#C.colorWidgets+1]=C.palette
    end
    for _,field in ipairs(p.rgb) do C.colorWidgets[#C.colorWidgets+1]=field end
    for _,label in ipairs(p.rgbLabels) do C.colorWidgets[#C.colorWidgets+1]=label end
    C.spellBody=CreateFrame("Frame",nil,p);C.spellBody:SetPoint("TOPLEFT",18,-42);C.spellBody:SetSize(232,322)
    local body=C.spellBody
    Skin.Text(body,"Spell ID",0,-4,11,nil,"body")
    C.spell=Skin.Field(body,nil,56,0,92,function() return C.spellID or "" end,function(value) C.spellID=value;C.ApplySpell() end,{height=20})
    C.spell:SetMaxLetters(10)
    C.spell:HookScript("OnTextChanged",function(self,user) if user then C.spellID=self:GetText() end end)
    local apply=E.BarChips.Button(body,"Apply",166,0,66,C.ApplySpell,{height=24,fontSize=11,center=true,padding=3})
    apply:SetSelected(true)
    local remove=E.BarChips.Button(body,"Remove",166,-32,66,C.RemoveSpell,{height=24,fontSize=11,center=true,padding=3})
    C.actions={apply,remove}
    C.current=Skin.Text(body,"",0,-38,10,156,"soft")
    Skin.Section(body,"Favorites",0,-66,232)
    local well=CreateFrame("Frame",nil,body,"BackdropTemplate");well:SetPoint("TOPLEFT",0,-94);well:SetSize(232,154)
    well:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8",edgeFile="Interface\\Buttons\\WHITE8X8",edgeSize=1})
    well:SetBackdropColor(.045,.04,.035,.95);well:SetBackdropBorderColor(.72,.54,.24,.36)
    local scroll=CreateFrame("ScrollFrame",nil,well)
    scroll:SetPoint("TOPLEFT",4,-4);scroll:SetPoint("BOTTOMRIGHT",-4,4)
    local list=CreateFrame("Frame",nil,scroll);list:SetWidth(216);list:SetHeight(146);scroll:SetScrollChild(list)
    Skin.ScrollFrame(scroll,list,{step=28})
    C.favoriteScroll=scroll
    local empty=Skin.Text(list,"Save spells you use often, then click one to apply it.",4,-8,10,190,"muted")
    C.favoriteRows={}
    local function refreshFavorites()
        local choices={}
        for key,name in pairs(A.Favorites()) do local id=A.SpellID(key)
            if id and type(name)=="string" then choices[#choices+1]={id,name} end
        end
        table.sort(choices,function(a,b) return a[1]<b[1] end)
        empty:SetShown(#choices==0)
        for _,r in ipairs(C.favoriteRows) do r.pick:Hide();r.remove:Hide() end
        for i,d in ipairs(choices) do
            local r=C.favoriteRows[i]
            if not r then
                r={};C.favoriteRows[i]=r
                r.pick=Skin.Nav(list,"",0,-1-(i-1)*28,184,function()
                    C.favoriteID=r.id;C.spellID=tostring(r.id);C.spell:SetText(C.spellID)
                    C.favoriteName=r.name;C.ApplySpell();Skin.Refresh(body)
                end)
                r.remove=CreateFrame("Button",nil,list);r.remove:SetSize(19,26);r.remove:SetPoint("TOPLEFT",184,-1-(i-1)*28)
                local close=Skin.Text(r.remove,"×",3,-5,14,16,"soft")
                r.remove:SetScript("OnClick",function() A.RemoveFavorite(r.id);refreshFavorites() end)
                r.remove:SetScript("OnEnter",function() close:SetTextColor(1,.82,0) end)
                r.remove:SetScript("OnLeave",function() close:SetTextColor(.86,.84,.8) end)
                Skin.Tooltip(r.remove,"Remove favorite")
            end
            r.id,r.name=d[1],d[2];r.pick.label:SetText(d[2]:gsub("|","||"));r.pick.label:SetWidth(164)
            if not r.tip then Skin.Tooltip(r.pick,function() return r.name:gsub("|","||").." ("..r.id..")" end);r.tip=true end
            r.pick:Show();r.remove:Show();Skin.SetSelected(r.pick,C.favoriteID==r.id)
        end
        list:SetHeight(math.max(146,#choices*28))
        if scroll.RefreshScroll then scroll:RefreshScroll() end
    end
    C.RefreshFavorites=refreshFavorites
    Skin.Text(body,"Name",0,-270,11,nil,"body")
    local saveFavorite
    local nameField=Skin.Field(body,nil,56,-266,92,function() return C.favoriteName or "" end,
        function(v) C.favoriteName=v;saveFavorite() end,{maxLetters=60,height=20})
    nameField:HookScript("OnTextChanged",function(self,user) if user then C.favoriteName=self:GetText() end end)
    saveFavorite=function()
        local id=A.SpellID(C.spell:GetText());local name=nameField:GetText()
        if name=="" and id and type(GetSpellInfo)=="function" then name=GetSpellInfo(id) end
        if not A.Favorite(id,name) then
            if E.Feedback then E.Feedback.Warning("Enter a spell ID. Up to 64 favorites can be saved.") end
        else C.favoriteID=id end
        refreshFavorites();C.Refresh()
    end
    E.BarChips.Button(body,"Save",166,-266,66,saveFavorite,{height=24,fontSize=11,center=true,padding=3})
    refreshFavorites()
    local refreshedAt,refreshed=nil,{}
    p:HookScript("OnShow",function()
        refreshedAt=nil
        if E.DockUI then E.DockUI.ClosePopup() end
        local target,record=owner()
        C.selection=C.nextSelection;C.nextSelection=nil
        -- A saved group keeps its whole-tint edit, which its live preview shows on every member;
        -- a multi-selection has no preview, and edits field by field.
        local fieldwise=C.selection and not C.selection.group
        C.summary=fieldwise and C.nextSummary or nil;C.nextSummary=nil;C.touched=fieldwise and {} or nil;C.resummarize=nil
        C.captured=target and {spawn=target.spawn,context=target.context,world=target.world,guid={unpack(target.guid)}} or nil
        local appearance=A.Read(record)
        C.spellID=appearance and tostring(appearance.spell or 0) or ""
        if C.summary then
            C.spellID=not C.summary.mixed.spell and C.summary.spell and C.summary.spell>0 and tostring(C.summary.spell) or ""
        end
        A.status=nil
        local dock=E.DockState.Enabled()
        E.SetEscapeCapture(p,true)
        p:SetHeight(dock and 437 or 400)
        if E.LayoutFrames and E.LayoutFrames.Active() then p:SetParent(E.LayoutFrames.Ensure());p:SetScale(1)
        else p:SetParent(UIParent);p:SetScale(1) end
        if dock and E.DockInspector.frame then
            local inspector=E.DockInspector.frame
            local ratio=inspector:GetEffectiveScale()/p:GetEffectiveScale()
            local left=inspector:GetLeft()
            p:ClearAllPoints()
            if left and left*ratio-p:GetWidth()-12<8 then p:SetPoint("BOTTOMLEFT",inspector,"BOTTOMRIGHT",12,0)
            else p:SetPoint("BOTTOMRIGHT",inspector,"BOTTOMLEFT",-12,0) end
        end
        refreshFavorites();Skin.Refresh(body);C.Select(C.mode,false)
    end)
    p:HookScript("OnUpdate",function()
        local target,record=owner()
        if C.selection then
            if not A.SelectionCurrent(C.selection) then E.HideTintPanel();return end
            -- After an applied edit, the fields it set are shared; the rest stay as they were.
            if C.resummarize and C.touched and not A.pending and not A.batch then
                C.resummarize=nil;C.summary=selectionSummary(C.selection);C.touched={}
                if Tint.Refresh then Tint.Refresh() end
            end
        elseif C.captured and not same(C.captured,target) then E.HideTintPanel();return end
        -- A large group's preview packet is built a slice per frame after it was asked for.
        if C.previewWanted and C.selection and not C.previewPacket then Tint.Publish() end
        -- Ownership is checked every frame; the full refresh runs at 10 Hz or when its target,
        -- record or pending edit changes.
        local now=GetTime()
        if refreshedAt and now-refreshedAt<.1 and refreshed.target==target and refreshed.record==record
            and refreshed.pending==A.pending and refreshed.batch==A.batch and refreshed.status==A.status then return end
        refreshedAt=now
        refreshed.target,refreshed.record,refreshed.pending,refreshed.batch,refreshed.status=target,record,A.pending,A.batch,A.status
        C.Refresh()
    end)
    p:HookScript("OnHide",function()
        C.captured=nil;C.selection=nil;C.summary=nil;C.touched=nil;C.resummarize=nil
        -- A selection opened while the panel was already shown (no OnShow took it) goes too.
        C.nextSelection,C.nextSummary=nil,nil
        C.packetBuild,C.previewWanted=nil,nil
        Tint.CancelPendingApply();Tint.SetEyedropper(false);E.SetEscapeCapture(p,false)
    end)
    p.close=Skin.Close(p,E.HideTintPanel)
    p.close:SetFrameLevel(p:GetFrameLevel()+3)
    p:EnableKeyboard(true);p:SetPropagateKeyboardInput(true)
    p:SetScript("OnKeyDown",function(self,key)
        self:SetPropagateKeyboardInput(key~="ESCAPE")
        if key=="ESCAPE" then
            if EPSILON_EDIT_MODE_EYEDROP==1 then Tint.SetEyedropper(false)
            else E.HideTintPanel() end
        end
    end)
    C.Select("tint",false)
end
