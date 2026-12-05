local _, E = ...
-- Session recovery records are independent of the undo timeline. A restore can
-- change the spawn identity, so an explicit Put back starts a fresh timeline.
local Removed = { entries = {}, byToken = {}, limit = 100 }
E.RemovedList = Removed
-- The first live entry. The oldest are retired by advancing it, and the retired prefix is cut once
-- it is most of the list; a replaced list starts at its first entry.
function Removed.First()
    if Removed.headOf ~= Removed.entries then Removed.head, Removed.headOf = 1, Removed.entries end
    return Removed.head
end
local Deletes = E.DeleteUndo
if not Deletes then return end

local function copy(source)
    local out = {}
    for k, v in pairs(source) do if type(v) ~= "table" then out[k] = v end end
    return out
end
local function supported(snapshot)
    if type(snapshot) ~= "table" then return false end
    local spawn=E.ObjectRecords.Decimal(tostring(snapshot.spawn or ""));local entry=tonumber(snapshot.entry)
    if not spawn or spawn=="0" or not entry or entry <= 0 or entry > 4294967295 or entry~=math.floor(entry) then return false end
    for _, key in ipairs({"x", "y", "z", "rx", "ry", "rz", "scale"}) do
        local n = snapshot[key]
        if type(n) ~= "number" or n ~= n or math.abs(n) > 1000000 then return false end
    end
    return snapshot.scale > .0001
end
local function notify(reason)
    if reason and E.Feedback and E.Feedback.Warning then E.Feedback.Warning(reason) end
end
local refreshQueued = false
local function refresh()
    refreshQueued = false
    if Removed.panel and Removed.panel:IsShown() then Removed.Render() end
    if E.BarUI and E.BarUI.Refresh then E.BarUI.Refresh() end
end
-- One bulk-delete reply captures every confirmed object. Redraw the list and the
-- bar once on the next frame, not once per object.
local function changed()
    if refreshQueued then return end
    if not (C_Timer and C_Timer.After) then return refresh() end
    refreshQueued = true
    C_Timer.After(0, refresh)
end
-- Inside a delete batch (one reply can confirm thousands of deletions) an object's snapshot is
-- copied only if it is still listed when the batch ends (settleCopies); the list keeps 100.
local pendingCopies = false
local function settleCopies()
    if not pendingCopies then return end
    pendingCopies = false
    local entries = Removed.entries
    for i = Removed.First(), #entries do
        local item = entries[i]
        if item.uncopied then item.snapshot, item.uncopied = copy(item.snapshot), nil end
    end
end
function Removed.Capture(token, snapshot, context, world)
    if not token or not supported(snapshot) then return end
    local item = Removed.byToken[token]
    if item then return item end
    local deferred = Deletes.batching and true or nil
    item = {token=token, snapshot=deferred and snapshot or copy(snapshot), uncopied=deferred, context=context,
        world=world or E.Session and E.Session.world, status="removed", tokens={token}}
    if deferred then pendingCopies = true end
    local head = Removed.First()
    local entries = Removed.entries
    entries[#entries+1] = item
    Removed.byToken[token] = item
    while #entries - head + 1 > Removed.limit do
        local old = entries[head]; head = head + 1
        for _, id in ipairs(old.tokens) do Removed.byToken[id] = nil end
    end
    if head > Removed.limit and head > #entries / 2 then
        local kept = {}
        for i = head, #entries do kept[#kept+1] = entries[i] end
        entries, head = kept, 1
    end
    Removed.entries, Removed.head, Removed.headOf = entries, head, entries
    Deletes:PruneRestores()
    changed()
    return item
end
-- Clean Up's doodad mode records a map doodad it deleted or imported here too (DoodadCleanup.lua).
-- Put back restores it for the phase, and after an import deletes the object it became.
local doodadTokens = 0
function Removed.CaptureDoodad(record)
    if type(record) ~= "table" or not tonumber(record.uid) then return end
    doodadTokens = doodadTokens + 1
    local token = "doodad:" .. record.uid .. ":" .. doodadTokens
    local item = { token = token, tokens = { token }, doodad = true, uid = tonumber(record.uid), op = record.op,
        kind = record.kind, fdid = record.fdid, spawn = record.spawn, status = "removed",
        label = (record.op == "Import" and "Imported " or "") .. tostring(record.name or record.uid),
        context = record.context, world = record.world }
    local head = Removed.First()
    local entries = Removed.entries
    entries[#entries+1] = item
    Removed.byToken[token] = item
    while #entries - head + 1 > Removed.limit do
        local old = entries[head]; head = head + 1
        for _, id in ipairs(old.tokens) do Removed.byToken[id] = nil end
    end
    -- The retired prefix is cut here too, as Capture cuts it.
    if head > Removed.limit and head > #entries / 2 then
        local kept = {}
        for i = head, #entries do kept[#kept+1] = entries[i] end
        entries, head = kept, 1
    end
    Removed.entries, Removed.head, Removed.headOf = entries, head, entries
    changed()
    return item
end
-- A Clean Up box or lasso over map doodads is one row (CleanupArea.lua): Put back restores all of them.
function Removed.CaptureDoodadArea(area, name)
    if type(area) ~= "table" or type(area.members) ~= "table" or #area.members == 0 then return end
    doodadTokens = doodadTokens + 1
    local token = "doodad-area:" .. doodadTokens
    local item = { token = token, tokens = { token }, doodad = true, area = area, op = area.op, status = "removed",
        label = (area.op == "Import" and "Imported " or "Removed ") .. tostring(name or #area.members),
        context = area.context, world = area.world }
    local head = Removed.First()
    local entries = Removed.entries
    entries[#entries+1] = item
    Removed.byToken[token] = item
    while #entries - head + 1 > Removed.limit do
        local old = entries[head]; head = head + 1
        for _, id in ipairs(old.tokens) do Removed.byToken[id] = nil end
    end
    if head > Removed.limit and head > #entries / 2 then
        local kept = {}
        for i = head, #entries do kept[#kept+1] = entries[i] end
        entries, head = kept, 1
    end
    Removed.entries, Removed.head, Removed.headOf = entries, head, entries
    changed()
    return item
end
-- History (Ctrl+Z, Ctrl+Y) changes a doodad row's state: restored after an undo, removed again after a redo,
-- which may have made a new object for an import.
function Removed.MarkDoodad(item, status, spawn)
    if type(item) ~= "table" or not item.doodad or Removed.byToken[item.token] ~= item then return end
    item.status = status
    if spawn ~= nil then item.spawn = spawn or nil end
    changed()
end
function Removed.GetEntries()
    local out = {}
    for i = #Removed.entries, Removed.First(), -1 do
        local item = Removed.entries[i]
        if item.status ~= "restored" then out[#out+1] = item end
    end
    return out
end
function Removed.Count() return #Removed.GetEntries() end
-- History and layout readiness are shared by every row. Callers that check many
-- rows pass one precomputed result (false when ready) instead of asking again.
local function sharedReason()
    local history = E.History
    if history and history.Unavailable then
        local reason=history:Unavailable();if reason then return reason end
    end
    if E.LayoutsRuntime and E.LayoutsRuntime.ReadyToChange then
        local ready,reason=E.LayoutsRuntime.ReadyToChange();if not ready then return reason or "Finish the current edit first." end
    end
    return false
end
function Removed.Unavailable(item, shared)
    if not item or Removed.byToken[item.token] ~= item then return "This removal is no longer available." end
    if item.status ~= "removed" then
        return item.status == "restored" and (item.area and "These doodads are already back." or
                item.doodad and "This doodad is already back." or "This object is already back.")
            or item.status == "partial" and "The object is back, but some of its settings weren't restored."
            or item.status == "unavailable" and item.reason
            or item.status == "unknown" and "The restore result is unconfirmed. Check the world; this removal cannot be put back again."
            or "Waiting for the server to confirm this restore."
    end
    if not E.ContextMatches(item.context) or item.world and E.Session and item.world ~= E.Session.world then
        return "This removal belongs to an earlier editing location."
    end
    if shared == nil then shared = sharedReason() end
    return shared or nil
end
function Removed.PutBack(item)
    if type(item) == "string" then item = Removed.byToken[item] end
    local reason = Removed.Unavailable(item)
    if reason then notify(reason); return false, reason end
    if item.area then
        if not E.CleanupArea then return false end
        item.status = "restoring"; changed()
        E.CleanupArea.PutBack(item.area, function(back, message)
            item.status = back and "restored" or "removed"
            item.reason = message
            notify(message)
            changed()
        end)
        return true
    end
    if item.doodad then
        if not E.DoodadCleanup then return false end
        item.status = "restoring"; changed()
        E.DoodadCleanup.PutBack(item, function(success, message, alreadyBack)
            item.status = (success or alreadyBack) and "restored" or "removed"
            item.reason = message
            notify(message)
            changed()
        end)
        return true
    end
    -- This token was recorded only after an acknowledged deletion. A trimmed
    -- legacy chat-link map does not discard this independent session snapshot.
    local listed = Deletes.actions[item.token] ~= nil
    Deletes.actions[item.token] = item.snapshot
    local token, context = item.token, E.GetOperationContext()
    Deletes:Restore(token, item.snapshot)
    local op = Deletes.restoreOperations and Deletes.restoreOperations[token]
    -- Restore refused before sending anything: a token the chat-link map had already let go
    -- leaves it again (this row still holds its snapshot for the next try).
    if not op and not listed and Deletes.actions[token] and not Deletes:Ordered(token) then Deletes.actions[token] = nil end
    if op then
        if E.ContextMatches(context) and E.History then
            E.History:Invalidate(op.status == "unavailable" and op.reason or
                "History cleared after putting back a removed object with a new GUID.")
        end
        if op.status == "unavailable" then return false, op.reason end
        return true
    end
    return false, "The object could not be restored."
end
function Removed.CanUndoLast()
    local shared
    for _, item in ipairs(Removed.GetEntries()) do
        if item.status == "removed" then
            if shared == nil then shared = sharedReason() end
            if Removed.Unavailable(item, shared)==nil then return true,item end
        end
    end
    return false
end
function Removed.UndoLast()
    local available,item=Removed.CanUndoLast()
    if available then return Removed.PutBack(item) end
    return false
end

local batch = Deletes.Batch
function Deletes:Batch(report)
    if self.batching then return batch(self, report) end
    local ok, err = pcall(batch, self, report)
    settleCopies()
    if not ok then error(err, 0) end
end
local report = Deletes.ReportDeleted
function Deletes:ReportDeleted(snapshot, context, world, quiet)
    local token = report(self, snapshot, context, world, quiet)
    Removed.Capture(token, snapshot, context or E.GetOperationContext(), world)
    return token
end
local restore = Deletes.Restore
function Deletes:Restore(token, snapshot, done, quiet)
    local item = Removed.byToken[token]
    local called = false
    local result = restore(self, token, snapshot, function(success, reason, uncertain, invalid, spawn)
        called = true
        if item then
            local op = self.restoreOperations and self.restoreOperations[token]
            if success then item.status, item.restoredSpawn = "restored", spawn
            elseif uncertain then item.status = "unconfirmed"
            elseif op and op.outcomeUnknown then item.status = "unknown"
            elseif op and op.status == "unavailable" then item.status = "unavailable"
            elseif invalid then item.status = "partial"
            else item.status = "removed" end
            item.reason = reason
            changed()
        end
        if done then done(success, reason, uncertain, invalid, spawn) end
    end, quiet)
    if item and not called then
        local op = self.restoreOperations and self.restoreOperations[token]
        if op and not op.finished then item.status = op.status=="unknown" and "unconfirmed" or "restoring"; changed() end
    end
    return result
end
-- A batch reports each object as Restore does, so each removal follows its own token exactly as
-- above. An object the batch did not attempt keeps the state it had before.
local restoreBatch = Deletes.RestoreBatch
function Deletes:RestoreBatch(list, quiet, handlers)
    local rows, prior, called = {}, {}, {}
    for i, entry in ipairs(list) do
        local item = Removed.byToken[entry.token]
        rows[i] = item
        if item then prior[i] = { status = item.status, reason = item.reason } end
    end
    local result = restoreBatch(self, list, quiet, {
        item = function(i, success, reason, uncertain, invalid, spawn)
            called[i] = true
            local item = rows[i]
            if item then
                local op = self.restoreOperations and self.restoreOperations[list[i].token]
                if success then item.status, item.restoredSpawn = "restored", spawn
                elseif uncertain then item.status = "unconfirmed"
                elseif op and op.outcomeUnknown then item.status = "unknown"
                elseif op and op.status == "unavailable" then item.status = "unavailable"
                elseif invalid then item.status = "partial"
                else item.status = "removed" end
                item.reason = reason
                changed()
            end
            if handlers.item then handlers.item(i, success, reason, uncertain, invalid, spawn) end
        end,
        returned = function(i)
            called[i] = true
            local item = rows[i]
            if item then item.status, item.reason = prior[i].status, prior[i].reason; changed() end
            if handlers.returned then handlers.returned(i) end
        end,
        done = handlers.done,
    })
    for i, entry in ipairs(list) do
        local item = rows[i]
        if item and not called[i] then
            local op = self.restoreOperations and self.restoreOperations[entry.token]
            if op and not op.finished then item.status = op.status=="unknown" and "unconfirmed" or "restoring"; changed() end
        end
    end
    return result
end

local retire = Deletes.Retire
function Deletes:Retire(token)
    retire(self, token)
    local item = Removed.byToken[token]
    if item then
        item.status, item.reason = "unavailable", self.restoreOperations[token].reason
        changed()
    end
end

-- Redo deletes a newly restored GUID. Give that acknowledged deletion a fresh
-- single-use token; the completed restore's token must never spawn twice.
function Removed.OnRedoDeleted(token, snapshot, spawn, context, world)
    local item = Removed.byToken[token]
    local nextSnapshot = copy(snapshot); nextSnapshot.spawn = spawn
    if not supported(nextSnapshot) then return token end
    local nextToken = Deletes:RememberAction(nextSnapshot)
    if not item then Removed.Capture(nextToken, nextSnapshot, context, world); return nextToken end
    item.token, item.snapshot, item.context, item.world = nextToken, nextSnapshot, context, world
    item.status, item.reason, item.restoredSpawn = "removed", nil, nil
    for _,oldToken in ipairs(item.tokens) do Removed.byToken[oldToken]=nil end
    item.tokens={nextToken}; Removed.byToken[nextToken] = item
    Deletes:PruneRestores()
    changed()
    return nextToken
end

function Removed.Render()
    local f = Removed.panel; if not f then return end
    local Chips = E.BarChips
    local entries = Removed.GetEntries()
    local y, shared = 0, #entries > 0 and sharedReason()
    for i, item in ipairs(entries) do
        local row = f.Rows[i]
        if not row then
            row = CreateFrame("Frame", nil, f.Content); row:SetSize(258, 24)
            row.Icon = Chips.Glyph(row, "object", 16, 4, 0)
            row.Label = Chips.Label(row, "", 26, -6, 11, 156, {.937,.898,.812})
            row.Hover=row:CreateTexture(nil,"BACKGROUND");row.Hover:SetAllPoints();row.Hover:SetColorTexture(1,1,1,.05);row.Hover:Hide()
            row:EnableMouse(true)
            row:SetScript("OnEnter",function() row.Hover:Show() end)
            row:SetScript("OnLeave",function() row.Hover:Hide() end)
            local b = CreateFrame("Button", nil, row); b:SetPoint("RIGHT", -4, 0); b:SetSize(65, 24)
            -- A Put back that cannot run still shows its tooltip, which says why.
            b:SetMotionScriptsWhileDisabled(true)
            b.Label = Chips.Label(b, "Put back", 0, -6, 11, 65, {1,.82,0})
            b:SetScript("OnClick", function() Removed.PutBack(row.item) end)
            b:SetScript("OnEnter",function() row.Hover:Show();if b:IsEnabled() then b.Label:SetTextColor(1,1,1) end end)
            b:SetScript("OnLeave",function() row.Hover:Hide();b.Label:SetTextColor(1,.82,0) end)
            E.DockSkin.Tooltip(b, "Put back", function() return Removed.Unavailable(row.item) or "Restore this object at its saved position." end)
            -- The row cuts a long name; its tooltip has the whole name.
            E.DockSkin.Tooltip(row, function() return row.fullName or "" end)
            row.Action = b; f.Rows[i] = row
        end
        row.item = item; row:SetPoint("TOPLEFT", 0, -y); row:Show()
        row.fullName = (item.doodad and item.label or Deletes:Label(item.snapshot)):gsub("|", "||")
        Chips.SetGlyph(row.Icon, item.doodad and "tree" or "object")
        row.Label:SetText(row.fullName)
        local available = Removed.Unavailable(item, shared) == nil
        row.Action:SetEnabled(available)
        row.Action.Label:SetText(item.status == "removed" and "Put back" or item.status == "partial" and "Partial"
            or item.status == "unknown" and "Unknown" or item.status == "unavailable" and "Gone" or "Waiting")
        -- Dimmed whenever it cannot run, so a Put back from an earlier location no longer looks ready.
        row.Action:SetAlpha(available and 1 or .5)
        y = y + 26
    end
    for i = #entries+1, #f.Rows do f.Rows[i]:Hide() end
    f.Empty:SetShown(#entries == 0); f.Content:SetHeight(math.max(24,y))
    f:SetHeight(math.min(360, math.max(76, y+52)))
    if f.Scroll.RefreshScroll then f.Scroll:RefreshScroll() end
end
function Removed.Toggle(anchor)
    if not (E.BarMenus and E.BarChips) then return end
    local f = Removed.panel
    if not f then
        f = E.BarMenus.Popup("EpsilonEditModeRemovedList", 290, 102, "Removed by Clean Up")
        Removed.panel = f; f.Rows = {}
        f.Scroll = CreateFrame("ScrollFrame", nil, f); f.Scroll:SetPoint("TOPLEFT", 14, -40); f.Scroll:SetPoint("BOTTOMRIGHT", -14, 12)
        f.Scroll:SetClipsChildren(true); f.Scroll:EnableMouseWheel(true)
        f.Content = CreateFrame("Frame", nil, f.Scroll); f.Content:SetSize(258, 24); f.Scroll:SetScrollChild(f.Content)
        E.DockSkin.ScrollFrame(f.Scroll,f.Content,{step=26})
        f.Empty = E.BarChips.Label(f, "Nothing removed yet", 18, -46, 11, 254, {.65,.61,.54})
        f.Refresh = Removed.Render
        f:SetScript("OnUpdate", function(self,elapsed)
            self.elapsed = (self.elapsed or 0)+elapsed
            if self.elapsed >= .2 then self.elapsed=0; Removed.Render() end
        end)
    end
    Removed.Render(); E.BarMenus.Toggle(f,anchor)
end
