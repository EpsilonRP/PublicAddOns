local _, EditMode = ...
local Cache = {}
EditMode.IdentityCache = Cache
local Records = EditMode.ObjectRecords

-- One native cache is shared by packet replies and confirmed legacy records.
-- Every call carries the current context. GUIDs/spawns cross Lua as uint32 words.
local function call(operation, context, world, ...)
    local native = EpsilonEditMode_IdentityCache
    if type(native) ~= "function" or not EditMode.ContextMatches(context) or
        world ~= tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) then return nil end
    if not C_Epsilon or type(C_Epsilon.GetPhaseId) ~= "function" then return nil end
    local phase, map = tonumber(C_Epsilon.GetPhaseId()), tonumber(EPSILON_EDIT_MODE_MAPID)
    if not phase or not map then return nil end
    return native(operation, world, map, phase, ...)
end

function Cache.Sync(context, world) return call(0, context, world) end
function Cache.Lookup(value, context, world)
    if not value then return nil end
    local low, high = call(1, context, world, value[1], value[2], value[3], value[4])
    if low == nil or high == nil then return nil end
    -- Use the same exact conversion as packet replies; no uint64-to-double conversion.
    local decimal = EditMode.U64WordsToDecimal
    return decimal and decimal(low, high) or nil
end
function Cache.Store(value, spawn, context, world)
    if not value then return false end
    local low, high = Records.Words(spawn)
    if not low then return false end
    return call(2, context, world, value[1], value[2], value[3], value[4], low, high) == 1
end
function Cache.Forget(spawn, context, world)
    local low, high = Records.Words(spawn)
    if low then call(3, context, world, low, high) end
end
function Cache.Stats()
    local count,hits,misses,server,legacy,evicted,conflicts =
        call(4, EditMode.GetOperationContext(), tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD))
    if count == nil then return nil end
    return { count=count, hits=hits, misses=misses, server=server, legacy=legacy,
        evicted=evicted, conflicts=conflicts }
end
