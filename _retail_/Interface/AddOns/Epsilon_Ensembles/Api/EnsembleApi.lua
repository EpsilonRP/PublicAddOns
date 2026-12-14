-- ===========================================================================
--  Api/EnsembleApi.lua — side-effect boundary to C_Ensemble + forge
--
--  Wraps the Ensemble class with retrying helpers (Query, RequestList)
--  and the save+forge flow. UI layers call these; they return data via
--  callbacks.
-- ===========================================================================

local _, EpsilonEnsembles = ...

local Ensemble = EpsilonLib.Classes.Ensemble

local Api = {}
EpsilonEnsembles.Api = EpsilonEnsembles.Api or {}
EpsilonEnsembles.Api.EnsembleApi = Api

--------------------------------------------------------------------------
-- Query an ensemble via the API. C_Ensemble.Query returns nil when the
-- ensemble has to be fetched from the server (or is unauthorized), so a nil
-- result is followed by a re-query after a delay. Re-queries are limited;
-- dropped with onResult(nil) when the result keeps being nil.
-- @param ensembleId number
-- @param onResult function(ensembleClass|nil)  nil when dropped
--------------------------------------------------------------------------
local QUERY_ENSEMBLE_MAX_RETRIES = 2
local QUERY_ENSEMBLE_RETRY_DELAY = 2  -- seconds between attempts

function Api.QueryEnsemble(ensembleId, onResult)
    local retries = 0
    local function attempt()
        local ens = Ensemble.Query(ensembleId)
        if ens then
            if onResult then onResult(ens) end
            return
        end
        if retries >= QUERY_ENSEMBLE_MAX_RETRIES then
            if onResult then onResult(nil) end
            return
        end
        retries = retries + 1
        C_Timer.After(QUERY_ENSEMBLE_RETRY_DELAY, attempt)
    end
    attempt()
end

--------------------------------------------------------------------------
-- Poll GetListIds until the list changes (RequestList triggers a server
-- refresh). Returns the id array via callback, plus a changed flag so the
-- caller can tell a real server answer from a timeout (the ids are then the
-- stale pre-request snapshot and must not be used to prune saved data).
-- @param onResult function(ids number[], changed boolean)
-- @param timeout? number  seconds (default 5)
--------------------------------------------------------------------------
-- Formats an id array for debug output: {1, 5, 9} -> "1, 5, 9"; {} -> "<empty>".
local function idList(ids)
    if not ids then return "<nil>" end
    if #ids == 0 then return "<empty>" end
    return table.concat(ids, ", ")
end

function Api.RefreshList(onResult, timeout)
    timeout = timeout or 5
    local before = Ensemble.GetListIds()
    Ensemble.RequestList()
    local deadline = GetTime() + timeout
    local function poll()
        local now = Ensemble.GetListIds()
        -- Compare length + contents; server does a full replace on refresh.
        local changed = false
        if #now ~= #before then
            changed = true
        else
            for i, id in ipairs(now) do
                if id ~= before[i] then changed = true break end
            end
        end
        if changed or GetTime() >= deadline then
            if changed then
            else
                -- Can mean both: server replied with an identical full-replace
                -- list, or no reply within the timeout.
            end
            if onResult then onResult(now, changed) end
            return
        end
        C_Timer.After(0.25, poll)
    end
    poll()
end

--------------------------------------------------------------------------
-- Search public ensembles via the ".lookup ensemble <term>" chat command
-- (EpsiLib AddonCommands, same channel as the item lookup). Reply lines:
--   "1 - [My cool Ensemble] (item 14000010)"
-- plus a footer line, which is skipped. First page only (no pagination).
-- @param term string  search term (trimmed)
-- @param onResult function(entries)  entries = { { id, name, itemId } }
--------------------------------------------------------------------------
local function parseEnsembleLookupLine(line)
    line = line:gsub("|cff%x%x%x%x%x%x", ""):gsub("|r", "")
    -- Skip the footer ("You have reached the end of your lookup.")
    if line:find("end of your lookup", 1, true) then
        return nil
    end
    -- Result lines: "1 - [My cool Ensemble] (item 14000010)". The (item N)
    -- suffix is optional so entries without it still list.
    local id, name = line:match("^%s*(%d+)%s*-%s*%[(.+)%]")
    if not id then return nil end
    local itemMatch = line:match("%(item%s*(%d+)%)")
    return tonumber(id), name, itemMatch and tonumber(itemMatch) or nil
end

function Api.LookupEnsembles(term, onResult)
    local registration = EpsilonLib and EpsilonLib.AddonCommands
        and EpsilonLib.AddonCommands.Get("EpsilonEnsembles")
    if not registration or not registration.SendAddonCommand then
        if onResult then onResult({}) end
        return
    end
    registration.SendAddonCommand("lookup ensemble " .. term, function(success, replies)
        local entries = {}
        if success and replies then
            for _, line in ipairs(replies) do
                local id, name, itemId = parseEnsembleLookupLine(line)
                if id then
                    entries[#entries + 1] = { id = id, name = name, itemId = itemId }
                end
            end
        end
        if onResult then onResult(entries) end
    end)
end

--------------------------------------------------------------------------
-- Save an ensemble. The server forges the carrier item on save for new
-- ensembles (name/icon/inventoryType); no client-side pre-forge step.
-- @param ensemble EnsembleClass
-- @param onComplete function(ensembleClass)  after save + list refresh
-- @param onError    function(msg)
-- @param name string  ensemble name
-- @param icon number  carrier item icon fileID
-- @param inventoryType? number  carrier item inventory type (default 2, necklace)
--------------------------------------------------------------------------
function Api.SaveEnsemble(ensemble, onComplete, onError, name, icon, inventoryType)
    ensemble:Save(name, icon or 0, inventoryType or 2)
    if ensemble.data.ensembleId == 0 then
        -- New ensemble: the server assigns a new ensembleId asynchronously.
        -- Refresh the list to discover it, then store + callback.
        Api.RefreshList(function(ids)
            -- Find the id we don't have stored yet. New ensemble ids are
            -- monotonically increasing, so the MAX unseen id is the one we
            -- just saved — robust even when this character owns other
            -- ensembles that are not yet stored locally.
            local newId = nil
            for _, id in ipairs(ids) do
                if not EpsilonEnsembles.GetStored(id) and (not newId or id > newId) then
                    newId = id
                end
            end
            if newId then
                Api.QueryEnsemble(newId, function(queried)
                    -- The save result caches a metadata-only stub (name,
                    -- itemId, isPublic — no components, C_Ensemble-API.md),
                    -- and Query answers from that cache without a server
                    -- fetch. The pre-save table is the only copy holding the
                    -- components, so merge the stub's server metadata into
                    -- it instead of storing the empty stub.
                    local data = ensemble.data
                    data.ensembleId = newId
                    if queried then
                        data.itemId    = queried.data.itemId
                        data.isPublic  = queried.data.isPublic
                        data.ownerGuid = queried.data.ownerGuid
                    end
                    -- The carrier item is usually not item-cached yet right
                    -- after creation (so icon/name would read empty from the
                    -- item); the server forged it with the user's values, so
                    -- mirror those.
                    if name and name ~= "" then
                        data.name = name
                    end
                    if icon and icon ~= 0 then
                        data.icon = icon
                    end
                    if inventoryType and inventoryType ~= 0 then
                        data.inventoryType = inventoryType
                    end
                    EpsilonEnsembles.Store(data)
                    if onComplete then onComplete(ensemble) end
                end)
            else
                if onComplete then onComplete(ensemble) end
            end
        end)
    else
        -- Update path: the server applies name/icon/inventoryType to the
        -- carrier item in place, but the save result carries no components
        -- and no icon. Mirror the user's values into the local data so the
        -- stored snapshot (and thus the ensemble list) reflects the save.
        -- Server semantics: empty name / zero iconId / zero inventoryType
        -- each mean "no change", mirrored here.
        if name and name ~= "" then
            ensemble.data.name = name
        end
        if icon then
            ensemble.data.icon = icon
        end
        if inventoryType and inventoryType ~= 0 then
            ensemble.data.inventoryType = inventoryType
        end
        EpsilonEnsembles.Store(ensemble.data)
        if onComplete then onComplete(ensemble) end
    end
end

--------------------------------------------------------------------------
-- Delete an ensemble server-side and reconcile local state:
--   1. C_Ensemble.Delete(ensembleId) (fire-and-forget, like Save)
--   2. drop the local DB snapshot
--   3. refresh the owned-ensemble list; the server's full-replace answer
--      removes the id, and RefreshEnsemblesList re-renders from the DB
-- @param ensembleId number
-- @param onDone function()?  after the list refresh settled
--------------------------------------------------------------------------
function Api.DeleteEnsemble(ensembleId, onDone)
    Ensemble.Delete(ensembleId)
    EpsilonEnsembles.DB[ensembleId] = nil
    -- Re-render immediately so the entry vanishes from the list right away;
    -- the server reconcile below only confirms it.
    EpsilonEnsembles:RefreshEnsemblesList()
    Api.RefreshList(function()
        EpsilonEnsembles:RefreshFromServer()
        if onDone then onDone() end
    end)
end

--------------------------------------------------------------------------
-- Model entries of a display. C_Ensemble.AddItem's modelIndex picks one of
-- the display's raw model entries, while GetItemDisplayInfoIDs' slotCount
-- only counts the entries that hold a model. Most displays fill entry 0
-- first, but some leave it empty and keep their only model in entry 1:
-- the Oribos collars and other collection cowls and belts, backpacks and
-- back pieces. Asking for entries 0 .. slotCount - 1 then hit the empty
-- entry and added nothing, whatever attach point was picked. AddItem skips
-- an empty or out-of-range entry without an error, so these helpers try
-- the entries in order and check whether a piece was added.
--------------------------------------------------------------------------
-- Extra entries tried past slotCount. Two-entry displays need at most one;
-- the rest is room for displays with more entries. A try that finds no
-- model changes nothing.
local MAX_EMPTY_MODEL_ENTRIES = 4

local function modelPieceCount(ens)
    return #(ens.data and ens.data.modelComponents or {})
end

-- The most model pieces an ensemble holds when ens is that full, nil while
-- there is room (and with an EpsilonLib that cannot tell). A full ensemble
-- takes no further model, silently, so the windows tell the player.
function Api.GetReachedPieceLimit(ens)
    local max = Ensemble.GetMaxModelPieces and Ensemble.GetMaxModelPieces()
    if max and modelPieceCount(ens) >= max then
        return max
    end
    return nil
end

-- Add all of a display's model pieces (slotCount of them), trying raw
-- entries from 0 up. pointForEntry(index) returns the attach point for raw
-- entry index (shoulder pairs mirror after entry 0).
-- @param ens EnsembleClass
-- @param displayId number
-- @param slotCount number  from GetItemDisplayInfoIDs
-- @param pointForEntry function(index) -> attach point
function Api.AddModelEntries(ens, displayId, slotCount, pointForEntry)
    local added, index = 0, 0
    local before = modelPieceCount(ens)
    while added < slotCount and index < slotCount + MAX_EMPTY_MODEL_ENTRIES do
        ens:AddItem(displayId, pointForEntry(index), index)
        local after = modelPieceCount(ens)
        if after > before then
            added = added + 1
        end
        before = after
        index = index + 1
    end
end

-- Add one model piece of a display at attachPoint: tries raw entry
-- firstIndex, then the entries after it, and stops at the first that adds
-- a piece. AddItem replaces ens.data with the server's state, so an import
-- whose ens still holds the payload passes the scratch's real piece count
-- as piecesBefore.
-- @return number|nil, number  the raw entry that added the piece (nil when
--                             none did), and the piece count after the tries
function Api.AddModelPiece(ens, displayId, attachPoint, firstIndex, piecesBefore)
    local before = piecesBefore or modelPieceCount(ens)
    for index = firstIndex, firstIndex + MAX_EMPTY_MODEL_ENTRIES do
        ens:AddItem(displayId, attachPoint, index)
        local after = modelPieceCount(ens)
        if after > before then
            return index, after
        end
        before = after
    end
    return nil, before
end

--------------------------------------------------------------------------
-- Export a stored ensemble to a printable string (full snapshot).
-- @param ensembleData EnsembleData
-- @return string
--------------------------------------------------------------------------
function Api.Export(ensembleData)
    return EpsilonEnsembles.Core.ImportExport.Export(ensembleData)
end

--------------------------------------------------------------------------
-- Import a payload string into an ensemble data table. Does NOT save —
-- the caller loads it into a CreateWindow for editing.
-- @param payload string
-- @return EnsembleData|nil, string|nil  data, error
--------------------------------------------------------------------------
function Api.Import(payload)
    return EpsilonEnsembles.Core.ImportExport.Import(payload)
end
