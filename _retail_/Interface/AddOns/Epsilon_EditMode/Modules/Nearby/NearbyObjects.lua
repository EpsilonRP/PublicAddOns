local _, EditMode = ...
local Nearby = { rows = {}, deleted = {}, serial = 0, view = "list", cleaning = {} }
EditMode.NearbyObjects = Nearby
-- Packed images are drawn from their sprite sheet (the Catalogue's Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = EditMode.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetCoord(texture, ...) local s = EditMode.Sheets; if s then return s.TexCoord(texture, ...) end return texture:SetTexCoord(...) end
local function SheetSwap(texture, file) local s = EditMode.Sheets; if s then return s.Swap(texture, file) end return texture:SetTexture(file) end
local panel
local GRID_COLUMNS, GRID_WIDTH, GRID_HEIGHT, GRID_STEP = 4, 74, 72, 80
local function Layouts() return EditMode.LayoutFrames and EditMode.LayoutFrames.Active() end

local function selectionCapacity() return EditMode.MultiSelection and EditMode.MultiSelection.Capacity() or 32 end
local function selectionLimit() return EditMode.MultiSelection and EditMode.MultiSelection.Limit() or 32 end

function Nearby.GetMaximum()
    local n = tonumber(EditMode.db and EditMode.db.nearbyObjects and EditMode.db.nearbyObjects.maximum) or 100
    if n ~= n then n = 100 end
    return math.max(1,math.min(100,math.floor(n+.5)))
end
function Nearby.SetMaximum(value)
    local n = tonumber(value)
    if not n or n ~= n or n == math.huge or n == -math.huge then return false end
    n = math.max(1,math.min(100,math.floor(n+.5)))
    if EditMode.db then
        EditMode.db.nearbyObjects = EditMode.db.nearbyObjects or {}
        EditMode.db.nearbyObjects.maximum = n
    end
    Nearby.selectionJob = nil
    if Nearby.Render then Nearby.Render() end
    return true
end
function Nearby.RootRows()
    return Nearby.rows
end
function Nearby.VisibleRoots()
    local out = {}
    for i = 1, math.min(#Nearby.rows,Nearby.GetMaximum()) do out[i] = Nearby.rows[i] end
    return out
end
function Nearby.VisibleRows()
    return Nearby.VisibleRoots()
end
function Nearby.Footer()
    local total, shown = #Nearby.rows, math.min(#Nearby.rows,Nearby.GetMaximum())
    local doodads = Nearby.source == "doodads"
    local text = shown.." of "..total..(doodads and " doodads" or " loaded")
    if shown < total then text = text.." / "..(total-shown).." left out" end
    if Nearby.capped then text = text..(doodads and " / more doodads in range" or " / more loaded matches") end
    return text
end

local function guidKey(guid)
    if type(guid) ~= "table" or #guid ~= 4 then return end
    local any = false
    for i = 1,4 do
        local n = guid[i]
        if type(n) ~= "number" or n ~= n or n < 0 or n > 4294967295 or n ~= math.floor(n) then return end
        any = any or n ~= 0
    end
    if any then return table.concat(guid, ":") end
end

local function Status(text,routine)
    Nearby.status = text
    Nearby.statusNotice=not routine
    if panel then
        panel.Status:SetText(text)
        if panel.layoutsMode and panel.LayoutStatus then panel:LayoutStatus() end
    end
end

-- Clean Up owns a row click while it is on, as it owns a world click. nil while Clean Up is off,
-- else what it cleans up: "objects" or "doodads".
function Nearby.CleanUpTarget()
    local runtime = EditMode.LayoutsRuntime
    local behavior
    if runtime and type(runtime.Behavior) == "function" then behavior = runtime.Behavior()
    elseif EPSILON_EDIT_MODE_DELETEMODE == 1 then behavior = "cleanup" end
    if behavior ~= "cleanup" then return nil end
    local doodads = EditMode.DoodadCleanup
    return doodads and type(doodads.Target) == "function" and doodads.Target() == "doodads" and "doodads" or "objects"
end
local DOODAD_TARGET = "Clean Up is set to Doodads. Switch it to Objects to delete loaded objects here."
local DOODADS_NEWER = "Listing map doodads needs a newer version of Edit Mode."
-- The list holds map doodads exactly while Clean Up is on Doodads, and loaded objects otherwise.
function Nearby.WantedSource()
    return Nearby.CleanUpTarget() == "doodads" and "doodads" or "objects"
end
-- What a click does to a doodad: Clean Up's last Delete or Import.
local function DoodadAction()
    local doodads = EditMode.DoodadCleanup
    return doodads and type(doodads.Action) == "function" and doodads.Action() == "import" and "import" or "delete"
end

local function ResultStatus()
    local target = Nearby.CleanUpTarget()
    local doodads = Nearby.source == "doodads"
    local action = doodads and DoodadAction() or nil
    local click
    if doodads then click = action == "import" and "Click one to import it." or "Click one to delete it."
    elseif target == "objects" then click = "Click one to delete it."
    elseif target == "doodads" then click = DOODAD_TARGET
    else click = "Click one to select." end
    local text = #Nearby.rows == 0 and (doodads and "No matching map doodads." or "No matching loaded objects.") or
        (#Nearby.rows..(doodads and " map doodads. " or " loaded objects. ")..click)
    if Nearby.capped then
        text = text..(doodads and " More doodads in range; reduce distance or filter." or " More loaded matches; reduce distance or filter.")
    end
    Nearby.resultText, Nearby.resultTarget, Nearby.resultAction = text, target or false, action
    Status(text,not Nearby.capped)
end

local function CancelSelection()
    Nearby.selectionJob = nil
    Nearby.waiting = nil
end

-- The row under the pointer, published for the world's hover highlight. It is hover only: the runtime
-- never clicks, deletes, selects or copies what it names. A new sequence names a row, or none with a
-- zero GUID; it starts from the clock so a reload never repeats the last one.
local listHoverSeq = math.floor(((GetTime and GetTime()) or 0) * 1000) % 1000000
local function PublishListHover(row)
    local guid = row and row.guid
    listHoverSeq = listHoverSeq + 1
    EPSILON_EDIT_MODE_LISTHOVER_GUID_LOW_LO = guid and guid[1] or 0
    EPSILON_EDIT_MODE_LISTHOVER_GUID_LOW_HI = guid and guid[2] or 0
    EPSILON_EDIT_MODE_LISTHOVER_GUID_HIGH_LO = guid and guid[3] or 0
    EPSILON_EDIT_MODE_LISTHOVER_GUID_HIGH_HI = guid and guid[4] or 0
    EPSILON_EDIT_MODE_LISTHOVERWORLD = row and tonumber(row.world) or 0
    EPSILON_EDIT_MODE_LISTHOVERSEQ = listHoverSeq
end
-- The pointer left the row (or the list changed under it). With a row, only that row's hover is cleared.
function Nearby.ClearListHover(row)
    if not Nearby.hovered or (row and row ~= Nearby.hovered) then return false end
    Nearby.hovered = nil
    PublishListHover(nil)
    return true
end

function Nearby.Close()
    Nearby.serial = Nearby.serial + 1
    Nearby.open, Nearby.context = false, nil
    CancelSelection()
    Nearby.ClearListHover()
    Nearby.cleaning, Nearby.retry, Nearby.source = {}, nil, nil
    Nearby.rows, Nearby.deleted, Nearby.snapshot, Nearby.capped = {}, {}, nil, nil
    Nearby.anchor = nil
    if Nearby.ForgetSelectionMemo then Nearby.ForgetSelectionMemo() end
    if panel then panel.queryDelay=nil; panel.Previews:Clear() end
end

local function Current(serial, context)
    return Nearby.open and Nearby.serial == serial and Nearby.context == context
        and EditMode.ContextMatches(context) and EditMode.LiteMode.IsToolsActive()
end

local function CurrentRow(row)
    local source=EditMode.ClientObjects
    return row and row.key and not Nearby.deleted[row.key] and Current(row.serial, row.context)
        and source and type(source.Current)=="function" and source.Current(row,Nearby.snapshot)
end

local function ValidateRow(row)
    if not CurrentRow(row) then return false,"Refresh Nearby before selecting this object." end
    local source=EditMode.ClientObjects
    if type(source.Validate)~="function" then return false,"Nearby can't check objects right now. Refresh to try again." end
    return source.Validate(row,Nearby.snapshot)
end

-- Snapshot only already-resolved identity before deletion retires session data.
function Nearby.KnownGuid(spawn,context)
    spawn=EditMode.ObjectRecords.Decimal(spawn)
    if not spawn or spawn=="0" or not EditMode.ContextMatches(context) then return end
    local session=EditMode.Session
    if not session or (session.context and session.context~=context) then return end
    local found,conflict
    local function observe(guid)
        if not guidKey(guid) then return end
        if found and guidKey(found)~=guidKey(guid) then conflict=true
        else found={guid[1],guid[2],guid[3],guid[4]} end
    end
    for _,target in pairs(session.targets or {}) do
        if target.spawn==spawn and target.context==context and target.world==session.world then observe(target.guid) end
    end
    local record=session.observations and session.observations[spawn]
    if record and record.spawn==spawn and record.context==context then observe(record.guid) end
    if not conflict then return found end
end

-- Deletion supplies an acknowledged server identity. Only a supplied exact
-- client GUID or an already-resolved session identity can retire a local row.
local function deletedKey(spawn, context, guid)
    spawn = EditMode.ObjectRecords.Decimal(spawn)
    if not spawn or spawn == "0" then return end
    return guidKey(guid or Nearby.KnownGuid(spawn,context))
end
local renderQueued = false
-- One pass over the rows for every deleted identity in keys. A bulk deletion redraws once,
-- on the next frame.
local function retire(keys, later)
    local rows,kept=Nearby.rows,0
    for index=1,#rows do
        local row=rows[index]
        if keys[guidKey(row.guid) or ""] and CurrentRow(row) then Nearby.deleted[row.key]=true
        else kept=kept+1;rows[kept]=row end
    end
    if kept==#rows then return false end
    for index=#rows,kept+1,-1 do rows[index]=nil end
    CancelSelection()
    ResultStatus()
    if not Nearby.Render then return true end
    if not (later and C_Timer and C_Timer.After) then Nearby.Render(true)
    elseif not renderQueued then
        renderQueued=true
        C_Timer.After(0,function() renderQueued=false;Nearby.Render(true) end)
    end
    return true
end
function Nearby.OnDeleted(spawn, context, guid)
    if not Current(Nearby.serial, context) then return false end
    local key=deletedKey(spawn,context,guid)
    return key ~= nil and retire({[key]=true})
end
-- deleted lists {spawn=, guid=} for every object one reply confirmed deleted.
function Nearby.OnDeletedMany(deleted, context)
    if not Current(Nearby.serial, context) or #Nearby.rows == 0 then return false end
    local keys,any={},false
    for _,object in ipairs(deleted) do
        local key=deletedKey(object.spawn,context,object.guid)
        if key then keys[key]=true;any=true end
    end
    return any and retire(keys,true)
end
-- changed lists {uid=, kind=} for every map doodad that was deleted or imported (DoodadCleanup, CleanupArea).
function Nearby.OnDoodadsChanged(changed)
    if Nearby.source~="doodads" or #Nearby.rows==0 or type(changed)~="table" then return false end
    local keys,any={},false
    for _,doodad in ipairs(changed) do
        local key=guidKey({tonumber(doodad.uid) or 0,0,tonumber(doodad.kind) or 0,0xD00D})
        if key then keys[key]=true;any=true end
    end
    return any and retire(keys,true)
end

-- The pointer is on a row: the world shows that object's or doodad's hover highlight.
function Nearby.HoverRow(row)
    if not CurrentRow(row) or not guidKey(row.guid) then return false end
    Nearby.hovered=row
    PublishListHover(row)
    return true
end

-- Map doodads (Clean Up on Doodads): the runtime's census nearest the character, named by their model's
-- file (DoodadCleanup's Label). The filter matches that name or the unique ID. With a filter, more of the
-- census is read so the matches are still the nearest ones.
local DOODAD_RETRY, DOODAD_TRIES = .4, 15
-- Loaded objects not ready to read: every quarter second, for up to 8 s. A quarter second is shorter than
-- the half second a fresh picture stays readable, so the first one drawn in that time is read.
local OBJECT_RETRY, OBJECT_TRIES = .25, 32
local function RefreshDoodads(serial,context,distance,filter)
    local source=EditMode.ClientObjects
    if not source or type(source.BrowseDoodads)~="function" then Status(DOODADS_NEWER);return false end
    filter=tostring(filter or ""):match("^%s*(.-)%s*$")
    local rows,snapshot,why=source.BrowseDoodads(distance,filter=="" and 100 or (source.DoodadLimit or 2000))
    if not Current(serial,context) then return false end
    if not rows then
        -- The first census of doodad mode, or of this place, is a moment away: try again shortly.
        if (why=="pending" or why=="off") and (Nearby.doodadTries or 0)<DOODAD_TRIES then
            Nearby.doodadTries=(Nearby.doodadTries or 0)+1
            Nearby.retry=DOODAD_RETRY
            Status("Reading the map's doodads...",true)
        else Status(snapshot or "Map doodads are unavailable. Refresh to try again.") end
        return false
    end
    Nearby.doodadTries=nil
    local doodads=EditMode.DoodadCleanup
    local label=doodads and doodads.Label
    local needle=filter:lower()
    local out,capped={},snapshot.limited or false
    for _,row in ipairs(rows) do
        local ok,name=false,nil
        if label then ok,name=pcall(label,row.kind,row.fdid,row.uid) end
        row.name=ok and type(name)=="string" and name~="" and name or
            ((row.kind==2 and "Map building " or "Map doodad ")..row.uid)
        row.entry=tostring(row.uid)
        if needle=="" or row.name:lower():find(needle,1,true) or row.entry:find(needle,1,true) then
            if #out<100 then out[#out+1]=row else capped=true end
        end
    end
    Nearby.rows,Nearby.snapshot,Nearby.capped=out,snapshot,capped
    Nearby.distance,Nearby.filter=tonumber(distance),filter
    for _,row in ipairs(out) do row.serial,row.context=serial,context end
    if EditMode.db then
        EditMode.db.nearbyObjects = EditMode.db.nearbyObjects or {}
        EditMode.db.nearbyObjects.distance, EditMode.db.nearbyObjects.filter = Nearby.distance, Nearby.filter
    end
    ResultStatus()
    if Nearby.Render then Nearby.Render() end
    return true
end

function Nearby.Refresh(distance, filter)
    local source=EditMode.ClientObjects
    Nearby.serial = Nearby.serial + 1
    CancelSelection()
    Nearby.ClearListHover()
    Nearby.anchor = nil
    if panel then panel.Previews:Clear() end
    local serial, context = Nearby.serial, EditMode.GetOperationContext()
    Nearby.cleaning, Nearby.retry = {}, nil
    if not Nearby.retrying then Nearby.doodadTries, Nearby.objectTries = nil, nil end
    Nearby.source = Nearby.WantedSource()
    Nearby.context, Nearby.rows, Nearby.deleted, Nearby.snapshot, Nearby.capped = context, {}, {}, nil, nil
    if Nearby.Render then Nearby.Render() end
    if Nearby.source == "doodads" then return RefreshDoodads(serial, context, distance, filter) end
    if not source or type(source.Browse)~="function" then
        Status("Loaded objects need a newer version of Edit Mode.");return false
    end
    local rows,snapshot,why = source.Browse(distance,filter,100)
    if not Current(serial,context) then return false end
    if not rows then
        -- Where thousands of objects are loaded, the runtime's picture of them takes a second or more to
        -- redraw, and a read wants one drawn within the last half second: read again shortly rather than
        -- show a refusal that looks stuck (after a teleport into a crowded map, Refresh
        -- kept saying "not ready").
        if (why=="unavailable" or why=="stale") and (Nearby.objectTries or 0)<OBJECT_TRIES then
            Nearby.objectTries=(Nearby.objectTries or 0)+1
            Nearby.retry=OBJECT_RETRY
            Status("Reading loaded objects...",true)
        else Status(snapshot or "Loaded objects are unavailable. Refresh to try again.") end
        return false
    end
    Nearby.objectTries=nil
    Nearby.rows,Nearby.snapshot,Nearby.capped=rows,snapshot,snapshot and snapshot.limited or false
    Nearby.distance,Nearby.filter=tonumber(distance),tostring(filter or "")
    -- Rows come named by the object list; they show the Catalogue's name for their model.
    local shownName=EditMode.ObjectRecords.ShownName
    for _,row in ipairs(Nearby.rows) do
        row.serial,row.context=serial,context
        row.name=shownName(row.fileID,row.name)
    end
    if EditMode.db then
        EditMode.db.nearbyObjects = EditMode.db.nearbyObjects or {}
        EditMode.db.nearbyObjects.distance, EditMode.db.nearbyObjects.filter = Nearby.distance, Nearby.filter
    end
    ResultStatus()
    if Nearby.Render then Nearby.Render() end
    return true
end

-- True while a row's Clean Up is still being identified or its delete still awaits the server.
local function CleaningUp(row)
    if row.doodad then
        local doodads=EditMode.DoodadCleanup
        return doodads and doodads.inFlight and doodads.inFlight[row.uid]~=nil or false
    end
    local request=Nearby.cleaning[row.key]
    if not request then return false end
    local open=EditMode.ExactHover and EditMode.ExactHover.requests
    if request~=true and open and open[request] then return true end
    local key=guidKey(row.guid)
    local deletes=EditMode.DeleteUndo and EditMode.DeleteUndo.pendingDeletes
    for _,transaction in pairs(deletes or {}) do
        if not transaction.finished and guidKey(Nearby.KnownGuid(transaction.spawn,transaction.context))==key then return true end
    end
    Nearby.cleaning[row.key]=nil
    return false
end
-- A row click in Clean Up deletes the row's object exactly as a world click does: the same exact-GUID
-- identification, delete, undo and feedback, and the row leaves the list once the server confirms.
-- It never selects.
-- A doodad row takes Clean Up's current Delete or Import through DoodadCleanup, as a world click on the
-- doodad does; it leaves the list once the server has changed it.
local function CleanUpDoodad(row)
    local doodads=EditMode.DoodadCleanup
    if not (doodads and type(doodads.Apply)=="function") then Status(DOODADS_NEWER);return false end
    if CleaningUp(row) then return false end
    local import=DoodadAction()=="import"
    if not doodads.Apply(row.uid,row.kind,row.fdid,import and 2 or 1,row.x,row.y,row.z) then return false end
    Nearby.cleanupStatus=(import and "Importing " or "Deleting ")..row.name:gsub("|","||").."."
    Status(Nearby.cleanupStatus,true)
    return true
end
function Nearby.CleanUp(row)
    local target=Nearby.CleanUpTarget()
    if not target or not CurrentRow(row) then return false end
    if row.doodad then
        if target~="doodads" then return false end
        return CleanUpDoodad(row)
    end
    if target=="doodads" then Status(DOODAD_TARGET);return false end
    if CleaningUp(row) then return false end
    -- A world click does nothing while a saved group is selected, and neither does a row.
    if EditMode.GroupEditing and EditMode.GroupEditing.Current() then
        Status("Clean Up can't delete objects while a saved group is selected.");return false
    end
    local valid,reason=ValidateRow(row)
    if not valid then Status(reason or "This object is no longer loaded. Refresh Nearby.");return false end
    local name=row.name:gsub("|","||")
    local ok,request=false,nil
    if type(EditMode.StartExactHoverResolve)=="function" then
        ok,request=EditMode.StartExactHoverResolve({row.guid[1],row.guid[2],row.guid[3],row.guid[4]},
            row.world,"delete")
    end
    if not ok then Status("Couldn't delete "..name..". Refresh Nearby and try again.");return false end
    Nearby.cleaning[row.key]=request or true
    Nearby.cleanupStatus="Deleting "..name.."."
    Status(Nearby.cleanupStatus,true)
    return true
end

local WAITING="Waiting for the current edit to finish before selecting."
-- The runtime says whether a row is still loaded only from its capture of the scene, and only
-- while that capture is at most half a second old. A crowded place is captured every second or
-- so, so a failed check may mean only that the capture is too old. A click checks again for up to
-- LOADED_WAIT seconds before it says the object is gone; Shift and Ctrl selections wait the same
-- way (TickSelection), instead of stopping with "The object is no longer loaded."
local LOADED_WAIT=3
function Nearby.Select(row)
    if Nearby.CleanUpTarget() then return Nearby.CleanUp(row) end
    -- A map doodad is never selected.
    if not CurrentRow(row) or row.doodad or Nearby.selectionJob then return false end
    local ran=false
    local patience
    local function select()
        ran=true
        if Nearby.waiting==select then Nearby.waiting=nil end
        -- Clean Up turned on while this waited: it never selects.
        if Nearby.CleanUpTarget() then
            if Current(row.serial,row.context) then ResultStatus() end
            return
        end
        local valid,reason=ValidateRow(row)
        if not valid then
            patience=patience or (GetTime and GetTime()+LOADED_WAIT)
            if patience and CurrentRow(row) and GetTime()<patience then return "pending" end
            if Current(row.serial,row.context) then Status(reason or "This object is no longer loaded. Refresh Nearby.") end
            return
        end
        local runtime=EditMode.LayoutsRuntime
        local ok,why
        if runtime and type(runtime.Selection)=="function" then ok,why=runtime.Selection("set",row.guid) end
        if not ok then Status(why or "Selection needs a newer version of Edit Mode.");return end
        Status("Selected "..row.name:gsub("|", "||")..".",true)
    end
    local accepted=EditMode.LiteActions.Run(select,false)
    if accepted and not ran then
        Nearby.waiting=select
        Status(WAITING)
    end
    return accepted
end

-- A selection change drops what was waiting without running it: say what the list holds again.
function Nearby.TickWaiting()
    if not Nearby.waiting or EditMode.LiteActions.IsQueued(Nearby.waiting) then return end
    Nearby.waiting=nil
    if Nearby.status==WAITING then ResultStatus() end
end

-- The list follows Clean Up: it reads map doodads again as Clean Up turns to Doodads, and loaded objects as
-- it turns back or ends. Turning Clean Up on or off, or switching Delete and Import, changes what a click
-- does: the status line says so again. A finished or refused Clean Up gives the line back as well.
function Nearby.TickCleanUp()
    if Nearby.open and Nearby.source and Nearby.WantedSource()~=Nearby.source then
        local distance,filter=Nearby.distance or 10,Nearby.filter or ""
        if panel then distance,filter=panel.Distance:GetText(),panel.Filter:GetText() end
        Nearby.Refresh(distance,filter)
        return
    end
    if not Nearby.context then return end
    local status=Nearby.status
    if status~=nil and status==Nearby.cleanupStatus then
        -- The line names what is being cleaned up until the server has answered.
        for _,row in ipairs(Nearby.rows) do
            if (row.doodad or Nearby.cleaning[row.key]) and CleaningUp(row) then return end
        end
        return ResultStatus()
    end
    local changed=Nearby.resultTarget~=nil and ((Nearby.CleanUpTarget() or false)~=Nearby.resultTarget or
        (Nearby.source=="doodads" and DoodadAction()~=Nearby.resultAction))
    if changed and (not Nearby.statusNotice or status==Nearby.resultText or status==DOODAD_TARGET or status==WAITING) then
        ResultStatus()
    end
end

-- The window's Objects/Doodads dropdown. It shows what the list holds (Nearby.WantedSource), so
-- choosing Doodads on the bar's Clean Up tray shows Doodads here too.
Nearby.SOURCES = {{"objects", "Objects", "The loaded objects around you."},
    {"doodads", "Doodads", "The map's own doodads and buildings, with Clean Up on at its last Delete or Import."}}
Nearby.SOURCE_HELP = "Objects lists the loaded objects around you. Doodads lists the map's own doodads and buildings, and turns Clean Up on for them with its last Delete or Import."
-- Doodads: Clean Up on, aimed at the map's doodads, with its last Delete or Import. Objects: Clean Up
-- aims at gameobjects again and stays on, or stays off. The list follows on the next pass.
function Nearby.ChooseSource(source)
    if source~="objects" and source~="doodads" then return false end
    if Nearby.WantedSource()==source then return true end
    local doodads,runtime=EditMode.DoodadCleanup,EditMode.LayoutsRuntime
    if not (doodads and runtime and type(doodads.SetTarget)=="function") then return false end
    if source=="objects" then
        if not doodads.SetTarget("objects") then return false end
    else
        local client=EditMode.ClientObjects
        local available,reason=false,DOODADS_NEWER
        if client and type(client.DoodadsAvailable)=="function" then available,reason=client.DoodadsAvailable() end
        if not available then Status(reason or DOODADS_NEWER);return false end
        if runtime.Behavior()~="cleanup" and not runtime.SetBehavior("cleanup",false) then return false end
        if not doodads.SetTarget("doodads") then return false end
    end
    Nearby.TickCleanUp()
    if panel and panel.LayoutSource then panel.LayoutSource.Refresh() end
    return true
end
-- The dropdown's menu: the two choices, each with a line on what it lists.
function Nearby.SourceMenu(anchor)
    local menus=EditMode.BarMenus
    if not (menus and type(menus.Choices)=="function") then return false end
    menus.Choices(anchor,"Show",280,Nearby.SOURCES,Nearby.WantedSource,function(value)
        menus.Close();Nearby.ChooseSource(value)
    end)
    return true
end

function Nearby.MultiAvailable(row)
    local saved=EditMode.GroupEditing and EditMode.GroupEditing.Current()
    if saved or (row and row.doodad) then return false end
    return row and CurrentRow(row) and guidKey(row.guid) ~= nil or false
end
local function roster()
    local out, complete = {}, true
    local session = EditMode.Session
    if not session or not session.targets then return out, false end
    local count = tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0
    if count > selectionCapacity() or count < 0 then return out, false end
    local function add(target)
        local key = target and target.world == session.world and target.context == EditMode.GetOperationContext() and guidKey(target.guid)
        if key then out[key] = true else complete = false end
    end
    if count > 0 then
        for i = 1,count do add(session.targets[tonumber(_G["EPSILON_EDIT_MODE_MULTI"..i.."_GEN"])]) end
    elseif session.foreground and session.targets[session.foreground] and (tonumber(EPSILON_EDIT_MODE_SELGEN) or 0) ~= 0 then
        add(session.targets[session.foreground])
    end
    return out, complete
end
-- Every visible row asks whether it is selected on each 0.1 s pass. Reuse one roster while
-- nothing it reads changes: the published roster (revision, count and capacity), the foreground,
-- the selection generation, the world, the operation context and the session's targets. Rebinding
-- a GUID, creating, pruning or interrupting a target bumps targetsVersion; a session without one
-- keeps the roster for one frame only.
local memo = {}
local function frameRoster()
    local session = EditMode.Session
    local version = session and session.targetsVersion
    local now = type(version) ~= "number" and GetTime and GetTime() or nil
    local targets = session and session.targets
    local foreground = session and session.foreground
    local revision, count = EPSILON_EDIT_MODE_MULTIREVISION, EPSILON_EDIT_MODE_MULTICOUNT
    local current = targets and foreground and targets[foreground]
    local context = EditMode.GetOperationContext and EditMode.GetOperationContext()
    if (now or type(version) == "number") and memo.set and memo.at == now and memo.version == version
        and memo.session == session and memo.targets == targets
        and memo.revision == revision and memo.count == count and memo.capacity == EPSILON_EDIT_MODE_MULTICAPACITY
        and memo.foreground == foreground and memo.current == current and memo.selgen == EPSILON_EDIT_MODE_SELGEN
        and memo.world == (session and session.world) and memo.context == context then return memo.set end
    memo.set = roster()
    memo.at, memo.version, memo.session, memo.targets, memo.revision, memo.count = now, version, session, targets, revision, count
    memo.capacity, memo.context = EPSILON_EDIT_MODE_MULTICAPACITY, context
    memo.foreground, memo.current, memo.selgen, memo.world = foreground, current, EPSILON_EDIT_MODE_SELGEN, session and session.world
    return memo.set
end
-- The memo holds the session's targets table and foreground target. A closed window or a new
-- location lets them go; the next pass builds the roster again.
function Nearby.ForgetSelectionMemo() memo = {} end
function Nearby.IsSelected(row)
    local key = row and guidKey(row.guid)
    return key and frameRoster()[key] == true or false
end
local function sameRoster(a,b)
    for k in pairs(a) do if not b[k] then return false end end
    for k in pairs(b) do if not a[k] then return false end end
    return true
end
local function selectionStop(message)
    Nearby.selectionJob = nil
    if message then Status(message) end
end
-- A runtime with LAYOUTCAPS 32768 takes a packed list, so the rows of one step join or leave the
-- selection in a single roster change, as a box or lasso does. The session then reads the new
-- members' identities together, in one query, instead of one query per row with the next row
-- waiting for each answer. An older runtime takes one row per step.
local PACKED_ROWS = 2048
local function packedSelection()
    local runtime = EditMode.LayoutsRuntime
    return runtime and type(runtime.SelectionMany) == "function" and type(runtime.Has) == "function"
        and runtime.Has(32768) and true or false
end
-- A job's steps, each one roster change: {op, rows}. Packed, the rows that leave go in one step
-- and those that join in the next ("set" replaces the selection with all of them); otherwise each
-- row is a step of its own.
local function selectionSteps(items, packed)
    local steps = {}
    if not packed then
        for i, item in ipairs(items) do steps[i] = {op=item.op, rows={item.row}} end
        return steps
    end
    local leaving, joining = {}, {}
    for _, item in ipairs(items) do
        local list = item.op == "remove" and leaving or joining
        list[#list+1] = item.row
    end
    local function add(rows, op, later)
        for first = 1, #rows, PACKED_ROWS do
            local part = {}
            for i = first, math.min(#rows, first+PACKED_ROWS-1) do part[#part+1] = rows[i] end
            steps[#steps+1] = {op=first == 1 and op or later or op, rows=part}
        end
    end
    add(leaving, "remove")
    add(joining, items[1] and items[1].op == "set" and "set" or "add", "add")
    return steps
end
-- The runtime takes a packed list only when it can take every object in it. A list it refuses
-- for an object that isn't loaded or offered for selection is split in two halves, tried in turn
-- ("set" stays with the first). A refused list changes nothing, so the halves are tried in the
-- same pass, and the rows that can join go in a few roster changes instead of one change (and one
-- identity read) per row.
local function splitStep(job, step)
    local half = math.ceil(#step.rows/2)
    local first, second = {}, {}
    for i, row in ipairs(step.rows) do
        local part = i <= half and first or second
        part[#part+1] = row
    end
    job.steps[job.next] = {op=step.op, rows=first}
    table.insert(job.steps, job.next+1, {op=step.op == "set" and "add" or step.op, rows=second})
end
-- A row the runtime refuses on its own is left out of a job of several rows, and counted; a
-- "set" it carried passes to the next step, so the selection is still replaced. On a runtime
-- that takes packed lists the rows after it go back together as one list, split again only if
-- the runtime refuses another of them.
local function skipStep(job, step)
    job.skipped = (job.skipped or 0) + 1
    job.next = job.next+1
    local following = job.steps[job.next]
    if not following then return end
    if step.op == "set" then following.op = "set" end
    if not job.packed then return end
    local joins = following.op == "set" and "add" or following.op
    local rows = {}
    for i, row in ipairs(following.rows) do rows[i] = row end
    while job.steps[job.next+1] and job.steps[job.next+1].op == joins
        and #rows + #job.steps[job.next+1].rows <= PACKED_ROWS do
        for _, row in ipairs(table.remove(job.steps, job.next+1).rows) do rows[#rows+1] = row end
    end
    job.steps[job.next] = {op=following.op, rows=rows}
end
local function skippedText(count)
    if count == 1 then return "1 of these objects can't be selected right now and was left out." end
    return ("%d of these objects can't be selected right now and were left out."):format(count)
end
function Nearby.TickSelection(elapsed)
    local job = Nearby.selectionJob
    if not job then return end
    if not Current(job.serial,job.context) or not EditMode.Session or EditMode.Session.world ~= job.world then return selectionStop() end
    if Nearby.CleanUpTarget() then selectionStop();return ResultStatus() end
    job.elapsed = job.elapsed + (elapsed or 0)
    if job.elapsed > 5 then return selectionStop(job.unchecked or "Selection is still settling. Click again when it is ready.") end
    local revision = tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0
    local selected, complete = roster()
    if job.awaiting then
        if revision == job.revision or not complete then return end
        if not sameRoster(selected,job.expected) then return selectionStop("Selection changed. Choose the rows again.") end
        job.awaiting,job.revision,job.elapsed = nil,revision,0
    elseif revision ~= job.revision then return selectionStop("Selection changed. Choose the rows again.") end
    -- The next step that still changes something: rows already in (or out) are left out of it,
    -- and a step with none left is passed over. A step the runtime refuses is split or left out
    -- (splitStep, skipStep) and the next one tried at once.
    while true do
        local step, guids, expected
        while true do
            step = job.steps[job.next]
            if not step then
                if job.skipped then return selectionStop(skippedText(job.skipped)) end
                ResultStatus(); return selectionStop()
            end
            guids, expected = {}, {}
            if step.op ~= "set" then for k in pairs(selected) do expected[k]=true end end
            local loaded, failure = false, nil
            for _, row in ipairs(step.rows) do
                if not CurrentRow(row) or not Nearby.MultiAvailable(row) then return selectionStop("Refresh Nearby to select these objects.") end
                local valid,reason=ValidateRow(row)
                if valid then loaded = true
                elseif not failure then failure = reason or "An object is no longer loaded. Refresh Nearby." end
                local key = guidKey(row.guid)
                local present = selected[key] == true
                if step.op == "set" or (step.op == "add" and not present) or (step.op == "remove" and present) then
                    guids[#guids+1] = row.guid
                end
                expected[key] = step.op ~= "remove" or nil
            end
            -- One capture answers every row of the step (see LOADED_WAIT): a row that fails while
            -- another passes is gone. When none passes, that capture may only be too old: check
            -- again on the next frames, within the job's 5 s limit, which then names the failure.
            if failure and loaded then return selectionStop(failure) end
            job.unchecked = failure
            if failure then return end
            if #guids > 0 and not (step.op == "set" and sameRoster(selected,expected)) then break end
            job.next = job.next+1
        end
        local count=0; for _ in pairs(expected) do count=count+1 end
        if count>selectionLimit() and count>(tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0) then return selectionStop(("Selection holds at most %d objects. Fewer rows were added."):format(selectionLimit())) end
        -- Each step makes the editor briefly busy while it reads the objects it just selected, and
        -- edits still saving hold it too. Wait for those (within the 5 s limit) instead of failing
        -- the next step; only a drag, carry or placement the player holds stops the job.
        local runtime = EditMode.LayoutsRuntime
        if type(runtime.ReadyToChange)=="function" then
            local ready,reason=runtime.ReadyToChange()
            if not ready then
                local state=EditMode.DockState and EditMode.DockState.Snapshot()
                local held=InCombatLockdown() or EPSILON_EDIT_MODE_DRAGGING==1 or (state and (state.carrying or state.placing))
                if held then return selectionStop(reason or "Finish the current edit first.") end
                return
            end
        end
        local ok, why
        if #guids > 1 then ok, why = runtime.SelectionMany(step.op,guids) else ok, why = runtime.Selection(step.op,guids[1]) end
        if ok then
            job.next,job.expected,job.awaiting = job.next+1,expected,true
            return
        end
        local refused = why == "unavailable" or why == "unloaded"
        if refused and #step.rows > 1 then splitStep(job,step)
        elseif refused and job.several then skipStep(job,step)
        else return selectionStop("Couldn't change the selection. Refresh Nearby and try again.") end
    end
end
local function beginSelection(items)
    if Nearby.selectionJob then return false end
    local selected,complete = roster()
    if not complete then Status("Wait for the current selection to finish loading."); return false end
    local expected={};for key in pairs(selected) do expected[key]=true end
    local loaded,failure=false,nil
    for _,item in ipairs(items) do
        local valid,reason=ValidateRow(item.row)
        if valid then loaded=true
        elseif not failure then failure=reason or "An object is no longer loaded. No selection was changed." end
        if item.op=="set" then expected={} end
        expected[guidKey(item.row.guid)]=item.op~="remove" or nil
    end
    -- A row that fails while another passes is gone, and nothing changes. When none passes, the
    -- capture may only be too old to answer (LOADED_WAIT): the job checks again until it can.
    if failure and loaded then Status(failure);return false end
    local count=0;for _ in pairs(expected) do count=count+1 end
    if count>selectionLimit() and ((items[1] and items[1].op=="set") or count>(tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0)) then Status(("Temporary selection holds at most %d objects. No selection was changed."):format(selectionLimit()));return false end
    local session = EditMode.Session
    local packed = packedSelection()
    Nearby.selectionJob = {steps=selectionSteps(items,packed),next=1,revision=tonumber(EPSILON_EDIT_MODE_MULTIREVISION) or 0,
        serial=Nearby.serial,context=Nearby.context,world=session and session.world,elapsed=0,packed=packed,several=#items>1}
    Nearby.TickSelection(0)
    return true
end
local function rowKey(row) return row.key end
local function selectRows(rows,mode)
    if Nearby.selectionJob then return false end
    local items,seen={},{}
    for _,row in ipairs(rows) do
        if not CurrentRow(row) or not Nearby.MultiAvailable(row) then
            Status("Some objects are no longer available. Refresh Nearby.");return false
        end
        local key=guidKey(row.guid)
        if not seen[key] then
            seen[key]=true
            local operation=mode=="toggle" and (Nearby.IsSelected(row) and "remove" or "add") or "add"
            items[#items+1]={row=row,op=operation}
        end
    end
    if mode=="set" then for i,item in ipairs(items) do item.op=i==1 and "set" or "add" end end
    return #items>0 and beginSelection(items) or false
end
function Nearby.Pick(row, toggle, range)
    if not CurrentRow(row) then return false end
    -- Clean Up has no multi-pick: Ctrl and Shift clicks delete the one row, as world clicks do.
    if Nearby.CleanUpTarget() then return Nearby.CleanUp(row) end
    if not toggle and not range then
        Nearby.anchor=rowKey(row)
        return Nearby.Select(row)
    end
    if not Nearby.MultiAvailable(row) then
        Status("Multi-selection isn't available while a saved group is selected.");return false
    end
    local visible,chosen = Nearby.VisibleRows(),{}
    if range and Nearby.anchor then
        local a,b
        for i,r in ipairs(visible) do if rowKey(r)==Nearby.anchor then a=i end; if rowKey(r)==rowKey(row) then b=i end end
        if a and b then
            for i=math.min(a,b),math.max(a,b) do
                if not Nearby.MultiAvailable(visible[i]) then Status("These objects are no longer available."); return false end
                chosen[#chosen+1]=visible[i]
            end
        end
    end
    if #chosen==0 then chosen[1]=row end
    Nearby.anchor=rowKey(row)
    return selectRows(chosen,range and "add" or "toggle")
end
function Nearby.SelectAll()
    if Nearby.CleanUpTarget() then return false end
    local rows=Nearby.VisibleRoots()
    for _,row in ipairs(rows) do
        if not Nearby.MultiAvailable(row) then Status("Only loaded objects can be selected."); return false end
    end
    if #rows==0 then return false end
    if #rows>selectionLimit() then Status(("Show at most %d rows to select all."):format(selectionLimit())); return false end
    Nearby.anchor=nil
    return selectRows(rows,"set")
end

local function Label(parent, text, x, y)
    local label = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", x, y)
    label:SetText(text)
    EditMode.LiteButtonSkin.Font(label, 11)
    return label
end

local function Field(parent, name, x, y, width, limit)
    local field = CreateFrame("EditBox", name, parent, "InputBoxTemplate")
    field:SetSize(width, 24); field:SetPoint("TOPLEFT", x, y)
    field:SetAutoFocus(false); field:SetMaxLetters(limit)
    EditMode.LiteButtonSkin.Font(field, 11)
    field:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return field
end

-- The layouts presentation draws its window the way the Inspector (LayoutsInspector.lua) and the
-- Catalogue draw theirs: the rounded gold window with its header strip, the title and its glyph
-- at the left, inspector fields and plates, a section line and a dark rounded well for the list.
local INSPECTOR = {title={1,.82,0}, accent={.851,.698,.353}, body={.937,.898,.812},
    muted={.663,.616,.518}, dim={.549,.510,.439}, cream={.788,.725,.561}, rule={.84,.70,.38,.25}}
local LIST_ROW, LIST_INSET = 22, 13
local function Art(name) return EditMode.MEDIA.."layouts/inspector-"..name..".tga" end
local setUIFont = EditMode.UIFont and EditMode.UIFont.Set or function(label, path, size, flags) label:SetFont(path, size, flags) end
local function InspectorFont(label, size, color)
    setUIFont(label, EditMode.MEDIA.."layouts/inspector-font.ttf", size, "")
    label:SetShadowColor(0,0,0,1); label:SetShadowOffset(1,-1)
    if color then label:SetTextColor(unpack(color)) end
end
local function InspectorText(parent, text, size, color)
    local label = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    InspectorFont(label, size, color); label:SetJustifyH("LEFT"); label:SetWordWrap(false)
    label:SetText(text or "")
    return label
end
-- Three-slice art 128 texels wide: the caps keep their width and the middle stretches.
local function Slices(frame, file, cap, artWidth, layer, sublevel)
    local u, v, c = artWidth/128, 22/32, cap/128
    local list = {}
    for i = 1,3 do
        local t = frame:CreateTexture(nil, layer or "BACKGROUND", nil, sublevel or 0); list[i] = t
        SheetTexture(t, file)
    end
    list[1]:SetPoint("TOPLEFT"); list[1]:SetPoint("BOTTOMLEFT"); list[1]:SetWidth(cap); SheetCoord(list[1],0,c,0,v)
    list[3]:SetPoint("TOPRIGHT"); list[3]:SetPoint("BOTTOMRIGHT"); list[3]:SetWidth(cap); SheetCoord(list[3],u-c,u,0,v)
    list[2]:SetPoint("TOPLEFT",cap,0); list[2]:SetPoint("BOTTOMRIGHT",-cap,0); SheetCoord(list[2],c,u-c,0,v)
    return list
end
local function ShowSlices(list, shown, alpha)
    for _, t in ipairs(list or {}) do
        t:SetShown(shown and true or false)
        if alpha then t:SetAlpha(alpha) end
    end
end
local function InspectorField(parent, width, height, limit, numeric)
    local box = CreateFrame("EditBox", nil, parent)
    box:SetSize(width, height); box:SetAutoFocus(false); box:SetMaxLetters(limit)
    InspectorFont(box, numeric and 10.5 or 11.5, {1,1,1}); box:SetTextInsets(6,6,0,0)
    box.InspectorArt = Slices(box, Art("field"), 6, 65)
    local function paint(self)
        local file = Art(self:HasFocus() and "field-focus" or "field")
        for _, t in ipairs(self.InspectorArt) do SheetSwap(t, file) end
        -- Edit Mode's keys stop at once while a field has the keyboard, as in Settings.
        if self:HasFocus() and EditMode.ReleaseLiteNudges then EditMode.ReleaseLiteNudges(true) end
        if EditMode.RefreshKeyboardInputProtection then EditMode.RefreshKeyboardInputProtection() end
    end
    box:HookScript("OnEditFocusGained", paint); box:HookScript("OnEditFocusLost", paint)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return box
end
-- An inspector plate: an icon plate (a glyph) or a text plate, lit while toggled.
local function Plate(parent, width, height, text, glyph)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(width, height); b:SetMotionScriptsWhileDisabled(true)
    local file = Art(glyph and "icon" or "button")
    b.PlateArt = Slices(b, file, 7, 128, "BACKGROUND", 2)
    b.LitArt = Slices(b, file, 7, 128, "BORDER")
    ShowSlices(b.LitArt, false)
    for _, t in ipairs(b.LitArt) do t:SetBlendMode("ADD"); t:SetAlpha(.3) end
    b.HoverArt = Slices(b, file, 7, 128, "HIGHLIGHT")
    for _, t in ipairs(b.HoverArt) do t:SetBlendMode("ADD"); t:SetAlpha(.22) end
    if glyph then
        b.Glyph = EditMode.BarChips.Glyph(b, glyph, 14); b.Glyph:ClearAllPoints(); b.Glyph:SetPoint("CENTER")
        b.Glyph:SetVertexColor(unpack(INSPECTOR.accent))
    else
        b.Label = InspectorText(b, text, 10, INSPECTOR.body)
        b.Label:ClearAllPoints(); b.Label:SetPoint("CENTER", 0, 0)
    end
    function b:SetToggled(on)
        self.toggled = on and true or false
        ShowSlices(self.LitArt, self.toggled)
        if self.Label then self.Label:SetTextColor(unpack(self.toggled and INSPECTOR.title or INSPECTOR.body)) end
    end
    b:SetScript("OnMouseDown", function(self) if self:IsEnabled() then ShowSlices(self.PlateArt, true, .75) end end)
    b:SetScript("OnMouseUp", function(self) ShowSlices(self.PlateArt, true, 1) end)
    return b
end

local function HideRowTooltip(button)
    if panel then panel.Previews:HideTooltip(button) end
    if GameTooltip:IsOwned(button) then GameTooltip:Hide() end
end

-- Layouts Grid tiles are drawn as the Catalogue draws its tiles (Catalogue/Cell.lua): a
-- see-through navy well, a thin rim (gold when selected, pale gold on hover) and the object's
-- name along the bottom, with the preview above it. The art ships with the Catalogue.
local TILE_SIZE, TILE_STEP, TILE_OFFSET, TILE_GAP, TILE_PREVIEW = 86, 94, 6, 8, 62
local TILE_CAPTION = {.902,.863,.776}
local function TileArt(button)
    if button.Tile then return button.Tile end
    local catalogue = _G.EpsilonGameobjectCatalogue
    if not (catalogue and catalogue.MEDIA) then return nil end
    local media = catalogue.MEDIA.."catalogue/"
    local function masked(file, mask, layer, sublevel)
        local t = button:CreateTexture(nil, layer, nil, sublevel); t:SetTexture(media..file); t:SetAllPoints()
        local m = button:CreateMaskTexture(nil, layer, nil, sublevel); m:SetAllPoints()
        m:SetTexture(media..mask, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        t:AddMaskTexture(m)
        return t
    end
    local tile = {}
    -- The well: the Catalogue's navy fill at half brightness, 80% opaque, inside the rounded mask.
    tile.Fill = masked("layout-cell-fill.tga", "layout-cell-mask.tga", "BACKGROUND", 2)
    tile.Fill:SetVertexColor(.5,.5,.5); tile.Fill:SetAlpha(.8)
    -- Rims are the tile art cut to its border, so the well stays see-through.
    tile.Rim = masked("layout-cell.tga", "layout-cell-border-mask.tga", "BORDER", 1)
    tile.Selected = masked("layout-cell-pressed.tga", "layout-cell-border-mask.tga", "BORDER", 2)
    tile.Hover = masked("layout-cell-hover.tga", "layout-cell-border-mask.tga", "HIGHLIGHT", 0)
    tile.Caption = button:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    tile.Caption:SetFont("Fonts\\ARIALN.TTF", 11, ""); tile.Caption:SetShadowColor(0,0,0,1); tile.Caption:SetShadowOffset(1,-1)
    tile.Caption:SetTextColor(unpack(TILE_CAPTION))
    tile.Caption:SetPoint("BOTTOMLEFT", 4, 4); tile.Caption:SetPoint("BOTTOMRIGHT", -4, 4); tile.Caption:SetHeight(13)
    tile.Caption:SetJustifyH("CENTER"); tile.Caption:SetWordWrap(false)
    button.Tile = tile
    return tile
end
local function ShowTile(button, shown)
    local tile = button.Tile
    button.tileShown = shown and tile ~= nil or false
    if not tile then return end
    for _, region in ipairs({tile.Fill, tile.Rim, tile.Hover, tile.Caption}) do region:SetShown(shown) end
    if not shown then tile.Selected:Hide() end
end

local function RowSelection(button)
    if not button.Check or not button.row then return end
    local selected,partial=Nearby.IsSelected(button.row)
    local available=Nearby.MultiAvailable(button.row)
    -- Clean Up never selects, so its rows carry no check box.
    button.Check:SetShown(not Nearby.CleanUpTarget())
    local art=EditMode.LayoutsArt
    if art and art.members["checkbox-default"] then
        art.Set(button.Check.Icon,selected and "checkbox-selected" or partial and "checkbox-partial-default" or "checkbox-default")
    end
    button.Check:SetEnabled(available and not Nearby.selectionJob)
    button.Check:SetAlpha(available and 1 or .35)
    -- A list row takes the catalogue's selected-row wash; a Catalogue tile its gold rim and a
    -- gold name; a grid cell without the Catalogue's art keeps a flat tint.
    local lit=(selected or partial) and true or false
    local list=not button.gridMode and button.SelectedArt~=nil
    local tile=button.gridMode and button.tileShown and button.Tile
    button.Selected:SetShown(lit and not list and not tile)
    button.Selected:SetAlpha(selected and 1 or .42)
    ShowSlices(button.SelectedArt,lit and list,selected and 1 or .42)
    if tile then
        tile.Selected:SetShown(lit);tile.Selected:SetAlpha(selected and 1 or .5)
        tile.Caption:SetTextColor(unpack(selected and INSPECTOR.title or TILE_CAPTION))
    end
    button.Name:SetTextColor(unpack(selected and INSPECTOR.title or INSPECTOR.body))
end

local function InitButton(button, row, grid)
    if not button.Name then
        button.Background = button:CreateTexture(nil, "BACKGROUND")
        button.Background:SetAllPoints()
        local catalogue = _G.EpsilonGameobjectCatalogue
        if catalogue and catalogue.MEDIA then
            button.CellTexture = catalogue.MEDIA .. "catalogue/cell-default.tga"
            button.Background:SetTexture(button.CellTexture)
        else
            button.Background:SetColorTexture(0, 0, 0, 0.3)
        end
        button.Name = Label(button, "", 6, 0)
        button.Name:SetHeight(14); button.Name:SetWordWrap(false)
        button:SetScript("OnClick", function(self)
            if Nearby.CleanUpTarget() then Nearby.CleanUp(self.row)
            elseif panel.layoutsMode then Nearby.Pick(self.row,IsControlKeyDown(),IsShiftKeyDown())
            else Nearby.Select(self.row) end
        end)
        button:SetScript("OnEnter", function(self)
            if not self.row then return end
            -- Retail's placed decor list plays its hover sound on each entry.
            if EditMode.HousingSounds then EditMode.HousingSounds.Play("hover", { minGap = 0.03 }) end
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            -- gsub also returns a count; keep it out of SetText's color arguments.
            local name = self.row.name:gsub("|", "||")
            GameTooltip:SetText(name, NORMAL_FONT_COLOR.r, NORMAL_FONT_COLOR.g, NORMAL_FONT_COLOR.b)
            local cleanup=Nearby.CleanUpTarget()
            if self.row.doodad then
                GameTooltip:AddLine((self.row.kind==2 and "Map WMO" or "Map M2 doodad").." / ID "..self.row.uid, 1, 1, 1)
                if cleanup=="doodads" and DoodadAction()=="import" then
                    GameTooltip:AddLine("Clean Up imports this doodad as an object.", .45, .9, .5, true)
                elseif cleanup=="doodads" then
                    GameTooltip:AddLine("Clean Up deletes this doodad.", 1, .45, .4, true)
                end
            else
                GameTooltip:AddLine("Entry "..self.row.entry.." / Loaded object", 1, 1, 1)
                if cleanup=="objects" then
                    GameTooltip:AddLine("Clean Up deletes this object.", 1, .45, .4, true)
                elseif cleanup then
                    GameTooltip:AddLine(DOODAD_TARGET, .7, .65, .55, true)
                elseif panel.layoutsMode and not Nearby.MultiAvailable(self.row) then
                    GameTooltip:AddLine("Click to select. Multi-selection isn't available while a saved group is selected.",.7,.65,.55,true)
                end
            end
            panel.Previews:ShowTooltip(self)
            GameTooltip:Show()
            -- The world highlights the row's object or doodad as if the cursor were on it.
            Nearby.HoverRow(self.row)
        end)
        button:SetScript("OnLeave", function(self)
            HideRowTooltip(self)
            Nearby.ClearListHover(self.row)
        end)
        button:SetScript("OnHide", function(self)
            HideRowTooltip(self)
            Nearby.ClearListHover(self.row)
            panel.Previews:Release(self)
        end)
        button:EnableMouseWheel(true)
        button:SetScript("OnMouseWheel", function(_, delta) panel.Scroll:OnMouseWheel(delta) end)
    end
    button.row = row
    button.Background:SetShown(grid)
    -- Match the catalogue's additive cell-border glow. Rebind the highlight
    -- with the pooled button so List keeps its full-width text-row treatment.
    button:SetHighlightTexture(grid and (button.CellTexture or "Interface/Buttons/WHITE8X8")
        or "Interface/QuestFrame/UI-QuestTitleHighlight", "ADD")
    local highlight = button:GetHighlightTexture()
    highlight:SetAllPoints(button)
    highlight:SetDrawLayer(grid and "BORDER" or "HIGHLIGHT")
    highlight:SetAlpha(grid and (button.CellTexture and 0.75 or 0.12) or 1)
    button.Name:SetShown(not grid)
    button.Name:ClearAllPoints()
    if not grid then
        button.Name:SetPoint("LEFT", 6, 0); button.Name:SetPoint("RIGHT", -6, 0)
        button.Name:SetJustifyH("LEFT")
    end
    button.Name:SetText((row.name:gsub("|", "||")))
    if panel.layoutsMode then
        if not button.Check then
            local Chips=EditMode.BarChips
            button.Selected=button:CreateTexture(nil,"BACKGROUND",nil,1);button.Selected:SetAllPoints()
            button.Selected:SetColorTexture(115/255,71/255,15/255,.72)
            -- List rows: the catalogue's selected-row wash (its art ships with the catalogue)
            -- and the Inspector's rounded hover wash.
            local catalogue=_G.EpsilonGameobjectCatalogue
            if catalogue and catalogue.MEDIA then
                button.SelectedArt=Slices(button,catalogue.MEDIA.."catalogue/row-highlight.tga",4,128,"BACKGROUND",2)
                ShowSlices(button.SelectedArt,false)
            end
            button.HoverArt=Slices(button,Art("row-hover"),4,128,"HIGHLIGHT")
            button.Check=CreateFrame("Button",nil,button);button.Check:SetSize(18,22)
            button.Check.Icon=button.Check:CreateTexture(nil,"ARTWORK");button.Check.Icon:SetSize(14,14);button.Check.Icon:SetPoint("CENTER")
            button.Check:SetScript("OnClick",function() if not Nearby.CleanUpTarget() then Nearby.Pick(button.row,true,false) end end)
            button.ObjectIcon=Chips.Glyph(button,"object",13,24,0);button.ObjectIcon:SetVertexColor(unpack(INSPECTOR.cream))
            button.Distance=InspectorText(button,"",10,INSPECTOR.muted)
            button.Distance:ClearAllPoints();button.Distance:SetPoint("RIGHT",-7,0);button.Distance:SetJustifyH("RIGHT")
            panel.RowButtons=panel.RowButtons or {};panel.RowButtons[#panel.RowButtons+1]=button
        end
        button.gridMode=grid
        local tile=grid and TileArt(button)
        ShowTile(button,tile and true or false)
        button.Background:SetShown(grid and not tile)
        if tile then
            tile.Caption:SetText((row.name:gsub("|","||")))
            -- The tile's own pale rim is the hover; the native highlight stays clear.
            button:SetHighlightTexture("Interface/Buttons/WHITE8X8","ADD");button:GetHighlightTexture():SetAlpha(0)
        end
        -- The check box sits over the tile's corner, above the preview scene.
        button.Check:ClearAllPoints();button.Check:SetPoint(grid and "TOPLEFT" or "LEFT",grid and 3 or 3,grid and -2 or 0)
        button.Check:SetFrameLevel(button:GetFrameLevel()+(grid and 6 or 1))
        button.Check:Show();button.ObjectIcon:SetShown(not grid);button.Distance:SetShown(not grid)
        button.ObjectIcon:ClearAllPoints();button.ObjectIcon:SetPoint("LEFT",24,0)
        EditMode.LayoutsArt.Set(button.ObjectIcon,"glyph-object")
        button.Distance:SetText(row.distance and string.format("%.0f yd",row.distance) or "")
        InspectorFont(button.Name,10.5)
        button.Name:SetShown(not grid)
        ShowSlices(button.HoverArt,not grid)
        if not grid then
            -- The name runs from the glyph to the distance and ends in an ellipsis.
            button.Name:ClearAllPoints();button.Name:SetPoint("LEFT",42,0)
            button.Name:SetPoint("RIGHT",row.distance and button.Distance or button,row.distance and "LEFT" or "RIGHT",row.distance and -6 or -7,0)
            button.Name:SetWidth(0)
            -- The rounded hover wash draws the highlight; the native one stays clear.
            button:SetHighlightTexture("Interface/Buttons/WHITE8X8","ADD");button:GetHighlightTexture():SetAlpha(0)
        end
        RowSelection(button)
    elseif button.Check then
        button.Check:Hide();button.ObjectIcon:Hide();button.Distance:Hide();button.Selected:Hide()
        ShowSlices(button.SelectedArt,false);ShowSlices(button.HoverArt,false);ShowTile(button,false)
        EditMode.LiteButtonSkin.Font(button.Name,11)
    end
    local tiled=button.tileShown==true
    panel.Previews:Bind(button, row, grid, tiled and TILE_PREVIEW or nil)
    if grid and button.Preview then
        -- A tile's preview sits above its name; a plain cell centres it.
        button.Preview:ClearAllPoints();button.Preview:SetPoint("CENTER",0,tiled and 6 or 0)
    end
end

local function ResetRow(frame)
    for _, button in ipairs(frame.buttons or {}) do
        HideRowTooltip(button)
        if button.row then Nearby.ClearListHover(button.row) end
        panel.Previews:Release(button)
        button.row = nil; button:Hide()
    end
end

-- The 9.2.7 catalogue uses a linear ScrollBox whose elements contain a row of
-- pooled buttons. There is no native grid-view constructor on this client.
local function InitRow(frame, element)
    ResetRow(frame)
    frame.buttons = frame.buttons or {}
    frame:EnableMouseWheel(true)
    frame:SetScript("OnMouseWheel", function(_, delta) panel.Scroll:OnMouseWheel(delta) end)
    for index, row in ipairs(element.objects) do
        local button = frame.buttons[index]
        if not button then
            button = CreateFrame("Button", nil, frame)
            frame.buttons[index] = button
        end
        button:ClearAllPoints()
        if element.grid and panel.layoutsMode then
            -- Three Catalogue-style tiles across the list well, clear of its scrollbar lane.
            button:SetSize(TILE_SIZE, TILE_SIZE)
            button:SetPoint("TOPLEFT", TILE_OFFSET + (index - 1) * TILE_STEP, 0)
        elseif element.grid then
            button:SetSize(GRID_WIDTH, GRID_HEIGHT)
            button:SetPoint("TOPLEFT", (index - 1) * GRID_STEP, 0)
        else
            button:SetPoint("TOPLEFT"); button:SetPoint("BOTTOMRIGHT")
        end
        InitButton(button, row, element.grid)
        button:Show()
    end
end

function Nearby.SetView(mode)
    Nearby.view = mode == "grid" and "grid" or "list"
    if EditMode.db then
        EditMode.db.nearbyObjects = EditMode.db.nearbyObjects or {}
        EditMode.db.nearbyObjects.view = Nearby.view
    end
    if panel then Nearby.Render() end
end

local function PlaceDetached(f, left, top)
    -- Store the position outside Lite's scale so the floating window resizes
    -- around its own top-left corner instead of moving across the screen.
    local anchor = f.DetachedAnchor
    if not anchor then
        anchor = CreateFrame("Frame", nil, UIParent)
        anchor:SetSize(1, 1)
        f.DetachedAnchor = anchor
    end
    local scale = f:GetEffectiveScale() / UIParent:GetEffectiveScale()
    anchor:ClearAllPoints()
    anchor:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left * scale, top * scale)
    f:ClearAllPoints()
    f:SetPoint("TOPLEFT", anchor, "TOPLEFT", 0, 0)
end

local function FinishDrag(f)
    if not f.moving then return end
    f:StopMovingOrSizing()
    f.moving = nil
    PlaceDetached(f, f:GetLeft(), f:GetTop())
end

-- Layouts: the title bar moves the window at any time, as Settings' does, and the spot is saved
-- with the other layout frames (LayoutFrames positions.nearby), so it reopens there and Reset
-- positions brings it back to its default.
local function StartLayoutsDrag(f)
    if f.moving or InCombatLockdown() then return end
    f.moving = true
    f:StartMoving()
end
local function FinishLayoutsDrag(f)
    if not f.moving then return end
    f:StopMovingOrSizing()
    f.moving = nil
    local Layout = EditMode.LayoutFrames
    local layer = Layout and Layout.layer
    local x, y = f:GetLeft(), f:GetBottom()
    if not (layer and x and y and Layout.Active()) then return end
    local ratio = f:GetEffectiveScale() / layer:GetEffectiveScale()
    local w, h = f:GetWidth() * f:GetScale(), f:GetHeight() * f:GetScale()
    local sw, sh = layer:GetWidth(), layer:GetHeight()
    x, y = Layout.SnapPosition(x * ratio, y * ratio, w, h, sw, sh)
    x, y = Layout.ClampPosition(x, y, w, h, sw, sh)
    Layout.Preferences().positions.nearby = Layout.Spot(x, y)
    Layout.Anchor(f, nil, x, y, w, h)
    local item = Layout.frames.nearby
    if item and item.frame == f then item.x, item.y = x, y end
end

local function Create()
    if panel then return panel end
    local f = CreateFrame("Frame", "EpsilonEditModeFind", EpsilonEditModeBar, "BackdropTemplate")
    _G.EpsilonEditModeNearbyObjects = f -- retained for integrations and legacy controls
    f:SetSize(370, 400)
    f:SetPoint("TOPRIGHT", EpsilonEditModeBar, "TOPLEFT", -8, 0)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true); f:EnableMouse(true)
    f:SetMovable(true); f:SetToplevel(true)
    f.TitleText = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.TitleText:SetPoint("TOPLEFT", 18, -10); f.TitleText:SetText("Nearby Objects")
    EditMode.LiteButtonSkin.Font(f.TitleText, 13)
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    f.LegacyClose=close
    close:SetSize(32, 32); close:SetPoint("TOPRIGHT", -1, 1)
    close:SetScript("OnClick", function() f:Hide() end)
    f.ViewButtons = {}
    for index, mode in ipairs({"list", "grid"}) do
        local button = CreateFrame("Button", nil, f)
        button:SetSize(44, 24); button:SetPoint("TOPRIGHT", -43 - (2 - index) * 46, -4)
        EditMode.LiteButtonSkin.Apply(button, "watch", 10)
        button:SetText(mode == "grid" and "Grid" or "List")
        button:SetScript("OnClick", function() Nearby.SetView(mode) end)
        f.ViewButtons[mode] = button
    end
    local drag = CreateFrame("Button", nil, f)
    f.DragHandle = drag
    drag:SetPoint("TOPLEFT", 2, -2)
    drag:SetPoint("TOPRIGHT", f.ViewButtons.list, "TOPLEFT", -2, 0)
    drag:SetHeight(29); drag:RegisterForDrag("LeftButton")
    drag:SetScript("OnDragStart", function()
        if f.layoutsMode then StartLayoutsDrag(f); return end
        -- Detach only the anchor, preserving the inherited size and position.
        PlaceDetached(f, f:GetLeft(), f:GetTop())
        f.moving = true
        f:StartMoving()
    end)
    drag:SetScript("OnDragStop", function()
        if f.layoutsMode then FinishLayoutsDrag(f) else FinishDrag(f) end
    end)
    f.DistanceLabel=Label(f, "Distance", 18, -50)
    f.Distance = Field(f, "EpsilonEditModeNearbyDistance", 78, -42, 68, 12)
    f.FilterLabel=Label(f, "Name or entry (loaded objects)", 18, -79)
    f.Filter = Field(f, "EpsilonEditModeNearbyFilter", 23, -94, 324, 210)
    local search = CreateFrame("Button", nil, f)
    search:SetPoint("TOPRIGHT", -18, -42); search:SetSize(108, 27)
    EditMode.LiteButtonSkin.Apply(search, "watch", 11)
    search:SetText("Refresh");f.Search=search
    local function Query()
        f.Distance:ClearFocus(); f.Filter:ClearFocus()
        Nearby.Refresh(f.Distance:GetText(), f.Filter:GetText())
    end
    search:SetScript("OnClick", Query)
    f.Distance:SetScript("OnEnterPressed", Query); f.Filter:SetScript("OnEnterPressed", Query)
    local scroll = CreateFrame("Frame", "EpsilonEditModeNearbyScroll", f, "WowScrollBoxList")
    scroll:SetPoint("TOPLEFT", 18, -129); scroll:SetPoint("BOTTOMRIGHT", -36, 43)
    scroll:EnableMouseWheel(true)
    scroll:SetClipsChildren(true); scroll.ScrollTarget:SetClipsChildren(true)
    local view = CreateScrollBoxListLinearView()
    view:SetPadding(0, 0, 0, 0, 2)
    view:SetElementExtent(26)
    view:SetElementInitializer("Frame", nil, InitRow)
    view:SetElementResetter(ResetRow)
    local bar = CreateFrame("EventFrame", nil, f, "MinimalScrollBar")
    bar:SetPoint("TOPLEFT", scroll, "TOPRIGHT", 8, 0)
    bar:SetPoint("BOTTOMLEFT", scroll, "BOTTOMRIGHT", 8, 0)
    bar.Back:SetPoint("TOP", bar, "TOP", 0, -4)
    bar.Forward:SetPoint("BOTTOM", bar, "BOTTOM", 0, 4)
    ScrollUtil.InitScrollBoxListWithScrollBar(scroll, bar, view)
    scroll:SetPanExtent(28)
    f.Scroll, f.ScrollBar, f.View = scroll, bar, view
    f.Previews = EditMode.NearbyPreviews.Create(scroll)
    f.Status = Label(f, "", 15, -365)
    f.Status:ClearAllPoints(); f.Status:SetPoint("BOTTOMLEFT", 15, 10)
    f.Status:SetSize(340, 28); f.Status:SetJustifyH("LEFT")
    f.Status:SetTextColor(0.85, 0.85, 0.85)
    f:Hide()
    f:SetScript("OnHide", function()
        if f.layoutsMode then FinishLayoutsDrag(f) else FinishDrag(f) end
        f.Distance:ClearFocus(); f.Filter:ClearFocus()
        Nearby.Close()
    end)
    f:SetScript("OnUpdate", function(_, elapsed)
        if Nearby.context and (not EditMode.ContextMatches(Nearby.context)
            or (Nearby.snapshot and EditMode.Session and Nearby.snapshot.world~=EditMode.Session.world)) then
            Nearby.serial = Nearby.serial + 1; Nearby.context = nil
            CancelSelection(); Nearby.ClearListHover(); Nearby.retry = nil
            Nearby.rows, Nearby.deleted, Nearby.snapshot, Nearby.capped = {}, {}, nil, nil; Nearby.Render()
            Nearby.ForgetSelectionMemo()
            f.Previews:Clear()
            Status("Location changed. Refresh loaded objects here.")
        end
        f.Previews:Tick(elapsed)
        Nearby.TickSelection(elapsed)
        Nearby.TickWaiting()
        Nearby.TickCleanUp()
        -- The first census of the map's doodads is a moment away: read the list again.
        if Nearby.retry then
            Nearby.retry = Nearby.retry - elapsed
            if Nearby.retry <= 0 then
                Nearby.retry, Nearby.retrying = nil, true
                Nearby.Refresh(f.Distance:GetText(), f.Filter:GetText())
                Nearby.retrying = nil
            end
        end
        if f.layoutsMode then
            if f.queryDelay then
                f.queryDelay=f.queryDelay-elapsed
                if f.queryDelay<=0 then f.queryDelay=nil;Nearby.Refresh(f.Distance:GetText(),f.Filter:GetText()) end
            end
            f.selectionElapsed=(f.selectionElapsed or 0)+elapsed
            if f.selectionElapsed>=.1 then
                f.selectionElapsed=0
                for _,button in ipairs(f.RowButtons or {}) do if button:IsShown() then RowSelection(button) end end
                f.Count:SetText(Nearby.Footer())
                local roots=Nearby.VisibleRoots()
                local valid=#roots>0 and not Nearby.selectionJob
                local count=0
                for _,row in ipairs(roots) do
                    valid=valid and Nearby.MultiAvailable(row)
                    count=count+1
                end
                valid=valid and count<=selectionCapacity() and not Nearby.CleanUpTarget()
                f.SelectAll:SetEnabled(valid)
                f.SelectAll:SetAlpha(valid and 1 or .4)
                if f.LayoutSource then f.LayoutSource.Refresh() end
            end
        end
    end)
    EditMode.LiteUI.ApplyOptionsChrome(f,EditMode.DockSkin~=nil)
    -- Without the layouts (before the settings load) the window hangs off the old bar.
    EpsilonEditModeBar:HookScript("OnHide", function() if not f.layoutsMode then f:Hide() end end)
    UISpecialFrames[#UISpecialFrames + 1] = "EpsilonEditModeNearbyObjects"
    panel = f
    return f
end

-- The list well's corners and edges, anchored to the window so the list can narrow for its
-- scrollbar while the well keeps its place.
local function PlaceWell(f, top, bottom)
    local well = f.ListWell
    if well.top == top and well.bottom == bottom then return end
    well.top, well.bottom = top, bottom
    local corners = {{"TOPLEFT", 11, -top}, {"TOPRIGHT", -11, -top}, {"BOTTOMLEFT", 11, bottom}, {"BOTTOMRIGHT", -11, bottom}}
    for i, corner in ipairs(corners) do
        for _, t in ipairs(well.corners[i]) do t:ClearAllPoints(); t:SetPoint(corner[1], f, corner[1], corner[2], corner[3]) end
    end
end
local function CreateWell(f)
    -- Regions of the window itself, so the list and its rows always draw above them.
    local well = {corners = {}, textures = {}}
    local slices = {}
    for i = 1,9 do
        local fill = f:CreateTexture(nil, "BACKGROUND", nil, 4); fill:SetTexture(Art("mask")); fill:SetVertexColor(0,0,0,.45)
        local rim = f:CreateTexture(nil, "BORDER", nil, 2); SheetTexture(rim, Art("gold")); rim:SetAlpha(.25)
        slices[i] = {fill, rim}
        well.textures[#well.textures+1] = fill; well.textures[#well.textures+1] = rim
    end
    local uv = {0, 12/128, 1-12/128, 1}
    for row = 1,3 do for col = 1,3 do
        for _, t in ipairs(slices[(row-1)*3+col]) do SheetCoord(t, uv[col], uv[col+1], uv[row], uv[row+1]) end
    end end
    -- Corners are 8 units square; edges and the middle stretch between them.
    for _, i in ipairs({1, 3, 7, 9}) do for _, t in ipairs(slices[i]) do t:SetSize(8, 8) end end
    well.corners = {slices[1], slices[3], slices[7], slices[9]}
    for k = 1,2 do
        local tl, tr, bl, br = slices[1][k], slices[3][k], slices[7][k], slices[9][k]
        local top, left, middle, right, bottom = slices[2][k], slices[4][k], slices[5][k], slices[6][k], slices[8][k]
        top:SetPoint("TOPLEFT", tl, "TOPRIGHT"); top:SetPoint("BOTTOMRIGHT", tr, "BOTTOMLEFT")
        bottom:SetPoint("TOPLEFT", bl, "TOPRIGHT"); bottom:SetPoint("BOTTOMRIGHT", br, "BOTTOMLEFT")
        left:SetPoint("TOPLEFT", tl, "BOTTOMLEFT"); left:SetPoint("BOTTOMRIGHT", bl, "TOPRIGHT")
        right:SetPoint("TOPLEFT", tr, "BOTTOMLEFT"); right:SetPoint("BOTTOMRIGHT", br, "TOPRIGHT")
        middle:SetPoint("TOPLEFT", tl, "BOTTOMRIGHT"); middle:SetPoint("BOTTOMRIGHT", br, "TOPLEFT")
    end
    return well
end
-- Layouts draws the Inspector's rounded window (Skin.RoundedWindow); the other presentations keep
-- the square options chrome they had.
local function ShowLayoutsChrome(f, shown)
    if f.layoutsChromeShown == shown then return end
    f.layoutsChromeShown = shown
    for _, list in ipairs({f.fill, f.rim, f.shadows, f.windowHeader, f.ListWell.textures}) do
        for _, t in ipairs(list or {}) do t:SetShown(shown) end
    end
    for _, t in ipairs(f.glow or {}) do t:Hide() end
    for i, t in ipairs(f.optionsChrome or {}) do t:SetShown(not shown and f.legacyChrome[i]) end
end
-- The silver scrollbar the Catalogue's lists use: MinimalScrollBar without its step arrows.
local function ArrowlessBar(bar, arrowless)
    local track = bar.Track
    if arrowless and not bar.legacyTrack and track then
        bar.legacyTrack = {}
        local count = type(track.GetNumPoints) == "function" and tonumber((track:GetNumPoints())) or 0
        for i = 1, count do bar.legacyTrack[i] = {track:GetPoint(i)} end
    end
    for _, stepper in ipairs({bar.Back, bar.Forward}) do
        if stepper then stepper:SetShown(not arrowless); stepper:EnableMouse(not arrowless) end
    end
    if not track then return end
    if arrowless then
        track:ClearAllPoints(); track:SetPoint("TOP", bar, "TOP"); track:SetPoint("BOTTOM", bar, "BOTTOM")
    elseif bar.legacyTrack and #bar.legacyTrack > 0 then
        track:ClearAllPoints()
        for _, point in ipairs(bar.legacyTrack) do track:SetPoint(unpack(point)) end
    end
end

local function LayoutsPresentation(f)
    local Skin = EditMode.DockSkin
    if not f.layoutsPresentation then
        f.layoutsPresentation = true
        f.LegacyFilter, f.LegacyDistance = f.Filter, f.Distance
        f.legacyChrome = {}
        for i, t in ipairs(f.optionsChrome or {}) do f.legacyChrome[i] = t:IsShown() and true or false end
        Skin.RoundedWindow(f, {header=true, resize=true})
        f.ListWell = CreateWell(f)
        -- Title bar: the Find glyph and a left-aligned title, then the close button.
        f.TitleGlyph = EditMode.BarChips.Glyph(f, "find", 14)
        f.TitleGlyph:ClearAllPoints(); f.TitleGlyph:SetPoint("TOPLEFT", 10, -10)
        f.TitleGlyph:SetVertexColor(unpack(INSPECTOR.accent))
        f.LayoutTitle = InspectorText(f, "Nearby objects", 13, INSPECTOR.title)
        f.LayoutTitle:SetPoint("TOPLEFT", 31, -8.5); f.LayoutTitle:SetSize(220, 16)
        f.LayoutClose = Skin.Close(f)
        f.LayoutClose:ClearAllPoints(); f.LayoutClose:SetPoint("TOPRIGHT", -1.5, 0)
        f.LayoutClose:SetFrameLevel(f:GetFrameLevel() + 4)
        -- Search row: the filter field and Search again.
        f.LayoutFilter = InspectorField(f, 270, 24, 210)
        f.LayoutFilter:SetPoint("TOPLEFT", 11, -41); f.LayoutFilter:SetTextInsets(27, 8, 0, 0)
        f.FilterGlyph = EditMode.BarChips.Glyph(f.LayoutFilter, "search", 13, 9, 0)
        f.FilterGlyph:SetVertexColor(.81, .77, .67)
        f.FilterHint = InspectorText(f.LayoutFilter, "Filter loaded objects", 11.5, INSPECTOR.dim)
        f.FilterHint:ClearAllPoints(); f.FilterHint:SetPoint("LEFT", 27, 0)
        f.LayoutSearch = Plate(f, 24, 24, nil, "reset"); f.LayoutSearch:SetPoint("TOPRIGHT", -11, -41)
        Skin.Tooltip(f.LayoutSearch, "Search again", "Read the loaded objects around you again.")
        -- Range row.
        f.LayoutWithin = InspectorText(f, "Within", 11, INSPECTOR.body)
        f.LayoutWithin:ClearAllPoints(); f.LayoutWithin:SetPoint("LEFT", f, "TOPLEFT", 11, -83.5)
        f.LayoutDistance = InspectorField(f, 46, 21, 12, true)
        f.LayoutDistance:SetPoint("TOPLEFT", 54, -73); f.LayoutDistance:SetJustifyH("RIGHT")
        f.Unit = InspectorText(f, "yd", 10, INSPECTOR.muted)
        f.Unit:ClearAllPoints(); f.Unit:SetPoint("LEFT", f.LayoutDistance, "RIGHT", 5, 0)
        f.Maximum = InspectorField(f, 40, 21, 3, true)
        f.Maximum:SetPoint("TOPRIGHT", -11, -73); f.Maximum:SetJustifyH("RIGHT")
        f.MaxLabel = InspectorText(f, "Show at most", 11, INSPECTOR.body)
        f.MaxLabel:ClearAllPoints(); f.MaxLabel:SetPoint("RIGHT", f.Maximum, "LEFT", -6, 0)
        Skin.Tooltip(f.LayoutDistance, "Within", "How far to look, in yards. The mouse wheel changes it by 5.")
        Skin.Tooltip(f.Maximum, "Show at most", "How many objects the list shows, from 1 to 100.")
        -- The list's section line, with the List and Grid views at its end.
        local heading = CreateFrame("Frame", nil, f); f.ListHeading = heading
        heading:SetPoint("TOPLEFT", 11, -104); heading:SetSize(298, 13)
        heading.Label = InspectorText(heading, "LOADED OBJECTS", 10, INSPECTOR.accent)
        heading.Label:ClearAllPoints(); heading.Label:SetPoint("LEFT")
        f.LayoutViews = {list=Plate(heading, 34, 20, "List"), grid=Plate(heading, 38, 20, "Grid")}
        f.LayoutViews.grid:SetPoint("RIGHT", 0, 0)
        f.LayoutViews.list:SetPoint("RIGHT", f.LayoutViews.grid, "LEFT", -4, 0)
        for mode, b in pairs(f.LayoutViews) do
            b:SetScript("OnClick", function() Nearby.SetView(mode) end)
            Skin.Tooltip(b, mode == "list" and "List" or "Grid", mode == "list" and "Names and distances." or "Previews of each object.")
        end
        -- Gameobjects or the map's own doodads (Nearby.ChooseSource), in the bar's dropdown chip: a click
        -- flips it, the caret opens the choices.
        local rightmost = f.LayoutViews.list
        local Chips = EditMode.BarChips
        if EditMode.DoodadCleanup and Chips and Chips.Cycle then
            f.LayoutSource = Chips.Cycle(heading, "", 0, 0, 104, Nearby.SOURCES, Nearby.WantedSource,
                function(value) Nearby.ChooseSource(value) end,
                {height=22, caretGap=24, menu=Nearby.SourceMenu, tooltip="Show", help=Nearby.SOURCE_HELP})
            f.LayoutSource:ClearAllPoints(); f.LayoutSource:SetPoint("RIGHT", f.LayoutViews.list, "LEFT", -8, 0)
            rightmost = f.LayoutSource
        end
        heading.Rule = heading:CreateTexture(nil, "BORDER")
        heading.Rule:SetColorTexture(unpack(INSPECTOR.rule)); heading.Rule:SetHeight(1)
        heading.Rule:SetPoint("LEFT", heading.Label, "RIGHT", 8, 0)
        heading.Rule:SetPoint("RIGHT", rightmost, "LEFT", -7, 0)
        -- Footer.
        f.Count = InspectorText(f, "", 10, INSPECTOR.muted)
        -- The longest footer takes two lines beside Select all; the line stays centred on the button.
        f.Count:ClearAllPoints(); f.Count:SetPoint("LEFT", f, "BOTTOMLEFT", 12, 20); f.Count:SetWidth(226); f.Count:SetWordWrap(true)
        f.SelectAll = Plate(f, 64, 20, "Select all"); f.SelectAll:SetPoint("BOTTOMRIGHT", -11, 9)
        f.SelectAll:SetScript("OnClick", Nearby.SelectAll)
        Skin.Tooltip(f.SelectAll, "Select all", "Select the shown loaded objects within your selection limit. Each object is checked again before selection.")
        f.Empty = InspectorText(f.Scroll, "No matching loaded objects.", 10.5, INSPECTOR.muted)
        f.Empty:ClearAllPoints(); f.Empty:SetPoint("TOPLEFT", 8, -7); f.Empty:SetWidth(260)
        function f:LayoutStatus()
            local notice = Nearby.statusNotice == true
            self.Status:SetShown(notice)
            self.Empty:SetShown(not notice and #Nearby.VisibleRows() == 0)
            -- The well's bottom edge: above the footer, or above a notice line.
            local bottom = notice and 58 or 36
            PlaceWell(self, 124, bottom)
            self.Scroll:ClearAllPoints(); self.Scroll:SetPoint("TOPLEFT", LIST_INSET, -126)
            self.Scroll:SetPoint("BOTTOMRIGHT", -(LIST_INSET + (self.listScrolls and 12 or 0)), bottom + 2)
            self.ScrollBar:ClearAllPoints(); self.ScrollBar:SetPoint("TOPRIGHT", -15, -130)
            self.ScrollBar:SetPoint("BOTTOMRIGHT", -15, bottom + 6)
        end
        local function query()
            if f.querying then return end
            f.querying = true
            f.queryDelay = nil; f.Filter:ClearFocus(); f.Distance:ClearFocus()
            Nearby.Refresh(f.Distance:GetText(), f.Filter:GetText())
            f.querying = nil
        end
        f.LayoutSearch:SetScript("OnClick", query)
        f.LayoutFilter:SetScript("OnEnterPressed", query)
        f.LayoutFilter:SetScript("OnTextChanged", function(self, user)
            f.FilterHint:SetShown(self:GetText() == ""); if user then f.queryDelay = .3 end
        end)
        f.LayoutDistance:SetScript("OnEnterPressed", query)
        -- Hooked: SetScript would drop the field's own focus-art hook.
        f.LayoutDistance:HookScript("OnEditFocusLost", function(self) if tonumber(self:GetText()) ~= Nearby.distance then query() end end)
        f.LayoutDistance:EnableMouseWheel(true)
        f.LayoutDistance:SetScript("OnMouseWheel", function(self, delta)
            local n = math.max(.01, math.min(50000, (tonumber(self:GetText()) or Nearby.distance or 10) + delta * 5))
            self:SetText(EditMode.fnum(n)); query()
        end)
        local function maximum(self)
            Nearby.SetMaximum(self:GetText()); self:SetText(tostring(Nearby.GetMaximum())); self:ClearFocus()
        end
        f.Maximum:SetScript("OnEnterPressed", maximum); f.Maximum:HookScript("OnEditFocusLost", maximum)
        f.Maximum:EnableMouseWheel(true); f.Maximum:SetScript("OnMouseWheel", function(self, d)
            Nearby.SetMaximum(Nearby.GetMaximum() + d); self:SetText(tostring(Nearby.GetMaximum()))
        end)
        EditMode.BarMenus.Adopt(f)
        EditMode.LayoutFrames.Ensure():HookScript("OnHide", function() f:Hide() end)
        EditMode.LayoutFrames.Register("nearby", f, {title="Nearby objects", position=function(w, h) return w - 680, h - 566 end})
        f.layoutsWidgets = {f.TitleGlyph, f.LayoutTitle, f.LayoutClose, f.LayoutFilter, f.LayoutSearch, f.LayoutWithin,
            f.LayoutDistance, f.Unit, f.Maximum, f.MaxLabel, heading, f.Count, f.SelectAll}
        f.legacyWidgets = {f.TitleText, f.LegacyClose, f.LegacyFilter, f.LegacyDistance, f.FilterLabel, f.DistanceLabel,
            f.Search, f.ViewButtons.list, f.ViewButtons.grid}
    end
    ShowLayoutsChrome(f, true)
    for _, widget in ipairs(f.legacyWidgets) do widget:Hide() end
    for _, widget in ipairs(f.layoutsWidgets) do widget:Show() end
    f.Filter, f.Distance = f.LayoutFilter, f.LayoutDistance
    if not f.Maximum:HasFocus() then f.Maximum:SetText(tostring(Nearby.GetMaximum())) end
    f:SetSize(320, 470); f:Paint(false)
    ArrowlessBar(f.ScrollBar, true)
    f:LayoutStatus()
    f.Status:ClearAllPoints(); f.Status:SetPoint("BOTTOMLEFT", 12, 34); f.Status:SetSize(296, 22)
    InspectorFont(f.Status, 10, INSPECTOR.body)
    -- The title bar moves the window; the shared unlocked layout frame moves it as well.
    f.DragHandle:EnableMouse(true); f.DragHandle:ClearAllPoints()
    f.DragHandle:SetPoint("TOPLEFT", 2, -2); f.DragHandle:SetPoint("TOPRIGHT", -34, -2); f.DragHandle:SetHeight(30)
end

function Nearby.Render(retainScrollPosition)
    if not panel then return end
    local grid = Nearby.view == "grid"
    if panel.layoutsMode then LayoutsPresentation(panel) end
    local columns = grid and (panel.layoutsMode and 3 or GRID_COLUMNS) or 1
    local visible=Nearby.VisibleRows()
    local doodads = Nearby.source == "doodads"
    if panel.layoutsMode then
        panel.Count:SetText(Nearby.Footer());panel.Status:SetText(Nearby.status or "")
        panel.FilterHint:SetShown(panel.Filter:GetText()=="")
        panel.LayoutTitle:SetText(doodads and "Nearby doodads" or "Nearby objects")
        panel.ListHeading.Label:SetText(doodads and "MAP DOODADS" or "LOADED OBJECTS")
        panel.FilterHint:SetText(doodads and "Filter map doodads" or "Filter loaded objects")
        panel.Empty:SetText(doodads and "No matching map doodads." or "No matching loaded objects.")
        if panel.LayoutSource then panel.LayoutSource.Refresh() end
    else
        panel.TitleText:SetText(doodads and "Nearby Doodads" or "Nearby Objects")
        panel.FilterLabel:SetText(doodads and "Name or ID (map doodads)" or "Name or entry (loaded objects)")
    end
    panel.Previews:SetRows(visible, grid)
    if panel.layoutsMode then
        -- Inspector rows touch, as its member list does; tiles keep a gap.
        panel.View:SetPadding(grid and 4 or 0,grid and 4 or 0,0,0,grid and TILE_GAP or 0)
        panel.View:SetElementExtent(grid and TILE_SIZE or LIST_ROW)
        panel.Scroll:SetPanExtent(grid and TILE_SIZE + TILE_GAP or LIST_ROW)
        for mode, button in pairs(panel.LayoutViews) do button:SetToggled(mode == Nearby.view) end
    else
        panel.View:SetPadding(0,0,0,0,2)
        panel.View:SetElementExtent(grid and GRID_HEIGHT or 26)
        panel.Scroll:SetPanExtent(grid and GRID_HEIGHT + 2 or 28)
        for mode, button in pairs(panel.ViewButtons) do
            EditMode.LiteButtonSkin.SetSelected(button, mode == Nearby.view)
        end
    end
    local data = CreateDataProvider()
    for first = 1, #visible, columns do
        local element = {grid = grid, objects = {}}
        for index = first, math.min(first + columns - 1, #visible) do
            element.objects[#element.objects + 1] = visible[index]
        end
        data:Insert(element)
    end
    panel.Scroll:SetDataProvider(data, retainScrollPosition == true)
    if panel.layoutsMode and type(panel.Scroll.GetDerivedScrollRange)=="function" then
        local range=panel.Scroll:GetDerivedScrollRange()
        if type(range)=="number" then
            -- A scrolling list narrows to give the scrollbar its own lane inside the well.
            local scrolls=range>.5
            panel.ScrollBar:SetShown(scrolls)
            if panel.listScrolls~=scrolls then panel.listScrolls=scrolls;panel:LayoutStatus() end
        end
    end
end

function Nearby.Toggle(anchor)
    local f = Create()
    if f:IsShown() then f:Hide(); return end
    local saved = EditMode.db and EditMode.db.nearbyObjects or {}
    f.layoutsMode = Layouts() or false
    saved.position = nil
    f:ClearAllPoints()
    if f.layoutsMode then
        LayoutsPresentation(f)
        f:SetParent(EditMode.LayoutFrames.Ensure());f:SetScale(1)
        EditMode.LayoutFrames.Apply(true)
    else
        f:SetParent(EpsilonEditModeBar)
        f:SetScale(1); f:SetSize(370,400)
        f:SetPoint("TOPRIGHT", EpsilonEditModeBar, "TOPLEFT", -8, 0)
    end
    Nearby.view = saved.view == "grid" and "grid" or "list"
    Nearby.open = true
    f.Distance:SetText(tostring(saved.distance or 10))
    f.Filter:SetText(saved.filter or "")
    f:Show()
    Nearby.Refresh(f.Distance:GetText(), f.Filter:GetText())
end
