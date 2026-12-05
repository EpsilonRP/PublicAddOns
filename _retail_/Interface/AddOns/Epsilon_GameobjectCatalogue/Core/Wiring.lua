local ADDON, EditMode = ...
-- Catalogue wiring: the only file that knows every other module exists.
--
-- Four jobs, in the order they happen: bootstrap the SavedVariables schema at ADDON_LOADED,
-- compose the UI at login, route the module bus, and own the public catalogue slash verbs.
-- Production routes live here; the optional debug module adds timing subscribers only.
-- Every other module is a leaf that fires and is called.
--
-- Every peer is reached through EditMode.Cat at CALL time. TOC order therefore only has to guarantee
-- "Core.lua first"; a module that failed to load degrades its own routes to no-ops
-- instead of erroring inside somebody else's event.

local Wiring = {}

local function peer(name) return EditMode.Cat[name] end

-- Call peer.fn(...) if both exist. An absent module is not an error -- that consumer simply is
-- not participating. A module that THROWS is isolated per call: EditMode.Cat.Fire only protects the
-- listener, and every listener below drives several modules in sequence, so an unprotected
-- dispatch would let a broken Grid stop Panel from ever hearing the same event.
local function call(mod, fn, ...)
    local m = EditMode.Cat[mod]
    local f = m and m[fn]
    if type(f) ~= "function" then return nil end
    local ok, a, b, c = pcall(f, ...)
    if ok then return a, b, c end
    geterrorhandler()(a)
    return nil
end

-- Quiet sibling of call(): a state probe must never push a peer's failure into
-- the error frame -- the caller is asking a question, not driving the UI.
local function safe(mod, fn, ...)
    local m = EditMode.Cat[mod]
    local f = m and m[fn]
    if type(f) ~= "function" then return nil end
    local ok, a, b, c = pcall(f, ...)
    if not ok then return nil end
    return a, b, c
end

local function callSelectionFilter(fn, ...)
    local module = EditMode.SelectionFilter
    local method = module and module[fn]
    if type(method) ~= "function" then return nil end
    local ok, a = pcall(method, ...)
    if ok then return a end
    geterrorhandler()(a)
    return nil
end

local function allId()
    local T = peer("Taxonomy")
    return (T and T.ALL) or "ALL"
end

-- ========================================================================================
-- SavedVariables bootstrap (DESIGN 3.12)
--   Deep merge, never overwrite: an existing value always wins so a schema addition cannot
--   reset a user's favorites, overrides or window position. A value whose TYPE disagrees with
--   the default is the exception -- that is a corrupt/truncated SV write, and keeping it would
--   error later somewhere far from here (SetPoint with a string x, ipairs over a number).
-- ========================================================================================
local function defaults()
    return {
        panel     = { point = "LEFT", relPoint = "LEFT", x = 0, y = 150, drawerY = 0, collapsed = false },
        -- panel.collapsed is the whole-panel drawer. The file-tree pane is permanently present;
        -- its scope is not persisted because a login scan scoped to a folder would race its build.
        view      = {
            category      = allId(),   -- subcategory: absent == nil
            sort          = "NAME",
            treeExpanded  = {},        -- [path] = true; entries are cleared with nil, never false
        },
        activeWorkspace = "catalogue",
        workspaceSchema = 5,
        workspaces = {
            catalogue = { category = allId(), searchText = "", treeExpanded = {} },
            tiles = { category = "tile", searchText = "", treeExpanded = {} },
            misc = { category = "weapon", searchText = "", treeExpanded = {} },
            collections = {
                category = allId(), collectionId = nil, searchText = "", treeExpanded = {},
            },
        },
        filters   = { favoritesOnly = false, hiddenCollections = {}, hiddenMisc = {} },
        collections = {
            schema = 2, nextId = 1, nodes = {}, members = {}, excluded = {}, folders = {},
        },
        favorites = {},     -- [displayid] = true
        overrides = {},     -- [fileid]    = { cat, sub, broken }
        folderOverrides = {}, -- [canonical folder path] = { cat, sub }
        recent    = {},     -- { phase, guid, displayid, name, t }
    }
end

local function fill(dst, src)
    for k, v in pairs(src) do
        local cur = dst[k]
        if type(v) == "table" then
            if type(cur) ~= "table" then cur = {}; dst[k] = cur end
            fill(cur, v)
        elseif cur == nil or type(cur) ~= type(v) then
            dst[k] = v
        end
    end
end

function Wiring.Bootstrap()
    -- Saved variables belong to the catalogue, independently of either editor.
    local db = EditMode.InitializeSavedVariables and EditMode.InitializeSavedVariables() or EditMode.db
    if type(db) ~= "table" then db = {}; EditMode.db = db end
    local c = db.catalogue
    if type(c) ~= "table" then c = {}; db.catalogue = c end

    fill(c, defaults())
    c.workspaceSchema = 5
    local F = peer("Filters")
    local misc = F and F.MiscCategories and F.MiscCategories() or {}
    local hiddenByDefault = F and F.IsMiscHiddenByDefault or function() return true end
    for _, entry in ipairs(misc) do
        if type(c.filters.hiddenMisc[entry.id]) ~= "boolean" then
            c.filters.hiddenMisc[entry.id] = hiddenByDefault(entry.id)
        end
    end
    call("Collections", "Bootstrap", true)
    return c
end

-- ========================================================================================
-- Bus routing (DESIGN 1.4) -- emitter -> consumers, one subscription per event
-- ========================================================================================
-- The progress line is cleared on the first RESULTS_UPDATED after DATA_READY rather than on
-- DATA_READY itself: the scan is chunked, so clearing early would flash "No results" over a
-- freshly built index for the handful of frames the first search takes.
local progressActive = false
local lastProgress
local previewWaiting = false
local previewToken = 0
local blocklistRefreshPending = false
local assignmentRecountToken = 0

local function queueAssignmentRecount()
    assignmentRecountToken = assignmentRecountToken + 1
    local mine = assignmentRecountToken
    C_Timer.After(0.20, function()
        if mine == assignmentRecountToken then call("Folders", "RecountDerived", nil, true) end
    end)
end
local dataReadySerial = 0
local pendingListingGeneration
local activatedListingGeneration
local observedDataGeneration
local activationGeneration
local activationMembershipWait
local activationFolderWait
local activationNonce = 0

local function showProgress(done, total, label)
    progressActive = true
    lastProgress = { done, total, label }
    call("Panel", "SetProgress", done, total, label)
end

local function stopPreviewFeedback()
    previewToken = previewToken + 1
    previewWaiting = false
end

local function clearProgress(force)
    if not progressActive then return end
    -- A live build owns the line. Clearing under it hides the progress text, re-shows the header
    -- and re-anchors the ScrollBox (Panel.SetProgress(nil)) for exactly the one frame until the
    -- next chunk puts it all back -- a visible flicker on every mid-build search (the not-ready
    -- branch fires RESULTS_UPDATED), and a blanked line when the DATA_READY fallback timer below
    -- lands inside a catbuild started right after it. Data clears `building` before it fires
    -- DATA_READY, so the fallback still works for the case it exists for.
    if not force and (safe("Data", "IsBuilding") or activationGeneration
        or safe("Searcher", "IsScanning") or previewWaiting) then return end
    progressActive = false
    lastProgress = nil
    call("Panel", "SetProgress", nil, nil)
end

EditMode.Cat.On("DATA_PROGRESS", function(done, total, label)
    stopPreviewFeedback()
    showProgress(done, total, label)
end)

EditMode.Cat.On("SEARCH_PROGRESS", function(done, total)
    if progressActive and not safe("Data", "IsBuilding") then
        showProgress(done, total, "Finding objects\226\128\166")
    end
end)

EditMode.Cat.On("DATA_ERROR", function(reason)
    stopPreviewFeedback()
    clearProgress(true)
    call("Panel", "SetPreparationError", reason)
end)

local function listingGeneration()
    local generation = safe("Data", "GetGeneration")
    return generation ~= nil and ("data:" .. tostring(generation))
        or ("event:" .. tostring(dataReadySerial))
end

-- Sidebar totals share the listing's collection and restored-folder barriers.
-- Data readiness alone does not mean its membership or folder paths are usable.
function Wiring.IsListingReady()
    return safe("Data", "IsReady") and activatedListingGeneration == listingGeneration() or false
end

-- The native cache is the warm-start authority. Folder membership, folder nodes, and search
-- results are view products, so a hidden catalogue must not eagerly walk the full corpus merely
-- because DATA_READY fired during login. Activation is once per Data generation and re-entrant
-- safe: downstream events cannot start a duplicate set of walkers.
local function activationIsCurrent(generation, nonce)
    return nonce == activationNonce and observedDataGeneration == generation
        and safe("Data", "IsReady") and true or false
end

local function publishActivatedListing(generation, nonce)
    if not activationIsCurrent(generation, nonce) then return false end
    if activatedListingGeneration == generation then return true end
    activatedListingGeneration = generation
    pendingListingGeneration = nil
    activationGeneration = nil
    activationMembershipWait = nil
    activationFolderWait = nil
    -- The first native query of a session waits for the worker to build its search index.
    local indexing = safe("Data", "CanUseNativeSearch") and safe("Searcher", "IsNativeIndexReady") == false
    showProgress(0, 0, indexing and "Building search index\226\128\166" or "Finding objects\226\128\166")
    call("Searcher", "RunSearch", { allowNativeRecall = true })
    return true
end

local function finishListingActivation(generation, nonce)
    if not activationIsCurrent(generation, nonce) then return false end
    call("Folders", "EnsureBuilt")
    -- The startup folder-membership event is deliberately suppressed below. Recount here so a
    -- topology that was already built against the pre-membership revision still catches up; a
    -- cold builder coalesces this request into its own eventual snapshot.
    call("Folders", "RecountDerived")

    -- Collection membership has settled before this point, including hidden files.
    -- Root results need no folder paths, so they can appear while the shared scheduler
    -- finishes the tree. Restored folder scopes still require its publication fence.
    local F = peer("Folders")
    local query = safe("Searcher", "GetQuery")
    local rootScope = type(query) == "table" and (query.folder == nil or query.folder == "")
    if F and type(F.IsReady) == "function" and not safe("Folders", "IsReady") then
        if not rootScope then
            activationFolderWait = { generation = generation, nonce = nonce }
            return true
        end
    end
    return publishActivatedListing(generation, nonce)
end

local function nativeFolderTopologyReady()
    local D = peer("Data")
    if not (D and type(D.CanUseNativeFolderIndex) == "function"
        and safe("Data", "CanUseNativeFolderIndex")) then
        return false
    end
    local status = rawget(_G, "EpsilonEditMode_CatalogueCacheFolderStatus")
    if type(status) ~= "function" then return false end
    local ok, ready = pcall(status)
    return ok and tonumber(ready) == 1
end

local function queueHiddenFolderBuild(generation)
    if nativeFolderTopologyReady() then return end
    local function start()
        if observedDataGeneration ~= generation or not safe("Data", "IsReady") then return end
        if safe("Folders", "IsReady") or safe("Folders", "IsBuilding") then return end
        call("Folders", "EnsureBuilt")
    end
    if call("Data", "ScheduleWork", start) == true then return end
    C_Timer.After(0.03, start)
end

-- The native search index stays resident for the session once built (over 100 MiB), so it is
-- prepared after login only for a player who uses the Catalogue: it was left open at logout, or
-- was opened within WARM_RECENT_DAYS. Everyone else prepares it on Edit Mode entry or first open.
local WARM_RECENT_DAYS = 30
local WARM_LOGIN_DELAY = 5

local function usesCatalogue()
    local c = EditMode.db and EditMode.db.catalogue
    if type(c) ~= "table" then return false end
    if type(c.panel) == "table" and c.panel.open == true then return true end
    local last = tonumber(c.lastOpened)
    if not last or type(time) ~= "function" then return false end
    local age = time() - last
    return age >= 0 and age < WARM_RECENT_DAYS * 86400
end

local function queueLoginWarmup(generation)
    if not usesCatalogue() then return end
    C_Timer.After(WARM_LOGIN_DELAY, function()
        if observedDataGeneration ~= generation or not safe("Data", "IsReady") then return end
        -- A shown panel's own listing query builds the index.
        if safe("Panel", "IsShown") then return end
        call("Searcher", "PrepareNativeIndex")
    end)
end

local function activateListing()
    if not safe("Data", "IsReady") then return false end
    local generation = pendingListingGeneration or listingGeneration()
    if activatedListingGeneration == generation or activationGeneration == generation then
        return true
    end

    activationNonce = activationNonce + 1
    local nonce = activationNonce
    activationGeneration = generation
    showProgress(0, 0, "Preparing catalogue\226\128\166")
    activationMembershipWait = nil
    activationFolderWait = nil

    local completed = false
    local function membershipReady()
        if completed then return end
        completed = true
        if not activationIsCurrent(generation, nonce) then return end
        finishListingActivation(generation, nonce)
    end

    local hasFolderRules = safe("Collections", "HasFolderRules") and true or false
    local function beginMembership()
        if not activationIsCurrent(generation, nonce) then return end
        if not hasFolderRules then
            membershipReady()
            return
        end
        local C = peer("Collections")
        local rebuild = C and C.RebuildFolderMembership
        if type(rebuild) ~= "function" then membershipReady(); return end
        local ok, started = pcall(rebuild,
            { action = "data-ready", suppressViewRefresh = true }, membershipReady)
        if not ok then
            geterrorhandler()(started)
            if nonce == activationNonce then activationGeneration = nil end
            return
        end
        if started == false and not completed and nonce == activationNonce then
            activationGeneration = nil
        end
    end

    -- Resolve folder rules only after native topology exists. The direct subtree lookup is then
    -- O(matching subtree) instead of a Lua O(records * rules) pass, and a queued hidden builder
    -- cannot race activation with a second corpus walker.
    if hasFolderRules and not nativeFolderTopologyReady() then
        local wait = {
            generation = generation, nonce = nonce, start = beginMembership,
        }
        activationMembershipWait = wait
        if not safe("Folders", "IsReady") and not safe("Folders", "IsBuilding") then
            call("Folders", "EnsureBuilt")
        end
        -- EnsureBuilt may publish synchronously on a just-landed native sidecar. Its event handler
        -- consumes `wait`; otherwise retain the barrier until the cold builder publishes.
        if activationMembershipWait ~= wait then return true end
        if safe("Folders", "IsReady") or not safe("Folders", "IsBuilding") then
            activationMembershipWait = nil
            beginMembership()
        end
    else
        beginMembership()
    end
    return true
end

EditMode.Cat.On("DATA_READY", function()
    dataReadySerial = dataReadySerial + 1
    local generation = listingGeneration()
    if observedDataGeneration == generation then
        if not safe("Panel", "IsShown") then clearProgress() end
        return
    end
    activationNonce = activationNonce + 1
    activationGeneration = nil
    activationMembershipWait = nil
    activationFolderWait = nil
    observedDataGeneration = generation
    activatedListingGeneration = nil
    pendingListingGeneration = generation
    -- Every record index in the folder tree names a record that may no longer be there.
    call("Folders", "Invalidate")
    -- Strictly after Invalidate and before any later view activation: the tree has just lost
    -- dirOfRecord, so a click on a row left on screen would scope the grid to a subtree nothing
    -- can be filed under any more. Tree wipes its rows, says it is rebuilding, and drops the
    -- scope quietly; the deferred activation's RunSearch is the repaint.
    call("Tree", "OnDataInvalidated")
    if safe("Panel", "IsShown") then
        activateListing()
    else
        -- A native hit can become ready without a following search result. Do not leave a stale
        -- build line waiting for the RESULTS_UPDATED event that hidden warm-up now defers.
        clearProgress()
        -- A player waiting for the catalogue (Edit Mode entry or an open catalogue promotes Data
        -- to the foreground) prepares the index now; a regular Catalogue user shortly after.
        if safe("Data", "IsForeground") then
            call("Searcher", "PrepareNativeIndex")
        else
            queueLoginWarmup(generation)
        end
        -- A source-changing cold Data pass has no folder sidecar for the next /reload to bind.
        -- Build that topology gently in the background, while preserving the warm-hit rule above.
        queueHiddenFolderBuild(generation)
    end
    -- Clear abandoned feedback when no consumer is working. Active membership,
    -- folder, search and preview waits retain it regardless of their duration.
    C_Timer.After(1, clearProgress)
end)

local function startPreviewFeedback()
    local G = peer("Grid")
    if not (G and type(G.GetVisiblePreviewProgress) == "function")
        or not safe("Panel", "IsShown") or not safe("Data", "IsReady") then return false end
    stopPreviewFeedback()
    previewWaiting = true
    local mine, layoutRetries = previewToken, 0
    local function poll()
        if mine ~= previewToken then return end
        if not safe("Panel", "IsShown") or safe("Data", "IsBuilding") then
            stopPreviewFeedback(); clearProgress(); return
        end
        if safe("Searcher", "IsScanning") then
            stopPreviewFeedback()
            showProgress(0, 0, "Finding objects\226\128\166")
            return
        end
        local done, total = safe("Grid", "GetVisiblePreviewProgress")
        -- ScrollBox may lay out the provider on the following frame. Bound this
        -- layout-only retry; ordinary empty pages and absent APIs still settle.
        if not total or total == 0 then
            local results = safe("Searcher", "GetResults")
            local R = peer("QueryResults")
            local count = R and R.Count(results) or (type(results) == "table" and #results or 0)
            if count > 0 and layoutRetries < 10 then
                layoutRetries = layoutRetries + 1
                C_Timer.After(0.1, poll); return
            end
        elseif done < total then
            showProgress(done, total, "Loading previews\226\128\166")
            C_Timer.After(0.1, poll); return
        end
        previewWaiting = false
        clearProgress()
    end
    C_Timer.After(0, poll)
    return true
end

EditMode.Cat.On("RESULTS_UPDATED", function(results, generation)
    local waiting = progressActive
    stopPreviewFeedback()
    call("Grid", "SetResults", results, generation)
    call("Workspace", "OnResultsUpdated", generation)
    if not waiting or not startPreviewFeedback() then clearProgress() end
    call("Panel", "UpdateHeader", results)            -- array form: exact count, live query
    -- The tree pane needs nothing from here: its rows carry corpus counts under the category
    -- lens, which no search result can change, and the scope it advertises is its own.
end)

-- The folder tree is chunked like the index is, but its progress belongs to the PANE, not to the
-- panel's progress line: routing it to Panel.SetProgress made every login flash a second build
-- pass over a grid that was already populated. The main line stays the data build's alone.
EditMode.Cat.On("FOLDERS_PROGRESS", function(done, total)
    call("Tree", "SetBuildProgress", done, total)
end)

EditMode.Cat.On("FOLDERS_READY", function()
    -- No clearProgress: nothing here ever set the panel's progress line (see above), and the
    -- data build's own line is retired by the first RESULTS_UPDATED after it.
    call("Tree", "OnFoldersReady")                    -- hide the status text, flatten, heal scope
    local membershipWaiting = activationMembershipWait
    if membershipWaiting and activationIsCurrent(membershipWaiting.generation,
        membershipWaiting.nonce) then
        activationMembershipWait = nil
        membershipWaiting.start()
    end
    local waiting = activationFolderWait
    if waiting and safe("Folders", "IsReady") then
        publishActivatedListing(waiting.generation, waiting.nonce)
    end
    -- A block may be learned while the initial folder walk is still using its older snapshot.
    -- Force one off-side recount now that immutable paths exist; no tree rebuild is required.
    if blocklistRefreshPending then
        blocklistRefreshPending = false
        call("Folders", "RecountDerived", nil, true)
    end
end)

-- Derived collection/visibility counts are built against immutable folder paths and swapped
-- atomically.  Tree owns the scope heal and scroll-retained repaint once the matching generation
-- lands; no search is started here because the collection mutation already published one.
EditMode.Cat.On("FOLDERS_DERIVED_READY", function(revision, token)
    call("Tree", "OnFolderDerivedReady", revision, token)
end)

-- Categories now fires this AFTER mirroring Searcher.SetFocus (K4 fix), so the live query is
-- current here; feeding the header the event's own pair is kept as a harmless belt-and-suspenders
-- override (it also covers any future emitter that fires early).
EditMode.Cat.On("FOCUS_CHANGED", function(cat, sub)
    local q
    local S = peer("Searcher")
    if S and type(S.GetQuery) == "function" then
        local ok, r = pcall(S.GetQuery)
        if ok and type(r) == "table" then q = r end
    end
    q = q or {}
    q.cat, q.sub = cat, sub
    if q.text == nil then q.text = "" end             -- keeps Panel's query-vs-results test honest
    call("Panel", "UpdateHeader", q, nil)
    -- The lens changed: folder counts are per category, and a folder with nothing in the new one
    -- drops out of the pane entirely. Tree re-flattens with its scroll position retained.
    call("Tree", "OnFocusChanged")
end)

-- Workspace mirrors Searcher before firing this event, matching Categories' FOCUS_CHANGED
-- ordering.  Folder-derived counts already contain every collection lens, so selecting a group
-- only re-lenses the tree; it does not scan the 170k corpus again.
EditMode.Cat.On("COLLECTION_FOCUS_CHANGED", function(id)
    call("CollectionBar", "Refresh")
    call("Panel", "UpdateHeader")
    call("Tree", "OnFocusChanged")
end)

EditMode.Cat.On("MISC_VISIBILITY_CHANGED", function()
    local query = safe("Searcher", "GetQuery")
    if type(query) == "table" and query.workspace ~= "catalogue" then return end
    call("Grid", "PreserveScrollOnNextResults")
    call("Searcher", "RunSearch")
    -- Folder taxonomy counts already contain every category. Re-lens existing nodes using the
    -- updated visibility key instead of rescanning the corpus or replacing folder topology.
    call("Tree", "OnFocusChanged")
end)

-- The expansion filter hides models from every listing. While its index is still being
-- gathered, a filtered search shows an empty page with the sorting's progress on the panel's
-- loading bar; the finished index runs the search again. With the filter off, nothing waits.
local EXPANSION_LABEL = "Sorting objects by expansion\226\128\166"
local expansionWait = false
EditMode.Cat.On("EXPANSION_FILTER_CHANGED", function()
    expansionWait = false
    call("Grid", "PreserveScrollOnNextResults")
    call("Searcher", "RunSearch")
end)
-- The multi-skin filter (Skins.lua) needs no index: its table ships with the addon.
EditMode.Cat.On("SKIN_FILTER_CHANGED", function()
    call("Grid", "PreserveScrollOnNextResults")
    call("Searcher", "RunSearch")
end)
EditMode.Cat.On("EXPANSION_INDEX_WAIT", function(done, total)
    expansionWait = true
    stopPreviewFeedback()
    showProgress(done or 0, total or 0, EXPANSION_LABEL)
end)
EditMode.Cat.On("EXPANSION_INDEX_PROGRESS", function(done, total)
    if expansionWait then showProgress(done, total, EXPANSION_LABEL) end
end)
EditMode.Cat.On("EXPANSION_INDEX_READY", function()
    local waited = expansionWait
    expansionWait = false
    local E = EditMode.Cat.Expansions
    if not (waited or (E and E.IsActive())) then return end
    call("Grid", "PreserveScrollOnNextResults")
    call("Searcher", "RunSearch")
end)

-- Folder rules resolve asynchronously across the whole catalogue, but most of those mutations
-- cannot change the listing the user is currently looking at.  In an ordinary workspace only
-- membership inherited from a hidden collection (or one of its hidden ancestors) is a global
-- visibility change.  In Collections, the union root always changes; a selected collection
-- changes only when the edited collection is itself or one of its descendants.  Avoiding the
-- otherwise redundant search/provider swap is load-bearing for scroll retention: ScrollBox can
-- briefly recompute its range even when it is handed an identical result array.
local function folderMembershipAffectsActiveQuery(id)
    local q = safe("Searcher", "GetQuery")
    if type(q) ~= "table" then return true end

    local path = safe("Collections", "GetPath", id)
    if type(path) ~= "table" then return true end

    if q.mode == "collections" then
        if q.collectionId == nil or q.collectionId == "" then return true end
        for i = 1, #path do
            if path[i] == q.collectionId then return true end
        end
        return false
    end

    for i = 1, #path do
        if safe("Collections", "IsHidden", path[i]) then return true end
    end
    return false
end

EditMode.Cat.On("COLLECTIONS_CHANGED", function(reason, id, fileid, details)
    if reason == "color" then return end
    local healed = call("Workspace", "OnCollectionsChanged", reason, id, details)
    call("CollectionBar", "Refresh")

    -- Validated item edits and membership-neutral metadata changes, renames and creates included,
    -- carry a consecutive delta. Both consumers can patch their published snapshot or carry it
    -- through an in-flight scan. Events without one take the full rebuild paths below.
    if type(details) == "table" and details.beforeRevision ~= nil and details.revision ~= nil then
        local indices = fileid and safe("Data", "GetFileIndices", fileid) or nil
        if not call("Searcher", "RefreshCollectionChange", fileid, details, indices)
            and fileid ~= nil then
            call("Grid", "PreserveScrollOnNextResults")
            call("Searcher", "RunSearch")
        end
        if not call("Folders", "ApplyCollectionChange", fileid, details, indices) then
            call("Folders", "RecountDerived")
        end
        if details.membershipUnchanged then call("Panel", "UpdateHeader") end
        return
    end

    if reason == "folder-membership" then
        if type(details) == "table" and details.suppressViewRefresh then return end
        -- Every folder rule changes collection-derived Files counts, so the off-side recount is
        -- still required.  Only rescan/rebind the preview grid when this specific collection can
        -- affect the active query; the common Catalogue -> visible Collection assignment is
        -- results-neutral and must not twitch either scroll bar.
        if folderMembershipAffectsActiveQuery(id) then
            call("Grid", "PreserveScrollOnNextResults")
            call("Searcher", "RunSearch")
        end
        call("Folders", "RecountDerived")
        return
    end

    if fileid ~= nil or reason == "visibility"
        or reason == "structure" or reason == "bootstrap" then
        call("Grid", "PreserveScrollOnNextResults")
        call("Searcher", "RunSearch")
        call("Folders", "RecountDerived")
    elseif healed then
        call("Searcher", "RunSearch")
    end
end)

-- Single-FileDataID edits are synchronous. A bulk view publishes independently through
-- CLASSIFICATION_READY.
EditMode.Cat.On("CLASSIFICATION_READY", function()
    clearProgress()
    -- Object ordinals, name order, folder membership and navigation remain valid.
    call("Grid", "PreserveScrollOnNextResults")
    call("Searcher", "RunSearch")
    callSelectionFilter("RequestRebuild", "assignments")
    queueAssignmentRecount()
end)

EditMode.Cat.On("ASSIGNMENTS_CHANGED", function(fileid, kind, folderPath)
    if kind == "folder" then
        call("Grid", "PreserveScrollOnNextResults")
        call("Data", "Reclassify", nil, folderPath)
        -- Wait for CLASSIFICATION_READY. Classification changes do not invalidate folder membership.
        return
    end
    -- Reclassifying one object may remove it from the active results, but it must not turn that
    -- local curation action into navigation back to row one. Bulk rule rebuilds still behave as
    -- genuinely new listings and start at the top.
    local indices, classChanged, flagsChanged = call("Data", "Reclassify", fileid)
    if fileid ~= nil and indices == nil then
        call("Grid", "PreserveScrollOnNextResults")
        call("Searcher", "RunSearch")
        callSelectionFilter("RequestRebuild", "assignments")
        queueAssignmentRecount()
    elseif fileid ~= nil and classChanged then
        if call("Searcher", "RefreshFileID", fileid, indices) ~= true then
            call("Grid", "PreserveScrollOnNextResults")
            call("Searcher", "RunSearch")
        end
        if callSelectionFilter("RefreshFileID", fileid, indices) ~= true then
            callSelectionFilter("RequestRebuild", "assignments")
        end
        queueAssignmentRecount()
    elseif fileid ~= nil and flagsChanged then
        -- Preview/broken flag-only edits can rebind visible cells without changing the listing,
        -- picker policy, or folder taxonomy counters.
        call("Grid", "Refresh")
    elseif fileid == nil then
        call("Searcher", "RunSearch")
    end
end)

-- The blocklist changes live. Search can switch immediately;
-- the immutable folder paths stay valid while their derived category counters are republished
-- off-side against the same Collections revision.
EditMode.Cat.On("BLOCKLIST_CHANGED", function()
    call("Grid", "PreserveScrollOnNextResults")
    call("Searcher", "RunSearch")
    if call("Folders", "RecountDerived", nil, true) ~= true then
        blocklistRefreshPending = true
    end
end)

-- The DLL proved a typeless file's type, so its tiles can leave the icon for a preview. Answers
-- arrive one per frame at most; rebind the visible cells once per frame (loaded scenes are kept).
local assetFamilyRefreshPending = false
EditMode.Cat.On("ASSET_FAMILY_RESOLVED", function(_, family)
    if (family ~= 1 and family ~= 2) or assetFamilyRefreshPending then return end
    assetFamilyRefreshPending = true
    C_Timer.After(0, function()
        assetFamilyRefreshPending = false
        call("Grid", "Refresh")
    end)
end)

EditMode.Cat.On("SPAWN_SENT", function(idx)
    call("Grid", "FlashRecord", idx, "pending")
    call("Panel", "SpawnFeedback", "SENT")
end)

EditMode.Cat.On("FAVORITES_CHANGED", function()
    local q = safe("Searcher", "GetQuery") or {}
    local affectsResults = q.favoritesOnly
        or (q.cat == allId() and q.mode ~= "collections" and safe("Filters", "IsFavoritesHidden"))
    if affectsResults then
        call("Grid", "PreserveScrollOnNextResults")
        call("Searcher", "RunSearch")
    else
        call("Grid", "Refresh")
    end
end)

EditMode.Cat.On("SPAWN_CONFIRMED", function(idx)
    call("Grid", "FlashRecord", idx, "success")       -- the flash clears the pending state itself
end)

EditMode.Cat.On("SPAWN_UNCONFIRMED", function(idx)
    call("Grid", "FlashRecord", idx, "clear")         -- no error styling: it probably worked
    call("Panel", "SpawnFeedback", "UNCONFIRMED")
end)

EditMode.Cat.On("SPAWN_FAILED", function(idx, msg)
    call("Grid", "FlashRecord", idx, "fail")
    call("Panel", "SpawnFeedback", "FAILED", msg)
end)

-- Scenes were released on hide, so the visible cells must be re-bound at the same generation
-- (retain-position path) -- without this every edit-mode entry shows empty 80x80 holes until
-- the user scrolls a full page.
EditMode.Cat.On("PANEL_SHOWN", function()
    if progressActive and lastProgress then
        call("Panel", "SetProgress", lastProgress[1], lastProgress[2], lastProgress[3])
    elseif not safe("Data", "IsReady") then
        showProgress(0, 0, "Loading catalogue\226\128\166")
    end
    call("Grid", "SetCatalogueVisible", true)
    local saved = EditMode.db and EditMode.db.catalogue
    if type(saved) == "table" and type(time) == "function" then saved.lastOpened = time() end
    -- A visible Catalogue means the player is waiting for it. Promote every in-flight warm-up
    -- pass (Data plus its shared search/folder consumers) to the zero-delay, larger-slice path.
    call("Data", "SetForeground", true)
    activateListing()
    -- The first listing query builds the native search index. While activation still waits for
    -- collection membership or folders, prepare the index alongside that wait. Searcher refuses
    -- while a listing scan owns the worker, and sidebar counts start only after this event.
    if safe("Data", "IsReady") and activatedListingGeneration ~= listingGeneration() then
        call("Searcher", "PrepareNativeIndex")
    end
    local G = peer("Grid")
    if not G then return end
    if type(G.Rebind) == "function" then
        G.Rebind()
    elseif type(G.SetResults) == "function" then
        local S = peer("Searcher")
        local r = (S and S.GetResults and S.GetResults()) or {}
        local g = (S and S.GetGeneration and S.GetGeneration()) or nil
        G.SetResults(r, g)
    end
    if not progressActive and not safe("Searcher", "IsScanning") then startPreviewFeedback() end
end)

EditMode.Cat.On("PANEL_HIDDEN", function()
    stopPreviewFeedback()
    clearProgress()
    call("Grid", "SetCatalogueVisible", false)
    -- Collapsing the Catalogue while Edit Mode itself remains active must not demote a build the
    -- player explicitly entered Edit Mode to use. Outside Edit Mode, a manually closed Catalogue
    -- returns unfinished work to the gentle login cadence.
    if EPSILON_EDIT_MODE_EDITMODE ~= 1 then call("Data", "SetForeground", false) end
    call("Cell", "ReleaseAllScenes")
    call("Cell", "CloseMenu")                         -- a cell menu would outlive its cell
end)

-- ========================================================================================
-- Composition
-- ========================================================================================
-- Each step is isolated: a module that blows up during construction must not take the rest of
-- the panel down with it (the login registry's own pcall would abort the whole sequence).
local function step(label, fn)
    local ok, err = pcall(fn)
    if ok then return true end
    geterrorhandler()(err)
    return false
end

-- Categories.Create restores the persisted focus with fromSearch set, which deliberately does
-- NOT call back into Searcher -- pushing the saved view into the query is this file's job.
local function restoreView()
    -- First, and outside the Searcher guard below: the pane's expansion map is not a query and
    -- must be restored even on a session where Searcher failed to load.
    call("Tree", "ApplyPersisted")

    local S = peer("Searcher")
    local c = EditMode.db and EditMode.db.catalogue
    if not (S and c) then return end
    local v = c.view or {}
    local f = c.filters or {}

    if S.SetSort then S.SetSort(v.sort) end
    if S.SetFavoritesOnly then S.SetFavoritesOnly(f.favoritesOnly and true or false) end

    local W = peer("Workspace")
    if W and type(W.ApplyInitial) == "function" then
        W.ApplyInitial()
        return
    end

    -- Prefer the rail's healed pair: it has already rejected ids that no longer exist.
    local cat, sub = v.category, v.subcategory
    local C = peer("Categories")
    if C and type(C.GetFocus) == "function" then
        local a, b = C.GetFocus()
        if a then cat, sub = a, b end
    end
    if S.SetFocus then S.SetFocus(cat or allId(), sub) end
end

EditMode.RegisterLoginCallback(function()
    Wiring.Bootstrap()

    local panel
    step("Panel.Create", function()
        local P = peer("Panel")
        if P and P.Create then panel = P.Create() end
    end)
    -- Direct peer access here, not call(): step() owns the pcall so a construction failure is
    -- recorded against its own label for catdebug.
    if panel then
        step("Workspace.Create", function()
            local W = peer("Workspace")
            if W and W.Create then W.Create(panel) end
        end)
        step("Categories.Create", function()
            local C = peer("Categories")
            if C and C.Create then C.Create(panel) end
        end)
        step("CollectionBar.Create", function()
            local B = peer("CollectionBar")
            if B and B.Create then B.Create(panel) end
        end)
        step("Filters.Create", function()
            local F = peer("Filters")
            if F and F.Create then F.Create(panel) end
        end)
        -- After Filters, before Grid.Init, per the composition contract. The pane is a direct
        -- panel child and never touches the container Grid latches at Init, so the only hard
        -- requirement is that Panel.Create has already published the frame and its METRICS;
        -- building it here makes the persistent pane available before the grid is initialized.
        step("Tree.Create", function()
            local T = peer("Tree")
            if T and T.Create then T.Create(panel) end
        end)
        step("SidePanel.Create", function()
            local S = peer("SidePanel"); if S and S.Create then S.Create(panel) end
            local T = peer("Walkthrough"); if T and T.Create then T.Create(panel) end
        end)
        step("Grid.Init", function()
            local G = peer("Grid")
            if G and G.Init then G.Init(panel.OptionsContainer) end
        end)
    end
    step("restoreView", restoreView)

    -- The native worker prepares objects before login; this binds them once the Catalogue wakes.
    call("Data", "EnsureBuilt")

    -- Restore an active catalogue as the drawer after the view and controls are ready. With the
    -- full editor, a Catalogue that Edit Mode opened (every show saves it open) stays closed after a
    -- reload: only the editor's Catalogue switch keeps it open outside Edit Mode, and then it comes
    -- back as it was instead of folded into its tab.
    local c = EditMode.db and EditMode.db.catalogue
    local editor = EditMode.GetEditor and EditMode.GetEditor()
    local full = editor ~= nil
    -- Under DirectX 12 it stays closed (GraphicsApi.lua), and comes back on the next DirectX 11 login.
    local directX12 = type(EditMode.RunsDirectX12) == "function" and EditMode.RunsDirectX12()
    if panel and c and c.panel and c.panel.open == true and not directX12 then
        if not full then
            c.panel.collapsed = true
            call("Panel", "ShowForEditMode")
        elseif type(editor.CatalogueOutside) == "function" and editor.CatalogueOutside() then
            call("Panel", "ShowForEditMode")
        end
    end
end)

-- Full editor enter/exit behavior belongs to its optional editor adapter.

-- ========================================================================================
-- Slash verbs (EditMode.slash[verb](rest))
-- ========================================================================================
-- Developer diagnostics remain in chat: unlike transient user feedback, these dumps are often
-- multi-line and need to remain readable and copyable. The sentinel survives Edit Mode's
-- resolve-window AddMessage swallow.
local function Report(lines)
    local cf = DEFAULT_CHAT_FRAME
    for i = 1, #lines do
        local s = EditMode.CHAT_SENTINEL .. " " .. lines[i]
        if cf and cf.AddMessage then cf:AddMessage(s) else print(s) end
    end
end

EditMode.slash.cat = function()
    call("Panel", "Toggle")
end
EditMode.slash.catalogue = EditMode.slash.cat

EditMode.slash.catbuild = function()
    local D = peer("Data")
    if not (D and D.ForceRebuild) then return Report({ "catbuild: Data module unavailable" }) end
    -- Orphan any in-flight chunked scan BEFORE the index is torn down. ForceRebuild synchronously
    -- swaps in empty arrays, but a scan already walking the corpus only tests its own generation
    -- token: its surviving chunks would read the wiped index and commit an array mixing real
    -- pre-rebuild matches with indices that now resolve to nothing, and the grid would render
    -- those dead cells under the progress line for the whole multi-second rebuild. CancelScan is
    -- the one way to retire a scan without starting another; DATA_READY's RunSearch is the repaint.
    safe("Searcher", "CancelScan")
    call("Data", "ForceRebuild")
end

local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:SetScript("OnEvent", function(self, _, name)
    if name ~= ADDON then return end
    self:UnregisterEvent("ADDON_LOADED")
    Wiring.Bootstrap()                  -- before PLAYER_LOGIN: every module sees a full schema
    -- The objects are bound once the Catalogue wakes (the login callback above), not at load.
end)

EditMode.Cat.Wiring = Wiring
