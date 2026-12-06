local ADDON, EditMode = ...
-- Asset family: which loader a catalogue file needs (1 WMO, 2 M2), read from the file's own bytes.
--
-- Most records prove WMO or M2 by name, listfile or patch data (the Classifier flags). Typeless
-- ones, such as Epsilon's EPS_ Gilneas buildings, ask the DLL instead. The DLL answers ONE question
-- at a time through bridge globals: Lua writes ASSETFAMILY_FDID and then bumps ASSETFAMILY_SEQ; the
-- DLL publishes ASSETFAMILY_CAP (1 while it can read files) and, for the newest SEQ, writes
-- ASSETFAMILY (1 WMO, 2 M2, 0 neither or unreadable) and then ASSETFAMILY_ACK = SEQ. It drops an
-- older SEQ it has not answered yet, so this module is the only writer of FDID and SEQ: one question
-- in flight, Catalogue tiles queue behind it, and a placement (Resolve) goes first.
--
-- Every answer lasts only for this session. Reading a WMO answer is also what lets the DLL's
-- ModelScene backend preview that file (it admits the roots it has read this process), so the
-- files are asked again after a /reload or restart; a missing or unreadable file gets another
-- try too. About 15-30 ms per file, so a page of tiles fills in about a second.

local AssetFamily = {}
local WMO, M2 = 1, 2
local TIMEOUT = 3.0           -- no answer: unknown for this session
local QUEUE_MAX = 64          -- waiting tile questions; the oldest (likely scrolled away) go first

local known = {}              -- fileid -> 1, 2 or false: answered this session
local unanswered = {}         -- fileid -> true: timed out this session, so tiles stop asking
local queue, queued = {}, {}  -- waiting questions, first asked first; fileid -> its entry
local current                 -- the question in flight
local revision = 0            -- bumps with each WMO or M2 answer
local poller
local Pump

local function FileID(value)
    value = tonumber(value)
    if value and value > 0 and value <= 4294967295 and value == math.floor(value) then return value end
end

local function Waiting(entry)
    for i = 1, #entry.waiters do
        if not entry.waiters[i].dropped then return true end
    end
    return false
end

local function Unqueue(entry)
    for i = 1, #queue do
        if queue[i] == entry then table.remove(queue, i); break end
    end
    if queued[entry.fileid] == entry then queued[entry.fileid] = nil end
end

-- Placements are queued at the front, ahead of tile questions but behind earlier placements.
local function Enqueue(entry, urgent)
    local at = #queue + 1
    if urgent then
        at = 1
        while queue[at] and Waiting(queue[at]) do at = at + 1 end
    end
    table.insert(queue, at, entry)
    queued[entry.fileid] = entry
    while #queue > QUEUE_MAX do
        local drop
        for i = 1, #queue do
            if not Waiting(queue[i]) then drop = queue[i]; break end
        end
        if not drop then break end
        Unqueue(drop)
    end
end

function AssetFamily.Available()
    return tonumber(EPSILON_EDIT_MODE_ASSETFAMILY_CAP) == 1
end

-- 1 WMO, 2 M2, false when the file is neither (this session), nil when not known.
function AssetFamily.Get(fileid)
    fileid = FileID(fileid)
    if not fileid then return nil end
    return known[fileid]
end

-- Whether any file has a proven family. Data skips its per-record lookup until one has.
function AssetFamily.HasProven()
    return revision > 0
end

function AssetFamily.Revision() return revision end

local function Notify(entry, result)
    for i = 1, #entry.waiters do
        local waiter = entry.waiters[i]
        if not waiter.dropped then
            waiter.dropped = true
            local ok, err = pcall(waiter.callback, result)
            if not ok and geterrorhandler then geterrorhandler()(err) end
        end
    end
end

-- family: 1, 2, 0 (neither or unreadable) or nil (no answer in time).
local function Finish(entry, family)
    if current == entry then current = nil end
    local fileid, result = entry.fileid, family
    if family == WMO or family == M2 then
        known[fileid], unanswered[fileid] = family, nil
        revision = revision + 1
    elseif family == 0 then
        known[fileid], result = false, false
    else
        unanswered[fileid] = true
    end
    Pump()
    Notify(entry, result)
    if family ~= nil and EditMode.Cat.Fire then EditMode.Cat.Fire("ASSET_FAMILY_RESOLVED", fileid, family) end
end

local function Poll()
    local entry = current
    if not entry then
        if poller then poller:SetScript("OnUpdate", nil) end
        return
    end
    if tonumber(EPSILON_EDIT_MODE_ASSETFAMILY_ACK) == entry.seq then
        local answer = tonumber(EPSILON_EDIT_MODE_ASSETFAMILY)
        return Finish(entry, (answer == WMO or answer == M2) and answer or 0)
    end
    if GetTime() >= entry.deadline then return Finish(entry, nil) end
end

local function Ask(entry)
    -- The DLL answers a SEQ that differs from its ACK, so never reuse one it may have answered.
    local seq = math.max(tonumber(EPSILON_EDIT_MODE_ASSETFAMILY_SEQ) or 0,
        tonumber(EPSILON_EDIT_MODE_ASSETFAMILY_ACK) or 0) + 1
    EPSILON_EDIT_MODE_ASSETFAMILY_FDID = entry.fileid
    EPSILON_EDIT_MODE_ASSETFAMILY_SEQ = seq
    entry.seq, entry.deadline = seq, GetTime() + TIMEOUT
    current = entry
    if poller then poller:SetScript("OnUpdate", Poll) end
end

Pump = function()
    if current then return end
    while #queue > 0 do
        local entry = table.remove(queue, 1)
        queued[entry.fileid] = nil
        local family = AssetFamily.Get(entry.fileid)
        if family ~= nil then
            Notify(entry, family)
        elseif not AssetFamily.Available() then
            Notify(entry, nil)
        elseif entry.tile or Waiting(entry) then
            return Ask(entry)
        end
    end
    if poller then poller:SetScript("OnUpdate", nil) end
end

-- A tile's question: queued behind any question in flight. True while it is pending.
function AssetFamily.Request(fileid)
    fileid = FileID(fileid)
    if not fileid or AssetFamily.Get(fileid) ~= nil or unanswered[fileid]
        or not AssetFamily.Available() then return false end
    if current and current.fileid == fileid then current.tile = true; return true end
    local entry = queued[fileid]
    if entry then entry.tile = true; return true end
    Enqueue({ fileid = fileid, tile = true, waiters = {} })
    Pump()
    return true
end

-- A placement's question: asked at once, ahead of tile questions. callback(family) runs on a
-- later frame with 1, 2, false (neither) or nil (no answer within TIMEOUT). Returns a handle for
-- Drop, or nil when the DLL cannot answer. Unlike tiles, a placement asks again after a timeout.
function AssetFamily.Resolve(fileid, callback)
    fileid = FileID(fileid)
    if not fileid or type(callback) ~= "function" or not AssetFamily.Available() then return nil end
    if current then Poll() end   -- take an answer that has already arrived
    local entry
    if current and current.fileid == fileid then
        entry = current
        entry.deadline = math.max(entry.deadline, GetTime() + TIMEOUT)
    else
        entry = queued[fileid]
        if entry then Unqueue(entry) else entry = { fileid = fileid, waiters = {} } end
        if current and not Waiting(current) then
            -- The tile question this displaces is asked again next.
            local displaced = current
            current = nil
            Enqueue(displaced, true)
        end
        if current then Enqueue(entry, true) else Ask(entry) end
    end
    local waiter = { callback = callback, entry = entry }
    entry.waiters[#entry.waiters + 1] = waiter
    return waiter
end

-- The placement no longer wants its answer. A question nobody else needs is abandoned, freeing
-- the slot; the DLL may still answer it, but the next question uses a newer SEQ.
function AssetFamily.Drop(waiter)
    if type(waiter) ~= "table" or waiter.dropped then return end
    waiter.dropped = true
    local entry = waiter.entry
    if not entry or entry.tile or Waiting(entry) then return end
    if entry == current then
        current = nil
        Pump()
    elseif queued[entry.fileid] == entry then
        Unqueue(entry)
    end
end

if CreateFrame then poller = CreateFrame("Frame") end

EditMode.Cat.AssetFamily = AssetFamily
