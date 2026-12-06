local _, E = ...
local Chips = {}
E.BarChips = Chips
-- Packed images are drawn from their sprite sheet (the Catalogue's Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = E.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local Skin = E.DockSkin
local GOLD = {1, 209/255, 0}

function Chips.SetText(label, value)
    value=tostring(value or "")
    if label:GetText()~=value then label:SetText(value) end
end
function Chips.SetShown(frame, value)
    value=not not value
    if frame:IsShown()~=value then frame:SetShown(value) end
end
function Chips.SetEnabled(frame, value)
    value=not not value
    if frame:IsEnabled()~=value then frame:SetEnabled(value) end
end
function Chips.SetDesaturated(texture, value)
    value=not not value
    if (not not texture:IsDesaturated())~=value then texture:SetDesaturated(value) end
end

local function register(parent, widget)
    parent.widgets = parent.widgets or {}
    parent.widgets[#parent.widgets + 1] = widget
    return widget
end
function Chips.Label(parent, text, x, y, size, width, color)
    local label = Skin.Text(parent, text, x, y, size or 11.5, width, "soft")
    Skin.Font(label,size or 11.5,"soft")
    label:SetTextColor(unpack(color or {.918,.875,.769}))
    label:SetWordWrap(false)
    return label
end
function Chips.Surface(frame, kind)
    local pieces = {}
    for i = 1, 3 do pieces[i] = frame:CreateTexture(nil, "BACKGROUND") end
    frame.layoutsSurface = pieces
    local strip
    local painted={}
    local function refreshStrip(name, r, state)
        if not strip then
            strip = {fill={}, border={}}
            local api = EpsilonLib and EpsilonLib.API
            strip.texture = api and type(api.Resource)=="function" and api.Resource("MainBg")
            strip.size = strip.texture and 1024 or 512
            strip.texture = strip.texture or E.MEDIA.."catalogue/panel-bg-tile.tga"
            for i=1,3 do
                local t=frame:CreateTexture(nil,"BACKGROUND");strip.fill[i]=t
                t:SetTexture(strip.texture,"REPEAT","REPEAT")
                t:SetHorizTile(false);t:SetVertTile(false)
            end
            for i=1,8 do strip.border[i]=frame:CreateTexture(nil,"BACKGROUND") end
            frame.layoutsStrip=strip
        end
        for _,t in ipairs(pieces) do t:Hide() end
        local w,h=frame:GetWidth(),frame:GetHeight()
        local corner=math.min(10,w/2,h/2)
        local inset=math.min(1,corner)
        local rectangles={
            {corner,inset,w-2*corner,h-2*inset},
            {inset,corner,corner-inset,h-2*corner},
            {w-corner,corner,corner-inset,h-2*corner},
        }
        -- Sample the stone at its own texel scale, independently of the rim.
        -- The three spans leave the baked rounded corners clear and share UVs.
        for i,rect in ipairs(rectangles) do
            local t=strip.fill[i];local x,y,width,height=unpack(rect)
            t:ClearAllPoints();t:SetPoint("TOPLEFT",x,-y);t:SetSize(width,height)
            t:SetTexCoord(x/strip.size,(x+width)/strip.size,y/strip.size,(y+height)/strip.size)
            local brightness=state=="pressed" and .8 or 1
            t:SetVertexColor(brightness,brightness,brightness);t:Show()
        end
        local xs,ys={0,corner,w-corner,w},{0,corner,h-corner,h}
        local us,vs={0,10,r[3]-10,r[3]},{0,10,r[4]-10,r[4]}
        local index=0
        for row=1,3 do for col=1,3 do
            if row~=2 or col~=2 then
                index=index+1;local t=strip.border[index]
                -- Straight spans contain only the one-pixel rim, so their
                -- baked background cannot cover the repeating stone below.
                local x,y,width,height=xs[col],ys[row],xs[col+1]-xs[col],ys[row+1]-ys[row]
                local left,right,top,bottom=us[col],us[col+1],vs[row],vs[row+1]
                if row==2 then
                    width=inset;if col==1 then right=inset else x=w-inset;left=r[3]-inset end
                elseif col==2 then
                    height=inset;if row==1 then bottom=inset else y=h-inset;top=r[4]-inset end
                end
                t:ClearAllPoints();t:SetPoint("TOPLEFT",x,-y);t:SetSize(width,height)
                E.LayoutsArt.Set(t,name,left,right,top,bottom);t:Show()
            end
        end end
    end
    function frame:RefreshSurface()
        -- A surface drawn without its plate (a mouse picture or a word in the key hints) keeps it
        -- hidden through later size changes; the next plated paint draws it afresh.
        if self.layoutsPlateHidden then
            for _,t in ipairs(pieces) do t:Hide() end
            painted.name=nil;return
        end
        local state = (self.layoutsOpen or self.layoutsSelected) and "selected" or self.layoutsDown and "pressed"
            or self.layoutsHover and "hover" or "default"
        local art = E.LayoutsArt
        local surface = self.layoutsSurfaceKind or kind or "chip"
        local name = surface .. "-" .. state
        if art and not art.members[name] then name = surface .. "-default" end
        local r = art and art.members[name]
        local w,h=self:GetWidth(),self:GetHeight()
        local enabled=not self.IsEnabled or self:IsEnabled()
        if painted.art==art and painted.texture==(art and art.texture) and
            painted.rect==r and painted.name==name and painted.state==state and
            painted.w==w and painted.h==h and painted.enabled==enabled then return end
        painted.art,painted.texture,painted.rect=art,art and art.texture,r
        painted.name,painted.state,painted.w,painted.h,painted.enabled=name,state,w,h,enabled
        if art then
            if r then
                if surface=="strip" then
                    refreshStrip(name,r,state)
                    if self.IsEnabled then self:SetAlpha(self:IsEnabled() and 1 or .4) end
                    return
                end
                if strip then
                    for _,t in ipairs(strip.fill) do t:Hide() end
                    for _,t in ipairs(strip.border) do t:Hide() end
                end
                local cap = math.min(r[4]/2, self:GetWidth()/2)
                local h = self:GetHeight()
                for i, t in ipairs(pieces) do
                    t:Show();t:ClearAllPoints();t:SetHeight(h)
                    if i==1 then t:SetPoint("LEFT");t:SetWidth(cap);art.Set(t,name,0,cap)
                    elseif i==3 then t:SetPoint("RIGHT");t:SetWidth(cap);art.Set(t,name,r[3]-cap,r[3])
                    else t:SetPoint("LEFT",cap,0);t:SetPoint("RIGHT",-cap,0);art.Set(t,name,cap,r[3]-cap) end
                end
            end
        else
            pieces[1]:SetAllPoints();pieces[1]:SetColorTexture(.047,.039,.027,.9)
        end
        if self.IsEnabled then self:SetAlpha(self:IsEnabled() and 1 or .4) end
    end
    frame:HookScript("OnSizeChanged",function(self) self:RefreshSurface() end)
    frame:RefreshSurface()
end
function Chips.Panel(frame)
    local pieces={}
    for i=1,9 do pieces[i]=frame:CreateTexture(nil,"BACKGROUND") end
    frame.layoutsPanel=pieces
    local function refresh()
        local art=E.LayoutsArt;local r=art and art.members["popover-default"]
        if not r then return end
        local w,h=frame:GetWidth(),frame:GetHeight();local cap=8
        local xs,ys={0,cap,w-cap,w},{0,cap,h-cap,h}
        local us,vs={0,cap,r[3]-cap,r[3]},{0,cap,r[4]-cap,r[4]}
        for row=1,3 do for col=1,3 do
            local t=pieces[(row-1)*3+col];t:ClearAllPoints();t:SetPoint("TOPLEFT",xs[col],-ys[row])
            t:SetSize(math.max(0,xs[col+1]-xs[col]),math.max(0,ys[row+1]-ys[row]))
            art.Set(t,"popover-default",us[col],us[col+1],vs[row],vs[row+1])
        end end
    end
    frame:HookScript("OnSizeChanged",refresh);refresh()
end
function Chips.SetSelected(frame, on)
    frame.layoutsSelected = not not on
    if frame.RefreshSurface then frame:RefreshSurface() end
end
function Chips.Glyph(parent, name, size, x, y)
    local texture = parent:CreateTexture(nil,"ARTWORK")
    texture:SetSize(size or 20,size or 20);texture:SetPoint("LEFT",x or 8,y or 0)
    local art = E.LayoutsArt
    if art and art.members["glyph-"..name] then art.Set(texture,"glyph-"..name)
    elseif E.DockArt and E.DockArt.members["hi-"..name.."-default"] then E.DockArt.Set(texture,"hi-"..name.."-default")
    else SheetTexture(texture, E.MEDIA..name.."-default.tga") end
    return texture
end
function Chips.Button(parent, text, x, y, width, callback, options)
    options = options or {}
    local b = CreateFrame("Button", options.name, parent)
    -- A disabled chip still shows its tooltip (often the reason it is disabled) and still hears
    -- the pointer leave, so it never keeps hover art it got before it was disabled.
    b:SetMotionScriptsWhileDisabled(true)
    b:SetPoint("TOPLEFT",x or 0,y or 0);b:SetSize(width or 100,options.height or 30)
    b:RegisterForClicks("LeftButtonUp","RightButtonUp")
    Chips.Surface(b,options.kind or "chip")
    local padding=tonumber(options.padding) or 10
    b.Label=Chips.Label(b,text or "",options.glyph and 32 or padding,0,options.fontSize or (parent.layoutsTray and 11 or 11.5))
    b.Label:ClearAllPoints();b.Label:SetPoint("LEFT",options.glyph and 34 or padding,0)
    b.Label:SetPoint("RIGHT",options.menu and -26 or -(options.padding or 9),0)
    if options.center then b.Label:SetJustifyH("CENTER") end
    if options.glyph then b.Glyph=Chips.Glyph(b,options.glyph,options.glyphSize or 20) end
    function b:SetText(value) Chips.SetText(self.Label,value) end
    function b:GetText() return self.Label:GetText() end
    function b:SetSelected(on) Chips.SetSelected(self,on) end
    function b:SetMenuOpen(on)
        on=not not on
        if self.layoutsOpen==on then return end
        self.layoutsOpen=on
        if self.Caret and self.Caret.Arrow then self.Caret.Arrow:SetRotation(on and math.pi or 0) end
        self:RefreshSurface()
    end
    b:SetScript("OnClick",function(self,mouse)
        if InCombatLockdown() then return end
        if mouse=="RightButton" and options.menu then options.menu(self)
        elseif callback then callback(self,mouse) end
        if E.BarUI then E.BarUI.Refresh() end
    end)
    b:HookScript("OnEnter",function(self) self.layoutsHover=self:IsEnabled();self:RefreshSurface() end)
    b:HookScript("OnLeave",function(self) self.layoutsHover=false;self.layoutsDown=false;self:RefreshSurface() end)
    b:HookScript("OnMouseDown",function(self) self.layoutsDown=true;self:RefreshSurface() end)
    b:HookScript("OnMouseUp",function(self) self.layoutsDown=false;self:RefreshSurface() end)
    b:HookScript("OnHide",function(self)
        self.layoutsHover=false;self.layoutsDown=false;self:RefreshSurface()
    end)
    b:HookScript("OnEnable",function(self) self:RefreshSurface() end)
    b:HookScript("OnDisable",function(self) self.layoutsHover=false;self.layoutsDown=false;self:RefreshSurface() end)
    if options.menu then
        local caret=CreateFrame("Button",nil,b);caret:SetPoint("RIGHT");caret:SetSize(22,b:GetHeight())
        local line=caret:CreateTexture(nil,"BORDER");line:SetColorTexture(.84,.70,.38,.32)
        line:SetPoint("TOPLEFT",0,-2);line:SetPoint("BOTTOMLEFT",0,2);line:SetWidth(1);line:SetShown(options.split~=false)
        local arrow=Chips.Label(caret,"",0,0,10);arrow:ClearAllPoints();arrow:SetPoint("CENTER")
        if E.LayoutsArt and E.LayoutsArt.members["glyph-caret"] then
            arrow:Hide();local t=Chips.Glyph(caret,"caret",10,6,0);caret.Arrow=t
        else arrow:SetText("v") end
        caret:RegisterForClicks("LeftButtonUp","RightButtonUp")
        caret:SetScript("OnClick",function() if b:IsEnabled() and not InCombatLockdown() then options.menu(b) end end)
        caret:HookScript("OnEnter",function() b.layoutsHover=true;b:RefreshSurface() end)
        caret:HookScript("OnLeave",function() b.layoutsHover=false;b:RefreshSurface() end)
        b:HookScript("OnEnable",function() caret:Enable() end)
        b:HookScript("OnDisable",function() caret:Disable() end)
        b.Caret=caret;b.caret=caret
    end
    if options.tooltip then
        b.ShowTooltip=Skin.Tooltip(b,options.tooltip,options.help)
        -- A split chip has one tooltip: its caret shows the chip's own, anchored to the chip.
        if b.Caret then Skin.Tooltip(b.Caret,options.tooltip,options.help,nil,b) end
    end
    return register(parent,b)
end
function Chips.Pips(parent, count, active)
    local anchor=parent.Value or parent.Label
    local art=E.LayoutsArt
    if parent.layoutsPipCount==count and parent.layoutsPipActive==active and
        parent.layoutsPipAnchor==anchor and parent.layoutsPipArt==art then return end
    parent.layoutsPipCount,parent.layoutsPipActive=count,active
    parent.layoutsPipAnchor,parent.layoutsPipArt=anchor,art
    parent.Pips=parent.Pips or {}
    for _,t in ipairs(parent.Pips) do t:Hide() end
    parent.PipCount=parent.PipCount or Chips.Label(parent,"",0,0,8)
    parent.PipCount:Hide()
    if count>8 then
        parent.PipCount:SetText(active.."/"..count);parent.PipCount:ClearAllPoints()
        parent.PipCount:SetPoint("TOP",parent.Value or parent.Label,"BOTTOM",0,-1);parent.PipCount:Show();return
    end
    for i=1,count do
        local t=parent.Pips[i] or parent:CreateTexture(nil,"OVERLAY");parent.Pips[i]=t
        t:SetSize(3,3);t:ClearAllPoints();t:SetPoint("TOP",parent.Value or parent.Label,"BOTTOM",(i-(count+1)/2)*6,-1)
        if E.LayoutsArt and E.LayoutsArt.members["pip"] then E.LayoutsArt.Set(t,"pip") else t:SetColorTexture(1,1,1) end
        if i==active then t:SetVertexColor(1,.82,0,1) else t:SetVertexColor(.84,.7,.38,.38) end
        t:Show()
    end
end
function Chips.Cycle(parent,label,x,y,width,choices,getter,setter,options)
    options=options or {}
    local function cycle(_,mouse)
        local at=1;for i,v in ipairs(choices) do if v[1]==getter() then at=i end end
        setter(choices[((at-1+(mouse=="RightButton" and -1 or 1))%#choices)+1][1])
    end
    local b=Chips.Button(parent,label,x,y,width,cycle,options)
    b.Label:ClearAllPoints();b.Label:SetPoint("LEFT",options.glyph and 34 or 9,0)
    -- A little over the measured width: a later UI scale draws the caption slightly wider.
    b.Label:SetWidth(b.Label:GetStringWidth()+2)
    b.Value=Chips.Label(b,"",0,0,11,nil,{1,.847,.447});b.Value:ClearAllPoints()
    -- caretGap and valueLeft let a narrow chip give its value more room beside the caret and glyph.
    local rightGap=options.menu and (options.caretGap or 28) or 10
    b.Value:SetPoint("RIGHT",-rightGap,0)
    local function fit(text)
        Chips.SetText(b.Value,text);b.Value:SetTextColor(1,.847,.447)
        local left=(options.glyph and (options.valueLeft or 34) or 9)+b.Label:GetStringWidth()+(label~="" and 6 or 0)
        -- Measured unbound: the box still holds the previous, possibly shorter, value.
        b.Value:SetWidth(0)
        b.Value:SetWidth(math.max(1,math.min(math.ceil(b.Value:GetStringWidth())+1,b:GetWidth()-left-rightGap)))
        b.Value:SetJustifyH("RIGHT")
    end
    -- A value outside the choices (the Pivot chip's Vertex) is sized the same way.
    function b.ShowValue(text)
        if b.layoutsCycleChoice==false and b.layoutsCycleWidth==b:GetWidth() and b.Value:GetText()==text then return end
        b.layoutsCycleChoice,b.layoutsCycleWidth=false,b:GetWidth();fit(text)
    end
    function b.Refresh()
        local at=1;for i,v in ipairs(choices) do if v[1]==getter() then at=i end end
        local text=choices[at][2]
        local width,labelWidth=b:GetWidth(),b.Label:GetStringWidth()
        if b.layoutsCycleChoice==at and b.layoutsCycleWidth==width and
            b.layoutsCycleLabelWidth==labelWidth and b.layoutsCycleArt==E.LayoutsArt and
            b.Value:GetText()==text then return end
        b.layoutsCycleChoice,b.layoutsCycleWidth,b.layoutsCycleLabelWidth=at,width,labelWidth
        b.layoutsCycleArt=E.LayoutsArt
        fit(text);Chips.Pips(b,#choices,at)
    end
    b.Refresh();return b
end
function Chips.Switch(parent,label,x,y,width,getter,setter,options)
    options=options or {}
    local b=Chips.Button(parent,label,x,y,width,function() setter(not getter()) end,options)
    b.Value=Chips.Label(b,"",0,0,11,nil,GOLD);b.Value:ClearAllPoints();b.Value:SetPoint("RIGHT",options.menu and -28 or -9,0)
    b.Label:ClearAllPoints();b.Label:SetPoint("LEFT",options.glyph and 34 or 9,0)
    b.Label:SetWidth(b.Label:GetStringWidth()+2)
    function b.Refresh() local on=getter();Chips.SetText(b.Value,on and "On" or "Off");Chips.SetSelected(b,on) end
    b.Refresh();return b
end
function Chips.Field(parent,x,y,width,getter,setter,options)
    options=options or {}
    local function commit(value,...)
        if options.min~=nil or options.max~=nil then
            value=tonumber(value)
            if not value or value~=value or math.abs(value)==math.huge then return end
            value=math.max(options.min or -math.huge,math.min(options.max or math.huge,value))
        end
        return setter(value,...)
    end
    local field=Skin.Field(parent,nil,x,y,width,getter,commit,options)
    Skin.Font(field,options.fontSize or 11,"soft")
    if Skin.PlainField then Skin.PlainField(field,options) end
    if field.SetTextInsets then field:SetTextInsets(5,5,0,0) end
    if field.SetJustifyH then field:SetJustifyH(options.justify or "RIGHT") end
    field:EnableMouseWheel(true)
    field:HookScript("OnMouseWheel",function(self,delta)
        if InCombatLockdown() then return end
        local value=tonumber(getter());if not value then return end
        local step=type(options.step)=="function" and options.step() or options.step or 1;value=value+delta*step
        -- limits(), when given, names the range the setter accepts now, so the wheel stops there.
        local low,high=options.min,options.max
        if options.limits then local l,h=options.limits();low,high=l or low,h or high end
        value=math.max(low or -math.huge,math.min(high or math.huge,value))
        setter(value);self:ClearFocus();if self.Refresh then self.Refresh() end
    end)
    return field
end
function Chips.Notch(parent,label,x,y,width,getter,setter,options)
    options=options or {};local step=options.step or 20;local low,high=options.min or 0,options.max or 100
    local function set(delta) setter(math.max(low,math.min(high,(tonumber(getter()) or low)+delta*step))) end
    local b=Chips.Button(parent,label,x,y,width,function(_,mouse)
        local value=tonumber(getter()) or low
        if mouse=="RightButton" then setter(value<=low and high or math.max(low,value-step))
        else setter(value>=high and low or math.min(high,value+step)) end
    end,options)
    b.Value=Chips.Label(b,"",0,0,11,nil,GOLD);b.Value:ClearAllPoints();b.Value:SetPoint("RIGHT",-10,0)
    b.Label:ClearAllPoints();b.Label:SetPoint("LEFT",9,0);b.Label:SetWidth(b.Label:GetStringWidth()+2)
    b:EnableMouseWheel(true);b:SetScript("OnMouseWheel",function(_,d) if not InCombatLockdown() then set(d) end end)
    function b.Refresh() Chips.SetText(b.Value,tostring(getter()).."%");Chips.Pips(b,math.floor((high-low)/step)+1,math.floor(((getter() or low)-low)/step)+1) end
    b.Refresh();return b
end
-- Keycaps are shared by the bar badges and each hint style. The text remains
-- the actual binding; a modifier is never discarded to make a badge fit.
function Chips.Keycap(parent,text,height,size)
    local f=CreateFrame("Frame",nil,parent);f:SetSize(20,height or 15)
    Chips.Surface(f,"keycap")
    f.Text=Chips.Label(f,"",0,0,size or 10)
    f.Text:ClearAllPoints();f.Text:SetPoint("CENTER",0,0)
    function f:SetText(value)
        value=value or ""
        if self.layoutsKeycapText==value then return end
        self.layoutsKeycapText=value
        Chips.SetText(self.Text,value);self:SetWidth(math.max(height or 15,self.Text:GetStringWidth()+8))
        Chips.SetShown(self,value~="")
    end
    Skin.Font(f.Text,size or 10,"numeric")
    f:SetText(text);return f
end
function Chips.Divider(parent,x,y,height)
    local t=parent:CreateTexture(nil,"BORDER");t:SetColorTexture(.84,.7,.38,.42)
    t:SetSize(1,height or 28);t:SetPoint("TOPLEFT",x,y);return t
end
function Chips.SetGlyph(texture,name)
    local art=E.LayoutsArt
    local r=art and art.members["glyph-"..name]
    if not texture or not r then return end
    -- Compare the API's observed values: texture names may resolve to IDs, and
    -- UV getters may return four rectangle values or eight corner values.
    local cache=texture.layoutsGlyphCache
    local a,b,c,d,e,f,g,h=texture:GetTexCoord()
    if cache and cache.art==art and cache.path==art.texture and cache.name==name and
        cache.width==art.width and cache.height==art.height and
        cache.x==r[1] and cache.y==r[2] and cache.w==r[3] and cache.h==r[4] and
        cache.actual==texture:GetTexture() and
        cache.a==a and cache.b==b and cache.c==c and cache.d==d and
        cache.e==e and cache.f==f and cache.g==g and cache.last==h then return end
    art.Set(texture,"glyph-"..name)
    cache=cache or {};texture.layoutsGlyphCache=cache
    cache.art,cache.path,cache.name=art,art.texture,name
    cache.width,cache.height=art.width,art.height
    cache.x,cache.y,cache.w,cache.h=r[1],r[2],r[3],r[4]
    cache.actual=texture:GetTexture()
    cache.a,cache.b,cache.c,cache.d,cache.e,cache.f,cache.g,cache.last=texture:GetTexCoord()
end
function Chips.FitName(label,text,width)
    text=tostring(text or "")
    if label.layoutsFittedName==text and label.layoutsFittedWidth==width and
        label.layoutsFittedPresentation==(E.LayoutFrames and E.LayoutFrames.Active()) then return end
    label.layoutsFittedName,label.layoutsFittedWidth=text,width
    label.layoutsFittedPresentation=E.LayoutFrames and E.LayoutFrames.Active()
    label:SetWidth(0);label:SetText(text or "")
    Skin.Font(label,11.5,"soft")
    if label:GetStringWidth()>width then Skin.Font(label,10,"soft") end
    if label:GetStringWidth()>width then
        local n=#text
        repeat
            n=n-1
            while n>0 and text:byte(n+1)>=128 and text:byte(n+1)<192 do n=n-1 end
            label:SetText(text:sub(1,n).."...")
        until n==0 or label:GetStringWidth()<=width
    end
end
