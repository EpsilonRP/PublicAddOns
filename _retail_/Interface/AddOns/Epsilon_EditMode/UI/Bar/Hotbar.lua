local _, E = ...
local H={slots={}}
E.Hotbar=H
local C,M=E.BarChips,E.BarMenus
local function copy(value)
    if type(value)~="table" then return value end
    local result={};for k,v in pairs(value) do result[k]=copy(v) end;return result
end
function H.Preferences() return M.NormalizeGroups(E.LayoutFrames.Preferences().hotbar,"Group 1") end
function H.Active() return M.Group(H.Preferences()) end
function H.SetSlot(slot,value)
    if slot<1 or slot>10 or slot~=math.floor(slot) then return false end
    if value and (type(value)~="table" or not tonumber(value.fileid) or tonumber(value.fileid)<=0) then return false end
    H.Active().slots[slot]=copy(value);H.CancelSample();H.Refresh();return true
end
function H.CancelSample()
    H.sampling=nil
    if E.RefreshLayoutsEscape then E.RefreshLayoutsEscape() end
end
function H.Sample(slot)
    if not E.IsEditMode() or not E.LayoutsRuntime.ReadyToChange() then return false end
    E.LayoutsRuntime.SetBehavior("select",false)
    H.sampling={slot=slot,group=H.Active().id,world=E.Session.world,context=E.GetOperationContext(),generation=E.GetSelectionToken()}
    E.Feedback.Info("Click a world object to keep its turn, size, paint and visibility in this slot. Escape cancels.")
    if E.RefreshLayoutsEscape then E.RefreshLayoutsEscape() end
    return true
end
-- An object's visibility range in yards, as the Inspector edits it: -1 always visible, 0 the default.
local function visibilityRange(value)
    value=tonumber(value)
    if value and value==math.floor(value) and value>=-1 and value<=2147483647 then return value end
end
function H.Record(record)
    if not record or not record.raw then return end
    local raw=record.raw;local fileid=tonumber(record.fileID or raw[4]);local entry=tonumber(record.entry or raw[2])
    if not fileid or fileid<=0 or not entry or entry<=0 then return end
    local pose={rx=tonumber(record.rx or raw[9]) or 0,ry=tonumber(record.ry or raw[10]) or 0,
        rz=tonumber(record.rz or raw[11]) or 0,scale=tonumber(record.scale or raw[18]) or 1}
    local appearance=E.DockAppearance.Read(record)
    if not appearance then return end
    return H.NormalizeRecipe({kind="world-object",fileid=fileid,entry=entry,name=E.DeleteUndo:Label(record),
        pose=pose,appearance=copy(appearance),visibility=visibilityRange(record.visibility)})
end
function H.NormalizeRecipe(value)
    if type(value)~="table" or type(value.pose)~="table" then return end
    local entry,fileid=tonumber(value.entry),tonumber(value.fileid)
    if not entry or entry<=0 or entry>=4294967296 or entry~=math.floor(entry)
        or not fileid or fileid<=0 or fileid>=4294967296 or fileid~=math.floor(fileid) then return end
    local pose={}
    for _,key in ipairs({"rx","ry","rz","scale"}) do
        local n=tonumber(value.pose[key]);if not n or n~=n or math.abs(n)>36000 then return end;pose[key]=n
    end
    if pose.scale<.001 or pose.scale>50 then return end
    local appearance=E.DockAppearance.Normalize(value.appearance);if not appearance then return end
    -- A slot kept before visibility was saved has none, and places with the default.
    local visibility=visibilityRange(value.visibility)
    if value.visibility~=nil and not visibility then return end
    return {entry=entry,fileid=fileid,name=tostring(value.name or "Object"):sub(1,200),pose=pose,appearance=appearance,visibility=visibility,kind="world-object"}
end
-- A long binding (Ctrl-Shift-0) shrinks to stay inside its 54-unit slot, with every modifier kept.
local function slotKey(label,value)
    value=value or ""
    if label.slotKey==value then return end
    label.slotKey=value;C.SetText(label,value)
    E.DockSkin.Font(label,9.5,"numeric");label:SetWidth(0)
    if label:GetStringWidth()>48 then E.DockSkin.Font(label,7.5,"numeric") end
    label:SetWidth(48)
end
function H.Pump()
    local sample=H.sampling;if not sample then return end
    if not E.IsEditMode() or E.Session.world~=sample.world or not E.ContextMatches(sample.context) then H.CancelSample();return end
    local state=E.DockState.Snapshot();local target=state.target
    if target and target.generation~=sample.generation and not state.busy and state.multiCount<=1 and state.record then
        local value=H.Record(state.record);local group=M.Group(H.Preferences(),sample.group)
        if value and group then group.slots[sample.slot]=value;H.CancelSample();E.Feedback.Success("Kept "..value.name.." in the object hotbar.") end
    end
end
function H.FromCatalogue(payload)
    if type(payload)~="table" or payload.kind~="catalogue-object" then return end
    local data=E.Cat and E.Cat.Data
    if not data then return end
    local fid,did,name=data.Get(payload.recordIndex)
    if tonumber(fid)~=tonumber(payload.fileid) or tonumber(did)~=tonumber(payload.displayid) then return end
    return {kind="catalogue-object",fileid=tonumber(fid),displayid=tonumber(did),name=name or payload.name,icon=payload.icon}
end
function H.Resolve(value)
    local data=E.Cat and E.Cat.Data
    if not data or not data.IsReady() then return nil,"The catalogue is still loading." end
    local indices=data.GetFileIndices and data.GetFileIndices(value.fileid) or {}
    for _,idx in ipairs(indices) do local fid,did=data.Get(idx);if fid==value.fileid and (value.entry or did==value.displayid) then return idx end end
    local idx=data.GetIndexByFileID(value.fileid)
    if idx and value.entry then return idx end
    return nil,"This saved object is not in the current catalogue."
end
function H.Use(slot)
    if InCombatLockdown() then return false end
    local value=H.Active().slots[slot]
    if not value then return H.Sample(slot) end
    if not E.IsEditMode() or not E.LayoutsRuntime.ReadyToChange() then return false end
    local idx,reason=H.Resolve(value)
    if not idx then E.Feedback.Info(reason);return false end
    H.CancelSample()
    local recipe=value.entry and H.NormalizeRecipe(value)
    if value.entry and not recipe then E.Feedback.Warning("This saved object is incomplete. Sample it again.");return false end
    return E.Cat.Spawn.BeginPlacement(idx,{recipe=recipe})
end
-- The third result says whether this placement's scale was chosen (a saved object's own, or
-- Spawn Randomization's). Without one an Interactable pick leaves its size to the server.
function H.PlacementSeed(_,options)
    -- Clear a prior request before deciding whether this placement has a seed.
    EPSILON_EDIT_MODE_PLACESEEDSEQ=0
    EPSILON_EDIT_MODE_PLACERESEED=0
    EPSILON_EDIT_MODE_PLACECAMERAFACING_IN=0
    local recipe=options and options.recipe
    -- An Interactable whose template size is known starts there; that is not a chosen scale.
    local size=not recipe and options and tonumber(options.size)
    local pose=recipe and copy(recipe.pose) or {rx=0,ry=0,scale=size and size>=.001 and size<=50 and size or 1}
    local customized,scaleChosen=recipe~=nil,recipe~=nil
    if not recipe and E.GrabTransform then
        local chosen,reason,sample=E.GrabTransform.PreparePose(pose)
        if not chosen then return nil,reason end
        pose=chosen
        scaleChosen=sample~=nil and sample.scale~=nil
        customized=(sample and (sample.z~=nil or sample.scale~=nil))
            or pose.rz~=nil or pose.scale~=1
    end
    -- An ordinary pick leaves its starting yaw to the native render camera.
    if not customized then return pose,nil,scaleChosen end
    local cameraFacing=pose.rz==nil
    local seq=(tonumber(EPSILON_EDIT_MODE_PLACEBEGINSEQ) or 0)+1
    EPSILON_EDIT_MODE_PLACEYAW_IN=pose.rz or 0;EPSILON_EDIT_MODE_PLACERX_IN=pose.rx;EPSILON_EDIT_MODE_PLACERY_IN=pose.ry
    EPSILON_EDIT_MODE_PLACECAMERAFACING_IN=cameraFacing and 1 or 0
    EPSILON_EDIT_MODE_PLACESCALE_IN=pose.scale;EPSILON_EDIT_MODE_PLACESEEDSEQ=seq
    EPSILON_EDIT_MODE_PLACERESEED=1
    return pose,nil,scaleChosen
end
-- The second result says whether Spawn Randomization chose this stamp's scale.
function H.RepeatSeed(options,beginSeq,stamp,pose)
    local scaleChosen=false
    if not (options and options.recipe) then
        local nextPose,reason,sample=E.GrabTransform.PreparePose(pose)
        if not nextPose then E.Feedback.Warning(reason);return false end
        pose=nextPose
        scaleChosen=sample~=nil and sample.scale~=nil
    end
    -- A repeat owns the final placed yaw, including wheel/target alignment.
    EPSILON_EDIT_MODE_PLACECAMERAFACING_IN=0
    EPSILON_EDIT_MODE_PLACERX_IN=pose.rx;EPSILON_EDIT_MODE_PLACERY_IN=pose.ry
    EPSILON_EDIT_MODE_PLACEYAW_IN=pose.rz;EPSILON_EDIT_MODE_PLACESCALE_IN=pose.scale
    EPSILON_EDIT_MODE_PLACEUPDATEBEGINSEQ=beginSeq;EPSILON_EDIT_MODE_PLACEUPDATESEEDSEQ=stamp
    return true,scaleChosen
end
function H.Ensure()
    if H.frame then return H.frame end
    local f=CreateFrame("Frame","EpsilonEditModeObjectHotbar",E.LayoutFrames.Ensure(),"BackdropTemplate");H.frame=f
    local size, gap, left = E.Cat.CompactPreviews.SIZE, 4, 189
    local divider = left + 10 * (size + gap) + 4
    local clipboard = divider + 9
    f:SetSize(clipboard + size + 11, size + 8);f:EnableMouse(true);C.Surface(f,"strip")
    H.previews=E.HotbarPreviews.Create(f)
    H.group=C.Button(f,"Group 1",11,-(size + 8 - 30) / 2,170,function()
        local p=H.Preferences();local _,i=M.Group(p);p.active=p.groups[i%#p.groups+1].id;H.Refresh()
    end,{height=30,glyph="catalogue",glyphSize=18,menu=function(anchor) M.Groups(anchor,"Hotbar groups",H.Preferences(),H.Refresh) end,
        tooltip=function() return H.Active().name end,help="The hotbar group shown. Each group keeps its own ten slots."})
    H.group.Label:ClearAllPoints();H.group.Label:SetPoint("LEFT",34,0)
    C.Divider(f,divider,-11,size - 14)
    for slot=1,10 do
        local b=C.Button(f,"",left+(slot-1)*(size+gap),-4,size,function(_,mouse)
            if mouse=="RightButton" then H.SetSlot(slot,nil) else H.Use(slot) end
        end,{height=size,kind="slot"})
        b.Object=C.Glyph(b,"object",22,0,0);b.Object:ClearAllPoints();b.Object:SetPoint("CENTER")
        local overlay=CreateFrame("Frame",nil,b);overlay:SetAllPoints();overlay:SetFrameLevel(b:GetFrameLevel()+2);overlay:EnableMouse(false)
        b.Preview=H.previews:Add(b,b.Object)
        b.Key=C.Label(overlay,"",3,-2,9.5,48);E.DockSkin.Font(b.Key,9.5,"numeric")
        b.Badge=overlay:CreateTexture(nil,"OVERLAY");b.Badge:SetSize(8,8);b.Badge:SetPoint("BOTTOMLEFT",3,3)
        -- The title names the slot's key; the text says what the slot does, not how to click it.
        local function tip(self)
            local value=H.Active().slots[slot]
            local copy=E.FormatBindingKey(E.GetModifierBinding("duplicate"))
            GameTooltip:SetOwner(self,"ANCHOR_TOP")
            local name=value and E.ObjectRecords.ShownName(value.fileid,value.name)
            GameTooltip:SetText(E.DockState.Titled(name or "Keep a world object",E.DockState.Key("hotbar"..slot)))
            GameTooltip:AddLine(value and ("Places this object."..(copy~="" and (" Hold "..copy.." to keep placing.") or ""))
                or "Keeps a world object's turn, size, paint and visibility to place again.",.8,.76,.65,true)
            GameTooltip:Show()
        end
        b.layoutsTooltipRefresh=tip
        b:SetScript("OnEnter",function(self)
            self.layoutsHover=true;self:RefreshSurface()
            tip(self)
        end)
        b:HookScript("OnLeave",function() GameTooltip:Hide() end)
        H.slots[slot]=b
        if E.Cat and E.Cat.CollectionDrag then
            E.Cat.CollectionDrag.RegisterTarget("editmode-hotbar-"..slot,b,function(payload) return H.FromCatalogue(payload)~=nil end,
                function(payload) local value=H.FromCatalogue(payload);if value then return H.SetSlot(slot,value) end end)
        end
    end
    local clip=C.Button(f,"",clipboard,-4,size,function() E.PasteClipboard() end,{height=size,kind="slot",tooltip=E.DockState.KeyedTitle("Clipboard","paste"),help="The object you copied, ready to paste."})
    local overlay=CreateFrame("Frame",nil,clip);overlay:SetAllPoints();overlay:SetFrameLevel(clip:GetFrameLevel()+2);overlay:EnableMouse(false)
    clip.Glyph=C.Glyph(clip,"object",22,0,0);clip.Glyph:ClearAllPoints();clip.Glyph:SetPoint("CENTER")
    clip.Badge=C.Glyph(overlay,"clipboard",14,0,0);clip.Badge:ClearAllPoints();clip.Badge:SetPoint("BOTTOMRIGHT",-3,3);clip.Key=C.Label(overlay,"Ctrl-V",2,-2,8,48);H.clip=clip
    E.DockSkin.Font(clip.Key,9.5,"numeric")
    clip.Preview=H.previews:Add(clip,clip.Glyph)
    E.LayoutFrames.Register("hotbar",f,{title="Object hotbar",position=function(sw,_,w) return (sw-w)/2,70 end})
    return f
end
function H.Refresh()
    if not E.db or not E.LayoutFrames.Active() then return end
    local p=E.LayoutFrames.Preferences();local f=H.Ensure();f:SetShown(p.hotbarShown and (E.IsEditMode() or E.IsMenuOpen()))
    -- A slot key starts a sample with the hotbar hidden too, so it finishes or cancels here.
    H.Pump()
    if not f:IsShown() then return end
    local group=M.Group(H.Preferences())
    C.FitName(H.group.Label,group.name,106)
    for slot,b in ipairs(H.slots) do
        local value=group.slots[slot];H.previews:Set(b.Preview,value)
        slotKey(b.Key,E.DockState.Key("hotbar"..slot));b:SetSelected(H.sampling and H.sampling.group==group.id and H.sampling.slot==slot)
        C.SetShown(b.Badge,value and value.kind=="world-object")
        if value and value.appearance and value.appearance.color then
            local c=value.appearance.color
            if b.badgeR~=c[1] or b.badgeG~=c[2] or b.badgeB~=c[3] then
                b.badgeR,b.badgeG,b.badgeB=c[1],c[2],c[3];b.Badge:SetColorTexture(c[1]/100,c[2]/100,c[3]/100,1)
            end
        elseif b.badgeR~="empty" then b.badgeR,b.badgeG,b.badgeB="empty",nil,nil;b.Badge:SetColorTexture(1,.82,0,1) end
    end
    slotKey(H.clip.Key,E.DockState.Key("paste"))
    C.SetEnabled(H.clip,E.Clipboard and E.Clipboard.source~=nil);H.clip:SetSelected(E.Clipboard and E.Clipboard.source~=nil)
    H.previews:Set(H.clip.Preview,E.Clipboard and E.Clipboard.source)
end
