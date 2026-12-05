local _, E = ...
local Bar={menus={},tools={},behaviors={},trays={},width=1418.46875,trayWidth=728.46875}
E.BarUI=Bar
-- Packed images are drawn from their sprite sheet (the Catalogue's Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = E.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetCoord(texture, ...) local s = E.Sheets; if s then return s.TexCoord(texture, ...) end return texture:SetTexCoord(...) end
local Chips,Skin,Menus,State=E.BarChips,E.DockSkin,E.BarMenus,E.DockState
local function cfg(id) return E.DockConfig.Find(id) end
local function get(id) local r=cfg(id);return r and r.get() end
local function set(id,value) local r=cfg(id);if r then E.DockConfig.Set(r,value) end end
-- A bar refresh hands its own snapshot to the snap step's tool and its field getter. A state
-- left by an aborted refresh is not used after its frame.
local function snapTool(state)
    local shared=Bar.refreshState and Bar.refreshing==(GetTime and GetTime() or 0) and Bar.refreshState
    local tool=(state or shared or State.Snapshot()).tool
    return tool=="rotate" and "rotationStep" or tool=="scale" and "scale" or "move"
end
-- Snap has no scale step of its own: with the Scale tool the chip shows Precision's step, read-only.
local function scaleStep() return E.LiteControls.GetScaleStep() end
local function snapValue()
    local tool=snapTool()
    if tool=="scale" then return scaleStep() end
    return tool=="move" and E.LayoutsSnapping.Snapshot().steps[1] or get(tool)
end
local function setSnapValue(value)
    local tool=snapTool()
    if tool=="scale" then return false end
    if tool=="move" then return E.LayoutsSnapping.SetAllSteps(value) end
    return set(tool,value)
end
function Bar.SnapValue() return snapValue() end
function Bar.SetSnapValue(value) return setSnapValue(value) end
-- Choices the bar's popovers and the Gizmo Dial's panels (WheelPanels.lua) share.
Bar.choices={
    precision={{"standard","Standard","15 degrees; 1.1x scale per notch."},{"precise","Precise","1 degree; 1.01x scale per notch."},
        {"custom","Custom","Choose your turn and scale per notch."}},
    pivot={{0,"Origin","The active object's origin."},{1,"Box center","The center of the selected bounds."},
        {2,"Mesh bottom","The bottom of the selected bounds."}},
}
Bar.visionRows={"Camera","Movement","WmoInteriors","ExtendedZoom","zoomMultiplier","origins","originScope"}
local function choicePopup(id,title,width,choices,getter,setter,extra)
    local f=Bar.menus[id]
    if not f then
        f=Menus.Popup(nil,width,100,title);Bar.menus[id]=f
        local y=Menus.ChoiceRows(f,choices,getter,setter,{y=-36})
        for _,key in ipairs(extra or {}) do local row=cfg(key);if row then y=E.DockSettings.RenderRow(f,row,14,y,width-28,{barTags=false}) end end
        f:SetHeight(-y+12)
    end
    return f
end
local function popup(id,title,width,ids)
    local f=Bar.menus[id]
    if not f then
        f=Menus.Popup(nil,width,100,title);Bar.menus[id]=f
        local y=-42
        for _,key in ipairs(ids) do
            local row=cfg(key)
            if row then y=E.DockSettings.RenderRow(f,row,14,y,width-28,{barTags=false}) end
        end
        f:SetHeight(math.max(90,-y+16))
    end
    return f
end
-- The bar's Unselectable count dims while a rule change is still applying.
function Bar.ShowFilterPending(status)
    local value=Bar.filter and Bar.filter.Value
    local alpha=(status=="ready" or status=="bypassed") and 1 or .55
    if not value or not value.SetAlpha or value.pendingAlpha==alpha then return end
    value.pendingAlpha=alpha;value:SetAlpha(alpha)
end
local function filterPopup()
    if Bar.menus.filter then return Bar.menus.filter end
    local f=Menus.Popup("EpsilonEditModeLayoutsFilter",520,342,"Unselectable")
    Bar.menus.filter=f
    local media="Interface/AddOns/Epsilon_GameobjectCatalogue/media/catalogue/"
    local description=Chips.Label(f,"Tick a group to make its objects unselectable. Choose what blocks selection below.",12,-38,11,496,{207/255,196/255,171/255})
    description:SetWordWrap(true);description:SetHeight(30);f.Description=description
    local function column(title,x,collection)
        local c={rows={}}
        c.heading=Skin.Section(f,title,x,-76,239);Skin.Font(c.heading.label,10,"soft")
        if collection then c.heading.label:SetTextColor(1,209/255,0) else c.heading.label:SetTextColor(217/255,178/255,90/255) end
        c.heading.rule:SetColorTexture(214/255,178/255,98/255,.25)
        c.scroll=CreateFrame("ScrollFrame",nil,f);c.scroll:SetPoint("TOPLEFT",x,-92);c.scroll:SetSize(239,198)
        c.content=CreateFrame("Frame",nil,c.scroll);c.content:SetSize(239,1);c.scroll:SetScrollChild(c.content)
        Skin.ScrollFrame(c.scroll,c.content,{thin=true,width=4,step=22})
        return c
    end
    f.categories=column("CATEGORIES",12);f.collections=column("COLLECTIONS",269,true)
    f.Rule=f:CreateTexture(nil,"BORDER");f.Rule:SetColorTexture(214/255,178/255,98/255,.2);f.Rule:SetHeight(1)
    f.BlockLabel=Chips.Label(f,"Block selection through:",12,0,11,205,{207/255,196/255,171/255})
    local function blocker(name,text,x,getter,setter,detail)
        local b=CreateFrame("Button",name,f);b:SetSize(130,22)
        b.Check=b:CreateTexture(nil,"ARTWORK");b.Check:SetSize(16,16);b.Check:SetPoint("LEFT")
        b.Label=Chips.Label(b,text,22,0,11.5,108);b.Label:ClearAllPoints();b.Label:SetPoint("LEFT",22,0)
        b:SetScript("OnClick",function() if not InCombatLockdown() then setter(not getter());f.Refresh() end end)
        Skin.Tooltip(b,text,detail)
        function b.Refresh(y)
            b:ClearAllPoints();b:SetPoint("TOPLEFT",x,y)
            b.checked=getter();E.LayoutsArt.Set(b.Check,b.checked and "checkbox-selected" or "checkbox-default")
        end
        return b
    end
    f.BlockUnselectable=blocker("EpsilonEditModeFilterBlockUnselectable","Unselectable",225,
        E.SelectionFilter.GetBlockUnselectable,E.SelectionFilter.SetBlockUnselectable,
        "Stop click, box and lasso selection behind excluded categories and collections.")
    f.BlockWorld=blocker("EpsilonEditModeFilterBlockWorld","World",385,
        E.SelectionFilter.GetBlockWorld,E.SelectionFilter.SetBlockWorld,
        "Stop click, box and lasso selection behind fixed map objects and terrain.")
    f.BlockRule=f:CreateTexture(nil,"BORDER");f.BlockRule:SetColorTexture(214/255,178/255,98/255,.2);f.BlockRule:SetHeight(1)
    f.Status=Chips.Label(f,"",12,0,10.5,420,{169/255,157/255,132/255});f.Status:ClearAllPoints();f.Status:SetPoint("BOTTOMLEFT",12,18)
    f.Clear=Chips.Button(f,"Clear all",444,0,64,function() E.SelectionFilter.ClearIgnored();f.Refresh() end,{height=22,center=true,fontSize=10,padding=6})
    f.Clear:ClearAllPoints();f.Clear:SetPoint("BOTTOMRIGHT",-12,11)
    local function openState()
        local p=E.LayoutFrames.Preferences()
        if type(p.filterOpen)~="table" then p.filterOpen={} end
        return p.filterOpen
    end
    local function labelText(row,text,width)
        row.Label:SetWidth(math.max(1,width));row.Label:SetText(text)
        local length=#text
        while row.Label:GetStringWidth()>width and length>0 do
            length=length-1
            while length>0 and text:byte(length+1)>=128 and text:byte(length+1)<192 do length=length-1 end
            row.Label:SetText(text:sub(1,length).."...")
        end
    end
    local function makeRow(c)
        local row=CreateFrame("Button",nil,c.content);row:SetSize(239,22);row:SetMotionScriptsWhileDisabled(true)
        row.Icon=row:CreateTexture(nil,"ARTWORK");row.Icon:SetSize(16,16)
        row.Label=Chips.Label(row,"",22,0,11.5);row.Label:SetHeight(16)
        row.Check=row:CreateTexture(nil,"ARTWORK");row.Check:SetSize(16,16);row.Check:SetPoint("RIGHT",0,0)
        row.Twisty=CreateFrame("Button",nil,row);row.Twisty:SetSize(8,22)
        row.Twisty.Icon=row.Twisty:CreateTexture(nil,"ARTWORK");SheetTexture(row.Twisty.Icon,media.."layout-chevron.tga")
        row.Twisty.Icon:SetSize(8,8);row.Twisty.Icon:SetPoint("CENTER")
        row.Twisty:SetScript("OnClick",function()
            local d=row.definition;if not d or InCombatLockdown() then return end
            -- A closed folder keeps no key: the saved state lists only open ones.
            local opened=openState();opened[tostring(d.id)]=not opened[tostring(d.id)] or nil;f.Refresh()
        end)
        -- A patch's collection carries the rail's mark on its folder's corner, as in the Catalogue's side panel.
        row.PatchEdge=row:CreateTexture(nil,"OVERLAY",nil,6);row.PatchEdge:SetSize(8,8);row.PatchEdge:SetColorTexture(.055,.043,.027,1)
        row.PatchEdge:SetPoint("TOPLEFT",row.Icon,"TOPLEFT",-4,3);row.PatchEdge:Hide()
        row.PatchMark=row:CreateTexture(nil,"OVERLAY",nil,7);row.PatchMark:SetSize(6,6);row.PatchMark:SetColorTexture(.263,.776,.702,1)
        row.PatchMark:SetPoint("CENTER",row.PatchEdge);row.PatchMark:Hide()
        row:SetScript("OnClick",function()
            local d=row.definition
            if row:IsEnabled() and d and not (d.covered and d.covered()) and not InCombatLockdown() then d.set(not d.get());f.Refresh() end
        end)
        Skin.Tooltip(row,function() return row.coveredBy and ("Covered by "..row.coveredBy) or row.definition.label end,
            function() return row.definition and row.definition.patch and "Collection added by a patch" or nil end)
        row:SetScript("OnHide",function() if GameTooltip:IsOwned(row) then GameTooltip:Hide() end end)
        return row
    end
    local function refreshColumn(c,definitions,collection,opened)
        local visible,closedDepth={},nil
        for _,d in ipairs(definitions) do
            local depth=d.depth or 0
            if closedDepth and depth<=closedDepth then closedDepth=nil end
            if not closedDepth then
                visible[#visible+1]=d
                if collection and d.expandable and not opened[tostring(d.id)] then closedDepth=depth end
            end
        end
        local height=math.min(220,#visible*22)
        local width=#visible>10 and 229 or 239
        c.scroll:SetHeight(math.max(1,height));c.content:SetSize(239,math.max(1,#visible*22));c.visibleCount=#visible
        for i,d in ipairs(visible) do
            local row=c.rows[i] or makeRow(c);c.rows[i]=row
            local checked=not not d.get();local covered=d.covered and d.covered()
            if (not row.definition or row.definition.id~=d.id or row.coveredBy~=covered) and GameTooltip:IsOwned(row) then GameTooltip:Hide() end
            row.definition=d
            row.coveredBy=covered;row.checked=checked;row:SetEnabled(not covered)
            row:ClearAllPoints();row:SetPoint("TOPLEFT",0,-(i-1)*22);row:SetWidth(width)
            local depth=collection and (d.depth or 0)*14 or 0
            local iconX=depth+(collection and 12 or 0)
            row.Icon:ClearAllPoints();row.Icon:SetPoint("LEFT",iconX,0)
            SheetTexture(row.Icon,media.."layout-"..(collection and (d.expandable and opened[tostring(d.id)] and "folder-open" or "folder") or d.icon)..".tga")
            row.Icon:SetAlpha(checked and .45 or 1)
            row.Label:ClearAllPoints();row.Label:SetPoint("LEFT",iconX+22,0)
            labelText(row,d.label,width-iconX-22-22)
            if checked then row.Label:SetTextColor(140/255,130/255,112/255)
            elseif collection then row.Label:SetTextColor(1,216/255,114/255)
            else row.Label:SetTextColor(239/255,229/255,207/255) end
            E.LayoutsArt.Set(row.Check,checked and "checkbox-selected" or "checkbox-default");row.Check:SetAlpha(covered and .4 or 1)
            row.Twisty:ClearAllPoints();row.Twisty:SetPoint("LEFT",depth,0);row.Twisty:SetShown(collection and d.expandable or false)
            if opened[tostring(d.id)] then SheetCoord(row.Twisty.Icon,0,1,1,1,0,0,1,0) else SheetCoord(row.Twisty.Icon,0,1,0,1) end
            row.PatchEdge:SetShown(d.patch or false);row.PatchMark:SetShown(d.patch or false)
            row.PatchEdge:SetAlpha(checked and .45 or 1);row.PatchMark:SetAlpha(checked and .45 or 1);row:Show()
        end
        for i=#visible+1,#c.rows do c.rows[i]:Hide() end
        c.scroll:RefreshScroll()
        return height
    end
    -- Once a session, the saved open folders drop collections that no longer exist and entries
    -- saved closed, so the saved state does not grow with every collection ever opened. A
    -- dormant patch collection still exists and keeps its state.
    local function pruneOpen(opened,collections)
        local C=E.Cat and E.Cat.Collections
        if f.openPruned or #collections==0 or not (C and C.Get) then return end
        f.openPruned=true
        local listed={}
        for _,d in ipairs(collections) do listed[tostring(d.id)]=true end
        for key,open in pairs(opened) do
            if not open or not (listed[key] or C.Get(key)~=nil or (tonumber(key) and C.Get(tonumber(key))~=nil)) then
                opened[key]=nil
            end
        end
    end
    function f.Refresh()
        local categories,collections=E.SelectionFilter.LayoutRows();local opened=openState()
        pruneOpen(opened,collections)
        local left=refreshColumn(f.categories,categories,false,opened)
        local right=refreshColumn(f.collections,collections,true,opened)
        local height=math.max(left,right)
        f:SetHeight(178+height);f.Rule:ClearAllPoints();f.Rule:SetPoint("TOPLEFT",12,-102-height);f.Rule:SetPoint("TOPRIGHT",-12,-102-height)
        f.BlockLabel:ClearAllPoints();f.BlockLabel:SetPoint("TOPLEFT",12,-116-height)
        f.BlockUnselectable.Refresh(-110-height);f.BlockWorld.Refresh(-110-height)
        f.BlockRule:ClearAllPoints();f.BlockRule:SetPoint("TOPLEFT",12,-136-height);f.BlockRule:SetPoint("TOPRIGHT",-12,-136-height)
        local ignored=E.SelectionFilter.LayoutCount(categories,collections)
        f.Clear:SetEnabled(ignored>0);f.Clear:RefreshSurface()
        if Bar.filter then Bar.filter.Value:SetText(ignored>0 and (ignored.." off") or "All") end
        local status,count,_,progress,nearby=E.SelectionFilter.GetState()
        local text
        if status=="ready" then text=ignored==0 and "Every object can be selected" or (tostring(count or 0).." objects unselectable")
        else
            -- Objects nearest you switch first; the rest of the catalogue follows.
            local share=progress and (" "..math.floor(progress*100).."%") or ""
            text=nearby and ("Nearby objects updated. Updating the rest"..share.."...") or ("Updating selection filters"..share.."...")
        end
        f.Status:SetText(text)
        Bar.ShowFilterPending(status)
    end
    return f
end
-- Each new object's turn and scale (GrabTransform), as before, Fixed or Random: the Spawn menu and
-- the Gizmo Dial's Placing panel. Starts at y and takes f.Refresh; returns where it ends.
function Bar.FillSpawn(f,y)
    local width,muted=f:GetWidth(),{169/255,157/255,132/255}
    f.Description=Chips.Label(f,"Catalogue spawns, hotbar slots and Shift copies start like this.",14,y,10.5,width-28,muted)
    y=y-20
    for _,key in ipairs({"randomTurn","randomScale"}) do
        local row=cfg(key);if row then y=E.DockSettings.RenderRow(f,row,14,y,width-28,{barTags=false}) end
    end
    f.Rule=f:CreateTexture(nil,"BORDER");f.Rule:SetColorTexture(214/255,178/255,98/255,.2);f.Rule:SetHeight(1)
    f.Rule:SetPoint("TOPLEFT",14,y-6);f.Rule:SetPoint("TOPRIGHT",-14,y-6)
    f.Take=Chips.Button(f,"Take From Selection",14,y-16,160,function()
        local ok,reason=E.GrabTransform.TakeFromSelection()
        if not ok and reason then E.Feedback.Info(reason) end
        Skin.Refresh(f)
    end,{height=24,glyph="eyedropper",fontSize=10.5})
    f.TakeHelp=Chips.Label(f,"Copies the selected object's turn and scale into Fixed.",184,y-14,10.5,width-198,muted)
    f.TakeHelp:SetWordWrap(true);f.TakeHelp:SetHeight(28)
    Skin.Tooltip(f.Take,function() return f.Take:IsEnabled() and "Take From Selection" or "Requires selection" end,
        function() return f.Take:IsEnabled() and "Sets a Fixed turn and scale from the selected object. Its tilt is not copied." or nil end)
    function f.Refresh()
        local target=E.LiteActions and E.LiteActions.Target()
        local enabled=target~=nil and not target.isGroup
        Chips.SetEnabled(f.Take,enabled)
        f.Take.Label:SetTextColor(enabled and .918 or .6,enabled and .875 or .6,enabled and .769 or .6)
        if f.Take.Glyph then f.Take.Glyph:SetDesaturated(not enabled) end
        for _,texture in ipairs(f.Take.layoutsSurface or {}) do texture:SetDesaturated(not enabled) end
    end
    f:HookScript("OnShow",f.Refresh)
    f.Refresh()
    return y-16-24
end
local function spawnPopup()
    if Bar.menus.random then return Bar.menus.random end
    local f=Menus.Popup("EpsilonEditModeLayoutsSpawn",400,100,"Each new object");Bar.menus.random=f
    f:SetHeight(-Bar.FillSpawn(f,-36)+14)
    return f
end
-- Where the gizmo sits: the Pivot menu and the Gizmo Dial's Gizmo panel. Starts at y and takes
-- f.Refresh; done, if any, runs once a choice needs the popover out of the way. Returns where it ends.
function Bar.FillPivot(f,y,done)
    y=Menus.ChoiceRows(f,Bar.choices.pivot,function() return E.LayoutsRuntime.PivotState().mode end,E.LayoutsRuntime.SetPivot,{y=y})
    local inner=f:GetWidth()-28
    local button=Chips.Button(f,"Vertex",14,y-9,inner,function()
        if E.LayoutsRuntime.ArmPivot(3) and done then done() end
    end,{height=28,center=true})
    button:SetMotionScriptsWhileDisabled(true)
    Skin.Tooltip(button,"Requires selection",nil,function() return not button:IsEnabled() end)
    button:HookScript("OnHide",function() if GameTooltip:IsOwned(button) then GameTooltip:Hide() end end)
    f.Vertex=button
    function f.Refresh()
        local enabled=E.LayoutsRuntime.HasPivotSelection()
        button:SetEnabled(enabled)
        button.Label:SetTextColor(enabled and .918 or .6,enabled and .875 or .6,enabled and .769 or .6)
        for _,texture in ipairs(button.layoutsSurface) do texture:SetDesaturated(not enabled) end
        if enabled and GameTooltip:IsOwned(button) then GameTooltip:Hide()
        elseif not enabled and button.layoutsHover and not GameTooltip:IsOwned(button) then
            GameTooltip:SetOwner(button,"ANCHOR_TOP");GameTooltip:SetText("Requires selection",1,1,1);GameTooltip:Show()
        end
    end
    f:HookScript("OnShow",f.Refresh)
    f.Refresh()
    Chips.Button(f,"Reset to origin",14,y-45,inner,function()
        E.LayoutsRuntime.SetPivot(0)
        if done then done() end
    end,{height=26,center=true})
    return y-71
end
-- The bar's Noclip button and the Gizmo Dial's View option: the camera and, where it is available,
-- movement go on or off together.
function Bar.ToggleNoclip()
    local c=E.LiteNoclip;local on=c.CameraEnabled() or c.MovementEnabled()
    c.SetCamera(not on)
    if c.MovementAvailable() then c.SetMovement(not on) end
    return true
end
function Bar.ToggleMenu(id,anchor)
    Bar.Ensure();anchor=anchor or Bar.filter
    if id=="snapping" then return E.LayoutsSnapping.Toggle(anchor) end
    if id=="history" and E.HistoryList then return E.HistoryList.Toggle(anchor) end
    if id=="removed" and E.RemovedList then return E.RemovedList.Toggle(anchor) end
    if id=="color" and E.PaintBehavior then return E.PaintBehavior.ToggleColor(anchor) end
    if id=="spells" and E.PaintBehavior then return E.PaintBehavior.ToggleSpells(anchor) end
    local f
    if id=="filter" then f=filterPopup()
    elseif id=="move" then f=popup(id,"Move",290,{"arrowDirectionSource","smoothMoveSpeed"})
    elseif id=="rotate" then f=popup(id,"Rotate",290,{"targetAlignSnap90"})
    elseif id=="rest" then f=choicePopup(id,"Rests on",300,{{2,"Mesh","The visible bottom of the object."},{0,"Origin","The object origin."},{3,"Collision","The collision surface."}},function() return get("contact") end,function(v) set("contact",v) end)
    elseif id=="wheel" then
        f=choicePopup(id,"Precision",300,Bar.choices.precision,function() return get("wheelMode") end,function(v) set("wheelMode",v) end,{"wheelTurn","wheelScale"})
    elseif id=="random" then f=spawnPopup()
    elseif id=="gizmo" then f=choicePopup(id,"Gizmo turns with",280,{{1,"Local","Turns with the object."},{0,"World","Stays aligned with the world."}},function() return get("pivot") end,function(v) set("pivot",v) end)
    elseif id=="paintMode" then f=choicePopup(id,"Paint with",280,{{"tint","Tint","Color the object's material."},{"overlay","Overlay","Lay color over its material."},{"spell","Spell","Apply a spell effect."}},function() return E.PaintBehavior.Preferences().mode end,function(v) E.PaintBehavior.Set("mode",v) end)
    elseif id=="noclip" then f=popup(id,"Noclip/Vision",330,Bar.visionRows);f.wheelPanel="view"
    elseif id=="pivot" then
        if not Bar.menus.pivot then
            f=Menus.Popup("EpsilonEditModeLayoutsPivot",230,278,"Pivot");Bar.menus.pivot=f
            Bar.FillPivot(f,-42,Menus.Close)
        end
        f=Bar.menus.pivot
    end
    if f then return Menus.Toggle(f,anchor) end
end
function Menus.Open(id,anchor) return Bar.ToggleMenu(id,anchor) end
local function menu(id) return function(anchor) return Bar.ToggleMenu(id,anchor) end end
local function glyphButton(parent,name,x,y,size,callback,options)
    options=options or {};options.kind=options.kind or "tool";options.height=size
    local tooltip=options.tooltip;local b
    if tooltip then options.tooltip=function()
        local title=type(tooltip)=="function" and tooltip() or tooltip
        return State.Titled(title,b and b.layoutsBinding)
    end end
    b=Chips.Button(parent,"",x,y,size,callback,options)
    b.Glyph=Chips.Glyph(b,name,options.glyphSize or 24,0,0);b.Glyph:ClearAllPoints();b.Glyph:SetPoint("CENTER",0,options.kind=="behavior" and 2 or 0)
    b.key=Chips.Label(b,"",0,0,10);Skin.Font(b.key,10,"numeric")
    b.keyShift=Chips.Glyph(b,"shift",9,0,0);b.keyShift:SetSize(8,9);b.keyShift:Hide()
    b.holdRing=b:CreateTexture(nil,"OVERLAY");b.holdRing:SetSize(14,14);b.holdRing:SetPoint("TOPRIGHT",-1,-1);b.holdRing:Hide()
    if options.kind=="utility" then b.keycap=Chips.Keycap(b,"",15,10.5);b.keycap:SetPoint("BOTTOMRIGHT",3,-3) end
    if options.kind=="behavior" then b.ActiveCaret=Chips.Glyph(b,"caret",8,0,0);b.ActiveCaret:ClearAllPoints();b.ActiveCaret:SetPoint("BOTTOMRIGHT",-6,3) end
    function b:SetBinding(value,hold)
        value=value or ""
        -- The tooltip title names this key, so a tooltip on screen is drawn again with a new one.
        local rebound=self.layoutsBinding~=nil and self.layoutsBinding~=value
        self.layoutsBinding=value
        if rebound and self.ShowTooltip and GameTooltip:IsOwned(self) then self:ShowTooltip() end
        hold=not not hold
        local selected=not not self.layoutsSelected
        local width,art=self:GetWidth(),E.LayoutsArt
        if self.layoutsBindingPaint==value and self.layoutsBindingHold==hold and
            self.layoutsBindingSelected==selected and self.layoutsBindingWidth==width and
            self.layoutsBindingArt==art then return end
        self.layoutsBindingPaint,self.layoutsBindingHold=value,hold
        self.layoutsBindingSelected,self.layoutsBindingWidth,self.layoutsBindingArt=selected,width,art
        if self.keycap then self.key:Hide();self.keycap:SetText(value);return end
        local short=value:match("^Shift[%+%- ](.+)$")
        local hasShift=short and E.LayoutsArt and E.LayoutsArt.members["glyph-shift"]
        self.key:SetText(hasShift and short or value);self.key:SetWidth(0);Skin.Font(self.key,hold and 9 or 10,"numeric")
        if self.key:GetStringWidth()>self:GetWidth()-6 then Skin.Font(self.key,7.5,"numeric") end
        self.key:SetTextColor(self.layoutsSelected and 1 or .75,self.layoutsSelected and .82 or .69,self.layoutsSelected and 0 or .58)
        self.keyShift:SetShown(not not hasShift)
        if hasShift then self.keyShift:ClearAllPoints();self.keyShift:SetPoint("RIGHT",self.key,"LEFT",-1,0) end
        self.holdRing:SetShown(hold and value~="" and E.LayoutsArt.members["key-hold-ring-default"]~=nil)
        if hold then
            if E.LayoutsArt.members["key-hold-ring-default"] then E.LayoutsArt.Set(self.holdRing,self.layoutsSelected and "key-hold-ring-selected" or "key-hold-ring-default") end
            self.key:ClearAllPoints();self.key:SetPoint("CENTER",self.holdRing,"CENTER",0,0)
            self.holdRing:SetVertexColor(1,1,1)
        end
    end
    b.key:ClearAllPoints();b.key:SetPoint(options.kind=="behavior" and "BOTTOMLEFT" or "TOPRIGHT",options.kind=="behavior" and 5 or -3,options.kind=="behavior" and 2 or -1)
    return b
end
local function tray(name)
    local f=CreateFrame("Frame",nil,Bar.content or Bar.frame);f:SetSize(Bar.trayWidth,42);f:SetPoint("TOPLEFT",307,-4)
    Chips.Surface(f,"tray");Bar.trays[name]=f;f.widgets={};f.layoutsTray=true;f.Title=Chips.Label(f,name=="none" and "OFF" or string.upper(name=="cleanup" and "Clean Up" or name),8,-15,10,nil,{1,.82,0})
    return f
end
-- A tooltip title with the player's current key, when the action has one. Tooltips describe
-- what a control does; they leave out how to click it.
local function keyed(title,id) return State.KeyedTitle(title,id) end
local function tempSnapKey() return E.FormatBindingKey(E.GetModifierBinding("tempSnap")) end
local function snapHelp()
    local key=tempSnapKey()
    return "Moves, turns and scales in fixed steps. Scaling steps by Precision."
        ..(key~="" and " Hold "..key.." to flip it for a moment." or "")
end
local function precisionHelp()
    local text="How far each mouse wheel notch turns or scales an object, and how fast held nudge keys go."
    if not E.LayoutsSnapping.Snapshot().enabled then return text end
    return text.." While Snap is on, it uses Snap's turn step instead."
end
local function precisionChip(parent, x)
    local chip = Chips.Cycle(parent,"",x,-7,110,
        {{"standard","Standard"},{"precise","Precise"},{"custom","Custom"}},
        function() return get("wheelMode") end,function() E.LiteControls.CycleMousewheelRotation() end,
        {height=28,menu=menu("wheel"),tooltip=keyed("Precision","cycleMousewheelRotation"),help=precisionHelp})
    chip.Glyph = Skin.WheelGlyph(chip)
    -- Snap's turn step replaces Precision's while Snap is on, but scaling keeps following
    -- Precision, so the chip stays at full strength. An open tooltip follows the toggle.
    function chip.SetSnapped(on)
        on=not not on
        if chip.layoutsSnapped==on then return end
        chip.layoutsSnapped=on
        if GameTooltip:IsOwned(chip) then chip:ShowTooltip() end
    end
    return chip
end
local function selectTray()
    local t=tray("select")
    local group=CreateFrame("Frame",nil,t);group:SetSize(110,38);group:SetPoint("TOPLEFT",55.203125,-2);Chips.Surface(group,"tray")
    for i,id in ipairs({"move","rotate","scale"}) do
        local hasMenu=id~="scale"
        local b=glyphButton(t,id,57.203125+(i-1)*36,-4,34,function() E.LayoutsRuntime.SetTool(id) end,
            {menu=hasMenu and menu(id) or nil,tooltip=(id:gsub("^%l",string.upper))})
        if not hasMenu then b:RegisterForClicks("LeftButtonUp") end
        -- Move and Rotate use right-click menus, never a caret.
        if b.Caret then b.Caret:Hide() end
        Bar.tools[id]=b
    end
    local snap=Chips.Button(t,"",171.203125,-7,136,function() E.LayoutsSnapping.SetEnabled(not E.LayoutsSnapping.Snapshot().enabled) end,
        {height=28,glyph="snap",menu=menu("snapping"),tooltip=keyed("Snap","snap"),help=snapHelp})
    Bar.snap=snap
    snap.Field=Chips.Field(snap,34,-4,50,snapValue,setSnapValue,{min=0,max=50000,height=21,step=function()
        local tool=snapTool();return tool=="move" and .5 or tool=="rotationStep" and 1 or .01
    end,limits=function()
        local tool=snapTool();local row=tool~="move" and cfg(tool)
        if row then return row.low,row.high end
    end})
    -- The step field is part of the chip, so it shows the chip's tooltip.
    Skin.Tooltip(snap.Field,keyed("Snap","snap"),snapHelp,nil,snap)
    snap.Unit=Chips.Label(snap,"yd",91,-9,10,nil,{.66,.62,.52})
    -- Passive gold words, never a field: Dynamic, Per axis for a step on each axis, or the
    -- Scale tool's step, which is Precision's.
    snap.Dynamic=Chips.Label(snap,"Dynamic",0,0,11,78,{1,.847,.447})
    snap.Dynamic:ClearAllPoints();snap.Dynamic:SetPoint("LEFT",34,0)
    snap.Dynamic:SetFont("Fonts\\FRIZQT__.TTF",11,"")
    snap:EnableMouseWheel(true)
    snap:HookScript("OnMouseWheel",function(_,delta)
        if snapTool()=="move" and not E.LayoutsSnapping.Snapshot().uniform then E.LayoutsSnapping.StepScale(delta) end
    end)
    -- Names its space beside the icon, as Pivot and Precision name theirs.
    Bar.gizmo=Chips.Cycle(t,"",313.203125,-7,100,{{1,"Local"},{0,"World"}},function() return tonumber(EPSILON_EDIT_MODE_SPACE) or 1 end,E.SetPivotSpace,{height=28,glyph="local",menu=menu("gizmo"),caretGap=24,valueLeft=30,tooltip=keyed("Gizmo turns with","pivot"),
        help="Local turns the gizmo with the object. World keeps it lined up with the world."})
    Bar.pivot=Chips.Cycle(t,"",419.203125,-7,100,{{0,"Origin"},{1,"Center"},{2,"Bottom"}},function() return E.LayoutsRuntime.PivotState().mode end,E.LayoutsRuntime.SetPivot,{height=28,glyph="pivot",menu=menu("pivot"),caretGap=24,valueLeft=30,tooltip="Pivot",
        help="The point the selection moves and turns around: its origin, center or bottom, a vertex, or a custom point."})
    Bar.selectPrecision=precisionChip(t,525.203125)
end
local function grabTray()
    local t=tray("grab");t:SetWidth(Bar.trayWidth+12)
    Bar.rest=Chips.Cycle(t,"Rests on",47.46875,-7,156,{{2,"Mesh"},{0,"Origin"},{3,"Collision"}},function() return get("contact") end,function(v) set("contact",v) end,{height=28,menu=menu("rest"),tooltip="Rests on",
        help="The part of the object that sits on the surface while you place or carry it."})
    Bar.wheel=precisionChip(t,209.46875)
    Bar.wheel:SetWidth(128)
    Bar.random=Chips.Button(t,"Spawn",343.46875,-7,192,menu("random"),{height=28,glyph="fixed",menu=menu("random"),split=false,tooltip="Spawn",help=function()
        local _,_,_,detail=E.GrabTransform.Summary()
        local turn,scale=State.Key("randomizeTurn"),State.Key("randomizeScale")
        return "The turn and scale each new object starts with. "..detail..(turn~="" and " "..turn..": turn on or off." or "")
            ..(scale~="" and " "..scale..": scale on or off." or "")
    end})
    Bar.grabSnap=Chips.Button(t,"Snap",541.46875,-7,96,function() E.LayoutsSnapping.SetEnabled(not E.db.liteSnap.enabled) end,{height=28,glyph="snap",menu=menu("snapping"),tooltip=keyed("Snap","snap"),help=snapHelp})
    Bar.grabSnap.Refresh=function() Bar.grabSnap:SetSelected(E.db.liteSnap.enabled) end
    Bar.random.Value=Chips.Label(Bar.random,"",92,-9,11,89,{1,.847,.447})
    Bar.random.Label:ClearAllPoints();Bar.random.Label:SetPoint("LEFT",34,0);Bar.random.Label:SetWidth(44)
    Bar.random.Value:ClearAllPoints();Bar.random.Value:SetPoint("RIGHT",-25,0)
end
local function cleanupTray()
    local t=tray("cleanup")
    local doodads=E.DoodadCleanup
    -- What a click cleans up: the phase's objects, or the map's own doodads and buildings.
    Bar.cleanupTarget=Chips.Cycle(t,"",71.578125,-7,124,{{"objects","Objects"},{"doodads","Doodads"}},
        function() return doodads and doodads.Target() or "objects" end,
        function(v) if doodads then doodads.SetTarget(v) end end,{height=28,glyph="tree",tooltip="Clean up",
        help="Objects removes the phase's objects. Doodads works on the map's own doodads, its M2 models and WMOs, in this phase."})
    Bar.doodadDelete=Chips.Button(t,"Delete",201.578125,-7,84,function() if doodads then doodads.SetAction("delete") end end,{height=28,glyph="x",tooltip="Delete doodads",
        help="Each map doodad or building you click is removed from this phase, or every one in a box or lasso. Its outline shows red."})
    Bar.doodadImport=Chips.Button(t,"Import",291.578125,-7,88,function() if doodads then doodads.SetAction("import") end end,{height=28,glyph="plus",tooltip="Import doodads",
        help="Each map doodad or building you click, or every one in a box or lasso, becomes an object you can move and edit, in the same spot. Its outline shows green."})
    Bar.doodadDelete.Label:SetPoint("RIGHT",-4,0);Bar.doodadImport.Label:SetPoint("RIGHT",-4,0)
    -- Label boxes leave room for the client's font, which draws wider than the design's.
    Bar.removed=Chips.Button(t,"Removed",201.578125,-7,140,menu("removed"),{height=28,glyph="history",menu=menu("removed"),split=false,tooltip="Removed",
        help="Objects and doodads you removed or imported this session, ready to put back."})
    Bar.removed.Label:ClearAllPoints();Bar.removed.Label:SetPoint("LEFT",34,0);Bar.removed.Label:SetWidth(62)
    Bar.removed.Value=Chips.Label(Bar.removed,"0",0,0,11,nil,{1,.847,.447});Bar.removed.Value:ClearAllPoints();Bar.removed.Value:SetPoint("RIGHT",-24,0)
    Bar.undoLast=Chips.Button(t,"Undo last",347.578125,-7,104,function() if E.RemovedList then E.RemovedList.UndoLast() end end,{height=28,glyph="undo",tooltip="Undo last",
        help="Put back what you removed most recently."})
    Bar.undoLast.Label:SetPoint("RIGHT",-4,0)
    Bar.cleanupHint=Chips.Label(t,"Click objects to remove them",457.578125,-14,11,264)
end
-- Doodads adds Delete and Import before Removed and Undo last, and leaves out the hint.
function Bar.LayoutCleanupTray()
    if not Bar.cleanupTarget then return end
    local doodads=E.DoodadCleanup and E.DoodadCleanup.Target()=="doodads"
    local action=E.DoodadCleanup and E.DoodadCleanup.Action() or "delete"
    Bar.cleanupTarget.Refresh()
    Bar.doodadDelete:SetShown(doodads);Bar.doodadImport:SetShown(doodads)
    Bar.doodadDelete:SetSelected(doodads and action=="delete");Bar.doodadImport:SetSelected(doodads and action=="import")
    local x=doodads and 385.578125 or 201.578125
    if Bar.cleanupLayoutX~=x then
        Bar.cleanupLayoutX=x
        Bar.removed:ClearAllPoints();Bar.removed:SetPoint("TOPLEFT",x,-7)
        Bar.undoLast:ClearAllPoints();Bar.undoLast:SetPoint("TOPLEFT",x+146,-7)
        Bar.cleanupHint:ClearAllPoints();Bar.cleanupHint:SetPoint("TOPLEFT",x+256,-14)
    end
    Chips.SetShown(Bar.cleanupHint,not doodads)
end
local function paintTray()
    local t=tray("paint")
    local function pref() return E.PaintBehavior and E.PaintBehavior.Preferences() or {} end
    Bar.paintMode=Chips.Cycle(t,"",48.90625,-7,116,{{"tint","Tint"},{"overlay","Overlay"},{"spell","Spell"}},function() return pref().mode or "tint" end,function(v) if E.PaintBehavior then E.PaintBehavior.Set("mode",v) end end,{height=28,glyph="palette",menu=menu("paintMode"),tooltip="Paint with",
        help="Tint colors the material, Overlay lays color over it, and Spell applies a spell effect."})
    Bar.paintColor=Chips.Button(t,"Color",170.90625,-7,112,menu("color"),{height=28,menu=menu("color"),split=false,tooltip="Paint color",help="The color you paint with."})
    Bar.paintColor.Swatch=Bar.paintColor:CreateTexture(nil,"ARTWORK");Bar.paintColor.Swatch:SetSize(18,18);Bar.paintColor.Swatch:SetPoint("LEFT",10,0)
    Bar.paintColor.Label:SetPoint("LEFT",34,0);Skin.Font(Bar.paintColor.Label,12,"numeric")
    Bar.saturation=Chips.Notch(t,"Saturation",288.90625,-7,132,function() return pref().saturation or 100 end,function(v) E.PaintBehavior.Set("saturation",v) end,{height=28,min=20,max=100,step=20,tooltip="Saturation",
        help="How strong the paint's color is."})
    Bar.transparency=Chips.Notch(t,"Transparency",426.90625,-7,146,function() return pref().transparency or 0 end,function(v) E.PaintBehavior.Set("transparency",v) end,{height=28,tooltip="Transparency",
        help="How see-through the paint is."})
    Bar.pickup=Chips.Button(t,"Pick up",578.90625,-7,88,function() if E.PaintBehavior then E.PaintBehavior.SetPickup(not E.PaintBehavior.GetPickup()) end end,{height=28,glyph="eyedropper",tooltip="Pick up paint",help="Copies the paint of the next object you click. Holding Alt as you click does the same."})
    Bar.pickup.Label:SetPoint("RIGHT",-4,0)
    local function toggleErase() if E.PaintBehavior then E.PaintBehavior.SetErase(not E.PaintBehavior.GetErase()) end end
    -- A bordered chip like Pick up, so the switch shows even while it is off.
    Bar.eraser=Chips.Button(t,"",672.90625,-7,40,toggleErase,{height=28,tooltip="Eraser",
        help="Removes the tint and spell effect from each object you click. Stays on until you turn it off or leave Paint."})
    Bar.eraser.Glyph=Bar.eraser:CreateTexture(nil,"ARTWORK");Bar.eraser.Glyph:SetSize(22,22);Bar.eraser.Glyph:SetPoint("CENTER")
    SheetTexture(Bar.eraser.Glyph, E.MEDIA.."layouts/glyph-eraser.tga")
    local spellHelp="The spell effect to apply."
    Bar.spell=Chips.Button(t,"Spell",170.90625,-7,164,menu("spells"),{height=28,menu=menu("spells"),tooltip="Spell",help=spellHelp})
    Bar.spell.Field=Chips.Field(Bar.spell,44,-4,91,function() return pref().spellID or 0 end,function(v) E.PaintBehavior.Set("spellID",v) end,{min=0,max=2147483647,step=1,height=21})
    -- The Spell ID field is part of the chip, so it shows the chip's tooltip.
    Skin.Tooltip(Bar.spell.Field,"Spell",spellHelp,nil,Bar.spell)
    -- Paint selects nothing, so in Spell mode Apply and Remove choose what a click does.
    -- Remove is the Eraser: the Spell tray shows it in place of the Eraser button.
    Bar.applySpell=Chips.Button(t,"Apply",340.90625,-7,80,function() if E.PaintBehavior then E.PaintBehavior.SetErase(false) end end,{height=28,glyph="plus",tooltip="Apply spell",help="Each object you click gets this spell."})
    Bar.removeSpell=Chips.Button(t,"Remove",426.90625,-7,92,toggleErase,{height=28,glyph="x",tooltip="Remove spell",
        help="Each object you click loses its spell effect (a tint comes off too). Stays on until you choose Apply or leave Paint."})
    Bar.applySpell.Label:SetPoint("RIGHT",-4,0);Bar.removeSpell.Label:SetPoint("RIGHT",-4,0)
end
-- A world click in Paint finishes a Spell ID still being typed, as Enter would (PaintBehavior.Pump).
function Bar.CommitPaintFields()
    local field=Bar.spell and Bar.spell.Field
    if field and field:HasFocus() then
        local enter=field:GetScript("OnEnterPressed")
        if enter then enter(field) end
    end
end
function Bar.Ensure()
    if Bar.frame then return Bar.frame end
    local layer=E.LayoutFrames.Ensure()
    local f=CreateFrame("Frame","EpsilonEditModeSteadyBar",layer,"BackdropTemplate");Bar.frame=f
    f:SetSize(Bar.width,50);f:EnableMouse(true);f:SetFrameStrata("HIGH")
    Chips.Surface(f,"strip")
    local frame=f
    f=CreateFrame("Frame",nil,frame);f:SetSize(Bar.width,50);f:SetPoint("CENTER");Bar.content=f
    Bar.Brand=Chips.Label(frame,"EDIT MODE",18,-19,11,nil,{.72,.60,.39})
    Bar.filter=Chips.Button(f,"Filter",11,-10,104,menu("filter"),{glyph="filter",menu=menu("filter"),split=false,tooltip="Unselectable",
        help="Groups of objects that clicks, box and lasso selection skip."})
    Bar.filter.Label:ClearAllPoints();Bar.filter.Label:SetPoint("LEFT",34,0);Bar.filter.Label:SetWidth(28)
    Bar.filter.Label:Hide()
    Bar.filter.Value=Chips.Label(Bar.filter,"All",34,-9,11,48,{1,.847,.447})
    for i,id in ipairs({"select","grab","paint","cleanup"}) do
        local b=glyphButton(f,id,125+(i-1)*44,-4,40,function()
            E.LayoutsRuntime.SetBehavior(id)
        end,{kind="behavior",height=42,glyphSize=25,tooltip=({"Select","Grab","Paint","Clean Up"})[i]})
        b:RegisterForClicks("LeftButtonUp")
        b:SetHeight(42);Bar.behaviors[id]=b
    end
    selectTray();grabTray();cleanupTray();paintTray()
    local off=tray("none");off.Title:SetTextColor(.66,.62,.52)
    Bar.inactiveHover=Skin.Check(off,"EpsilonEditModeInactiveHover","Mouseover highlights",44,-9,
        E.LayoutsRuntime.InactiveHoverEnabled,E.LayoutsRuntime.SetInactiveHover)
    Bar.inactiveHover:SetWidth(208)
    Skin.Tooltip(Bar.inactiveHover,"Mouseover highlights","Keep highlighting objects under the pointer while world clicks are off.")
    Chips.Label(off,"World clicks are off.",270,-15,11)
    local function noclipHelp()
        local camera,movement=State.Key("noclipCamera"),State.Key("noclipMovement")
        return "Let the camera and your character pass through walls."..(camera~="" and " "..camera..": camera." or "")
            ..(movement~="" and " "..movement..": movement." or "")
    end
    Bar.noclip=glyphButton(f,"view",1045.46875,-8,34,function() Bar.ToggleNoclip() end,
        {kind="utility",glyphSize=22,tooltip="Noclip",help=noclipHelp})
    -- The caret opens Noclip/Vision options and shows the Noclip button's tooltip.
    Bar.noclip.Caret=Chips.Button(Bar.noclip,"",22,-22,16,menu("noclip"),{height=15,kind="field"})
    Skin.Tooltip(Bar.noclip.Caret,"Noclip",noclipHelp,nil,Bar.noclip)
    Chips.Glyph(Bar.noclip.Caret,"caret",10,3,0)
    Bar.find=glyphButton(f,"find",1087.46875,-8,34,function() E.NearbyObjects.Toggle() end,{kind="utility",glyphSize=22,tooltip="Nearby"})
    Bar.catalogue=glyphButton(f,"catalogue",1129.46875,-8,34,function() State.Run("catalogue") end,{kind="utility",glyphSize=22,tooltip="Catalogue"})
    Bar.settings=glyphButton(f,"settings",1171.46875,-8,34,function() E.DockSettings.Toggle() end,{kind="utility",glyphSize=22,tooltip="Settings"})
    Bar.undo=Chips.Button(f,"Undo",1215.46875,-4,104,function() State.Run("undo") end,{height=20,kind="plate",glyph="undo",glyphSize=13})
    Bar.redo=Chips.Button(f,"Redo",1215.46875,-26,104,function() State.Run("redo") end,{height=20,kind="plate",glyph="redo",glyphSize=13})
    for _,b in ipairs({Bar.undo,Bar.redo}) do
        b.Label:ClearAllPoints();b.Label:SetPoint("LEFT",24,0);Skin.Font(b.Label,10.5,"soft")
        b.Glyph:ClearAllPoints();b.Glyph:SetPoint("LEFT",5,0)
        b.Key=Chips.Keycap(b,"",14,10);b.Key:SetPoint("RIGHT",-5,0)
        b.Label:SetPoint("RIGHT",b.Key,"LEFT",-5,0)
        -- A long binding leaves no room for the word (Bar.width is fixed): the keycap and the
        -- glyph stay, and the tooltip still has the word instead of it being cut.
        local redo=b==Bar.redo
        Skin.Tooltip(b,keyed(b:GetText(),redo and "redo" or "undo"),redo and "Do the edit you last undid again." or "Take back your last edit.")
    end
    Bar.history=Chips.Button(f,"",1319.46875,-17,16,menu("history"),{height=16,kind="row",tooltip="History",help="Your recent edits, to step back or forward through."});Chips.Glyph(Bar.history,"caret",10,3,0)
    Bar.lock=glyphButton(f,"lock",1343.46875,-10,30,function() E.LayoutFrames.SetLocked(not E.LayoutFrames.Preferences().locked) end,{kind="lock",glyphSize=20,tooltip="Layout",help="Unlock the bar, hotbar and hints to arrange them."})
    Bar.close=glyphButton(f,"x",1377.46875,-10,30,nil,{kind="lock",glyphSize=20,tooltip=keyed("Exit Edit Mode","enterEditMode")})
    Bar.close:RegisterForClicks("LeftButtonUp")
    -- A chip drops its clicks in combat without a word. This one says why Edit Mode stays open.
    Bar.close:SetScript("OnClick",function() E.LayoutsRuntime.LeaveEditMode() end)
    -- The bar closes under the pointer here, and the tooltip must not stay behind.
    Bar.close:HookScript("OnHide",function(self) if GameTooltip:IsOwned(self) then GameTooltip:Hide() end end)
    E.LayoutFrames.Register("bar",frame,{title="Edit Mode bar",position=function(sw,sh,w)
        return (sw-w)/2,E.LayoutFrames.Preferences().barSide=="top" and sh-60 or 10
    end})
    Bar.lock:SetFrameLevel(frame:GetFrameLevel()+25)
    Bar.close:SetFrameLevel(frame:GetFrameLevel()+25)
    frame:Hide();return frame
end
local refreshBar
local PIVOT_GLYPHS={[0]="origin","center","bottom","vertex"}
function Bar.Refresh()
    if not Bar.frame or not Bar.frame:IsShown() or not E.db then return end
    -- The guard blocks re-entry within one frame. A guard left over from an earlier
    -- frame means a "script ran too long" abort skipped its reset; clear it.
    local now=GetTime and GetTime() or 0
    if Bar.refreshing and Bar.refreshing==now then return end
    Bar.refreshing=now
    -- One failing control must not leave the bar, inspector and hints frozen until /reload:
    -- clear the guard first, then report the error through the normal handler.
    -- The bar, hints, Inspector and popover fields share one snap snapshot for the refresh.
    local snapping=E.LayoutsSnapping
    if snapping then snapping.BeginShare() end
    local ok,err=pcall(refreshBar)
    if snapping then snapping.EndShare() end
    Bar.refreshing=false;Bar.refreshState=nil
    if not ok then (geterrorhandler and geterrorhandler() or error)(err) end
end
refreshBar=function()
    E.LiteControls.Publish();local state=State.Snapshot();local runtime=E.LayoutsRuntime
    Bar.refreshState=state
    -- Placement and carrying use Grab controls without changing the chosen click behavior.
    local behavior=state.world and (state.placing or state.carrying) and "grab" or runtime.Behavior()
    Bar.inactiveHover.Refresh()
    for id,t in pairs(Bar.trays) do Chips.SetShown(t,id==behavior) end
    local open=Menus.current;local openAnchor=open and open.anchor
    if openAnchor and openAnchor.GetParent then
        for id,t in pairs(Bar.trays) do if id~=behavior and openAnchor:GetParent()==t then Menus.Close();break end end
    end
    for id,b in pairs(Bar.behaviors) do
        b:SetSelected(id==behavior);b:SetBinding(State.Key(id=="select" and "selectToggle" or id));Chips.SetShown(b.ActiveCaret,id==behavior)
        Chips.SetEnabled(b,not state.interacting and (id~="paint" or E.PaintBehavior.Available()))
    end
    for id,b in pairs(Bar.tools) do b:SetSelected(state.tool==id);b:SetBinding(State.Key(id)) end
    local s=E.LayoutsSnapping.Snapshot();Bar.snap:SetSelected(s.enabled)
    -- The field is there only for one value: Static's one step or a turn. Scale shows Precision's.
    local tool=snapTool(state);local one=tool=="rotationStep" or tool=="move" and s.uniform and not s.perAxis
    Chips.SetText(Bar.snap.Unit,tool=="move" and "yd" or tool=="rotationStep" and "deg" or "")
    Chips.SetShown(Bar.snap.Label,true);Chips.SetShown(Bar.snap.Field,one);Chips.SetShown(Bar.snap.Unit,one)
    Chips.SetText(Bar.snap.Dynamic,tool=="scale" and string.format("%.3g",scaleStep()) or s.perAxis and "Per axis" or "Dynamic")
    Chips.SetShown(Bar.snap.Dynamic,not one)
    if one and Bar.snap.Field.Refresh then Bar.snap.Field.Refresh() end
    Bar.gizmo.Refresh();Chips.SetGlyph(Bar.gizmo.Glyph,(tonumber(EPSILON_EDIT_MODE_SPACE) or 1)==1 and "orient-local" or "orient-world")
    local pivot=runtime.PivotState();Bar.pivot:SetSelected(pivot.picking)
    local pivotMode=pivot.picking and tonumber(EPSILON_EDIT_MODE_LITEPIVOTPICKKIND) or pivot.mode
    Chips.SetGlyph(Bar.pivot.Glyph,"pivot-"..(PIVOT_GLYPHS[pivotMode or 0] or "origin"))
    if pivotMode==3 then Bar.pivot.ShowValue("Vertex");Chips.Pips(Bar.pivot,3,0)
    else Bar.pivot.Refresh() end
    Bar.rest.Refresh();Bar.wheel.Refresh();Bar.selectPrecision.Refresh();Bar.grabSnap.Refresh()
    Bar.wheel.SetSnapped(s.enabled);Bar.selectPrecision.SetSnapped(s.enabled)
    -- Spawn: a pin while every value is set, a dice once one is random, dimmed while both are off.
    local spawnText,spawnRandom,spawnOn=E.GrabTransform.Summary()
    Bar.random:SetSelected(spawnOn);Chips.SetText(Bar.random.Value,spawnText)
    Chips.SetGlyph(Bar.random.Glyph,spawnRandom and "dice" or "fixed");Chips.SetDesaturated(Bar.random.Glyph,not spawnOn)
    local camera=E.LiteNoclip;Bar.noclip:SetSelected(camera.CameraEnabled() or camera.MovementEnabled())
    Bar.find:SetBinding(State.Key("nearby"));Bar.catalogue:SetBinding(State.Key("catalogue"))
    Bar.find:SetSelected(E.NearbyObjects and E.NearbyObjects.open or false)
    Bar.undo.Key:SetText(State.Key("undo"));Bar.redo.Key:SetText(State.Key("redo"))
    for _,b in ipairs({Bar.undo,Bar.redo}) do
        Chips.SetShown(b.Label,b:GetWidth()-24-5-5-b.Key:GetWidth()>=34)
    end
    local cat=E.Cat and E.Cat.Panel;Bar.catalogue:SetSelected(cat and cat.IsShown and cat.IsShown() or false)
    Bar.settings:SetSelected(E.DockSettings.frame and E.DockSettings.frame:IsShown() or false)
    Chips.SetShown(Bar.Brand,E.LayoutFrames.Preferences().barMode~="floating" and Bar.frame:GetWidth()-Bar.width>240)
    Chips.SetEnabled(Bar.undo,E.History and E.History:CanUndo() or false);Chips.SetEnabled(Bar.redo,E.History and E.History:CanRedo() or false)
    Chips.SetEnabled(Bar.undoLast,E.RemovedList and E.RemovedList.CanUndoLast and E.RemovedList.CanUndoLast() or false)
    Bar.lock:SetSelected(not E.LayoutFrames.Preferences().locked);Chips.SetGlyph(Bar.lock.Glyph,E.LayoutFrames.Preferences().locked and "lock" or "unlock")
    if E.RemovedList then Chips.SetText(Bar.removed.Value,E.RemovedList.Count()) end
    if behavior=="cleanup" then Bar.LayoutCleanupTray() end
    local ignored=E.SelectionFilter.LayoutCount()
    Chips.SetText(Bar.filter.Value,ignored>0 and (ignored.." off") or "All")
    Bar.ShowFilterPending(E.SelectionFilter.GetState())
    if E.PaintBehavior and behavior=="paint" then
        local p=E.PaintBehavior.Preferences();local color=p.mode~="spell"
        Bar.paintMode.Refresh();Bar.saturation.Refresh();Bar.transparency.Refresh()
        Bar.paintColor:SetShown(color);Bar.saturation:SetShown(color);Bar.transparency:SetShown(color);Bar.spell:SetShown(not color);Bar.pickup:SetShown(color);Bar.applySpell:SetShown(not color);Bar.removeSpell:SetShown(not color)
        local erasing=E.PaintBehavior.GetErase()
        Bar.applySpell:SetSelected(not erasing);Bar.removeSpell:SetSelected(erasing)
        Bar.paintColor.Swatch:SetColorTexture(p.r,p.g,p.b,1);Bar.paintColor:SetText(string.format("#%02X%02X%02X",math.floor(p.r*255+.5),math.floor(p.g*255+.5),math.floor(p.b*255+.5)));Bar.pickup:SetSelected(E.PaintBehavior.GetPickup())
        Bar.eraser:SetSelected(erasing);Bar.eraser:SetShown(color)
    end
    if E.Hotbar then E.Hotbar.Refresh() end
    if E.DockInspector then E.DockInspector.Refresh(state) end
    if E.HintStyles then E.HintStyles.Refresh(state) end
    if Menus.current then
        local popup=Menus.current;local now=GetTime()
        if popup.Refresh and (not popup.layoutsLastRefresh or now-popup.layoutsLastRefresh>=.3) then
            popup.layoutsLastRefresh=now;popup.Refresh(popup)
        end
        Skin.Refresh(popup);popup.barRefreshedAt=now
    end
    if E.RefreshLayoutsEscape then E.RefreshLayoutsEscape() end
end
function Bar.ApplyVisibility()
    if not E.db then return end
    Bar.Ensure();local open=E.IsMenuOpen() or E.IsEditMode()
    E.LayoutFrames.SetShown(open);Bar.frame:SetShown(open)
    if EpsilonEditModeBar then EpsilonEditModeBar:Hide() end
    if EpsilonEditModeEditBar then EpsilonEditModeEditBar:Hide() end
    if EpsilonEditModeInstructions then EpsilonEditModeInstructions:Hide() end
    if open then E.LayoutFrames.Apply();Bar.Refresh() end
    E.LayoutsRuntime.Pump()
end
