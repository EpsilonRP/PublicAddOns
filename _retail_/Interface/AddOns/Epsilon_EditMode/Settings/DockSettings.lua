local _, E = ...
local Settings={pages={},nav={},query="",rowFrames={},headers={}}
E.DockSettings=Settings
local Skin,Config=E.DockSkin,E.DockConfig
local render
local setUIFont = E.UIFont and E.UIFont.Set or function(label, path, size, flags) label:SetFont(path, size, flags) end
-- Reserve 28px of the viewport for the scrollbar track and its wider arrows.
local CONTENT_WIDTH=580
local function on(value) return value==true or value==1 end
local function label(parent,text,x,y,size,width,role)
    local font=Skin.Text(parent,text,x,y,size or 11,width,role or "soft")
    font:SetFont("Fonts\\FRIZQT__.TTF",size or 11,"")
    if role~="heading" then font:SetTextColor(role=="muted" and .66 or .937,role=="muted" and .616 or .898,role=="muted" and .518 or .812) end
    return font
end
-- Room for every line first: a font string reports only the lines its current height holds.
local function fitHeight(font,minimum)
    font:SetHeight(200)
    local measured=font:GetStringHeight() or 0
    local fitted=math.max(minimum,math.ceil(measured))
    font:SetHeight(fitted)
    return fitted,measured
end
-- Text is measured on a hidden label of no fixed width, so a clipped caption still reports its
-- full length. Before the client can lay text out it reports zero, so this estimates instead.
local function textWidth(parent,text,size)
    local probe=parent.textProbe
    if not probe then probe=label(parent,"",0,0,size);probe:Hide();parent.textProbe=probe end
    setUIFont(probe,"Fonts\\FRIZQT__.TTF",size,"");probe:SetText(text)
    local measured=probe:GetStringWidth() or 0
    return math.ceil(measured>0 and measured or #text*size*.62)
end
-- The chip's label insets (19) and a margin, as text measures a little wider at some UI scales.
local function chipWidth(parent,text,minimum,limit)
    return math.min(limit,math.max(minimum,textWidth(parent,text,10.5)+24))
end
local function uiScale(region) return region.GetEffectiveScale and region:GetEffectiveScale() or 1 end
local function register(parent,widget)
    parent.widgets=parent.widgets or {};parent.widgets[#parent.widgets+1]=widget;return widget
end
function Settings.ActionButton(parent,text,x,y,width,height,callback,kind)
    local button
    if E.BarChips then
        button=E.BarChips.Button(parent,text,x,y,width,function() callback();Settings.Refresh() end,
            {height=height or 24,fontSize=10.5,center=true,kind=kind or "chip"})
    else
        button=Skin.Button(parent,nil,text,x,y,width,height or 24,function() callback();Settings.Refresh() end)
    end
    if kind=="segment" and button.Label then
        button.Label:ClearAllPoints();button.Label:SetPoint("CENTER");button.Label:SetWidth(width-4)
    end
    return button
end
local function selected(button,value)
    if button.layoutsSurface and button.SetSelected then button:SetSelected(value) else Skin.SetSelected(button,value) end
end
local function check(parent,x,y,getter,setter)
    local button=CreateFrame("CheckButton",nil,parent);button:SetPoint("TOPLEFT",x,y);button:SetSize(22,22)
    local art=E.MEDIA.."housing-options-checkbox.blp"
    button:SetNormalTexture(art);button:SetPushedTexture(art);button:SetHighlightTexture(art,"ADD");button:SetCheckedTexture(art)
    for _,texture in ipairs({button:GetNormalTexture(),button:GetPushedTexture(),button:GetHighlightTexture()}) do
        texture:SetTexCoord(1/64,31/64,1/64,30/64)
    end
    button:GetHighlightTexture():SetAlpha(.35);button:GetCheckedTexture():SetTexCoord(1/64,31/64,32/64,61/64)
    button.Refresh=function() button:SetChecked(on(getter())) end
    button:SetScript("OnClick",function(self)
        if not InCombatLockdown() then setter(self:GetChecked()) end
        self.Refresh();Settings.Refresh()
    end)
    button.Refresh();return register(parent,button)
end
local function field(parent,x,y,width,getter,setter,options)
    local control=Skin.Field(parent,nil,x,y,width,getter,setter,options)
    Skin.PlainField(control,{role="value"})
    control:SetFont("Fonts\\FRIZQT__.TTF",11,"")
    control:SetTextInsets(5,5,0,0)
    return control
end
local function wheel(control,getter,setter,step,low,high)
    control:EnableMouseWheel(true)
    control:HookScript("OnMouseWheel",function(self,delta)
        if InCombatLockdown() or not self:IsEnabled() then return end
        local value=tonumber(getter());if not value then return end
        setter(math.max(low or -math.huge,math.min(high or math.huge,value+delta*(step or 1))))
        self:ClearFocus();self.Refresh();Settings.Refresh()
    end)
end
local function tooltip(control,d)
    Skin.Tooltip(control,d.label,function()
        if not Config.Enabled(d) then
            local reason = d.disabledReason
            if type(reason) == "function" then reason = reason() end
            return reason or "Enable the related setting to change this value."
        end
        if d.help~="" and d.help then return d.help end
        if d.tip then return d.tip end
        return Config.sectionNotes[d.section] or d.kind=="key" and "Click, then press a key. Escape cancels."
            or "Enter applies. Escape cancels."
    end)
end
local function colorPicker(d)
    if not ColorPickerFrame or not Config.Enabled(d) then return end
    local before=d.get() or d.default
    local function rgb(v) return math.floor(v/65536)%256/255,math.floor(v/256)%256/255,v%256/255 end
    ColorPickerFrame:Hide();ColorPickerFrame.hasOpacity=false;ColorPickerFrame.opacityFunc=nil
    ColorPickerFrame.func=function()
        local r,g,b=ColorPickerFrame:GetColorRGB()
        Config.Set(d,math.floor(r*255+.5)*65536+math.floor(g*255+.5)*256+math.floor(b*255+.5));Settings.Refresh()
    end
    ColorPickerFrame.cancelFunc=function() Config.Set(d,before);Settings.Refresh() end
    ColorPickerFrame:SetColorRGB(rgb(before));ColorPickerFrame:SetFrameStrata("FULLSCREEN_DIALOG");ColorPickerFrame:Show()
end
local function numberStep(d,value)
    if d.sliderStep then return d.sliderStep end
    if d.percent then return 1 end
    if d.id=="rotationStep" or d.id=="wheelTurn" then return 1 end
    if d.id=="wheelScale" then return .1 end
    if d.id=="smoothMoveSpeed" then return .5 end
    if d.id=="zoomMultiplier" then return .25 end -- the camera keeps quarter steps
    if d.id=="selectionLimit" then return 32 end
    return (tonumber(value) or 0)<10 and .5 or 1
end

-- A reusable settings row; popovers share this exact renderer and validators.
function Settings.RenderRow(parent,d,x,y,width,options)
    if not d or not Config.Available(d) then return y end
    options=options or {};width=width or 584
    if E.LayoutsSnapping and E.LayoutsSnapping.RenderRow then
        local nextY,group=E.LayoutsSnapping.RenderRow(parent,d,x,y,width,options)
        if group then return nextY,group end
    end
    parent.controls=parent.controls or {}
    local group=CreateFrame("Frame",nil,parent);group:SetPoint("TOPLEFT",x,y);group:SetSize(width,28);group.widgets={};group.controls={}
    local function get()
        local value=d.get and d.get()
        if d.percent then value=(tonumber(value) or d.default)*d.percent end
        return value
    end
    local function set(value)
        if d.percent then value=(tonumber(value) or -math.huge)/d.percent end
        local ok=Config.Set(d,value)
        Skin.Refresh(group);Settings.Refresh();return ok
    end
    local main,height,labelWidth
    local controls={}
    local function addControl(control) controls[#controls+1]=control;return control end
    -- Keeps a right-aligned button fitted to its caption, and gives the label what is left.
    local function fitButton(button,caption,minimum,limit)
        local scale=uiScale(group)
        if button.fitCaption==caption and button.fitScale==scale then return end
        button.fitCaption,button.fitScale=caption,scale
        local buttonWidth=chipWidth(group,caption,minimum,limit)
        if buttonWidth==button:GetWidth() then return end
        button:ClearAllPoints();button:SetPoint("TOPLEFT",width-buttonWidth,0);button:SetWidth(buttonWidth)
        labelWidth=width-buttonWidth-10
        if group.Label then group.Label:SetWidth(labelWidth) end
    end
    if d.kind=="note" then
        main=label(group,get() or d.label,0,0,10.5,width,"muted")
        main:SetWordWrap(true);main:SetHeight(math.max(20,main:GetStringHeight()))
        height=math.max(24,main:GetStringHeight()+8)
        register(group,{Refresh=function() main:SetText(get() or d.label) end})
    elseif d.kind=="axes" then
        label(group,d.label,0,-5,11,width,"soft")
        local gap=6;local box=math.min(82,(width-26-2*gap)/3)
        group.axes={}
        for i,axis in ipairs({"X","Y","Z"}) do
            local bx=(i-1)*(box+gap)
            local link=addControl(Settings.ActionButton(group,"",bx,-28,24,24,function()
                local s=E.LayoutsSnapping.Snapshot();E.LayoutsSnapping.SetLinked(i,not s.links[i])
            end))
            local linkGlyph
            if E.BarChips then linkGlyph=E.BarChips.Glyph(link,"link",14,5,0) else link:SetText("=") end
            if link.layoutsSurface then for _,piece in ipairs(link.layoutsSurface) do piece:Hide() end end
            local edit=addControl(field(group,bx,-28,box,function()
                local s=E.LayoutsSnapping and E.LayoutsSnapping.Snapshot();return s and s.steps[i] or d.get()[i]
            end,function(v) return E.LayoutsSnapping.SetStep(i,v) end,{height=24,maxLetters=12}))
            local name=label(edit,axis,22,-6,10,12,"muted")
            edit:SetTextInsets(34,5,0,0);edit:SetJustifyH("RIGHT")
            link:SetFrameLevel(edit:GetFrameLevel()+1)
            edit:EnableMouseWheel(true)
            edit:HookScript("OnMouseWheel",function(self,delta)
                if not InCombatLockdown() and self:IsEnabled() then E.LayoutsSnapping.NudgeStep(i,delta);self:ClearFocus();self.Refresh() end
            end)
            local original=edit.Refresh
            edit.Refresh=function()
                original();local s=E.LayoutsSnapping and E.LayoutsSnapping.Snapshot()
                local linked=s and s.links[i]
                edit:SetTextColor(linked and 1 or .937,linked and .847 or .898,linked and .447 or .812)
                edit:SetAlpha(linked and not s.ready and .45 or 1)
                selected(link,linked)
                if linkGlyph then linkGlyph:SetVertexColor(linked and 1 or .65,linked and .847 or .60,linked and .447 or .51) end
            end
            group.axes[i]={field=edit,link=link,label=name}
            parent.controls["step"..axis]=edit
            Skin.Tooltip(link,axis.." step: link to selection size","Gold follows the current selection. Typing or scrolling makes this step your own.")
            Skin.Tooltip(edit,axis.." move step","Zero moves smoothly on this axis. Typing or scrolling unlinks it.")
        end
        local unitLabel=label(group,"yd",3*box+2*gap+6,-34,10,20,"muted")
        local linkY=options.compact and -42 or -58
        main=addControl(check(group,width-23,linkY,function()
            local s=E.LayoutsSnapping and E.LayoutsSnapping.Snapshot()
            return s and s.links[1] and s.links[2] and s.links[3]
        end,function(value) E.LayoutsSnapping.LinkAll(on(value)) end))
        main:SetHitRectInsets(-(width-23),0,0,0)
        main.Label=label(group,"Dynamic link to current selection",20,linkY-5,11,width-50,"soft")
        if E.BarChips then
            main.LinkIcon=E.BarChips.Glyph(group,"link",14,0,0)
            main.LinkIcon:ClearAllPoints();main.LinkIcon:SetPoint("TOPLEFT",0,linkY-4)
        end
        local refresh=main.Refresh
        main.Refresh=function()
            refresh()
            local linked=main:GetChecked()
            if main.LinkIcon then
                main.LinkIcon:SetDesaturated(not linked)
                main.LinkIcon:SetVertexColor(linked and 1 or .65,linked and .847 or .65,linked and .447 or .65)
            end
        end
        height=85
        if options.compact then
            for i,parts in ipairs(group.axes) do
                local bx=(i-1)*(box+gap)
                parts.link:ClearAllPoints();parts.link:SetPoint("TOPLEFT",bx,-17);parts.link:SetSize(20,22)
                parts.label:ClearAllPoints();parts.label:SetPoint("TOPLEFT",22,-5.5)
                parts.field:ClearAllPoints();parts.field:SetPoint("TOPLEFT",bx,-17);parts.field:SetSize(box,21)
            end
            -- Keep the unit beside the compact axis fields.
            unitLabel:ClearAllPoints();unitLabel:SetPoint("TOPLEFT",3*box+2*gap+6,-23)
            group.compactAxes=true;height=69
        end
    elseif d.kind=="toggle" then
        main=addControl(check(group,width-23,-3,d.get,set));labelWidth=width-38;height=28
    elseif d.kind=="range" then
        local valueWidth=math.min(74,math.max(48,(width-150)/2))
        local rightWidth=valueWidth*2+72
        labelWidth=width-rightWidth-8
        local rx=width-rightWidth
        if labelWidth<92 then labelWidth=width;rx=0;height=58 else height=32 end
        local cy=height==58 and -30 or -2
        local switch=addControl(check(group,rx,cy,function() return d.get().enabled end,function(value)
            local old=d.get();set({enabled=value,min=old.min,max=old.max})
        end))
        for i,bound in ipairs({"min","max"}) do
            local edit=addControl(field(group,rx+30+(i-1)*(valueWidth+24),cy,valueWidth,function() return d.get()[bound] end,function(value)
                local old=d.get();return set({enabled=old.enabled,min=bound=="min" and value or old.min,max=bound=="max" and value or old.max})
            end,{height=24,maxLetters=12}))
            tooltip(edit,d)
            group.controls[bound]=edit
        end
        label(group,"to",rx+34+valueWidth,cy-6,10,20,"muted")
        main=switch
    elseif d.kind=="spawn" then
        -- A new object's turn or scale: as before (Camera, 1×), Fixed with one box, or Random
        -- between two (GrabTransform). The boxes shown follow the chosen switch.
        local key,unit=d.spawnKey,d.unit or ""
        local function mode() return E.GrabTransform.Mode(key) end
        local measure=label(group,"",0,0,10.5);measure:Hide()
        labelWidth=52;local bx=58
        main={buttons={}}
        for i,choice in ipairs({{"off",d.offLabel or "Off"},{"fixed","Fixed"},{"random","Random"}}) do
            measure:SetText(choice[2]);local w=math.max(36,math.ceil(measure:GetStringWidth())+16)
            local button=addControl(Settings.ActionButton(group,choice[2],bx,-4,w,20,function() set({mode=choice[1]}) end,"segment"))
            button.Refresh=function() selected(button,mode()==choice[1]) end
            main.buttons[i]=button;tooltip(button,d);bx=bx+w
        end
        local fx,boxWidth=bx+8,48
        local function box(x,getter,request)
            local edit=addControl(field(group,x,-3.5,boxWidth,getter,function(value) return set(request(value)) end,{height=21,maxLetters=12}))
            edit:SetJustifyH("RIGHT");tooltip(edit,d)
            return edit
        end
        local function unitLabel(x)
            local text=label(group,unit,x,-8,11.5,26,"muted");text:SetFont("Fonts\\ARIALN.TTF",11.5,"")
            return text
        end
        local fixed=box(fx,function() return d.get().min end,function(v) return {fixed=v} end)
        local fixedUnit=unitLabel(fx+boxWidth+4)
        local low=box(fx,function() return d.get().min end,function(v) return {min=v} end)
        local to=label(group,"to",fx+boxWidth+5,-9,10,16,"muted")
        local high=box(fx+boxWidth+22,function() return d.get().max end,function(v) return {max=v} end)
        local rangeUnit=unitLabel(fx+2*boxWidth+26)
        local idle=label(group,key=="z" and "Faces you, as before" or "Its own size",fx,-8,10.5,math.max(1,width-fx),"muted")
        group.controls.fixed,group.controls.min,group.controls.max=fixed,low,high
        register(group,{Refresh=function()
            local current=mode()
            for _,part in ipairs({fixed,fixedUnit}) do part:SetShown(current=="fixed") end
            for _,part in ipairs({low,to,high,rangeUnit}) do part:SetShown(current=="random") end
            idle:SetShown(current=="off")
        end})
        height=28
    elseif d.kind=="color" then
        labelWidth=width-124
        main=addControl(Skin.Swatch(group,nil,width-115,-2,function()
            local value=d.get() or d.default
            return math.floor(value/65536)%256/255,math.floor(value/256)%256/255,value%256/255
        end,function() colorPicker(d) end))
        main:SetSize(30,22)
        local value=label(group,"",width-78,-7,10,78,"soft")
        register(group,{Refresh=function() value:SetText(("#%06X"):format(d.get() or d.default)) end});height=30
    elseif d.kind=="choice" then
        local measure=label(group,"",0,0,10.5);measure:Hide()
        local widths,natural={},0
        for i,choice in ipairs(d.choices) do
            measure:SetText(choice[2]);widths[i]=math.min(width,math.max(30,measure:GetStringWidth()+16))
            natural=natural+widths[i]
        end
        local controlsWidth=math.min(natural,width)
        local cy=-4;labelWidth=width-controlsWidth-10;height=28
        if labelWidth<100 then labelWidth=width;cy=-28;height=52 end
        local bx=width-controlsWidth
        main={buttons={}}
        for i,choice in ipairs(d.choices) do
            if bx+widths[i]>width+.01 then bx=0;cy=cy-24;height=math.max(height,-cy+26) end
            local button=addControl(Settings.ActionButton(group,choice[2],bx,cy,widths[i],20,function() set(choice[1]) end,"segment"))
            -- A choice the runtime cannot apply yet shows no selected value.
            button.Refresh=function() selected(button,(Config.Enabled(d) or not d.unsetWhenDisabled) and d.get()==choice[1]) end
            main.buttons[i]=button;tooltip(button,d);bx=bx+widths[i]
        end
    elseif d.kind=="action" then
        local caption=tostring(get() or d.default or d.label)
        local buttonWidth=chipWidth(group,caption,100,width)
        labelWidth=width-buttonWidth-10;height=30
        if labelWidth<100 then labelWidth=width;main=addControl(Settings.ActionButton(group,caption,0,-27,buttonWidth,24,function() set(true) end));height=58
        else
            main=addControl(Settings.ActionButton(group,caption,width-buttonWidth,0,buttonWidth,24,function() set(true) end))
            if parent==Settings.content then main.Refresh=function() fitButton(main,caption,100,width) end end
        end
    elseif d.kind=="key" then
        labelWidth=width-146;height=30
        main=addControl(Settings.ActionButton(group,"",width-136,0,136,24,function() E.DockKeys.Begin(d.bindingKind,d.bindingDefinition) end))
        main.Refresh=function()
            local value=get();value=value and value~="" and value or "Unbound"
            main:SetText(value)
            -- A long chord or a second key widens the button; the label wraps in what is left.
            fitButton(main,value,136,width-110)
        end
    else
        local text=d.kind=="text"
        local unit=d.unit or ""
        local unitLabel,unitWidth
        if unit~="" then
            unitLabel=label(group,unit,0,0,11.5,nil,"muted");unitLabel:SetFont("Fonts\\ARIALN.TTF",11.5,"")
            unitWidth=unitLabel:GetStringWidth()+3
        else unitWidth=0 end
        -- The field shows the row's largest value in full.
        local largest=not text and d.high and textWidth(group,tostring(d.high*(d.percent or 1)),11)+12 or 0
        local valueWidth=math.max(text and 106 or 54,largest)+unitWidth
        labelWidth=width-valueWidth-8
        main=addControl(field(group,width-valueWidth,-3.5,valueWidth,get,set,{height=21,maxLetters=text and 32 or 20}))
        main:SetTextInsets(5,5+unitWidth,0,0);main:SetJustifyH(text and "LEFT" or "RIGHT")
        if not text then
            local scale=d.percent or 1
            wheel(main,get,set,numberStep(d,get()),d.low*scale,d.high*scale)
        end
        if unitLabel then
            unitLabel:Hide()
            unitLabel=label(main,unit,0,0,11.5,nil,"muted");unitLabel:SetFont("Fonts\\ARIALN.TTF",11.5,"")
            unitLabel:ClearAllPoints();unitLabel:SetPoint("RIGHT",main,"RIGHT",-5,0)
        end
        height=28
        if d.slider or d.id=="nativeGlowOutlineAlpha" or d.id=="nativeGlowBodyIntensity" then
            local scale=d.percent or 1
            local low,high=d.low*scale,d.high*scale
            local sliderWidth=math.min(240,width-valueWidth-12)
            local sliderX=width-valueWidth-sliderWidth-12
            labelWidth=sliderX-12
            local sy=0
            if labelWidth<100 then
                labelWidth=width;sliderX=0;sy=-26;height=54
                main:ClearAllPoints();main:SetPoint("TOPLEFT",width-valueWidth,sy-3.5)
            end
            local control=Skin.Slider(group,sliderX,sy,sliderWidth,"",low,high,d.sliderStep or 1,get,function(value)
                if not Config.Enabled(d) then return false end
                main:ClearFocus()
                if E.RefreshKeyboardInputProtection then E.RefreshKeyboardInputProtection() end
                return set(value)
            end)
            control.Label:Hide();control.Value:Hide();control:SetHeight(28)
            control.slider:ClearAllPoints();control.slider:SetPoint("TOPLEFT",30,-4.5)
            control.Left:ClearAllPoints();control.Left:SetPoint("TOPLEFT",0,-2)
            control.Right:ClearAllPoints();control.Right:SetPoint("TOPLEFT",sliderWidth-22,-2)
            local refresh=control.Refresh
            control.Refresh=function()
                refresh()
                local available=Config.Enabled(d)
                control.slider:SetEnabled(available)
                control.Left:SetEnabled(available and get()>low)
                control.Right:SetEnabled(available and get()<high)
            end
            group.slider=control.slider
            Skin.Tooltip(control.slider,d.label,(d.percent or d.unit=="%") and "Drag to adjust, or type a percentage in the field." or nil)
        end
    end
    if labelWidth then
        local text=label(group,d.label,0,-7,11,labelWidth,"soft")
        group.Label=text
        text:SetWordWrap(true)
    end
    -- A disabled row says why in place of its help line, so the reason shows without a tooltip.
    local function reason()
        local value=d.disabledReason;if type(value)=="function" then value=value() end
        return value
    end
    if ((d.help and d.help~="") or d.disabledReason) and d.kind~="axes" and options.help~=false then
        local help=label(group,d.help or "",0,-height+2,10,width,"muted");help:SetWordWrap(true)
        group.Help=help
    end
    -- The row's height from its label and help lines, which a new scale or label width can rewrap.
    local baseHeight=height
    local fitScale,fitWidth,fitReason
    local function fitText()
        local total=baseHeight
        fitScale,fitWidth,fitReason=uiScale(group),labelWidth,reason()
        if group.Label then
            local textHeight,measured=fitHeight(group.Label,14)
            if textHeight>18 then total=math.max(total,textHeight+14) end
            if measured<=0 then fitScale=nil end
        end
        local help=group.Help
        if help then
            local shown=help:GetText()
            help:ClearAllPoints();help:SetPoint("TOPLEFT",0,-total+2)
            help:SetText(fitReason or "");local reasonHeight=fitHeight(help,13.5)
            help:SetText(d.help or "");local helpHeight=math.max(reasonHeight,(fitHeight(help,13.5)))
            help:SetHeight(helpHeight);help:SetText(shown)
            total=total+helpHeight+3
        end
        if options.compact and total<=32 then total=26 end
        group:SetHeight(total)
        return total
    end
    height=fitText()
    parent.controls[d.id]=main;group.dockSetting=d.id
    if main and type(main.SetScript)=="function" then main.dockSetting=d.id;tooltip(main,d) end
    -- Chips dim themselves when disabled: a row made of them dims only its label, so nothing is
    -- dimmed twice. Other rows dim as a whole.
    local selfDimming=#controls>0
    for _,control in ipairs(controls) do if not control.RefreshSurface then selfDimming=false end end
    function group.Refresh()
        local available=Config.Enabled(d)
        group:SetAlpha((available or selfDimming) and 1 or .45)
        if group.Label then group.Label:SetAlpha((available or not selfDimming) and 1 or .45) end
        if group.Help and d.disabledReason then group.Help:SetText(available and (d.help or "") or reason() or "") end
        for _,control in ipairs(controls) do control:SetEnabled(available) end
        Skin.Refresh(group)
        -- Only Settings moves the rows below; a popover lays its rows out once.
        if parent==Settings.content and (fitScale~=uiScale(group) or fitWidth~=labelWidth or fitReason~=reason()) then
            local before=group:GetHeight()
            if fitText()~=before then Settings.layoutDirty=true end
        end
    end
    group.Refresh();register(parent,group)
    return y-height,group
end
-- Settings also opens outside Edit Mode, where the Edit Mode layer is hidden. There it sits on
-- UIParent at the same size and place, and it moves between the two as Edit Mode opens or closes.
local function rehost(frame,host)
    if frame:GetParent()==host then return end
    local point,_,relativePoint,x,y=frame:GetPoint(1)
    frame:SetParent(host);frame:SetFrameStrata("DIALOG")
    if point then frame:ClearAllPoints();frame:SetPoint(point,host,relativePoint,x,y) end
end
function Settings.ApplyScale()
    local frame=Settings.frame;if not frame or not E.LayoutFrames then return end
    local layer=E.LayoutFrames.Ensure()
    local host=layer:IsShown() and layer or UIParent
    rehost(frame,host)
    local fit=math.min(1,(layer:GetWidth()-20)/840,(layer:GetHeight()-20)/660)
    frame:SetScale(math.max(.5,fit)*(host==UIParent and layer:GetScale() or 1))
end
function Settings.Refresh()
    if not Settings.frame or not Settings.frame:IsShown() then return end
    local snap=E.LayoutsSnapping and E.LayoutsSnapping.Snapshot()
    local key=snap and (snap.mode..":"..tostring(snap.perAxis)) or ""
    key=key..":"..(E.AddonVisibility and E.AddonVisibility.AvailabilityKey() or "")
    if render and Settings.snapLayoutKey~=key then
        Settings.snapLayoutKey=key;render(true);return
    end
    Settings.ApplyScale()
    for _,row in pairs(Settings.rowFrames) do if row:IsShown() then row.Refresh() end end
    if Settings.layoutDirty and render then render(true) end
end
function Settings.ResetPositions(skipLayout)
    if InCombatLockdown() then return false end
    E.db.pos=nil;E.db.editBtnPos=nil;E.db.optionsFramePos=nil
    E.db.dock1.settingsPos=nil
    if E.LayoutFrames and not skipLayout then E.LayoutFrames.ResetPositions() end
    local bar=_G.EpsilonEditModeBar
    if bar then bar:ClearAllPoints();bar:SetPoint("CENTER",UIParent,"CENTER",0,0) end
    local top=_G.EpsilonEditModeTopControls
    if top then top:ClearAllPoints();top:SetPoint("TOP",UIParent,"TOP",0,-30) end
    if Settings.frame then Settings.frame:ClearAllPoints();Settings.frame:SetPoint("CENTER",Settings.frame:GetParent(),"CENTER",0,0) end
    if E.DockInspector then E.DockInspector.ResetPosition() end
    local old=_G.EpsilonEditModeOptionsFrame
    if old then old:ClearAllPoints();old:SetPoint("CENTER",UIParent,"CENTER",0,25) end
    return true
end
render=function(preserveScroll)
    local previousScroll=preserveScroll and Settings.scroll:GetVerticalScroll() or 0
    for _,frame in pairs(Settings.rowFrames) do frame:Hide() end
    for _,header in ipairs(Settings.headers) do header:Hide() end
    local rows,counts,total=Config.Search(Settings.query,Settings.page)
    local searching=Settings.query:match("%S")~=nil
    local previous,previousRow,y,index=nil,nil,-2,0
    for _,d in ipairs(rows) do
        local section=(searching and d.page..": " or "")..d.section
        if section~=previous then
            if previous then y=y-(previousRow and previousRow.help and previousRow.help~="" and 3 or 8) end
            index=index+1
            local header=Settings.headers[index]
            if not header then header=Skin.Section(Settings.content,section,0,y,CONTENT_WIDTH);Settings.headers[index]=header end
            header:ClearAllPoints();header:SetPoint("TOPLEFT",0,y);header.label:SetText(section:upper())
            header.label:SetFont("Fonts\\FRIZQT__.TTF",10,"");header.label:SetTextColor(.85,.70,.35);header:Show()
            y=y-17;previous=section
            local note=Config.sectionNotes[d.section]
            if note then
                header.note=header.note or label(header,"",0,-17,10,CONTENT_WIDTH,"muted")
                header.note:SetText(note)
                -- A reused heading keeps the height of the note it showed before.
                local noteHeight=fitHeight(header.note,13.5)
                header.note:Show();y=y-noteHeight-3
            elseif header.note then header.note:Hide() end
        end
        local frame=Settings.rowFrames[d.id]
        if not frame then local _;_,frame=Settings.RenderRow(Settings.content,d,0,y,CONTENT_WIDTH);Settings.rowFrames[d.id]=frame end
        frame.Refresh();frame:ClearAllPoints();frame:SetPoint("TOPLEFT",0,y);frame:Show();y=y-frame:GetHeight();previousRow=d
    end
    Settings.empty:SetShown(total==0)
    Settings.content:SetHeight(math.max(490,-y+12))
    Settings.heading:SetText(searching and ('Settings matching "'..Settings.query:match("^%s*(.-)%s*$")..'"') or Settings.page)
    -- A long search wraps the heading onto more lines, which move the description down.
    local headingExtra=math.max(0,fitHeight(Settings.heading,14)+4-21)
    Settings.description:ClearAllPoints();Settings.description:SetPoint("TOPLEFT",220,-61-headingExtra)
    Settings.description:SetText(searching and (total.." found") or Config.descriptions[Settings.page] or "")
    -- Measure with room for every line. A font string reports only the lines its current height
    -- holds, so a height kept from a one-line page would cut a longer description short.
    Settings.description:SetHeight(200)
    local descriptionHeight=math.max(14,Settings.description:GetStringHeight())
    Settings.description:SetHeight(descriptionHeight)
    Settings.scroll:ClearAllPoints();Settings.scroll:SetPoint("TOPLEFT",220,-71-headingExtra-descriptionHeight);Settings.scroll:SetPoint("BOTTOMRIGHT",-12,40)
    local resettable=false
    for _,row in ipairs(rows) do
        if not row.noReset and not row.sessionOnly then resettable=true;break end
    end
    Settings.reset:SetShown(not searching and resettable)
    -- The Edit Mode keys page resets only its number row options; the keys keep their bindings.
    Settings.reset:SetText(Settings.page==Config.keyPages.edit and "Reset number row options" or ("Reset "..Settings.page.." to the defaults"))
    for name,button in pairs(Settings.nav) do
        selected(button,not searching and name==Settings.page)
        button.count:SetText(searching and tostring(counts[name] or 0) or "")
        button:SetAlpha(searching and (counts[name] or 0)==0 and .4 or 1)
    end
    Settings.scroll:SetVerticalScroll(previousScroll or 0)
    if Settings.scroll.RefreshScroll then Settings.scroll:RefreshScroll() end
    Settings.layoutDirty=false
    Settings.Refresh()
end
function Settings.Select(name)
    name=Config.pageAliases[name] or name
    Settings.page=Settings.nav[name] and name or Settings.firstPage
    Settings.query="";if Settings.search:GetText()~="" then Settings.search:SetText("") end
    Settings.pages[Settings.page]=Settings.content
    render()
end
function Settings.Search(query)
    Settings.query=tostring(query or "")
    if Settings.frame then render() end
    return Config.Search(Settings.query,Settings.page)
end
function Settings.Ensure()
    if Settings.frame then return Settings.frame end
    local parent=E.LayoutFrames and E.LayoutFrames.Active() and E.LayoutFrames.Ensure() or UIParent
    local f=CreateFrame("Frame","EpsilonEditModeSettings",parent)
    f:SetSize(840,660);f:SetClampedToScreen(true);f:EnableMouse(true);f.widgets={}
    Settings.frame=f
    -- Leaving Edit Mode moves this window to UIParent instead of closing it.
    f.keepOutsideEditMode=true
    if E.BarMenus then E.BarMenus.Adopt(f) else E.DockUI.AdoptPopup(f) end
    -- The window stays under the Gizmo Dial; its own popovers and menus draw above both.
    f:SetFrameStrata("DIALOG")
    f:SetPoint("CENTER",parent,"CENTER",0,0)
    -- The Catalogue's window: rounded gold rim, header strip, left-aligned title and its close button.
    local style=EpsilonGameobjectCatalogue and EpsilonGameobjectCatalogue.Cat and EpsilonGameobjectCatalogue.Cat.Style
    f.Chrome=Skin.RoundedWindow(f,{header=true,resize=true})
    f.rule=f:CreateTexture(nil,"BORDER");f.rule:SetColorTexture(.84,.70,.38,.22);f.rule:SetHeight(1)
    f.rule:SetPoint("TOPLEFT",2,-32);f.rule:SetPoint("TOPRIGHT",-2,-32)
    if E.BarChips then
        f.Icon=E.BarChips.Glyph(f,"settings",15);f.Icon:ClearAllPoints();f.Icon:SetPoint("TOPLEFT",11,-9)
        f.Icon:SetVertexColor(.851,.698,.353)
    end
    f.Title=Skin.Text(f,"Settings",32,-9.5,13,nil,"heading");f.Title:SetWordWrap(false)
    if style and style.InspectorFont then style.InspectorFont(f.Title,13,"title") end
    f.Close=style and style.InspectorClose and style.InspectorClose(f,function() f:Hide() end) or Skin.Close(f)
    f.Close:ClearAllPoints();f.Close:SetPoint("TOPRIGHT",-1.5,0);f.Close:SetFrameLevel(f:GetFrameLevel()+4)
    f:SetMovable(true)
    local drag=CreateFrame("Button",nil,f);drag:SetPoint("TOPLEFT",6,-2);drag:SetPoint("TOPRIGHT",-32,-2);drag:SetHeight(28)
    drag:SetFrameLevel(f:GetFrameLevel()+2);drag:RegisterForDrag("LeftButton")
    drag:SetScript("OnDragStart",function() if not InCombatLockdown() then f:StartMoving() end end)
    drag:SetScript("OnDragStop",function()
        f:StopMovingOrSizing();local p,_,rp,x,y=f:GetPoint();E.db.dock1.settingsPos={p,rp,x,y}
    end)
    local search=CreateFrame("EditBox",nil,f,"InputBoxTemplate");Settings.search=search
    search:SetPoint("TOPLEFT",12,-38);search:SetSize(187,28);search:SetAutoFocus(false);search:SetMaxLetters(100)
    Skin.PlainField(search,{role="value"})
    setUIFont(search,"Fonts\\FRIZQT__.TTF",11.5,"");search:SetTextInsets(30,6,0,0)
    if E.BarChips then E.BarChips.Glyph(search,"search",14,7,0) end
    local placeholder=label(search,"Find a setting",30,-8,11.5,156,"muted")
    search:SetScript("OnTextChanged",function(self)
        local text=self:GetText() or "";placeholder:SetShown(text=="")
        if Settings.query~=text then Settings.Search(text) end
    end)
    search:SetScript("OnEscapePressed",function(self)
        if self:GetText()~="" then self:SetText("") else self:ClearFocus() end
    end)
    search:SetScript("OnEnterPressed",function(self) self:ClearFocus() end)
    search:SetScript("OnEditFocusGained",function()
        if E.ReleaseLiteNudges then E.ReleaseLiteNudges(true) end
        if E.RefreshKeyboardInputProtection then E.RefreshKeyboardInputProtection() end
    end)
    search:SetScript("OnEditFocusLost",function() if E.RefreshKeyboardInputProtection then E.RefreshKeyboardInputProtection() end end)
    Skin.Divider(f,207,-38,608)
    local _,counts=Config.Search("")
    local navIndex=0
    for _,name in ipairs(Config.pages) do
        if (counts[name] or 0)>0 then
            Settings.firstPage=Settings.firstPage or name
            local button=Skin.Nav(f,name,12,-73-navIndex*27,187,function() Settings.Select(name) end)
            button.label:SetFont("Fonts\\FRIZQT__.TTF",11.5,"");button.label:SetWidth(158)
            button.count=label(button,"",164,-7,10,18,"muted");button.count:SetJustifyH("RIGHT")
            Settings.nav[name]=button;navIndex=navIndex+1
        end
    end
    Settings.heading=label(f,"",220,-40,15,608,"heading");Settings.heading:SetNonSpaceWrap(true)
    Settings.description=label(f,"",220,-61,11,608,"muted");Settings.description:SetHeight(29)
    local headingRule=f:CreateTexture(nil,"BORDER");headingRule:SetColorTexture(214/255,178/255,98/255,.22)
    headingRule:SetPoint("TOPLEFT",Settings.description,"BOTTOMLEFT",0,-6);headingRule:SetPoint("RIGHT",f,"RIGHT",-12,0);headingRule:SetHeight(1)
    local footRule=f:CreateTexture(nil,"BORDER");footRule:SetColorTexture(214/255,178/255,98/255,.22)
    footRule:SetPoint("BOTTOMLEFT",220,35);footRule:SetPoint("BOTTOMRIGHT",-12,35);footRule:SetHeight(1)
    local scroll=CreateFrame("ScrollFrame",nil,f)
    scroll:SetPoint("TOPLEFT",220,-85);scroll:SetPoint("BOTTOMRIGHT",-12,40);Settings.scroll=scroll
    local content=CreateFrame("Frame",nil,scroll);content:SetSize(CONTENT_WIDTH,530);content.widgets={};content.controls={};Settings.content=content
    scroll:SetScrollChild(content)
    Skin.ScrollFrame(scroll,content,{step=28})
    Settings.empty=label(content,"No setting matches.",0,-4,11,CONTENT_WIDTH,"muted");Settings.empty:Hide()
    Settings.reset=Settings.ActionButton(f,"Reset page",508,-628,320,24,function() Config.Reset(Settings.page);render() end,"row")
    if Settings.reset.Label then Settings.reset.Label:SetJustifyH("RIGHT");Settings.reset.Label:SetTextColor(1,.82,0) end
    f:HookScript("OnHide",function() f:StopMovingOrSizing();search:ClearFocus();E.DockKeys.Cancel() end)
    f:SetScript("OnKeyDown",function(self,key)
        self:SetPropagateKeyboardInput(key~="ESCAPE")
        if key=="ESCAPE" then
            if Settings.query~="" then Settings.query="";search:SetText("");render()
            else self:Hide() end
        end
    end)
    f:Hide();return f
end
function Settings.Toggle(page)
    Settings.Ensure()
    local f=Settings.frame
    if f:IsShown() and not page then f:Hide();return end
    E.DockUI.ClosePopup();if E.BarMenus then E.BarMenus.Close();E.BarMenus.current=f end
    E.DockUI.popup=f;Settings.ApplyScale()
    local p=E.db.dock1.settingsPos
    if type(p)=="table" and type(p[1])=="string" and type(p[2])=="string" and tonumber(p[3]) and tonumber(p[4]) then
        f:ClearAllPoints();f:SetPoint(p[1],f:GetParent(),p[2],p[3],p[4])
    end
    f:Show();Settings.Select(page or Settings.page or Settings.firstPage)
end
