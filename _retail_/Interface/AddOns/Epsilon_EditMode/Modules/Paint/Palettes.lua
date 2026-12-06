local _, E = ...
local P={Slots=8}
E.Palettes=P
local function rgb(value)
    local c=type(value)=="table" and (value.color or value)
    if type(c)~="table" then return end
    local out={}
    for i=1,3 do
        local n=tonumber(c[i]);if not n or n~=n or n<0 or n>100 then return end
        out[i]=math.floor(n+.5)
    end
    return out
end
local function same(a,b)
    if not a or not b then return false end
    for i=1,3 do if math.floor(a[i]/5+.5)~=math.floor(b[i]/5+.5) then return false end end
    return true
end
-- The store is normalised when it is first read, replaced or edited through the group menu, not
-- on every read: the tint panel and Paint row read it many times a second. Slot writes below
-- already store normalised colors.
local normalized
function P.Preferences()
    local layouts=E.LayoutFrames.Preferences()
    if normalized and layouts.palettes==normalized then return normalized end
    layouts.palettes=type(layouts.palettes)=="table" and layouts.palettes or {}
    local store=E.BarMenus.NormalizeGroups(layouts.palettes,"Palette 1")
    for _,g in ipairs(store.groups) do
        for k,v in pairs(g.slots) do
            if type(k)~="number" or k<1 or k>P.Slots or k~=math.floor(k) then g.slots[k]=nil
            else g.slots[k]=rgb(v) end
        end
    end
    normalized=store
    return store
end
function P.Invalidate() normalized=nil end
function P.Active() local store=P.Preferences();return E.BarMenus.Group(store) end
function P.SetSlot(index,appearance)
    if type(index)~="number" or index<1 or index>P.Slots or index~=math.floor(index) then return false end
    local color=rgb(appearance);if not color then return false end
    local group=P.Active()
    for i,c in pairs(group.slots) do if i~=index and same(c,color) then return false,"This color is already in this palette." end end
    group.slots[index]=color;return true
end
function P.ClearSlot(index)
    if type(index)~="number" or index<1 or index>P.Slots or index~=math.floor(index) then return false end
    P.Active().slots[index]=nil;return true
end
function P.Use(index,current)
    local c=P.Active().slots[index];if not c then return end
    local previous=type(current)=="table" and current or {}
    local color=previous.color or {}
    return {mode=previous.mode==2 and 2 or 1,spell=0,color={c[1],c[2],c[3],color[4] or 100,color[5] or 0}}
end
local function hex(c)
    return c and ("#%02x%02x%02x"):format(math.floor(c[1]*2.55+.5),math.floor(c[2]*2.55+.5),math.floor(c[3]*2.55+.5)) or "Empty"
end
function P.Build(parent,x,y,width,getter,setter)
    local Chips,Skin=E.BarChips,E.DockSkin
    local row=CreateFrame("Frame",nil,parent);row:SetPoint("TOPLEFT",x,y);row:SetSize(width,26)
    -- The 295-unit Paint row fits the named chip and all eight slots. Only
    -- Tint's 232-unit row uses the compact, unnamed chip.
    local tight=width<295;local chipWidth=tight and 44 or 106;local gap=tight and 6 or 8
    row.slots={}
    local function refresh() row:Refresh() end
    -- The chip uses the Paint tool's glyph; glyph-palette is blurry at 16 pixels.
    row.chip=Chips.Button(row,"",0,0,chipWidth,function(self)
        E.BarMenus.Groups(self,"Palettes",P.Preferences(),function() P.Invalidate();refresh() end)
    end,{height=26,glyph="paint",glyphSize=16})
    row.chip.Glyph:ClearAllPoints();row.chip.Glyph:SetPoint("LEFT",tight and 4 or 6,0)
    row.chip.Value=Chips.Label(row.chip,"",tight and 4 or 27,-5,11,tight and 22 or 58)
    row.chip.Value:SetJustifyH(tight and "CENTER" or "LEFT")
    row.chip.Value:SetHeight(tight and 1 or 12)
    Chips.Glyph(row.chip,"caret",10,chipWidth-16,0)
    -- The chip cuts a long palette name; its tooltip has the whole name.
    Skin.Tooltip(row.chip,function() return (E.BarMenus.Group(P.Preferences()).name:gsub("|","||")) end)
    for i=1,P.Slots do
        local b=CreateFrame("Button",nil,row,"BackdropTemplate");row.slots[i]=b
        b:SetPoint("TOPLEFT",chipWidth+gap+(i-1)*23,-3);b:SetSize(20,20);b:RegisterForClicks("LeftButtonUp","RightButtonUp")
        b:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8",edgeFile="Interface\\Buttons\\WHITE8X8",edgeSize=1})
        if E.LayoutsArt and E.LayoutsArt.members["palette-fill-white"] then
            b:SetBackdrop(nil)
            b.fill=b:CreateTexture(nil,"BACKGROUND");b.fill:SetAllPoints();E.LayoutsArt.Set(b.fill,"palette-fill-white")
            b.rim=b:CreateTexture(nil,"ARTWORK");b.rim:SetSize(24,24);b.rim:SetPoint("CENTER")
        end
        b.plus=Chips.Label(b,"+",0,0,14);b.plus:ClearAllPoints();b.plus:SetPoint("CENTER");b.plus:Hide()
        b:SetScript("OnEnter",function() b.hover=true;row:Refresh() end)
        b:SetScript("OnLeave",function() b.hover=nil;row:Refresh() end)
        b:SetScript("OnHide",function() b.hover=nil;b.plus:Hide() end)
        b:SetScript("OnClick",function(_,mouse)
            if InCombatLockdown() then return end
            if mouse=="RightButton" then P.ClearSlot(i)
            elseif P.Active().slots[i] then local appearance=P.Use(i,getter());if appearance then setter(appearance) end
            else local ok,why=P.SetSlot(i,getter());if not ok and why and E.Feedback then E.Feedback.Info(why) end end
            refresh()
        end)
        Skin.Tooltip(b,function() return hex(P.Active().slots[i]) end,function()
            return P.Active().slots[i] and "Click to use it. Right-click to take it off."
                or "Click to keep the current color here."
        end)
    end
    function row:Refresh()
        local store=P.Preferences();local group,index=E.BarMenus.Group(store);local current=rgb(getter())
        if tight then self.chip.Value:SetText("")
        elseif Chips.FitName then Chips.FitName(self.chip.Value,group.name:gsub("|","||"),58)
        else self.chip.Value:SetText(group.name:gsub("|","||")) end
        Chips.Pips(self.chip,#store.groups,index)
        -- Pips sit inside the chip's lower margin, below the icon in the
        -- compact variant, rather than being anchored to an empty font line.
        for i,pip in ipairs(self.chip.Pips or {}) do
            pip:ClearAllPoints();pip:SetPoint("BOTTOMLEFT",(tight and 15 or 56)+(i-(#store.groups+1)/2)*6,4)
        end
        if self.chip.PipCount then
            self.chip.PipCount:ClearAllPoints();self.chip.PipCount:SetPoint("BOTTOM",self.chip,"BOTTOMLEFT",tight and 16 or 56,2)
        end
        for i,b in ipairs(self.slots) do
            local c=group.slots[i]
            if b.fill then
                b.fill:SetShown(c~=nil)
                if c then b.fill:SetVertexColor(c[1]/100,c[2]/100,c[3]/100,1) end
                local state=c and (same(c,current) and "selected" or "default") or b.hover and "hover" or "empty"
                E.LayoutsArt.Set(b.rim,"palette-rim-"..state)
            else
                if c then b:SetBackdropColor(c[1]/100,c[2]/100,c[3]/100,1) else b:SetBackdropColor(0,0,0,.35) end
                if same(c,current) or not c and b.hover then b:SetBackdropBorderColor(1,.82,0,1)
                elseif c then b:SetBackdropBorderColor(1,1,1,.25)
                else b:SetBackdropBorderColor(.84,.7,.38,.35) end
            end
            b.plus:SetShown(not c and b.hover==true)
        end
    end
    row:SetScript("OnShow",refresh);row:Refresh();return row
end
