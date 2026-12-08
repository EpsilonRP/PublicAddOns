local ADDON, Catalogue = ...
local Work = {}
local foreground = false
local queue, first, last = {}, 1, 0
local scheduled, running = false, false
local frameStart, frameDeadline, taskDeadline

Work.stats = { slices = 0, callbacks = 0, maxSliceMs = 0, workMs = 0, errors = 0 }

function Work.Now()
    return type(debugprofilestop) == "function" and debugprofilestop()
        or type(GetTime) == "function" and GetTime() * 1000 or 0
end

function Work.Wall()
    return type(GetTime) == "function" and GetTime() * 1000 or 0
end

-- Reserve most of each frame for the game and visible previews. A hidden catalogue
-- still gets one opportunity per frame, without adding a 30 ms delay to every slice.
-- The share is of the frame, so a low frame rate does not starve loading: 4 ms open and
-- 2 ms hidden at 60 fps, at most 12 and 6 ms at 10 fps and below.
-- GetFramerate is present in the build-matched 9.2.7 FrameXML.
function Work.Budget(background)
    local active = foreground and not background
    local fps = type(GetFramerate) == "function" and tonumber(GetFramerate()) or 60
    if not fps or fps <= 0 then fps = 60 end
    return math.max(0.5, math.min(active and 12 or 6, (1000 / fps) * (active and 0.24 or 0.12)))
end

function Work.SetForeground(on) foreground = on and true or false end

function Work.Deadline()
    return taskDeadline or frameDeadline or (Work.Now() + Work.Budget())
end

function Work.Expired(deadline)
    local now = Work.Now()
    -- Another addon can reset the shared profiler. Retire this slice if that happens.
    return now >= deadline or (frameStart ~= nil and now < frameStart)
end

local pump
local function requestPump()
    if scheduled or running or first > last then return end
    scheduled = true
    C_Timer.After(0, pump)
end

pump = function()
    scheduled, running = false, true
    frameStart = Work.Now()
    frameDeadline = frameStart + Work.Budget()
    -- Continuations belong to the next frame. This also prevents asynchronous
    -- native-status polling from spinning repeatedly before a worker can finish.
    local stop, calls = last, 0
    while first <= stop and calls < 32 and not Work.Expired(frameDeadline) do
        local item = queue[first]
        queue[first], first = nil, first + 1
        taskDeadline = math.min(frameDeadline, Work.Now() + Work.Budget(item.background))
        local ok, err = pcall(item.callback)
        taskDeadline = nil
        calls = calls + 1
        if not ok then
            Work.stats.errors = Work.stats.errors + 1
            Work.stats.lastError = tostring(err)
            local handler = type(geterrorhandler) == "function" and geterrorhandler()
            if handler then pcall(handler, err) end
        end
    end
    local elapsed = math.max(0, Work.Now() - frameStart)
    Work.stats.slices = Work.stats.slices + 1
    Work.stats.callbacks = Work.stats.callbacks + calls
    Work.stats.workMs = Work.stats.workMs + elapsed
    Work.stats.maxSliceMs = math.max(Work.stats.maxSliceMs, elapsed)
    frameStart, frameDeadline, taskDeadline, running = nil, nil, nil, false
    if first > last then queue, first, last = {}, 1, 0 end
    requestPump()
end

-- All catalogue walkers share a single frame budget. FIFO ordering lets search
-- and cancellation callbacks progress while folder work remains unfinished.
function Work.Schedule(callback, background)
    if type(callback) ~= "function" then return false end
    last = last + 1
    queue[last] = { callback = callback, background = background and true or false }
    requestPump()
    return true
end

-- Callbacks still waiting for a slice. Idle-priority work (Data's background availability check)
-- takes a slice only when this is zero.
function Work.Pending() return last - first + 1 end

local function recordCost(stats, started)
    if not stats then return end
    local elapsed = math.max(0, Work.Now() - started)
    stats.workMs = (stats.workMs or 0) + elapsed
    stats.slices = (stats.slices or 0) + 1
    stats.maxSliceMs = math.max(stats.maxSliceMs or 0, elapsed)
end

function Work.Run(task, schedule, current, done, stats)
    local deadline, calls
    local thread = coroutine.create(function()
        return task(function()
            calls = calls + 1
            if calls >= 4096 or Work.Expired(deadline) then coroutine.yield() end
        end)
    end)
    local function step()
        if not current() then return end
        local started = Work.Now()
        deadline, calls = Work.Deadline(), 0
        local ok, value = coroutine.resume(thread)
        recordCost(stats, started)
        if not ok then error(value) end
        if coroutine.status(thread) == "dead" then done(value) else schedule(step) end
    end
    step()
end

-- Bottom-up merge sort yields during both comparison and copying. A complete
-- destination replaces the source only at a pass boundary; no partial result is published.
function Work.Sort(values, less, schedule, current, done, stats)
    local n, width, first = #values, 1, 1
    local source, destination = values, {}
    local left, right, middle, stop, out
    local function step()
        if not current() then return end
        local started = Work.Now()
        local deadline, writes = Work.Deadline(), 0
        while width < n do
            if not left then
                middle, stop = math.min(first + width, n + 1), math.min(first + 2 * width - 1, n)
                left, right, out = first, middle, first
            end
            while out <= stop do
                if left < middle and (right > stop or not less(source[right], source[left])) then
                    destination[out], left = source[left], left + 1
                else destination[out], right = source[right], right + 1 end
                out, writes = out + 1, writes + 1
                if writes % 32 == 0 and (Work.Expired(deadline) or writes >= 32768) then
                    recordCost(stats, started)
                    schedule(step)
                    return
                end
            end
            first, left = first + width * 2, nil
            if first > n then source, destination, first, width = destination, {}, 1, width * 2 end
        end
        recordCost(stats, started)
        done(source)
    end
    step()
end
Catalogue.Cat.Work = Work
