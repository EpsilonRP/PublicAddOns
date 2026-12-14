local _, E = ...
-- Edit Mode's own keys work while it is open. The game's Key Bindings hold the same actions for
-- use after it closes, so each list has its own page.
local KEY_PAGES={edit="Keys in Edit Mode",game="Keys outside Edit Mode"}
-- One page per feature.
local Config = {rows={}, pages={"Hover and selection","Gizmo and snapping","New objects","Catalogue","Origin markers",
    "Noclip and camera","Undo","Windows and buttons","Game UI","Sounds",KEY_PAGES.edit,KEY_PAGES.game},keyPages=KEY_PAGES}
E.DockConfig = Config
local function add(page,id,label,default,get,set,kind,low,high,choices,full)
    local row={page=page,id=id,label=label,default=default,get=get,set=set,kind=kind or "toggle",
        low=low,high=high,choices=choices,full=full}
    Config.rows[#Config.rows+1]=row
    return row
end
local function snap() return E.db.liteSnap end
local function publish() E.LiteControls.Publish() end
local function preference() return E.DockState.Preferences() end
local function enabled(value) return value==true or value==1 end
local function option(page,id,label,default,low,high,choices,kind)
    local row=add(page,id,label,default,function() return E.GetDockOption and E.GetDockOption(id) end,
        function(value) return E.SetDockOption(id,value) end,
        kind or (choices and "choice" or low and "number" or "toggle"),low,high,choices,true)
    return row
end
local function snapValue(id,label,default,low,high,choices)
    return add("Snapping",id,label,default,function() return snap()[id] end,function(value) snap()[id]=value;publish() end,
        choices and "choice" or low and "number" or "toggle",low,high,choices)
end
local function legacy(page,id,global,label,default,low,high,choices)
    return add(page,id,label,default,function() return _G[global] end,
        function(value) E.SetSnapSetting(id,global,type(value)=="boolean" and (value and 1 or 0) or value) end,
        choices and "choice" or low and "number" or "toggle",low,high,choices)
end
local engineRows={}
local function engine(page,id,global,label,default,full,sessionOnly)
    local row=add(page,id,label,default,function() return _G[global] end,function(value)
        if not sessionOnly then
            preference().engine=preference().engine or {};preference().engine[id]=enabled(value)
        end
        _G[global]=enabled(value) and 1 or 0
    end,"toggle",nil,nil,nil,full)
    row.sessionOnly=sessionOnly;engineRows[#engineRows+1]=row
end
add("General","historyLimit","Undo history",10,function() return E.History:GetLimit() end,
    function(value) E.History:SetLimit(math.floor(value)) end,"number",10,100)
local selectionLimit=option("General","selectionLimit","Maximum selected objects (0 = no limit)",0,0,4294967295)
selectionLimit.section="Selection";selectionLimit.order=35
selectionLimit.help="Zero means no limit. A positive value is an optional soft cap for multi-selection and Shift-copy previews. Larger selections, especially buildings, can slow editing. Lowering this keeps your current selection intact."
-- Removed from Settings: selection has no limit; Options.lua holds it at 0.
selectionLimit.retired="Removed: selection has no limit."
for _,item in ipairs({{"camera","Keep noclip camera"},{"movement","Keep noclip movement"},{"wmoInteriors","Keep WMO interiors"},
    {"extendedZoom","Keep extended zoom"},{"tools","Keep gizmos and keys"},{"spawnWithGrab","Keep Grab new spawns"}}) do
    local id=item[1]
    local row=add("General","keep"..id,item[2],false,function() return E.LiteMode.KeepWhenClosed(id) end,
        function(value) E.LiteMode.SetKeepWhenClosed(id,value) end)
    -- The one editor retains the independent keep-on preferences.
end
option("Selection & Hover","hoverOutlineColor","Hover color",0xA852FF,nil,nil,nil,"color")
option("Selection & Hover","groupOutlineColor","Group color",0x288BED,nil,nil,nil,"color")
option("Selection & Hover","selectedOutlineColor","Selection color",0x34E4ED,nil,nil,nil,"color")
option("Selection & Hover","nativeGlowOutlineAlpha","Glow opacity",1,0,1).percent=100
option("Selection & Hover","nativeGlowBodyIntensity","Body brightness",.02,0,.1).percent=1000
option("Selection & Hover","hoverTooltip","Show hovered object's name",true)
option("Selection & Hover","hideTooltipBrackets","Hide text in square brackets",true)
option("Origin Markers","origins","Show origin markers",1)
option("Origin Markers","originScope","Markers on",0,nil,nil,{{0,"No collision mesh"},{1,"All objects"}})
option("Origin Markers","originDistanceFade","Fade with distance",true)
option("Origin Markers","originFadeStart","Fully visible up to (yards)",12,0,249)
option("Origin Markers","originFadeEnd","Hidden past (yards)",68,1,250)
option("Origin Markers","originCursorFade","Brighten near the pointer",true)
option("Origin Markers","originCursorRadius","Pointer reach (pixels)",140,16,500)
option("Origin Markers","originCursorBaseAlpha","Opacity away from pointer",.2,.2,.6).percent=100
add("Snapping","enabled","Snap",false,function() return snap().enabled end,function(value)
    if E.LayoutsSnapping then return E.LayoutsSnapping.SetEnabled(value) end
    if snap().enabled~=value then E.LiteControls.ToggleSnap() end end)
add("Snapping","snapType","Mode",1,function() return snap().snapType end,E.LiteControls.SetSnapType,
    "choice",nil,nil,{{1,"Grid"},{0,"Incremental"}})
add("Snapping","mode","Grid size",3,function() return snap().mode end,function(value)
    if value==2 then E.LiteControls.SetSnapType(1) end;E.LiteControls.SetMode(value)
end,"choice",nil,nil,{{2,"Selected object size"},{3,"Custom steps"}})
add("Snapping","moveStep","Move step",1,function() return snap().step[1] end,E.LiteControls.SetMoveStep,"number",0,50000)
snapValue("perAxisExpanded","A step per axis",false)
for i,axis in ipairs({"X","Y","Z"}) do
    add("Snapping","step"..axis,"Move step "..axis,1,function() return snap().step[i] end,
        function(value) E.LiteControls.SetNumber("step",i,value) end,"number",0,50000)
end
add("Snapping","rotationStep","Rotation step (degrees)",15,function() return snap().rotationStep end,
    E.LiteControls.SetRotationStep,"number",.1,180)
-- Snap has no scale step of its own: snapped scaling steps by Precision's scale
-- per notch less 1. The row stays, read-only and retired, for older callers.
add("Snapping","scale","Scale step",.1,function() return E.LiteControls.GetScaleStep() end,
    function() return false end,"number",.001,1)
-- The live space, which the bar chip, the gizmo and the dial show too.
add("Snapping","pivot","Pivot",1,function() return tonumber(EPSILON_EDIT_MODE_SPACE) or 1 end,E.SetPivotSpace,
    "choice",nil,nil,{{1,"Local"},{0,"Global"}})
for i,axis in ipairs({"X","Y","Z"}) do
    add("Snapping","offset"..axis,"Grid position "..axis,0,function() return snap().positionAnchor[i] end,
        function(value) E.LiteControls.SetNumber("offset",i,value) end,"number",-1000000,1000000)
    add("Snapping","gridRotation"..axis,"Grid rotation "..axis,0,function() return snap()["gridRotation"..axis] end,
        function(value) E.LiteControls.SetGridRotation(value,i) end,"number",0,360)
end
engine("Snapping","gridDrag","EPSILON_EDIT_MODE_SNAPGRIDVIZ","Show grid while dragging",true)
snapValue("gridAlwaysOn","Always show the grid",false)
for _,axis in ipairs({"X","Y","Z"}) do snapValue("gridAxis"..axis,"Grid plane "..axis,axis=="Z") end
legacy("Snapping","vsnap","EPSILON_EDIT_MODE_VSNAP","Snap to corners while dragging",1)
legacy("Snapping","vrad","EPSILON_EDIT_MODE_VSNAPRAD","Corner snap reach (pixels)",22,8,80)
engine("Snapping","grabVertex","EPSILON_EDIT_MODE_GRABVSNAP","Corner snap while grabbing",true)
legacy("Snapping","targetAlignSnap90","EPSILON_EDIT_MODE_TARGET_ALIGN_SNAP_90","Keep quarter turns when matching",1)
add("Placement","contact","Rest objects on",2,function() return E.db.liteGrab.collisionPoint end,
    function(value) E.db.liteGrab.collisionPoint=value;publish() end,"choice",nil,nil,
    {{2,"Visible mesh"},{0,"Origin"},{3,"Collision mesh"}})
engine("Placement","wmoPivot","EPSILON_EDIT_MODE_WMOPIVOT","Rest buildings on their pivot",true)
add("Placement","spawnWithGrabInEditMode","Grab new spawns in Edit Mode",true,
    function() return E.db.spawnWithGrabInEditMode ~= false end,E.SpawnWithGrab.SetEnabledInEditMode)
add("Placement","spawnWithGrab","Grab new spawns outside Edit Mode",false,function() return E.db.spawnWithGrab end,E.SpawnWithGrab.SetEnabled)
add("Placement","pasteAtCopiedLocation","Paste at copied location",false,function() return E.db.pasteAtCopiedLocation==true end,
    function(value) E.db.pasteAtCopiedLocation=value==true end).help="A pasted object lands where it was copied from, with the same turn and scale, instead of on the cursor."
for _,item in ipairs({{"z","turn",0,360,-360,360},{"scale","scale",1,2,.001,50}}) do
    local key,title=item[1],item[2]
    add("Placement","random"..key,"Random "..title,false,
        function() local r=E.GrabTransform.Settings()[key];return r and r.enabled or false end,
        function(value) local r=E.GrabTransform.Settings()[key];if (r and r.enabled or false)~=value then E.GrabTransform.ToggleEnabled(key) end end)
    for index,bound in ipairs({"min","max"}) do
        add("Placement",key..bound,title.." "..(bound=="min" and "minimum" or "maximum"),item[index+2],
            function() local r=E.GrabTransform.Settings()[key];return r and r[bound] or item[index+2] end,
            function(value)
                local settings=E.GrabTransform.Settings()
                local r=settings[key] or {min=item[3],max=item[4],enabled=false}
                local valid,reason=E.GrabTransform.Range(key,bound=="min" and value or r.min,bound=="max" and value or r.max)
                if not valid then E.Feedback.Warning(reason);return false end
                valid.enabled=r.enabled;settings[key]=valid
            end,"number",item[5],item[6])
    end
end
add("Placement","wheelMode","Precision mode","standard",E.LiteControls.GetWheelMode,
    E.LiteControls.SetWheelMode,"choice",nil,nil,{{"standard","Standard"},{"precise","Precise"},{"custom","Custom"}})
local wheelTurn=add("Placement","wheelTurn","Turn per notch",15,E.LiteControls.GetWheelTurn,
    E.LiteControls.SetWheelTurn,"number",1,180)
wheelTurn.section="Mouse wheel";wheelTurn.order=405;wheelTurn.unit="deg";wheelTurn.onBar=true
wheelTurn.help="Choose Custom to edit the turn and scale per notch."
add("Placement","wheelScale","Scale per wheel notch",1.1,E.LiteControls.GetWheelScale,
    E.LiteControls.SetWheelScale,"number",1.001,2)
add("Movement & Camera","arrowDirectionSource","Arrows follow",0,
    function() return tonumber(EPSILON_EDIT_MODE_ARROW_DIRECTION_SOURCE) or 0 end,
    function(value)
        if E.SetDockOption then return E.SetDockOption("arrowDirectionSource",value) end
        E.SetSnapSetting("arrowDirectionSource","EPSILON_EDIT_MODE_ARROW_DIRECTION_SOURCE",value)
    end,"choice",nil,nil,{{0,"Camera"},{1,"Character"},{2,"Model"}})
option("Movement & Camera","smoothMoveSpeed","Glide speed (yards/sec)",4,.5,20)
for _,item in ipairs({{"Camera","Noclip camera"},{"WmoInteriors","Always show WMO interiors"},
    {"ExtendedZoom","Increase maximum camera zoom"},{"Movement","Noclip movement"}}) do
    local id=item[1]
    add("Movement & Camera",id,item[2],false,E.LiteNoclip[id.."Enabled"],E.LiteNoclip["Set"..id])
end
add("Movement & Camera","zoomMultiplier","Maximum zoom",2.5,E.LiteNoclip.ExtendedZoomMultiplier,
    E.LiteNoclip.SetExtendedZoomMultiplier,"number",1,5)
for _,item in ipairs({{"catalogueQuickCollectionAssign","Ctrl-click adds to a collection",true},
    }) do
    local id=item[1]
    local function catalogue() return _G.EpsilonGameobjectCatalogue end
    add("Catalogue",id,item[2],item[3],function()
        local c=catalogue();return c and c.GetOption and c.GetOption(id)
    end,function(value) local c=catalogue();if c and c.SaveOption then c.SaveOption(id,value) end end)
end
-- A percentage of the Medium tile, the size before this setting. The catalogue's Core.lua keeps
-- the same range and turns earlier Small/Medium/Large saves into 80, 100 and 120.
local tileSize=add("Catalogue","catalogueTileSize","Tile size",100,function()
    local c=_G.EpsilonGameobjectCatalogue;return c and c.GetOption and c.GetOption("catalogueTileSize") or 100
end,function(value) local c=_G.EpsilonGameobjectCatalogue;if c and c.SaveOption then return c.SaveOption("catalogueTileSize",value) end end,
    "number",70,140)
tileSize.unit="%";tileSize.slider=true;tileSize.sliderStep=5
add("Interface","windowScale","Edit Mode windows",1,function() return E.db.liteWindowScale or 1 end,function(value)
    if not E.LayoutFrames then E.db.liteWindowScale=value;EpsilonEditModeBar:SetScale(value);return true end
    local ok=E.LayoutFrames.SetScale(value)
    if E.DockSettings then E.DockSettings.ApplyScale() end
    return ok
end,"number",.5,2).percent=100
option("Interface","hideUI","Hide the game UI in Edit Mode",true)
for i,item in ipairs({{"hideTRPToolbar","trpToolbar","Hide Total RP 3 toolbar"},
    {"hideArcanumBooks","arcanumBooks","Hide Arcanum quick-cast books"}}) do
    local key=item[2]
    local row=option("Interface",item[1],item[3],false)
    row.help="While in Edit Mode. Keeps the addon's normal visibility preferences."
    row.visibleWhen=function() return E.AddonVisibility and E.AddonVisibility.Available(key) end
    row.condition=function() return row.visibleWhen() and E.GetDockOption("hideUI")==true end
end
for _,item in ipairs({{"hideActionBars","Action bars",true},{"hidePlayerFrame","Player frame",false},{"hideTargetFrame","Target frame",false},
    {"hideMinimap","Minimap",false},{"hideAuras","Buffs and debuffs",false},{"hideChat","Chat frames",false},{"hideAddonFrames","Other addons' panels",false}}) do
    option("Interface",item[1],"Hide "..item[2],item[3])
end
option("Experimental","nonUniformScale","Scale one axis (local preview only)",false)
-- The number by the pivot while a gizmo handle is dragged (Options.lua gizmoReadout,
-- EPSILON_EDIT_MODE_GIZMO_READOUT): off by default.
option("Select and the gizmo","gizmoReadout","Show how far the gizmo moved, turned or scaled",false)
-- The gizmo's look (Options.lua gizmoStyle, EPSILON_EDIT_MODE_GIZMO_STYLE): Modern by default, or
-- Simple, the classic thin lines. Only the drawing changes.
option("Select and the gizmo","gizmoStyle","Gizmo style",0,nil,nil,{{0,"Modern"},{1,"Simple"}})
for _,item in ipairs({{"None","No modifier"},{"Shift","Shift"},{"Ctrl","Ctrl"},{"Alt","Alt"}}) do
    option("Keys","numberRowAllow"..item[1],"Pass number row: "..item[2],false)
end
-- The registry keeps legacy IDs as controller aliases. Retired presentations are
-- searchable through their live replacement's terms and never reset twice.
function Config.Find(id)
    for _,row in ipairs(Config.rows) do if row.id==id then return row end end
end
-- Older page names, from links and earlier layouts, open the page their settings moved to.
Config.pageAliases={
    Editing="Gizmo and snapping",Appearance="Hover and selection",Interface="Windows and buttons",
    ["Select and the gizmo"]="Gizmo and snapping",Snapping="Gizmo and snapping",
    Placement="New objects",["Grab and placing"]="New objects",["Movement & Camera"]="Noclip and camera",
    General="Undo",Paint="Hover and selection",["Selection & Hover"]="Hover and selection",
    ["Origin Markers"]="Origin markers",Keys=KEY_PAGES.edit,Keybindings=KEY_PAGES.edit,
    ["Edit Mode keybindings"]=KEY_PAGES.edit,["Game keybindings"]=KEY_PAGES.game,
}
local function paint() return E.PaintBehavior and E.PaintBehavior.Preferences() end
local function paintSet(key,value) return E.PaintBehavior and E.PaintBehavior.Set(key,value) end
local function runtime() return E.LayoutsRuntime end
local pivotPoint=add("Select and the gizmo","pivotPoint","Pivot point",0,function()
    local r=runtime();return r and r.PivotState().mode or 0
end,function(value) local r=runtime();return r and r.SetPivot(value) end,"choice",nil,nil,{{0,"Origin"},{1,"Box center"},{2,"Mesh bottom"}})
add("Snapping","moveMode","Move","uniform",function() return E.LayoutsSnapping.Snapshot().mode end,
    function(v) return E.LayoutsSnapping.SetMode(v) end,"choice",nil,nil,{{"dynamic","Dynamic"},{"uniform","Static"}})
add("Snapping","moveScale","Of the selection's size",1,function() return E.LayoutsSnapping.Snapshot().scale end,
    function(v) return E.LayoutsSnapping.SetScale(v) end,"choice",nil,nil,{{.25,"0.25×"},{.5,"0.5×"},{1,"1×"}})
-- The Snapping popover's Fixed grid fields and Set From Selection share one row; it has no value
-- of its own (the id is kept from when a Set Manually button opened the fields).
add("Snapping","setManually","Fixed grid position and rotation",nil,nil,nil,"fields")
add("Snapping","gridShow","Show the grid","snapping",function() return E.LayoutsSnapping.GridShow() end,
    function(v) return E.LayoutsSnapping.SetGridShow(v) end,"choice",nil,nil,{{"off","Off"},{"snapping","Snapping"},{"always","Always"}})
add("Snapping","gridSurface","Grid placement","surface",function() return E.LayoutsSnapping.GridProjection() end,
    function(v) return E.LayoutsSnapping.SetGridProjection(v) end,"choice",nil,nil,{{"surface","Surface"},{"plane","Plane"}})
-- Height while placing from the Catalogue or carrying with Grab, with Snap on. It lives in the
-- Snapping popover, under Turn.
local placementHeight=add("Snapping","placementHeight","Height","grid",function() return E.LayoutsSnapping.PlacementHeight() end,
    function(v) return E.LayoutsSnapping.SetPlacementHeight(v) end,"choice",nil,nil,{{"grid","Grid"},{"surface","Surface"}})
placementHeight.section,placementHeight.onBar="Steps",true
placementHeight.help="With Snap on, while you place from the Catalogue or carry with Grab. Grid: the grid sets the height as well. "..
    "Surface: the object rests on the surface under it, and the grid lines it up only across."
placementHeight.keywords="rest on top surface ground floor height vertical grab carry place catalogue"
add("Snapping","gridPlanes","Grid planes",{false,false,true},function()
    return {snap().gridAxisX,snap().gridAxisY,snap().gridAxisZ}
end,function(axis)
    if type(axis)=="table" then
        for i,a in ipairs({"X","Y","Z"}) do snap()["gridAxis"..a]=axis[i]==true end
        publish();return true
    end
    if axis~="X" and axis~="Y" and axis~="Z" then return false end
    local row=Config.Find("gridAxis"..axis)
    if not row then return false end
    row.set(not row.get());return true
end,"planes")
local axesRow=add("Snapping","moveSteps","Move steps",{1,1,1},function() return snap().step end,
    function(value)
        if type(value)~="table" then return false end
        for i=1,3 do if not E.LiteControls.SetNumber("step",i,value[i]) then return false end end
        return true
    end,"axes",0,50000)
axesRow.ids={"stepX","stepY","stepZ"}
local sample=add("Snapping","setLines","Take a new sample from the selection","Set From Selection",function()
    return "Set From Selection"
end,function() return E.LayoutsSnapping and E.LayoutsSnapping.SampleSelection() end,"action")
sample.condition=function() return E.LiteActions and E.LiteActions.Target()~=nil end
local sampleText=add("Snapping","sampleName","Last sample",nil,function()
    return E.LayoutsSnapping and E.LayoutsSnapping.SampleText() or "At the world origin"
end,nil,"note")
sampleText.section="Grid";sampleText.order=120.5
-- The bar's Spawn menu: each new object's turn and scale, as today (Camera, 1×), Fixed or Random.
for _,item in ipairs({{"randomTurn","z",0,360,-360,360,"Camera"},{"randomScale","scale",1,2,.001,50,"1×"}}) do
    local id,key=item[1],item[2]
    local defaults={enabled=false,min=item[3],max=item[4]}
    local row=add("Grab and placing",id,id=="randomTurn" and "Turn" or "Scale",defaults,
        function() return E.GrabTransform.Settings()[key] or defaults end,
        function(request)
            local ok,reason=E.GrabTransform.Apply(key,request)
            if not ok and reason then E.Feedback.Warning(reason) end
            return ok==true
        end,"spawn",item[5],item[6])
    row.spawnKey,row.offLabel=key,item[7]
end
add("Paint","paintMode","Paint with","tint",function() local p=paint();return p and p.mode or "tint" end,
    function(value) return paintSet("mode",value) end,"choice",nil,nil,{{"tint","Tint"},{"overlay","Overlay"},{"spell","Spell"}})
add("Paint","paintColor","Color",0xD8F0FF,function()
    local p=paint() or {r=216/255,g=240/255,b=1}
    return math.floor(p.r*255+.5)*65536+math.floor(p.g*255+.5)*256+math.floor(p.b*255+.5)
end,function(value)
    if not E.PaintBehavior then return false end
    paintSet("r",math.floor(value/65536)%256/255);paintSet("g",math.floor(value/256)%256/255);paintSet("b",value%256/255)
    return true
end,"color")
for _,item in ipairs({{"saturation",100,{{20,"20%"},{40,"40%"},{60,"60%"},{80,"80%"},{100,"100%"}}},
    {"transparency",0,{{0,"0%"},{20,"20%"},{40,"40%"},{60,"60%"},{80,"80%"},{100,"100%"}}}}) do
    local key=item[1]
    add("Paint",key,key,item[2],function() local p=paint();return p and p[key] or item[2] end,
        function(value) return paintSet(key,value) end,"choice",nil,nil,item[3])
end
add("Paint","spellId","Spell ID",0,function() local p=paint();return p and p.spellID or 0 end,
    function(value)
        local id=tonumber(value)
        if not id or id~=math.floor(id) or id<0 or id>2147483647 then return false end
        return paintSet("spellID",id)
    end,"text")
local favorites=add("Paint","spellFavorites","Favorite spells","Favorite spells",function() return "Favorite spells" end,
    function() return E.PaintBehavior and E.PaintBehavior.ToggleSpells() end,"action")
favorites.help="Save spells with a name, then choose a favorite from the Spell menu."
add("Paint","pickUp","Pick up another object's paint","Pick up",function() return "Pick up" end,function()
    return E.PaintBehavior and E.PaintBehavior.SetPickup(true)
end,"action")
local eraser=add("Paint","paintEraser","Eraser",false,
    function() return E.PaintBehavior and E.PaintBehavior.GetErase() or false end,
    function(value) E.PaintBehavior.SetErase(value);return true end)
eraser.section="Paint";eraser.order=511;eraser.onBar=true
eraser.help="Click an object to remove tint and spell effects. Turns off when you leave Paint."
eraser.condition=function() return E.IsEditMode() and E.PaintBehavior~=nil and E.PaintBehavior.armed==true end
eraser.disabledReason="Choose Paint to use the eraser."
local picking=add("Hover and selection","pickingRules","What a click can pick","Open filter",function() return "Open filter" end,
    function() return E.BarMenus and E.BarMenus.Open and E.BarMenus.Open("filter") end,"action")
picking.section="Picking";picking.help="Categories and collections a click passes through. The Filter chip uses these same rules.";picking.onBar=true;picking.order=790

for _,item in ipairs({{"gridPositionOnly","Sample position only","Position only","SetFromSelected"},
    {"gridRotationOnly","Sample rotation only","Rotation only","GridRotationFromSelected"},
    {"resetWorldGrid","Reset fixed position and rotation","Reset to world","ResetGrid"}}) do
    local method=item[4]
    local row=add("Snapping",item[1],item[2],item[3],function() return item[3] end,
        function() return E.LiteControls[method]() end,"action")
    row.section="More grid actions";row.order=599;row.noReset=true
    -- Removed from Settings. The LiteControls actions stay for other callers.
    row.retired="Removed from Settings."
end
for _,item in ipairs({{"resetWorldKeys","Reset Edit Mode keys","Reset keys","ResetBindings",KEY_PAGES.edit,"Defaults",
        "Puts every Edit Mode key back to its default."},
    {"openGameKeys","These keys also appear in the game's Key Bindings, under Edit Mode.","Open Key Bindings",
        "OpenLiteKeybindings",KEY_PAGES.game,"In the game's Key Bindings",
        "Opens the game's Key Bindings at Edit Mode's keys, where every key and mouse button can be set."}}) do
    local method=item[4]
    local row=add(item[5],item[1],item[2],item[3],function() return item[3] end,
        function() if E[method] then return E[method]() end;return false end,"action")
    row.tip=item[7]
    -- After every key section and the number row.
    row.section=item[6];row.order=4100;row.noReset=true
end
local scaleNote=add("Interface","windowScaleLimit","UI scale limit",nil,function()
    if E.LayoutFrames then
        local effective,cap=E.LayoutFrames.Scale()
        if effective<(tonumber(E.db.liteWindowScale) or 1)-.0001 then
            return ("Showing %d%% so the bar fits this screen. Saved scale: %d%%."):format(math.floor(effective*100+.5),math.floor(E.db.liteWindowScale*100+.5))
        end
    end
    return "The game's UI Scale also applies. The world and chat keep their size."
end,nil,"note")
scaleNote.noReset=true

add("Interface","nudgeHints","Nudge keys in the hints",true,function() return E.LayoutFrames.Preferences().nudgeHints~=false end,
    function(value) E.LayoutFrames.Preferences().nudgeHints=not not value end,"toggle")
-- Retail player housing's editor sounds (HousingSounds.lua). They play on the Sound Effects
-- channel, so the game's Sound Effects switch and volume set how loud they are.
add("Interface","housingSounds","Housing sounds",true,function() return E.HousingSounds==nil or E.HousingSounds.Enabled() end,
    function(value) return E.HousingSounds and E.HousingSounds.SetEnabled(enabled(value)) end,"toggle")
-- The Edit Mode button, the house near the top of the screen (GizmoDial.lua). Edit Mode's button in
-- the Epsilon tray shows or hides it too: both write the same saved setting, and the button refreshes
-- this switch. The Gizmo Dial's key works either way.
add("Interface","gizmoDial","Show the Edit Mode button",true,function() return E.GizmoDial==nil or not E.GizmoDial.IsHidden() end,
    function(value) return E.GizmoDial==nil or E.GizmoDial.SetHidden(not enabled(value)) end,"toggle")
-- The Move, Rotate and Scale buttons under the gizmo (GizmoToolRow.lua): shown outside Edit Mode
-- (on) and in it (on), fading until the pointer comes near (on), and how far under the gizmo they
-- sit (GizmoToolRow.DISTANCE_*: 0 to 40 UI units, 4 by default).
local function toolRowShown() return E.GizmoToolRow==nil or E.GizmoToolRow.Enabled() end
add("Interface","gizmoToolRowOutside","Show outside Edit Mode",true,
    function() return E.GizmoToolRow==nil or E.GizmoToolRow.ShowsOutside() end,
    function(value) return E.GizmoToolRow==nil or E.GizmoToolRow.SetShowsOutside(enabled(value)) end,"toggle")
add("Interface","gizmoToolRowInside","Show in Edit Mode",true,
    function() return E.GizmoToolRow==nil or E.GizmoToolRow.ShowsInside() end,
    function(value) return E.GizmoToolRow==nil or E.GizmoToolRow.SetShowsInside(enabled(value)) end,"toggle")
local toolRowFade=add("Interface","gizmoToolRowFade","Fade them until the pointer comes near",true,
    function() return E.GizmoToolRow==nil or E.GizmoToolRow.Fades() end,
    function(value) return E.GizmoToolRow==nil or E.GizmoToolRow.SetFades(enabled(value)) end,"toggle")
toolRowFade.condition=toolRowShown
local toolRowDistance=add("Interface","gizmoToolRowDistance","Distance from the gizmo",4,
    function() return E.GizmoToolRow and E.GizmoToolRow.Distance() or 4 end,
    function(value) return E.GizmoToolRow==nil or E.GizmoToolRow.SetDistance(value) end,"number",0,40)
toolRowDistance.slider=true;toolRowDistance.sliderStep=1;toolRowDistance.condition=toolRowShown
-- One height for every tool (off): the runtime puts the buttons under the farthest any of the three
-- tools reaches, so switching tools never moves them.
local toolRowSteady=add("Interface","gizmoToolRowSteady","Keep the same height for every tool",false,
    function() return E.GizmoToolRow~=nil and E.GizmoToolRow.SteadyHeight() end,
    function(value) return E.GizmoToolRow==nil or E.GizmoToolRow.SetSteadyHeight(enabled(value)) end,"toggle")
toolRowSteady.condition=toolRowShown
Config.designRows={
    {id="nudgeHints",controller="nudgeHints",page="Interface",section="Layout",label="Nudge keys in the hints",help="While something is selected, the corner hints show the nudge keys under the selection\'s. Turn it off once you know them.",unit="",onBar=false,retired="",order=941},
    {id="gizmoDial",controller="gizmoDial",page="Interface",section="Edit Mode button",label="Show the Edit Mode button",help="",unit="",onBar=false,retired="",order=950},
    {id="gizmoToolRowOutside",controller="gizmoToolRowOutside",page="Interface",section="Gizmo tool buttons",label="Show outside Edit Mode",help="Move, Rotate and Scale buttons under the gizmo of the object you selected with a command.",unit="",onBar=false,retired="",order=951},
    {id="gizmoToolRowInside",controller="gizmoToolRowInside",page="Interface",section="Gizmo tool buttons",label="Show in Edit Mode",help="The same buttons under the gizmo while Edit Mode is open.",unit="",onBar=false,retired="",order=952},
    {id="gizmoToolRowFade",controller="gizmoToolRowFade",page="Interface",section="Gizmo tool buttons",label="Fade them until the pointer comes near",help="",unit="",onBar=false,retired="",order=953},
    {id="gizmoToolRowDistance",controller="gizmoToolRowDistance",page="Interface",section="Gizmo tool buttons",label="Distance from the gizmo",help="How far under the gizmo the buttons sit.",unit="",onBar=false,retired="",order=954},
    {id="gizmoToolRowSteady",controller="gizmoToolRowSteady",page="Interface",section="Gizmo tool buttons",label="Keep the same height for every tool",help="The buttons stay put when you switch between Move, Rotate and Scale, under the largest of the three.",unit="",onBar=false,retired="",order=955},
    {id="groupColor",controller="groupOutlineColor",page="Hover and selection",section="Outlines",label="Group color",help="Color of group outlines.",unit="",onBar=false,retired="",order=601},
    {id="keyDisband",controller="key:Select members",page="Keys",section="Selecting",label="Select members",help="Selects the group's members individually while keeping the saved group intact.",unit="",onBar=false,retired="",order=1092},
    {id="pivotPoint",controller="pivotPoint",page="Select and the gizmo",section="Gizmo",label="Pivot point",help="Where the object turns and sizes from. In the game, Pivot means the gizmo's orientation (Local or World).",unit="",onBar=true,retired="",order=10},
    {id="orientation",controller="pivot",page="Select and the gizmo",section="Gizmo",label="Gizmo turns with",help="The game calls this Pivot: Local or Global.",unit="",onBar=true,retired="",order=20},
    {id="gizmoReadout",controller="gizmoReadout",page="Select and the gizmo",section="Gizmo",label="Show how far the gizmo moved, turned or scaled",help="While you drag a handle, a number by the pivot shows the distance, the angle or the size.",unit="",onBar=false,retired="",order=25},
    {id="gizmoStyle",controller="gizmoStyle",page="Select and the gizmo",section="Gizmo",label="Gizmo style",help="Modern draws soft, glowing handles. Simple draws the classic thin lines. Only the look changes.",unit="",onBar=false,retired="",order=26},
    {id="matchTurns",controller="targetAlignSnap90",page="Select and the gizmo",section="Matching",label="Match rotation keeps",help="Press T, then click an object to match its rotation.",unit="",onBar=true,retired="",order=30},
    {id="arrowsFollow",controller="arrowDirectionSource",page="Select and the gizmo",section="Nudge keys",label="Nudge keys follow",help="Which way forward is for the nudge keys. Camera and Character use the gizmo arrows closest to that direction. Model always uses the gizmo's own arrows; forward is the model's front.",unit="",onBar=true,retired="",order=40},
    {id="glideSpeed",controller="smoothMoveSpeed",page="Select and the gizmo",section="Nudge keys",label="Glide speed",help="How fast a held nudge key glides the object.",unit="yd/s",onBar=true,retired="",order=50},
    {id="snap",controller="enabled",page="Snapping",section="Snap",label="Snap",help="Moves and turns go in steps. Hold Ctrl to flip it for one drag.",unit="",onBar=true,retired="",order=60},
    {id="snapType",controller="snapType",page="Snapping",section="Snap",label="Mode",help="Grid lands on fixed lines. Incremental steps from where the object starts.",unit="",onBar=true,retired="Grid: Incremental, or Fixed (a sample of the selection, or typed).",order=70},
    {id="moveStep",controller="moveStep",page="Snapping",section="Steps",label="Move step",help="Zero moves smoothly.",unit="yd",onBar=true,retired="",order=80},
    {id="perAxis",controller="perAxisExpanded",page="Snapping",section="Steps",label="A step per axis",help="Separate X, Y and Z steps; the Step field shows Mixed.",unit="",onBar=true,retired="Move steps always show all three, so uneven steps can be seen.",order=90},
    {id="stepX",controller="stepX",page="Snapping",section="Steps",label="X step",help="",unit="yd",onBar=true,retired="Move steps: each typed, or linked to the selection.",order=100},
    {id="stepY",controller="stepY",page="Snapping",section="Steps",label="Y step",help="",unit="yd",onBar=true,retired="Move steps: each typed, or linked to the selection.",order=110},
    {id="stepZ",controller="stepZ",page="Snapping",section="Steps",label="Z step",help="",unit="yd",onBar=true,retired="Move steps: each typed, or linked to the selection.",order=120},
    {id="moveSteps",controller="moveSteps",page="Snapping",section="Steps",label="Move steps",help="Linked axes follow the current selection's size. Unlinking keeps the displayed values.",unit="yd",onBar=true,retired="Replaced by Move: Dynamic or Uniform. The chains on single axes go.",order=130},
    {id="rotationStep",controller="rotationStep",page="Snapping",section="Steps",label="Turn step",help="A turn steps from the object's own angle, or to whole steps along lines set once.",unit="deg",onBar=true,retired="",order=140},
    {id="scaleStep",controller="scale",page="Snapping",section="Steps",label="Scale step",help="",unit="",onBar=true,retired="Removed: snapped scaling steps by Precision.",order=150},
    {id="stepsFrom",controller="snapType",page="Snapping",section="Grid",label="Grid",help="Fixed stays where it was set until the next sample.",unit="",onBar=true,retired="",order=160},
    {id="setLines",controller="setLines",page="Snapping",section="Grid",label="Take a new sample from the selection",help="The fixed grid takes the selection's position and turn.",unit="",onBar=true,retired="",order=170},
    {id="gridSize",controller="mode",page="Snapping",section="Grid",label="Grid size",help="Selected object size follows the selected object's dimensions; editing a step switches to Custom.",unit="",onBar=true,retired="Each move step's chain links it to the selection's size, axis by axis.",order=180},
    {id="gridAlign",controller="setLines",page="Snapping",section="Grid",label="Align grid to",help="Selected copies the selected object's position and rotation, and keeps them when you select another.",unit="",onBar=true,retired="Grid: Incremental, or Fixed (a sample of the selection, or typed).",order=190},
    {id="gridPosX",controller="offsetX",page="Snapping",section="Grid",label="Position X",help="",unit="yd",onBar=true,retired="",order=200},
    {id="gridPosY",controller="offsetY",page="Snapping",section="Grid",label="Position Y",help="",unit="yd",onBar=true,retired="",order=210},
    {id="gridPosZ",controller="offsetZ",page="Snapping",section="Grid",label="Position Z",help="",unit="yd",onBar=true,retired="",order=220},
    {id="gridRotX",controller="gridRotationX",page="Snapping",section="Grid",label="Rotation X",help="",unit="deg",onBar=true,retired="",order=230},
    {id="gridRotY",controller="gridRotationY",page="Snapping",section="Grid",label="Rotation Y",help="",unit="deg",onBar=true,retired="",order=240},
    {id="gridRotZ",controller="gridRotationZ",page="Snapping",section="Grid",label="Rotation Z",help="",unit="deg",onBar=true,retired="",order=250},
    {id="alignFromSelected",controller="setLines",page="Snapping",section="Grid",label="Align grid from selected",help="",unit="",onBar=true,retired="Set From Selection, under Grid.",order=260},
    {id="resetGrid",controller="setLines",page="Snapping",section="Grid",label="Reset the grid to the world",help="",unit="",onBar=true,retired="Typing the fixed grid's position and rotation, or a new sample.",order=270},
    {id="gridDrag",controller="gridDrag",page="Snapping",section="Grid display",label="Show the grid while dragging",help="",unit="",onBar=true,retired="Replaced by Show the grid: Off, Snapping or Always.",order=280},
    {id="gridAlways",controller="gridAlwaysOn",page="Snapping",section="Grid display",label="Always show the grid",help="Around the selected or grabbed object, even with Snap off.",unit="",onBar=true,retired="Replaced by Show the grid: Off, Snapping or Always.",order=290},
    {id="gridPlaneX",controller="gridAxisX",page="Snapping",section="Grid display",label="X plane (YZ)",help="",unit="",onBar=true,retired="Replaced by Grid planes, the corner of a room.",order=300},
    {id="gridPlaneY",controller="gridAxisY",page="Snapping",section="Grid display",label="Y plane (XZ)",help="",unit="",onBar=true,retired="Replaced by Grid planes, the corner of a room.",order=310},
    {id="gridPlaneZ",controller="gridAxisZ",page="Snapping",section="Grid display",label="Z plane (XY)",help="",unit="",onBar=true,retired="Replaced by Grid planes, the corner of a room.",order=320},
    {id="vsnap",controller="vsnap",page="Snapping",section="Vertices",label="Snap to vertices while dragging",help="Hold V to snap the dragged object to a vertex.",unit="",onBar=false,retired="",order=330},
    {id="vsnapReach",controller="vrad",page="Snapping",section="Vertices",label="Vertex reach",help="",unit="px",onBar=false,retired="",order=340},
    {id="cornerPivot",controller="cornerPivot",page="Snapping",section="Vertices",label="Click a vertex to pivot",help="",unit="",onBar=false,retired="Always available as a held gesture; no setting.",order=350},
    {id="grabVertex",controller="grabVertex",page="Snapping",section="Vertices",label="Vertex snap while grabbing",help="",unit="",onBar=false,retired="",order=360},
    {id="restOn",controller="contact",page="Grab and placing",section="Landing",label="Rest objects on",help="The point of the object that touches the surface. Collision mesh uses Origin when a model has none.",unit="",onBar=true,retired="",order=370},
    {id="wmoPivot",controller="wmoPivot",page="Grab and placing",section="Landing",label="Rest WMOs on their origin pivot",help="A building (WMO) touches down on its origin pivot instead of the lowest point of its mesh.",unit="",onBar=true,retired="",order=380},
    {id="surfaces",controller="rayflags",page="Grab and placing",section="Landing",label="Lands on",help="",unit="",onBar=false,retired="Removed: a carried object always lands on every solid surface.",order=390},
    {id="wheelNotch",controller="wheelMode",page="Grab and placing",section="Mouse wheel",label="Precision mode",help="How far each wheel notch turns or scales an object in Grab or while dragging a plane of the Move gizmo, and how fast held nudge keys go. While Snap is on, Snap's turn step replaces the turn; wheel scaling stays the same. R switches Standard and Precise.",unit="",onBar=true,retired="",order=400},
    {id="wheelScale",controller="wheelScale",page="Grab and placing",section="Mouse wheel",label="Scale per notch",help="Hold Alt and scroll to scale.",unit="x",onBar=true,retired="",order=410},
    {id="spawnGrabInEditMode",controller="spawnWithGrabInEditMode",page="Grab and placing",section="New objects",label="Grab new spawns in Edit Mode",help="In Edit Mode, a new object from the Catalogue, the hotbar or a spawn command follows the pointer until you click; Escape or right-click cancels. Off: it spawns at your feet.",unit="",onBar=false,retired="",order=419},
    {id="spawnGrab",controller="spawnWithGrab",page="Grab and placing",section="New objects",label="Grab new spawns outside Edit Mode",help="Outside Edit Mode, a new object from the Catalogue or a spawn command follows the pointer until you click; Escape or right-click cancels. Off: it spawns at your feet.",unit="",onBar=false,retired="",order=420},
    {id="randomTurn",controller="randomTurn",page="Grab and placing",section="New objects",label="Turn",help="",unit="deg",onBar=true,retired="",order=430},
    {id="randomScale",controller="randomScale",page="Grab and placing",section="New objects",label="Scale",help="",unit="×",onBar=true,retired="",order=440},
    {id="paintMode",controller="paintMode",page="Paint",section="Paint with",label="Paint with",help="A spell replaces tint or overlay, and tint or overlay replaces a spell.",unit="",onBar=true,retired="",order=450},
    {id="paintColor",controller="paintColor",page="Paint",section="Color",label="Color",help="The server keeps each channel in steps of 5 out of 100 (about 13 out of 255), so close colors come out the same.",unit="",onBar=true,retired="",order=460},
    {id="saturation",controller="saturation",page="Paint",section="Color",label="Saturation",help="Five notches, as on the game's slider: the server keeps steps of 20, and a tint needs at least 20.",unit="",onBar=true,retired="",order=470},
    {id="transparency",controller="transparency",page="Paint",section="Color",label="Transparency",help="Six notches, as on the game's slider: the server keeps steps of 20.",unit="",onBar=true,retired="",order=480},
    {id="spellId",controller="spellId",page="Paint",section="Spell",label="Spell ID",help="The server checks the ID. Remove clears the effect.",unit="",onBar=true,retired="",order=490},
    {id="spellFavorites",controller="spellFavorites",page="Paint",section="Spell",label="Favorite spells",help="",unit="",onBar=true,retired="",order=500},
    {id="pickUp",controller="pickUp",page="Paint",section="Pick up",label="Pick up another object's paint",help="Hold Alt, or press Pick up, then click an object.",unit="",onBar=true,retired="",order=510},
    {id="noclipCamera",controller="Camera",page="Noclip and camera",section="Noclip",label="Noclip camera",help="The camera passes through walls.",unit="",onBar=true,retired="",order=520},
    {id="noclipMovement",controller="Movement",page="Noclip and camera",section="Noclip",label="Noclip movement",help="Fly through world collision. Needs flight permission in this phase and turns Fly Mode on.",unit="",onBar=true,retired="",order=530},
    {id="wmoInteriors",controller="WmoInteriors",page="Noclip and camera",section="Seeing",label="Always show WMO interiors",help="Loaded interiors show from outside. Dense scenes may slow down.",unit="",onBar=true,retired="",order=540},
    {id="extendedZoom",controller="ExtendedZoom",page="Noclip and camera",section="Seeing",label="Farther camera zoom",help="",unit="",onBar=true,retired="",order=550},
    {id="zoomMax",controller="zoomMultiplier",page="Noclip and camera",section="Seeing",label="Maximum zoom",help="Times the normal limit, in quarter steps.",unit="x",onBar=true,retired="",order=560},
    {id="hoverName",controller="hoverTooltip",page="Hover and selection",section="Hover",label="Show the hovered object's name",help="",unit="",onBar=false,retired="",order=570},
    {id="hideBrackets",controller="hideTooltipBrackets",page="Hover and selection",section="Hover",label="Hide text in [brackets]",help="",unit="",onBar=false,retired="",order=580},
    {id="hoverColor",controller="hoverOutlineColor",page="Hover and selection",section="Outlines",label="Hover color",help="",unit="",onBar=false,retired="",order=590},
    {id="selectColor",controller="selectedOutlineColor",page="Hover and selection",section="Outlines",label="Selection color",help="",unit="",onBar=false,retired="",order=600},
    {id="glowOpacity",controller="nativeGlowOutlineAlpha",page="Hover and selection",section="Outlines",label="Glow opacity",help="",unit="%",onBar=false,retired="",order=610},
    {id="bodyBright",controller="nativeGlowBodyIntensity",page="Hover and selection",section="Outlines",label="Body brightness",help="",unit="%",onBar=false,retired="",order=620},
    {id="origins",controller="origins",page="Origin markers",section="Markers",label="Show origin markers",help="Its key, O unless you changed it, shows or hides them. Click a marker to pick its object.",unit="",onBar=true,retired="",order=630},
    {id="originScope",controller="originScope",page="Origin markers",section="Markers",label="Markers on",help="No collision mesh: objects you walk through, like plants and effects. All objects: everything nearby.",unit="",onBar=true,retired="",order=635},
    {id="originFade",controller="originDistanceFade",page="Origin markers",section="Fade",label="Fade with distance",help="",unit="",onBar=false,retired="",order=640},
    {id="fadeStart",controller="originFadeStart",page="Origin markers",section="Fade",label="Fully visible up to",help="",unit="yd",onBar=false,retired="",order=650},
    {id="fadeEnd",controller="originFadeEnd",page="Origin markers",section="Fade",label="Hidden past",help="",unit="yd",onBar=false,retired="",order=660},
    {id="cursorFade",controller="originCursorFade",page="Origin markers",section="Pointer",label="Brighten near the pointer",help="",unit="",onBar=false,retired="",order=670},
    {id="cursorReach",controller="originCursorRadius",page="Origin markers",section="Pointer",label="Pointer reach",help="",unit="px",onBar=false,retired="",order=680},
    {id="idleOpacity",controller="originCursorBaseAlpha",page="Origin markers",section="Pointer",label="Opacity away from the pointer",help="",unit="%",onBar=false,retired="",order=690},
    {id="historyLimit",controller="historyLimit",page="General",section="Undo",label="Undo history",help="Lowering it drops the oldest actions.",unit="actions",onBar=false,retired="",order=700},
    {id="keepCamera",controller="keepcamera",page="General",section="Keep on after Edit Mode closes",label="Noclip camera",help="",unit="",onBar=false,retired="",order=710},
    {id="keepMovement",controller="keepmovement",page="General",section="Keep on after Edit Mode closes",label="Noclip movement",help="",unit="",onBar=false,retired="",order=720},
    {id="keepInteriors",controller="keepwmoInteriors",page="General",section="Keep on after Edit Mode closes",label="WMO interiors",help="",unit="",onBar=false,retired="",order=730},
    {id="keepZoom",controller="keepextendedZoom",page="General",section="Keep on after Edit Mode closes",label="Farther camera zoom",help="",unit="",onBar=false,retired="",order=740},
    {id="keepTools",controller="keeptools",page="Select and the gizmo",section="Gizmo",label="Show the gizmo outside Edit Mode",help="The gizmo and its keys stay on after Edit Mode closes, on the object you select with a command. The Gizmo Dial's Gizmo option and /editmode gizmo set the same switch.",unit="",onBar=false,retired="",order=750},
    {id="keepSpawn",controller="keepspawnWithGrab",page="General",section="Keep on after Edit Mode closes",label="Grab new spawns",help="",unit="",onBar=false,retired="Removed from Settings: Grab new spawns outside Edit Mode works on its own, and the Gizmo Dial's Grab switch sets it.",order=760},
    {id="ctrlCollect",controller="catalogueQuickCollectionAssign",page="Catalogue",section="Catalogue",label="Ctrl-click adds to a collection",help="",unit="",onBar=false,retired="",order=770},
    {id="windowScale",controller="windowScale",page="Interface",section="Size",label="UI scale",help="Scales every Edit Mode frame (the bar, hotbar, hints, inspector, Catalogue and windows) on top of the game's UI Scale, which they already follow. The world keeps its size.",unit="%",onBar=false,retired="",order=790},
    {id="layoutBar",controller="layoutBar",page="Interface",section="Layout",label="Bar",help="",unit="",onBar=false,retired="Managed from the Layout window when frames are unlocked.",order=800},
    {id="layoutPlace",controller="layoutPlace",page="Interface",section="Layout",label="Place",help="",unit="",onBar=false,retired="Managed from the Layout window when frames are unlocked.",order=810},
    {id="layoutHints",controller="layoutHints",page="Interface",section="Layout",label="Hints",help="",unit="",onBar=false,retired="Managed from the Layout window when frames are unlocked.",order=820},
    {id="layoutSide",controller="layoutSide",page="Interface",section="Layout",label="Hint side",help="",unit="",onBar=false,retired="Managed from the Layout window when frames are unlocked.",order=830},
    {id="layoutHotbar",controller="layoutHotbar",page="Interface",section="Layout",label="Object hotbar",help="",unit="",onBar=false,retired="Managed from the Layout window when frames are unlocked.",order=840},
    {id="layoutFrames",controller="layoutFrames",page="Interface",section="Layout",label="Frames",help="",unit="",onBar=false,retired="Managed from the Layout window when frames are unlocked.",order=850},
    {id="layoutReset",controller="layoutReset",page="Interface",section="Layout",label="Put the frames back",help="",unit="",onBar=false,retired="Managed from the Layout window when frames are unlocked.",order=860},
    {id="hideUI",controller="hideUI",page="Interface",section="Game UI",label="Hide the game UI in Edit Mode",help="",unit="",onBar=false,retired="",order=870},
    {id="hideActionBars",controller="hideActionBars",page="Interface",section="Game UI",label="Hide action bars",help="",unit="",onBar=false,retired="",order=880},
    {id="hidePlayerFrame",controller="hidePlayerFrame",page="Interface",section="Game UI",label="Hide player frame",help="",unit="",onBar=false,retired="",order=890},
    {id="hideTargetFrame",controller="hideTargetFrame",page="Interface",section="Game UI",label="Hide target frame",help="",unit="",onBar=false,retired="",order=900},
    {id="hideMinimap",controller="hideMinimap",page="Interface",section="Game UI",label="Hide minimap",help="",unit="",onBar=false,retired="",order=910},
    {id="hideAuras",controller="hideAuras",page="Interface",section="Game UI",label="Hide buffs and debuffs",help="",unit="",onBar=false,retired="",order=920},
    {id="hideChat",controller="hideChat",page="Interface",section="Game UI",label="Hide chat frames",help="",unit="",onBar=false,retired="",order=930},
    {id="hideAddonFrames",controller="hideAddonFrames",page="Interface",section="Game UI",label="Hide other addons' panels",help="",unit="",onBar=false,retired="",order=940},
    {id="housingSounds",controller="housingSounds",page="Interface",section="Sounds",label="Housing sounds",help="",unit="",onBar=false,retired="",order=960},
    {id="keyBeh0",controller="key:Select",page="Keys",section="Behaviors",label="Select",help="",unit="",onBar=false,retired="",order=950},
    {id="keyBeh1",controller="key:Grab",page="Keys",section="Behaviors",label="Grab",help="",unit="",onBar=false,retired="",order=960},
    {id="keyBeh2",controller="key:Clean Up",page="Keys",section="Behaviors",label="Clean Up",help="",unit="",onBar=false,retired="",order=970},
    {id="keyBeh3",controller="key:Paint",page="Keys",section="Behaviors",label="Paint",help="",unit="",onBar=false,retired="",order=980},
    {id="keyToo0",controller="key:Move",page="Keys",section="Tools",label="Move",help="",unit="",onBar=false,retired="",order=990},
    {id="keyToo1",controller="key:Rotate",page="Keys",section="Tools",label="Rotate",help="",unit="",onBar=false,retired="",order=1000},
    {id="keyToo2",controller="key:Scale",page="Keys",section="Tools",label="Scale",help="",unit="",onBar=false,retired="",order=1010},
    {id="keyToo3",controller="key:Cycle the gizmo",page="Keys",section="Tools",label="Cycle the gizmo",help="",unit="",onBar=false,retired="",order=1020},
    {id="keyToo4",controller="key:Local or World",page="Keys",section="Tools",label="Local or World",help="",unit="",onBar=false,retired="",order=1030},
    {id="keySel0",controller="key:Box select (hold)",page="Keys",section="Selecting",label="Box select (hold)",help="",unit="",onBar=false,retired="",order=1040},
    {id="keySel1",controller="key:Lasso select (hold)",page="Keys",section="Selecting",label="Lasso select (hold)",help="",unit="",onBar=false,retired="",order=1050},
    {id="keySel2",controller="key:Select the group",page="Keys",section="Selecting",label="Select the group",help="",unit="",onBar=false,retired="",order=1060},
    {id="keySel3",controller="key:Deselect",page="Keys",section="Selecting",label="Deselect",help="",unit="",onBar=false,retired="",order=1070},
    {id="keySel4",controller="key:Delete",page="Keys",section="Selecting",label="Delete",help="",unit="",onBar=false,retired="",order=1080},
    {id="keySel5",controller="key:Copy",page="Keys",section="Selecting",label="Copy",help="",unit="",onBar=false,retired="",order=1090},
    {id="keySel6",controller="key:Paste",page="Keys",section="Selecting",label="Paste",help="",unit="",onBar=false,retired="",order=1100},
    {id="keySel7",controller="key:Undo",page="Keys",section="Selecting",label="Undo",help="",unit="",onBar=false,retired="",order=1110},
    {id="keySel8",controller="key:Redo",page="Keys",section="Selecting",label="Redo",help="",unit="",onBar=false,retired="",order=1120},
    {id="keyGra0",controller="key:Cycle the wheel notch",page="Keys",section="Grabbing",label="Cycle the wheel notch",help="",unit="",onBar=false,retired="",order=1130},
    {id="keyGra1",controller="key:Spawn turn on or off",page="Keys",section="Grabbing",label="Spawn turn on or off",help="",unit="",onBar=false,retired="",order=1140},
    {id="keyGra2",controller="key:Spawn scale on or off",page="Keys",section="Grabbing",label="Spawn scale on or off",help="",unit="",onBar=false,retired="",order=1150},
    {id="keySna0",controller="key:Snap on or off",page="Keys",section="Snapping",label="Snap on or off",help="",unit="",onBar=false,retired="",order=1160},
    {id="keySna1",controller="key:Align grid from selected",page="Keys",section="Snapping",label="Align grid from selected",help="",unit="",onBar=false,retired="",order=1170},
    {id="keySna2",controller="key:Snap to a vertex (hold)",page="Keys",section="Snapping",label="Snap to a vertex (hold)",help="",unit="",onBar=false,retired="",order=1180},
    {id="keySna3",controller="key:Match rotation (hold)",page="Keys",section="Snapping",label="Match rotation (hold)",help="",unit="",onBar=false,retired="",order=1190},
    {id="keyNud0",controller="key:Move forward",page="Keys",section="Nudging",label="Move forward",help="",unit="",onBar=false,retired="",order=1200},
    {id="keyNud1",controller="key:Move back",page="Keys",section="Nudging",label="Move back",help="",unit="",onBar=false,retired="",order=1210},
    {id="keyNud2",controller="key:Move left",page="Keys",section="Nudging",label="Move left",help="",unit="",onBar=false,retired="",order=1220},
    {id="keyNud3",controller="key:Move right",page="Keys",section="Nudging",label="Move right",help="",unit="",onBar=false,retired="",order=1230},
    {id="keyNud4",controller="key:Move up",page="Keys",section="Nudging",label="Move up",help="",unit="",onBar=false,retired="",order=1240},
    {id="keyNud5",controller="key:Move down",page="Keys",section="Nudging",label="Move down",help="",unit="",onBar=false,retired="",order=1250},
    {id="keyNud6",controller="key:Turn left",page="Keys",section="Nudging",label="Turn left",help="",unit="",onBar=false,retired="",order=1260},
    {id="keyNud7",controller="key:Turn right",page="Keys",section="Nudging",label="Turn right",help="",unit="",onBar=false,retired="",order=1270},
    {id="keyNud8",controller="key:Scale down",page="Keys",section="Nudging",label="Scale down",help="",unit="",onBar=false,retired="",order=1280},
    {id="keyNud9",controller="key:Scale up",page="Keys",section="Nudging",label="Scale up",help="",unit="",onBar=false,retired="",order=1290},
    {id="keyCam0",controller="key:Noclip movement",page="Keys",section="Camera and windows",label="Noclip movement",help="",unit="",onBar=false,retired="",order=1300},
    {id="keyCam1",controller="key:Noclip camera",page="Keys",section="Camera and windows",label="Noclip camera",help="",unit="",onBar=false,retired="",order=1310},
    {id="keyCam2",controller="key:WMO interiors",page="Keys",section="Camera and windows",label="WMO interiors",help="",unit="",onBar=false,retired="",order=1320},
    {id="keyCam3",controller="key:Catalogue (a tap)",page="Keys",section="Camera and windows",label="Catalogue (a tap)",help="",unit="",onBar=false,retired="",order=1330},
    {id="keyCam4",controller="key:Nearby",page="Keys",section="Camera and windows",label="Nearby",help="",unit="",onBar=false,retired="",order=1340},
    {id="modCopy",controller="key:Copy, and keep placing",page="Keys",section="Modifier keys",label="Copy, and keep placing",help="",unit="",onBar=false,retired="",order=1350},
    {id="modSnap",controller="key:Flip snapping while held",page="Keys",section="Modifier keys",label="Flip snapping while held",help="",unit="",onBar=false,retired="",order=1360},
    {id="modScale",controller="key:Scroll to scale while grabbing",page="Keys",section="Modifier keys",label="Scroll to scale while grabbing",help="",unit="",onBar=false,retired="",order=1370},
    {id="rowNone",controller="numberRowAllowNone",page="Keys",section="Pass the number row to the game",label="No modifier",help="Lets the number row reach your action bars with this modifier.",unit="",onBar=false,retired="",order=1380},
    {id="rowShift",controller="numberRowAllowShift",page="Keys",section="Pass the number row to the game",label="Shift",help="Lets the number row reach your action bars with this modifier.",unit="",onBar=false,retired="",order=1390},
    {id="rowCtrl",controller="numberRowAllowCtrl",page="Keys",section="Pass the number row to the game",label="Ctrl",help="Lets the number row reach your action bars with this modifier.",unit="",onBar=false,retired="",order=1400},
    {id="rowAlt",controller="numberRowAllowAlt",page="Keys",section="Pass the number row to the game",label="Alt",help="Lets the number row reach your action bars with this modifier.",unit="",onBar=false,retired="",order=1410},
    {id="nonUniform",controller="nonUniformScale",page="Experimental",section="Experimental",label="Scale one axis (on your screen only)",help="A local preview, discarded when you deselect.",unit="",onBar=false,retired="Removed: one-axis scaling stays off.",order=1420},
    {id="m2Fix",controller="m2Fix",page="Experimental",section="Experimental",label="Keep moved models visible",help="",unit="",onBar=false,retired="Moved models refresh world visibility automatically; no setting.",order=1430},
    {id="moveMode",controller="moveMode",page="Snapping",section="Steps",label="Move",help="Dynamic: the steps follow the selection's size. Static: steps you set, one on every axis or one for each axis.",unit="",onBar=true,retired="",order=211},
    {id="moveScale",controller="moveScale",page="Snapping",section="Steps",label="Of the selection's size",help="The move steps are this much of the selection's size. The wheel over the Snap chip steps it.",unit="",onBar=true,retired="",order=212},
    {id="setManually",controller="setManually",page="Snapping",section="Grid",label="Fixed grid position and rotation",help="Type the fixed grid's position and rotation, in world coordinates, or take them from the selection.",unit="",onBar=true,retired="",order=341},
    {id="gridShow",controller="gridShow",page="Snapping",section="Grid display",label="Show the grid",help="Snapping: while you move with Snap on. Always: around the selection, even with Snap off.",unit="",onBar=true,retired="",order=431},
    {id="gridSurface",controller="gridSurface",page="Snapping",section="Grid display",label="Grid placement",help="Surface follows visible floors, walls and objects. Plane follows the selection, including in the air.",unit="",onBar=true,retired="",order=431.5},
    {id="gridPlanes",controller="gridPlanes",page="Snapping",section="Grid display",label="Grid planes",help="A click on a plane shows or hides its grid.",unit="",onBar=true,retired="",order=432},
}
-- A section note says once what every row in its section shares. It shows under the heading,
-- and a row with no help of its own uses it as its tooltip.
Config.sectionNotes={
    ["Keep on after Edit Mode closes"]="If one of these is on when you leave Edit Mode, it keeps running. None of them turns anything on.",
    ["Pass the number row to the game"]="While Edit Mode is open, number row keys it doesn't use are kept from your action bars. Tick a modifier to let them through with it held.",
}
Config.descriptions={
    ["Hover and selection"]="The name shown over a hovered object, and the outlines and glow on hovered, selected and grouped objects.",
    ["Gizmo and snapping"]="The gizmo, the Move, Rotate and Scale buttons under it, and vertex snapping. Snap steps and the grid are in the bar's Snapping menu.",
    ["New objects"]="Where objects go when you spawn them or paste them.",
    Catalogue="The Catalogue window's previews and collections.",
    ["Origin markers"]="Markers you can click to pick objects that are hard to click, such as plants, effects and lights.",
    ["Noclip and camera"]="Noclip, WMO interiors and the farther zoom are in the bar's Noclip/Vision menu. Here you choose which of them stay on after Edit Mode closes.",
    Undo="How many actions you can undo.",
    ["Windows and buttons"]="The size of Edit Mode's bar and windows, the Edit Mode button, and the corner hints.",
    ["Game UI"]="Which parts of the game's interface hide while Edit Mode is open.",
    Sounds="Retail player housing's editor sounds. The game's Sound Effects volume applies to them too.",
    [KEY_PAGES.edit]="Keys Edit Mode uses while it is open. Click a key to change it.",
    [KEY_PAGES.game]="The same actions in the game's Key Bindings, for use after Edit Mode closes while Show the gizmo outside Edit Mode is on (Gizmo and snapping, or the Gizmo Dial's Gizmo option). The noclip and WMO interior keys also need their Keep switch under Noclip and camera. While Edit Mode is open, its own keys apply instead.",
}
Config.designMap={}
for _,meta in ipairs(Config.designRows) do
    Config.designMap[meta.id]=meta
    local row=Config.Find(meta.controller)
    if row and meta.retired=="" then
        row.page,row.section,row.label=meta.page,meta.section,meta.label
        row.help,row.unit,row.onBar,row.order=meta.help,meta.unit,meta.onBar,meta.order
        row.designID=meta.id
    elseif row and not row.designID then row.retired=meta.retired end
end
for _,meta in ipairs(Config.designRows) do
    local row=Config.Find(meta.controller)
    if row and row.designID then row.retired=nil end
end
for _,id in ipairs({"moveSteps","gridDrag","gridAlwaysOn","gridAxisX","gridAxisY","gridAxisZ"}) do
    Config.Find(id).retired="Replaced by the Dynamic/Static and grid display controls."
end
Config.Find("moveStep").retired=nil
Config.Find("moveStep").visibleWhen=function() return E.LayoutsSnapping.Snapshot().mode=="uniform" end
Config.Find("moveScale").visibleWhen=function() return E.LayoutsSnapping.Snapshot().mode=="dynamic" end
Config.Find("moveMode").order=Config.designMap.moveSteps.order
Config.Find("moveScale").order=Config.Find("moveMode").order+1
Config.Find("moveStep").order=Config.Find("moveMode").order+2
Config.Find("setManually").order=Config.Find("setLines").order
Config.Find("gridShow").order=Config.designMap.gridDrag.order
Config.Find("gridSurface").order=Config.Find("gridShow").order+.5
Config.Find("gridPlanes").order=Config.Find("gridShow").order+1
Config.Find("placementHeight").order=Config.Find("rotationStep").order+1
for _,id in ipairs({"vsnap","vrad","grabVertex"}) do Config.Find(id).onBar=false end
-- The bar's Noclip/Vision menu ends with these, and Settings > Origin markers lists them as well, so
-- they can be found and set outside Edit Mode.
for _,id in ipairs({"origins","originScope"}) do Config.Find(id).alsoInSettings=true end
-- These controls are composed into the shared Grid rows, including their search terms.
for _,id in ipairs({"setLines","sampleName","offsetX","offsetY","offsetZ","gridRotationX","gridRotationY","gridRotationZ"}) do
    Config.Find(id).embedded=true
end
Config.Find("setManually").keywords="Set From Selection grid position rotation world coordinates offset X Y Z"
Config.Find("rotationStep").label="Turn step"
Config.Find("scale").label="Scale step"
sampleText.order=Config.Find("setLines").order+1
Config.Find("snapType").choices={{0,"Incremental"},{1,"Fixed"}}
Config.Find("pivot").choices={{1,"The object (Local)"},{0,"The world"}}
Config.Find("targetAlignSnap90").kind="choice"
Config.Find("targetAlignSnap90").choices={{1,"Quarter turns"},{0,"Exact orientation"}}
Config.Find("mode").retired="Move steps links each axis to the current selection."
Config.Find("wmoPivot").retired="Edit Mode no longer uses this preference. Rest objects on remains available."
Config.designMap.wmoPivot.hold=Config.Find("wmoPivot").retired
for _,id in ipairs({"randomz","zmin","zmax","randomscale","scalemin","scalemax"}) do
    Config.Find(id).page="Grab and placing"
    Config.Find(id).retired="Combined into the Spawn menu's Turn and Scale rows."
end
-- The Spawn menu's rows show no help line; their switches explain themselves in the tooltip.
Config.Find("randomTurn").tip="Camera: each new object faces you, as before. Fixed: every new object gets this turn. "..
    "Random: a new turn between the two for each one. A set turn keeps no tilt. Shift copies follow it too."
Config.Find("randomScale").tip="1×: each new object keeps its own size. Fixed: every new object gets this scale. "..
    "Random: a new scale between the two for each one. Shift copies follow it too."
-- Each page's sections, in order. The last name is the page the section was on before, which
-- search still matches, so typing an old page name finds what moved from it.
local settingsLayout={
    {"Hover and selection",{
        {"Hover",{"hoverTooltip","hideTooltipBrackets"},"Appearance"},
        {"Outline colors",{"hoverOutlineColor","selectedOutlineColor","groupOutlineColor"},"Appearance"},
        {"Glow",{"nativeGlowOutlineAlpha","nativeGlowBodyIntensity"},"Appearance"}}},
    {"Gizmo and snapping",{
        {"Gizmo",{"keeptools","gizmoStyle","gizmoReadout"},"Editing"},
        {"Tool buttons",{"gizmoToolRowOutside","gizmoToolRowInside","gizmoToolRowFade","gizmoToolRowDistance",
            "gizmoToolRowSteady"},"Interface"},
        {"Vertex snapping",{"vsnap","vrad","grabVertex"},"Editing"}}},
    {"New objects",{
        {"Spawning",{"spawnWithGrabInEditMode","spawnWithGrab"},"Editing"},
        {"Pasting",{"pasteAtCopiedLocation"},"Editing"}}},
    {"Catalogue",{
        {"Previews",{"catalogueTileSize"},"Editing"},
        {"Collections",{"catalogueQuickCollectionAssign"},"Editing"}}},
    {"Origin markers",{
        {"Markers",{"origins","originScope"},"Appearance"},
        {"Distance",{"originDistanceFade","originFadeStart","originFadeEnd"},"Appearance"},
        {"Pointer",{"originCursorFade","originCursorRadius","originCursorBaseAlpha"},"Appearance"}}},
    {"Noclip and camera",{
        {"Keep on after Edit Mode closes",{"keepcamera","keepmovement","keepwmoInteriors","keepextendedZoom",
            "keepspawnWithGrab"},"Editing"}}},
    {"Undo",{
        {"Undo",{"historyLimit"},"Editing"}}},
    {"Windows and buttons",{
        {"Size",{"windowScale","windowScaleLimit"},"Interface"},
        {"Edit Mode button",{"gizmoDial"},"Interface"},
        {"Hints",{"nudgeHints"},"Interface"}}},
    {"Game UI",{
        {"While Edit Mode is open",{"hideUI","hideActionBars","hidePlayerFrame","hideTargetFrame","hideMinimap",
            "hideAuras","hideChat","hideAddonFrames","hideTRPToolbar","hideArcanumBooks"},"Interface"}}},
    {"Sounds",{
        {"Housing sounds",{"housingSounds"},"Interface"}}},
}
local sectionIndex=0
for _,page in ipairs(settingsLayout) do
    for _,section in ipairs(page[2]) do
        sectionIndex=sectionIndex+1
        for i,id in ipairs(section[2]) do
            local row=Config.Find(id)
            row.page,row.section,row.order,row.formerPage=page[1],section[1],sectionIndex*100+i,section[3]
        end
    end
end
-- The number row keeps keys from the action bars while Edit Mode is open, so it sits with Edit
-- Mode's keys; its section note replaces the help each row repeated.
for i,id in ipairs({"numberRowAllowNone","numberRowAllowShift","numberRowAllowCtrl","numberRowAllowAlt"}) do
    local row=Config.Find(id)
    row.page,row.order,row.help,row.formerPage=KEY_PAGES.edit,4000+i,"","Game keybindings"
end
for _,row in ipairs(Config.rows) do
    row.page=Config.pageAliases[row.page] or row.page
    row.section=row.section or "Preferences"
    row.order=row.order or 2990
    if row.kind=="action" or row.kind=="note" or row.kind=="key" then row.noReset=true end
end
for _,id in ipairs({"offsetX","offsetY","offsetZ","gridRotationX","gridRotationY","gridRotationZ"}) do
    Config.Find(id).condition=function() return snap().snapType==1 end
end
for _,id in ipairs({"paintColor","saturation","transparency"}) do
    Config.Find(id).condition=function() local p=paint();return p and p.mode~="spell" end
end
for _,id in ipairs({"spellId","spellFavorites"}) do
    Config.Find(id).condition=function() local p=paint();return p and p.mode=="spell" end
end
Config.Find("windowScale").help="Scales the bar, hints, hotbar, inspector, Catalogue and windows. Stops where the bar fits the screen."
Config.Find("pickUp").condition=function() return E.PaintBehavior~=nil end
for _,id in ipairs({"wheelTurn","wheelScale"}) do
    Config.Find(id).condition=function() return E.LiteControls.GetWheelMode()=="custom" end
    Config.Find(id).disabledReason="Choose Custom to edit the turn and scale per notch."
end

-- These rows open bar menus or arm world picks, which exist only in Edit Mode. Settings itself
-- also opens outside Edit Mode, where they are shown disabled with the reason.
for _,id in ipairs({"pickingRules","pickUp","spellFavorites"}) do
    local row=Config.Find(id)
    if row then
        local condition,reason=row.condition,row.disabledReason
        row.condition=function() return E.IsEditMode() and (not condition or condition()) end
        row.disabledReason=function()
            if not E.IsEditMode() then return "Open Edit Mode to use this." end
            return reason
        end
    end
end
function Config.Available()
    return true
end
function Config.Enabled(row)
    return Config.Available(row) and (not row.condition or row.condition()==true)
end
function Config.Visible(row)
    return Config.Available(row) and not row.retired and not row.embedded and (not row.visibleWhen or row.visibleWhen())
end
-- Bar controls keep their registry entries and shared renderer, but have one home, unless they
-- are marked to show in Settings as well.
function Config.InSettings(row)
    return Config.Visible(row) and (not row.onBar or row.alsoInSettings==true)
end
function Config.Set(row,value)
    if InCombatLockdown() or not Config.Enabled(row) then return false end
    if row.kind=="number" then
        value=tonumber(value)
        if not value or value~=value or value<row.low or value>row.high then
            E.Feedback.Warning("Enter a value from "..row.low.." to "..row.high..".");return false
        end
    elseif row.kind=="range" then
        if type(value)~="table" then return false end
        local lo,hi=tonumber(value.min),tonumber(value.max)
        if not lo or not hi or lo~=lo or hi~=hi or lo<row.low or hi>row.high or lo>hi then
            E.Feedback.Warning("Enter a valid range from "..row.low.." to "..row.high..".");return false
        end
        value={enabled=enabled(value.enabled),min=lo,max=hi}
    elseif row.kind=="axes" then
        if type(value)~="table" then return false end
        local values={}
        for i=1,3 do
            local v=tonumber(value[i])
            if not v or v~=v or v<row.low or v>row.high then return false end
            values[i]=v
        end
        value=values
    elseif row.kind=="note" or row.kind=="key" then return false
    elseif row.kind=="color" then
        if type(value)=="string" then value=tonumber(value:gsub("^#",""),16) end
        if type(value)~="number" or value~=value or value<0 or value>0xFFFFFF then return false end
        value=math.floor(value)
    elseif row.kind=="toggle" then value=enabled(value)
    elseif row.kind=="choice" then
        local found=false
        for _,choice in ipairs(row.choices) do if choice[1]==value then found=true end end
        if not found then return false end
    end
    return row.set and row.set(value)~=false or false
end
function Config.Reset(page)
    page=Config.pageAliases[page] or page
    if InCombatLockdown() then return false end
    for _,row in ipairs(Config.rows) do
        if row.page==page and Config.InSettings(row) and not row.sessionOnly and not row.noReset then
            -- Reset latent child preferences as well as the currently enabled ones.
            local condition=row.condition;row.condition=nil
            Config.Set(row,row.default);row.condition=condition
        end
    end
    return true
end
-- Each page lists its keys in whole sections, in this order. A key with no known section goes
-- under More keys rather than starting a heading of its own.
local function ranks(list) local r={};for i,name in ipairs(list) do r[name]=i end;return r end
local editKeyRank=ranks({"General","Behaviors","Tools","Selecting","Clipboard","History","Snapping","Mouse wheel",
    "Nudging","Object hotbar","More keys","Modifier keys"})
local editKeyGroups={General="General",Modes="Behaviors",Tools="Tools",Selecting="Selecting",Clipboard="Clipboard",
    History="History",Snapping="Snapping",Placement="Mouse wheel",Movement="Nudging",["Object hotbar"]="Object hotbar"}
-- The held keys share the runtime's Native group; here they join the keys they work with.
local editKeyIDs={boxSelect="Selecting",lasso="Selecting",delete="Selecting",vertexSnap="Snapping",targetAlign="Snapping"}
-- Nudging lists the moves before the turns and scales, as the game page does.
local editKeyPlace={nudgeForward=1,nudgeBack=2,nudgeLeft=3,nudgeRight=4,nudgeUp=5,nudgeDown=6}
-- The game's own Key Bindings headers, except that the turn and scale nudges join Object movement.
local gameKeySections={
    {"Gizmos",{"cycleGizmo","move","rotate","scale","pivot"}},
    {"Selection and editing",{"select","group","deselect","delete","copy","paste","undo","redo"}},
    {"Grabbing and spawning",{"grab","cycleMousewheelRotation","randomizeTurn","randomizeScale"}},
    {"Snapping",{"snap","fromSelected"}},
    {"Object movement",{"nudgeForward","nudgeBack","nudgeLeft","nudgeRight","nudgeUp","nudgeDown",
        "nudgeTurnLeft","nudgeTurnRight","nudgeScaleDown","nudgeScaleUp"}},
    {"Camera and visibility",{"noclipMovement","noclipCamera","wmoInteriors"}},
    {"More keys",{}},
}
local gameKeyRank,gameKeyIDs={},{}
for index,section in ipairs(gameKeySections) do
    gameKeyRank[section[1]]=index
    for _,id in ipairs(section[2]) do gameKeyIDs[id]=section[1] end
end
local function keyRow(kind,definition,page,section,order)
    local id="binding:"..kind..":"..definition.id
    if Config.Find(id) then return end
    local row=add(page,id,definition.label,nil,function() return E.DockKeys.Label(kind,definition) end,nil,"key")
    row.bindingKind,row.bindingDefinition=kind,definition
    row.section,row.order,row.noReset=section,order,true
end
function Config.SyncKeys()
    for i,d in ipairs(E.bindingDefinitions or {}) do
        if not (d.id=="duplicate" or d.id=="tempSnap" or d.id=="grabScale") then
            local section=editKeyIDs[d.id] or editKeyGroups[d.group] or "More keys"
            keyRow("full",d,KEY_PAGES.edit,section,2500+editKeyRank[section]*100+(editKeyPlace[d.id] or 10+i))
        end
    end
    for i,d in ipairs(E.modifierBindingDefinitions or {}) do
        keyRow("modifier",d,KEY_PAGES.edit,"Modifier keys",2500+editKeyRank["Modifier keys"]*100+i)
    end
    for i,d in ipairs(E.liteBindingDefinitions or {}) do
        local section=gameKeyIDs[d.id] or "More keys"
        keyRow("menu",d,KEY_PAGES.game,section,2500+gameKeyRank[section]*100+i)
    end
end
-- The key pages' former names, which search still matches.
local FORMER_KEY_PAGES={[KEY_PAGES.edit]="Edit Mode keybindings",[KEY_PAGES.game]="Game keybindings"}
function Config.Search(query,page)
    Config.SyncKeys()
    query=tostring(query or ""):lower():gsub("^%s+",""):gsub("%s+$","")
    page=Config.pageAliases[page] or page
    local result,counts={},{}
    for _,name in ipairs(Config.pages) do counts[name]=0 end
    for _,row in ipairs(Config.rows) do
        if Config.InSettings(row) then
            local text=table.concat({row.label or "",row.help or "",row.section or "",Config.sectionNotes[row.section] or "",
                row.page or "",row.formerPage or FORMER_KEY_PAGES[row.page] or "",row.id or "",row.keywords or ""}," "):lower()
            local matches=query=="" or text:find(query,1,true)~=nil
            if matches and (query~="" and row.kind~="note" or query=="") then
                counts[row.page]=(counts[row.page] or 0)+1
                if query~="" or not page or row.page==page then result[#result+1]=row end
            end
        end
    end
    local order={};for i,name in ipairs(Config.pages) do order[name]=i end
    table.sort(result,function(a,b)
        if a.page~=b.page then return (order[a.page] or 99)<(order[b.page] or 99) end
        if a.order~=b.order then return a.order<b.order end
        return a.id<b.id
    end)
    return result,counts,#result
end
function Config.ApplyStored()
    -- Vertex pivoting is always available, including after a saved opt-out.
    _G.EPSILON_EDIT_MODE_VPIVOT=1
    local stored=preference().engine
    if stored then
        stored.cornerPivot=nil
        stored.m2Fix=nil
    end
    for _,row in ipairs(engineRows) do
        local value=preference().engine and preference().engine[row.id]
        if value~=nil and Config.Available(row) and not row.sessionOnly then Config.Set(row,value) end
    end
end
