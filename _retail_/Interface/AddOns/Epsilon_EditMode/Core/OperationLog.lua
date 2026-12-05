local _, EditMode = ...

-- Bounded, session-only diagnostics. Recording never creates frames or touches
-- the transport. Callers isolate diagnostics with pcall so edits cannot depend on it.
local Log = { limit = 1000, count = 0, sequence = 0, revision = 0 }
EditMode.OperationLog = Log
local entries, first = {}, 1
local levels = { info = true, success = true, warning = true, error = true }

local function plain(value)
    local text = tostring(value == nil and "" or value)
    text = text:gsub("|H.-|h(.-)|h", "%1"):gsub("|T.-|t", ""):gsub("|A.-|a", "")
        :gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("[%c]", " ")
    if #text > 1024 then text = text:sub(1, 1021) .. "..." end
    return text
end

-- Entries carry milliseconds so they line up with the native logs. time() has
-- one-second resolution and GetTimePreciseSec() is monotonic: each new second
-- observed bounds their offset from below, so the estimate converges to within
-- about a frame of the wall clock. A clock change resets it.
local wallOffset, wallSecond
function Log.Calibrate()
    if type(time) ~= "function" or type(GetTimePreciseSec) ~= "function" then return end
    local second = time()
    if second == wallSecond then return end
    wallSecond = second
    local lower = second - GetTimePreciseSec()
    if not wallOffset or lower > wallOffset or wallOffset - lower > 1 then wallOffset = lower end
end
function Log.Stamp()
    if type(date) ~= "function" then
        local seconds = type(GetTime) == "function" and GetTime() or 0
        return ("%02d:%02d:%02d"):format(math.floor(seconds / 3600) % 24, math.floor(seconds / 60) % 60, math.floor(seconds) % 60)
    end
    Log.Calibrate()
    if not wallOffset then return date("%H:%M:%S") end
    local wall = GetTimePreciseSec() + wallOffset
    local second = math.floor(wall)
    return date("%H:%M:%S", second) .. (".%03d"):format(math.min(999, math.floor((wall - second) * 1000)))
end
-- Local time's offset from UTC, for lining entries up with the UTC native logs.
function Log.UtcOffset()
    if type(date) ~= "function" or type(time) ~= "function" then return nil end
    local now = time()
    local localTime, utc = date("*t", now), date("!*t", now)
    if type(localTime) ~= "table" or type(utc) ~= "table" then return nil end
    -- time() reads the UTC fields as local standard time; daylight saving adds an hour back.
    local minutes = math.floor((now - time(utc)) / 60 + .5) + (localTime.isdst and 60 or 0)
    return ("%s%02d:%02d"):format(minutes < 0 and "-" or "+", math.floor(math.abs(minutes) / 60), math.abs(minutes) % 60)
end

-- What every player may read: the changes they sent and the messages they were shown. The rest (reads,
-- timings, frame and stall notes, the server's report of its own cost) is for accounts the server grants
-- its Timing feature to, which it does for game masters only.
local ownCategories = { Session = true, Feedback = true, Command = true, Reply = true }
function Log.Full()
    local service, W = EditMode.ObjectService, EditMode.ObjectServiceWire
    local features = service and service.capabilities and service.capabilities.features
    return features ~= nil and W ~= nil and W.Has(features, W.Feature.Timing) or false
end
-- own: for an entry outside ownCategories that players may read too, the text to show them (the same
-- message without its timings). stamp: for an entry written later than what it describes, the time of
-- that (a Log.Stamp taken then), so it still lines up with the native logs.
function Log.Add(level, category, message, own, stamp)
    level = levels[level] and level or "info"
    stamp = type(stamp) == "string" and stamp or Log.Stamp()
    Log.sequence = Log.sequence + 1
    local entry = { id = Log.sequence, level = level,
        text = ("[%s] [%s] %s: %s"):format(stamp, level:upper(), plain(category), plain(message)) }
    if own then entry.own = ("[%s] [%s] %s: %s"):format(stamp, level:upper(), plain(category), plain(own))
    elseif ownCategories[category] then entry.own = entry.text end
    local slot = (first + Log.count - 1) % Log.limit + 1
    if Log.count == Log.limit then first = first % Log.limit + 1
    else Log.count = Log.count + 1 end
    entries[slot] = entry
    Log.revision = Log.revision + 1
end

function Log.EachAfter(sequence, callback)
    local full = Log.Full()
    for i = 0, Log.count - 1 do
        local entry = entries[(first + i - 1) % Log.limit + 1]
        if entry.id > sequence then
            if full or entry.own == entry.text then callback(entry)
            elseif entry.own then callback({ id = entry.id, level = entry.level, text = entry.own }) end
        end
    end
end
function Log.Text()
    local lines = {}
    Log.EachAfter(0, function(entry) lines[#lines + 1] = entry.text end)
    return table.concat(lines, "\n")
end
function Log.Clear()
    entries, first, Log.count = {}, 1, 0
    Log.revision = Log.revision + 1
end

local nativeSequence, nextNativePoll, loading = 0, 0, false
local pendingNativeSequence, pendingNativeLine = 0, 0
function Log.SetLoading(value)
    loading = value == true
    local reader = _G.EpsilonEditMode_StallDiagnostics
    if type(reader) == "function" then pcall(reader, 2, loading and 1 or 0) end
end
function Log.Tick()
    local now = type(GetTime) == "function" and GetTime() or 0
    if now < nextNativePoll and nextNativePoll - now < 1 then return end
    nextNativePoll = now + .2
    local reader = _G.EpsilonEditMode_StallDiagnostics
    if type(reader) ~= "function" then return end
    pcall(reader, 2, loading and 1 or 0)
    -- Peek/ack keeps a delayed UI update or failed recorder from consuming a report.
    -- Native capture continues while this window is closed and while Lua is stalled.
    for _ = 1, 2 do
        local ok, id, text = pcall(reader, 0)
        if not ok or type(id) ~= "number" or id ~= id or id <= 0 or
            id > 9007199254740991 or id ~= math.floor(id) or
            type(text) ~= "string" or #text == 0 or #text > 8192 then return end
        if id > nativeSequence then
            if pendingNativeSequence ~= id then pendingNativeSequence, pendingNativeLine = id, 0 end
            local count = 0
            for line in text:gmatch("[^\r\n]+") do
                count = count + 1
                if count > 24 then break end
                if count > pendingNativeLine then
                    if not pcall(Log.Add, count == 1 and "warning" or "info", "Stall", line) then return end
                    pendingNativeLine = count
                end
            end
            nativeSequence = id
            pendingNativeSequence, pendingNativeLine = 0, 0
        end
        pcall(reader, 1, id)
    end
end

local function token(value)
    if type(value) ~= "string" then return tostring(value or "?") end
    return (value:gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end
local function target(value)
    if type(value) ~= "table" then return value and ("spawn=" .. tostring(value)) or "" end
    local parts = {}
    if value.spawn or value.spawnId then parts[#parts + 1] = "spawn=" .. tostring(value.spawn or value.spawnId) end
    if value.entry then parts[#parts + 1] = "entry=" .. tostring(value.entry) end
    if value.generation then parts[#parts + 1] = "generation=" .. tostring(value.generation) end
    if type(value.guid) == "table" then
        local words = {}
        for i = 1, #value.guid do words[i] = tostring(value.guid[i]) end
        parts[#parts + 1] = "clientGUID=" .. table.concat(words, "/")
    end
    return table.concat(parts, " ")
end
local function severity(status)
    if status == "rejected" then return "error" end
    if status == "unknown" or status == "cancelled" then return "warning" end
    if status == "confirmed" then return "success" end
    return "info"
end
function Log.CommandStatus(op, status)
    local detail = ("#%s %s %s step=%d/%d %s"):format(tostring(op.id), tostring(op.kind or "command"),
        status, op.step or 0, #(op.steps or {}), target(op.target))
    if op.command then detail = detail .. " | " .. op.command end
    if op.reason then detail = detail .. " | " .. tostring(op.reason) end
    if op.createdSpawn then detail = detail .. " createdSpawn=" .. tostring(op.createdSpawn) end
    Log.Add(severity(status), "Command", detail)
end
function Log.CommandReply(op, index, success, rows)
    local prefix = ("#%s step=%d reply=%s%s"):format(tostring(op.id), index,
        success and "OK" or "FAILED", op.stopTail and " (late)" or "")
    Log.Add(success and "success" or "error", "Reply", prefix .. " rows=" .. #rows)
    for i = 1, math.min(#rows, 8) do Log.Add("info", "Reply", prefix .. " | " .. tostring(rows[i])) end
    if #rows > 8 then Log.Add("info", "Reply", prefix .. " | " .. (#rows - 8) .. " more rows omitted") end
end
function Log.ObjectRecord(record)
    Log.Add("info", record.source or "Object", target(record) .. " context=" .. tostring(record.context or "?"))
end
function Log.ServiceDetail(options, snapshot)
    options = options or {}
    local parts = { options.action or "Query" }
    if options.fields then parts[#parts + 1] = "fields=" .. tostring(options.fields) end
    if options.entry then parts[#parts + 1] = "entry=" .. tostring(options.entry) end
    if options.displayId then parts[#parts + 1] = "display=" .. tostring(options.displayId) end
    if options.nearby then parts[#parts + 1] = "nearby" end
    if options.nearest then parts[#parts + 1] = "nearest" end
    if options.group then parts[#parts + 1] = "group=" .. tostring(options.group) end
    local records = snapshot and snapshot.records or options.targets
    if not records and options.snapshot then
        -- A page of a result the server holds: a paged job's new records or a long read's next page.
        local offset = tonumber(options.offset) or 0
        parts[#parts + 1] = offset > 0 and ("snapshot offset=" .. offset) or "snapshot"
        return table.concat(parts, " ")
    end
    records = records or {}
    parts[#parts + 1] = "targets=" .. #records
    for i = 1, math.min(#records, 4) do parts[#parts + 1] = target(records[i]) end
    return table.concat(parts, " ")
end
-- The server's report of what a request it answered cost its world thread (feature Timing).
function Log.ServiceTiming(timing)
    local message
    if timing.kind == 2 then
        message = ("Server #%s job: world thread %.1f ms in %d slices (longest %.1f ms), %d ms end to end, world tick %d ms")
            :format(token(timing.id), timing.worldUs / 1000, timing.slices, timing.longestUs / 1000, timing.totalMs, timing.tickMs)
    else
        message = ("Server #%s: world thread %.1f ms, world tick %d ms"):format(token(timing.id), timing.worldUs / 1000, timing.tickMs)
    end
    Log.Add(timing.worldUs >= 50000 and "warning" or "info", "Opcodes", message)
end
-- stamp: when the request was sent, for a sending line written once its reply arrived (a read's
-- first page waits to learn whether more follow).
function Log.Service(verb, id, status, detail, reason, reply, stamp)
    local names = { "Hello", "Query", "Modify", "OperationStatus", "Set", "Edit", "Timing", "Doodad" }
    -- Busy asks the editor to wait: nothing was changed, and the editor sends the request again. That is
    -- not an error. A change that is given up after waiting is reported by the editor's own message.
    local busy = status == "rejected" and reason == "Busy"
    local message = ("%s #%s %s %s"):format(names[verb] or tostring(verb), token(id),
        busy and "asked to wait" or status, detail or "")
    if reason then message = message .. " | " .. tostring(reason) end
    if reply and reply.records then
        message = message .. " records=" .. #reply.records
        for i = 1, math.min(#reply.records, 4) do message = message .. " | " .. target(reply.records[i]) end
    end
    -- A change the player sent (Modify, Edit) is theirs to read, without how long the server took.
    local own = (verb == 3 or verb == 6 or verb == 8) and status ~= "handled" and
        message:gsub(" rtt=%d+ms", ""):gsub(" wait=[%d%.]+s idle=[%d%.]+s", "") or nil
    Log.Add(busy and "info" or severity(status), "Opcodes", message, own, stamp)
end
local function thousands(value)
    local text = tostring(math.floor(tonumber(value) or 0))
    local sign, digits = text:match("^(-?)(%d+)$")
    if not digits then return text end
    local grouped = digits:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
    return sign .. grouped
end
-- A read of several pages, as one entry when it ends (ObjectService:Read): what it read, how many
-- records in how many pages and how long it took, how it ended if not in full, and, with the
-- server's Timing feature, what its pages cost the world thread. Its pages log nothing of their
-- own unless one fails. read: detail (its first request's ServiceDetail), records, total, pages,
-- seconds, status, reason, fallback (why it went on one page at a time), and timed pages with their
-- worldUs and longestUs.
function Log.PagedRead(read)
    local head = tostring(read.detail or "Query"):gsub(" targets=0$", "")
    local records = thousands(read.records)
    local pages = ("%d %s"):format(read.pages or 0, read.pages == 1 and "page" or "pages")
    local message
    if read.status == "confirmed" then
        message = ("%s: %s records in %s, %.1f s"):format(head, records, pages, read.seconds or 0)
    else
        if read.total then records = records .. " of " .. thousands(read.total) end
        message = ("%s: %s after %s records in %s, %.1f s"):format(head, tostring(read.status or "stopped"),
            records, pages, read.seconds or 0)
    end
    if read.fallback then message = message .. ", then one page at a time after " .. tostring(read.fallback) end
    if (read.timed or 0) > 0 then
        message = message .. (", server world thread %.1f ms over %d pages (longest %.1f ms)")
            :format((read.worldUs or 0) / 1000, read.timed, (read.longestUs or 0) / 1000)
    end
    if read.status ~= "confirmed" and read.reason then message = message .. " | " .. tostring(read.reason) end
    Log.Add(read.status == "confirmed" and "success" or severity(read.status), "Opcodes", message)
end

do
    local ok, offset = pcall(Log.UtcOffset)
    Log.Add("info", "Session", "Operation recording started. History lasts until reload or logout."
        .. (ok and offset and (" Times are local (UTC" .. offset .. ").") or ""))
end
