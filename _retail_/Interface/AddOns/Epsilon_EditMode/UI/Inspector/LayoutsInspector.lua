local _,E=...
local V={};E.LayoutsInspector=V
-- Packed images are drawn from their sprite sheet (the Catalogue's Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = E.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetCoord(texture, ...) local s = E.Sheets; if s then return s.TexCoord(texture, ...) end return texture:SetTexCoord(...) end
local I,A,Skin,Chips=E.DockInspector,E.InspectorActions,E.DockSkin,E.BarChips
local P=E.InspectorAppearance
local gold,blue,muted={.851,.698,.353},{.451,.706,.953},{.663,.616,.518}
local function clean(v) return tostring(v or ""):gsub("|","||"):gsub("%c"," ") end
-- Pin the exact Friz face used by Inspector-Pick; the WC3 variant and a
-- replacement of Fonts/FRIZQT__.TTF have different outlines in the client.
local font=E.MEDIA.."layouts/inspector-font.ttf"
local inset,bodyWidth,noteHeight=11,278,14.175
local setUIFont = E.UIFont and E.UIFont.Set or function(label, path, size, flags) label:SetFont(path, size, flags) end
local function setFont(label,size)
    setUIFont(label,font,size,"");label:SetShadowOffset(1,-1);label:SetShadowColor(0,0,0,1)
end
local function labelFont(label,size)
    setFont(label,size)
    -- Reserve vertical rasterization room instead of relying on fractional
    -- auto heights. Leave EditBoxes and the measured metadata flow alone.
    label:SetHeight(math.ceil(size*1.25))
end
local function text(p,t,x,y,size,width,color)
    local label=Chips.Label(p,t,x,y,size,width,color or muted);labelFont(label,size or 11);return label
end
-- A wrapping label with the height its text needs. The client reports only the lines a label's
-- current height holds (see LayoutsSnapping.lua), so new text is measured with room to wrap.
local function wrapped(label,value,minimum)
    local scale=UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale() or 1
    label:SetWordWrap(true)
    if label:GetText()~=value then label:SetText(value) end
    if label.wrappedText~=value or label.wrappedScale~=scale then
        label:SetHeight(200)
        local measured=tonumber(label:GetStringHeight()) or 0
        minimum=minimum or noteHeight;label.wrappedHeight=measured>minimum and math.ceil(measured)+1 or minimum
        -- Measure again next time when the client could not lay the text out yet.
        label.wrappedText,label.wrappedScale=measured>0 and value or nil,scale
    end
    label:SetHeight(label.wrappedHeight)
    return label.wrappedHeight
end
local ownGlyph={object=true,group=true,more=true,reset=true,minus=true,crown=true,chair=true,house=true,eye=true,stop=true}
local function setGlyph(t,name)
    if ownGlyph[name] then SheetTexture(t,E.MEDIA.."layouts/inspector-glyph-"..name..".tga");SheetCoord(t,0,1,0,1)
    else Chips.SetGlyph(t,name) end
end
local function glyph(parent,name,size,x,y)
    local t=Chips.Glyph(parent,name,size,x,y);setGlyph(t,name);return t
end
local function place(f,x,y) f:ClearAllPoints();f:SetPoint("TOPLEFT",x,-y) end
local function section(p,title,note,width)
    local f=Skin.Section(p,title,inset,0,width or bodyWidth);f:SetHeight(13);setFont(f.label,10);f.label:SetHeight(13)
    f.note=text(f,note or "",0,0,10);f.note:ClearAllPoints();f.note:SetPoint("RIGHT");f.note:SetJustifyH("RIGHT")
    function f:Refresh(title,note,isGroup,y)
        place(self,inset,y);self.label:SetText(title);self.note:SetText(note or "")
        self.label:SetTextColor(unpack(isGroup and blue or gold));self.note:SetTextColor(unpack(isGroup and {.55,.72,.91} or muted))
        self.rule:ClearAllPoints();self.rule:SetPoint("LEFT",self.label,"RIGHT",8,0)
        self.rule:SetPoint("RIGHT",self,"RIGHT",note and note~="" and -self.note:GetStringWidth()-7 or 0,0)
        self.rule:SetColorTexture(unpack(isGroup and {.157,.545,.929,.35} or {.84,.70,.38,.25}))
        Chips.SetShown(self,true)
    end
    return f
end
local function roundedWell(parent,width,height,color,group)
    local f=CreateFrame("Frame",nil,parent);f:SetSize(width,height);f.slices={}
    for i=1,9 do
        local bg=f:CreateTexture(nil,"BACKGROUND");bg:SetTexture(E.MEDIA.."layouts/inspector-mask.tga");bg:SetVertexColor(unpack(color))
        local rim=f:CreateTexture(nil,"BORDER");SheetTexture(rim,E.MEDIA.."layouts/inspector-"..(group and "blue" or "gold")..".tga");rim:SetAlpha(group and .65 or .25)
        f.slices[i]={bg,rim}
    end
    function f:Paint()
        local w,h=self:GetWidth(),self:GetHeight()
        -- The member list repaints its well on every refresh; only a new size changes it.
        if self.wellWidth==w and self.wellHeight==h then return end
        self.wellWidth,self.wellHeight=w,h
        local xs,ys,uv={0,8,w-8,w},{0,8,h-8,h},{0,12/128,1-12/128,1}
        for row=1,3 do for col=1,3 do
            local slice=self.slices[(row-1)*3+col]
            for _,t in ipairs(slice) do t:ClearAllPoints();t:SetPoint("TOPLEFT",xs[col],-ys[row]);t:SetSize(xs[col+1]-xs[col],ys[row+1]-ys[row]) end
            for i=1,2 do SheetCoord(slice[i],uv[col],uv[col+1],uv[row],uv[row+1]) end
        end end
    end
    f:Paint();return f
end
local function button(p,label,width,callback,blueButton,menu)
    local b=Chips.Button(p,label,0,0,width,callback,{height=22,fontSize=10.5,padding=6,kind="plate",menu=menu})
    b:EnableMouse(true);b:SetMotionScriptsWhileDisabled(true);labelFont(b.Label,10.5)
    b.Label:SetTextColor(unpack(blueButton and blue or {.937,.898,.812}))
    -- inspectorSurface names another inspector-*.tga button face (Furnish WMO's gold, red and
    -- open faces); inspectorGhost draws none, as the design's ghost buttons.
    function b:RefreshSurface()
        local w,h=self:GetWidth(),self:GetHeight();local cap=math.min(7,w/2)
        local surface=self.inspectorSurface or (self.inspectorIcon and "icon" or blueButton and "button-blue" or "button")
        for i,t in ipairs(self.layoutsSurface) do
            t:ClearAllPoints();SheetTexture(t,E.MEDIA.."layouts/inspector-"..surface..".tga")
            t:SetVertexColor(1,1,1);t:SetHeight(h)
            if i==1 then t:SetPoint("LEFT");t:SetWidth(cap);SheetCoord(t,0,cap/128,0,22/32)
            elseif i==3 then t:SetPoint("RIGHT");t:SetWidth(cap);SheetCoord(t,1-cap/128,1,0,22/32)
            else t:SetPoint("LEFT",cap,0);t:SetPoint("RIGHT",-cap,0);SheetCoord(t,cap/128,1-cap/128,0,22/32) end
            t:SetAlpha(self.inspectorGhost and 0 or self.layoutsDown and .75 or 1)
        end
        self:SetAlpha(self:IsEnabled() and 1 or .4)
    end
    -- Sizes the button to its whole label, centred, and returns true when the width changed. The
    -- label keeps 4 units beyond its measured width: given only one, the text shadow and pixel
    -- rounding cut it short ("Make a gro...", "Make lead...", "Remo..."). Buttons the Inspector
    -- shows ask on every layout, which measures again only when the text or scale has changed.
    function b:FitLabel()
        local label=self.Label
        local value,scale=label:GetText(),self.GetEffectiveScale and self:GetEffectiveScale() or 1
        if self.fitWidth and self.fitText==value and self.fitScale==scale then return false end
        self.fitText,self.fitScale=value,scale
        if not self.fitWidth then label:ClearAllPoints();label:SetPoint("LEFT",6,0);label:SetJustifyH("CENTER") end
        label:SetWidth(0)
        local w=math.max(width,math.ceil(label:GetStringWidth())+16)
        label:SetWidth(w-12)
        if self.fitWidth==w then return false end
        self.fitWidth=w;self:SetWidth(w);return true
    end
    b:RefreshSurface();return b
end
local function dropdown(b,shown,width)
    if not b.DropdownArrow then
        b.DropdownArrow=Chips.Glyph(b,"caret",10)
        b.DropdownArrow:ClearAllPoints();b.DropdownArrow:SetPoint("RIGHT",-6,0)
    end
    b.DropdownArrow:SetShown(shown)
    local reserve=shown and 12 or 0
    b.Label:ClearAllPoints();b.Label:SetPoint("LEFT",6,0);b.Label:SetWidth(0)
    b:SetWidth(math.max(width,b.Label:GetStringWidth()+13+reserve))
    b.Label:SetWidth(b:GetWidth()-12-reserve)
end
local function allowed(b,ok,reason)
    Chips.SetEnabled(b,ok);b.reason=reason
end
-- Fixed-width dropdowns never grow beyond the 300-wide Inspector. Long animation names use
-- an explicit ellipsis here; their full names remain in the tooltip and the scrollable menu.
local function choiceLabel(b,value,width)
    -- Refresh runs every 0.1 seconds: fit the label again only when its text, width or scale changes.
    local scale=UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale() or 1
    if b.fullText==value and b.choiceWidth==width and b.choiceScale==scale then return end
    b.fullText=value;b:SetText(value);dropdown(b,true,width);b:SetWidth(width)
    local room=width-24;local short=value
    b.Label:SetWidth(0)
    local measured=tonumber(b.Label:GetStringWidth()) or 0
    while b.Label:GetStringWidth()>room and #short>0 do short=short:sub(1,-2);b.Label:SetText(short.."...") end
    b.Label:SetWidth(room);b.Label:SetWordWrap(false)
    -- Measure again next time when the client could not lay the text out yet.
    b.choiceWidth,b.choiceScale=measured>0 and width or nil,scale
end
local function appearanceChoices(anchor,c,title,width,choices,getter,setter)
    E.BarMenus.Choices(anchor,title,width,choices,getter,function(value)
        -- Close first: Custom opens another prompt, which must remain open.
        E.BarMenus.Close();setter(value,c)
    end)
    local menu=anchor.layoutsChoices
    -- A click that closed the menu again leaves it no capture.
    menu.capture=menu:IsShown() and c or nil
    if not menu.inspectorReleases then
        menu.inspectorReleases=true
        menu:HookScript("OnHide",function(self) self.capture=nil end)
    end
    menu:SetScript("OnUpdate",function(self)
        if not A.Current(self.capture) or not A.Ready(self.capture) then self:Hide() end
    end)
end
function V.AnimationMenu(anchor)
    local c=A.Capture();local list=P.AnimationList(c)
    if not list or P.Reason(c,"animation") then return end
    local choices={}
    for _,id in ipairs(list) do choices[#choices+1]={id,P.AnimationText(id)..(id~=0 and (" ("..id..")") or "")} end
    appearanceChoices(anchor,c,"Animation",420,choices,function() return c.members[1].record.animation end,P.Animation)
end
-- The Inspector's look, for the windows beside it (FurnishWindow.lua).
V.Kit={text=text,wrapped=wrapped,labelFont=labelFont,setFont=setFont,glyph=glyph,setGlyph=setGlyph,place=place,section=section,
    well=roundedWell,button=button,allowed=allowed,gold=gold,blue=blue,muted=muted,inset=inset}
local function outsideClick(menu)
    local style=EpsilonGameobjectCatalogue and EpsilonGameobjectCatalogue.Cat.Style
    if style then style.AdoptMenu(menu) end
end
local function anchorMenu(menu,anchor,right)
    if not E.BarMenus.Toggle(menu,anchor) then return end
    menu:ClearAllPoints()
    if right then menu:SetPoint("TOPRIGHT",I.frame,"TOPRIGHT",-10,-31)
    else menu:SetPoint("TOPLEFT",anchor,"BOTTOMLEFT",0,-3) end
    if menu.Pointer then menu.Pointer:Hide() end
    if EpsilonGameobjectCatalogue then EpsilonGameobjectCatalogue.Cat.Style.AdoptMenu(menu,anchor) end
end
local function catalogueStyle()
    local catalogue=_G.EpsilonGameobjectCatalogue;local style=catalogue and catalogue.Cat and catalogue.Cat.Style
    return style and type(style.Submenu)=="function" and style or nil
end
local function closeMenus() E.BarMenus.Close();local style=catalogueStyle();if style then style.CloseMenu() end end
-- "Assign to collection": the Catalogue's own submenu (checkbox rows) beside the Inspector menu.
-- One builder for every open, so hovering the row again keeps the open submenu.
local function collectionMenu(_,_,_,emit)
    local c=V.more and V.more.capture;if not c then return end
    local rows=A.CollectionRows(c)
    emit({text="New collection...",notCheckable=true,catalogueGlyph="plus",
        tooltipTitle="New collection",tooltipText=c.multiple and "Name a new collection that holds these objects."
            or "Name a new collection that holds this object.",
        func=function()
            closeMenus()
            E.BarMenus.Prompt("New collection","Name the new Catalogue collection. "..(c.multiple and "These objects join it." or "This object joins it."),"",
                function(name) return A.NewCollection(name,c) end,{acceptText="Create"})
        end})
    if #rows==0 then emit({text="No personal collections yet",notCheckable=true,disabled=true}) end
    for _,row in ipairs(rows) do
        local partial=row.count>0 and row.count<row.total
        emit({text=string.rep("   ",row.depth)..clean(row.name)..(partial and (" |cff8c8270("..row.count.." of "..row.total..")|r") or ""),
            isNotRadio=true,checked=row.checked,tooltipTitle=row.path,
            tooltipText=(row.checked and "Removes " or "Adds ")..(c.multiple and "these objects " or "this object ")
                ..(row.checked and "from" or "to").." this collection.",
            func=function() closeMenus();A.AssignCollection(row.id,c) end})
    end
end
-- Edit Mode's radio art on the Catalogue menu's mark, at the art's own size.
local function radioMark(texture,on)
    if not E.LayoutsArt then return false end
    texture:SetSize(12,12);E.LayoutsArt.Set(texture,on and "radio-selected" or "radio-default");return true
end
-- "Visibility": radio rows for the shared value. Closing first keeps the Custom prompt open.
local function visibilityMenu(_,_,_,emit)
    local c=V.more and V.more.capture;if not c then return end
    for _,entry in ipairs(P.VisibilityEntries(c)) do
        emit({text=entry.text,checked=entry.checked,paintCheck=radioMark,
            func=function() closeMenus();P.ChooseVisibility(entry.value,c) end})
    end
end
-- "Add groups to selection": all of them, or one, with each group's count as read so far.
local function addGroupsMenu(_,_,_,emit)
    local c=V.more and V.more.capture;if not c then return end
    local groups,ids,open=A.AddGroupChoices(c),{},false
    for i,g in ipairs(groups) do ids[i]=g.id;open=open or not g.whole end
    emit({text="All groups ("..#ids..")",notCheckable=true,disabled=not open,tooltipTitle="All groups",
        tooltipText="Adds every member of these groups to the selection. What you have selected stays selected.",
        func=function() closeMenus();A.AddGroups(ids,c) end})
    for _,g in ipairs(groups) do
        local count=g.whole and "all selected" or (g.here..(g.total and (" of "..g.total) or "").." here")
        emit({text="Group "..g.id.." |cff8c8270("..count..")|r",notCheckable=true,disabled=g.whole,tooltipTitle="Group "..g.id,
            tooltipText="Adds every member of Group "..g.id.." to the selection. What you have selected stays selected.",
            func=function() closeMenus();A.AddGroups({g.id},c) end})
    end
end
local submenus={collection=collectionMenu,visibility=visibilityMenu,addGroups=addGroupsMenu}
local function openSubmenu(menu,row)
    local style=catalogueStyle();if not style then return end
    local build=row.item and not row.item.reason and submenus[row.item.submenu]
    if build then menu.submenu=style.Submenu(menu,row,build) else style.CloseSubmenus(menu) end
end
-- A group read arrived while the menu is open: the row's state, and its submenu at the same scroll.
local function refreshAddGroups(menu,c)
    for _,r in ipairs(menu.rows) do
        if r:IsShown() and r.item and r.item.id=="addGroups" then
            r.item.reason=A.AddGroupsReason(c);r:SetEnabled(not r.item.reason)
            local style,child=catalogueStyle(),menu.submenu
            if style and child and child:IsShown() and child.menuAnchor==r then
                local offset=child.Scroll:GetVerticalScroll()
                style.CloseSubmenus(menu);openSubmenu(menu,r)
                local reopened=menu.submenu
                if not r.item.reason and reopened and reopened.Scroll then reopened.Scroll:SetVerticalScroll(offset) end
            end
            return
        end
    end
end
-- What a row keeps clear at its right edge: a binding or state, or the chevron and any value.
local function rowTail(r,item)
    if not item.submenu then return r.key:GetStringWidth() end
    return 19+(item.detail and r.key:GetStringWidth()+10 or 0)
end
function V.More(anchor)
    local c=A.Capture();if not c then return end
    local rows=A.More(c)
    local menu=V.more
    if not menu then
        menu=E.BarMenus.Popup("EpsilonEditModeInspectorMore",196,80,nil,{context=true});V.more=menu;menu.Close:Hide();menu.rows={};outsideClick(menu)
        menu:SetScript("OnUpdate",function(self) if not A.Current(self.capture) then self:Hide() end end)
        -- A closed menu keeps no capture (a multi-selection's names every member).
        menu:HookScript("OnHide",function(self) self.capture=nil end)
    end
    menu.capture=c;menu:SetWidth(c.isGroup and 206 or 196)
    for _,r in ipairs(menu.rows) do r:Hide();if r.rule then r.rule:Hide() end end
    local y=5;local need=menu:GetWidth()
    for i,item in ipairs(rows) do
        local r=menu.rows[i]
        if not r then
            r=Chips.Button(menu,"",5,0,186,function(self)
                if self.item and self.item.submenu then openSubmenu(menu,self)
                elseif self.item and not self.item.reason then
                    local capture=menu.capture;E.BarMenus.Close();A.Run(self.item.id,capture)
                end
            end,{height=22,kind="row",fontSize=11,padding=25})
            labelFont(r.Label,11);r.Icon=glyph(r,"object",13,5)
            r.key=text(r,"",0,0,10);r.key:ClearAllPoints();r.key:SetPoint("RIGHT",-5,0);r.key:SetJustifyH("RIGHT")
            -- A submenu row: the Catalogue's gold chevron, and its open-row wash while the submenu shows.
            local style=catalogueStyle()
            r.Arrow=r:CreateTexture(nil,"ARTWORK");r.Arrow:SetSize(12,12);r.Arrow:SetPoint("RIGHT",-7,0);r.Arrow:Hide()
            if style then
                style.Glyph(r.Arrow,"chevron");r.Arrow:SetVertexColor(unpack(gold))
                r.OpenArt=style.PaintSlices(style.Slices(r,"BACKGROUND",2),EpsilonGameobjectCatalogue.MEDIA.."catalogue/row-highlight.tga",4,128,128,22,32)
                style.ShowSlices(r.OpenArt,false)
            end
            r:HookScript("OnEnter",function(self) if self.item and not self.item.rule then openSubmenu(menu,self) end end)
            r.rule=r:CreateTexture(nil,"BORDER");r.rule:SetColorTexture(.84,.7,.38,.22);r.rule:SetHeight(1)
            r.rule:SetPoint("LEFT",4,0);r.rule:SetPoint("RIGHT",-4,0)
            r:SetMotionScriptsWhileDisabled(true)
            Skin.Tooltip(r,function() return r.item and r.item.label or "" end,function()
                return r.item and (r.item.reason or (r.item.id=="collision" and "Toggle collision. A mixed selection turns collision off for all.")
                    or (r.item.id=="visibility" and P.VisibilityHelp) or r.item.help) or ""
            end)
            menu.rows[i]=r
        end
        r.item=item;place(r,5,y);r:SetWidth(menu:GetWidth()-10);r:Show()
        r:SetHeight(item.rule and 7 or 22);r.rule:SetShown(item.rule==true)
        r.Icon:SetShown(not item.rule);r.Label:SetShown(not item.rule);r.key:SetShown(not item.rule and (not item.submenu or item.detail~=nil))
        if item.checked~=nil then
            if not r.Check then
                r.Check=CreateFrame("Frame",nil,r);r.Check:SetSize(12,12);r.Check:SetPoint("LEFT",5,0)
                Chips.Surface(r.Check,"checkbox");r.Check.SetSelected=Chips.SetSelected
            end
            r.Check:Show();r.Check:SetSelected(item.checked);r.Icon:Hide()
        elseif r.Check then r.Check:Hide() end
        r.Arrow:SetShown(item.submenu~=nil and r.OpenArt~=nil)
        for _,t in ipairs(r.layoutsSurface) do t:SetShown(not item.rule) end
        r:EnableMouse(not item.rule);r:SetEnabled(not item.reason and not item.rule)
        if not item.rule then
            r:SetText(item.label);setGlyph(r.Icon,item.glyph)
            r.Icon:SetVertexColor(unpack(item.id=="delete" and {1,.56,.50} or gold))
            r.Label:SetTextColor(unpack(item.id=="delete" and {1,.56,.50} or {.937,.898,.812}))
            r.key:ClearAllPoints();r.key:SetPoint("RIGHT",item.submenu and -21 or -5,0)
            r.key:SetText(item.detail or item.mixed and "Mixed" or item.checked~=nil and (item.checked and "On" or "Off") or item.binding and E.DockState.Key(item.binding) or "")
            r.Label:ClearAllPoints();r.Label:SetPoint("LEFT",25,0);r.Label:SetWidth(0)
            -- A long binding widens the menu; the menu hangs from its right edge.
            local tail=rowTail(r,item)
            need=math.max(need,10+30+r.Label:GetStringWidth()+1+tail+(tail>0 and not item.submenu and 8 or 0))
        end
        y=y+r:GetHeight()
    end
    menu:SetWidth(math.ceil(need))
    for i,item in ipairs(rows) do
        local r=menu.rows[i];r:SetWidth(menu:GetWidth()-10)
        if not item.rule then
            r.Label:SetWidth(math.max(1,r:GetWidth()-30-rowTail(r,item)))
        end
    end
    menu:SetHeight(y+5);anchorMenu(menu,anchor,true)
    A.ReadAddGroups(c,function() return menu.capture==c and menu:IsShown() end,function() refreshAddGroups(menu,c) end)
end
-- At most this many groups show at once; the rest scroll, so a selection across many saved groups
-- never leaves a group below the screen. Only the rows on screen exist, bound to the scroll position.
V.WhichRows=16
local WhichRow,WhichGutter=22,18
function V.Which(anchor,add)
    local c=A.Capture();if not c then return end
    local groups,ungrouped=A.Groups(c)
    if #groups==1 then return add and A.Add(groups[1].id,c) or A.SelectGroup(groups[1].id,c) end
    local menu=V.which
    if not menu then
        menu=E.BarMenus.Popup("EpsilonEditModeWhichGroup",218,80,nil,{context=true});V.which=menu;menu.Close:Hide();menu.rows={};outsideClick(menu)
        menu.Title=text(menu,"",10,-10,11,198,{1,.82,0})
        if EpsilonGameobjectCatalogue then EpsilonGameobjectCatalogue.Cat.Style.MenuRule(menu,27) end
        menu:SetScript("OnUpdate",function(self) if not A.Current(self.capture) then self:Hide() end end)
        menu.Scroll=CreateFrame("ScrollFrame",nil,menu);menu.Scroll:SetPoint("TOPLEFT",5,-29)
        menu.List=CreateFrame("Frame",nil,menu.Scroll);menu.Scroll:SetScrollChild(menu.List)
        Skin.ScrollFrame(menu.Scroll,menu.List,{step=WhichRow})
        menu.Scroll:HookScript("OnVerticalScroll",function() if menu.Bind then menu.Bind() end end)
        -- A closed menu keeps no capture or groups (each group lists its selected members).
        menu:HookScript("OnHide",function(self)
            self.capture,self.groups=nil,nil
            for _,row in ipairs(self.rows) do row.group=nil end
        end)
    end
    menu.capture=c;menu.Title:SetText(add and ("Add the "..#ungrouped.." ungrouped to") or "Select group")
    for _,r in ipairs(menu.rows) do r:Hide() end
    -- One row more than fit: part-way through a scroll, a row shows at each end.
    menu.groups,menu.rowsVisible=groups,math.min(#groups,V.WhichRows)
    menu.rowsShown=math.min(#groups,menu.rowsVisible+1)
    for i=1,menu.rowsShown do
        local row=menu.rows[i]
        if not row then
            row=Chips.Button(menu.List,"",0,0,208,function(self)
                if not self.group or not A.Current(menu.capture) then return end
                local capture,group=menu.capture,self.group;E.BarMenus.Close()
                if menu.add then A.Add(group.id,capture) else A.SelectGroup(group.id,capture) end
            end,{height=22,kind="row",fontSize=11,padding=25})
            labelFont(row.Label,11);row.Icon=glyph(row,"group",13,5);row.Icon:SetVertexColor(.25,.65,1)
            row.Label:SetTextColor(unpack(blue))
            row.Label:ClearAllPoints();row.Label:SetPoint("LEFT",25,0)
            row.count=text(row,"",0,0,10);row.count:ClearAllPoints();row.count:SetPoint("RIGHT",-5,0);row.count:SetJustifyH("RIGHT")
            for _,t in ipairs(row.layoutsSurface) do t:SetVertexColor(.25,.65,1) end
            menu.rows[i]=row
        end
    end
    -- Row i shows the group at the scroll offset plus i, with its count as read so far.
    function menu.Bind()
        if not menu.groups then return end
        local first=math.floor((tonumber((menu.Scroll:GetVerticalScroll())) or 0)/WhichRow)
        for i=1,menu.rowsShown do
            local row,g=menu.rows[i],menu.groups[first+i]
            row.group=g;row:SetShown(g~=nil)
            if g then
                place(row,0,(first+i-1)*WhichRow);row:SetText("Group "..g.id)
                local total=A.GroupTotal(g.id,menu.capture,g.members)
                row.count:SetText(#g.members..(total and (" of "..total.." here") or " here"))
            end
        end
        -- The menu grows to its longest group and count, beside the bar when one shows. It keeps
        -- that width while open.
        local gutter=#menu.groups>menu.rowsVisible and WhichGutter or 0
        local need=menu.fitWidth
        for i=1,menu.rowsShown do
            local row=menu.rows[i]
            if row.group then
                row.Label:SetWidth(0)
                need=math.max(need,10+25+row.Label:GetStringWidth()+1+8+row.count:GetStringWidth()+5+gutter)
                row.Label:SetWidth(row.Label:GetStringWidth()+1)
            end
        end
        menu.fitWidth=math.ceil(need);menu:SetWidth(menu.fitWidth)
        menu.Title:SetWidth(menu.fitWidth-20);menu.Scroll:SetWidth(menu.fitWidth-10);menu.List:SetWidth(menu.fitWidth-10)
        for i=1,menu.rowsShown do menu.rows[i]:SetWidth(menu.fitWidth-10-gutter) end
    end
    menu.fitWidth=218
    menu.Scroll:SetHeight(menu.rowsVisible*WhichRow);menu.List:SetHeight(#groups*WhichRow)
    menu.Scroll:EnableMouseWheel(#groups>menu.rowsVisible)
    menu.Scroll:SetVerticalScroll(0);menu.Scroll:RefreshScroll()
    menu.Bind()
    menu.add=add;menu:SetHeight(34+menu.rowsVisible*WhichRow+5);anchorMenu(menu,anchor)
    local nextGroup=1
    local function readNext()
        if menu.capture~=c or not menu:IsShown() or not A.Current(c) then return end
        local index=nextGroup;local g=groups[index];if not g then return end
        nextGroup=index+1
        -- A group's summary gives its total; only a small group is read whole (A.CountGroup).
        A.CountGroup(g.id,g.members,c,function()
            if menu.capture==c then menu.Bind();readNext() end
        end)
    end
    readNext()
end
-- The Select group key does what the Select group buttons do: it selects the selected object's
-- group, or the one group among the selected objects. Objects from several groups open the
-- button's choice of group, so for those the Inspector must be showing.
function V.SelectGroupKey()
    local c=A.GroupKeyCapture();if not c then return end
    local groups=A.Groups(c)
    if #groups==1 then return A.SelectGroup(groups[1].id,c) end
    local v=I.frame and I.frame.layoutsView
    if v and v.Select:IsVisible() then return V.Which(v.Select,false) end
    if E.Feedback then
        E.Feedback.Warning(("The selected objects are in %d groups. Choose one with Select group in the Inspector."):format(#groups))
    end
end
local function distance(r)
    if not r then return "" end
    local x,y,z=UnitPosition("player")
    if not x or not r.x or not r.y or not r.z then return "" end
    return math.floor(math.sqrt((x-r.x)^2+(y-r.y)^2+(z-r.z)^2)+.5).." yd"
end
-- A selected member listed before every record is read (no action capture yet) is selected
-- or left out by its roster entry; otherwise a row acts on its exact record.
local function makeRow(v,i)
    local row=CreateFrame("Frame",nil,v.list);row:SetSize(260,22)
    row.only=Chips.Button(row,"",0,0,260,function()
        if row.record and v.capture then A.SelectMember(row.record,v.capture,false)
        elseif row.member then I.SelectMember(row.member,"set") end
    end,{height=22,kind="row",fontSize=10.5,padding=24})
    function row.only:RefreshSurface()
        local cap=4
        if not self.inspectorRowSurfaceReady then
            for i,t in ipairs(self.layoutsSurface) do
                t:ClearAllPoints();t:SetHeight(22);SheetTexture(t,E.MEDIA.."layouts/inspector-row-hover.tga")
                if i==1 then t:SetPoint("LEFT");t:SetWidth(cap);SheetCoord(t,0,cap/128,0,22/32)
                elseif i==3 then t:SetPoint("RIGHT");t:SetWidth(cap);SheetCoord(t,1-cap/128,1,0,22/32)
                else t:SetPoint("LEFT",cap,0);t:SetPoint("RIGHT",-cap,0);SheetCoord(t,cap/128,1-cap/128,0,22/32) end
            end
            self.inspectorRowSurfaceReady=true
        end
        local alpha=self.layoutsHover and 1 or 0
        if self.inspectorRowAlpha==alpha then return end
        self.inspectorRowAlpha=alpha
        for _,t in ipairs(self.layoutsSurface) do t:SetAlpha(alpha) end
    end
    labelFont(row.only.Label,10.5);row.icon=glyph(row.only,"object",13,4)
    row.distance=text(row.only,"",0,0,10,72);row.distance:ClearAllPoints();row.distance:SetPoint("RIGHT",-4,0);row.distance:SetJustifyH("RIGHT")
    row.crown=glyph(row.only,"crown",12,0)
    row.remove=button(row,"",18,function()
        if not v.capture then
            if row.member and not A.GroupId(row.record) then I.SelectMember(row.member,"remove") end
            return
        end
        if not row.record then return end
        if A.GroupId(row.record) then A.MemberAction("GroupRemove",row.record,v.capture)
        else A.SelectMember(row.record,v.capture,true) end
    end)
    row.remove:SetSize(18,18);row.remove.inspectorIcon=true;row.remove:RefreshSurface();row.remove:ClearAllPoints();row.remove:SetPoint("RIGHT",-4,0);glyph(row.remove,"minus",12,3):SetVertexColor(unpack(gold))
    row.remove:SetFrameLevel(row.only:GetFrameLevel()+1)
    row.promote=button(row,"",18,function() A.MemberAction("GroupPromote",row.record,v.capture) end)
    row.promote:SetSize(18,18);row.promote.inspectorIcon=true;row.promote:RefreshSurface();row.promote:ClearAllPoints();row.promote:SetPoint("RIGHT",-27,0)
    row.promote:SetFrameLevel(row.only:GetFrameLevel()+1)
    glyph(row.promote,"crown",12,3)
    Skin.Tooltip(row.remove,function() return A.GroupId(row.record) and "Remove from the group" or "Leave it out of the selection" end,
        function() return row.remove.reason or (A.GroupId(row.record) and "Remove this object from its group. This does not delete the object." or "This does not delete the object.") end)
    Skin.Tooltip(row.promote,"Make leader",function() return row.promote.reason or "" end)
    Skin.Tooltip(row.only,function() return clean(E.ObjectRecords.Name(row.record,row.member and row.member.name)) end,"Select only this object.",function()
        return not row.header and not (row.remove:IsShown() and MouseIsOver(row.remove))
            and not (row.promote:IsShown() and MouseIsOver(row.promote))
    end)
    function row:RefreshHover()
        local over=not not (MouseIsOver(self) and not self.header)
        local group=not not (v.capture and v.capture.isGroup)
        local leader=self.record and A.GroupId(self.record)==self.record.spawn
        local actions=not not (over and not leader)
        local promote=actions and group
        local width,detail,crown=self:GetWidth(),self.distance:GetText(),self.crown:IsShown()
        if self.hoverReady and self.hoverOver==over and self.hoverActions==actions and
            self.hoverGroup==group and self.hoverWidth==width and self.hoverDetail==detail and
            self.hoverCrown==crown and self.hoverIndent==self.indent and self.only.layoutsHover==over and
            self.remove:IsShown()==actions and self.promote:IsShown()==promote and self.distance:IsShown() then return end
        self.hoverReady,self.hoverOver,self.hoverActions,self.hoverGroup=true,over,actions,group
        self.hoverWidth,self.hoverDetail,self.hoverCrown,self.hoverIndent=width,detail,crown,self.indent
        self.remove:SetShown(actions);self.promote:SetShown(promote)
        self.distance:Show()
        -- Reserve only the actual tail, keeping long model names and the crown
        -- clear of distances, hover actions and the housing scrollbar.
        local tail=4+(actions and (group and 46 or 23) or 0)
        self.distance:ClearAllPoints();self.distance:SetPoint("RIGHT",-tail,0)
        self.distance:SetWidth(0);local detailWidth=self.distance:GetStringWidth();self.distance:SetWidth(detailWidth)
        self.crown:ClearAllPoints();self.crown:SetPoint("RIGHT",self.distance,"LEFT",-5,0)
        local left=self.indent and 34 or 22
        self.only.Label:ClearAllPoints();self.only.Label:SetPoint("LEFT",left,0)
        self.only.Label:SetWidth(math.max(1,self:GetWidth()-left-tail-detailWidth-5-(self.crown:IsShown() and 17 or 0)))
        self.only.layoutsHover=over;self.only:RefreshSurface()
    end
    row:SetScript("OnUpdate",row.RefreshHover)
    v.rows[i]=row;return row
end
-- Every member is listed, but only the rows on screen exist: a pool of row frames is bound to
-- the nodes under the scroll position, so thousands of members cost what a few do.
local RowHeight=22
-- The selection's nodes, one per member, grouped by saved group. Members still being read are
-- listed by name and fill in as they resolve. Built once per member list (an idle refresh
-- reuses it); distances and group totals are read only for the rows on screen. A member's node
-- lasts while a member list's nodes (v.selectionMemo, v.nodes) hold it. Nodes are read-only.
-- Each node names its member, so under Lua 5.1 a weak key alone would never let either go: the
-- values are weak too, and the lists on screen keep the nodes they show.
local memberNodes=setmetatable({},{__mode="kv"})
local function memberNode(m,id)
    local node=memberNodes[m]
    if not node then
        if id then node={member=m,record=m.record,name=m.record.name,indent=true,leader=m.record.spawn==id}
        else node={member=m,record=m.record,name=m.record and m.record.name or m.name} end
        memberNodes[m]=node
    end
    return node
end
local function selectionNodes(v,members)
    local memo=v.selectionMemo
    if memo and memo.members==members then return memo end
    local groups,by,ungrouped={},{},{}
    for _,m in ipairs(members) do
        local id=A.GroupId(m.record)
        if id then
            local g=by[id]
            if not g then g={id=id,members={}};groups[#groups+1]=g;by[id]=g end
            g.members[#g.members+1]=m
        else ungrouped[#ungrouped+1]=m end
    end
    local nodes,parts={},{}
    for _,g in ipairs(groups) do
        nodes[#nodes+1]={header=true,group=g.id,name="Group "..g.id,count=#g.members}
        parts[#parts+1]=#g.members.." in Group "..g.id
        for _,m in ipairs(g.members) do nodes[#nodes+1]=memberNode(m,g.id) end
    end
    if #groups>0 and #ungrouped>0 then nodes[#nodes+1]={header=true,name="In no group",right=tostring(#ungrouped)} end
    for _,m in ipairs(ungrouped) do nodes[#nodes+1]=memberNode(m) end
    if #ungrouped>0 then parts[#parts+1]=#ungrouped.." in no group" end
    memo={members=members,nodes=nodes,groups=#groups,ungrouped=#ungrouped,
        summary=#groups==0 and (#members.." objects · none in a group") or table.concat(parts," · ")}
    v.selectionMemo=memo
    return memo
end
-- A saved group's member nodes, built once per group read.
local function groupNodes(v,records,leader)
    local memo=v.groupMemo
    if memo and memo.records==records and memo.count==#records and memo.leader==leader then return memo.nodes end
    local nodes={}
    for i,member in ipairs(records) do
        nodes[i]={record=member,name=member.name,leader=member.spawn==leader,right=member.spawn==leader and "leader" or nil}
    end
    v.groupMemo={records=records,count=#records,leader=leader,nodes=nodes}
    return nodes
end
function V.BindRows(v)
    local nodes,s=v.nodes,v.listState
    if not nodes or not s then return end
    local offset=math.max(0,tonumber((v.scroll:GetVerticalScroll())) or 0)
    local first=math.floor(offset/RowHeight)+1
    local pool=math.ceil((v.listHeight or 0)/RowHeight)+1
    local shown=0
    for k=1,pool do
        local index=first+k-1;local node=nodes[index]
        if not node then break end
        shown=k
        local row=v.rows[k] or makeRow(v,k);row:Show();place(row,0,(index-1)*RowHeight)
        row.record=node.record;row.member=node.member;row.header=node.header;row.indent=node.indent
        row:SetWidth(v.rowWidth);row.only:SetWidth(v.rowWidth)
        row.only:SetEnabled(not node.header and not s.busy);row.only:SetAlpha(1)
        row.only:SetText(clean(node.header and node.name or E.ObjectRecords.Name(node.record,node.name)));row.only.Label:SetTextColor(unpack(node.header and node.group and blue or node.header and muted or {.937,.898,.812}))
        row.icon:ClearAllPoints();row.icon:SetPoint("LEFT",node.indent and 16 or 4,0)
        setGlyph(row.icon,node.group and "group" or "object");row.icon:SetShown(not node.header or node.group~=nil)
        row.icon:SetVertexColor(unpack(node.group and {.157,.545,.929} or {.788,.725,.561}))
        local right=node.right
        if node.count then
            local known=A.KnownCount and A.KnownCount(node.group,v.capture)
            right=node.count..(known and (" of "..known) or " here")
        elseif not right and node.record then right=distance(node.record)
        elseif not right and node.member then
            local yards=I.Distance(node.member);right=yards and (math.floor(yards+.5).." yd") or ""
        end
        row.distance:SetText(right or "")
        row.crown:SetShown(node.leader==true)
        allowed(row.promote,s.promoteOk,s.promoteReason)
        local ok,reason=s.readyOk,s.readyReason
        if ok and A.GroupId(row.record) then
            ok,reason=s.removeOk,s.removeReason
            if A.GroupId(row.record)==row.record.spawn then ok=false;reason=A.LeaderReason end
        elseif not v.capture and node.member and not A.GroupId(row.record) then
            -- Leaving the selection needs only the roster entry, not the member's record.
            ok=s.leave and node.member.guid~=nil;reason=not ok and reason or nil
        end
        allowed(row.remove,ok,reason)
        row:RefreshHover()
    end
    -- A row off the end of the list lets go of what it showed.
    for i=shown+1,#v.rows do local row=v.rows[i];row:Hide();row.record,row.member=nil,nil end
end
-- The member list is no longer shown: its rows and nodes let go of the records they named. The
-- memos go too unless the selection still has that kind of list (keep says which to keep).
local function dropList(v,keepGroup,keepSelection)
    if not keepGroup then v.groupMemo=nil end
    if not keepSelection then v.selectionMemo=nil end
    v.nodes=nil
    for _,row in ipairs(v.rows or {}) do row:Hide();row.record,row.member=nil,nil end
end
V.DropList=dropList
function V.List(v,nodes,height,c,state)
    v.capture=c;v.nodes=nodes;v.listHeight=height
    Chips.SetShown(v.well,true);v.well:SetHeight(height);v.well:Paint();v.scroll:SetHeight(height)
    v.rowWidth=bodyWidth-(#nodes*RowHeight>height and 18 or 0)
    v.list:SetWidth(v.rowWidth);v.list:SetHeight(math.max(1,#nodes*RowHeight))
    -- These answers are the same for every row; A.Ready walks every member, so ask once per list.
    local s=v.listState or {};v.listState=s
    s.busy=(state or E.DockState.Snapshot()).busy
    s.promoteOk,s.promoteReason=A.Allowed("GroupPromote")
    s.readyOk,s.readyReason=A.Ready(c)
    s.removeOk,s.removeReason=nil,nil
    if s.readyOk then s.removeOk,s.removeReason=A.Allowed("GroupRemove") end
    s.leave=not s.busy and not InCombatLockdown()
    v.scroll:RefreshScroll()
    V.BindRows(v)
end
V.LeaveHelp="Takes the selected objects out of their groups. This does not delete them."
V.LeaveLeadersHelp=V.LeaveHelp.." Group leaders stay in their groups."
function V.Ensure(f)
    if f.layoutsView then return f.layoutsView end
    local v=CreateFrame("Frame",nil,f);v:SetAllPoints();v:SetFrameLevel(f:GetFrameLevel()+1);f.layoutsView=v
    v.Chrome=Skin.RoundedWindow(v)
    v.Title=text(v,"",31,-8.5,13,210,{1,.82,0});v.Title:SetHeight(16)
    v.header=v:CreateTexture(nil,"BACKGROUND",nil,3);v.header:SetPoint("TOPLEFT",1,-1);v.header:SetSize(298,32)
    SheetTexture(v.header,E.MEDIA.."layouts/inspector-header.tga");SheetCoord(v.header,0,298/512,0,1)
    v.rule=v:CreateTexture(nil,"BORDER");v.rule:SetColorTexture(.84,.70,.38,.22);v.rule:SetHeight(1)
    v.rule:SetPoint("TOPLEFT",2,-32);v.rule:SetPoint("TOPRIGHT",-2,-32)
    v.Icon=glyph(v,"object",14,10);v.Icon:ClearAllPoints();v.Icon:SetPoint("TOPLEFT",10,-10);v.Icon:SetVertexColor(unpack(gold))
    v.More=button(v,"",19,function(self) V.More(self) end);v.More:SetSize(19,19);place(v.More,247,7)
    v.More.inspectorIcon=true;v.More:RefreshSurface();v.More:SetFrameLevel(f:GetFrameLevel()+4);glyph(v.More,"more",14,2.5)
    v.Close=Skin.Close(v,function() E.GroupEditing.RunLiteSelection("deselect") end)
    v.Close:ClearAllPoints();v.Close:SetPoint("TOPRIGHT",-1.5,0);v.Close:SetFrameLevel(f:GetFrameLevel()+4)
    v.Note=text(v,"",inset,-41,10.5,bodyWidth);v.Summary=text(v,"",inset,0,10.5,bodyWidth);v.Summary:SetWordWrap(true)
    v.Heading=section(v,"");v.TransformHeading=section(v,"TRANSFORM");v.AppearanceHeading=section(v,"APPEARANCE")
    v.Card=roundedWell(v,bodyWidth,71,{.157,.545,.929,.07},true)
    v.CardName=text(v.Card,"",30,-8,12,238,blue);glyph(v.Card,"group",15,9,18):SetVertexColor(.25,.65,1)
    v.CardNote=text(v.Card,"",30,-26,10,238);v.CardNote:SetJustifyV("TOP")
    v.Select=button(v,"Select group",87,function(self) V.Which(self,false) end,true)
    v.Add=button(v,"Add to group",91,function(self) V.Which(self,true) end)
    v.Make=button(v,"Make a group",12,function() I.MakeGroup() end,true);v.Make:FitLabel()
    Skin.Tooltip(v.Make,"Make a group",I.GroupHelp)
    Skin.Tooltip(v.Add,"Add to group",function() return v.Add.reason or "Add the selected ungrouped objects." end)
    v.Leave=button(v,"Remove from group",12,function() if v.capture then A.RemoveFromGroups(v.capture) end end);v.Leave:FitLabel()
    Skin.Tooltip(v.Leave,"Remove from group",function() return v.Leave.reason or v.Leave.help end)
    Skin.Tooltip(v.Select,E.DockState.KeyedTitle("Select group","selectGroup"),function() return v.Select.reason or "Select every loaded member of the group." end)
    v.CardSelect=button(v.Card,"Select group",74,function() local c=A.Capture();if c then A.SelectGroup(v.cardGroup,c) end end,true)
    v.Promote=button(v.Card,"Make leader",74,function() if v.capture then A.MemberAction("GroupPromote",v.capture.members[1].record,v.capture) end end)
    v.Remove=button(v.Card,"Remove",52,function() if v.capture then A.MemberAction("GroupRemove",v.capture.members[1].record,v.capture) end end)
    v.CardSelect:FitLabel();v.Promote:FitLabel();v.Remove:FitLabel()
    place(v.CardSelect,9,44);place(v.Promote,13+v.CardSelect:GetWidth(),44);place(v.Remove,17+v.CardSelect:GetWidth()+v.Promote:GetWidth(),44)
    Skin.Tooltip(v.CardSelect,E.DockState.KeyedTitle("Select group","selectGroup"),function() return v.CardSelect.reason or "Select every loaded member of this group." end)
    Skin.Tooltip(v.Promote,"Make leader",function() return v.Promote.reason or "" end)
    Skin.Tooltip(v.Remove,"Remove",function() return v.Remove.reason or "Remove this object from its group." end)
    v.well=roundedWell(v,bodyWidth,88,{0,0,0,.45},false)
    v.scroll=CreateFrame("ScrollFrame",nil,v.well);v.scroll:SetPoint("TOPLEFT");v.scroll:SetWidth(bodyWidth)
    v.list=CreateFrame("Frame",nil,v.scroll);v.list:SetSize(bodyWidth,88);v.scroll:SetScrollChild(v.list)
    Skin.ScrollFrame(v.scroll,v.list,{step=RowHeight});v.rows={}
    v.scroll:HookScript("OnVerticalScroll",function() V.BindRows(v) end)
    v.Transform=CreateFrame("Frame",nil,v);v.Transform:SetSize(bodyWidth,88);v.fields={};v.resets={};v.labels={}
    local fieldWidth=(bodyWidth-50-18-16)/3
    for i,axis in ipairs({"X","Y","Z"}) do local label=text(v.Transform,axis,54+(i-1)*(fieldWidth+4),0,10,fieldWidth,gold);label:SetHeight(13);label:SetJustifyH("CENTER") end
    for row,kind in ipairs({"position","rotation","scale"}) do
        local y=17+(row-1)*25
        v.labels[row]=text(v.Transform,kind:gsub("^%l",string.upper),0,-y-3.5,11,53,{.937,.898,.812})
        for i,axis in ipairs({"x","y","z"}) do if kind~="scale" or i==1 then
            local key=kind=="scale" and "scale" or (kind=="rotation" and "r" or "")..axis
            local field=Skin.Field(v.Transform,nil,54+(i-1)*(fieldWidth+4),-y,fieldWidth,function()
                local values=v.refreshValues
                if values then return values.pose[key],values.pending[key] end
                return I.Value(key)
            end,function(value,c) if c then A.Transform(kind,i,value,c) end end,{height=21,capture=A.Capture,previewColor=I.PreviewColor,mixedColor=muted})
            Skin.PlainField(field,{fontSize=10.5,inset=5});field:SetJustifyH("RIGHT");field.transformKind=kind;setFont(field,10.5)
            for _,piece in ipairs(field.layoutsField) do piece:Hide() end
            field.inspectorArt=field:CreateTexture(nil,"BACKGROUND");field.inspectorArt:SetAllPoints()
            function field:RefreshPlainField()
                SheetTexture(self.inspectorArt,E.MEDIA.."layouts/inspector-"..(self:HasFocus() and "field-focus" or "field")..".tga")
                SheetCoord(self.inspectorArt,0,65/128,0,21/32);self.inspectorArt:SetAlpha(self:IsEnabled() and 1 or .45)
            end
            field:RefreshPlainField()
            field:SetScript("OnMouseDown",function(_,mouse) if mouse=="RightButton" then local c=A.Capture();if c then A.Transform(kind,i,nil,c,true) end end end)
            Skin.Tooltip(field,kind:gsub("^%l",string.upper).." "..axis:upper(),function()
                return v.fieldReason or "Enter applies to the captured selection. Right-click resets this axis. Escape cancels."
            end)
            v.fields[#v.fields+1]=field
        end end
        local reset=button(v.Transform,"",18,function() local c=A.Capture();if c then A.Transform(kind,nil,nil,c,true) end end)
        reset:SetSize(18,18);reset.inspectorIcon=true;reset:RefreshSurface();place(reset,bodyWidth-18,y+1.5);glyph(reset,"reset",12,3):SetVertexColor(unpack(gold));v.resets[row]=reset
    end
    v.Appearance=CreateFrame("Frame",nil,v);v.Appearance:SetSize(bodyWidth,22)
    v.Swatch=button(v.Appearance,"",22,function()
        if v.capture and v.capture.isGroup then A.GroupMembers(v.capture,function() E.DockCustomize.OpenSelection() end)
        elseif E.DockState.Snapshot().multiCount>1 then
            if not E.DockCustomize.OpenSelection() then E.Feedback.Info("Wait for every selected object to load and finish its edits, then try again.") end
        else E.DockState.Run("customize") end
    end)
    for _,t in ipairs(v.Swatch.layoutsSurface) do t:Hide() end
    v.Swatch.color=v.Swatch:CreateTexture(nil,"ARTWORK");v.Swatch.color:SetAllPoints()
    v.Swatch.color:SetTexture(E.MEDIA.."layouts/inspector-swatch-mask.tga");v.Swatch.color:SetTexCoord(0,22/32,0,22/32)
    v.Swatch.rim=v.Swatch:CreateTexture(nil,"OVERLAY");SheetTexture(v.Swatch.rim,E.MEDIA.."layouts/inspector-swatch-rim.tga")
    v.Swatch.rim:SetPoint("TOPLEFT",-1,1);v.Swatch.rim:SetSize(24,24);SheetCoord(v.Swatch.rim,0,24/32,0,24/32)
    v.Status=text(v.Appearance,"",30,-4,11,bodyWidth-30,{.937,.898,.812});v.Status:SetHeight(14)
    v.Animation=button(v.Appearance,"",140,V.AnimationMenu);place(v.Animation,bodyWidth-140,0);v.Animation:Hide()
    Skin.Tooltip(v.Animation,"Animation",function() return v.Animation.reason or v.Animation.fullText end)
    Skin.Tooltip(v.Swatch,"Appearance",function()
        if v.fieldReason then return v.fieldReason end
        local count=E.DockState.Snapshot().multiCount
        return count>1 and ("Tint, overlay or spell for all "..count.." selected objects. Values they do not share show as mixed and stay per object until you set them.")
            or "Tint, overlay or spell."
    end)
    -- A single WMO shows Furnish under the APPEARANCE heading, in the Appearance frame's place and
    -- without the swatch or status; Remove furnishing sits beside it while the WMO holds a set. The
    -- tooltip says what the WMO offers or holds.
    v.Furnish=button(v.Appearance,"Furnish",12,function()
        local info=v.furnishInfo
        if info and info.record and E.FurnishWmo then E.FurnishWmo.Open(info.record) end
    end)
    v.Furnish:SetHeight(24);v.Furnish.Icon=glyph(v.Furnish,"chair",14,7);v.Furnish.Icon:SetVertexColor(unpack(gold))
    Skin.Tooltip(v.Furnish,"Furnish WMO",function() return v.Furnish.reason or v.Furnish.summary or "" end)
    v.FurnishRemove=button(v,"Remove furnishing",12,function()
        local info=v.furnishInfo
        if info and info.record and E.FurnishWmo then E.FurnishWmo.RemoveFurnishing(info.record) end
    end)
    v.FurnishRemove.inspectorSurface="button-red";v.FurnishRemove:RefreshSurface();v.FurnishRemove:FitLabel()
    v.FurnishRemove.Label:SetTextColor(1,.561,.502)
    v:HookScript("OnHide",function()
        if V.more then V.more:Hide() end;if V.which then V.which:Hide() end
        if v.Animation.layoutsChoices then v.Animation.layoutsChoices:Hide() end
        -- A hidden Inspector shows no selection: it keeps none of its records or captures.
        dropList(v);v.capture,v.refreshValues=nil,nil
    end)
    return v
end
-- Lays out the Furnish button for info (FurnishWmo.Entry), or hides it. Its tooltip names the
-- placeable doodad sets, or the set the WMO holds.
function V.FurnishRow(v,info)
    local b=v.Furnish
    v.furnishInfo=info
    Chips.SetShown(b,info~=nil)
    if not info then return end
    b.inspectorSurface=info.open and "button-open" or nil
    b.Label:SetTextColor(unpack(info.open and {1,.847,.447} or {.937,.898,.812}))
    if b.furnishOpen~=info.open or not b.furnishFitted then
        b.furnishOpen,b.furnishFitted=info.open,true
        b.Label:ClearAllPoints();b.Label:SetPoint("LEFT",25,0);b.Label:SetWidth(0)
        local labelWidth=b.Label:GetStringWidth();b.Label:SetWidth(labelWidth+1)
        b:SetWidth(25+labelWidth+9)
        b:ClearAllPoints();b:SetPoint("LEFT",v.Appearance,"LEFT",0,0)
        b:RefreshSurface()
    end
    b.summary=info.held and ("Holds "..table.concat(info.held,", ")) or info.count and info.count>0
        and (info.count==1 and "1 doodad set" or (info.count.." doodad sets")) or nil
    local ready=info.count and info.count>0 and not info.reading and not info.busy and not info.reason
    b.reason=info.reason or (info.none and "This WMO has no doodad sets beyond the Default set it draws itself.") or nil
    Chips.SetEnabled(b,ready)
end
function V.Refresh(f,state)
    local v=V.Ensure(f);f.Title:Hide();v:Show();f:SetWidth(300);v:SetSize(300,f:GetHeight())
    for _,t in ipairs(f.optionsChrome or {}) do t:Hide() end
    f:DisableDrawLayer("BACKGROUND");f:DisableDrawLayer("BORDER")
    -- Refresh runs every 0.1 seconds: the shown state of the panels and the fields is written
    -- only when it changes.
    local carrying=state.placing or state.carrying or state.tool=="grab"
    local previous=v.capture;local c=A.Capture(state);v.capture=c
    local group=state.target and state.target.isGroup==true
    local multi=state.multiCount>1
    -- A group or multi-selection no longer shown leaves no records behind in the list's memos,
    -- nodes or rows (a saved group's is a whole roster).
    if carrying or not (multi or group) then
        if v.nodes or (not group and v.groupMemo) or (not multi and v.selectionMemo) then dropList(v,group,multi) end
    else
        if not group then v.groupMemo=nil end
        if not multi then v.selectionMemo=nil end
    end
    local r=state.record;local id=not group and not multi and A.GroupId(r)
    v.Title:ClearAllPoints();v.Title:SetPoint("TOPLEFT",group and 32 or 31,-8.5);v.Title:SetWidth(210);v.Title:SetJustifyH("LEFT");setFont(v.Title,13)
    v.Title:SetTextColor(unpack(group and blue or {1,.82,0}))
    local title=group and ("Group "..tostring(state.target.spawn or "")) or multi and (state.multiCount.." objects") or r and clean(E.ObjectRecords.Name(r)) or "Resolving selection..."
    if carrying then title=state.placing and "Placing" or "Carrying" end
    f.fullTitle=title
    if v.titleSource~=title or v.Title:GetText()~=v.shortTitle then
        v.Title:SetWidth(0);v.Title:SetText(title)
        local short=title
        while v.Title:GetStringWidth()>210 and #short>0 do
            local shortened,count=short:gsub("[%z\1-\127\194-\244][\128-\191]*$","")
            -- Malformed server/catalogue names must still make progress.
            short=count>0 and shortened or short:sub(1,-2)
            v.Title:SetText(short.."...")
        end
        v.titleSource,v.shortTitle=title,v.Title:GetText()
    end
    v.Title:SetWidth(210)
    setGlyph(v.Icon,group and "group" or "object");v.Icon:SetVertexColor(unpack(group and {.157,.545,.929} or gold))
    v.Icon:SetSize(group and 15 or 14,group and 15 or 14);v.Icon:ClearAllPoints();v.Icon:SetPoint("TOPLEFT",11,group and -9 or -9.5)
    v.rule:SetColorTexture(unpack(group and {.157,.545,.929,.35} or {.84,.70,.38,.22}))
    f.dragHandle:ClearAllPoints();f.dragHandle:SetPoint("TOPLEFT",6,-2);f.dragHandle:SetPoint("TOPRIGHT",-57,-2);f.dragHandle:SetHeight(28)
    v.More:SetShown(not carrying);v.Close:SetShown(not carrying);v.More:SetEnabled(c~=nil)
    local panels={v.Note,v.Summary,v.Heading,v.Card,v.Select,v.Add,v.Leave,v.Make,v.well,v.TransformHeading,v.Transform,v.AppearanceHeading,v.Appearance,v.FurnishRemove}
    -- Refresh runs every 0.1 seconds. Hiding a live section cancels native mouse
    -- presses and EditBox focus, even if it is shown again in the same refresh.
    -- Retire interactions only when the captured selection actually changes.
    if previous and not A.Current(previous,true) then for _,panel in ipairs(panels) do panel:Hide() end end
    local wanted={}
    local function show(panel) wanted[panel]=true;Chips.SetShown(panel,true) end
    local y=39
    if carrying then
        show(v.Note);v.Note:SetWordWrap(true);place(v.Note,10,y);v.Note:SetHeight(44)
        v.Note:SetText("Click to place. Right-click or Escape cancels.");v.Note.wrappedText=nil;y=y+48
    else
        if multi or group then
            show(v.Heading);v.Heading:Refresh(group and "MEMBERS" or "SELECTED",tostring(state.multiCount),group,y+8);y=y+25
            local summary,nodes=""
            local waiting="Waiting for every selected object's details."
            if group then
                local snap=A.DisplayGroup(state.target)
                local records=snap and snap.records or (r and {r} or {})
                v.Heading.note:SetText(tostring(#records))
                v.Heading.rule:SetPoint("RIGHT",v.Heading,"RIGHT",-v.Heading.note:GetStringWidth()-7,0)
                nodes=groupNodes(v,records,state.target.spawn)
                local leader=r or records[1]
                summary=#records.." objects · led by "..clean(E.ObjectRecords.Name(leader))
            else
                -- Every selected member is listed, including those whose record is still being read.
                local listed=selectionNodes(v,I.Members(state))
                nodes,summary=listed.nodes,listed.summary
                v.groupCount=listed.groups;v.ungroupedCount=listed.ungrouped
            end
            local h=math.max(RowHeight,math.min(group and 4 or 7,#nodes)*RowHeight)
            place(v.well,inset,y);show(v.well);V.List(v,nodes,h,c,state);y=y+h
            if multi then
                y=y+6
                -- Make a group stays in place for every selection size. A selection it cannot
                -- group leaves it disabled, and its tooltip says why.
                local x=inset;v.Make:FitLabel()
                if (v.groupCount or 0)>0 then
                    place(v.Select,x,y);show(v.Select);dropdown(v.Select,v.groupCount>1,v.groupCount>1 and 94 or 82)
                    allowed(v.Select,c~=nil,c==nil and waiting or nil);x=x+v.Select:GetWidth()+5
                    if v.ungroupedCount>0 then place(v.Add,x,y);show(v.Add);dropdown(v.Add,v.groupCount>1,v.groupCount>1 and 96 or 85)
                        local ok,why=A.Allowed("GroupAdd");if ok and not c then ok,why=false,waiting end
                        allowed(v.Add,ok and not state.busy,why);x=x+v.Add:GetWidth()+5 end
                    -- Remove from group takes every selected object but a group's leader out of its group.
                    v.Leave:FitLabel()
                    if x+v.Leave:GetWidth()>inset+bodyWidth then x=inset;y=y+24 end
                    place(v.Leave,x,y);show(v.Leave)
                    local ok,why=A.Allowed("GroupRemove");if ok and not c then ok,why=false,waiting end
                    if ok then why=A.RemoveReason(c);ok=why==nil end
                    allowed(v.Leave,ok and not state.busy,why);x=x+v.Leave:GetWidth()+5
                    local _,leaders=A.Leaving(c)
                    v.Leave.help=leaders>0 and V.LeaveLeadersHelp or V.LeaveHelp
                    if x+v.Make:GetWidth()>inset+bodyWidth then x=inset;y=y+24 end
                end
                place(v.Make,x,y);show(v.Make);allowed(v.Make,I.RefreshCanGroup(state))
                y=y+24
            end
            place(v.Summary,inset,y+2);show(v.Summary)
            y=y+wrapped(v.Summary,summary)+4
        elseif id then
            v.cardGroup=id;show(v.Heading);v.Heading:Refresh("GROUP","",true,y+8);y=y+25;place(v.Card,inset,y);show(v.Card)
            v.CardName:SetText("Group "..id);local known=c and A.KnownGroup(id,c);local leader=known and known.records[1] or E.Session.observations[id]
            local total=c and A.KnownCount and A.KnownCount(id,c)
            -- A long leader name wraps; the card and its buttons make room below it.
            local extra=math.ceil(wrapped(v.CardNote,leader and ((total and (total.." objects · ") or "").."led by "..clean(E.ObjectRecords.Name(leader))) or ("Led by GUID "..id))-noteHeight)
            -- Buttons whose labels measure differently than last time are placed again beside each other.
            local refit=v.CardSelect:FitLabel();refit=v.Promote:FitLabel() or refit;refit=v.Remove:FitLabel() or refit
            if v.cardExtra~=extra then v.cardExtra=extra;v.Card:SetHeight(71+extra);v.Card:Paint();refit=true end
            if refit then
                place(v.CardSelect,9,44+extra);place(v.Promote,13+v.CardSelect:GetWidth(),44+extra);place(v.Remove,17+v.CardSelect:GetWidth()+v.Promote:GetWidth(),44+extra)
            end
            y=y+71+extra
            local ok,why=A.Allowed("GroupPromote");if r.spawn==id then ok=false;why=A.LeaderReason end
            allowed(v.Promote,ok and not state.busy,why);ok,why=A.Allowed("GroupRemove");if r.spawn==id then ok=false;why=A.LeaderReason end
            allowed(v.Remove,ok and not state.busy,why)
            ok,why=A.Ready(c);allowed(v.CardSelect,ok,why)
        end
        if not group and not multi then place(v.Note,inset,y+2);show(v.Note);y=y+wrapped(v.Note,r and ("Entry "..clean(r.entry).." · GUID "..clean(r.spawn)) or "Waiting for the selected object.")+4 end
        show(v.TransformHeading);v.TransformHeading:Refresh("TRANSFORM",group and "from the leader" or "",group,y+8);y=y+25
        place(v.Transform,inset,y);show(v.Transform)
        local ready,reason=A.Ready(c)
        if multi and not c then reason="Waiting for every selected object's details." end
        v.fieldReason=not ready and reason or nil
        v.refreshValues=I.Values(state)
        for _,field in ipairs(v.fields) do
            Chips.SetShown(field,not multi or field.transformKind~="scale");Chips.SetEnabled(field,ready);field.Refresh()
            if not field:HasFocus() then
                local value,width,scale=field:GetText(),field:GetWidth(),field:GetEffectiveScale()
                if field.fitText~=value or field.fitWidth~=width or field.fitScale~=scale then
                    v.measure=v.measure or text(v,"",0,0,10.5);v.measure:Hide();v.measure:SetText(value);v.measure:SetWidth(0)
                    local size=10.5;setFont(v.measure,size)
                    while size>7.5 and v.measure:GetStringWidth()>width-10 do size=size-.5;setFont(v.measure,size) end
                    setFont(field,size)
                    field.fitText,field.fitWidth,field.fitScale=value,width,scale
                    -- Reset again after fitting: the old horizontal scroll can survive a
                    -- font-size change and clip a negative coordinate. field.Refresh has
                    -- already reset an unfocused field that was not fitted again.
                    field:SetCursorPosition(0)
                end
            end
        end
        v.refreshValues=nil
        Chips.SetShown(v.labels[3],not multi)
        for i,b in ipairs(v.resets) do Chips.SetShown(b,(not multi or i~=3) and (not group or i~=1));Chips.SetEnabled(b,ready) end
        y=y+(multi and 63 or 88)
        -- The APPEARANCE heading shows above a row: the tint row, or Furnish in its place for a lone
        -- WMO. Other WMOs have neither, so the Inspector ends after Transform.
        local furnish=not group and not multi and E.FurnishWmo and E.FurnishWmo.Entry(state) or nil
        local animations=P.AnimationList(c)
        Chips.SetShown(v.Animation,animations~=nil)
        local statusWidth=animations and bodyWidth-178 or bodyWidth-30
        if v.Status:GetWidth()~=statusWidth then v.Status:SetWidth(statusWidth);v.Status.wrappedText=nil end
        local tinted=I.HasAppearance(state)
        if tinted or furnish then
            show(v.AppearanceHeading);v.AppearanceHeading:Refresh("APPEARANCE",multi and ("all "..state.multiCount) or "",false,y+8);y=y+25
        end
        if tinted then
            place(v.Appearance,inset,y);show(v.Appearance)
            Chips.SetShown(v.Swatch,true);Chips.SetShown(v.Status,true);V.FurnishRow(v,nil)
            if multi then
                -- One swatch edits every member. A colour the members do not share leaves it blank.
                local summary=I.AppearanceSummary(state);local color=summary.color
                local blank=summary.mixed.rgb or not color[1]
                v.Swatch.color:SetVertexColor((color[1] or 100)/100,(color[2] or 100)/100,(color[3] or 100)/100,blank and 0 or 1)
                v.Status:SetText(summary.unreadable and "Reading the selected objects..." or E.DockAppearance.SummaryText(summary))
            else
                local appearance=E.DockAppearance and E.DockAppearance.Read(r)
                local color=appearance and appearance.color or {100,100,100};v.Swatch.color:SetVertexColor(color[1]/100,color[2]/100,color[3]/100,1)
                v.Status:SetText(group and "Tint for all members" or appearance and (appearance.mode==2 and "Overlay" or appearance.mode==1 and "Tint" or appearance.spell>0 and ("Spell "..appearance.spell) or "No tint or spell") or "")
            end
            if animations then
                choiceLabel(v.Animation,P.AnimationText(r.animation),140)
                local denial=P.Reason(c,"animation");allowed(v.Animation,denial==nil,denial)
            end
            local height=math.max(22,wrapped(v.Status,v.Status:GetText(),14)+8)
            v.Appearance:SetHeight(height)
            v.Swatch:SetEnabled(ready);y=y+height
        elseif furnish then
            v.Appearance:SetHeight(22)
            place(v.Appearance,inset,y);show(v.Appearance)
            Chips.SetShown(v.Swatch,false);Chips.SetShown(v.Status,false);V.FurnishRow(v,furnish)
            if furnish.held then
                v.FurnishRemove:FitLabel()
                v.FurnishRemove:ClearAllPoints();v.FurnishRemove:SetPoint("LEFT",v.Furnish,"RIGHT",6,0);show(v.FurnishRemove)
                Chips.SetEnabled(v.FurnishRemove,not furnish.busy and not state.busy)
            end
            y=y+22
        end
    end
    for _,panel in ipairs(panels) do Chips.SetShown(panel,wanted[panel]==true) end
    local h=y+9
    if f:GetHeight()~=h then
        f:SetHeight(h);I.RestorePosition()
    end
    v:SetSize(300,h);v.Chrome:SetSize(300,h);v.Chrome:Paint(group)
end
