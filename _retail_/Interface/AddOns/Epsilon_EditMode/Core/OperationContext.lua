local _, EditMode = ...
-- Poll the cheap source values because phase/map event completeness is not proven.
-- Preserve the hosts' normalization and tostring representation byte for byte.
local epoch, world, map, phase, cached
function EditMode.GetOperationContext()
    local nextEpoch = EditMode.transportEpoch
    local nextWorld = tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0
    local nextMap = tonumber(EPSILON_EDIT_MODE_MAPID) or 0
    local nextPhase = C_Epsilon and C_Epsilon.GetPhaseId and C_Epsilon.GetPhaseId() or 0
    if not cached or epoch ~= nextEpoch or world ~= nextWorld or map ~= nextMap or phase ~= nextPhase then
        epoch, world, map, phase = nextEpoch, nextWorld, nextMap, nextPhase
        cached = tostring(epoch)..":"..tostring(world)..":"..tostring(map)..":"..tostring(phase)
    end
    return cached
end
