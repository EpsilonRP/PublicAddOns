local _, EditMode = ...
local Skin = { name = "housing" }
EditMode.DockSkin = Skin
-- Packed images are drawn from their sprite sheet (the Catalogue's Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = EditMode.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetCoord(texture, ...) local s = EditMode.Sheets; if s then return s.TexCoord(texture, ...) end return texture:SetTexCoord(...) end
local Art = EditMode.DockArt
local setUIFont = EditMode.UIFont and EditMode.UIFont.Set or function(label, path, size, flags) label:SetFont(path, size, flags) end

-- Housing uses Friz for prose and headings, WC3 Friz for control labels.
local colors={heading={1,209/255,0},muted={166/255,158/255,143/255},
    soft={.86,.84,.80},value={1,1,1},control={1,209/255,0}}
local layoutColors={heading={1,209/255,0},control={1,216/255,114/255},
    body={239/255,229/255,207/255},soft={207/255,196/255,171/255},
    muted={169/255,157/255,132/255},value={1,1,1},numeric={230/255,219/255,194/255}}
function Skin.LayoutsFont(label,size,role)
    role=role or "heading"
    setUIFont(label,role=="numeric" and "Fonts\\ARIALN.TTF" or "Fonts\\FRIZQT__.TTF",size or 11,"")
    label:SetShadowColor(0,0,0,.9);label:SetShadowOffset(1,-1)
    label:SetTextColor(unpack(layoutColors[role] or layoutColors.body))
end
function Skin.Font(label,size,role)
    role=role or "heading"
    if EditMode.LayoutFrames and EditMode.LayoutFrames.Active() then
        return Skin.LayoutsFont(label,size,role)
    end
    setUIFont(label,role=="numeric" and "Fonts\\ARIALN.TTF" or role=="control" and EditMode.LiteButtonSkin.font or "Fonts\\FRIZQT__.TTF",size or 11,"")
    label:SetShadowColor(0,0,0,.9);label:SetShadowOffset(0,-1)
    label:SetTextColor(unpack(colors[role] or colors.heading))
end
function Skin.Text(parent, text, x, y, size, width, role)
    local label = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    Skin.Font(label, size or 11, role)
    label:SetPoint("TOPLEFT", x, y)
    label:SetText(text)
    label:SetJustifyH("LEFT")
    if width then label:SetWidth(width); label:SetWordWrap(true) end
    return label
end
-- Use ordinary alpha textures for the rounded fills. No MaskTexture state is
-- shared with text or controls. Straight spans keep the catalogue tile at 512
-- units; pre-cut corners sample its matching phase instead of stretching it.
function Skin.RoundedWindow(parent,options)
    options=options or {}
    local cornerPrefix=options.cornerPrefix or "inspector"
    local f=parent
    local catalogueStyle=EpsilonGameobjectCatalogue and EpsilonGameobjectCatalogue.Cat and EpsilonGameobjectCatalogue.Cat.Style
    f.fill={};f.rim={};f.glow={};f.shadows={}
    for i=1,7 do
        local bg=f:CreateTexture(nil,"BACKGROUND",nil,1);f.fill[i]=bg
        if catalogueStyle and type(catalogueStyle.WindowBackground)=="function" then
            catalogueStyle.WindowBackground(bg)
        else
            -- Older live catalogue copies can receive this scoped picker update.
            bg:SetVertexColor(.45,.45,.45,.75)
        end
    end
    for i=1,9 do
        f.rim[i]=f:CreateTexture(nil,"BORDER")
        f.glow[i]=f:CreateTexture(nil,"BACKGROUND",nil,-2)
        f.shadows[i]=f:CreateTexture(nil,"BACKGROUND",nil,-3)
    end
    if options.header then
        f.windowHeader={}
        for i=1,3 do
            local t=f:CreateTexture(nil,"BACKGROUND",nil,3);f.windowHeader[i]=t
            SheetTexture(t,EditMode.MEDIA.."layouts/inspector-header.tga");t:SetHeight(32)
            if i==1 then
                t:SetPoint("TOPLEFT",1,-1);t:SetWidth(12);SheetCoord(t,0,12/512,0,1)
            elseif i==3 then
                t:SetPoint("TOPRIGHT",-1,-1);t:SetWidth(12);SheetCoord(t,286/512,298/512,0,1)
            else
                t:SetPoint("TOPLEFT",13,-1);t:SetPoint("TOPRIGHT",-13,-1);SheetCoord(t,12/512,286/512,0,1)
            end
        end
    end
    function f:Paint(group)
        self.windowGroup=group==true
        local w,h=parent:GetWidth(),parent:GetHeight();local cap=12
        -- The art depends only on the size and the group look. The Inspector asks on every
        -- 0.1 s refresh; resizable windows also ask from OnSizeChanged.
        local lit=group and true or false
        if self.roundedWidth==w and self.roundedHeight==h and self.roundedGroup==lit then return end
        self.roundedWidth,self.roundedHeight,self.roundedGroup=w,h,lit
        local rects={{12,0,w-24,12},{0,12,w,h-24},{12,h-12,w-24,12}}
        for i,r in ipairs(rects) do
            local t=self.fill[i];t:ClearAllPoints();t:SetPoint("TOPLEFT",r[1],-r[2]);t:SetSize(r[3],r[4])
            t:SetTexture(EditMode.MEDIA.."catalogue/panel-bg-tile.tga","REPEAT","REPEAT")
            t:SetTexCoord(r[1]/512,(r[1]+r[3])/512,r[2]/512,(r[2]+r[4])/512)
        end
        for i=1,4 do
            local right=i%2==0;local bottom=i>2;local t=self.fill[i+3]
            t:ClearAllPoints();t:SetPoint("TOPLEFT",right and w-cap or 0,bottom and -h+cap or 0);t:SetSize(cap,cap)
            if bottom then
                local slot=(math.floor(h+.5)%512)*2+(right and 1 or 0)
                local x,y=(slot%32)*16,math.floor(slot/32)*16
                SheetTexture(t,EditMode.MEDIA.."layouts/"..cornerPrefix.."-background-bottom.tga")
                SheetCoord(t,x/512,(x+cap)/512,y/512,(y+cap)/512)
            else
                local x=right and 16 or 0
                SheetTexture(t,EditMode.MEDIA.."layouts/"..cornerPrefix.."-background-top.tga")
                SheetCoord(t,x/32,(x+cap)/32,0,cap/16)
            end
        end
        local xs,ys,uv={0,cap,w-cap,w},{0,cap,h-cap,h},{0,cap/128,1-cap/128,1}
        for row=1,3 do for col=1,3 do
            local i=(row-1)*3+col;local rim=self.rim[i]
            rim:ClearAllPoints();rim:SetPoint("TOPLEFT",xs[col],-ys[row]);rim:SetSize(xs[col+1]-xs[col],ys[row+1]-ys[row])
            SheetTexture(rim,EditMode.MEDIA.."layouts/inspector-"..(group and "blue" or "gold")..".tga")
            SheetCoord(rim,uv[col],uv[col+1],uv[row],uv[row+1])
            local t=self.glow[i];t:SetShown(group)
            local gx,gy={-14,12,w-12,w+14},{14,-12,-h+12,-h-14}
            SheetTexture(t,EditMode.MEDIA.."layouts/inspector-glow.tga")
            local gu={0,26/128,102/128,1}
            SheetCoord(t,gu[col],gu[col+1],gu[row],gu[row+1]);t:ClearAllPoints();t:SetPoint("TOPLEFT",gx[col],gy[row])
            t:SetSize(gx[col+1]-gx[col],gy[row]-gy[row+1])
            local shade=self.shadows[i];SheetTexture(shade,EditMode.MEDIA.."layouts/inspector-shadow.tga")
            -- Match the art's 32-unit top padding so the blur ends at zero alpha.
            local sx,sy,su,sv={-22,12,w-12,w+22},{32,-12,-h+12,-h-32},{0,34/128,94/128,1},{0,44/128,84/128,1}
            shade:ClearAllPoints();shade:SetPoint("TOPLEFT",sx[col],sy[row]);shade:SetSize(sx[col+1]-sx[col],sy[row]-sy[row+1]);SheetCoord(shade,su[col],su[col+1],sv[row],sv[row+1])
        end end
    end
    if options.resize then
        f:HookScript("OnSizeChanged",function() f:Paint(f.windowGroup) end)
        f:Paint(false)
    end
    return f
end

function Skin.Frame(name, parent, width, height, title, bare)
    local frame = CreateFrame("Frame", name, parent or UIParent, "BackdropTemplate")
    frame:SetSize(width, height)
    frame:SetFrameStrata("HIGH")
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    EditMode.LiteUI.ApplyOptionsChrome(frame, bare or not title)
    frame.widgets = {}
    if title then
        frame.Title = Skin.Text(frame, title, 16, -10, 12, width - 48)
        frame.Title:SetWordWrap(false);frame.Title:SetHeight(14)
    end
    return frame
end
-- owner, when given, is the frame the tooltip belongs to: a split chip's caret shows its chip's
-- tooltip, anchored to the chip, so either part shows the same one.
function Skin.Tooltip(widget, title, body, canShow, owner)
    local function show(self)
        if canShow and not canShow(self) then return end
        GameTooltip:SetOwner(owner or self,"ANCHOR_TOP");GameTooltip:SetText(type(title)=="function" and title() or title,1,1,1)
        local text=type(body)=="function" and body() or body
        if text and text~="" then GameTooltip:AddLine(text,.82,.82,.82,true) end
        GameTooltip:Show()
    end
    widget:HookScript("OnEnter",show)
    widget:HookScript("OnLeave",function() GameTooltip:Hide() end)
    if not owner then widget.layoutsTooltipRefresh=show end
    return show
end
-- A tooltip on screen follows a rebound key (EditMode.PublishBindingGlobals): its owner draws it
-- again from the same title and text functions.
function Skin.RefreshTooltip()
    if not GameTooltip:IsShown() then return end
    local owner=GameTooltip:GetOwner()
    if type(owner)~="table" or owner.IsForbidden and owner:IsForbidden() then return end
    local refresh=owner.layoutsTooltipRefresh
    if refresh then refresh(owner) end
end
local function register(parent, widget)
    parent.widgets = parent.widgets or {}
    parent.widgets[#parent.widgets + 1] = widget
    return widget
end
local function click(button, callback)
    button:SetMotionScriptsWhileDisabled(true)
    button:SetScript("OnClick", function(self, mouse)
        if InCombatLockdown() then return end
        callback(self, mouse)
        if EditMode.DockUI then EditMode.DockUI.Refresh() end
    end)
end
local function states(button, refresh)
    button:HookScript("OnEnter", function() button.dockHover=true; refresh() end)
    button:HookScript("OnLeave", function() button.dockHover=false; button.dockDown=false; refresh() end)
    button:HookScript("OnMouseDown", function(_, mouse)
        if mouse=="LeftButton" then button.dockDown=true; refresh() end
    end)
    button:HookScript("OnMouseUp", function() button.dockDown=false; refresh() end)
    button:HookScript("OnEnable", refresh)
    button:HookScript("OnDisable", refresh)
    button:HookScript("OnHide", function() button.dockHover=false; button.dockDown=false; refresh() end)
end
function Skin.SetSelected(button, selected)
    button.dockSelected = not not selected
    if button.RefreshArt then button.RefreshArt() end
end
function Skin.Pill(button, size)
    local label = button:CreateFontString(nil, "OVERLAY")
    EditMode.LiteButtonSkin.Font(label, size or 11)
    label:SetJustifyH("CENTER"); label:SetWordWrap(false)
    button:SetFontString(label); button:SetPushedTextOffset(0, 0)
    local pieces = {}
    for i=1,3 do pieces[i]=button:CreateTexture(nil,"BACKGROUND") end
    button.dockSkin = {label=label,pieces=pieces}
    -- These textures belong to this control. Refresh still samples live state,
    -- but only changed render inputs need another set of texture/layout writes.
    local previous={}
    function button.RefreshArt()
        local enabled = button:IsEnabled()
        local state = button.dockSelected and "selected" or button.dockDown and "pressed"
            or button.dockHover and "hover" or "default"
        if not enabled then state="default" end
        local h,w=button:GetHeight(),button:GetWidth()
        local offset,inset=button.dockTextOffset or 0,button.dockTextInset or 12
        local down=not not button.dockDown
        if previous.state==state and previous.enabled==enabled and previous.w==w and previous.h==h
            and previous.offset==offset and previous.inset==inset and previous.down==down then return end
        previous.state,previous.enabled,previous.w,previous.h=state,enabled,w,h
        previous.offset,previous.inset,previous.down=offset,inset,down
        local outset,cap=h/8,math.min(h*.625,(w+h/4)/2)
        local xs={-outset,cap-outset,w+outset-cap}
        local widths={cap,math.max(0,w+2*outset-2*cap),cap}
        local lefts,rights={0,30,174},{30,174,204}
        for i,piece in ipairs(pieces) do
            Art.Set(piece,"hs-pill-"..state,lefts[i],rights[i])
            piece:ClearAllPoints();piece:SetPoint("TOPLEFT",xs[i],outset)
            piece:SetSize(widths[i],h+2*outset)
            piece:SetDesaturated(not enabled);piece:SetVertexColor(enabled and 1 or .62,enabled and 1 or .62,enabled and 1 or .62)
        end
        label:ClearAllPoints();label:SetPoint("CENTER",offset,down and -1 or 0)
        label:SetWidth(math.max(1,w-inset))
        label:SetTextColor(enabled and .94 or .60,enabled and .89 or .57,enabled and .77 or .52)
    end
    button:HookScript("OnSizeChanged",button.RefreshArt)
    states(button,button.RefreshArt);button.RefreshArt()
end
function Skin.Button(parent, name, text, x, y, width, height, callback, tooltip)
    local button = CreateFrame("Button", name, parent)
    button:SetSize(width, height or 24)
    button:SetPoint("TOPLEFT", x, y)
    Skin.Pill(button, 11)
    button:SetText(text)
    click(button, callback)
    if tooltip then Skin.Tooltip(button, text, tooltip) end
    return register(parent, button)
end
function Skin.Section(parent,text,x,y,width)
    local heading=CreateFrame("Frame",nil,parent)
    heading:SetPoint("TOPLEFT",x,y);heading:SetSize(width,12)
    heading.label=Skin.Text(heading,text,0,0,12)
    heading.rule=heading:CreateTexture(nil,"BORDER")
    heading.rule:SetColorTexture(184/255,138/255,61/255,.36)
    heading.rule:SetHeight(1)
    heading.rule:SetPoint("LEFT",heading.label,"RIGHT",10,0)
    heading.rule:SetPoint("RIGHT",heading,"RIGHT",0,0)
    return heading
end
function Skin.Check(parent, name, text, x, y, getter, setter)
    local button=CreateFrame("Button",name,parent)
    button:SetSize(144,24);button:SetPoint("TOPLEFT",x,y)
    local track=button:CreateTexture(nil,"BACKGROUND");track:SetSize(40,24);track:SetPoint("LEFT",-3,0)
    local knob=button:CreateTexture(nil,"ARTWORK");knob:SetSize(14,14);Art.Set(knob,"hg-knob")
    local label=Skin.Text(button,text,44,-6,11,nil,"control");label:SetWordWrap(false)
    button:SetFontString(label)
    local previousOn,previousEnabled,previousWidth
    function button.RefreshArt()
        local on=getter()==true
        local enabled,width=button:IsEnabled(),button:GetWidth()
        if previousOn==on and previousEnabled==enabled and previousWidth==width then return end
        previousOn,previousEnabled,previousWidth=on,enabled,width
        Art.Set(track,on and "hs-track-on" or "hs-track-off")
        knob:ClearAllPoints();knob:SetPoint("LEFT",on and 18 or 2,0)
        local brightness=button:IsEnabled() and 1 or .5
        track:SetDesaturated(not button:IsEnabled());knob:SetDesaturated(not button:IsEnabled())
        track:SetVertexColor(brightness,brightness,brightness);knob:SetVertexColor(brightness,brightness,brightness)
        label:SetWidth(math.max(1,button:GetWidth()-44));label:SetTextColor(.86*brightness,.84*brightness,.8*brightness)
    end
    click(button,function() setter(not getter()) end)
    states(button,button.RefreshArt);button:HookScript("OnSizeChanged",button.RefreshArt)
    function button.Refresh()
        button.RefreshArt()
    end
    button.Refresh()
    return register(parent,button)
end
-- The same original art supplies the dock, inspector actions and reset controls.
function Skin.Icon(parent,name,glyph,title,x,y,size,callback,kind)
    local button=CreateFrame(kind or "Button",name,parent)
    button:SetSize(size,size);button:SetPoint("TOPLEFT",x,y)
    button:SetHitRectInsets(-2,-2,0,title and title~="" and -24 or 0)
    button.glyph=glyph
    local face=button:CreateTexture(nil,"ARTWORK");face:SetAllPoints();button.face=face
    local label=Skin.Text(button,title or "",-11,-size-2,size==32 and 9 or 10,size+22,"control")
    label:SetJustifyH("CENTER");label:SetWordWrap(false);button.Caption=label
    local previousGlyph,previousState,previousBrightness,previousSelected
    function button.RefreshArt()
        local prefix="hi-"..button.glyph.."-"
        local state=button.dockDown and "pressed" or button.dockSelected and Art.members[prefix.."active"] and "active" or "default"
        local enabled=button:IsEnabled()
        local brightness=not enabled and .55 or button.dockHover and 1.15 or 1
        local selected=not not button.dockSelected
        if previousGlyph==button.glyph and previousState==state and previousBrightness==brightness
            and previousSelected==selected then return end
        previousGlyph,previousState,previousBrightness,previousSelected=button.glyph,state,brightness,selected
        Art.Set(face,prefix..state)
        face:SetDesaturated(not enabled);face:SetVertexColor(brightness,brightness,brightness)
        if button.dockSelected then label:SetTextColor(1,.82,0)
        else label:SetTextColor(enabled and .86 or .43,enabled and .84 or .39,enabled and .8 or .34) end
    end
    click(button,callback);states(button,button.RefreshArt);button.RefreshArt()
    if title and title~="" then Skin.Tooltip(button,title) end
    return register(parent,button)
end
function Skin.Divider(parent,x,y,height)
    local line=parent:CreateTexture(nil,"BORDER")
    line:SetColorTexture(.72,.54,.24,.45);line:SetSize(1,height);line:SetPoint("TOPLEFT",x,y)
    return line
end
function Skin.SetMouseGlyph(texture, button)
    -- tools/build_dock_hint_art.py preserves the prototype's three SVGs at 2x.
    local x=assert(({left=3,right=35,wheel=67})[button], "Unknown mouse glyph")
    texture:SetTexture(EditMode.MEDIA.."dock1/mouse.tga")
    texture:SetTexCoord(x/128,(x+26)/128,14/64,50/64)
    texture:SetSize(13,18)
end
function Skin.MouseGlyph(parent, button)
    local texture=parent:CreateTexture(nil,"ARTWORK")
    Skin.SetMouseGlyph(texture,button)
    return texture
end
function Skin.WheelGlyph(parent)
    local texture=Skin.MouseGlyph(parent,"wheel")
    texture:SetPoint("LEFT",10,0)
    return texture
end
function Skin.SquareIcon(parent,glyph,title,x,y,callback)
    local button=CreateFrame("Button",nil,parent)
    button:SetSize(40,40);button:SetPoint("TOPLEFT",x,y)
    button:SetHitRectInsets(-8,-8,0,-15)
    local face=button:CreateTexture(nil,"BACKGROUND");face:SetSize(46,46);face:SetPoint("CENTER")
    local icon=button:CreateTexture(nil,"ARTWORK");icon:SetSize(28,28);icon:SetPoint("CENTER")
    Art.Set(icon,"hg-"..glyph)
    local label=Skin.Text(button,title,-30,-43,10,100);label:SetJustifyH("CENTER");label:SetWordWrap(false)
    local previousState,previousEnabled
    function button.RefreshArt()
        local state=button.dockDown and "pressed" or button.dockHover and "hover" or "default"
        local enabled=button:IsEnabled()
        if previousState==state and previousEnabled==enabled then return end
        previousState,previousEnabled=state,enabled
        Art.Set(face,"hs-square-"..state)
        local brightness=button:IsEnabled() and 1 or .5
        face:SetDesaturated(not button:IsEnabled());icon:SetDesaturated(not button:IsEnabled())
        face:SetVertexColor(brightness,brightness,brightness);icon:SetVertexColor(brightness,brightness,brightness)
        label:SetTextColor(.86*brightness,.84*brightness,.8*brightness)
    end
    click(button,callback);states(button,button.RefreshArt);button.RefreshArt()
    Skin.Tooltip(button,title)
    return register(parent,button)
end
-- InputBoxTemplate has three independent native regions; drawing a new face
-- over them leaves the old caps visible outside the EditBox's bounds.
function Skin.PlainField(field,options)
    options=options or {}
    for _,key in ipairs({"Left","Middle","Right"}) do
        local region=field[key]
        if region then region:Hide() end
    end
    if field.layoutsField then return field end
    local pieces={}
    for i=1,9 do pieces[i]=field:CreateTexture(nil,"BACKGROUND") end
    field.layoutsField=pieces
    Skin.LayoutsFont(field,options.fontSize or 11,options.role or "body")
    field:SetTextInsets(options.inset or 6,options.inset or 6,0,0)
    function field:RefreshPlainField()
        local art=EditMode.LayoutsArt
        if not art then return end
        local focus=self:HasFocus() and true or false
        local name=focus and "field-selected" or "field-default"
        local r=art.members[name] or art.members["field-default"]
        if not r then return end
        local w,h=self:GetWidth(),self:GetHeight()
        local enabled=(not self.IsEnabled or self:IsEnabled()) and true or false
        if self.plainFieldFocus==focus and self.plainFieldEnabled==enabled and
            self.plainFieldWidth==w and self.plainFieldHeight==h then return end
        self.plainFieldFocus,self.plainFieldEnabled,self.plainFieldWidth,self.plainFieldHeight=focus,enabled,w,h
        local cap=math.min(3,w/2,h/2)
        local xs,ys={0,cap,w-cap,w},{0,cap,h-cap,h}
        local us,vs={0,cap,r[3]-cap,r[3]},{0,cap,r[4]-cap,r[4]}
        for row=1,3 do for col=1,3 do
            local t=pieces[(row-1)*3+col]
            t:ClearAllPoints();t:SetPoint("TOPLEFT",xs[col],-ys[row])
            t:SetSize(math.max(.01,xs[col+1]-xs[col]),math.max(.01,ys[row+1]-ys[row]))
            art.Set(t,name,us[col],us[col+1],vs[row],vs[row+1])
            t:SetAlpha(enabled and 1 or .45)
        end end
    end
    for _,event in ipairs({"OnSizeChanged","OnEditFocusGained","OnEditFocusLost","OnShow"}) do
        field:HookScript(event,function(self) self:RefreshPlainField() end)
    end
    if hooksecurefunc then
        for _,method in ipairs({"Enable","Disable","SetEnabled"}) do
            if type(field[method])=="function" then
                hooksecurefunc(field,method,function() field:RefreshPlainField() end)
            end
        end
    end
    field:RefreshPlainField()
    return field
end

-- Opt-in thin scrollbar for compact layouts popovers. Ordinary editor and
-- catalogue lists retain the original 9.2.7 housing scrollbar below.
local function thinScrollFrame(scroll,content,options)
    options=options or {}
    if scroll.layoutsScrollBar then
        scroll:RefreshScroll()
        return scroll.layoutsScrollBar
    end
    local old=scroll.ScrollBar
    if old then old:Hide();old:EnableMouse(false) end
    local bar=CreateFrame("Slider",nil,scroll)
    scroll.layoutsScrollBar=bar
    local width=options.width or 4
    bar:SetPoint("TOPRIGHT",0,-1);bar:SetPoint("BOTTOMRIGHT",0,1);bar:SetWidth(width)
    bar:SetOrientation("VERTICAL");bar:SetValueStep(1);bar:SetMinMaxValues(0,0)
    bar:SetObeyStepOnDrag(false);bar:EnableMouseWheel(true)
    local track=bar:CreateTexture(nil,"BACKGROUND");track:SetAllPoints()
    track:SetColorTexture(0,0,0,.55)
    bar:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
    local thumb=bar:GetThumbTexture();thumb:SetVertexColor(184/255,138/255,44/255,1);thumb:SetSize(width,24)
    local updating=false
    local function clampOffset(value)
        return math.max(0,math.min(scroll.layoutsScrollRange or 0,tonumber(value) or 0))
    end
    function scroll:RefreshScroll()
        if updating then return end
        updating=true
        local view=math.max(1,tonumber(self:GetHeight()) or 1)
        local height=math.max(view,tonumber(content:GetHeight()) or view)
        self.layoutsScrollRange=math.max(0,height-view)
        bar:SetMinMaxValues(0,self.layoutsScrollRange)
        thumb:SetSize(width,math.min(view,math.max(24,view*view/height)))
        local offset=clampOffset(self:GetVerticalScroll())
        self:SetVerticalScroll(offset);bar:SetValue(offset)
        bar:SetShown(self.layoutsScrollRange>.5)
        updating=false
    end
    bar:SetScript("OnValueChanged",function(_,value)
        if updating then return end
        scroll:SetVerticalScroll(clampOffset(value))
    end)
    -- Replace inherited template drivers too: their range callback would
    -- otherwise resurrect the old scrollbar after results or size changes.
    scroll:SetScript("OnScrollRangeChanged",function() scroll:RefreshScroll() end)
    scroll:SetScript("OnVerticalScroll",function(_,value)
        if not updating then
            updating=true;bar:SetValue(clampOffset(value));updating=false
        end
    end)
    local function wheel(_,delta)
        scroll:RefreshScroll()
        local value=clampOffset((tonumber(scroll:GetVerticalScroll()) or 0)-delta*(options.step or 26))
        scroll:SetVerticalScroll(value);bar:SetValue(value)
    end
    scroll:EnableMouseWheel(true);scroll:SetScript("OnMouseWheel",wheel);bar:SetScript("OnMouseWheel",wheel)
    scroll:HookScript("OnSizeChanged",function() scroll:RefreshScroll() end)
    scroll:HookScript("OnShow",function() scroll:RefreshScroll() end)
    content:HookScript("OnSizeChanged",function() scroll:RefreshScroll() end)
    bar:SetScript("OnEnter",function() thumb:SetVertexColor(214/255,178/255,98/255,1) end)
    bar:SetScript("OnLeave",function() thumb:SetVertexColor(184/255,138/255,44/255,1) end)
    scroll:RefreshScroll()
    return bar
end
function Skin.ScrollFrame(scroll,content,options)
    options=options or {}
    if options.thin then return thinScrollFrame(scroll,content,options) end
    if scroll.layoutsScrollBar then
        scroll:RefreshScroll()
        return scroll.layoutsScrollBar
    end
    local old=scroll.ScrollBar
    if old then old:Hide();old:EnableMouse(false) end
    local bar=CreateFrame("EventFrame",nil,scroll,"MinimalScrollBar")
    scroll.layoutsScrollBar=bar
    -- The 17px arrow buttons overhang the 8px track. Keep them inside the list.
    bar:SetPoint("TOPRIGHT",-5,-1);bar:SetPoint("BOTTOMRIGHT",-5,1);bar:SetWidth(8)
    -- The native thumb is an 8px top cap over a 36px faded bottom cap. A
    -- shorter thumb (long lists) overlaps the caps and the fade spills out.
    bar.minThumbExtent=44
    bar:Init(1,0)
    local updating=false
    local function clampOffset(value)
        return math.max(0,math.min(scroll.layoutsScrollRange or 0,tonumber(value) or 0))
    end
    local function syncThumb(offset)
        local range=scroll.layoutsScrollRange or 0
        bar:SetScrollPercentage(range>0 and clampOffset(offset)/range or 0,true)
    end
    function scroll:RefreshScroll()
        if updating then return end
        updating=true
        local view=math.max(1,tonumber(self:GetHeight()) or 1)
        local height=math.max(view,tonumber(content:GetHeight()) or view)
        local range=math.max(0,height-view)
        self.layoutsScrollRange=range
        bar:SetVisibleExtentPercentage(view/height)
        bar:SetPanExtentPercentage(range>0 and (options.step or 26)/range or 0)
        local offset=clampOffset(self:GetVerticalScroll())
        self:SetVerticalScroll(offset);syncThumb(offset)
        bar:SetShown(range>.5)
        updating=false
    end
    bar:RegisterCallback("OnScroll",function(_,percentage)
        if updating then return end
        scroll:SetVerticalScroll(clampOffset(percentage*(scroll.layoutsScrollRange or 0)))
    end,scroll)
    -- Replace inherited template drivers too: their range callback would
    -- otherwise resurrect the old scrollbar after results or size changes.
    scroll:SetScript("OnScrollRangeChanged",function() scroll:RefreshScroll() end)
    scroll:SetScript("OnVerticalScroll",function(_,value)
        if not updating then
            updating=true;syncThumb(value);updating=false
        end
    end)
    local function wheel(_,delta)
        scroll:RefreshScroll()
        local value=clampOffset((tonumber(scroll:GetVerticalScroll()) or 0)-delta*(options.step or 26))
        scroll:SetVerticalScroll(value);syncThumb(value)
    end
    scroll:EnableMouseWheel(true);scroll:SetScript("OnMouseWheel",wheel)
    bar:EnableMouseWheel(true);bar:SetScript("OnMouseWheel",wheel)
    scroll:HookScript("OnSizeChanged",function() scroll:RefreshScroll() end)
    scroll:HookScript("OnShow",function() scroll:RefreshScroll() end)
    content:HookScript("OnSizeChanged",function() scroll:RefreshScroll() end)
    scroll:RefreshScroll()
    return bar
end
function Skin.Field(parent, name, x, y, width, getter, setter, options)
    options = options or {}
    local field = CreateFrame("EditBox", name, parent, "InputBoxTemplate")
    field:SetSize(width, options.height or 24)
    field:SetPoint("TOPLEFT", x, y)
    field:SetAutoFocus(false)
    field:SetMaxLetters(options.maxLetters or 18)
    EditMode.LiteButtonSkin.Font(field, 11)
    field:SetTextColor(1,1,1)
    function field.Refresh()
        if field:HasFocus() then return end
        local value, pending = getter()
        field.previewPending = pending == true
        if options.previewColor then
            field:SetTextColor(unpack(field.previewPending and options.previewColor
                or value == "Mixed" and options.mixedColor or {1,1,1}))
        end
        if type(value) == "number" then
            value = ("%.4f"):format(value):gsub("0+$", ""):gsub("%.$", "")
            if value == "-0" then value = "0" end
        end
        value = value == nil and "" or tostring(value)
        if field:GetText() ~= value then field:SetText(value) end
        field.shownText = value
        -- SetText scrolls an EditBox to its caret. A preview must not hide a
        -- coordinate's sign or leading digits, even when its text is unchanged.
        field:SetCursorPosition(0)
    end
    local function finish(self, commit)
        -- Enter on an untouched field must not resubmit the rounded display value as an edit.
        local edited = self.edited or self:GetText() ~= self.shownText
        if commit and edited and not InCombatLockdown() then setter(self:GetText(), self.owner) end
        self.owner = nil
        self.edited = nil
        self:ClearFocus()
        self.Refresh()
        if EditMode.RefreshKeyboardInputProtection then EditMode.RefreshKeyboardInputProtection() end
    end
    field:SetScript("OnEnterPressed", function(self) finish(self, true) end)
    field:SetScript("OnEscapePressed", function(self) finish(self, false) end)
    field:SetScript("OnEditFocusGained", function(self)
        self.owner = options.capture and options.capture() or nil
        if EditMode.ReleaseLiteNudges then EditMode.ReleaseLiteNudges(true) end
        if EditMode.RefreshKeyboardInputProtection then EditMode.RefreshKeyboardInputProtection() end
    end)
    field:SetScript("OnTextChanged", function(self, userInput)
        if not userInput then return end
        self.edited = true
        if options.previewColor then self.previewPending=true;self:SetTextColor(unpack(options.previewColor)) end
    end)
    field:SetScript("OnEditFocusLost", function(self) self.owner = nil; self.edited = nil; self.Refresh() end)
    field:SetScript("OnHide", function(self) finish(self, false) end)
    field.Refresh()
    return register(parent, field)
end
function Skin.Refresh(frame)
    for _, widget in ipairs(frame.widgets or {}) do
        if widget.Refresh then widget.Refresh() end
    end
end
-- Nine-slice the original Housing tabs; stretching the whole face distorts its rim.
function Skin.Tab(button)
    local pieces={}
    for i=1,9 do pieces[i]=button:CreateTexture(nil,"BACKGROUND") end
    local label=button:CreateFontString(nil,"OVERLAY")
    Skin.Font(label,10);label:ClearAllPoints();label:SetPoint("CENTER");label:SetWordWrap(false)
    button.Text=label;button:SetFontString(label)
    local previousState,previousEnabled,previousWidth,previousHeight
    function button.RefreshArt()
        local state=button.dockSelected and "selected" or button.dockDown and "pressed" or button.dockHover and "hover" or "default"
        local w,h=button:GetWidth(),button:GetHeight()
        local enabled=button:IsEnabled()
        if previousState==state and previousEnabled==enabled and previousWidth==w and previousHeight==h then return end
        previousState,previousEnabled,previousWidth,previousHeight=state,enabled,w,h
        local xs,ys={-3,6,w-6},{3,-6,-h+6}
        local widths,heights={9,w-12,9},{9,h-12,9}
        local u,v={0,18,114,132},{0,18,46,64}
        for row=1,3 do for col=1,3 do
            local t=pieces[(row-1)*3+col]
            Art.Set(t,"hs-tab-"..state,u[col],u[col+1],v[row],v[row+1])
            t:ClearAllPoints();t:SetPoint("TOPLEFT",xs[col],ys[row]);t:SetSize(widths[col],heights[row])
            t:SetAlpha(button:IsEnabled() and 1 or .45)
        end end
        label:SetTextColor(unpack(button.dockSelected and colors.heading or colors.soft))
    end
    button.dockTab=pieces;states(button,button.RefreshArt);button.RefreshArt()
end
function Skin.Swatch(parent,name,x,y,getter,callback)
    local b=CreateFrame("Button",name,parent,"BackdropTemplate")
    b:SetSize(30,22);b:SetPoint("TOPLEFT",x,y)
    b:SetBackdrop({edgeFile="Interface\\Buttons\\WHITE8X8",edgeSize=1})
    b:SetBackdropBorderColor(.84,.67,.35,.7)
    b.color=b:CreateTexture(nil,"ARTWORK");b.color:SetPoint("TOPLEFT",2,-2);b.color:SetPoint("BOTTOMRIGHT",-2,2)
    function b.Refresh()
        local r,g,blue,alpha=getter();b.color:SetColorTexture(r or 1,g or 1,blue or 1,alpha or 1)
    end
    click(b,callback);b.Refresh();return register(parent,b)
end
function Skin.Nav(parent,text,x,y,width,callback)
    local b=CreateFrame("Button",nil,parent);b:SetSize(width,26);b:SetPoint("TOPLEFT",x,y)
    b.label=Skin.Text(b,text,10,-7,12,width-18,"soft");b.label:SetWordWrap(false)
    b.wash=b:CreateTexture(nil,"BACKGROUND");b.wash:SetAllPoints();b.wash:SetColorTexture(.72,.54,.24,.16)
    b.line=Skin.Divider(b,0,0,26)
    local layouts=EditMode.LayoutFrames and EditMode.LayoutFrames.Active()
    if layouts then
        b.line:SetWidth(3);b.line:SetColorTexture(1,209/255,0,1)
        Skin.LayoutsFont(b.label,11,"body")
        b.label:ClearAllPoints();b.label:SetPoint("LEFT",8,0)
    end
    function b.RefreshArt()
        b.wash:SetShown(not not (b.dockSelected or b.dockHover));b.line:SetShown(not not b.dockSelected)
        if layouts then
            if b.dockSelected then b.wash:SetColorTexture(115/255,71/255,15/255,.72)
            else b.wash:SetColorTexture(1,1,1,.07) end
            b.label:SetTextColor(unpack(b.dockSelected and layoutColors.heading or layoutColors.body))
            b:SetAlpha(b:IsEnabled() and 1 or .45)
        else b.label:SetTextColor(unpack(b.dockSelected and colors.heading or colors.soft)) end
    end
    click(b,callback);states(b,b.RefreshArt);b.RefreshArt();return register(parent,b)
end
-- Reuse the same slider atlas as the reference's tint controls.
function Skin.Slider(parent,x,y,width,label,low,high,step,getter,setter,format)
    local group=CreateFrame("Frame",nil,parent);group:SetPoint("TOPLEFT",x,y);group:SetSize(width,39)
    group.Label=Skin.Text(group,label,8,0,10,width-66,"soft")
    group.Value=Skin.Text(group,"",width-64,0,12,62);group.Value:SetJustifyH("RIGHT")
    local slider=CreateFrame("Slider",nil,group);slider:SetOrientation("HORIZONTAL")
    slider:SetPoint("TOPLEFT",30,-15);slider:SetSize(width-60,19)
    slider:SetMinMaxValues(low,high);slider:SetValueStep(step);slider:SetObeyStepOnDrag(true)
    local atlas=EditMode.MEDIA.."catalogue/options-slider-atlas.tga"
    local function tex(t,l,r,top,bottom) t:SetTexture(atlas);t:SetTexCoord(l/32,r/32,top/128,bottom/128) end
    local left=slider:CreateTexture(nil,"BACKGROUND");tex(left,14,25,41,58);left:SetSize(11,17);left:SetPoint("LEFT")
    local right=slider:CreateTexture(nil,"BACKGROUND");tex(right,1,12,62,79);right:SetSize(11,17);right:SetPoint("RIGHT")
    local middle=slider:CreateTexture(nil,"BACKGROUND");tex(middle,0,1,1,18)
    middle:SetPoint("TOPLEFT",left,"TOPRIGHT",-1,0);middle:SetPoint("BOTTOMRIGHT",right,"BOTTOMLEFT",1,0)
    for i=1,3 do
        local notch=slider:CreateTexture(nil,"ARTWORK");notch:SetColorTexture(.45,.45,.45,1)
        notch:SetSize(1,9);notch:SetPoint("CENTER",slider,"LEFT",(width-60)*i/4,0)
    end
    slider:SetThumbTexture(atlas);local thumb=slider:GetThumbTexture();tex(thumb,1,21,20,39);thumb:SetSize(20,19)
    local refreshing=false
    local function value(v) return math.max(low,math.min(high,low+math.floor((v-low)/step+.5)*step)) end
    local function paint(v) group.Value:SetText(format and format(v) or string.format("%.2f",v):gsub("0+$",""):gsub("%.$","")) end
    slider:SetScript("OnValueChanged",function(_,v)
        v=value(v);paint(v)
        if not refreshing and not InCombatLockdown() then setter(v) end
    end)
    local function arrow(xpos,l,r,t,b,delta)
        local button=CreateFrame("Button",nil,group);button:SetPoint("TOPLEFT",xpos,-12);button:SetSize(22,24)
        local icon=button:CreateTexture(nil,"ARTWORK");tex(icon,l,r,t,b);icon:SetSize(r-l,b-t);icon:SetPoint("CENTER")
        click(button,function() setter(value((tonumber(getter()) or low)+delta));group.Refresh() end)
        states(button,function() icon:SetVertexColor(1,button.dockHover and .9 or 1,button.dockHover and .55 or 1) end)
        return button
    end
    group.Left=arrow(0,1,12,41,60,-step);group.Right=arrow(width-22,1,10,81,99,step)
    function group.Refresh()
        local v=math.max(low,math.min(high,tonumber(getter()) or low));refreshing=true;slider:SetValue(v);refreshing=false
        paint(v);group.Left:SetEnabled(v>low);group.Right:SetEnabled(v<high)
    end
    group.slider=slider;group.Refresh();return register(parent,group)
end
function Skin.Close(frame, callback)
    local layouts=EditMode.LayoutFrames and EditMode.LayoutFrames.Active()
    local button = CreateFrame("Button", nil, frame, not layouts and "UIPanelCloseButton" or nil)
    button:SetSize(32,32);button:SetPoint("TOPRIGHT", 0, 0)
    if layouts then
        local face=button:CreateTexture(nil,"ARTWORK");face:SetAllPoints()
        states(button,function()
            local name=button.dockDown and "close-pressed" or button.dockHover and "close-hover" or "close-default"
            EditMode.LayoutsArt.Set(face,name)
        end)
        EditMode.LayoutsArt.Set(face,"close-default")
    end
    button:SetScript("OnClick", callback or function() frame:Hide() end)
    return button
end
