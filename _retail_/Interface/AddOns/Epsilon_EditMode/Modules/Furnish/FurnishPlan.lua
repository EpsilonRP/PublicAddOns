local _, E = ...
-- Furnish WMO's pure parts: set names, which doodads the ticked sets place, where each lands in
-- the world, which models can't spawn, the values the DLL draws the preview from, request batches,
-- and which sets a WMO's group already holds. No frames, requests or client state; FurnishWmo.lua
-- owns those.
local P = {}
E.FurnishPlan = P
local floor, sqrt, abs, huge = math.floor, math.sqrt, math.abs, math.huge
-- Simulated Life (visual 63213, kit 78133), which the first build's previews wore as
-- real objects. Leftover cleanup removes listed objects that still wear it.
P.PreviewSpell = 232367
-- Past this many objects the window warns before it spawns anything ("Furnish anyway"): a set this
-- size takes a few seconds to place and fills the area's object count.
P.BigSet = 300
-- The DLL draws at most this many preview ghosts (FurnishPreviewPolicy::MaximumModels). Ghosts are
-- client-only, so this is about drawing, not spawning. A larger selection is not previewed at all,
-- rather than in part.
P.PreviewLimit = 1000
-- The object service takes at most this many values or targets in one request.
P.BatchSize = 256
-- The realm refuses objects larger than this (ObjectServiceWire.MaxScale).
P.MaxScale = 50
-- A group member with the doodad's model this close to where the doodad lands is that doodad.
P.MatchDistance = .1
-- A WMO holds a set when this share of the set's placeable doodads stand in its group.
P.HeldShare = .9

local function finite(v) return type(v) == "number" and v == v and v > -huge and v < huge end
local function trim(text)
    return (tostring(text or ""):gsub("%c", ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- A set's name without its Set_ prefix (files spell it Set_ and set_). Set 0 is always the base
-- set and shows as Default, whatever the file calls it (Set_$DefaultGlobal, or DefaultGlobal in
-- newer files); index counts from 0 as MODS does.
function P.SetName(raw, index)
    if index == 0 then return "Default" end
    local name = trim(raw):gsub("^[Ss][Ee][Tt]_", "")
    if name:lower() == "$defaultglobal" then return "Default" end
    if name == "" then return ("Doodad set %d"):format((index or 0) + 1) end
    return name
end

-- The last part of an object or file name, without its folders or [tags].
function P.FileName(name)
    local text = trim(tostring(name or ""):gsub("%[.-%]", ""))
    return trim(text:match("([^\\/]+)$") or text)
end

-- An Empty WMO copy is named emptywmo_<original>. Its own doodads were wiped from the file, so
-- its sets come from the original, found by that name (in lower case). Nil for any other WMO.
function P.OriginalName(name)
    local file = P.FileName(name):lower()
    local original = file:match("^emptywmo_(.+)$")
    return original and original ~= "" and original or nil
end

-- The model a doodad names: a FileDataID (MODI) or, in an old root, a path (MODN).
function P.ModelKey(doodad)
    if (doodad.fileID or 0) > 0 then return "f" .. doodad.fileID end
    return "p" .. tostring(doodad.path or ""):lower():gsub("/", "\\")
end

-- The WMO's sets from the DLL's flat table, three values per set, each set within doodadCount.
-- Nil when the table is inconsistent. Selecting a WMO reads these alone (FurnishWmo.Sets).
function P.DecodeSets(sets, setCount, doodadCount)
    setCount, doodadCount = tonumber(setCount), tonumber(doodadCount)
    if type(sets) ~= "table" or not setCount or not doodadCount
        or setCount < 0 or doodadCount < 0 or setCount > 256 or doodadCount > 65536 then return end
    local out = {}
    for i = 1, setCount do
        local raw, first, count = sets[i * 3 - 2], tonumber(sets[i * 3 - 1]), tonumber(sets[i * 3])
        if type(raw) ~= "string" or not first or not count or first < 0 or count < 0
            or first ~= floor(first) or count ~= floor(count) or first + count > doodadCount then return end
        out[i] = { index = i - 1, raw = raw, name = P.SetName(raw, i - 1), first = first, count = count,
            base = i == 1 }
    end
    return out
end

-- Builds the WMO's sets and doodads from the DLL's flat tables: three
-- values per set and ten per doodad. Nil when the tables are inconsistent.
local PLACEMENT = { "x", "y", "z", "qx", "qy", "qz", "qw", "scale" }
function P.Decode(sets, doodads, setCount, doodadCount)
    setCount, doodadCount = tonumber(setCount), tonumber(doodadCount)
    if type(sets) ~= "table" or type(doodads) ~= "table" or not setCount or not doodadCount
        or setCount < 0 or doodadCount < 0 or setCount > 256 or doodadCount > 65536 then return end
    local model = { doodads = {} }
    for i = 1, doodadCount do
        local o = (i - 1) * 10
        local d = { index = i - 1, fileID = tonumber(doodads[o + 1]) or 0, path = tostring(doodads[o + 2] or ""),
            x = doodads[o + 3], y = doodads[o + 4], z = doodads[o + 5],
            qx = doodads[o + 6], qy = doodads[o + 7], qz = doodads[o + 8], qw = doodads[o + 9], scale = doodads[o + 10] }
        for k = 1, #PLACEMENT do
            if not finite(d[PLACEMENT[k]]) then return end
        end
        model.doodads[i] = d
    end
    model.sets = P.DecodeSets(sets, setCount, doodadCount)
    if not model.sets then return end
    return model
end

-- Two doodads with one key are one placement: the same model, position (to a hundredth of a
-- yard), turn and scale. q and -q are the same turn.
local function step(v, size) return floor(v / size + .5) end
-- A decoded doodad never changes, so its key is kept with it (weakly) once worked out.
local keyOf = setmetatable({}, { __mode = "k" })
function P.Key(d)
    local known = keyOf[d]
    if known then return known end
    local qx, qy, qz, qw = d.qx, d.qy, d.qz, d.qw
    local length = sqrt(qx * qx + qy * qy + qz * qz + qw * qw)
    if length > 0 then qx, qy, qz, qw = qx / length, qy / length, qz / length, qw / length end
    if qw < 0 or (qw == 0 and (qz < 0 or (qz == 0 and (qy < 0 or (qy == 0 and qx < 0))))) then
        qx, qy, qz, qw = -qx, -qy, -qz, -qw
    end
    known = table.concat({ P.ModelKey(d), step(d.x, .01), step(d.y, .01), step(d.z, .01),
        step(qx, .001), step(qy, .001), step(qz, .001), step(qw, .001), step(d.scale, .001) }, ":")
    keyOf[d] = known
    return known
end

-- The keys of one set's doodads (index counts from 0).
function P.SetKeys(model, index)
    local keys = {}
    local set = model.sets[index + 1]
    for i = set and set.first + 1 or 1, set and set.first + set.count or 0 do keys[P.Key(model.doodads[i])] = true end
    return keys
end

-- The distinct doodads of the ticked sets (ticked[index] true), in set order then file order. A
-- doodad two ticked sets share, by MODD index or by key, is placed once. excluded[key] leaves a
-- placement out: on a normal WMO the doodads of the Default set it draws itself, and doodads
-- already standing in its group.
function P.Union(model, ticked, excluded)
    local out, seen = {}, {}
    for _, set in ipairs(model.sets) do
        if ticked[set.index] then
            for i = set.first + 1, set.first + set.count do
                local d = model.doodads[i]
                local key = P.Key(d)
                if not seen[key] and not (excluded and excluded[key]) then
                    seen[key] = true
                    out[#out + 1] = { doodad = d, key = key, set = set.index }
                end
            end
        end
    end
    return out
end

-- Rotation matrices act on column vectors (world = M * local). EulerMatrix is the server's own
-- basis for degrees rx (roll), ry (pitch), rz (yaw): Rz * Ry * Rx, as ObjectServiceWire's
-- rotationBasis builds it for group moves.
function P.EulerMatrix(rx, ry, rz)
    local x, y, z = math.rad(rx or 0), math.rad(ry or 0), math.rad(rz or 0)
    local cx, sx, cy, sy, cz, sz = math.cos(x), math.sin(x), math.cos(y), math.sin(y), math.cos(z), math.sin(z)
    return { { cy * cz, sx * sy * cz - cx * sz, cx * sy * cz + sx * sz },
        { cy * sz, sx * sy * sz + cx * cz, cx * sy * sz - sx * cz }, { -sy, sx * cy, cx * cy } }
end
-- A MODD quaternion (x, y, z, w) as a matrix, as the DLL turns doodads inside a WMO.
function P.QuatMatrix(x, y, z, w)
    local length = sqrt(x * x + y * y + z * z + w * w)
    if length <= 0 then return { { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } } end
    x, y, z, w = x / length, y / length, z / length, w / length
    return { { 1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (z * x + y * w) },
        { 2 * (x * y + z * w), 1 - 2 * (z * z + x * x), 2 * (y * z - x * w) },
        { 2 * (z * x - y * w), 2 * (y * z + x * w), 1 - 2 * (y * y + x * x) } }
end
local function atan2(y, x)
    if math.atan2 then return math.atan2(y, x) end
    return math.atan(y, x)
end
-- The degrees EulerMatrix takes for a rotation, read as the server reads a group member's turn.
function P.MatrixEuler(m)
    local cp = sqrt(m[1][1] ^ 2 + m[2][1] ^ 2)
    local pitch = atan2(-m[3][1], cp)
    local roll = cp > 1e-7 and atan2(m[3][2], m[3][3]) or 0
    local yaw = cp > 1e-7 and atan2(m[2][1], m[1][1]) or atan2(-m[1][2], m[2][2])
    return math.deg(roll), math.deg(pitch), math.deg(yaw)
end
local function multiply(a, b)
    local out = { {}, {}, {} }
    for r = 1, 3 do
        for c = 1, 3 do out[r][c] = a[r][1] * b[1][c] + a[r][2] * b[2][c] + a[r][3] * b[3][c] end
    end
    return out
end
-- The unit quaternion (x, y, z, w) of a rotation matrix, the inverse of QuatMatrix.
function P.MatrixQuat(m)
    local x, y, z, w
    local trace = m[1][1] + m[2][2] + m[3][3]
    if trace > 0 then
        local s = sqrt(trace + 1) * 2
        x, y, z, w = (m[3][2] - m[2][3]) / s, (m[1][3] - m[3][1]) / s, (m[2][1] - m[1][2]) / s, s / 4
    elseif m[1][1] > m[2][2] and m[1][1] > m[3][3] then
        local s = sqrt(1 + m[1][1] - m[2][2] - m[3][3]) * 2
        x, y, z, w = s / 4, (m[1][2] + m[2][1]) / s, (m[1][3] + m[3][1]) / s, (m[3][2] - m[2][3]) / s
    elseif m[2][2] > m[3][3] then
        local s = sqrt(1 + m[2][2] - m[1][1] - m[3][3]) * 2
        x, y, z, w = (m[1][2] + m[2][1]) / s, s / 4, (m[2][3] + m[3][2]) / s, (m[1][3] - m[3][1]) / s
    else
        local s = sqrt(1 + m[3][3] - m[1][1] - m[2][2]) * 2
        x, y, z, w = (m[1][3] + m[3][1]) / s, (m[2][3] + m[3][2]) / s, s / 4, (m[2][1] - m[1][2]) / s
    end
    local length = sqrt(x * x + y * y + z * z + w * w)
    return x / length, y / length, z / length, w / length
end

-- Where a doodad stands in the world: the WMO's scale applied to its offset, turned by the WMO
-- and added to the WMO's position; its turn after the WMO's; the two scales multiplied (the
-- realm refuses more than MaxScale). basis is EulerMatrix of the WMO's turn, when the caller
-- places many doodads on one WMO.
function P.Compose(wmo, d, basis)
    local m = basis or P.EulerMatrix(wmo.rx, wmo.ry, wmo.rz)
    local s = wmo.scale or 1
    local lx, ly, lz = d.x * s, d.y * s, d.z * s
    local rx, ry, rz = P.MatrixEuler(multiply(m, P.QuatMatrix(d.qx, d.qy, d.qz, d.qw)))
    return { x = wmo.x + m[1][1] * lx + m[1][2] * ly + m[1][3] * lz,
        y = wmo.y + m[2][1] * lx + m[2][2] * ly + m[2][3] * lz,
        z = wmo.z + m[3][1] * lx + m[3][2] * ly + m[3][3] * lz,
        rx = rx, ry = ry, rz = rz, scale = math.min(P.MaxScale, s * d.scale) }
end

-- Splits the union into what will be placed and what can't be. display(doodad) is the model's
-- gameobject display (nonzero), or nil and the model's name when it has none: such a doodad is
-- skipped and counted, never dropped silently. A doodad without a size is skipped too.
function P.Place(entries, wmo, display)
    local basis = P.EulerMatrix(wmo.rx, wmo.ry, wmo.rz)
    local placed, skipped = {}, {}
    for _, entry in ipairs(entries) do
        local d = entry.doodad
        local id, name = display(d)
        if id and d.scale > 0 and (wmo.scale or 1) > 0 then
            placed[#placed + 1] = { key = entry.key, set = entry.set, doodad = d, display = id,
                pose = P.Compose(wmo, d, basis) }
        else skipped[#skipped + 1] = { key = entry.key, set = entry.set, doodad = d, name = name } end
    end
    return placed, skipped
end

-- The preview the DLL draws for placed entries (EpsilonEditMode_FurnishPreview): nine values per
-- entry, its model's FileDataID, where it lands, its turn as a quaternion and its scale. The turn
-- is the one the object will have, read back from the angles Furnish sends. skip[key] leaves an
-- entry out (one a run has already created).
function P.PreviewValues(placed, skip)
    local values = {}
    for _, entry in ipairs(placed) do
        local fileID, p = entry.doodad and entry.doodad.fileID or 0, entry.pose
        if fileID > 0 and p and not (skip and skip[entry.key]) then
            local x, y, z, w = P.MatrixQuat(P.EulerMatrix(p.rx, p.ry, p.rz))
            local n = #values
            values[n + 1], values[n + 2], values[n + 3], values[n + 4], values[n + 5] = fileID, p.x, p.y, p.z, x
            values[n + 6], values[n + 7], values[n + 8], values[n + 9] = y, z, w, p.scale
        end
    end
    return values
end
-- Whether two value lists are the same, number for number.
function P.SameValues(a, b)
    if a == b then return a ~= nil end
    if not a or not b or #a ~= #b then return false end
    for i = 1, #a do if a[i] ~= b[i] then return false end end
    return true
end

-- The footer's count: what will actually be placed, out of the doodads the ticked sets hold.
function P.CountText(placed, total)
    if placed == total then return placed == 1 and "1 object" or (placed .. " objects") end
    return ("%d of %d objects"):format(placed, total)
end

-- Values or targets in requests of at most size (BatchSize).
function P.Batches(list, size)
    size = size or P.BatchSize
    local out = {}
    for first = 1, #list, size do
        local batch = {}
        for i = first, math.min(#list, first + size - 1) do batch[#batch + 1] = list[i] end
        out[#out + 1] = batch
    end
    return out
end

-- Matches a WMO's group members (records with fileID and position) against its sets, so the
-- Inspector names the set a WMO holds after a relog without anything being saved. displayable(d)
-- says whether a doodad could have been placed. includeBase counts the base set too (an Empty
-- WMO copy draws none). Returns the held set indices, each set's matched members, the keys of
-- every doodad that stands in the group, and each matched member's doodad key.
-- Members are kept by model file and by a square of the ground a little wider than the match
-- distance, so a doodad is compared only with members of its file in the nine squares round where
-- it lands (a large WMO repeats many models). Each member keeps its place in the list: the nearest
-- one within reach wins, and of two as near the later one, as when every member was compared.
local NONE = {}
function P.Held(model, wmo, members, displayable, includeBase)
    local m, at = P.EulerMatrix(wmo.rx, wmo.ry, wmo.rz), {}
    local s = wmo.scale or 1
    local reach = P.MatchDistance * math.max(1, wmo.scale or 1)
    local cell = reach * 1.25
    local byFile, order = {}, {}
    for i, member in ipairs(members or {}) do
        local id = tonumber(member.fileID)
        if id and id > 0 and finite(member.x) and finite(member.y) and finite(member.z) then
            local cells = byFile[id]
            if not cells then cells = {}; byFile[id] = cells end
            local cx, cy = floor(member.x / cell), floor(member.y / cell)
            local column = cells[cx]
            if not column then column = {}; cells[cx] = column end
            local list = column[cy]
            if not list then list = {}; column[cy] = list end
            list[#list + 1] = member
            order[member] = i
        end
    end
    local function standing(i)
        local d = model.doodads[i]
        local found = at[i]
        if found == nil then
            found = false
            local cells = d.fileID > 0 and byFile[d.fileID]
            if cells then
                -- Where P.Compose puts the doodad, worked out the same way; its turn is not needed.
                local lx, ly, lz = d.x * s, d.y * s, d.z * s
                local px = wmo.x + m[1][1] * lx + m[1][2] * ly + m[1][3] * lz
                local py = wmo.y + m[2][1] * lx + m[2][2] * ly + m[2][3] * lz
                local pz = wmo.z + m[3][1] * lx + m[3][2] * ly + m[3][3] * lz
                local best, distance, rank = nil, reach, 0
                local cx, cy = floor(px / cell), floor(py / cell)
                for x = cx - 1, cx + 1 do
                    local column = cells[x]
                    if column then
                        for y = cy - 1, cy + 1 do
                            for _, member in ipairs(column[y] or NONE) do
                                local gap = sqrt((member.x - px) ^ 2 + (member.y - py) ^ 2 + (member.z - pz) ^ 2)
                                if gap < distance or (gap == distance and (not best or order[member] > rank)) then
                                    best, distance, rank = member, gap, order[member]
                                end
                            end
                        end
                    end
                end
                found = best or false
            end
            at[i] = found
        end
        return found
    end
    local held, matched, keys, keyOf = {}, {}, {}, {}
    for _, set in ipairs(model.sets) do
        if includeBase or not set.base then
            local wanted, list = 0, {}
            local used = {}
            for i = set.first + 1, set.first + set.count do
                local d = model.doodads[i]
                if displayable(d) then
                    wanted = wanted + 1
                    local member = standing(i)
                    if member and not used[member] then
                        local key = P.Key(d)
                        used[member] = true
                        list[#list + 1] = member
                        keys[key], keyOf[member] = true, keyOf[member] or key
                    end
                end
            end
            matched[set.index] = list
            if wanted > 0 and #list >= math.ceil(wanted * P.HeldShare) then held[#held + 1] = set.index end
        end
    end
    return held, matched, keys, keyOf
end

-- The members Remove furnishing deletes: those matched to the held sets, each once.
function P.HeldMembers(held, matched)
    local out, seen = {}, {}
    for _, index in ipairs(held) do
        for _, member in ipairs(matched[index] or {}) do
            if not seen[member] then seen[member] = true; out[#out + 1] = member end
        end
    end
    return out
end
