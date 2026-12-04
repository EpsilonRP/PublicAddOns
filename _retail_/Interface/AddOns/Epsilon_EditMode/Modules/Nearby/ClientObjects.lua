local _, E = ...
-- This service owns local browsing. Rows deliberately have no server spawn or group identity.
local Client = {Limit=100}
E.ClientObjects = Client
local current
-- The map doodads' rows (Clean Up's doodad mode), held apart from the loaded objects' rows.
local doodads
local unpack=unpack
local messages={
    inactive="Turn on Edit Mode to browse loaded objects.",
    unavailable="Loaded objects are not ready. Try Refresh once the world has finished loading.",
    stale="The loaded-object list changed. Refresh and try again.",
    unloaded="The object is no longer loaded.",
    arguments="Enter a valid distance, name or entry.",
    distance="Choose a distance greater than 0 and no more than 50000.",
    failed="Could not read loaded objects. Try Refresh again.",
}
local function Reason(value) return messages[value] or messages.failed end
local function World()
    local value=E.Session and tonumber(E.Session.world) or tonumber(_G.EPSILON_EDIT_MODE_BRIDGEWORLD)
    return value and value>0 and value<=9007199254740991 and value==math.floor(value) and value or nil
end
local function Context()
    return E.GetOperationContext and E.GetOperationContext() or tostring(World())
end
local function Key(world,guid)
    return ("%.0f:%08x:%08x:%08x:%08x"):format(world,guid[1],guid[2],guid[3],guid[4])
end
function Client.Available()
    if type(_G.EpsilonEditMode_ClientObjects)~="function" then
        return false,E.RuntimeMissingText() or messages.unavailable
    end
    if not World() then return false,messages.unavailable end
    return true
end
function Client.Invalidate() current=nil;doodads=nil end
local function Decode(bytes,world,context,limit)
    assert(type(bytes)=="string" and #bytes>0 and #bytes<=65536,"Invalid client object snapshot")
    local wire=assert(E.ObjectServiceWire)
    local read=wire.Reader(bytes)
    assert(read:UInt(2)==1,"Unsupported client object snapshot")
    local snapshot={world=read:UInt(8),scan=read:UInt(8),matchedCount=read:UInt(4),
        returnedCount=read:UInt(2)}
    local limited=read:UInt(1)
    assert(snapshot.world==world and snapshot.scan>0 and snapshot.scan<=9007199254740991 and
        snapshot.returnedCount<=limit and snapshot.matchedCount>=snapshot.returnedCount and
        snapshot.matchedCount<=65536 and limited<=1,"Invalid client object snapshot")
    assert((limited==1)==(snapshot.matchedCount>snapshot.returnedCount),"Invalid client object limit")
    snapshot.complete=true;snapshot.limited=limited==1;snapshot.hasMore=snapshot.limited
    snapshot.context=context
    local rows,owners,seen={},{},{}
    for i=1,snapshot.returnedCount do
        local guid={read:UInt(4),read:UInt(4),read:UInt(4),read:UInt(4)}
        assert(guid[1]+guid[2]+guid[3]+guid[4]>0,"Invalid client GUID")
        local entry,fileID,displayId,kind=read:UInt(4),read:UInt(4),read:UInt(4),read:UInt(1)
        if displayId>=2147483648 then displayId=displayId-4294967296 end
        local row={guid=guid,entry=("%.0f"):format(entry),fileID=fileID>0 and fileID or nil,
            displayId=displayId~=0 and math.abs(displayId) or nil,
            type=kind==2 and "wmo" or kind==1 and "m2" or nil,
            x=read:Float(),y=read:Float(),z=read:Float(),distance=read:Float(),
            world=world,scan=snapshot.scan,context=context,clientOnly=true,loaded=true}
        assert(entry>0 and kind<=2 and row.distance>=0 and row.distance<=50000.01 and
            math.abs(row.x)<1000000 and math.abs(row.y)<1000000 and math.abs(row.z)<1000000,"Invalid client object")
        local length=read:UInt(2);assert(length<=128,"Invalid client object name")
        row.name=read:Take(length)
        if row.name=="" then row.name="Object "..row.entry end
        row.key=Key(world,guid);row.clientKey=row.key
        assert(not seen[row.key],"Duplicate client GUID");seen[row.key]=true
        owners[row]={key=row.key,guid={guid[1],guid[2],guid[3],guid[4]}}
        rows[i]=row
    end
    assert(read.pos==#bytes+1,"Trailing client object data")
    return rows,snapshot,owners
end
-- The runtime also lists the models whose Catalogue name holds the filter (ObjectRecords.NamedFiles),
-- sent as little-endian u32 FileDataIDs; it knows only object list names.
local function NamedFiles(filter)
    if filter=="" then return nil end
    local files=E.ObjectRecords.NamedFiles(filter)
    local parts,char,floor={},string.char,math.floor
    for i=1,math.min(#files,65536) do
        local id=files[i]
        parts[i]=char(id%256,floor(id/256)%256,floor(id/65536)%256,floor(id/16777216)%256)
    end
    return table.concat(parts)
end
-- rows, snapshot; or nil, the reason to show and the runtime's word for it ("unavailable" while the
-- runtime's picture of the loaded objects is not ready or is too old to read, "stale" when it changed
-- during the read: both pass in a moment).
function Client.Browse(distance,filter,limit)
    current=nil
    local available,reason=Client.Available()
    if not available then return nil,reason,reason==messages.unavailable and "unavailable" or "newer" end
    distance=tonumber(distance);limit=tonumber(limit) or Client.Limit
    if not distance or distance~=distance or distance<=0 or distance>50000 then return nil,messages.distance end
    if limit~=limit or limit<1 or limit>Client.Limit or limit~=math.floor(limit) then return nil,messages.arguments end
    filter=filter or ""
    if type(filter)~="string" or #filter>240 or filter:find("[%z\001-\031\127]") then return nil,messages.arguments end
    filter=filter:match("^%s*(.-)%s*$")
    local world,context=World(),Context()
    local named=NamedFiles(filter)
    local ok,bytes,why
    if named then ok,bytes,why=pcall(_G.EpsilonEditMode_ClientObjects,"snapshot",world,distance,filter,limit,named)
    else ok,bytes,why=pcall(_G.EpsilonEditMode_ClientObjects,"snapshot",world,distance,filter,limit) end
    if not ok or type(bytes)~="string" or bytes=="" then
        why=ok and messages[why] and why or "failed"
        return nil,Reason(why),why
    end
    local valid,rows,snapshot,owners=pcall(Decode,bytes,world,context,limit)
    if not valid then return nil,messages.failed,"failed" end
    if World()~=world or Context()~=context then return nil,messages.stale,"stale" end
    current={snapshot=snapshot,world=world,scan=snapshot.scan,context=context,owners=owners}
    return rows,snapshot
end
-- FileDataIDs of the loaded objects nearest the character, for applying a selection filter change
-- to the scene first. A new native snapshot retires the previous one, so this reads only while no
-- browsing snapshot is held (the Nearby window keeps one while it lists rows).
function Client.LoadedFileIDs()
    if current or type(_G.EpsilonEditMode_ClientObjects)~="function" then return nil end
    local world=World()
    if not world then return nil end
    local ok,bytes=pcall(_G.EpsilonEditMode_ClientObjects,"snapshot",world,50000,"",Client.Limit)
    if not ok or type(bytes)~="string" or bytes=="" then return nil end
    local valid,rows=pcall(Decode,bytes,world,Context(),Client.Limit)
    if not valid then return nil end
    local fileIDs={}
    for _,row in ipairs(rows) do if row.fileID then fileIDs[#fileIDs+1]=row.fileID end end
    return fileIDs
end
-- Map doodads for the Nearby window: the runtime's last census of Clean Up's doodad mode, nearest the
-- character first. A row carries the doodad's Edit Mode GUID for the list hover alone; changing a doodad
-- goes by its unique ID through DoodadCleanup.
Client.DoodadLimit=2000
local doodadMessages={
    off="Set Clean Up to Doodads to list map doodads.",
    pending="Reading the map's doodads...",
    unavailable="Map doodads are not ready. Try Refresh once the world has finished loading.",
}
function Client.DoodadsAvailable()
    if type(_G.EpsilonEditMode_ClientObjects)~="function" then return false,E.RuntimeMissingText() or doodadMessages.unavailable end
    if not World() then return false,doodadMessages.unavailable end
    return true
end
local DOODAD_GUID_HIGH=0xD00D -- MapDoodadBrush::GuidTag's high word; the kind is in the word below it
local function DecodeDoodads(bytes,world,context,limit)
    assert(type(bytes)=="string" and #bytes>0 and #bytes<=65536,"Invalid doodad list")
    local read=assert(E.ObjectServiceWire).Reader(bytes)
    assert(read:UInt(2)==1,"Unsupported doodad list")
    local snapshot={world=read:UInt(8),scan=read:UInt(8),matchedCount=read:UInt(4),returnedCount=read:UInt(2)}
    local limited=read:UInt(1)
    assert(snapshot.world==world and snapshot.scan>0 and snapshot.scan<=9007199254740991 and
        snapshot.returnedCount<=limit and snapshot.matchedCount>=snapshot.returnedCount and limited<=1,"Invalid doodad list")
    assert((limited==1)==(snapshot.matchedCount>snapshot.returnedCount),"Invalid doodad list limit")
    snapshot.limited=limited==1;snapshot.context=context;snapshot.doodads=true
    -- A map doodad spanning several map chunks can come once per chunk: the first, nearest, row stands
    -- for it and the repeats leave the counts.
    local rows,seen,repeats={},{},0
    for _=1,snapshot.returnedCount do
        local kind,uid,fdid=read:UInt(1),read:UInt(4),read:UInt(4)
        local row={doodad=true,kind=kind,type=kind==2 and "wmo" or "m2",uid=uid,fdid=fdid,fileID=fdid>0 and fdid or nil,
            x=read:Float(),y=read:Float(),z=read:Float(),distance=read:Float(),
            world=world,scan=snapshot.scan,context=context,clientOnly=true,loaded=true}
        assert((kind==1 or kind==2) and uid>0 and row.distance>=0 and row.distance<=50000.01 and
            math.abs(row.x)<1000000 and math.abs(row.y)<1000000 and math.abs(row.z)<1000000,"Invalid doodad")
        row.guid={uid,0,kind,DOODAD_GUID_HIGH}
        row.key=("%.0f:doodad:%d:%d"):format(world,kind,uid);row.clientKey=row.key
        if seen[row.key] then repeats=repeats+1 else seen[row.key]=true;rows[#rows+1]=row end
    end
    assert(read.pos==#bytes+1,"Trailing doodad list data")
    snapshot.returnedCount,snapshot.matchedCount=#rows,snapshot.matchedCount-repeats
    return rows,snapshot
end
-- rows, snapshot; or nil, the reason to show and the runtime's word for it ("pending" while the first
-- census of this place is still to come).
function Client.BrowseDoodads(distance,limit)
    doodads=nil
    local available,reason=Client.DoodadsAvailable()
    if not available then return nil,reason end
    distance=tonumber(distance);limit=tonumber(limit) or Client.Limit
    if not distance or distance~=distance or distance<=0 or distance>50000 then return nil,messages.distance end
    if limit~=limit or limit<1 or limit>Client.DoodadLimit or limit~=math.floor(limit) then return nil,messages.arguments end
    local world,context=World(),Context()
    local ok,bytes,why=pcall(_G.EpsilonEditMode_ClientObjects,"doodads",world,distance,limit)
    if not ok or type(bytes)~="string" or bytes=="" then
        why=ok and why or "failed"
        return nil,doodadMessages[why] or messages[why] or messages.failed,why
    end
    local valid,rows,snapshot=pcall(DecodeDoodads,bytes,world,context,limit)
    if not valid then return nil,messages.failed end
    if World()~=world or Context()~=context then return nil,messages.stale end
    doodads={snapshot=snapshot,world=world,scan=snapshot.scan,context=context,keys={}}
    for _,row in ipairs(rows) do doodads.keys[row]=row.key end
    return rows,snapshot
end
local function CurrentDoodad(row,snapshot)
    return doodads~=nil and (not snapshot or snapshot==doodads.snapshot) and World()==doodads.world and
        Context()==doodads.context and doodads.keys[row]~=nil and doodads.keys[row]==row.key and
        row.world==doodads.world and row.scan==doodads.scan
end
function Client.Current(row,snapshot)
    if type(row)=="table" and row.doodad then return CurrentDoodad(row,snapshot) end
    if not current or type(row)~="table" or (snapshot and snapshot~=current.snapshot) or
        World()~=current.world or Context()~=current.context then return false end
    local owner=current.owners[row]
    if not owner or row.world~=current.world or row.scan~=current.scan or
        row.key~=owner.key or row.clientKey~=owner.key or type(row.guid)~="table" or #row.guid~=4 then return false end
    for i=1,4 do if row.guid[i]~=owner.guid[i] then return false end end
    return true
end
function Client.Validate(row,snapshot)
    if not Client.Current(row,snapshot) then return false,messages.stale end
    -- A doodad is checked by the server when it is changed; the list only has to be this place's.
    if row.doodad then return true end
    if type(_G.EpsilonEditMode_ClientObjects)~="function" then return false,messages.unavailable end
    local owner=current.owners[row]
    local ok,valid,reason=pcall(_G.EpsilonEditMode_ClientObjects,"validate",current.world,current.scan,unpack(owner.guid))
    if ok and valid==1 then return true end
    return false,Reason(reason)
end
