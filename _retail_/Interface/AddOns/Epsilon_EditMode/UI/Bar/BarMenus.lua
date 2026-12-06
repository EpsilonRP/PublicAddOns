local _, E = ...
local Menus = {frames={}}
E.BarMenus = Menus
local Skin, Chips = E.DockSkin, E.BarChips
local function refresh(frame)
    if frame.Refresh then frame.Refresh() end
    Skin.Refresh(frame)
end
function Menus.Close()
    local old=Menus.current;Menus.current=nil
    if old then old:Hide() end
end
function Menus.Adopt(frame)
    if frame.layoutsMenu then return frame end
    frame.layoutsMenu=true;Menus.frames[#Menus.frames+1]=frame
    -- Above the Gizmo Dial (FULLSCREEN), as the game's own menus are. Settings stays at DIALOG.
    frame:SetFrameStrata("FULLSCREEN_DIALOG");frame:EnableKeyboard(true);frame:SetPropagateKeyboardInput(true)
    frame:SetScript("OnKeyDown",function(self,key)
        self:SetPropagateKeyboardInput(key~="ESCAPE")
        if key=="ESCAPE" then if not self.Escape or not self:Escape() then self:Hide() end end
    end)
    frame:HookScript("OnShow",function(self)
        self:SetPropagateKeyboardInput(true)
        if E.SetEscapeCapture then E.SetEscapeCapture(self,true) end
    end)
    frame:HookScript("OnHide",function(self)
        if E.SetEscapeCapture then E.SetEscapeCapture(self,false) end
        if Menus.current==self then Menus.current=nil end
        if self.anchor and self.anchor.SetMenuOpen then self.anchor:SetMenuOpen(false) end
    end)
    return frame
end
function Menus.Popup(name,width,height,title,options)
    options=options or {}
    local parent=E.LayoutFrames and E.LayoutFrames.Ensure() or UIParent
    local f=CreateFrame("Frame",name,parent,"BackdropTemplate")
    f:SetSize(width,height);f:SetClampedToScreen(true);f:EnableMouse(true);f.widgets={}
    local style=options.window and EpsilonGameobjectCatalogue.Cat.Style
    if options.context then f.Chrome=EpsilonGameobjectCatalogue.Cat.Style.MenuSurface(f)
    elseif style then f.Chrome=Skin.RoundedWindow(f,{header=true,resize=true}) else Chips.Panel(f) end
    if title then f.Title=Skin.Text(f,title,13,style and -9 or -13,14,width-48) end
    Menus.Adopt(f)
    if style then
        f.Close=style.Close(f,function() f:Hide() end,true);f.Close:SetPoint("TOPRIGHT",-3,-3)
        f.Close:SetFrameLevel(f:GetFrameLevel()+4);f:SetMovable(true)
        local drag=CreateFrame("Button",nil,f);f.HeaderDrag=drag
        drag:SetPoint("TOPLEFT",6,-2);drag:SetPoint("TOPRIGHT",-32,-2);drag:SetHeight(28)
        drag:SetFrameLevel(f:GetFrameLevel()+2);drag:EnableMouse(true);drag:RegisterForDrag("LeftButton")
        local function stop()
            if f.moving then f:StopMovingOrSizing();f.moving=nil end
        end
        drag:SetScript("OnDragStart",function()
            if InCombatLockdown() then return end
            f.moving=true;f:StartMoving()
        end)
        drag:SetScript("OnDragStop",stop);drag:HookScript("OnHide",stop);f:HookScript("OnHide",stop)
    else
        f.Close=Skin.Close(f);f.Close:SetScale(.8);f.Close:ClearAllPoints();f.Close:SetPoint("TOPRIGHT",5,5)
    end
    f:Hide();return f
end
function Menus.Anchor(frame,anchor)
    local layer=E.LayoutFrames and E.LayoutFrames.Ensure() or UIParent
    frame:SetParent(layer);frame:SetScale(1);frame:ClearAllPoints()
    local scale=layer:GetEffectiveScale()
    local x,y
    if anchor then x,y=anchor:GetCenter() end
    if not x then frame:SetPoint("CENTER",layer,"CENTER");return end
    x=x*anchor:GetEffectiveScale()/scale;y=y*anchor:GetEffectiveScale()/scale
    local ratio=anchor:GetEffectiveScale()/scale
    local w,h=frame:GetWidth(),frame:GetHeight()
    local left=math.max(10,math.min(layer:GetWidth()-w-10,x-w/2))
    local above=y<layer:GetHeight()/2
    if above then
        local bottom=math.max(10,math.min(layer:GetHeight()-h-10,y+anchor:GetHeight()*ratio/2+10))
        frame:SetPoint("BOTTOMLEFT",layer,"BOTTOMLEFT",left,bottom)
    else
        -- Below its chip a popover hangs from its top edge, so growing later (its first refresh,
        -- a list filling) extends it away from the bar instead of up over it.
        local top=math.max(h+10,math.min(layer:GetHeight()-10,y-anchor:GetHeight()*ratio/2-10))
        frame:SetPoint("TOPLEFT",layer,"BOTTOMLEFT",left,top)
    end
    if E.LayoutsArt and E.LayoutsArt.members["pointer-up"] then
        local pointer=frame.Pointer or frame:CreateTexture(nil,"OVERLAY");frame.Pointer=pointer
        pointer:SetSize(20,11);pointer:ClearAllPoints()
        pointer:SetPoint(above and "TOP" or "BOTTOM",frame,above and "BOTTOMLEFT" or "TOPLEFT",math.max(14,math.min(w-14,x-left)),above and 0 or 0)
        E.LayoutsArt.Set(pointer,above and "pointer-down" or "pointer-up");pointer:Show()
    end
    frame.anchor=anchor
end
function Menus.Toggle(frame,anchor)
    if Menus.current==frame and frame:IsShown() then
        -- Two chips can open one popover (the Select and Grab trays' Snap chips): the other chip
        -- moves it there instead of closing it.
        if not anchor or frame.anchor==anchor then Menus.Close();return false end
        local old=frame.anchor;Menus.Anchor(frame,anchor)
        if old and old.SetMenuOpen then old:SetMenuOpen(false) end
        if anchor.SetMenuOpen then anchor:SetMenuOpen(true) end
        return true
    end
    if E.DockUI and E.DockUI.ClosePopup then E.DockUI.ClosePopup() end
    local style=EpsilonGameobjectCatalogue and EpsilonGameobjectCatalogue.Cat.Style
    if style then style.CloseMenu() end
    -- The bar's popover takes over from the Gizmo Dial's panel of the same settings.
    if frame.wheelPanel and E.WheelPanels then E.WheelPanels.Close(frame.wheelPanel) end
    Menus.Close();Menus.current=frame;Menus.Anchor(frame,anchor);refresh(frame);frame:Show()
    if anchor and anchor.SetMenuOpen then anchor:SetMenuOpen(true) end
    return true
end
function Menus.ChoiceRows(frame,choices,getter,setter,options)
    options=options or {};local y=options.y or -42
    local parent,x,width=options.parent or frame,options.x or 12,options.width or frame:GetWidth()-24
    frame.choiceRows=frame.choiceRows or {};frame.choiceGetter=getter;frame.choiceSetter=setter;frame.choiceOptions=options
    for _,row in ipairs(frame.choiceRows) do row:Hide() end
    for index,item in ipairs(choices) do
        local value,label,description=item[1],item[2],item[3]
        local row=frame.choiceRows[index]
        if not row then
            row=Chips.Button(parent,label,x,y,width,function(self)
                frame.choiceSetter(self.value);refresh(frame);if frame.choiceOptions.close then Menus.Close() end
            end,{height=description and 48 or 28,kind="row"})
            row.mark=CreateFrame("Frame",nil,row);row.mark:SetSize(12,12);row.mark:SetPoint("TOPLEFT",6,-7)
            Chips.Surface(row.mark,"radio");row.mark.SetSelected=Chips.SetSelected
            row.hint=Chips.Label(row,"",24,-24,10,width-48,{.70,.65,.56});row.hint:SetWordWrap(true);row.hint:SetHeight(22)
            row.Refresh=function() local on=frame.choiceGetter()==row.value;row.mark:SetSelected(on);row:SetSelected(false);row.Label:SetTextColor(on and 1 or .937,on and .82 or .898,on and 0 or .812) end
            -- Choices from data (Menus.Choices) can outgrow their row: the tooltip has the whole name.
            Skin.Tooltip(row,function() return row:GetText() end,nil,function() return frame.allChoices~=nil end)
            frame.choiceRows[index]=row
        end
        row.value=value;row:SetText(label);row:SetHeight(description and 48 or 28)
        row:SetWidth(width);row:ClearAllPoints();row:SetPoint("TOPLEFT",x,y);row:Show()
        row.Label:ClearAllPoints();row.Label:SetPoint("TOPLEFT",24,-7);row.Label:SetWidth(width-48)
        row.hint:SetWidth(width-48);row.hint:SetText(description or "");row.hint:SetShown(description~=nil)
        y=y-(description and 50 or 30)
    end
    return y
end
-- At most this many choice rows show at once; the rest scroll, beside a bar in its own gutter.
Menus.CHOICE_ROWS=8
local CHOICE_GUTTER=18
local function choicePitch(item) return item[3] and 50 or 30 end
function Menus.Choices(anchor,title,width,choices,getter,setter,options)
    options=options or {}
    Menus.choiceSerial=(Menus.choiceSerial or 0)+1
    -- A single reusable frame per caller avoids allocating on every click.
    anchor.layoutsChoices=anchor.layoutsChoices or Menus.Popup(nil,width,52+math.min(#choices,Menus.CHOICE_ROWS)*50,title)
    local frame=anchor.layoutsChoices
    if frame.Title then frame.Title:SetText(title) end
    frame.allChoices=choices
    frame.Note=frame.Note or Chips.Label(frame,"",14,-42,10.5,width-28,{.70,.65,.56})
    frame.Note:SetWordWrap(true)
    if not frame.ChoiceScroll then
        local list=CreateFrame("ScrollFrame",nil,frame);list:SetPoint("TOPLEFT",12,-42)
        local rows=CreateFrame("Frame",nil,list);list:SetScrollChild(rows)
        -- Rows register with the popup, so its refresh still reaches them.
        rows.widgets=frame.widgets
        frame.ChoiceScroll,frame.ChoiceContent,frame.choiceScrollOptions=list,rows,{step=30}
        Skin.ScrollFrame(list,rows,frame.choiceScrollOptions)
    end
    local scroll,content=frame.ChoiceScroll,frame.ChoiceContent
    local long=#choices>Menus.CHOICE_ROWS
    local listWidth=frame:GetWidth()-24
    local total=-Menus.ChoiceRows(frame,choices,getter,setter,{parent=content,x=0,y=0,width=long and listWidth-CHOICE_GUTTER or listWidth})
    local view=0
    for i=1,math.min(#choices,Menus.CHOICE_ROWS) do view=view+choicePitch(choices[i]) end
    -- The bar's step reads this table, so a reused popup steps by its current list's rows.
    frame.choiceScrollOptions.step=choices[1] and choicePitch(choices[1]) or 30
    scroll:SetSize(listWidth,math.max(1,view));content:SetSize(listWidth,math.max(1,total))
    scroll:SetShown(#choices>0);scroll:EnableMouseWheel(long)
    scroll:SetVerticalScroll(0);scroll:RefreshScroll()
    -- An empty list says so; it is not a choice that sets anything.
    local y=-42-view
    local note=#choices==0 and (options.empty or "Nothing to choose yet.") or nil
    frame.Note:SetText(note or "");frame.Note:SetShown(note~=nil)
    if note then frame.Note:ClearAllPoints();frame.Note:SetPoint("TOPLEFT",14,y-4);y=y-34 end
    frame:SetHeight(-y+12)
    Menus.Toggle(frame,anchor)
    -- The list opens at the current choice, or at the top when that is already in the first page.
    local selected,top=getter(),0
    for _,item in ipairs(choices) do
        local pitch=choicePitch(item)
        if item[1]==selected then
            if top+pitch>view then
                scroll:SetVerticalScroll(math.min(total-view,top+(pitch-view)/2));scroll:RefreshScroll()
            end
            break
        end
        top=top+pitch
    end
end
local function copy(value)
    if type(value)~="table" then return value end
    local out={};for k,v in pairs(value) do out[k]=copy(v) end;return out
end
function Menus.NormalizeGroups(store,defaultName)
    store.groups=type(store.groups)=="table" and store.groups or {}
    local ids={};local nextID=tonumber(store.nextID) or 1
    for i=#store.groups,1,-1 do
        local g=store.groups[i]
        if type(g)~="table" then table.remove(store.groups,i)
        else
            if type(g.id)~="number" or ids[g.id] then g.id=nextID;nextID=nextID+1 end
            ids[g.id]=true;nextID=math.max(nextID,g.id+1)
            g.name=type(g.name)=="string" and g.name:sub(1,80) or defaultName or "Group"
            g.slots=type(g.slots)=="table" and g.slots or {}
        end
    end
    if #store.groups==0 then store.groups[1]={id=nextID,name=defaultName or "Group 1",slots={}};nextID=nextID+1 end
    store.nextID=nextID
    if not ids[store.active] then store.active=store.groups[1].id end
    return store
end
function Menus.Group(store,id)
    for i,g in ipairs(store.groups or {}) do if g.id==(id or store.active) then return g,i end end
end
function Menus.GroupAction(store,action,id,value)
    local g,index=Menus.Group(store,id)
    if action=="new" or action=="duplicate" then
        if action=="duplicate" and not g then return false,"This group no longer exists." end
        if #store.groups>=100 then return false,"Keep at most 100 groups." end
        local new=action=="duplicate" and g and copy(g) or {slots={}}
        new.id=store.nextID;store.nextID=store.nextID+1
        new.name=action=="duplicate" and (g.name.." copy"):sub(1,80) or "New group"
        table.insert(store.groups,index and index+1 or #store.groups+1,new);store.active=new.id
        return true,new
    end
    if not g then return false,"This group no longer exists." end
    if action=="select" then store.active=g.id
    elseif action=="rename" then
        value=type(value)=="string" and value:gsub("^%s+",""):gsub("%s+$","") or ""
        if value=="" then return false,"Enter a name." end
        g.name=value:sub(1,80)
    elseif action=="delete" then
        if #store.groups==1 then return false,"Keep at least one group." end
        if next(g.slots) and value~=true then return false,"confirm" end
        table.remove(store.groups,index)
        if store.active==g.id then store.active=store.groups[math.min(index,#store.groups)].id end
    elseif action=="move" then
        local to=tonumber(value);if not to or to~=math.floor(to) or to<1 or to>#store.groups then return false,"Invalid position." end
        table.remove(store.groups,index);table.insert(store.groups,to,g)
    else return false,"Unknown group action." end
    return true,g
end
function Menus.Prompt(title,message,initial,onAccept,options)
    options=options or {}
    Menus.Close()
    if E.DockUI and E.DockUI.ClosePopup then E.DockUI.ClosePopup() end
    local f=Menus.prompt or Menus.Popup("EpsilonEditModeLayoutsPrompt",330,154,title,{window=true})
    if not Menus.prompt then
        local style=EpsilonGameobjectCatalogue.Cat.Style
        Menus.prompt=f;f.Message=Chips.Label(f,"",16,-40,11,298);f.Message:SetWordWrap(true)
        f.Input=CreateFrame("EditBox",nil,f,"InputBoxTemplate");f.Input:SetSize(298,24)
        f.Input:SetAutoFocus(false);f.Input:SetMaxLetters(80)
        style.Field(f.Input)
        local function submit()
            if not f:IsShown() or InCombatLockdown() then return end
            local accept=f.accept
            if not accept then f:Hide();return end
            if accept(f.Input:GetText())~=false then
                if f.accept==accept then f:Hide() end
            elseif f.Input:IsShown() then f.Input:SetFocus() end
        end
        f.Accept=style.Button(f,"Confirm",138,submit);f.Accept:SetHeight(26);f.Accept:SetPoint("BOTTOMRIGHT",-16,14)
        f.Cancel=style.Button(f,"Cancel",138,function() f:Hide() end);f.Cancel:SetHeight(26);f.Cancel:SetPoint("BOTTOMLEFT",16,14)
        f.Input:SetScript("OnEnterPressed",submit)
        f.Input:SetScript("OnEscapePressed",function() f:Hide() end)
        f.Input:SetScript("OnTextChanged",function(self)
            if f.copyValue and self:GetText()~=f.copyValue then self:SetText(f.copyValue);self:HighlightText() end
        end)
        local function selectCopy(self)
            if f.copyValue then self:HighlightText() end
        end
        f.Input:HookScript("OnEditFocusGained",selectCopy)
        f.Input:HookScript("OnMouseUp",selectCopy)
        f.Input:HookScript("OnKeyDown",function(self,key)
            if key~="C" or not IsControlKeyDown() or not f.copyValue or not self:HasFocus() then return end
            self:HighlightText()
            local token=f.promptToken
            -- Keep focus through the client's native Ctrl+C handling before
            -- dismissing. A queued copy must not close a reused prompt.
            C_Timer.After(0,function()
                if f:IsShown() and f.promptToken==token then f:Hide() end
            end)
        end)
        f:HookScript("OnHide",function() f.Input:ClearFocus();f.accept=nil;f.copyValue=nil;f.promptToken=nil end)
    end
    local action=type(onAccept)=="function"
    f.accept=action and onAccept or nil;f.copyValue=not action and initial~=nil and tostring(initial) or nil
    f.promptToken={}
    f.Title:SetText(title);f.Message:SetHeight(200);f.Message:SetText(message or "")
    local hasMessage=message~=nil and message~=""
    local messageHeight=hasMessage and math.max(16,math.ceil(f.Message:GetStringHeight())) or 0
    f.Message:SetHeight(messageHeight);f.Message:SetShown(hasMessage)
    local y=hasMessage and (40+messageHeight+12) or 40
    f.Input:ClearAllPoints();f.Input:SetPoint("TOPLEFT",16,-y)
    f.Input:SetText(initial~=nil and tostring(initial) or "");f.Input:SetShown(initial~=nil)
    if initial~=nil then y=y+24+12 end
    f.Accept:SetText(options.acceptText or "Confirm");f.Accept:SetShown(action);f.Cancel:SetShown(action)
    f:SetHeight(y+(action and 40 or 4))
    Menus.current=f;f:ClearAllPoints();f:SetPoint("CENTER");f:Show()
    if initial~=nil then
        f.Input:SetFocus();f.Input:HighlightText()
        if f.copyValue then
            local token=f.promptToken
            C_Timer.After(0,function()
                if f:IsShown() and f.promptToken==token then f.Input:SetFocus();f.Input:HighlightText() end
            end)
        end
    end
    return f
end
-- The hotbar and palettes share one row manager. A row keeps its editor and
-- confirmation in place; opening its context menu does not replace the list.
function Menus.Groups(anchor,title,store,onChange)
    local f=anchor.layoutsGroups or Menus.Popup(nil,230,120,title);anchor.layoutsGroups=f
    f.store=store;f.changed=onChange;f.noun=title:lower():find("palette",1,true) and "palette" or "group"
    f.rows=f.rows or {};f.Title:SetText(title)
    local function change()
        if f.changed then f.changed() end
        f.Refresh()
    end
    local function closeContext() if f.context then f.context:Hide() end end
    local function edit(id)
        closeContext();f.askID=nil;f.editID=id;f.Refresh()
        for _,row in ipairs(f.rows) do if row.groupID==id then row.Input:SetFocus();row.Input:HighlightText();break end end
    end
    local function context(row)
        if f.editID or f.dragID then return end
        local c=f.context
        if not c then
            c=CreateFrame("Frame",nil,f,"BackdropTemplate");f.context=c
            c:Hide();c:SetSize(150,117);c:SetFrameLevel(f:GetFrameLevel()+20);c:SetClampedToScreen(true);c:EnableMouse(true)
            local style=EpsilonGameobjectCatalogue and EpsilonGameobjectCatalogue.Cat.Style
            if style then c.Chrome=style.MenuSurface(c);style.AdoptMenu(c,row);style.MenuRule(c,25)
            else Skin.RoundedWindow(c,{resize=true}) end
            c.Title=Chips.Label(c,"",10,-9,10,130,{1,.82,0});c.actions={}
            for i,action in ipairs({"Rename","Duplicate","Delete"}) do
                local b=Chips.Button(c,action,5,-27-(i-1)*26,140,function()
                    local id=c.groupID;closeContext()
                    if action=="Rename" then edit(id)
                    elseif action=="Duplicate" then local ok=Menus.GroupAction(f.store,"duplicate",id);if ok then change() end
                    else
                        local g=Menus.Group(f.store,id)
                        if not g or #f.store.groups<=1 then return end
                        if next(g.slots) then f.askID=id;f.Refresh()
                        else Menus.GroupAction(f.store,"delete",id);change() end
                    end
                end,{height=24,kind="row"})
                c.actions[i]=b
            end
        end
        if EpsilonGameobjectCatalogue then EpsilonGameobjectCatalogue.Cat.Style.AdoptMenu(c,row) end
        c.groupID=row.groupID;c.Title:SetText(row:GetText());c.actions[3]:SetEnabled(#f.store.groups>1)
        c:ClearAllPoints();c:SetPoint("TOPLEFT",row,"BOTTOMLEFT",18,2);c:Show()
    end
    local function finish(row,commit)
        if f.editID~=row.groupID then return end
        local id=f.editID;f.editID=nil
        if commit then Menus.GroupAction(f.store,"rename",id,row.Input:GetText()) end
        row.Input:ClearFocus();change()
        if E.RefreshKeyboardInputProtection then E.RefreshKeyboardInputProtection() end
    end
    function f:Escape()
        if self.context and self.context:IsShown() then closeContext();return true end
        if self.editID then
            for _,row in ipairs(self.rows) do if row.groupID==self.editID then finish(row,false);break end end
            return true
        end
        if self.askID then self.askID=nil;self.Refresh();return true end
    end
    function f.Refresh()
        local max=math.min(#f.store.groups,8);f:SetHeight(70+max*26)
        f.offset=math.max(0,math.min(f.offset or 0,#f.store.groups-max))
        if f.editID then
            local _,at=Menus.Group(f.store,f.editID)
            if at then f.offset=math.max(0,math.min(f.offset,at-1));f.offset=math.max(f.offset,at-max) end
        end
        for n=1,max do
            local row=f.rows[n]
            if not row then
                row=Chips.Button(f,"",10,-34-(n-1)*26,210,function(self,mouse)
                    if f.dragID or (f.dragEnded and GetTime()-f.dragEnded<.15) or f.editID or f.askID then return end
                    if mouse=="RightButton" then context(self)
                    else closeContext();Menus.GroupAction(f.store,"select",self.groupID);change() end
                end,{height=24,kind="row",padding=24})
                row.Radio=CreateFrame("Frame",nil,row);row.Radio:SetSize(12,12);row.Radio:SetPoint("LEFT",5,0);Chips.Surface(row.Radio,"radio")
                row.Input=CreateFrame("EditBox",nil,row);row.Input:SetPoint("TOPLEFT",0,-1);row.Input:SetSize(210,22)
                row.Input:SetAutoFocus(false);row.Input:SetMaxLetters(80);row.Input:SetTextInsets(6,6,0,0);row.Input:Hide()
                Skin.Font(row.Input,11.5,"soft");row.Input:SetTextColor(1,1,1);Chips.Surface(row.Input,"field")
                row.Input:SetScript("OnEnterPressed",function() finish(row,true) end)
                row.Input:SetScript("OnEscapePressed",function() finish(row,false) end)
                row.Input:SetScript("OnEditFocusLost",function() if not f.closing then finish(row,true) end end)
                row.Input:SetScript("OnEditFocusGained",function()
                    if E.ReleaseLiteNudges then E.ReleaseLiteNudges(true) end
                    if E.RefreshKeyboardInputProtection then E.RefreshKeyboardInputProtection() end
                end)
                row.Ask=Chips.Label(row,"Delete "..f.noun.."?",4,0,10.5,98)
                row.Ask:ClearAllPoints();row.Ask:SetPoint("LEFT",4,0)
                row.Delete=Chips.Button(row,"Delete",107,0,54,function()
                    local id=f.askID;f.askID=nil;Menus.GroupAction(f.store,"delete",id,true);change()
                end,{height=24,kind="row",padding=3})
                row.Delete.Label:SetTextColor(1,.54,.42)
                row.Keep=Chips.Button(row,"Keep",165,0,44,function() f.askID=nil;f.Refresh() end,{height=24,kind="row",padding=3})
                row.Drop=row:CreateTexture(nil,"OVERLAY");row.Drop:SetColorTexture(1,.82,0,1);row.Drop:SetSize(210,2);row.Drop:Hide()
                row:RegisterForDrag("LeftButton")
                row:SetScript("OnDragStart",function(self)
                    if InCombatLockdown() or f.editID or f.askID then return end
                    closeContext();f.dragID=self.groupID;self:SetAlpha(.45)
                end)
                row:SetScript("OnDragStop",function()
                    local from=f.dragID
                    if from and f.dropID then
                        local _,a=Menus.Group(f.store,from);local _,b=Menus.Group(f.store,f.dropID)
                        if a and b then local to=b+(f.dropAfter and 1 or 0);if a<to then to=to-1 end
                            Menus.GroupAction(f.store,"move",from,math.max(1,math.min(#f.store.groups,to))) end
                    end
                    f.dragID=nil;f.dropID=nil;f.dragEnded=GetTime();change()
                end)
                Skin.Tooltip(row,function() return row:GetText() end,"Click to show, drag to reorder, or right-click for more.")
                f.rows[n]=row
            end
            local g=f.store.groups[n+f.offset];row.groupID=g.id;row:SetText(g.name)
            local editing=f.editID==g.id;local asking=f.askID==g.id
            row.Label:SetShown(not editing and not asking);row.Radio:SetShown(not editing and not asking)
            if editing and not row.Input:IsShown() then row.Input:SetText(g.name) end
            row.Input:SetShown(editing);row.Ask:SetText("Delete "..f.noun.."?");row.Ask:SetShown(asking);row.Delete:SetShown(asking);row.Keep:SetShown(asking)
            row:SetSelected(false);Chips.SetSelected(row.Radio,f.store.active==g.id)
            row.Label:SetTextColor(1,f.store.active==g.id and .82 or .898,f.store.active==g.id and 0 or .812)
            row:SetAlpha(f.dragID==g.id and .45 or 1);row.Drop:Hide();row:Show()
        end
        for n=max+1,#f.rows do f.rows[n]:Hide() end
        if not f.New then
            f.New=Chips.Button(f,"",10,0,210,function()
                if f.editID or f.askID then return end
                local ok,g=Menus.GroupAction(f.store,"new");if not ok then return end
                g.name="New "..f.noun;change();edit(g.id)
            end,{height=26,kind="row",padding=4})
            f.FootLine=f:CreateTexture(nil,"BORDER");f.FootLine:SetColorTexture(.84,.7,.38,.25);f.FootLine:SetHeight(1)
            f.FootLine:SetPoint("BOTTOMLEFT",10,36);f.FootLine:SetPoint("BOTTOMRIGHT",-10,36)
        end
        f.New:SetText("New "..f.noun);f.New.Label:SetTextColor(1,.82,0);f.New:ClearAllPoints();f.New:SetPoint("BOTTOMLEFT",10,7)
    end
    if not f.groupHooks then
        f.groupHooks=true
        f:HookScript("OnHide",function()
            f.closing=true;f.editID=nil;f.askID=nil;f.dragID=nil;closeContext()
            for _,row in ipairs(f.rows) do row.Input:ClearFocus();row.Input:Hide();row.Drop:Hide() end
            f.closing=false
        end)
        f:SetScript("OnUpdate",function()
            if not f.dragID then return end
            f.dropID=nil
            for _,row in ipairs(f.rows) do
                row.Drop:Hide()
                if row:IsShown() and row:IsMouseOver() then
                    local _,y=GetCursorPosition();local _,cy=row:GetCenter()
                    f.dropID=row.groupID;f.dropAfter=y/row:GetEffectiveScale()<cy
                    row.Drop:ClearAllPoints();row.Drop:SetPoint(f.dropAfter and "BOTTOMLEFT" or "TOPLEFT",0,f.dropAfter and -1 or 1);row.Drop:Show()
                end
            end
        end)
    end
    f:EnableMouseWheel(true);f:SetScript("OnMouseWheel",function(_,d)
        if f.editID or f.askID then return end
        closeContext();f.offset=(f.offset or 0)-d;f.Refresh()
    end)
    Menus.Toggle(f,anchor)
end
