local _, E = ...
local H={pool={}}
E.HintStyles=H
-- Packed images are drawn from their sprite sheet (the Catalogue's Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = E.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local Chips,Skin=E.BarChips,E.DockSkin
-- Hint parts the refresh reuses on every 0.1 s pass. Readers treat items and parts as read-only.
local NONE={}
local PLUS={word="+"}
local LEFT_CLICK,WHEEL,ESCAPE={{mouse="left"}},{{mouse="wheel"}},{{key="Esc"}}
local ALT_CLICK,SHIFT_CLICK={{key="Alt"},PLUS,{mouse="left"}},{{key="Shift"},PLUS,{mouse="left"}}
local PLUS_CLICK,PLUS_WHEEL={PLUS,{mouse="left"}},{PLUS,{mouse="wheel"}}
local PLUS_DRAG={{word="+ drag"}}
local LEFT_DRAG,SHIFT_DRAG,ALT_DRAG={{mouse="left"},{word="drag"}},{{key="Shift"},{word="+ drag"}},{{key="Alt"},{word="+ drag"}}
local SELECT_DRAG_MODIFIERS={{key="Shift"},{word="/"},{key="Alt"},{word="+ drag"}}
-- T, then click: the key arms a pick and the next world click names the object to copy from.
local THEN_CLICK={{word="then"},{mouse="left"}}
local TARGET_COPY={move="Snap to Its Grid",rotate="Copy Rotation",scale="Copy Scale"}
-- What a placed or carried object rests on, by the Rest objects on setting.
local REST_ON={[2]="visible mesh",[0]="origin",[3]="collision mesh"}
local function targetPick() return tonumber(EPSILON_EDIT_MODE_TARGETPICK) or 0 end
local NUDGE_ROWS={
    {"Move",92,{"nudgeForward","nudgeBack","nudgeLeft","nudgeRight","nudgeUp","nudgeDown"}},
    {"Turn",45,{"nudgeTurnLeft","nudgeTurnRight"}},
    {"Scale",45,{"nudgeScaleDown","nudgeScaleUp"}}}
local ARROWS={Up="↑",Down="↓",Left="←",Right="→"}
local GROW_ORDER={"TOPLEFT","TOP","TOPRIGHT","LEFT","CENTER","RIGHT","BOTTOMLEFT","BOTTOM","BOTTOMRIGHT"}
local GROW_NAMES={TOPLEFT="top left",TOP="top",TOPRIGHT="top right",LEFT="left",CENTER="center",RIGHT="right",
    BOTTOMLEFT="bottom left",BOTTOM="bottom",BOTTOMRIGHT="bottom right"}
local function modifier(id)
    return E.FormatBindingKey(E.GetModifierBinding(id))
end
local function held(id)
    local value=E.GetBinding(id)
    return type(value)=="string" and value~="" and IsKeyDown(value) and not E.IsKeyboardInputProtected()
end
-- The shape the next left drag draws, from the key held now. 0 is a plain click.
local function dragShape()
    return held("boxSelect") and 1 or held("lasso") and 2 or 0
end
function H.Items(state)
    local behavior=E.LayoutsRuntime.Behavior();local items={}
    local function add(parts,label,id) items[#items+1]={parts=parts,label=label,binding=id} end
    local function key(id,label,tail)
        local value=E.DockState.Key(id)
        if value~="" then
            local parts={{key=value}};for _,p in ipairs(tail or NONE) do parts[#parts+1]=p end
            add(parts,label,id)
        end
    end
    local function mod(id,label,tail)
        local value=modifier(id);if value=="" then return end
        local parts={{key=value}};for _,p in ipairs(tail or NONE) do parts[#parts+1]=p end
        add(parts,label,id)
    end
    local left=LEFT_CLICK
    local p=E.LayoutFrames.Preferences()
    -- Corner hints keep their usual rows while frames are unlocked, so Layout previews them as placed.
    if not p.locked and p.hintStyle~="corner" then
        return {{parts=left,label="Move a Frame"},{parts=left,label="Widen the Bar: Drop on Edge to Edge"},
            {parts=ESCAPE,label="Lock Frames"}},"Layout","Frames unlocked"
    elseif E.Hotbar and E.Hotbar.sampling then
        return {{parts=left,label="Put an Object on the Slot, as It Is"},{parts=ESCAPE,label="Cancel"}},
            "Hotbar",E.DockState.Key("hotbar"..E.Hotbar.sampling.slot).." waits for an object"
    elseif E.LayoutsRuntime.PivotState().picking then
        return {{parts=left,label="Set Pivot"},{parts=ESCAPE,label="Cancel"}},"Pivot","Pick a point"
    elseif targetPick()>0 then
        local copy=targetPick()==2 and "Copy Alignment" or TARGET_COPY[state.tool] or "Copy Rotation"
        return {{parts=left,label="Copy From Object"},{parts=ESCAPE,label="Cancel"}},copy,
            "Click the object to copy from"
    elseif state.placing or state.carrying then
        local rows,context=E.DockHints.Items(state,p.hintStyle~="corner" and 7 or nil)
        local rest=REST_ON[tonumber(state.grab and state.grab.collisionPoint) or 2] or REST_ON[2]
        return rows,state.placing and "Placing" or "Carrying","Rests on "..rest
    elseif behavior=="paint" and E.PaintBehavior.erasing then
        add(left,"Erase Tint and Spell")
        key("boxSelect","Box Erase (hold)");key("lasso","Lasso Erase (hold)")
        add(ESCAPE,"Turn Eraser Off")
        return items,"Paint · Eraser","Removes tint and spell effects"
    elseif behavior=="paint" then
        local paint=E.PaintBehavior.Preferences();local pickup=E.PaintBehavior.GetPickup()
        add(left,pickup and "Pick Up Paint" or paint.mode=="spell" and "Apply to Object" or "Paint Object")
        -- A box or lasso paints every object it takes; Pick up reads one object, so it has none.
        if not pickup then key("boxSelect","Box Paint (hold)");key("lasso","Lasso Paint (hold)") end
        if paint.mode~="spell" then add(ALT_CLICK,"Pick Up Paint") end
        key("undo","Undo")
        -- The behavior keys only select a behavior; Escape is what turns Paint off.
        add(ESCAPE,"Turn Paint Off")
        local detail=paint.mode=="spell" and ("Spell "..paint.spellID) or
            (string.format("#%02X%02X%02X",math.floor(paint.r*255+.5),math.floor(paint.g*255+.5),math.floor(paint.b*255+.5)).." · Saturation "..paint.saturation.."% · Transparency "..paint.transparency.."%")
        return items,"Paint · "..(paint.mode=="spell" and "Spell" or paint.mode=="overlay" and "Overlay" or "Tint"),detail
    elseif behavior=="none" then
        key("selectToggle","Select");key("grab","Grab");key("cleanup","Clean Up")
        if E.PaintBehavior.Available() then key("paint","Paint") end
        return items,"Nothing active","Clicks do nothing"
    elseif behavior=="cleanup" then
        -- No key turns Clean Up, Grab or Select off (only their bar buttons do), so none is hinted.
        local area=E.CleanupArea and E.CleanupArea.Choice()
        local doodads=E.DoodadCleanup and E.DoodadCleanup.Target()=="doodads"
        local import=doodads and E.DoodadCleanup.Action()=="import"
        add(left,import and "Import Doodad" or doodads and "Delete Doodad" or "Remove Object")
        -- A box or lasso gives everything in it the same choice.
        if area then
            local verb=import and "Import" or doodads and "Delete" or "Remove"
            key("boxSelect","Box "..verb.." (hold)");key("lasso","Lasso "..verb.." (hold)")
        end
        key("undo","Undo");key("redo","Redo")
        return items,"Clean Up",tostring(E.RemovedList and E.RemovedList.Count() or 0).." removed"
    elseif behavior=="grab" then
        -- A box or lasso grabs everything it selects; a click without dragging still grabs the object under it.
        local shape=dragShape()
        local roomy=p.hintStyle=="corner"
        local selected=state.target or (tonumber(state.multiCount) or 0)>0
        if shape==0 then add(left,"Grab and Drag")
        elseif roomy then
            add(left,"Grab Object");add(LEFT_DRAG,shape==1 and "Draw a Box to Grab" or "Draw a Lasso to Grab")
            add(SHIFT_DRAG,"Add to Selection");add(ALT_DRAG,"Remove From Selection")
        else
            add(left,shape==1 and "Grab; Drag a Box" or "Grab; Drag a Lasso")
            add(SELECT_DRAG_MODIFIERS,"Add / Remove")
        end
        add(WHEEL,"Turn")
        mod("grabScale","Scale",PLUS_WHEEL)
        if EPSILON_EDIT_MODE_GRABVSNAP==1 and EPSILON_EDIT_MODE_VSNAP==1 and not (state.target and state.target.isGroup) then
            key("vertexSnap","Vertex Snap (hold)")
        end
        mod("tempSnap",state.snap and state.snap.enabled and "Snap Off (hold)" or "Snap On (hold)")
        -- The compact and edge lines hold about seven rows, and Delete takes the last one.
        if roomy or not selected then
            if roomy or shape~=1 then key("boxSelect","Box Grab (hold)") end
            if roomy or shape~=2 then key("lasso","Lasso Grab (hold)") end
        end
        -- Delete acts on the selection in Grab too, not on what is under the pointer.
        if selected then key("delete","Delete") end
        return items,"Grab","Drag an object to move it"
    end
    local count=math.max(state.target and 1 or 0,tonumber(state.multiCount) or 0)
    if not state.world then
        local rows,context=E.DockHints.Items(state);return rows,context,""
    end
    -- The compact and edge lines hold about seven rows beside their chat and detail text. The corner
    -- box has room for the keys these would otherwise leave out.
    local roomy=p.hintStyle=="corner"
    -- A box or lasso takes the left drag. Shift adds and Alt removes whatever the bindings are.
    local shape=dragShape()
    if shape~=0 then
        -- A click without a drag selects the small area at the cursor (or its origin marker).
        if roomy then
            add(left,"Select at Cursor");add(LEFT_DRAG,shape==1 and "Draw a Box" or "Draw a Lasso")
            add(SHIFT_DRAG,"Add to Selection");add(ALT_DRAG,"Remove From Selection")
        else
            add(left,shape==1 and "Select; Drag a Box" or "Select; Drag a Lasso")
            add(SELECT_DRAG_MODIFIERS,"Add / Remove")
        end
    else
        add(left,"Select Object");add(SHIFT_CLICK,"Add / Remove")
        -- The Select group click key (Alt unless changed) selects the clicked object's group
        -- (InspectorActions.WatchSelection). It is shown with nothing selected; the compact line has
        -- no row left for it.
        if count==0 and p.hintStyle~="compact" then key("selectGroupClick","Select Group",PLUS_CLICK) end
    end
    if count==0 then
        if roomy or shape~=1 then key("boxSelect","Box Select (hold)") end
        if roomy or shape~=2 then key("lasso","Lasso Select (hold)") end
        -- One row more would push the centered compact line onto the default chat.
        if p.hintStyle~="compact" then
            key("origins",EPSILON_EDIT_MODE_ORIGINSELECT==1 and "Hide Origin Markers" or "Show Origin Markers")
            if E.Clipboard and E.Clipboard.source then key("paste","Paste") end
        end
    else
        -- The runtime turns V off for a saved group outside the Move tool, so no pivot row is offered for one.
        local group=state.target and state.target.isGroup
        local ready=not group or ((EPSILON_EDIT_MODE_GROUPVERTEXGEN or 0)>0 and EPSILON_EDIT_MODE_GROUPVERTEXGEN==state.target.generation)
        if state.tool=="move" and ready and EPSILON_EDIT_MODE_VSNAP==1 then key("vertexSnap","Vertex Snap (hold)")
        elseif state.tool=="rotate" and count==1 and not group then
            if EPSILON_EDIT_MODE_VPIVOT==1 then key("vertexSnap","Pivot on a Vertex",PLUS_CLICK) end
        end
        if count==1 and TARGET_COPY[state.tool] and not (state.target and state.target.isGroup) then
            key("targetAlign",TARGET_COPY[state.tool],THEN_CLICK)
        end
        if group then key("disbandGroup","Select Members") end
        if roomy then
            if state.tool=="move" or state.tool=="rotate" then mod("duplicate","Drag a Copy",PLUS_DRAG) end
            key("copy","Copy")
            -- The hints are the only place these keys are shown; the narrow lines have no row left here.
            key("boxSelect","Box Select (hold)");key("lasso","Lasso Select (hold)")
        end
        key("delete","Delete")
        mod("tempSnap",state.snap and state.snap.enabled and "Snap Off (hold)" or "Snap On (hold)")
        add(ESCAPE,"Clear Selection")
    end
    local snap=E.LayoutsSnapping.Snapshot();local tool=state.tool or "move"
    local step=string.format("%.3g",tool=="rotate" and E.db.liteSnap.rotationStep or tool=="scale" and E.LiteControls.GetScaleStep() or snap.steps and snap.steps[1] or 0)
    if tool=="rotate" then step=step.." deg" end
    if tool=="move" and (not snap.uniform or snap.perAxis) then step=table.concat({string.format("%.3g",snap.steps[1]),string.format("%.3g",snap.steps[2]),string.format("%.3g",snap.steps[3])}," / ") end
    local detail=(snap.enabled and "Snap "..step or "Snap off").." · Pivot "..E.LayoutsRuntime.PivotState().name.." · "..count.." selected"
    return items,"Select · "..tool:gsub("^%l",string.upper),detail
end
local function row(parent)
    local f=CreateFrame("Button",nil,parent);f.parts={};f:SetHeight(24)
    f.dot=f:CreateTexture(nil,"ARTWORK");f.dot:SetSize(3,3);f.dot:SetColorTexture(.84,.67,.35,.7);f.dot:SetRotation(math.pi/4)
    f.label=Chips.Label(f,"",0,0,11)
    f:SetScript("OnClick",function(self) if self.binding then E.DockSettings.Toggle("Keys") end end)
    f:SetScript("OnEnter",H.ShowTip);f:SetScript("OnLeave",H.HideTip);f:SetScript("OnHide",H.HideTip)
    f.layoutsHintTip=true;f.layoutsTooltipRefresh=H.ShowTip
    return f
end
local function part(parent)
    local f=Chips.Keycap(parent,"",20,12)
    f.mouse=Skin.MouseGlyph(f,"left");f.mouse:SetPoint("CENTER")
    f.corner=f:CreateTexture(nil,"BACKGROUND");f.corner:SetAllPoints();f.corner:Hide()
    return f
end
local function renderPart(f,value,style)
    local corner=style=="corner";local edge=style=="edge"
    local size=corner and 16 or edge and 10.5 or 12
    Skin.Font(f.Text,size,"numeric");f.Text:SetTextColor(.96,.91,.78)
    f:SetHeight(corner and 40 or edge and 16 or 20)
    f.mouse:SetShown(value.mouse~=nil);f.Text:SetShown(value.mouse==nil)
    -- Only a key in the compact and edge styles has a keycap plate; it stays off through resizes.
    f.layoutsPlateHidden=not (value.key~=nil and not corner);f:RefreshSurface()
    f.corner:SetShown(value.key~=nil and corner)
    if value.mouse then
        Skin.SetMouseGlyph(f.mouse,value.mouse)
        f.mouse:ClearAllPoints()
        -- The layouts sheet has only a left-click picture. Right-click and the wheel keep the dock
        -- glyphs (13 x 18), so Cancel, Turn and Scale never show a left click.
        local art=value.mouse=="left" and E.LayoutsArt.members[corner and "hint-mouse-default" or "hint-mouse-mini-default"]
        if art then E.LayoutsArt.Set(f.mouse,corner and "hint-mouse-default" or "hint-mouse-mini-default") end
        if corner then
            if art then f.mouse:SetSize(32,32);f.mouse:SetPoint("LEFT",0,0)
            else f.mouse:SetSize(23,32);f.mouse:SetPoint("LEFT",4.5,0) end
            f:SetWidth(43)
        else
            f.mouse:SetSize(art and 14 or 13,18);f.mouse:SetPoint("CENTER");f:SetWidth(14)
        end
    else
        f.Text:SetText(value.key or value.word or "")
        if value.key then
            f:SetWidth(math.max(corner and 54 or edge and 16 or 20,f.Text:GetStringWidth()+(corner and 18 or edge and 8 or 10)))
            if corner then
                if E.LayoutsArt.members["hint-key-default"] then E.LayoutsArt.Set(f.corner,"hint-key-default")
                else SheetTexture(f.corner, E.MEDIA.."hotkey-chip.tga") end
            end
        else
            Skin.Font(f.Text,corner and 16 or 10,"soft");f.Text:SetTextColor(.7,.65,.5)
            -- Corner rows have no gap between parts: a "+" fits its 16-unit slot, and longer words such
            -- as "Hold" take their own width with 6 units each side, clear of the label and the key.
            local w=f.Text:GetStringWidth();f:SetWidth(not corner and w or w<=16 and 16 or w+12)
        end
    end
end
-- Corner hints grow from one of nine points: that point stays still while rows come and go, and
-- the rows line up on its side. Unmoved hints grow from the top right.
function H.GrowPoint()
    local L=E.LayoutFrames;local p=L.Preferences();if not p or p.hintStyle~="corner" then return nil end
    local saved=p.positions.cornerHints
    if type(saved)~="table" or not tonumber(saved.x) or not tonumber(saved.y) then return "TOPRIGHT" end
    return L.GROW[saved.point] and saved.point or "BOTTOMLEFT"
end
-- Leaves the box where it is now and saves where the new grow point sits.
function H.SetGrowPoint(point)
    local L=E.LayoutFrames;local p=L.Preferences();local entry=H.frame and L.frames.hints
    if not L.GROW[point] or not p or p.hintStyle~="corner" or not entry or not entry.x then return false end
    if point==H.GrowPoint() then return true end
    local f=entry.frame;local px,py=L.ToPoint(entry.x,entry.y,f:GetWidth()*.82,f:GetHeight()*.82,point)
    p.positions.cornerHints=L.Spot(px,py,point);L.Apply(true)
    return true
end
local function justify(point)
    local g=E.LayoutFrames.GROW[point]
    return g and g[1]==0 and "LEFT" or g and g[1]==.5 and "CENTER" or "RIGHT"
end
local function topPoint(just) return just=="LEFT" and "TOPLEFT" or just=="CENTER" and "TOP" or "TOPRIGHT" end
-- A heading sits on the justified side with its rule across the rest; a centered one has a rule on each side.
local function heading(label,rule,second,width,ruleWidth,just)
    label:ClearAllPoints();rule:ClearAllPoints();second:ClearAllPoints()
    label:SetPoint(topPoint(just),0,-8);second:SetShown(just=="CENTER")
    if just=="CENTER" then
        local side=math.max(0,(width-label:GetStringWidth())/2-10)
        rule:SetPoint("TOPLEFT",0,-14);rule:SetWidth(side);second:SetPoint("TOPRIGHT",0,-14);second:SetWidth(side)
    else rule:SetPoint(just=="LEFT" and "TOPRIGHT" or "TOPLEFT",0,-14);rule:SetWidth(ruleWidth) end
end
local function paintGrow(b)
    b.Edge:SetColorTexture(.84,.7,.38,(b.selected or b.hover) and 1 or .7)
    if b.selected then b.Fill:SetColorTexture(1,.82,0,1)
    elseif b.hover then b.Fill:SetColorTexture(.5,.42,.24,1)
    else b.Fill:SetColorTexture(.06,.05,.03,1) end
end
-- The grow-from picker on the Layout drag overlay: nine points on a box, like WeakAuras' anchor buttons.
local function growPicker(m)
    local g=CreateFrame("Frame",nil,m,"BackdropTemplate");g:SetSize(84,56);g:SetPoint("CENTER",0,-4)
    g:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8",edgeFile="Interface\\Buttons\\WHITE8X8",edgeSize=1})
    g:SetBackdropColor(.02,.02,.03,.55);g:SetBackdropBorderColor(.84,.7,.38,.6)
    g.Caption=Chips.Label(g,"",0,0,10.5,nil,{.85,.8,.68});g.Caption:ClearAllPoints();g.Caption:SetPoint("TOP",g,"BOTTOM",0,-12)
    g.buttons={}
    for _,point in ipairs(GROW_ORDER) do
        local b=CreateFrame("Button",nil,g);b:SetSize(18,18);b:SetPoint("CENTER",g,point,0,0);b.point=point
        b.Edge=b:CreateTexture(nil,"ARTWORK");b.Edge:SetSize(12,12);b.Edge:SetPoint("CENTER")
        b.Fill=b:CreateTexture(nil,"OVERLAY");b.Fill:SetSize(8,8);b.Fill:SetPoint("CENTER")
        b:SetScript("OnClick",function(self) if not InCombatLockdown() then H.SetGrowPoint(self.point) end end)
        b:SetScript("OnEnter",function(self) self.hover=true;paintGrow(self) end)
        b:SetScript("OnLeave",function(self) self.hover=false;paintGrow(self) end)
        local just=justify(point)
        Skin.Tooltip(b,"Grow from the "..GROW_NAMES[point],"This point stays put as hints come and go. Hints "..
            (just=="CENTER" and "are centered on it." or "line up on its "..just:lower().." edge."))
        g.buttons[point]=b;paintGrow(b)
    end
    return g
end
function H.RefreshGrowPicker(m,corner)
    m.GrowPicker=m.GrowPicker or growPicker(m)
    local g=m.GrowPicker;g:SetShown(corner)
    if m.Label then m.Label:ClearAllPoints();m.Label:SetPoint("CENTER",0,corner and 48 or 0) end
    if not corner then return end
    local point=H.GrowPoint()
    for id,b in pairs(g.buttons) do b.selected=id==point;paintGrow(b) end
    g.Caption:SetText("Grows from the "..GROW_NAMES[point])
end
-- What a hint does, shown while the pointer is over it, keyed by the hint's label. A label that
-- means something else in one place has its own entry, which wins: "label|heading" (the hint
-- area's heading up to " · ", without a count), "label|key id", or "label|drag" for a drag.
local TIPS={
    -- Select
    ["Select Object"]="Selects the object you click.",
    ["Add / Remove"]="Adds the object you click, or takes it out of the selection.",
    ["Add / Remove|drag"]="Shift adds to the selection. Alt takes away from it.",
    ["Select Group"]="Selects the whole group of the object you click.",
    ["Select at Cursor"]="Selects what is under the pointer.",
    ["Draw a Box"]="Selects everything in the box.",
    ["Draw a Lasso"]="Selects everything you draw around.",
    ["Select; Drag a Box"]="A click selects one object. A drag selects everything in the box.",
    ["Select; Drag a Lasso"]="A click selects one object. A drag selects everything you draw around.",
    ["Add to Selection"]="Adds everything inside to the selection.",
    ["Remove From Selection"]="Takes everything inside out of the selection.",
    ["Box Select (hold)"]="Selects everything in the box you drag.",
    ["Lasso Select (hold)"]="Selects everything you draw around.",
    ["Show Origin Markers"]="Marks hard-to-click objects so you can select them.",
    ["Hide Origin Markers"]="Hides the markers on hard-to-click objects.",
    ["Vertex Snap (hold)"]="Snaps a corner of your object onto a corner of another.",
    ["Pivot on a Vertex"]="The selection turns around the corner you click.",
    ["Snap to Its Grid"]="Snaps your object to the grid of the object you click.",
    ["Copy Rotation"]="Turns your object to match the object you click.",
    ["Copy Scale"]="Sizes your object to match the object you click.",
    ["Select Members"]="Selects the objects in the group instead of the group.",
    ["Drag a Copy"]="Makes a copy as you drag.",
    ["Copy"]="Copies the selected objects.",
    ["Paste"]="Pastes the objects you copied.",
    ["Delete"]="Deletes the selected objects.",
    ["Snap Off (hold)"]="Turns Snap off while held.",
    ["Snap On (hold)"]="Turns Snap on while held.",
    ["Clear Selection"]="Deselects everything.",
    -- Grab
    ["Grab and Drag"]="Picks up the object under the pointer.",
    ["Grab Object"]="Picks up the object you click.",
    ["Draw a Box to Grab"]="Picks up everything in the box.",
    ["Draw a Lasso to Grab"]="Picks up everything you draw around.",
    ["Grab; Drag a Box"]="A click picks up one object. A drag picks up everything in the box.",
    ["Grab; Drag a Lasso"]="A click picks up one object. A drag picks up everything you draw around.",
    ["Box Grab (hold)"]="Picks up everything in the box you drag.",
    ["Lasso Grab (hold)"]="Picks up everything you draw around.",
    ["Turn"]="Turns the object on your cursor.",
    ["Scale"]="Scales the object on your cursor.",
    -- Placing and carrying
    ["Place"]="Puts the object down.",
    ["Place a copy"]="Puts down a copy and keeps going.",
    ["Copy alignment"]="Matches the turn and grid of the object you click.",
    ["Vertex snap"]="Snaps a corner of your object onto a corner of another.",
    ["Snap off"]="Turns Snap off while held.",
    ["Snap on"]="Turns Snap on while held.",
    ["Delete|Carrying"]="Deletes what you are carrying.",
    ["Cancel|Placing"]="Takes the object off your cursor.",
    ["Cancel|Carrying"]="Puts it back where it was.",
    -- Clean Up
    ["Remove Object"]="Removes the object you click.",
    ["Box Remove (hold)"]="Removes everything in the box you drag.",
    ["Lasso Remove (hold)"]="Removes everything you draw around.",
    ["Delete Doodad"]="Deletes the doodad you click.",
    ["Box Delete (hold)"]="Deletes every doodad in the box you drag.",
    ["Lasso Delete (hold)"]="Deletes every doodad you draw around.",
    ["Import Doodad"]="Turns the doodad you click into an object you can edit.",
    ["Box Import (hold)"]="Turns every doodad in the box you drag into an object.",
    ["Lasso Import (hold)"]="Turns every doodad you draw around into an object.",
    ["Undo"]="Take back your last edit.",
    ["Redo"]="Do the edit you last undid again.",
    -- Paint
    ["Paint Object"]="Paints the object you click.",
    ["Apply to Object"]="Puts the spell on the object you click.",
    ["Pick Up Paint"]="Copies the paint of the object you click.",
    ["Box Paint (hold)"]="Paints everything in the box you drag.",
    ["Lasso Paint (hold)"]="Paints everything you draw around.",
    ["Turn Paint Off"]="Stops painting.",
    ["Erase Tint and Spell"]="Takes the tint and spell off the object you click.",
    ["Box Erase (hold)"]="Erases everything in the box you drag.",
    ["Lasso Erase (hold)"]="Erases everything you draw around.",
    ["Turn Eraser Off"]="Goes back to painting.",
    -- Nothing active: the keys that choose what clicks do.
    ["Select|selectToggle"]="Clicks select objects.",
    ["Grab|grab"]="Clicks pick up objects.",
    ["Clean Up|cleanup"]="Clicks remove objects.",
    ["Paint|paint"]="Clicks paint objects.",
    -- Picking a point or an object
    ["Copy From Object"]="Copies from the object you click.",
    ["Copy From Object|Copy Rotation"]="Turns your object to match the object you click.",
    ["Copy From Object|Copy Scale"]="Sizes your object to match the object you click.",
    ["Copy From Object|Snap to Its Grid"]="Snaps your object to the grid of the object you click.",
    ["Copy From Object|Copy Alignment"]="Matches the turn and grid of the object you click.",
    ["Set Pivot"]="The selection turns and scales around the point you click.",
    ["Put an Object on the Slot, as It Is"]="The slot keeps the object with its turn, size and paint.",
    ["Cancel"]="Stops without changing anything.",
    -- Layout
    ["Move a Frame"]="Drag any frame to move it.",
    ["Widen the Bar: Drop on Edge to Edge"]="Edge to edge under Style stretches the bar across the screen.",
    ["Lock Frames"]="Locks the frames where they are.",
    -- Outside Edit Mode, with its menu open
    ["Move|move"]="Switches the gizmo to Move.",
    ["Rotate|rotate"]="Switches the gizmo to Rotate.",
    ["Scale|scale"]="Switches the gizmo to Scale.",
    ["Cancel|SELECTED"]="Deselects everything.",
    ["Nearest"]="Selects the object nearest to you.",
    ["Nearest group"]="Selects the saved group nearest to you.",
    ["Select a nearby object"]="Nearby on the bar lists the objects around you.",
    ["Pick up an object"]="Picks up the object you click.",
    ["Delete an object"]="Removes the object you click.",
    -- The corner box's Nudge keys
    ["Move|Nudge"]="Moves the selection. Hold to keep moving.",
    ["Turn|Nudge"]="Turns the selection. Hold to keep turning.",
    ["Scale|Nudge"]="Scales the selection. Hold to keep scaling.",
}
function H.Tip(it,context)
    local label=it.label;if type(label)~="string" then return nil end
    local heading=tostring(context or ""):gsub(" · .*$",""):gsub("^%d+ ","")
    local drag=false
    for _,pt in ipairs(it.parts or NONE) do drag=drag or (pt.word or ""):find("drag",1,true)~=nil end
    return TIPS[label.."|"..heading] or it.binding and TIPS[label.."|"..it.binding]
        or drag and TIPS[label.."|drag"] or TIPS[label]
end
-- The title is the hint's label, with a bound hint's key as on the bar's buttons: "Box Select (B)".
local function tipTitle(it)
    local title=it.label:gsub(" %(hold%)$","")
    if it.binding then for _,pt in ipairs(it.parts) do if pt.key then return title.." ("..pt.key..")" end end end
    return title
end
local function bindingLabel(id)
    for _,d in ipairs(E.bindingDefinitions or NONE) do if d.id==id then return d.label end end
    return id
end
-- Hints in the top half of the screen show their tooltip below them.
function H.ShowTip(self)
    if not self.tip then return end
    local _,y=self:GetCenter();local scale=self:GetEffectiveScale()/UIParent:GetEffectiveScale()
    GameTooltip:SetOwner(self,y and y*scale>UIParent:GetHeight()/2 and "ANCHOR_BOTTOM" or "ANCHOR_TOP")
    GameTooltip:SetText(self.tipTitle or "",1,1,1);GameTooltip:AddLine(self.tip,.82,.82,.82,true);GameTooltip:Show()
end
function H.HideTip(self) if GameTooltip:GetOwner()==self then GameTooltip:Hide() end end
function H.NudgeItems(state)
    local p=E.LayoutFrames.Preferences()
    if p.hintStyle~="corner" or p.nudgeHints==false or not state.world
        or E.LayoutsRuntime.Behavior()~="select" or state.placing or state.carrying
        or E.LayoutsRuntime.PivotState().picking
        or (not state.target and (state.multiCount or 0)<2) then return {},nil end
    local rows={}
    for _,def in ipairs(NUDGE_ROWS) do
        local keys={}
        for i,id in ipairs(def[3]) do
            local key=E.DockState.Key(id)
            if key~="" then keys[#keys+1]={id=id,key=ARROWS[key] or key,slot=i} end
        end
        if #keys>0 then
            local reason
            if def[1]~="Move" and state.target and state.target.isGroup and not E.DockNudge.GroupReady() then
                reason="Turn and Scale nudges on groups need a newer version of Edit Mode."
            end
            rows[#rows+1]={label=def[1],height=def[2],keys=keys,reason=reason}
        end
    end
    local snap=E.LayoutsSnapping.Snapshot();local steps=snap.steps or {1,1,1}
    local step=steps[1]==steps[2] and steps[2]==steps[3] and string.format("%.4g",steps[1]) or
        table.concat({string.format("%.4g",steps[1]),string.format("%.4g",steps[2]),string.format("%.4g",steps[3])}," · ")
    return rows,snap.enabled and (step.." yd a press") or "Glides while held"
end
function H.RenderNudge(f,rows,detail,y,state,just)
    if not f.Nudge then
        local n=CreateFrame("Frame",nil,f);f.Nudge=n;n:SetSize(340,1);n.rows={}
        n.Context=Chips.Label(n,"Nudge",0,0,12,nil,{1,.82,0})
        n.Rule=n:CreateTexture(nil,"BORDER");n.Rule:SetColorTexture(.84,.7,.38,.5);n.Rule:SetHeight(1)
        n.Rule2=n:CreateTexture(nil,"BORDER");n.Rule2:SetColorTexture(.84,.7,.38,.5);n.Rule2:SetHeight(1)
        n.Detail=Chips.Label(n,"",0,0,12,nil,{.788,.749,.651})
    end
    local n=f.Nudge;n:SetShown(#rows>0)
    if #rows==0 then return 0 end
    just=just or "RIGHT";local side=topPoint(just)
    n:ClearAllPoints();n:SetPoint(side,0,-y);heading(n.Context,n.Rule,n.Rule2,340,235,just)
    n.Detail:ClearAllPoints();n.Detail:SetPoint(side,0,-28);n.Detail:SetJustifyH(just);n.Detail:SetText(detail or "")
    local height=50
    for i,it in ipairs(rows) do
        local r=n.rows[i]
        if not r then
            r=CreateFrame("Frame",nil,n);r.keys={}
            r.label=CreateFrame("Frame",nil,r);r.label:SetSize(65,40);r.label:EnableMouse(false)
            r.label.Text=Chips.Label(r.label,"",0,0,16);r.label.Text:ClearAllPoints();r.label.Text:SetPoint("RIGHT");r.label.Text:SetJustifyH("RIGHT")
            n.rows[i]=r
        end
        r:Show();r:ClearAllPoints();r:SetPoint("TOPRIGHT",0,-height);r:SetSize(340,it.height)
        r.label.Text:SetText(it.label);r.label:ClearAllPoints();r.label:SetPoint("RIGHT",r,"TOPRIGHT",it.label=="Move" and -260 or -122,it.label=="Move" and -44 or -20)
        for j,key in ipairs(it.keys) do
            local chip=r.keys[j]
            if not chip then
                -- Display-only keycaps are Frames and have no OnClick script. Each says what its key does.
                chip=part(r);chip:EnableMouse(true)
                chip:SetScript("OnMouseDown",nil);chip:SetScript("OnMouseUp",nil)
                chip:SetScript("OnEnter",H.ShowTip);chip:SetScript("OnLeave",H.HideTip);chip:SetScript("OnHide",H.HideTip)
                chip.layoutsHintTip=true;chip.layoutsTooltipRefresh=H.ShowTip
                r.keys[j]=chip
            end
            chip.id=key.id;chip.reason=it.reason;chip.busy=state.busy
            chip.tipTitle=E.DockState.Titled(bindingLabel(key.id),E.DockState.Key(key.id))
            chip.tip=it.reason or H.Tip({label=it.label},"Nudge")
            chip:Show();renderPart(chip,{key=key.key},"corner");chip:SetWidth(it.label=="Move" and key.slot>=5 and 70 or 54)
            -- These keycaps have fixed places: a long binding shrinks to stay on its own.
            local room=chip:GetWidth()-6;local keyWidth=chip.Text:GetStringWidth()
            if keyWidth>room then Skin.Font(chip.Text,math.max(9,16*room/keyWidth),"numeric");chip.Text:SetTextColor(.96,.91,.78) end
            chip:ClearAllPoints()
            if it.label=="Move" then
                local pos=({{58,0},{58,44},{0,44},{116,44},{174,0},{174,44}})[key.slot]
                chip:SetPoint("TOPLEFT",r,"TOPRIGHT",-244+pos[1],-pos[2])
            else chip:SetPoint("TOPRIGHT",-((#it.keys-j)*58),0) end
            chip:SetAlpha(it.reason and .4 or 1)
        end
        for j=#it.keys+1,#r.keys do r.keys[j]:Hide() end
        height=height+it.height
    end
    for i=#rows+1,#n.rows do n.rows[i]:Hide() end
    n:SetHeight(height);return height
end

function H.Ensure()
    if H.frame then return H.frame end
    local f=CreateFrame("Frame","EpsilonEditModeLayoutsHints",E.LayoutFrames.Ensure());H.frame=f;f:SetSize(260,160)
    f.Background=f:CreateTexture(nil,"BACKGROUND");f.Background:SetAllPoints()
    f.Fades={};for i=1,2 do f.Fades[i]=f:CreateTexture(nil,"BACKGROUND") end
    f.Border=f:CreateTexture(nil,"BORDER");f.Border:SetColorTexture(.84,.7,.38,.5);f.Border:SetHeight(1)
    f.Border2=f:CreateTexture(nil,"BORDER");f.Border2:SetColorTexture(.84,.7,.38,.5);f.Border2:SetHeight(1);f.Border2:Hide()
    f.Context=Chips.Label(f,"",0,0,10,nil,{1,.82,0});f.State=Chips.Label(f,"",0,0,10.5,nil,{.72,.68,.58})
    E.LayoutFrames.Register("hints",f,{title="Key hints",scale=.82,growPoint=H.GrowPoint,position=function(sw,sh,w,h) return sw-w-24,sh-h-455 end})
    return f
end
-- What a render shows, as the pieces of its signature. The 0.1 s refresh compares them with
-- the last render's before building anything, so an unchanged hint area makes no strings. A
-- piece compared as itself is at least as strict as its text: nothing that changed the former
-- concatenated signature is skipped. H.signature=nil still forces a render.
local pieces,rendered,renderedCount,pieceCount,NIL={},{},0,0,{}
local function put(value)
    pieceCount=pieceCount+1;if value==nil then value=NIL end;pieces[pieceCount]=value
end
function H.Refresh(state)
    if not E.LayoutFrames.Active() then if H.frame then H.frame:Hide() end;return end
    local prefs=E.LayoutFrames.Preferences();local f=H.Ensure()
    local shown=prefs.hintStyle~="off" and (E.IsEditMode() or E.IsMenuOpen())
    Chips.SetShown(f,shown);if not shown then return end
    state=state or E.DockState.Snapshot();local items,context,detail=H.Items(state);detail=detail or ""
    local inspector=E.DockInspector and E.DockInspector.frame;local tint=EpsilonEditModeTintPanel
    local nudges,nudgeDetail=H.NudgeItems(state)
    pieceCount=0
    put(state.busy);put(prefs.nudgeHints);put(nudgeDetail);put(inspector and inspector:GetWidth());put(prefs.hintStyle)
    put(prefs.hintSide);put(context);put(detail);put(prefs.locked);put(inspector and inspector:GetHeight());put(tint and tint:IsShown())
    local saved=prefs.positions.inspector;put(saved and saved.x);put(saved and saved.y)
    local grow=H.GrowPoint();local cornerSaved=prefs.positions.cornerHints
    put(grow);put(type(cornerSaved)=="table" and cornerSaved.x);put(type(cornerSaved)=="table" and cornerSaved.y)
    for _,it in ipairs(items) do
        put(it.label);put(it.binding or "")
        for _,pt in ipairs(it.parts) do put(pt.key or pt.mouse or pt.word or "") end
    end
    for _,r in ipairs(nudges) do put(r.label);put(r.reason);for _,k in ipairs(r.keys) do put(k.id);put(k.key) end end
    local changed=H.signature==nil or pieceCount~=renderedCount
    if not changed then for i=1,pieceCount do if pieces[i]~=rendered[i] then changed=true;break end end end
    if not changed then return end
    pieces,rendered,renderedCount=rendered,pieces,pieceCount
    H.signature=renderedCount;local corner=prefs.hintStyle=="corner";local edge=prefs.hintStyle=="edge";local content=0
    local just=justify(grow);local widest=0
    for i,it in ipairs(items) do
        local r=H.pool[i] or row(f);H.pool[i]=r;r:Show();r.dot:SetShown(not corner and not edge)
        r.binding=it.binding;r.label:SetText(it.label)
        r.tipTitle,r.tip=tipTitle(it),H.Tip(it,context);r:EnableMouse(it.binding~=nil or r.tip~=nil)
        Skin.Font(r.label,corner and 16 or edge and 10.5 or 11,corner and "soft" or edge and "soft" or "control")
        if not corner and not edge then
            r.label:SetFont(E.LiteButtonSkin.font,11,"");r.label:SetShadowOffset(0,-1)
        end
        r.label:SetTextColor(corner and 1 or .92,corner and 1 or .88,corner and 1 or .78)
        local width=0;local gap=corner and 0 or edge and 5 or 6
        for j,pt in ipairs(it.parts) do
            local p=r.parts[j] or part(r);r.parts[j]=p;p:Show();renderPart(p,pt,prefs.hintStyle)
            p:ClearAllPoints();p:SetPoint("LEFT",width,0);width=width+p:GetWidth()+gap
        end
        width=math.max(0,width-gap)
        for j=#it.parts+1,#r.parts do r.parts[j]:Hide() end
        r.label:ClearAllPoints();r.label:SetWidth(0)
        if corner then
            -- A row is as wide as its keys and label: it says what it does on mouseover, a bound row
            -- opens Settings on a click, and the rest of the box leaves the world its clicks and hover.
            r:SetSize(r.label:GetStringWidth()+10+width,45);r:ClearAllPoints();r:SetPoint(topPoint(just),0,-28-(i-1)*45)
            -- The keys sit on the grow side and the label runs away from it; a centered row keeps the label first.
            local x,labelPoint,labelX=-width,"RIGHT",-width-10;widest=math.max(widest,r.label:GetStringWidth()+10+width)
            if just=="LEFT" then x,labelPoint,labelX=0,"LEFT",width+10
            elseif just=="CENTER" then
                local total=r.label:GetStringWidth()+10+width;x,labelPoint,labelX=total/2-width,"LEFT",-total/2
            end
            for j=1,#it.parts do local p=r.parts[j];p:ClearAllPoints();p:SetPoint("LEFT",r,just,x,0);x=x+p:GetWidth()+gap end
            r.label:SetJustifyH(just=="CENTER" and "LEFT" or just);r.label:SetPoint(labelPoint,r,just,labelX,0)
        else
            r.label:SetJustifyH("LEFT");r.label:SetPoint("LEFT",width+gap,0)
            r:SetSize(width+r.label:GetStringWidth()+gap,24);content=content+r:GetWidth()+(edge and 16 or 33)
            r.dot:ClearAllPoints();r.dot:SetPoint("RIGHT",r,"LEFT",-15,0)
        end
    end
    for i=#items+1,#H.pool do H.pool[i]:Hide() end
    f.Context:SetText(context);f.Context:ClearAllPoints();f.Context:SetWidth(0)
    Skin.Font(f.Context,corner and 12 or 10,"heading")
    f.State:SetShown(edge);f.State:SetText("|cffffd872"..context.."|r"..(detail~="" and " · "..detail or ""))
    f.Border:ClearAllPoints();f.Border:SetShown(corner or edge);f.Border2:Hide();f.Background:SetShown(not corner)
    for _,t in ipairs(f.Fades) do t:SetShown(not corner and not edge) end
    local layer=E.LayoutFrames.Ensure();local entry=E.LayoutFrames.frames.hints
    local nudgeHeight=H.RenderNudge(f,nudges,nudgeDetail,28+#items*45,state,just)
    if corner then
        -- The box is wide enough for its longest row, so placing it keeps every label on screen.
        local fw=math.max(#nudges>0 and 340 or 260,math.ceil(widest))
        f:SetSize(fw,28+#items*45+nudgeHeight);entry.spec.scale=.82;f:SetScale(.82);f.Context:Show()
        heading(f.Context,f.Border,f.Border2,f:GetWidth(),155,just)
        -- Saved hints keep their grow point still; both kinds stay on screen as they grow.
        local w,h=f:GetWidth()*.82,f:GetHeight()*.82;local sw,sh=layer:GetWidth(),layer:GetHeight();local x,y
        if type(cornerSaved)=="table" and tonumber(cornerSaved.x) and tonumber(cornerSaved.y) then
            local px,py=E.LayoutFrames.SavedPoint(cornerSaved,sw,sh)
            x,y=E.LayoutFrames.FromPoint(px,py,w,h,cornerSaved.point)
        else
            -- Unmoved hints keep their own spot at the right edge, under the inspector's default place.
            -- Dragging the inspector never moves them.
            local inspector=E.LayoutFrames.frames.inspector;local ih=inspector and inspector.frame:GetHeight() or 458
            local ix,iy=E.LayoutFrames.InspectorPosition(inspector and inspector.frame:GetWidth() or 300,ih)
            local dock=E.db and E.db.dock1;local moved=prefs.positions.inspector or (dock and dock.inspectorPos)
            x,y=sw-w-24,iy-h-24;local _,bottom=E.LayoutFrames.Insets();local floor=bottom+8
            for _,id in ipairs({"bar","hotbar"}) do
                local other=E.LayoutFrames.frames[id]
                if other and other.x and other.y and (id~="bar" or prefs.barMode=="floating") and (id~="hotbar" or prefs.hotbarShown)
                    and other.y<sh/2 and other.x<sw-24 and other.x+other.frame:GetWidth()>x then
                    floor=math.max(floor,other.y+other.frame:GetHeight()+8)
                end
            end
            -- Out of room above the bar: with the inspector dragged away the hints just rise, and only
            -- an inspector still at its default place is stepped around.
            if y<floor and moved then y=floor
            elseif y<floor then
                local tint=EpsilonEditModeTintPanel
                x=ix-12-w-(tint and tint:IsShown() and 280 or 0);y=math.max(iy,floor)
            end
        end
        x=math.max(10,math.min(sw-w-10,x));y=math.max(10,math.min(sh-h-10,y))
        local drag=E.LayoutFrames.drag
        if not drag or drag.item~=entry then E.LayoutFrames.Anchor(f,grow,x,y,w,h);entry.x,entry.y=x,y end
    else
        entry.spec.scale=1;f:SetScale(1)
        local w=math.min(layer:GetWidth(),content+f.Context:GetStringWidth())
        f:SetSize(edge and layer:GetWidth() or w,edge and 24 or 30)
        f.Context:SetShown(not edge)
        local x=edge and 14 or f.Context:GetStringWidth()+33
        f.Context:SetPoint("LEFT",0,0)
        for i=1,#items do local r=H.pool[i];r:ClearAllPoints();r:SetPoint("LEFT",x,0);x=x+r:GetWidth()+(edge and 16 or 33) end
        f.Background:ClearAllPoints()
        if edge then
            f.Background:SetAllPoints();f.Background:SetColorTexture(.031,.027,.020,.92)
            f.Border:SetPoint(prefs.hintSide=="top" and "BOTTOMLEFT" or "TOPLEFT");f.Border:SetWidth(f:GetWidth())
            f.State:ClearAllPoints();f.State:SetPoint("RIGHT",-14,0);f.State:SetJustifyH("RIGHT")
            f.State:SetWidth(math.max(1,f:GetWidth()-x-14))
        else
            local fade=math.min(56,w*.13)
            f.Background:SetPoint("TOPLEFT",fade,0);f.Background:SetPoint("BOTTOMRIGHT",-fade,0);f.Background:SetColorTexture(.016,.016,.027,.68)
            for i,t in ipairs(f.Fades) do
                t:ClearAllPoints();t:SetSize(fade,30);t:SetPoint(i==1 and "LEFT" or "RIGHT")
                t:SetColorTexture(1,1,1);t:SetGradientAlpha("HORIZONTAL",.016,.016,.027,i==1 and 0 or .68,.016,.016,.027,i==1 and .68 or 0)
            end
        end
        if edge then
            f:ClearAllPoints();local side=prefs.hintSide=="top" and "TOP" or "BOTTOM"
            local inset=side=="TOP" and prefs.barMode=="top" and 50 or 0
            f:SetPoint(side,layer,side,0,side=="TOP" and -inset or inset)
        elseif not prefs.positions.compactHints then
            local bar,hot=E.LayoutFrames.frames.bar,E.LayoutFrames.frames.hotbar;local sw,sh=layer:GetWidth(),layer:GetHeight()
            local top,bottom=E.LayoutFrames.Insets();local lower=bar and (bar.y or 0)<sh/2
            local x,y=(sw-w)/2,bottom+8
            if prefs.hintSide=="top" then
                x=sw/2-w/2;y=sh-top-8-30
                if bar and prefs.barMode=="floating" and not lower then
                    y=math.min(y,bar.y-8-30-(prefs.hotbarShown and not prefs.positions.hotbar and hot and (hot.frame:GetHeight()+8) or 0))
                end
            else
                if bar and prefs.barMode=="floating" and lower then y=math.max(y,bar.y+50+8);x=bar.x+(bar.frame:GetWidth()-w)/2 end
                if prefs.hotbarShown and not prefs.positions.hotbar and hot and hot.y and hot.y<sh/2 then y=math.max(y,hot.y+hot.frame:GetHeight()+8) end
                -- Beside or above the chat is chosen for the widest line seen on this screen, not
                -- the current one, so the line keeps its place as the hints change. Beside the
                -- chat its left edge stays put.
                local key=sw..":"..sh..":"..layer:GetScale()
                if H.compactWidthKey~=key then H.compactWidthKey,H.compactWidest=key,0 end
                H.compactWidest=math.max(H.compactWidest,w)
                local ref=H.compactWidest;local refX=x-(ref-w)/2
                local ax,ay=E.LayoutFrames.AvoidChat(refX,y,ref,30,sw,sh,layer:GetScale())
                if ax~=refX then x=ax end
                y=ay
            end
            x=math.max(10,math.min(sw-w-10,x));y=math.max(10,math.min(sh-40,y))
            f:ClearAllPoints();f:SetPoint("BOTTOMLEFT",layer,"BOTTOMLEFT",x,y);entry.x,entry.y=x,y
        else
            -- A moved line starts from its saved spot on every render and stays on screen as the
            -- hints widen, as the corner box does.
            local saved=prefs.positions.compactHints;local drag=E.LayoutFrames.drag
            if type(saved)=="table" and tonumber(saved.x) and tonumber(saved.y) and (not drag or drag.item~=entry) then
                local sw,sh=layer:GetWidth(),layer:GetHeight()
                local px,py=E.LayoutFrames.SavedPoint(saved,sw,sh);local x,y=E.LayoutFrames.FromPoint(px,py,w,30,saved.point)
                x=math.max(10,math.min(sw-w-10,x));y=math.max(10,math.min(sh-40,y))
                f:ClearAllPoints();f:SetPoint("BOTTOMLEFT",layer,"BOTTOMLEFT",x,y);entry.x,entry.y=x,y
            end
        end
    end
    -- A tooltip on a hint follows what that hint says now.
    local owner=GameTooltip:IsShown() and GameTooltip:GetOwner()
    if type(owner)=="table" and owner.layoutsHintTip then
        if owner:IsShown() and owner.tip then H.ShowTip(owner) else GameTooltip:Hide() end
    end
    if entry.mover then
        entry.mover:SetShown(not prefs.locked and prefs.hintStyle~="edge");H.RefreshGrowPicker(entry.mover,corner)
    end
end
