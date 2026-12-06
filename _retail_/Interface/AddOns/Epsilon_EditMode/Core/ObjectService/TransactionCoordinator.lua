local ADDON, EditMode = ...

-- Own the entire selected-object command lane, including the propagation frame.
-- A deadline stops unsent work but cannot cancel a command already at the server.
local Coordinator = {}
EditMode.TransactionCoordinator = Coordinator

local function decimal(value)
    if type(value) ~= "string" or not value:match("^%d+$") then return nil end
    value = value:gsub("^0+", "")
    return value ~= "" and value or nil
end

function Coordinator.ParseCreatedSpawn(rows)
    if type(rows) ~= "table" then return nil end
    local found
    for _, row in ipairs(rows) do
        if type(row) == "string" then
            for candidate in row:gmatch("|Hgameobject_GUID:(%d+)|h") do
                candidate = decimal(candidate)
                if candidate then
                    if found and found ~= candidate then return nil, "ambiguous created identity" end
                    found = candidate
                end
            end
        end
    end
    return found
end

local function copy(source)
    local out = {}
    for k, v in pairs(source or {}) do out[k] = v end
    return out
end

function Coordinator.New(options)
    options = options or {}
    local self = { queue = {}, active = nil, history = {}, serial = 0,
        stats = { submitted = 0, sent = 0, confirmed = 0, rejected = 0,
            cancelled = 0, unknown = 0, late = 0, duplicate = 0, expired = 0, callbackErrors = 0 } }
    local now = options.now or GetTime
    local after = options.after or function(delay, fn) C_Timer.After(delay, fn) end
    local context = options.context or function() return "" end
    local limit = options.limit or 32
    -- A quarantined command holds the lane in case it still runs at the server, but
    -- only this long after it timed out (or the shorter time after a cancellation).
    local quarantine = tonumber(options.quarantineSeconds) or 30
    local cancelledQuarantine = tonumber(options.cancelledQuarantineSeconds) or 5
    local barrier = false

    local function invoke(fn, ...)
        if type(fn) ~= "function" then return end
        local ok, result, reason = pcall(fn, ...)
        if not ok then
            self.stats.callbackErrors = self.stats.callbackErrors + 1
            self.lastCallbackError = tostring(result)
            if EditMode.OperationLog then pcall(EditMode.OperationLog.Add, "error", "Callback", self.lastCallbackError) end
            return false, self.lastCallbackError
        end
        return result, reason
    end

    local function status(op, value)
        op.status = value
        if op.finished and EditMode.InteractionLifecycle then EditMode.InteractionLifecycle.Untrack(op) end
        op.updatedAt = now()
        if EditMode.OperationLog then pcall(EditMode.OperationLog.CommandStatus, op, value) end
        if self.stats[value] then self.stats[value] = self.stats[value] + 1 end
        self.history[#self.history + 1] = { id = op.id, status = value, time = op.updatedAt }
        if #self.history > 64 then table.remove(self.history, 1) end
        if EditMode.History then invoke(EditMode.History.CoordinatorStatus, EditMode.History, op, value) end
        invoke(options.onStatus, op, value)
        invoke(op.onStatus, op, value)
    end

    local function finishCallback(op, success, message)
        if op.callbackDone then return end
        op.callbackDone = true
        local rows = op.single and (op.rows[1] or {}) or op.rows
        -- Preserve result rows for reconciliation; synthetic diagnostics belong only
        -- to the one-shot compatibility callback, never the correlated result store.
        if message then rows = op.single and { message } or { { message } } end
        invoke(op.callback, success, rows, op)
    end

    local function release(op)
        if self.active ~= op then return end
        self.active = nil
        barrier = true
        after(0, function()
            barrier = false
            self:Pump()
        end)
    end

    local function quarantineUntil(op, at)
        if op.quarantineUntil and op.quarantineUntil <= at then return end
        op.quarantineUntil = at
        after(math.max(0, at - now()), function() self:Tick() end)
    end

    -- Final "unknown": no reply will be awaited any longer and the server outcome
    -- stays unconfirmed. A reply arriving after this is only counted as late.
    local function expire(op)
        op.inFlight, op.finished, op.outcomeUnknown = false, true, true
        op.reason = op.reason or "Edit Mode command outcome is unconfirmed."
        self.stats.expired = self.stats.expired + 1
        status(op, "unknown")
        finishCallback(op, false, op.reason)
        release(op)
    end

    function self:Cancel(op, reason)
        if not op or op.owner ~= self or op.finished then return false end
        op.cancelled, op.stopTail = true, true
        op.reason = reason or "Operation cancelled."
        if op.inFlight then
            quarantineUntil(op, now() + cancelledQuarantine)
            if op.status ~= "unknown" then status(op, "unknown") end
            finishCallback(op, false, op.reason)
        else
            op.finished = true
            status(op, "cancelled")
            finishCallback(op, false, op.reason)
            if self.active == op then release(op) end
        end
        return true
    end

    function self:Tick()
        local current = context()
        -- Remove queued cancellation records before admitting more bounded work.
        for i = #self.queue, 1, -1 do
            local op = self.queue[i]
            if op.context ~= current then self:Cancel(op, "Editing context changed.") end
            if op.finished then table.remove(self.queue, i) end
        end
        local op = self.active
        if op then
            if op.context ~= current then self:Cancel(op, "Editing context changed.") end
            if op.inFlight and not op.stopTail and now() >= op.deadline then
                op.stopTail, op.timedOut = true, true
                op.reason = "The server didn't answer in time. Check the world before trying again."
                -- Count from detection (normally the deadline), so a late tick still
                -- gives the reply the whole quarantine.
                quarantineUntil(op, now() + quarantine)
                status(op, "unknown")
                finishCallback(op, false, op.reason)
            end
            -- A reply being processed right now wins over the ceiling.
            if op.inFlight and op.stopTail and not op.replying and op.quarantineUntil and
                now() >= op.quarantineUntil then
                expire(op)
            end
        end
    end

    local function dispatch(op)
        if op.finished or op.stopTail then return end
        if op.context ~= context() then self:Cancel(op, "Editing context changed."); return end
        local step = op.steps[op.step]
        local command = step
        if type(step) == "function" then
            local ok, value, reason = pcall(step, op)
            if not ok or type(value) ~= "string" then
                op.reason = tostring(reason or value or "Dependent command unavailable.")
                op.finished = true
                status(op, "rejected")
                finishCallback(op, false, op.reason)
                release(op)
                return
            end
            command = value
        end
        if type(command) ~= "string" or command == "" or #command >= 250 then
            op.finished, op.reason = true, "Invalid or oversized Edit Mode command."
            status(op, "rejected")
            finishCallback(op, false, op.reason)
            release(op)
            return
        end

        op.command = command
        local index, delivered = op.step, false
        status(op, "running")
        -- Status consumers may cancel or change context before transport dispatch.
        if op.finished or op.stopTail then return end
        if op.context ~= context() then self:Cancel(op, "Editing context changed."); return end
        if EditMode.GameObjectTransport then
            local allowed,reason=EditMode.GameObjectTransport.CheckCommand(command,op.initiatedCommand)
            if not allowed then
                op.finished,op.reason=true,reason
                status(op,"rejected")
                finishCallback(op,false,reason)
                release(op)
                return
            end
        end
        op.inFlight = true
        op.deadline = now() + op.timeout
        op.sentAt = now()
        op.mutationStarted=op.mutationStarted or not (command:match("^gobject select ") or command:match("^gobject info "))
        self.stats.sent = self.stats.sent + 1
        local function result(success, rows)
            if delivered then self.stats.duplicate = self.stats.duplicate + 1; return end
            delivered = true
            if op.finished then
                -- The quarantine ceiling already retired this op and released the lane.
                self.stats.late = self.stats.late + 1
                op.lateSuccess = success and true or false
                return
            end
            -- Detect a deadline/context change even if the driver has not ticked yet.
            op.replying = true
            self:Tick()
            op.replying = nil
            op.inFlight = false
            rows = type(rows) == "table" and copy(rows) or {}
            op.rows[index] = rows
            if EditMode.OperationLog then pcall(EditMode.OperationLog.CommandReply, op, index, success, rows) end
            local family, verb = command:match("^(%S+)%s+(%S+)")
            if (family == "gobject" or family == "gob") and
                (verb == "spawn" or verb == "copy" or verb == "zcopy") then
                -- Selection/info rows also contain GUID links. They must never
                -- supply the created identity when a later copy omits its result.
                op.createdSpawn = success and Coordinator.ParseCreatedSpawn(rows) or nil
            end
            op.lastSuccess = success and true or false
            if op.stopTail then
                self.stats.late = self.stats.late + 1
                op.lateSuccess = op.lastSuccess
            end
            -- A correlated reply can reject a successful command (for example,
            -- selecting a different group). Do not confirm it or dispatch its tail.
            local valid, reason = invoke(op.onStep, op, index, op.lastSuccess, rows)
            if valid == false then
                success, op.lastSuccess = false, false
                op.reason = reason or "Couldn't confirm the result. Check the world."
            end
            if not success then
                op.finished = true
                status(op, "rejected")
                finishCallback(op, false)
                release(op)
            elseif index == #op.steps then
                op.finished = true
                status(op, "confirmed")
                finishCallback(op, true)
                release(op)
            elseif op.stopTail or op.context ~= context() then
                op.finished, op.cancelled = true, true
                status(op, "cancelled")
                finishCallback(op, false, op.reason or "Editing context changed.")
                release(op)
            else
                op.step = index + 1
                after(0, function()
                    if self.active == op then dispatch(op) end
                end)
            end
        end
        local ok, accepted = pcall(op.transport or options.send, command, result, op.override)
        if not delivered and (not ok or accepted == false) then
            if ok then
                result(false, { "Couldn't reach the server. Try again." })
            else
                -- A throwing transport may already have dispatched. Keep the latch
                -- for the same bounded quarantine as a timed-out reply.
                op.stopTail, op.reason = true, tostring(accepted)
                quarantineUntil(op, op.deadline + quarantine)
                status(op, "unknown")
                finishCallback(op, false, "Something went wrong sending that. Check the world before trying again.")
            end
        end
        if not delivered then after(op.timeout, function() self:Tick() end) end
    end

    function self:Pump()
        self:Tick()
        if barrier or self.active then return end
        while #self.queue > 0 do
            local op = table.remove(self.queue, 1)
            if not op.finished then
                self.active = op
                dispatch(op)
                return
            end
        end
    end

    function self:Submit(spec)
        spec = spec or {}
        self:Tick()
        if type(options.send) ~= "function" then return nil, "Acknowledged command transport unavailable." end
        if #self.queue + (self.active and 1 or 0) >= limit then return nil, "Too many changes are waiting. Give it a moment." end
        local steps = spec.steps or spec.commands
        if type(steps) ~= "table" or #steps == 0 then return nil, "An operation needs command steps." end
        self.serial = self.serial + 1
        local op = { owner = self, id = self.serial, kind = spec.kind,
            target = type(spec.target) == "table" and copy(spec.target) or spec.target,
            context = spec.context == nil and context() or spec.context,
            steps = copy(steps), step = 1, rows = {}, single = spec.single,
            callback = spec.callback, onStatus = spec.onStatus, onStep = spec.onStep,
            observe = spec.observe, override = spec.override, transport = spec.transport,
            -- One captured static command is allowed, never a generated step or a tail.
            initiatedCommand = #steps==1 and type(steps[1])=="string"
                and spec.initiatedCommand==steps[1] and steps[1] or nil,
            timeout = tonumber(spec.timeout) or 5,
            submittedAt = now(), mutationStarted=false }
        if op.timeout ~= op.timeout or op.timeout <= 0 or op.timeout == math.huge then op.timeout = 5 end
        self.queue[#self.queue + 1] = op
        self.stats.submitted = self.stats.submitted + 1
        if EditMode.InteractionLifecycle and not EditMode.InteractionLifecycle.Track(op) then return op end
        status(op, "queued")
        self:Pump()
        return op
    end

    function self:Observe(record)
        -- UI polling can restamp the same cached record between command steps.
        -- Only a server message can prove a transaction's before/after state.
        if type(record) ~= "table" or record.cached then return false end
        local op = self.active
        if not op or record.context ~= op.context then return false end
        local wanted = type(op.target) == "table" and op.target.spawn or op.target
        wanted = op.createdSpawn or wanted
        local spawn = record.spawn or record.spawnId
        if not wanted or tostring(spawn) ~= tostring(wanted) then return false end
        op.observation = copy(record)
        invoke(op.observe, op, op.observation)
        return true
    end

    function self:GetStats()
        local stats = copy(self.stats)
        stats.queued = #self.queue
        stats.active = self.active and 1 or 0
        stats.quarantined = self.active and self.active.stopTail and self.active.inFlight and 1 or 0
        return stats
    end
    return self
end
