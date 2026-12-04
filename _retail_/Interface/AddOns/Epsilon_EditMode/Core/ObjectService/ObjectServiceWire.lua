local _, EditMode = ...
-- The object service's names, limits and arithmetic, and the calls that hand a request to
-- the runtime and take a reply back. The runtime builds and reads the messages themselves;
-- nothing here knows how one is laid out.
local Wire = {Version=1, MaxBytes=65536, MaxTargets=256, Zero=string.rep(string.char(0),8)}
EditMode.ObjectServiceWire = Wire
Wire.Verb = {Hello=1, Query=2, Modify=3, OperationStatus=4, Set=5, Edit=6}
-- Selection sets: the server holds the multi-selection, so a transform names the set
-- instead of listing every member. Size is bounded by loaded objects, not by a packet.
-- Identities pages carry only spawn and GUID: the new incarnations after a set action.
Wire.SetOp = {Add=1, AddGroup=2, Remove=3, Read=4, Close=5, Refresh=6, Identities=7}
Wire.MaxSetChunk, Wire.SetPageSize, Wire.SetIdentityPage = 2048, 512, 2048
-- A wide QUERY page holds as many records as fit in one reply, up to this many.
Wire.WidePageSize = 1024
Wire.Action = {Patch=1, Create=2, Copy=3, Delete=4, GroupAdd=5, GroupRemove=6,
    GroupClear=7, GroupPromote=8, GroupMerge=9, Activate=10, State=11}
-- MovesInPlace: a pose patch keeps each object's incarnation, and a set Patch reply says so
-- (`kept`) when no member was recreated.
-- LeaderSuccession: a leader deleted with Force hands its group to the nearest member the deletion
-- keeps, and a deleted member's record names that member as its leader.
-- DirectEdits: Edit moves, turns or scales objects named by spawn, without a snapshot token. The
-- server freezes each one when the edit arrives, so the newest values go through; objects it could
-- not edit are listed after the records of those it did. At most MaxDirectTargets objects.
-- Timing: after the reply that settles a request, the server may send a timing message with that
-- request's id: what the request cost the server's world thread, its job slices, its end to end
-- time and the last world tick. A server bit alone.
-- SelectCreate: a Create of one object may ask the server to select it as `.gobject select` does:
-- the group selection clears and EPSILON_OBJ_SEL follows, with no chat lines and the same reply.
-- The server must have this bit: an older server refuses the request.
Wire.Feature = {DisplayCreate=2, Browse=4, BrowseGroups=8, Sets=128, SetActions=256, WideCounts=1024, PagedJobs=2048,
    SetIdentities=4096, DeleteRestore=16384, MovesInPlace=32768, LeaderSuccession=65536, DirectEdits=131072,
    Timing=524288, SelectCreate=1048576, Doodads=2097152, SetGroupAdd=4194304}
-- Doodads: at most this many map doodads in one DOODAD request.
Wire.MaxDoodadTargets = 32
Wire.MaxDirectTargets = 32
-- The largest scale the runtime and the server accept.
Wire.MaxScale = 50
Wire.Field ={Position=1, Rotation=2, Scale=4, Entry=8, Tint=16, Overlay=32, Spell=64,
    Animation=128, Visibility=256, Collision=512}
Wire.Section = {Identity=1, Pose=2, Appearance=4, Behavior=8, Group=16, Permissions=32, Builder=64, Template=128, GroupSummary=256}
Wire.Status = {Ok=0, BadRequest=1, UnsupportedVersion=2, ContextChanged=3, Forbidden=4,
    Missing=5, Limit=6, Stale=7, Conflict=8, UnknownOperation=9, ReplayExpired=10, AppliedQueued=11, Partial=12, Busy=13}
local floor, char, byte, frexp = math.floor, string.char, string.byte, math.frexp
local function has(mask, flag) return floor(mask / flag) % 2 == 1 end
Wire.Has = has
local function finite(v) return type(v)=="number" and v==v and math.abs(v)<math.huge end
-- Every member of a large edit encodes many fields, so the common widths are written with
-- arithmetic and one string.char instead of a table per integer. The bytes are the same.
local unsigned
local limits={[1]=256,[2]=65536,[4]=4294967296,[8]=2^64}
unsigned = function(v, bytes)
    -- The same check as finite(v) with the range, in one test: NaN and the infinities fail it.
    if type(v)~="number" or not (v>=0 and v<(limits[bytes] or 2^(8*bytes))) or floor(v)~=v then
        error("Invalid unsigned integer",0)
    end
    if bytes==4 then
        local b0=v%256; v=(v-b0)/256
        local b1=v%256; v=(v-b1)/256
        local b2=v%256
        return char(b0,b1,b2,(v-b2)/256)
    elseif bytes==1 then return char(v)
    elseif bytes==2 then local b0=v%256; return char(b0,(v-b0)/256)
    elseif bytes==8 then
        -- Both 32-bit halves, low first, in one call.
        local low=v%4294967296; local high=(v-low)/4294967296
        local b0=low%256; low=(low-b0)/256
        local b1=low%256; low=(low-b1)/256
        local b2=low%256
        local c0=high%256; high=(high-c0)/256
        local c1=high%256; high=(high-c1)/256
        local c2=high%256
        return char(b0,b1,b2,(low-b2)/256,c0,c1,c2,(high-c2)/256)
    end
    local out={}
    for i=1,bytes do out[i]=char(v%256); v=floor(v/256) end
    return table.concat(out)
end
Wire.UInt = unsigned
-- Two 32-bit words, each checked as unsigned(v,4) checks it, in one call.
local function word(v)
    if type(v)~="number" or not (v>=0 and v<4294967296) or floor(v)~=v then error("Invalid unsigned integer",0) end
    return v
end
function Wire.U64(low, high)
    low,high=word(low),word(high)
    local b0=low%256; low=(low-b0)/256
    local b1=low%256; low=(low-b1)/256
    local b2=low%256
    local c0=high%256; high=(high-c0)/256
    local c1=high%256; high=(high-c1)/256
    local c2=high%256
    return char(b0,b1,b2,(low-b2)/256,c0,c1,c2,(high-c2)/256)
end
-- Every event, request and set chunk names spawns, and a large selection names the same ones
-- again and again: their bytes are kept (at most 4,096, then started again).
local spawnBytes, spawnCount = {}, 0
function Wire.Spawn(spawn)
    local value, low, high = tostring(spawn)
    local held=spawnBytes[value]
    if held then return held end
    -- Up to 15 digits is below 2^53, so the number converts exactly.
    if #value<=15 and value:match("^%d+$") then
        local n=tonumber(value); low=n%4294967296; high=(n-low)/4294967296
    else low, high = EditMode.ObjectRecords.Words(value) end
    assert(low, "Invalid spawn identity")
    held=Wire.U64(low,high)
    if spawnCount>=4096 then spawnBytes,spawnCount={},0 end
    spawnBytes[value],spawnCount=held,spawnCount+1
    return held
end
local digits
-- Every GUID's high half takes the digit-by-digit path, and the same few high halves repeat across
-- objects and incarnations, so their digits are kept (at most 1,024 values, then started again).
local decimals, decimalCount = {}, 0
function Wire.Decimal(low, high)
    -- Below 2^53 the double is exact and %.0f prints its digits.
    if high>=0 and high<2097152 and low>=0 and low<4294967296 then return ("%.0f"):format(high*4294967296+low) end
    if high~=high or low~=low then return digits(low, high) end
    local byLow=decimals[high]
    local value=byLow and byLow[low]
    if value then return value end
    value=digits(low, high)
    if decimalCount>=1024 then decimals,decimalCount={},0 end
    byLow=decimals[high]
    if not byLow then byLow={}; decimals[high]=byLow end
    byLow[low],decimalCount=value,decimalCount+1
    return value
end
-- Larger values, digit by digit, so no ID at or above 2^53 passes through a double.
digits = function(low, high)
    local source, out, carry = ("%.0f"):format(high), {}, low
    for i=#source,1,-1 do
        local v=tonumber(source:sub(i,i))*4294967296+carry
        out[#out+1]=char(48+v%10); carry=floor(v/10)
    end
    while carry>0 do out[#out+1]=char(48+carry%10); carry=floor(carry/10) end
    local result={}
    for i=#out,1,-1 do result[#result+1]=out[i] end
    return table.concat(result)
end
local function roundEven(n)
    local whole=floor(n); local part=n-whole
    return whole+((part>.5 or (part==.5 and whole%2==1)) and 1 or 0)
end
-- math.frexp gives the exponent exactly, with no logarithm. The bytes are the same as below.
local function frexpFloat(v)
    -- finite(v) and math.abs(v)<=3.4028234663852886e38 in one test: NaN and the infinities fail it.
    if type(v)~="number" or not (v>=-3.4028234663852886e38 and v<=3.4028234663852886e38) then error("Invalid float",0) end
    local sign=(v<0 or (v==0 and 1/v==-math.huge)) and 2147483648 or 0
    v=math.abs(v)
    if v==0 then return unsigned(sign,4) end
    local mantissa,exponent=frexp(v)
    local bits
    if exponent < -125 then bits=roundEven(v/2^-149)
    else
        local fraction=roundEven((mantissa*2-1)*8388608)
        if fraction==8388608 then fraction=0; exponent=exponent+1 end
        bits=(exponent+126)*8388608+fraction
    end
    assert(bits<2139095040, "Float overflow")
    -- sign+bits is a 32-bit unsigned value here: unsigned(sign+bits,4) in one call.
    local n=sign+bits
    local b0=n%256; n=(n-b0)/256
    local b1=n%256; n=(n-b1)/256
    local b2=n%256
    return char(b0,b1,b2,(n-b2)/256)
end
function Wire.Float(v)
    assert(finite(v) and math.abs(v)<=3.4028234663852886e38, "Invalid float")
    local sign=(v<0 or (v==0 and 1/v==-math.huge)) and 2147483648 or 0
    v=math.abs(v)
    if v==0 then return unsigned(sign,4) end
    local exponent=floor(math.log(v)/math.log(2))+1
    local mantissa=v/2^exponent
    if mantissa<.5 then mantissa=mantissa*2; exponent=exponent-1 end
    if mantissa>=1 then mantissa=mantissa/2; exponent=exponent+1 end
    local bits
    local function round(n)
        local whole=floor(n); local part=n-whole
        return whole+((part>.5 or (part==.5 and whole%2==1)) and 1 or 0)
    end
    if exponent < -125 then bits=round(v/2^-149)
    else
        local fraction=round((mantissa*2-1)*8388608)
        if fraction==8388608 then fraction=0; exponent=exponent+1 end
        bits=(exponent+126)*8388608+fraction
    end
    assert(bits<2139095040, "Float overflow")
    return unsigned(sign+bits,4)
end
if frexp then Wire.Float=frexpFloat end
-- The value the server holds for v: the nearest float32, ties to even, as Wire.Float encodes it.
function Wire.Float32(v)
    if v==0 or not finite(v) then return v end
    local a=math.abs(v)
    local exponent=floor(math.log(a)/math.log(2))+1
    local mantissa=a/2^exponent
    if mantissa<.5 then mantissa=mantissa*2; exponent=exponent-1 end
    if mantissa>=1 then exponent=exponent+1 end
    -- The float32 spacing at v; below the normal range it stays at the subnormal step.
    local step=2^(math.max(exponent,-125)-24)
    local n=v/step; local whole=floor(n); local part=n-whole
    if part>.5 or (part==.5 and whole%2==1) then whole=whole+1 end
    return whole*step
end
-- A set move computes a dozen of these per member. math.frexp gives the same exponent exactly,
-- without two logarithms; the values are the same as above.
if frexp then
    local huge,negative=math.huge,-math.huge
    Wire.Float32=function(v)
        if v==0 or type(v)~="number" or v~=v or v==huge or v==negative then return v end
        local _,exponent=frexp(math.abs(v))
        local step=2^(math.max(exponent,-125)-24)
        local n=v/step; local whole=floor(n); local part=n-whole
        if part>.5 or (part==.5 and whole%2==1) then whole=whole+1 end
        return whole*step
    end
end
local Reader={}
function Wire.Reader(bytes) return setmetatable({bytes=bytes,pos=1},{__index=Reader}) end
function Reader:Take(count)
    assert(count>=0 and self.pos+count-1<=#self.bytes,"Truncated object-service reply")
    local out=self.bytes:sub(self.pos,self.pos+count-1); self.pos=self.pos+count; return out
end
-- Reads the bytes in place instead of cutting a substring for every field.
function Reader:UInt(count)
    local pos=self.pos; local last=pos+count-1
    if not (count>=0 and last<=#self.bytes) then error("Truncated object-service reply",0) end
    self.pos=last+1
    if count==4 then
        local a,b,c,d=byte(self.bytes,pos,last)
        return ((d*256+c)*256+b)*256+a
    elseif count==8 then
        -- The loop below, most significant byte first, in one call.
        local a,b,c,d,e,f,g,h=byte(self.bytes,pos,last)
        return ((((((h*256+g)*256+f)*256+e)*256+d)*256+c)*256+b)*256+a
    elseif count==2 then
        local a,b=byte(self.bytes,pos,last)
        return b*256+a
    elseif count==1 then return byte(self.bytes,pos)
    end
    local n=0
    for i=last,pos,-1 do n=n*256+byte(self.bytes,i) end
    return n
end
-- 2^(exponent-127) for every normal exponent, computed once: a large reply decodes thousands.
local powers={}
for exponent=1,254 do powers[exponent]=2^(exponent-127) end
function Reader:Float()
    local pos=self.pos; local last=pos+3
    if not (last<=#self.bytes) then error("Truncated object-service reply",0) end
    self.pos=last+1
    local a,b,c,d=byte(self.bytes,pos,last)
    local bits=((d*256+c)*256+b)*256+a; local sign=bits>=2147483648 and -1 or 1
    local exponent=floor(bits/8388608)%256; local fraction=bits%8388608
    if exponent==255 then error("Non-finite object-service reply",0) end
    return sign*(exponent==0 and fraction*2^-149 or (1+fraction/8388608)*powers[exponent])
end
function Reader:Spawn() return Wire.Decimal(self:UInt(4),self:UInt(4)) end
-- The server's packed tint or overlay visual for a five-channel color (ObjectService::ColorVisual).
function Wire.ColorVisual(c,overlay)
    if c[5]>=90 then return 122000 end
    if (overlay and c[4]<=10) or (not overlay and c[1]==100 and c[2]==100 and c[3]==100 and c[4]>90 and c[5]==0) then return 0 end
    -- std::round of a non-negative value.
    local function step(v) return floor(v+.5) end
    return (overlay and 353526 or 122001)+step(c[1]/5)+step(c[2]/5)*21+step(c[3]/5)*441+
        step(5-c[4]/20)*9261+step(c[5]/20)*46305
end
-- Angles in radians.
local function rotationBasis(x,y,z)
    local cx,sx,cy,sy,cz,sz=math.cos(x),math.sin(x),math.cos(y),math.sin(y),math.cos(z),math.sin(z)
    return {{cy*cz,sx*sy*cz-cx*sz,cx*sy*cz+sx*sz},
        {cy*sz,sx*sy*sz+cx*cz,cx*sy*sz-sx*cz},{-sy,sx*cy,cx*cy}}
end
local function atan2(y,x)
    if math.atan2 then return math.atan2(y,x) end
    if x>0 then return math.atan(y/x) end
    if x<0 then return math.atan(y/x)+(y>=0 and math.pi or -math.pi) end
    return y>0 and math.pi/2 or y<0 and -math.pi/2 or 0
end
-- An angle in degrees as the server holds it: float32 radians.
local function radians(degrees) return Wire.Float32(math.rad(degrees)) end
-- The server's GroupPose (ObjectServiceProtocol.h) step for step. The server receives float32
-- values with angles in radians, computes in double and stores float32; rounding the same way
-- keeps a chain of set moves on the server's own values, however far from the origin.
-- GroupTransform prepares one leader and desired pose for any number of members.
function Wire.GroupTransform(leader,desired,fields)
    local f=Wire.Float32
    local lx,ly,lz=f(leader.x),f(leader.y),f(leader.z)
    local ratio=has(fields,4) and f(desired.scale)/f(leader.scale) or 1
    local bx,by,bz=lx,ly,lz
    if has(fields,1) then bx,by,bz=f(desired.x),f(desired.y),f(desired.z) end
    local delta,yawTurn,turn
    if has(fields,2) then
        local lr,lp,lw=radians(leader.rx),radians(leader.ry),radians(leader.rz)
        local dr,dp,dw=radians(desired.rx),radians(desired.ry),radians(desired.rz)
        local from,to=rotationBasis(lr,lp,lw),rotationBasis(dr,dp,dw)
        delta={{0,0,0},{0,0,0},{0,0,0}}
        for r=1,3 do for c=1,3 do for k=1,3 do delta[r][c]=delta[r][c]+to[r][k]*from[c][k] end end end
        -- A turn about the vertical alone keeps each member's Euler representation, as on the server.
        if dr==lr and dp==lp then yawTurn=f(dw-lw) else turn=true end
    end
    return function(member)
        local ox,oy,oz=(f(member.x)-lx)*ratio,(f(member.y)-ly)*ratio,(f(member.z)-lz)*ratio
        if delta then
            ox,oy,oz=delta[1][1]*ox+delta[1][2]*oy+delta[1][3]*oz,
                delta[2][1]*ox+delta[2][2]*oy+delta[2][3]*oz,delta[3][1]*ox+delta[3][2]*oy+delta[3][3]*oz
        end
        local roll,pitch,yaw=radians(member.rx),radians(member.ry),radians(member.rz)
        if yawTurn then yaw=f(yaw+yawTurn)
        elseif turn then
            local basis,final=rotationBasis(roll,pitch,yaw),{{0,0,0},{0,0,0},{0,0,0}}
            for r=1,3 do for c=1,3 do for k=1,3 do final[r][c]=final[r][c]+delta[r][k]*basis[k][c] end end end
            local cp=math.sqrt(final[1][1]^2+final[2][1]^2)
            pitch=f(atan2(-final[3][1],cp))
            roll=cp>1e-7 and f(atan2(final[3][2],final[3][3])) or 0
            yaw=f(cp>1e-7 and atan2(final[2][1],final[1][1]) or atan2(-final[1][2],final[2][2]))
        end
        return {x=f(bx+ox),y=f(by+oy),z=f(bz+oz),rx=math.deg(roll),ry=math.deg(pitch),rz=math.deg(yaw),
            scale=f(f(member.scale)*ratio)}
    end
end
function Wire.GroupPose(member,leader,desired,fields) return Wire.GroupTransform(leader,desired,fields)(member) end
-- The runtime builds every request and reads every reply. Request and Poll hand it the option
-- table of a request and take a reply back as a table; native(operation, ...) is the runtime's
-- object service call for the current world.
-- The runtime cannot read a Lua boolean. A flag that is true becomes 1, a field that is false
-- is left out (it reads as absent), and a collision value becomes 1 or 0. The caller's tables
-- are not changed.
local Flags={wide=true,nearby=true,nearest=true,select=true,restore=true,common=true,force=true,
    permanent=true,setTarget=true,paged=true,displayId=true}
local function plainValue(value)
    if type(value)~="table" or type(value.collision)~="boolean" then return value end
    local copy={}
    for k,v in pairs(value) do copy[k]=v end
    copy.collision=value.collision and 1 or 0
    return copy
end
function Wire.Plain(options)
    if type(options)~="table" then return options end
    local out={}
    for k,v in pairs(options) do
        if v==true and Flags[k] then out[k]=1 elseif v~=false then out[k]=v end
    end
    if type(out.values)=="table" then
        local values={}
        for k,v in pairs(out.values) do values[k]=plainValue(v) end
        out.values=values
    end
    out.desired=plainValue(out.desired)
    return out
end
-- kind: Hello, OperationStatus, Query, Modify, Set, Edit or Doodad. options: the request's option table
-- (the id of the operation asked about for OperationStatus). Returns true when the request was
-- sent; otherwise nil and "invalid-request" with the runtime's reason, "runtime-too-old" when the
-- runtime does not answer with its codec revision, or "transport-unavailable" without a connection.
function Wire.Request(native,kind,id,context,options)
    local revision=native(15)
    if type(revision)~="number" then return nil,"runtime-too-old" end
    local sent,why=native(10,kind,id,context,Wire.Plain(options))
    if sent==1 then return true end
    if sent==0 then return nil,"invalid-request",why end
    return nil,"transport-unavailable"
end
-- The tables the runtime fills for a reply's lists, from the counts it reported: -1 for a list
-- the reply does not have, 0 for one that is there and empty.
local function allocate(reply,records,identities,rejected,unedited,heirs,operation,doodads)
    local function list(count,guid)
        local entries={}
        for i=1,count do entries[i]=guid and {guid={}} or {} end
        return entries
    end
    if records>=0 then reply.records=list(records,true) end
    if identities>=0 then reply.identities=list(identities,true) end
    if rejected>=0 then reply.rejected=list(rejected) end
    if unedited>=0 then reply.unedited=list(unedited) end
    if heirs==1 then reply.heirs={} end
    if operation==1 then reply.operation={} end
    if type(doodads)=="number" and doodads>=0 then reply.doodads=list(doodads,true) end
end
-- The next waiting reply. Returns the connection epoch and the reply as a table; false in its
-- place for a reply the runtime dropped because it could not read it (the caller asks again);
-- nil when none waits. One reply is filled completely before the next is asked for: the
-- runtime holds only the one it read last.
function Wire.Poll(native)
    local reply={}
    local epoch,state,records,identities,rejected,unedited,heirs,operation,doodads=native(11,reply)
    if state==2 then return epoch,false end
    if state~=1 then return epoch end
    allocate(reply,records,identities,rejected,unedited,heirs,operation,doodads)
    local inner=reply.operation
    if inner then
        local r,i,j,u,h,_,d=native(13,inner)
        if not r then return epoch,false end
        allocate(inner,r,i,j,u,h,0,d)
        if native(14,inner)~=1 then return epoch,false end
        if inner.kept~=nil then inner.kept=inner.kept==1 end
    end
    if native(12,reply)~=1 then return epoch,false end
    if reply.kept~=nil then reply.kept=reply.kept==1 end
    return epoch,reply
end
