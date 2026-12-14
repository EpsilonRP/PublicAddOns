local _, E = ...
-- Furnish WMO: places a WMO's doodad sets as objects. The sets come from the WMO file, read by
-- the DLL; each doodad's model spawns by its Catalogue display through the
-- object service. Ticked sets are previewed as solid models with optional glow on this client
-- alone; Furnish creates the objects and groups them. The window lives in FurnishWindow.lua.
local F = { files = {}, displays = {}, originals = {}, groups = {}, holdings = {}, sizes = {} }
E.FurnishWmo = F
local P = E.FurnishPlan
local R = E.ObjectRecords
-- A code in plain words (E.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if E.ReasonText then return E.ReasonText(reason, context, rest) end
    return reason
end
-- Position, rotation, scale and entry: what every object Furnish WMO creates carries.
local CREATE = 1 + 2 + 4 + 8
local SPELL = 64
-- A Create batch while furnishing: the most one request takes. Progress moves and Stop takes effect
-- between batches.
F.RunBatch = P.BatchSize
F.GroupLifetime = 50

local function now() return GetTime() end
local function warn(text) if text and E.Feedback then E.Feedback.Warning(text) end end
local function catalogue() local c = _G.EpsilonGameobjectCatalogue; return c and c.Cat end
local function data()
    local cat = catalogue()
    local d = cat and cat.Data
    return d and type(d.IsReady) == "function" and d.IsReady() and d or nil
end
local function copyGuid(g) return g and { g[1], g[2], g[3], g[4] } or nil end
local function poseOf(r)
    return { x = r.x, y = r.y, z = r.z, rx = r.rx or 0, ry = r.ry or 0, rz = r.rz or 0, scale = r.scale or 1 }
end
local function joined(names) return table.concat(names, ", ") end

-- Reading the WMO file ---------------------------------------------------------------------

-- The reader and the preview ship in the same runtime as this addon.
function F.Available()
    return tonumber(EPSILON_EDIT_MODE_WMOSETS_CAP) == 1 and type(EpsilonEditMode_WmoDoodadSets) == "function"
        and type(EpsilonEditMode_FurnishPreview) == "function"
end
-- A file's sets and doodads, read once and kept (the newest 16). A file still being read answers
-- nil and "reading"; ask again later. An unreadable file is tried again after half a minute.
local fileOrder = {}
function F.Model(fileID)
    fileID = tonumber(fileID)
    if not fileID or fileID <= 0 then return nil, "unreadable" end
    local held = F.files[fileID]
    if held and held.model then return held.model end
    if held and held.unreadable and now() - held.at < 30 then return nil, "unreadable" end
    if not F.Available() then return nil, "unavailable" end
    local sets, doodads = {}, {}
    local ok, status, setCount, doodadCount = pcall(EpsilonEditMode_WmoDoodadSets, fileID, sets, doodads)
    status = ok and tonumber(status) or -1
    if status == 0 then return nil, "reading" end
    local model = status == 1 and P.Decode(sets, doodads, setCount, doodadCount) or nil
    if not F.files[fileID] then
        fileOrder[#fileOrder + 1] = fileID
        if #fileOrder > 16 then
            -- A file's displays go with it: they hold its model.
            local evicted = table.remove(fileOrder, 1)
            F.files[evicted], F.displays[evicted] = nil, nil
        end
    end
    F.files[fileID] = model and { model = model } or { unreadable = true, at = now() }
    if model then return model end
    return nil, "unreadable"
end
-- The file's model when this session has already read it (F.Model), without reading it.
function F.KnownModel(fileID)
    local held = F.files[tonumber(fileID)]
    return held and held.model or nil
end
-- A file's sets alone, as F.Model's model.sets: what the Inspector's button needs. Selecting a WMO
-- hands Lua none of its doodads; a city's thousands of them cost a visible frame to pass over and
-- decode. Kept per file (the newest 64), answering "reading" and "unreadable" as F.Model does. A
-- DLL that can't read sets alone is asked for the whole file, and only its sets are kept.
local setsOrder = {}
F.setLists = {}
function F.Sets(fileID)
    fileID = tonumber(fileID)
    if not fileID or fileID <= 0 then return nil, "unreadable" end
    local whole = F.KnownModel(fileID)
    if whole then return whole.sets end
    local held = F.setLists[fileID]
    if held and held.sets then return held.sets end
    if held and held.unreadable and now() - held.at < 30 then return nil, "unreadable" end
    if not F.Available() then return nil, "unavailable" end
    local sets = {}
    local ok, status, setCount, doodadCount
    if tonumber(EPSILON_EDIT_MODE_WMOSETS_SETSONLY) == 1 then
        ok, status, setCount, doodadCount = pcall(EpsilonEditMode_WmoDoodadSets, fileID, sets)
    else
        ok, status, setCount, doodadCount = pcall(EpsilonEditMode_WmoDoodadSets, fileID, sets, {})
    end
    status = ok and tonumber(status) or -1
    if status == 0 then return nil, "reading" end
    local list = status == 1 and P.DecodeSets(sets, setCount, doodadCount) or nil
    if not held then
        setsOrder[#setsOrder + 1] = fileID
        if #setsOrder > 64 then F.setLists[table.remove(setsOrder, 1)] = nil end
    end
    F.setLists[fileID] = list and { sets = list } or { unreadable = true, at = now() }
    if list then return list end
    return nil, "unreadable"
end

-- The display each doodad's model spawns by, from the Catalogue's display index, kept per file and
-- Catalogue generation. A model without a display it can spawn has none, and keeps a name for the
-- window's list of skipped models. placeable[set index] counts each set's placeable doodads.
-- A model's first row can be a redundant stock display the Catalogue hides and spawns as its
-- same-model alias instead, so the display judged is the one that spawns, not the hidden row's.
local function displayOf(Data, fileID)
    if not fileID or fileID <= 0 then return nil end
    local ok, index = pcall(Data.GetIndexByFileID, fileID)
    index = ok and tonumber(index)
    if not index then return nil end
    local _, raw = Data.Get(index)
    local id = raw
    if type(Data.GetSpawnDisplayID) == "function" then
        local resolved
        ok, resolved = pcall(Data.GetSpawnDisplayID, index)
        id = ok and resolved or nil
    end
    id = tonumber(id)
    if not id or id == 0 or id ~= math.floor(id) then return nil end
    if type(Data.IsRecordUnspawnable) == "function" and Data.IsRecordUnspawnable(nil, id) then return nil end
    return id
end
local function modelName(Data, d)
    if d.fileID > 0 then return R.ShownName(d.fileID, "File " .. d.fileID) end
    local name = P.FileName(d.path)
    return name ~= "" and name or "Unnamed model"
end
function F.Displays(fileID, model)
    local Data = data()
    if not Data or not model then return nil end
    local generation = type(Data.GetGeneration) == "function" and Data.GetGeneration() or 0
    local held = F.displays[fileID]
    if held and held.generation == generation and held.model == model then return held end
    local byModel, displays, names = {}, {}, {}
    for i, d in ipairs(model.doodads) do
        -- A FileDataID is its own key: no string is built for each of a large file's doodads.
        local key = d.fileID > 0 and d.fileID or P.ModelKey(d)
        local known = byModel[key]
        if not known then
            known = { display = displayOf(Data, d.fileID) or false, name = modelName(Data, d) }
            byModel[key] = known
        end
        displays[i], names[i] = known.display, known.name
    end
    local placeable = {}
    for _, set in ipairs(model.sets) do
        local count = 0
        for i = set.first + 1, set.first + set.count do if displays[i] then count = count + 1 end end
        placeable[set.index] = count
    end
    held = { generation = generation, model = model, displays = displays, names = names, placeable = placeable }
    -- Evicted with its file (F.Model), so the displays never keep a model the file cache let go.
    F.displays[fileID] = held
    return held
end

-- Empty WMO copies -------------------------------------------------------------------------
-- A copy (emptywmo_<original>) reads its sets from the original: the patch catalogue's source
-- FileDataID when it names one, else the Catalogue's WMO of that name (a binary search of its
-- name order, then a scan a few thousand rows a frame for a name with folders).
local function wmoRow(Data, index)
    local ok, wmo = pcall(Data.IsWMO, index)
    return ok and wmo
end
local function byName(Data, wanted)
    local count = Data.GetCount()
    local function nameAt(position)
        local index = Data.GetOrderedIndex(position)
        return index, index and Data.GetStoredSearchName(index)
    end
    for _, target in ipairs({ wanted, " " .. wanted }) do
        local low, high = 1, count
        while low < high do
            local middle = math.floor((low + high) / 2)
            local _, name = nameAt(middle)
            if type(name) == "string" and name < target then low = middle + 1 else high = middle end
        end
        for position = low, math.min(count, low + 32) do
            local index, name = nameAt(position)
            if name ~= target then break end
            if wmoRow(Data, index) then return (Data.Get(index)) end
        end
    end
end
-- The original's FileDataID, or nil and "searching" while the scan runs, or nil and "missing".
function F.Original(copyFileID, name)
    local held = F.originals[name]
    if held then
        if held.fileID then return held.fileID end
        return nil, held.missing and "missing" or "searching"
    end
    local cat = catalogue()
    local patch = cat and cat.PatchData
    local object = patch and patch.GetObject and patch.GetObject(copyFileID)
    local source = object and tonumber(object.sourceFileDataID)
    if source then F.originals[name] = { fileID = source }; return source end
    local Data = data()
    if not Data then return nil, "searching" end
    local found = byName(Data, name)
    if found then F.originals[name] = { fileID = tonumber(found) }; return tonumber(found) end
    F.originals[name] = { scan = 1, count = Data.GetCount() }
    return nil, "searching"
end
-- Advances each scan by a few thousand rows. Called from Tick.
local function scanOriginals()
    local Data
    for name, held in pairs(F.originals) do
        if held.scan then
            Data = Data or data()
            if not Data then return end
            local last = math.min(held.count, held.scan + 3999)
            for index = held.scan, last do
                local raw = Data.GetLookupName and Data.GetLookupName(index)
                if raw and P.FileName(raw):lower() == name and wmoRow(Data, index) then
                    held.fileID, held.scan = tonumber((Data.Get(index))), nil
                    break
                end
            end
            if held.scan then
                if last >= held.count then held.scan, held.missing = nil, true else held.scan = last + 1 end
            end
            return
        end
    end
end

-- Which file a WMO's sets come from. copy is set for an Empty WMO copy; status explains a
-- missing fileID ("searching", "missing").
function F.Source(record)
    local fileID = tonumber(record and record.fileID)
    local name = P.FileName(record and record.name)
    local original = P.OriginalName(name)
    if not original then return { fileID = fileID, name = name } end
    local found, status = F.Original(fileID, original)
    return { fileID = found, copy = true, copyFileID = fileID, name = name, status = status }
end

-- Group members and held sets --------------------------------------------------------------

-- A group's members as recently read: the Inspector's read when it has one, else Furnish WMO's
-- own, which it reads once at a time and keeps for F.GroupLifetime seconds or until a group
-- edit. Nil while that read is under way.
-- The server answers Missing for a group it no longer has: deleting a group's last member
-- dissolves it (Remove furnishing does), and the WMO's record read before that still names it.
-- A leader out of range answers Missing too, so the WMO is read again: a group its record no
-- longer names, or one the WMO itself led, holds nothing. Any other failure answers nil and a
-- line for the window, and is read again after F.GroupRetry seconds.
F.GroupRetry = 5
F.GroupProblem = "The WMO's group could not be read. Trying again."
F.LeaderProblem = "The WMO's group leader is out of range, so its group can't be read. Trying again."
-- Whether a read kept since `at` in this context is older than no edit of that group (any group
-- edit, where the object service cannot say which groups an edit changed).
local function unchanged(held, leader)
    if held.context ~= E.GetOperationContext() then return false end
    local editing = E.ObjectEditing
    if editing and editing.GroupChangedSince then return not editing.GroupChangedSince(leader, held.at) end
    local changed = editing and editing.GroupsChangedAt
    return not (changed and changed > held.at)
end
-- Whether it still stands: younger than F.GroupLifetime as well.
local function current(held, leader)
    return now() - held.at < F.GroupLifetime and unchanged(held, leader)
end
-- A group of more than F.InspectorGroupLimit members is not read again only because F.GroupLifetime
-- passed. A read of the WMO's own record with its group summary learns the group's count right
-- after its members are read, and checks it again each F.GroupLifetime after; only another count,
-- or an edit of the group, reads the members again. A server that gives no summary reads them as
-- before. The members stay in use while the count is checked.
local function countGroup(leader, held, record)
    if held.counting or now() < (held.countRetry or 0) or not (record and record.spawn and record.guid) then return end
    local started = now()
    held.counting = true
    E.ObjectEditing.Query({ targets = { { spawn = record.spawn, guid = copyGuid(record.guid) } }, includeGroupSummary = true },
        function(snapshot, status)
            if F.groups[leader] ~= held then return end
            held.counting = nil
            if status ~= "confirmed" then held.countRetry = now() + F.GroupRetry; return end
            local fresh = snapshot and snapshot.records and snapshot.records[1]
            local count = fresh and E.InspectorActions.GroupId(fresh) == leader and fresh.groupCount
            if type(count) ~= "number" then held.stale = true
            elseif held.count == nil then held.count = count
            elseif held.count == count then held.at = started
            else held.stale = true end
        end)
end
-- The members already at hand, without reading.
local function heldMembers(leader, record)
    local actions = E.InspectorActions
    local known = actions and actions.KnownGroup(leader, {})
    if known then return known.records end
    local held = F.groups[leader]
    if not (held and held.records) then return end
    if current(held, leader) then held.usedAt = now(); return held.records end
    if held.big and not held.stale and unchanged(held, leader) then
        held.usedAt = now()
        countGroup(leader, held, record)
        return held.records
    end
end
function F.GroupMembers(leader, record)
    local members = heldMembers(leader, record)
    if members then return members end
    local actions = E.InspectorActions
    local held = F.groups[leader]
    if held and held.reading then return nil end
    if held and held.failed and now() - held.at < F.GroupRetry then return nil, held.failed end
    held = { reading = true, at = now(), usedAt = now(), context = E.GetOperationContext() }
    F.groups[leader] = held
    -- A read stands as of when it was sent, so a group edit that lands while it is under way still
    -- outdates it. A failure waits F.GroupRetry from when it came back.
    local function settle(records, problem)
        held.reading, held.records, held.failed = nil, records, problem
        if problem then held.at = now() end
        if records and #records > F.InspectorGroupLimit then
            held.big = true
            countGroup(leader, held, record)
        end
    end
    E.ObjectEditing.Query({ group = leader }, function(snapshot, status, reason)
        if F.groups[leader] ~= held then return end
        if status == "confirmed" and snapshot then settle(snapshot.records); return end
        if reason ~= "Missing" or not (record and record.spawn) then settle(nil, F.GroupProblem); return end
        E.ObjectEditing.Query({ targets = { { spawn = record.spawn } } }, function(found, again)
            if F.groups[leader] ~= held then return end
            local fresh = again == "confirmed" and found and found.records and found.records[1]
            if not (fresh and fresh.spawn == record.spawn) then settle(nil, F.GroupProblem); return end
            -- The session (and the Inspector) now see the WMO's group as the server holds it. Not
            -- through ObserveAll: a display read adds no record to a full cache, and this one must land.
            E.ObjectEditing.Publish(fresh)
            if leader ~= record.spawn and actions and actions.GroupId(fresh) == leader then
                settle(nil, F.LeaderProblem); return
            end
            settle({})
        end)
    end)
    return nil
end
-- The Inspector reads the members of a WMO's group only when it holds at most this many; it learns
-- the size first (F.GroupSize). The Furnish window and Remove furnishing read any group.
F.InspectorGroupLimit = 1024
-- The size of the WMO's group from its group summary: the count its record carries, else a read of
-- its own record with the summary, kept per spawn like F.groups. Nil while reading (or waiting
-- F.GroupRetry after a failed read); false when the server gives no summary.
function F.GroupSize(leader, record)
    local actions = E.InspectorActions
    if type(record.groupCount) == "number" and actions.GroupId(record) == leader then return record.groupCount end
    local held = F.sizes[record.spawn]
    if held and held.leader == leader and current(held, leader) then
        if held.reading or held.failed and now() - held.at < F.GroupRetry then return nil end
        if not held.failed then return held.count end
    end
    held = { reading = true, at = now(), context = E.GetOperationContext(), leader = leader }
    F.sizes[record.spawn] = held
    E.ObjectEditing.Query({ targets = { { spawn = record.spawn, guid = copyGuid(record.guid) } }, includeGroupSummary = true },
        function(snapshot, status)
            if F.sizes[record.spawn] ~= held then return end
            local fresh = status == "confirmed" and snapshot and snapshot.records and snapshot.records[1]
            held.reading, held.failed = nil, status ~= "confirmed" or nil
            if held.failed then held.at = now() end
            held.count = fresh and actions.GroupId(fresh) == leader and type(fresh.groupCount) == "number" and fresh.groupCount or false
        end)
    return nil
end
function F.ForgetGroup(leader)
    if leader then F.groups[leader] = nil else F.groups = {} end
    F.holdings, F.sizes = {}, {}
end
-- What a WMO's group already holds: the held set indices and names, each set's matched members,
-- every standing doodad's key, and a member's doodad key. Nil while the group is being read, with
-- the window's line when its read failed. A WMO in no group holds nothing (one shared, read-only
-- answer). For the Inspector (inspector set), nil also for a group above F.InspectorGroupLimit,
-- whose members it does not read; a group of unknown size is read as before.
-- While a run furnishes or clears a WMO, that WMO holds what it held when the run began: every step
-- of the run changes its group, and reading the group again after each step cost a read of the
-- whole, growing group. The group is read once the run ends (finishRun).
local NOTHING = { held = {}, names = {}, matched = {}, keys = {}, keyOf = {} }
function F.Holding(record, source, model, displays, inspector)
    local run = F.run
    if run and run.holding and run.spawn == record.spawn then return run.holding end
    local leader = E.InspectorActions.GroupId(record)
    if not leader then return NOTHING end
    if inspector and not heldMembers(leader, record) then
        local size = F.GroupSize(leader, record)
        if size == nil or size and size > F.InspectorGroupLimit then return nil end
    end
    local members, problem = F.GroupMembers(leader, record)
    if not members then return nil, problem end
    local memo = F.holdings[record.spawn]
    if memo and memo.record == record and memo.members == members and memo.displays == displays then return memo.value end
    local found, matched, keys, keyOf = P.Held(model, poseOf(record), members,
        function(d) return displays.displays[d.index + 1] and true or false end, source.copy)
    local names = {}
    for i, index in ipairs(found) do names[i] = model.sets[index + 1].name end
    local value = { held = found, names = names, matched = matched, keys = keys, keyOf = keyOf, leader = leader }
    F.holdings[record.spawn] = { record = record, members = members, displays = displays, value = value, leader = leader }
    return value
end
-- Reads and matches nothing has used for F.GroupLifetime go, rosters with them: a group read the
-- window or Inspector no longer asks for, a WMO's holding whose members are no longer the group's
-- held read, an old size. Checked every few seconds (F.Tick).
local pruneAt = 0
local function prune(force)
    if not force and now() < pruneAt then return end
    pruneAt = now() + 5
    local kept = {}
    for leader, held in pairs(F.groups) do
        if not held.reading and not held.counting and now() - (held.usedAt or held.at) >= F.GroupLifetime then F.groups[leader] = nil
        elseif held.records and not held.reading and not held.counting then kept[#kept + 1] = leader end
    end
    -- At most F.GroupsKept read groups stay, the most recently used: each is a whole roster.
    if #kept > F.GroupsKept then
        table.sort(kept, function(a, b)
            local x, y = F.groups[a], F.groups[b]
            return (x.usedAt or x.at) > (y.usedAt or y.at)
        end)
        for i = F.GroupsKept + 1, #kept do F.groups[kept[i]] = nil end
    end
    local actions = E.InspectorActions
    for spawn, memo in pairs(F.holdings) do
        local held = F.groups[memo.leader]
        local known = actions and actions.KnownGroup(memo.leader, {})
        if not (held and held.records == memo.members) and not (known and known.records == memo.members) then
            F.holdings[spawn] = nil
        end
    end
    for spawn, held in pairs(F.sizes) do
        if not held.reading and now() - held.at >= F.GroupLifetime then F.sizes[spawn] = nil end
    end
end
F.Prune = prune
F.GroupsKept = 4

-- The Inspector's button -------------------------------------------------------------------

-- What the Inspector shows for the selection: nil unless exactly one WMO is selected. count is
-- how many doodad sets can be placed, held names the sets it holds, none that it has no sets
-- beyond the Default it draws itself, reading that its file or group is still being read.
-- Selecting a WMO reads its sets alone (F.Sets), and count is the sets with any doodads. The
-- whole file waits for the window. Once this session has read it (F.files), count is the sets
-- with a doodad the Catalogue can spawn, and the WMO's group is read for the sets it holds.
function F.Entry(state)
    local target, record = state.target, state.record
    if not target or target.isGroup or (state.multiCount or 0) > 1 or not record then return end
    local inspector = E.DockInspector
    if not (inspector and inspector.IsWmo and inspector.IsWmo(record)) then return end
    local view = F.view
    local info = { record = record, open = view and view.target and view.target.spawn == record.spawn and F.Shown() }
    if not F.Available() then info.reason = "Needs a newer version of Edit Mode."; return info end
    local source = F.Source(record)
    if not source.fileID then
        if source.status == "searching" then info.reading = true
        else info.reason = "The Catalogue has no WMO this copy was made from." end
        return info
    end
    local model = F.KnownModel(source.fileID)
    local sets, status = F.Sets(source.fileID)
    if not sets then
        if status == "reading" then info.reading = true else info.none = true end
        return info
    end
    local displays = model and F.Displays(source.fileID, model)
    local count = 0
    for _, set in ipairs(sets) do
        local placeable = displays and displays.placeable[set.index] or set.count
        if (source.copy or not set.base) and placeable > 0 then count = count + 1 end
    end
    info.count, info.none = count, count == 0
    local holding = not info.none and displays and F.Holding(record, source, model, displays, true)
    info.held = holding and #holding.held > 0 and holding.names or nil
    info.busy = F.run ~= nil
    return info
end

-- Requests -----------------------------------------------------------------------------------
-- Every request goes through the object service's single mutation lane. One callback per
-- request: status is "waiting" (sent, its result still unknown), then one of "confirmed",
-- "rejected", "cancelled" or "unknown" (final, outcome unconfirmed). taken, when given, is called
-- once if the server answers that it has taken the request before its result is known ("applied").
local function edit(targets, options, callback, taken)
    local settled, told = false, false
    local op = E.ObjectEditing.Edit(targets, options, function(tx, status)
        if settled then return end
        if status == "applied" and taken and not told then told = true; taken(); return end
        if status == "applied" or status == "queued" or status == "running" then return end
        if status == "unknown" and not tx.finished then callback("waiting", tx); return end
        if status ~= "confirmed" and status ~= "rejected" and status ~= "cancelled" and status ~= "unknown" then return end
        settled = true
        callback(status, tx)
    end)
    if not op and not settled then settled = true; callback("rejected", { reason = "Can't reach the server right now." }) end
    return op
end
-- A request target: the object's spawn with the GUID of its newest incarnation the session has
-- seen (a move can recreate an object), else the one kept, else none (found by spawn).
local function exact(object)
    local session = E.Session
    local r = session and session.observations and session.observations[object.spawn]
    local guid = r and r.spawn == object.spawn and r.guid and not r.cached and r.context == E.GetOperationContext()
        and r.guid or object.guid
    return { spawn = object.spawn, guid = copyGuid(guid) }
end
-- Values that create a pose-placed object.
local function placementValue(entry)
    local p = entry.pose
    return { entry = math.abs(entry.display), x = p.x, y = p.y, z = p.z, rx = p.rx, ry = p.ry, rz = p.rz,
        scale = p.scale }
end
-- The Create value that brings an object back as it was: its entry, pose and appearance.
local function restoreValue(object)
    local value = { entry = object.entry, x = object.pose.x, y = object.pose.y, z = object.pose.z, rx = object.pose.rx,
        ry = object.pose.ry, rz = object.pose.rz, scale = object.pose.scale }
    local fields, look = CREATE, object.appearance
    if look and (look.mode == 1 or look.mode == 2) then
        fields = fields + (look.mode == 2 and 32 or 16); value.color = { unpack(look.color) }
    elseif look and (look.spell or 0) > 0 then fields = fields + SPELL; value.spell = look.spell end
    return value, fields
end
-- What Undo and Redo keep of one object.
local function keep(record, leader)
    local look = E.DockAppearance and E.DockAppearance.Read(record)
    return { spawn = record.spawn, guid = copyGuid(record.guid), entry = record.entry, name = record.name,
        pose = poseOf(record), appearance = look, leader = leader, fileID = record.fileID }
end
local function deletedNearby(records, context)
    local nearby = E.NearbyObjects
    if not nearby then return end
    local list = {}
    for i, r in ipairs(records) do list[i] = { spawn = r.spawn, guid = r.guid } end
    if nearby.OnDeletedMany then nearby.OnDeletedMany(list, context)
    elseif nearby.OnDeleted then for _, r in ipairs(list) do nearby.OnDeleted(r.spawn, context, r.guid) end end
end
-- Deletes objects in requests of at most BatchSize. A request refused for a reason that can
-- concern one object is sent again one object at a time; an object already gone counts as
-- deleted. finished(ok, reason, deleted, waiting) once, after any number of waiting calls.
local retryEach = { Missing = true, Stale = true, stale = true, Conflict = true, BadRequest = true, Forbidden = true }
local function deleteObjects(objects, finished)
    local context = E.GetOperationContext()
    local queue, deleted, each = P.Batches(objects), {}, nil
    local step
    step = function()
        local batch = each and { table.remove(each, 1) } or table.remove(queue, 1)
        if each and #each == 0 then each = nil end
        if not batch or not batch[1] then finished(true, nil, deleted); return end
        local targets = {}
        for i, object in ipairs(batch) do targets[i] = exact(object) end
        edit({ targets = targets }, { action = "Delete" }, function(status, tx)
            if status == "waiting" then finished(nil, "Waiting for the server.", deleted, true); return end
            if status == "confirmed" then
                for _, object in ipairs(batch) do deleted[#deleted + 1] = object end
                deletedNearby(batch, context)
                step()
            elseif #batch == 1 and (tx.statusCode == "Missing" or tx.reason == "Missing") then
                deleted[#deleted + 1] = batch[1]; step()
            elseif #batch > 1 and retryEach[tx.statusCode] then
                each = batch; step()
            else finished(false, plainReason(tx.reason, tx) or "The objects could not be deleted.", deleted) end
        end)
    end
    step()
end
-- Creates objects from (value, fields, byDisplay) items, one request per run of items that share
-- their field mask and display flag, at most size values each. A request is handed to the object
-- service as soon as the server has taken the one before it (its "applied" reply, else its result)
-- and the result of the one before that has been reported. The service sends it the moment the
-- one in flight has its final reply, while that one's records are still being read back, so at
-- most one request waits behind the one in flight. The second condition is there because the
-- server keeps only a session's two newest job results, and a paged Create's records are read
-- back from its result: were request m sent and finished while the result of request m - 2 was
-- still unread (a read answered Busy is asked again up to two seconds later), the server would
-- drop that result, its read would answer Stale, and the objects it made would stay unknown here,
-- neither grouped nor in Undo. Normally that result and the next "applied" arrive together, so
-- waiting for it costs nothing. created(records, items) follows each request in the order sent.
-- A request that fails ends the sending; one already handed over is still followed and what it
-- created reported. A Create by display the server answers Missing is the exception: the server has
-- no object for at least one of its displays and created nothing, but its reply names no piece. The
-- request is halved and sent again until the refused pieces stand alone; those are left out and
-- counted, their displays are remembered for the session, and the rest is created as usual.
-- finished(ok, reason, waiting, refused) once at the end, after any number of waiting calls, with
-- the number of pieces left out; stop() true between requests ends early.
local refusedDisplays = {}
local function createObjects(items, size, created, finished, stop)
    local index, handed, told = 1, 0, 0
    local taken, results = {}, {}
    local failure, halted, ended, pumping, again = nil, false, false, false, false
    local retry, refused = {}, 0
    local pump
    local function stopped() return handed > 0 and stop and stop() and true or false end
    local function noObject(result)
        return result.status == "rejected" and result.batch[1].byDisplay
            and (result.tx.statusCode == "Missing" or result.tx.reason == "Missing") and true or false
    end
    -- Pieces whose display the server already refused are counted, not sent again.
    local function sendable(batch)
        local kept = {}
        for _, item in ipairs(batch) do
            if item.byDisplay and refusedDisplays[item.value.entry] then refused = refused + 1
            else kept[#kept + 1] = item end
        end
        return kept
    end
    -- The next request's items: a half of a refused request first, else the next run of items.
    local function nextBatch()
        while #retry > 0 do
            local batch = sendable(table.remove(retry, 1))
            if #batch > 0 then return batch end
        end
        while index <= #items do
            local first, batch = items[index], {}
            while index <= #items and #batch < size and items[index].fields == first.fields
                and items[index].byDisplay == first.byDisplay do
                batch[#batch + 1] = items[index]; index = index + 1
            end
            batch = sendable(batch)
            if #batch > 0 then return batch end
        end
    end
    local function hand(batch)
        local values = {}
        for i, item in ipairs(batch) do values[i] = item.value end
        handed = handed + 1
        local n = handed
        edit(nil, { action = "Create", fields = batch[1].fields, values = values, displayId = batch[1].byDisplay or nil,
            historyReplay = true }, function(status, tx)
            if status == "waiting" then
                if not ended then finished(nil, "Waiting for the server.", true) end
                return
            end
            local result = { status = status, tx = tx, batch = batch }
            taken[n], results[n] = true, result
            -- Nothing more is sent after a request that did not create its objects, unless the
            -- server only had no object for some of them.
            if status ~= "confirmed" and not noObject(result) then halted = true end
            pump()
        end, function() taken[n] = true; pump() end)
    end
    -- Reports results in the order sent, hands over the next request, then ends once every request
    -- handed over has answered. A reply can arrive inside hand(), hence the loop.
    pump = function()
        if pumping then again = true; return end
        pumping = true
        repeat
            again = false
            while results[told + 1] do
                told = told + 1
                local result = results[told]
                results[told] = nil
                if result.status == "confirmed" then
                    local records = result.tx.records or {}
                    created(records, result.batch)
                    if #records ~= #result.batch then
                        halted, failure = true, failure or "Not every piece was created. Check the building."
                    end
                elseif noObject(result) then
                    local batch, same = result.batch, true
                    for i = 2, #batch do
                        if batch[i].value.entry ~= batch[1].value.entry then same = false; break end
                    end
                    if same then
                        -- Every piece asks for the one display: that is the one the server lacks.
                        refusedDisplays[batch[1].value.entry] = true
                        refused = refused + #batch
                    else
                        local half, front, back = math.floor(#batch / 2), {}, {}
                        for i, item in ipairs(batch) do
                            if i <= half then front[#front + 1] = item else back[#back + 1] = item end
                        end
                        table.insert(retry, 1, back); table.insert(retry, 1, front)
                    end
                else failure = failure or plainReason(result.tx.reason, result.tx) or "The objects could not be created." end
            end
            -- taken[handed]: the newest request is with the server. told >= handed - 1: every
            -- result but its own is in, so the server never holds more than two still unread.
            if not halted and (handed == 0 or (taken[handed] and told >= handed - 1)) and not stopped() then
                local batch = nextBatch()
                if batch then hand(batch); again = true end
            end
        until not again
        pumping = false
        local sent = index > #items and #retry == 0
        if ended or told < handed or not (halted or sent or stopped()) then return end
        ended = true
        if failure then finished(false, failure, nil, refused) else finished(true, nil, nil, refused) end
    end
    pump()
end
-- Makes members join leader's group; leader is {spawn, guid}. A leader the session has not seen
-- lately is found by its spawn alone. With a runtime and a server that add a whole selection set to
-- a group (SetGroupAdd), every member goes to the editor in one GroupAdd, which it sends as one set
-- job. Without them, up to 255 members a request, one request after the other.
local function groupObjects(leader, members, finished)
    local function targetsOf(batch)
        local first = exact(leader)
        local seen = E.Session and E.Session.observations and E.Session.observations[leader.spawn]
        if not (seen and seen.guid and R.SameGuid(seen.guid, first.guid)) and leader.fresh ~= true then first.guid = nil end
        local targets = { first }
        for _, member in ipairs(batch) do targets[#targets + 1] = exact(member) end
        return targets
    end
    local editing = E.ObjectEditing
    local whole = #members > P.BatchSize - 1 and editing.GroupAddJoins and editing.GroupAddJoins(targetsOf(members))
    local queue = whole and { members } or P.Batches(members, P.BatchSize - 1)
    local step
    step = function()
        local batch = table.remove(queue, 1)
        if not batch then finished(true); return end
        local targets = targetsOf(batch)
        edit({ targets = targets }, { action = "GroupAdd" }, function(status, tx)
            if status == "waiting" then finished(nil, "Waiting for the server.", true); return end
            if status ~= "confirmed" then finished(false, plainReason(tx.reason, tx) or "The objects could not be grouped."); return end
            -- A new group's leader is now known by its record.
            local record = tx.records and tx.records[1]
            if record and record.spawn == leader.spawn and record.guid then leader.guid, leader.fresh = copyGuid(record.guid), true end
            step()
        end)
    end
    step()
end
F.Requests = { delete = deleteObjects, create = createObjects, group = groupObjects, refusedDisplays = refusedDisplays }
-- What a run says when the server had no object for some of its pieces.
function F.RefusedText(count)
    if not count or count <= 0 then return nil end
    if count == 1 then return "1 piece was left out. This server has no object for it." end
    return ("%d pieces were left out. This server has no object for them."):format(count)
end

-- Leftover previews --------------------------------------------------------------------------
-- The first build previewed with real objects wearing Simulated Life and listed each in
-- SavedVariables until it was deleted or became furniture. A /reload or disconnect while
-- previewing left them standing, so a later visit to their map and phase removes them. A listed
-- object that no longer wears Simulated Life is not a preview and is left alone.
local function place()
    local phase = C_Epsilon and C_Epsilon.GetPhaseId and tonumber(C_Epsilon.GetPhaseId())
    local map = tonumber(EPSILON_EDIT_MODE_MAPID)
    return phase and map and (map .. ":" .. phase) or nil
end
local function leftovers()
    local db = E.db
    local key = type(db) == "table" and type(db.furnishPreviews) == "table" and place()
    if not key then return nil end
    return db.furnishPreviews[key], key
end
local function unlistPreview(spawn)
    local list, key = leftovers()
    if list then
        list[spawn] = nil
        if not next(list) then E.db.furnishPreviews[key] = nil end
    end
end
-- Removes listed previews one at a time while the object service is ready and nothing of Furnish
-- WMO's is running. Objects not loaded yet are tried again later, ten times at most.
local cleanup = { at = 0 }
local function cleanLeftovers()
    if cleanup.busy or F.run or now() < cleanup.at then return end
    local service = E.ObjectService
    if not (service and service.ready) then return end
    local list = leftovers()
    if not list or not next(list) then return end
    cleanup.at = now() + 5
    local spawn, words = next(list)
    cleanup.busy = true
    local target = { spawn = spawn, guid = { words[1], words[2], words[3], words[4] } }
    E.ObjectEditing.Query({ targets = { target } }, function(snapshot, status, reason)
        cleanup.busy = nil
        local record = status == "confirmed" and snapshot and snapshot.records[1]
        if not record then
            words[6] = (words[6] or 0) + 1
            if reason == "Missing" and words[6] >= 10 then unlistPreview(spawn) end
            cleanup.at = now() + 30
            return
        end
        if tonumber(record.spell) ~= P.PreviewSpell then unlistPreview(spawn); return end
        cleanup.busy = true
        deleteObjects({ record }, function(ok, _, _, waiting)
            if waiting then return end
            cleanup.busy = nil
            if ok then unlistPreview(spawn) else cleanup.at = now() + 30 end
        end)
    end)
end

-- The window's target ------------------------------------------------------------------------

-- The target's newest record: the session's, which follows Edit Mode's own moves (a move can
-- recreate the object under a new GUID), else the one the window was opened with.
function F.Record(target)
    local session = E.Session
    local r = session and session.observations and session.observations[target.spawn]
    if r and r.spawn == target.spawn and r.context == target.context and r.guid and not r.cached then
        target.record, target.guid = r, copyGuid(r.guid)
    end
    return target.record
end
local function makeTarget(record)
    local source = F.Source(record)
    return { spawn = record.spawn, guid = copyGuid(record.guid), context = record.context or E.GetOperationContext(),
        world = E.Session and E.Session.world, entry = record.entry, record = record, name = source.name,
        fileID = tonumber(record.fileID), source = source }
end
-- The window's sets and plan. Nil fields mean "still reading" (file, Catalogue or group). The
-- preview and the window ask every tick, so the plan is worked out again only when the ticks,
-- the WMO's record or pose, the displays or what its group holds change.
local planMemo = {}
local function samePlan(view, record, displays, holding)
    if planMemo.view ~= view or planMemo.version ~= view.version or planMemo.record ~= record
        or planMemo.displays ~= displays or planMemo.holding ~= holding then return false end
    for _, key in ipairs({ "x", "y", "z", "rx", "ry", "rz", "scale" }) do
        if planMemo.pose[key] ~= record[key] then return false end
    end
    return true
end
function F.State(view)
    view = view or F.view
    if not view then return {} end
    -- A run's window shows the plan and holding it began with (F.Holding) until it ends.
    if view.run and view.run.state then return view.run.state end
    local t = view.target
    local record = F.Record(t)
    if not t.source.fileID then t.source = F.Source(record) end
    local out = { target = t, record = record, source = t.source }
    if not t.source.fileID then out.reading = t.source.status == "searching"; return out end
    local model, status = F.Model(t.source.fileID)
    if not model then out.reading = status == "reading"; out.unreadable = not out.reading; return out end
    local displays = F.Displays(t.source.fileID, model)
    out.model = model
    if not displays then out.reading = true; return out end
    out.displays = displays
    local holding, problem = F.Holding(record, t.source, model, displays)
    out.holding = holding
    if not holding then out.reading, out.problem = true, problem; return out end
    if samePlan(view, record, displays, holding) then
        local plan = planMemo.plan
        out.entries, out.placed, out.skipped, out.big, out.names = plan.entries, plan.placed, plan.skipped, plan.big, plan.names
        out.tooMany = plan.tooMany
        return out
    end
    local excluded = {}
    if not t.source.copy then for key in pairs(P.SetKeys(model, 0)) do excluded[key] = true end end
    for key in pairs(holding.keys) do excluded[key] = true end
    local entries = P.Union(model, view.ticked, excluded)
    local placed, skipped = P.Place(entries, poseOf(record), function(d)
        local id = displays.displays[d.index + 1]
        if id then return id end
        return nil, displays.names[d.index + 1]
    end)
    out.entries, out.placed, out.skipped = entries, placed, skipped
    out.big, out.tooMany = #placed > P.BigSet, #placed > P.PreviewLimit
    local names = {}
    for _, set in ipairs(model.sets) do if view.ticked[set.index] then names[#names + 1] = set.name end end
    out.names = names
    planMemo.view, planMemo.version, planMemo.record, planMemo.displays, planMemo.holding = view, view.version, record, displays, holding
    planMemo.pose, planMemo.plan = { x = record.x, y = record.y, z = record.z, rx = record.rx, ry = record.ry, rz = record.rz,
        scale = record.scale }, out
    return out
end

-- Previews -----------------------------------------------------------------------------------
-- The DLL draws solid preview models with optional glow on this client alone, where Furnish will place
-- each object (EpsilonEditMode_FurnishPreview): what Furnish will place, or
-- during a run what it has not created yet. A changed list is sent whole, and the DLL keeps the
-- ghosts it already draws at the same place, so only the difference is made or retired. Every
-- tick claims the preview, so one a /reload left behind is retired. A refused list is sent again
-- after F.PreviewRetry seconds. A selection or run of more than P.PreviewLimit objects is not
-- previewed at all, rather than in part.
F.PreviewRetry = 1
F.preview = {}
local function previewCall()
    local call = _G.EpsilonEditMode_FurnishPreview
    return type(call) == "function" and call or nil
end
local function clearNative()
    local preview = F.preview
    if not next(preview) then return end
    local call = previewCall()
    if call and (preview.generation or preview.sent) then pcall(call, "clear") end
    F.preview = {}
end
-- The DLL outlives a /reload: a preview the UI set before it is cleared once the call is there,
-- before this UI sends its own.
local clearedOnLoad = false
local function clearOnLoad(call)
    if clearedOnLoad then return end
    clearedOnLoad = true
    pcall(call, "clear")
end
-- The window's Glow switch adds Simulated Life's edge glow to the solid models. It starts on,
-- is saved, and is sent to the DLL once a load and whenever it changes. A DLL without it answers
-- nothing, and the window leaves the switch out.
function F.PreviewGlow() return not (type(E.db) == "table" and E.db.furnishPreviewGlow == false) end
local function syncGlow(call)
    local on = F.PreviewGlow()
    if F.glowSent == on then return end
    local ok, supported = pcall(call, "glow", on and 1 or 0)
    F.glowSent, F.glowSupported = on, ok and tonumber(supported) == 1
end
-- What the preview shows: the plan's placements, or during a run (unless stopped) those it has
-- not created yet with that run's progress. Nil when nothing is wanted; false while the WMO's
-- file, displays or group are being read for ticked sets, which leaves the preview as it is.
local function wantedPlacements(view)
    if not view or view.gone then return nil end
    local run = view.run
    if run then
        if run.stop or #run.plan == 0 or #run.plan > P.PreviewLimit then return nil end
        return run.plan, run.done, #run.placed
    end
    if not next(view.ticked) then return nil end
    local state = F.State(view)
    if state.reading then return false end
    if not state.placed or state.tooMany or #state.placed == 0 then return nil end
    return state.placed
end
function F.SyncPreview()
    local call = previewCall()
    if not call then return end
    clearOnLoad(call)
    syncGlow(call)
    local view, preview = F.view, F.preview
    local placed, skip, progress = wantedPlacements(view)
    if placed == nil then clearNative(); return end
    if placed and (placed ~= preview.placed or progress ~= preview.progress) then
        preview.placed, preview.progress, preview.values = placed, progress, P.PreviewValues(placed, skip)
    end
    local values = placed and preview.values
    if values and #values == 0 then clearNative(); return end
    if preview.generation and (not values or P.SameValues(values, preview.sent)) then
        local ok, current = pcall(call, "claim", preview.generation)
        if ok and tonumber(current) == 1 then return end
        -- The DLL retired it (another world, Edit Mode closed, a lapse): it is sent again.
        preview.generation, preview.sent = nil, nil
    end
    if not values then return end
    if preview.refused and P.SameValues(values, preview.refused) and now() < preview.retryAt then return end
    local world = tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or tonumber(view.target.world) or 0
    local ok, generation = pcall(call, "set", world, values)
    generation = ok and tonumber(generation) or 0
    if generation > 0 then
        preview.generation, preview.sent, preview.refused = generation, values, nil
        return
    end
    -- Nothing stale stays drawn while a list is refused.
    if preview.generation or preview.sent then pcall(call, "clear") end
    preview.generation, preview.sent, preview.refused, preview.retryAt = nil, nil, values, now() + F.PreviewRetry
end
-- The whole preview goes: Cancel, closing the window, retargeting, a context change.
function F.ClearPreview()
    local view = F.view
    if view then view.ticked, view.version = {}, view.version + 1 end
    clearNative()
end

-- Furnishing ---------------------------------------------------------------------------------

local function describe(entry)
    local added, removed = #entry.added, #entry.removed
    if added > 0 and removed > 0 then entry.label = ("Replace %s with %s"):format(entry.oldNames, entry.newNames)
    elseif added > 0 then entry.label = "Furnish " .. entry.newNames
    else entry.label = "Remove furnishing" end
    entry.undoText, entry.redoText = entry.label, entry.label
    local objects = {}
    for _, list in ipairs({ entry.added, entry.removed }) do
        for _, object in ipairs(list) do
            if #objects >= 10 then break end
            local name = R.Name(object)
            objects[#objects + 1] = { spawn = object.spawn, name = P.FileName(name or "") ~= "" and P.FileName(name) or nil }
        end
    end
    entry.objects, entry.objectCount = objects, added + removed
end
-- Brings objects back from what Undo and Redo keep, then has each join its group again.
local function restore(list, group, finished)
    local items = {}
    for i, object in ipairs(list) do
        local value, fields = restoreValue(object)
        items[i] = { object = object, value = value, fields = fields, index = i }
    end
    -- Objects that share a field mask share a request; otherwise they keep their order.
    table.sort(items, function(a, b) return a.fields < b.fields or (a.fields == b.fields and a.index < b.index) end)
    createObjects(items, P.BatchSize, function(records, batch)
        for i, record in ipairs(records) do
            local object = batch[i] and batch[i].object
            if object then object.spawn, object.guid = record.spawn, copyGuid(record.guid) end
        end
    end, function(ok, reason, waiting)
        if waiting or not ok then finished(ok, reason, waiting); return end
        local byLeader, order = {}, {}
        for _, object in ipairs(list) do
            local leader = group and group.mode == "own" and list[1] or object.leader and { spawn = object.leader }
            if group and group.mode == "wmo" then leader = group.leader end
            if leader and object.spawn ~= leader.spawn then
                local key = leader.spawn
                if not byLeader[key] then byLeader[key] = { leader = leader, members = {} }; order[#order + 1] = key end
                table.insert(byLeader[key].members, object)
            end
        end
        local function nextGroup()
            local key = table.remove(order, 1)
            if not key then F.ForgetGroup(); finished(true); return end
            local plan = byLeader[key]
            groupObjects(exact(plan.leader), plan.members, function(grouped, why, wait)
                if wait then finished(nil, why, true); return end
                if not grouped then finished(false, why); return end
                nextGroup()
            end)
        end
        nextGroup()
    end)
end
-- Undo deletes what the step placed and brings back what it removed; Redo the other way.
local function replay(entry, direction, done)
    local remove = direction == "undo" and entry.added or entry.removed
    local bring = direction == "undo" and entry.removed or entry.added
    local group = direction == "redo" and entry.group or nil
    local reported = false
    local function finish(ok, reason, waiting)
        if waiting then if not reported then reported = true; done(false, reason, true) end; return end
        if ok then done(true) else done(false, reason or "Furnishing could not be undone.", false, true) end
    end
    deleteObjects(remove, function(ok, reason, _, waiting)
        if waiting or not ok then finish(ok, reason, waiting); return end
        F.ForgetGroup()
        restore(bring, group, finish)
    end)
    return true
end
local function record(entry)
    if #entry.added == 0 and #entry.removed == 0 then return end
    describe(entry)
    entry.undo = function(done) return replay(entry, "undo", done) end
    entry.redo = function(done) return replay(entry, "redo", done) end
    -- Placing and grouping change the group earlier steps read, as Make a group does.
    E.History:Invalidate("History cleared after furnishing a WMO.")
    E.History:Record(entry)
end

-- A run creates the plan's objects, groups them and records one Undo step. The preview shows what
-- it has not created yet. A replace first deletes the held set's members that the new sets do not
-- share; Remove furnishing deletes them alone. Stop keeps what is placed (and groups it); Stop and
-- remove takes it back out.
local function finishRun(run, reason)
    if F.run ~= run then return end
    F.run = nil
    local view = run.view
    if view then view.run = nil; view.ask = nil end
    -- After Stop and remove, placed holds only what could not be deleted again; it stays undoable.
    record({ context = run.context, world = run.world, added = run.placed, removed = run.removed,
        group = run.grouped and run.group or nil, oldNames = run.oldNames, newNames = run.newNames })
    F.ForgetGroup()
    if E.InspectorActions and E.InspectorActions.InvalidateGroups then E.InspectorActions.InvalidateGroups() end
    if view and #run.placed > 0 then view.ticked = {} end
    if view then view.version = view.version + 1 end
    if reason then warn(reason) end
    if F.Refresh then F.Refresh() end
    F.SyncPreview()
end
local advance
local function after(run) if C_Timer and C_Timer.After then C_Timer.After(0, function() advance(run) end) else advance(run) end end
advance = function(run)
    if F.run ~= run then return end
    if not E.ContextMatches(run.context) then finishRun(run, "Editing context changed."); return end
    if run.stop and run.stage == "create" then run.stage = run.discard and "unplace" or "group" end
    local stage = run.stage
    if stage == "remove" then
        run.stage = run.removeOnly and "finish" or "create"
        if #run.removing == 0 then return advance(run) end
        deleteObjects(run.removing, function(ok, reason, deleted, waiting)
            if waiting then return end
            for _, object in ipairs(deleted) do run.removed[#run.removed + 1] = object end
            if not ok then finishRun(run, reason) else after(run) end
        end)
    elseif stage == "create" then
        local items = {}
        for _, entry in ipairs(run.plan) do
            if not run.done[entry.key] then
                items[#items + 1] = { entry = entry, value = placementValue(entry), fields = CREATE, byDisplay = entry.display < 0 }
            end
        end
        run.stage = "group"
        if #items == 0 then return advance(run) end
        createObjects(items, F.RunBatch, function(records, batch)
            for i, r in ipairs(records) do
                local entry = batch[i] and batch[i].entry
                if entry and r.spawn and r.guid then
                    run.done[entry.key] = true
                    run.placed[#run.placed + 1] = keep(r, run.leader and run.leader.spawn)
                end
            end
            if F.Refresh then F.Refresh() end
        end, function(ok, reason, waiting, refused)
            if waiting then return end
            if not ok then run.failure = reason end
            run.refused = (run.refused or 0) + (refused or 0)
            if run.discard then run.stage = "unplace" end
            after(run)
        end, function() return run.stop end)
    elseif stage == "group" then
        run.stage = "finish"
        local members = {}
        for _, object in ipairs(run.placed) do members[#members + 1] = object end
        local leader = run.leader
        if run.group.mode == "own" and #members > 1 then leader = exact(members[1]); table.remove(members, 1)
            run.group.leader = leader end
        if run.group.mode == "none" or not leader or #members == 0 then return advance(run) end
        groupObjects(leader, members, function(ok, reason, waiting)
            if waiting then return end
            run.grouped = ok
            if not ok then run.failure = run.failure or reason end
            after(run)
        end)
    elseif stage == "unplace" then
        run.stage = "finish"
        if #run.placed == 0 then return advance(run) end
        deleteObjects(run.placed, function(ok, reason, deleted, waiting)
            if waiting then return end
            local gone = {}
            for _, object in ipairs(deleted) do gone[object] = true end
            local kept = {}
            for _, object in ipairs(run.placed) do if not gone[object] then kept[#kept + 1] = object end end
            run.placed = kept
            if not ok then run.failure = reason end
            after(run)
        end)
    else
        finishRun(run, run.failure or F.RefusedText(run.refused))
    end
end
-- Starts a run on the window's target. mode: "furnish", "replace" or "add".
function F.Start(mode)
    local view = F.view
    if not view or view.run or F.run or view.gone then return false end
    local state = F.State(view)
    if not state.placed or state.reading then return false end
    local record, holding = state.record, state.holding
    local removing = {}
    if mode == "replace" then
        local wanted = {}
        for _, entry in ipairs(state.entries) do wanted[entry.key] = true end
        for _, member in ipairs(P.HeldMembers(holding.held, holding.matched)) do
            if not wanted[holding.keyOf[member]] then removing[#removing + 1] = keep(member, member.groupLeader) end
        end
    end
    if #state.placed == 0 and #removing == 0 then return false end
    local leaderSpawn = E.InspectorActions.GroupId(record) or record.spawn
    local leader = leaderSpawn == record.spawn and { spawn = record.spawn, guid = copyGuid(record.guid) } or { spawn = leaderSpawn }
    local group = F.GroupMode(view)
    local run = { view = view, context = view.target.context, world = view.target.world, plan = state.placed,
        total = #state.placed, done = {}, placed = {}, removed = {}, removing = removing, stage = "remove",
        group = { mode = group, leader = group == "wmo" and leader or nil },
        leader = group == "wmo" and leader or nil,
        oldNames = joined(holding.names), newNames = joined(state.names), names = state.names,
        spawn = record.spawn, holding = holding, state = state }
    view.run, view.ask, F.run = run, nil, run
    advance(run)
    return true
end
function F.Stop(discard)
    local run = F.run
    if not run then return end
    run.stop, run.discard = true, discard and true or nil
end
-- Remove furnishing, from the Inspector: deletes the members matched to the sets the WMO holds.
function F.RemoveFurnishing(record)
    if F.run or not record then return false end
    local source = F.Source(record)
    local model = source.fileID and F.Model(source.fileID)
    local displays = model and F.Displays(source.fileID, model)
    local holding = displays and F.Holding(record, source, model, displays)
    if not holding or #holding.held == 0 then return false end
    local removing = {}
    for _, member in ipairs(P.HeldMembers(holding.held, holding.matched)) do removing[#removing + 1] = keep(member, member.groupLeader) end
    -- Nothing is placed: the run deletes the held members and records that one step.
    local run = { context = record.context or E.GetOperationContext(), world = E.Session and E.Session.world, plan = {},
        total = 0, done = {}, placed = {}, removed = {}, removing = removing, stage = "remove",
        removeOnly = true, group = { mode = "none" }, oldNames = joined(holding.names), newNames = "",
        spawn = record.spawn, holding = holding }
    if F.view and F.view.target.spawn == record.spawn then
        run.state = F.State(F.view)
        run.view = F.view; F.view.run = run
    end
    F.run = run
    advance(run)
    return true
end

-- The window's actions ---------------------------------------------------------------------

function F.Shown() return F.frame ~= nil and F.frame:IsShown() end
-- Opens the window on a WMO's record, or moves it to another WMO (removing the old preview).
function F.Open(record)
    if not record or F.run then return false end
    if F.view and F.view.target.spawn == record.spawn and F.view.target.context == (record.context or E.GetOperationContext()) then
        if F.Show then F.Show() end
        return true
    end
    F.ClearPreview()
    planMemo = {}
    F.view = { target = makeTarget(record), ticked = {}, group = "wmo", version = 0 }
    if F.Show then F.Show(true) end
    F.Refresh()
    return true
end
function F.Close()
    if F.run then return false end
    F.ClearPreview()
    -- The last plan holds the view and its holding's matched records.
    planMemo = {}
    F.view = nil
    if F.Hide then F.Hide() end
    return true
end
function F.Toggle(index)
    local view = F.view
    if not view or view.run or view.gone then return end
    view.ticked[index] = not view.ticked[index] or nil
    view.ask, view.version = nil, view.version + 1
    F.Refresh()
    -- The preview follows the tick at once.
    F.SyncPreview()
end
function F.SetPreviewGlow(on)
    if type(E.db) ~= "table" then return end
    if on then E.db.furnishPreviewGlow = nil else E.db.furnishPreviewGlow = false end
    F.SyncPreview()
    F.Refresh()
end
function F.SetGroup(mode)
    local view = F.view
    if view and not view.run then view.group, view.version = mode, view.version + 1; F.Refresh() end
end
-- Whether the pieces can join the WMO's group. The server lets a phase member change only the
-- objects their own character placed (an officer, the owner or a game master any), and a full
-- read says per object what this player may do to it (actions). A WMO in another object's group
-- joins that leader's group, so a leader read here counts too. Nothing read says nothing: true,
-- and the server decides.
F.JoinReason = "This WMO isn't yours, so the pieces can't join its group. They get their own group."
local function mayGroup(record)
    local W = E.ObjectServiceWire
    if type(record) ~= "table" or type(record.actions) ~= "number" or not W then return nil end
    return W.Has(record.actions, 2 ^ W.Action.GroupAdd)
end
function F.CanJoin(record)
    if mayGroup(record) == false then return false end
    local leader = record and E.InspectorActions.GroupId(record)
    if leader and leader ~= record.spawn then
        local session = E.Session
        local led = session and session.observations and session.observations[leader]
        if led and led.spawn == leader and mayGroup(led) == false then return false end
    end
    return true
end
-- The group the pieces get: "With the WMO" is their own group for a WMO this player can't change.
function F.GroupMode(view)
    view = view or F.view
    if not view then return nil end
    local mode = view.group == "own" and "own" or view.group == "none" and "none" or "wmo"
    if mode == "wmo" and not F.CanJoin(F.Record(view.target)) then return "own" end
    return mode
end
-- Furnish: a WMO that already holds a set asks first (Replace, Add both, Cancel).
function F.Furnish()
    local view = F.view
    if not view or view.run then return false end
    local state = F.State(view)
    if not state.placed or #state.placed == 0 then return false end
    if state.holding and #state.holding.held > 0 then
        local removing = 0
        local wanted = {}
        for _, entry in ipairs(state.entries) do wanted[entry.key] = true end
        for _, member in ipairs(P.HeldMembers(state.holding.held, state.holding.matched)) do
            if not wanted[state.holding.keyOf[member]] then removing = removing + 1 end
        end
        view.ask = { old = joined(state.holding.names), new = joined(state.names), count = removing }
        F.Refresh()
        return true
    end
    return F.Start("furnish")
end
function F.Answer(choice)
    local view = F.view
    if not view or not view.ask then return end
    view.ask = nil
    if choice == "replace" or choice == "add" then F.Start(choice) else F.Refresh() end
end
F.Refresh = F.Refresh or function() end

-- Upkeep -------------------------------------------------------------------------------------
-- Ten times a second: the window keeps its target (or says it is gone), its preview follows the
-- ticks, scans and cleanups advance. The window closes with Edit Mode, a context change, or once
-- its WMO has not been selected for F.DeselectGrace seconds. A run keeps it open until it ends.
F.DeselectGrace = .3
local residentCheck = 0
local function resident(target)
    local check = _G.EpsilonEditMode_ObjectResident
    if type(check) ~= "function" or not target.guid then return true end
    local ok, answer = pcall(check, target.world or tonumber(EPSILON_EDIT_MODE_BRIDGEWORLD) or 0, unpack(target.guid))
    return not ok or answer == nil or tonumber(answer) == 1
end
-- Whether the target is still selected, alone or among other objects. Nil while the selection
-- can't say yet: a click still being resolved, or a new object being adopted. A large selection
-- is looked through once each time it changes; the session's targets are not kept for it.
local roster = setmetatable({}, { __mode = "v" })
function F.Selected(target)
    local session = E.Session
    if not (session and session.targets) then return nil end
    if E.IsReleasingSelection and E.IsReleasingSelection() then return false end
    if (E.IsResolving and E.IsResolving()) or (E.HasPendingAdoption and E.HasPendingAdoption()) then return nil end
    local current = session.targets[session.foreground]
    if not current and session.ManualSelectionHold then current = session:ManualSelectionHold() end
    if current and not current.interrupted then
        if not current.spawn then return nil end
        if current.spawn == target.spawn then return true end
    end
    local count = tonumber(EPSILON_EDIT_MODE_MULTICOUNT) or 0
    if count < 1 then return false end
    local revision = EPSILON_EDIT_MODE_MULTIREVISION
    if roster.spawn ~= target.spawn or roster.revision ~= revision or roster.count ~= count
        or roster.targets ~= session.targets or roster.version ~= session.targetsVersion then
        local found = false
        for i = 1, count do
            local member = session.targets[tonumber(_G["EPSILON_EDIT_MODE_MULTI" .. i .. "_GEN"])]
            if member and not member.interrupted and member.spawn == target.spawn then found = true; break end
        end
        roster.spawn, roster.revision, roster.count, roster.targets, roster.version, roster.found =
            target.spawn, revision, count, session.targets, session.targetsVersion, found
    end
    return roster.found
end
function F.Tick()
    scanOriginals()
    cleanLeftovers()
    prune()
    local view = F.view
    if view and not F.run then
        local open = (E.IsEditMode and E.IsEditMode()) or (E.IsMenuOpen and E.IsMenuOpen())
        if not open or not E.ContextMatches(view.target.context) then F.Close(); return end
        if F.Selected(view.target) == false then
            view.deselectedAt = view.deselectedAt or now()
            if now() - view.deselectedAt >= F.DeselectGrace then F.Close(); return end
        else
            view.deselectedAt = nil
        end
        if now() >= residentCheck then
            residentCheck = now() + .5
            F.Record(view.target)
            local gone = not resident(view.target)
            if gone and not view.gone then
                -- The WMO may only have been recreated by another builder's move: look once by spawn.
                view.gone = true
                E.ObjectEditing.Query({ targets = { { spawn = view.target.spawn } } }, function(snapshot, status)
                    if F.view ~= view then return end
                    local r = status == "confirmed" and snapshot and snapshot.records[1]
                    if r and r.guid then
                        view.target.record, view.target.guid = r, copyGuid(r.guid)
                        view.gone = not resident(view.target)
                    end
                    F.Refresh()
                end)
            elseif not gone and view.gone then view.gone = nil end
            if view.gone and (next(view.ticked) or view.ask) then
                view.ticked, view.ask, view.version = {}, nil, view.version + 1
            end
        end
    end
    F.SyncPreview()
end
local pump = (E.DriverFrame or CreateFrame)("Frame")
local elapsed = 0
pump:SetScript("OnUpdate", function(_, delta)
    elapsed = elapsed + delta
    if elapsed < .1 then return end
    elapsed = 0
    F.Tick()
end)
local whenAwake = E.WhenAwake or function(fn) fn() end
whenAwake(function() pump:RegisterEvent("PLAYER_LEAVING_WORLD") end)
pump:SetScript("OnEvent", function()
    -- Requests cannot cross a loading screen, and the preview goes with the world.
    F.run = nil
    clearNative()
    F.groups, F.holdings, F.sizes = {}, {}, {}
    -- An interrupted run and the last plan go with the world too.
    planMemo = {}
    if F.view then F.view.run = nil; F.view = nil; if F.Hide then F.Hide() end end
end)
