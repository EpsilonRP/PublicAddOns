local _, E = ...
local Layout = {frames={},naturalBarWidth=1418.46875}
E.LayoutFrames = Layout
local Chips, Skin = E.BarChips, E.DockSkin
local function clamp(v,a,b) return math.max(a,math.min(math.max(a,b),v)) end
function Layout.Preferences()
    if not E.db then return nil end
    if type(E.db.layouts)~="table" then E.MigrateLayoutsSettings(E.db) end
    return E.db.layouts
end
-- The layouts are the editor's only presentation; they are active once the settings have loaded.
function Layout.Active()
    return Layout.Preferences()~=nil
end
function Layout.Scale()
    local cap=math.max(.5,math.min(2,(UIParent:GetWidth()-24)/Layout.naturalBarWidth))
    return math.min(cap,clamp(tonumber(E.db and E.db.liteWindowScale) or 1,.5,2)),cap
end
function Layout.Ensure()
    if not Layout.layer then
        local layer=CreateFrame("Frame","EpsilonEditModeLayoutsLayer",UIParent)
        layer:SetFrameStrata("HIGH");layer:SetPoint("BOTTOMLEFT",UIParent,"BOTTOMLEFT")
        Layout.layer=layer
    end
    local scale=Layout.Scale()
    local layer=Layout.layer
    -- Save observed values after writing: the client can round requested sizes
    -- and scales. Repeated Ensure calls must not relayout every descendant.
    if Layout.requestedScale~=scale or layer:GetScale()~=Layout.actualScale then
        layer:SetScale(scale);Layout.requestedScale=scale;Layout.actualScale=layer:GetScale()
    end
    local w,h=UIParent:GetWidth()/scale,UIParent:GetHeight()/scale
    if Layout.requestedWidth~=w or Layout.requestedHeight~=h or
        layer:GetWidth()~=Layout.actualWidth or layer:GetHeight()~=Layout.actualHeight then
        layer:SetSize(w,h);Layout.requestedWidth,Layout.requestedHeight=w,h
        Layout.actualWidth,Layout.actualHeight=layer:GetWidth(),layer:GetHeight()
    end
    return Layout.layer
end
function Layout.Insets()
    local p=Layout.Preferences();local edge=p.hintStyle=="edge"
    return (p.barMode=="top" and 50 or 0)+(edge and p.hintSide=="top" and 24 or 0),
        (p.barMode=="bottom" and 50 or 0)+(edge and p.hintSide=="bottom" and 24 or 0)
end
function Layout.BelowTopFrames(x0,x1,top)
    local sh=Layout.Ensure():GetHeight();local p=Layout.Preferences()
    for _,id in ipairs({"bar","hotbar"}) do
        local item=Layout.frames[id]
        if item and item.x and item.y and (id~="bar" or p.barMode=="floating") and (id~="hotbar" or p.hotbarShown) then
            local f=item.frame;local y=sh-item.y-f:GetHeight()
            if y<200 and item.x<x1 and item.x+f:GetWidth()>x0 then top=math.max(top,y+f:GetHeight()+10) end
        end
    end
    return top
end
function Layout.InspectorPosition(w,h)
    local layer=Layout.Ensure();local top=Layout.Insets();local x=layer:GetWidth()-w-24
    return x,layer:GetHeight()-h-Layout.BelowTopFrames(x,x+w,math.max(90,top+24))
end
-- Coordinates are in the scaled layer and measured from the bottom-left.
function Layout.ClampPosition(x,y,w,h,screenW,screenH)
    x=clamp(x,10,screenW-w-10);y=clamp(y,10,screenH-h-10)
    return x,y
end
-- The default chat area of the 9.2.7 client, in UIParent units from its bottom-left: ChatFrame1
-- at (32, menuBarTop+40), 430x120, with its background and border, the tab strip above, the edit
-- box below and the button frame at its left. menuBarTop is 75 wider than 4:3, else 55.
function Layout.DefaultChatRect(uiWidth,uiHeight)
    local base=(uiHeight>0 and uiWidth/uiHeight>4/3+1e-6) and 115 or 95
    return -2,base-34,490,base+155
end
-- A default spot that would cover the default chat moves to the chat's right, or above it when
-- the screen is too narrow. Positions the player saved never come here. Layer units.
function Layout.AvoidChat(x,y,w,h,sw,sh,scale)
    scale=scale or 1
    local l,b,r,t=Layout.DefaultChatRect(sw*scale,sh*scale)
    l,b,r,t=l/scale,b/scale,r/scale,t/scale
    if x>=r or x+w<=l or y>=t or y+h<=b then return x,y end
    if r+8+w<=sw-10 then return r+8,y end
    return x,t+8
end
function Layout.SnapPosition(x,y,w,h,sw,sh)
    if math.abs(x-10)<=22 then x=10 elseif math.abs(x+w-(sw-10))<=22 then x=sw-w-10 end
    if math.abs(y-10)<=22 then y=10 elseif math.abs(y+h-(sh-10))<=22 then y=sh-h-10 end
    return x,y
end
-- A frame's grow point stays still while its size changes, as a fraction of its width and
-- height. A saved position with a point holds where that point is; one without holds the
-- frame's bottom-left corner.
Layout.GROW={TOPLEFT={0,1},TOP={.5,1},TOPRIGHT={1,1},LEFT={0,.5},CENTER={.5,.5},RIGHT={1,.5},
    BOTTOMLEFT={0,0},BOTTOM={.5,0},BOTTOMRIGHT={1,0}}
function Layout.ToPoint(x,y,w,h,point)
    local g=Layout.GROW[point] or Layout.GROW.BOTTOMLEFT
    return x+w*g[1],y+h*g[2]
end
function Layout.FromPoint(px,py,w,h,point)
    local g=Layout.GROW[point] or Layout.GROW.BOTTOMLEFT
    return px-w*g[1],py-h*g[2]
end
-- A saved spot keeps its distance to the nearest layer edges when the layer's size changes (the
-- UI scale, the window or the resolution), so a frame by the right or top edge stays there. Saves
-- made before the layer size was recorded with them keep their absolute place.
function Layout.SavedPoint(saved,sw,sh)
    local x,y,w0,h0=tonumber(saved.x),tonumber(saved.y),tonumber(saved.sw),tonumber(saved.sh)
    if w0 and w0>0 and x>w0/2 then x=sw-(w0-x) end
    if h0 and h0>0 and y>h0/2 then y=sh-(h0-y) end
    return x,y
end
function Layout.Spot(px,py,point)
    local layer=Layout.Ensure()
    return {x=px,y=py,point=point,sw=layer:GetWidth(),sh=layer:GetHeight()}
end
-- Anchors a frame by its grow point at the bottom-left corner (x, y), in layer units.
function Layout.Anchor(f,point,x,y,w,h)
    point=Layout.GROW[point] and point or "BOTTOMLEFT"
    local px,py=Layout.ToPoint(x,y,w,h,point);local scale=f:GetScale()
    f:ClearAllPoints();f:SetPoint(point,Layout.layer,"BOTTOMLEFT",px/scale,py/scale)
end
local function growPoint(item)
    return type(item.spec.growPoint)=="function" and item.spec.growPoint() or nil
end
local function place(id,item)
    if type(item.spec.restorePosition)=="function" then
        item.spec.restorePosition();return
    end
    local layer=Layout.layer;local p=Layout.Preferences();local f=item.frame
    f:SetParent(layer);f:SetScale(id=="hints" and (p.hintStyle=="corner" and .82 or 1) or item.spec.scale or 1)
    if id=="bar" and p.barMode=="floating" then f:SetWidth(Layout.naturalBarWidth) end
    local w,h=f:GetWidth()*f:GetScale(),f:GetHeight()*f:GetScale()
    local sw,sh=layer:GetWidth(),layer:GetHeight();local x,y
    local positionID=id=="hints" and (p.hintStyle=="corner" and "cornerHints" or "compactHints") or id
    local saved=p.positions[positionID]
    if type(saved)=="table" and tonumber(saved.x) and tonumber(saved.y) then
        local px,py=Layout.SavedPoint(saved,sw,sh);x,y=Layout.FromPoint(px,py,w,h,saved.point)
    elseif type(item.spec.position)=="function" then x,y=item.spec.position(sw,sh,w,h)
    else x,y=sw-w-24,sh-h-92 end
    if id=="bar" and p.barMode~="floating" then
        local _,bottom=Layout.Insets()
        f:SetWidth(sw);w=sw;x=0;y=p.barMode=="top" and sh-h or bottom-h
    end
    if id=="bar" then
        f.layoutsSurfaceKind=p.barMode=="floating" and "strip" or "edge-"..p.barMode
        f:RefreshSurface()
        if not saved and p.barMode=="floating" then
            local top,bottom=Layout.Insets();y=p.barSide=="top" and sh-top-h-10 or bottom+10
        end
    end
    if id=="hotbar" and not saved and Layout.frames.bar then
        local bar=Layout.frames.bar
        if p.barMode~="floating" then x=(sw-w)/2 else x=bar.x+(bar.frame:GetWidth()-w)/2 end
        local _,bottom=Layout.Insets()
        y=p.barMode=="top" and bottom+10 or bar.y<sh/2 and bar.y+bar.frame:GetHeight()+8 or bar.y-h-8
        x,y=Layout.AvoidChat(x,y,w,h,sw,sh,layer:GetScale())
    end
    if id~="bar" or p.barMode=="floating" then
        x,y=Layout.ClampPosition(x,y,w,h,sw,sh)
    end
    Layout.Anchor(f,growPoint(item),x,y,w,h)
    item.x,item.y=x,y
end
local function dragEnd(item)
    local d=Layout.drag;if not d or d.item~=item then return end
    local p=Layout.Preferences();local f=item.frame;local layer=Layout.layer
    local w,h=f:GetWidth()*f:GetScale(),f:GetHeight()*f:GetScale()
    local x,y=Layout.SnapPosition(item.x,item.y,w,h,layer:GetWidth(),layer:GetHeight())
    local id=item.id=="hints" and (p.hintStyle=="corner" and "cornerHints" or "compactHints") or item.id
    local point=growPoint(item)
    if point then local px,py=Layout.ToPoint(x,y,w,h,point);p.positions[id]=Layout.Spot(px,py,point)
    else p.positions[id]=Layout.Spot(x,y) end
    Layout.drag=nil;Layout.Apply(true)
end
local function mover(item)
    if item.mover then return end
    local f=item.frame;local m=CreateFrame("Frame",nil,f,"BackdropTemplate")
    m:SetPoint("TOPLEFT",-4,4);m:SetPoint("BOTTOMRIGHT",4,-4);m:SetFrameLevel(f:GetFrameLevel()+20)
    m:EnableMouse(true);m:RegisterForDrag("LeftButton")
    m:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8",edgeFile="Interface\\Buttons\\WHITE8X8",edgeSize=1})
    m:SetBackdropColor(.11,.08,.03,.38);m:SetBackdropBorderColor(1,.82,0,.85)
    local label=Chips.Label(m,item.spec.title or item.id,0,0,11.5);label:ClearAllPoints();label:SetPoint("CENTER");m.Label=label
    m:SetScript("OnDragStart",function()
        local p=Layout.Preferences()
        if InCombatLockdown() or p.locked or (item.id=="bar" and p.barMode~="floating") then return end
        local cx,cy=GetCursorPosition();local s=Layout.layer:GetEffectiveScale()
        Layout.drag={item=item,x=cx/s,y=cy/s,startX=item.x,startY=item.y}
    end)
    m:SetScript("OnDragStop",function() dragEnd(item) end)
    m:SetScript("OnMouseUp",function() dragEnd(item) end)
    m:SetScript("OnUpdate",function()
        local d=Layout.drag;if not d or d.item~=item then return end
        if InCombatLockdown() or not IsMouseButtonDown("LeftButton") then dragEnd(item);return end
        local cx,cy=GetCursorPosition();local s=Layout.layer:GetEffectiveScale()
        local x,y=d.startX+cx/s-d.x,d.startY+cy/s-d.y
        x,y=Layout.SnapPosition(x,y,f:GetWidth()*f:GetScale(),f:GetHeight()*f:GetScale(),Layout.layer:GetWidth(),Layout.layer:GetHeight())
        item.x,item.y=x,y;f:ClearAllPoints();f:SetPoint("BOTTOMLEFT",Layout.layer,"BOTTOMLEFT",x/f:GetScale(),y/f:GetScale())
    end)
    item.mover=m;m:Hide()
end
function Layout.Register(id,frame,spec)
    if not frame then return end
    local item=Layout.frames[id]
    if item and item.frame==frame then return item end
    item={id=id,frame=frame,spec=spec or {}};Layout.frames[id]=item
    if item.spec.movable~=false then mover(item) end
    if Layout.Active() then Layout.Ensure();place(id,item) end
    return item
end
function Layout.Window()
    if Layout.window then return Layout.window end
    local f=E.BarMenus.Popup("EpsilonEditModeLayoutWindow",300,324,"Layout")
    Layout.window=f
    f.Close:Hide();f:SetMovable(true)
    f.Escape=function()
        Layout.SetLocked(true);return true
    end
    Chips.Label(f,"Frames unlocked",65.328,-17,10.5,150,{.663,.616,.518})
    local note=Chips.Label(f,"Drag floating frames to move them. Choose the bar's style and place below.",13,-33,10.5,274,{.81,.77,.67})
    note:SetWordWrap(true);note:SetHeight(26)
    local function section(label,y)
        local text=Chips.Label(f,label:upper(),13,y,10,nil,{.72,.604,.392})
        local line=f:CreateTexture(nil,"BORDER");line:SetColorTexture(.84,.70,.38,.25)
        line:SetPoint("LEFT",text,"RIGHT",8,0);line:SetPoint("RIGHT",f,"RIGHT",-13,0);line:SetHeight(1)
    end
    local function row(label,y,values,getter,setter,dim)
        local text=Chips.Label(f,label,dim and 23 or 13,y-3,11,nil,dim and {.72,.68,.58} or {1,.85,.45})
        local x=93
        for i,v in ipairs(values) do
            local b=Chips.Button(f,v[2],x,y,v[3],function() setter(v[1]) end,{height=20,kind="segment",fontSize=10.5,center=true})
            b.Label:ClearAllPoints();b.Label:SetPoint("CENTER");b.Label:SetWidth(v[3]-4)
            b.Refresh=function()
                b:SetSelected(getter()==v[1]);local enabled=not dim or Layout.Preferences().hintStyle=="edge" or Layout.Preferences().hintStyle=="compact"
                b:SetEnabled(enabled);text:SetAlpha(enabled and 1 or .45)
            end
            x=x+v[3]
        end
    end
    section("Bar",-67)
    row("Style",-86,{{"floating","Floating",55.984375},{"edge","Edge to edge",81.3125}},function() return Layout.Preferences().barMode=="floating" and "floating" or "edge" end,function(v) Layout.SetBarMode(v=="floating" and "floating" or Layout.Preferences().barSide or "bottom") end)
    row("Place",-113,{{"top","Top",35.15625},{"bottom","Bottom",52.65625}},function() return Layout.Preferences().barSide or "bottom" end,Layout.SetBarSide)
    section("Hints",-143)
    row("Style",-162,{{"edge","Edge",41.671875},{"compact","Compact",61.765625},{"corner","Corner",50.453125},{"off","Off",32.1875}},function() return Layout.Preferences().hintStyle end,Layout.SetHintStyle)
    row("Side",-189,{{"top","Top",35.15625},{"bottom","Bottom",52.65625}},function() return Layout.Preferences().hintSide end,Layout.SetHintSide,true)
    section("Frames",-219)
    row("Hotbar",-238,{{true,"Shown",50.671875},{false,"Hidden",52.4375}},function() return Layout.Preferences().hotbarShown end,Layout.SetHotbarShown)
    local line=f:CreateTexture(nil,"BORDER");line:SetColorTexture(.84,.70,.38,.25);line:SetPoint("TOPLEFT",13,-270);line:SetSize(274,1)
    -- The design sized this plate for a narrower font. In the client's font the label was cut to
    -- "Reset positio...", so the plate grows to fit its label, up to the lock button.
    local reset=Chips.Button(f,"Reset positions",13,-279,132.265625,function() Layout.ResetPositions() end,{height=34,fontSize=12,glyph="reset",glyphSize=16,kind="plate"})
    function reset.Refresh()
        local label=reset.Label;local font,size=label:GetFont()
        local key=tostring(font)..":"..tostring(size)..":"..tostring(reset:GetEffectiveScale())
        if reset.fitKey==key then return end
        reset.fitKey=key
        label:ClearAllPoints();label:SetPoint("LEFT",34,0)
        reset:SetWidth(math.min(236,math.max(132.265625,math.ceil(label:GetStringWidth())+48)))
        label:SetPoint("RIGHT",-9,0)
    end
    reset.Refresh()
    local lock=Chips.Button(f,"",257,-281,30,function() Layout.SetLocked(true) end,{height=30,kind="lock",tooltip="Lock the frames (Esc)"})
    Chips.Glyph(lock,"unlock",20,5,0);lock:SetSelected(true)
    Layout.Register("layoutWindow",f,{title="Layout",movable=false,position=function(sw,sh,w,h) return (sw-w)/2,sh*.75-h end})
    local head=CreateFrame("Frame",nil,f);head:SetPoint("TOPLEFT");head:SetPoint("TOPRIGHT");head:SetHeight(31);head:EnableMouse(true);head:RegisterForDrag("LeftButton")
    head:SetScript("OnDragStart",function() if not InCombatLockdown() then f.moving=true;f:StartMoving() end end)
    head:SetScript("OnDragStop",function()
        if not f.moving then return end
        f:StopMovingOrSizing();f.moving=nil
        local x,y=f:GetLeft(),f:GetBottom()
        if x and y then local ratio=f:GetEffectiveScale()/Layout.layer:GetEffectiveScale();Layout.Preferences().positions.layoutWindow=Layout.Spot(x*ratio,y*ratio) end
        Layout.Apply(true)
    end)
    return f
end
local function set(key,value) local p=Layout.Preferences();if not p then return end;p[key]=value;Layout.Apply(true) end
function Layout.SetBarMode(v)
    if v~="floating" and v~="top" and v~="bottom" then return end
    if v~="floating" then Layout.Preferences().barSide=v end
    set("barMode",v)
end
function Layout.SetBarSide(v)
    if v~="top" and v~="bottom" then return end
    local p=Layout.Preferences();p.barSide=v
    if p.barMode~="floating" then return Layout.SetBarMode(v) end
    -- An edge placement, worked out on every layout, so it stays at the top or bottom, centered,
    -- through UI scale and window changes. Dragging the bar saves a spot of its own.
    p.positions.bar=nil
    Layout.Apply(true)
end
function Layout.SetHintStyle(v) if v=="edge" or v=="compact" or v=="corner" or v=="off" then set("hintStyle",v) end end
function Layout.SetHintSide(v) if v=="top" or v=="bottom" then set("hintSide",v) end end
function Layout.SetHotbarShown(v) set("hotbarShown",not not v) end
function Layout.SetLocked(v) set("locked",not not v) end
function Layout.SetScale(v)
    v=tonumber(v);if not v or v~=v then return false end
    E.db.liteWindowScale=clamp(v,.5,2);Layout.Apply(true)
    if E.DockSettings and E.DockSettings.ApplyScale then E.DockSettings.ApplyScale() end
    return true
end
function Layout.ResetPositions()
    local p=Layout.Preferences();p.positions={};E.db.dock1.inspectorPos=nil;E.db.dock1.settingsPos=nil
    if E.DockSettings and E.DockSettings.ResetPositions then E.DockSettings.ResetPositions(true) end
    local cat=_G.EpsilonGameobjectCatalogue
    local panel=cat and cat.Cat and cat.Cat.Panel
    if panel and panel.ResetEditorPosition then panel.ResetEditorPosition() end
    Layout.Apply(true)
end
function Layout.Apply(force)
    if not Layout.Active() then return end
    local layer=Layout.Ensure();local p=Layout.Preferences();local scale=Layout.Scale()
    local signature=table.concat({layer:GetWidth(),layer:GetHeight(),scale,p.barMode,p.hintStyle,p.hintSide,tostring(p.locked),tostring(p.hotbarShown)},":")
    if not force and Layout.signature==signature then return end
    Layout.signature=signature
    for _,id in ipairs({"bar","hotbar"}) do local item=Layout.frames[id];if item and (not Layout.drag or Layout.drag.item~=item) then place(id,item) end end
    for id,item in pairs(Layout.frames) do if id~="bar" and id~="hotbar" and not item.frame.moving and (not Layout.drag or Layout.drag.item~=item) then place(id,item) end
        if item.mover then item.mover:SetShown(not p.locked and (id~="bar" or p.barMode=="floating")) end
    end
    if not p.locked then Layout.Window():Show();Skin.Refresh(Layout.window)
    elseif Layout.window then Layout.window:Hide() end
    local cat=_G.EpsilonGameobjectCatalogue;local panel=cat and cat.Cat and cat.Cat.Panel
    if panel and panel.SetEditorLayout then
        local top,bottom=Layout.Insets();local frame=panel.GetFrame and panel.GetFrame();local width=frame and frame:GetWidth() or 550
        panel.SetEditorLayout({parent=layer,scale=1,top=Layout.BelowTopFrames(12,12+width,top+12),bottom=bottom+12,width=layer:GetWidth(),height=layer:GetHeight()})
    end
    if E.HintStyles then E.HintStyles.signature=nil;E.HintStyles.Refresh() end
    if E.Hotbar then E.Hotbar.Refresh() end
end
function Layout.SetShown(show)
    local layer=Layout.Ensure();layer:SetShown(show)
    if not show then
        -- The bar's refresh keeps the layout's Escape claim and stops once hidden. Every close,
        -- and a switch to the other look with Edit Mode still open, comes through here.
        if E.RefreshLayoutsEscape then E.RefreshLayoutsEscape() end
        -- The Settings window stays open across Edit Mode; other popovers close.
        local keep=E.BarMenus.current
        if keep and not keep.keepOutsideEditMode then keep=nil end
        if keep then E.BarMenus.current=nil end
        E.BarMenus.Close();Layout.drag=nil
        if keep then E.BarMenus.current=keep end
    end
    local settings=E.DockSettings and E.DockSettings.frame
    if settings and settings:IsShown() then E.DockSettings.ApplyScale() end
    local cat=_G.EpsilonGameobjectCatalogue;local panel=cat and cat.Cat and cat.Cat.Panel
    if not show and panel and panel.SetEditorLayout then panel.SetEditorLayout(nil) end
end
