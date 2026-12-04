local _, EditMode = ...

-- Both hosts retire native generations and display bounded manual-edit holds.
-- Identity resolution and multi-selection remain owned by their existing hosts.
EditMode.SelectionLifecycle = {}
function EditMode.SelectionLifecycle.New(publish)
    local self = {}
    local released, held, kept = nil, false, nil

    function EditMode.IsReleasingSelection()
        return released ~= nil and EditMode.ContextMatches(released.context)
    end

    function self:Reset()
        released, held = nil, false
        EditMode.liteSuspendedSelection = nil
        publish(nil, 0)
    end

    function self:Drop()
        kept = nil
        local generation = EditMode.GetSelectionToken()
        released = generation > 0 and {generation=generation, context=EditMode.GetOperationContext()} or nil
        held = false
        EditMode.liteSuspendedSelection = nil
        if EditMode.Session and EditMode.Session.ReleaseManualSelectionHold then
            EditMode.Session:ReleaseManualSelectionHold()
        end
        publish(nil)
        OPLastSelectedObjectData = nil
        -- New server data must not pin the generation awaiting native retirement.
        EPSILON_EDIT_MODE_ACTIVE, EPSILON_EDIT_MODE_RESOLVING = 0, 0
    end

    function self:Foreground(target, generation)
        if target and target.interrupted then target=nil end
        generation = target and target.generation or generation or EditMode.GetSelectionToken()
        local retiring = released
        if retiring then
            if generation == retiring.generation then target = nil
            else released = nil end
        end
        local manual = generation == 0 and EditMode.Session.ManualSelectionHold
            and EditMode.Session:ManualSelectionHold()
        held = manual and true or false
        local visible = target or manual
        publish(visible, visible and visible.generation or generation)

        local suspended = EditMode.liteSuspendedSelection
        if suspended and not EditMode.ContextMatches(suspended.context) then
            suspended = nil
            EditMode.liteSuspendedSelection = nil
        end
        if generation == 0 then
            -- Drop already cleared the old record. Preserve anything received
            -- afterward when that generation's retirement is acknowledged.
            if not suspended and not manual and not retiring and not (kept and kept.restored) then
                OPLastSelectedObjectData = nil
            end
        elseif suspended and generation ~= suspended.generation then
            EditMode.liteSuspendedSelection = nil
        end
        return target, generation
    end

    -- Closing Edit Mode with Keep gizmos and keys selects the object chosen outside it again. The
    -- runtime also clears its selection when it sees the close, and Lua takes that clear for a
    -- deselect and drops the record, so the record goes back once that clear has arrived.
    -- Only the close's own clear does this: a newer selection, a deselect, a second clear or a
    -- context change ends it, and a record the runtime has not selected within three seconds
    -- is cleared.
    function self:KeepAfterClose(raw)
        local session = EditMode.Session
        kept = raw and session and {raw=raw, context=EditMode.GetOperationContext(), world=session.world,
            generation=EditMode.GetSelectionToken(), sequence=session.interruptionSequence,
            expires=GetTime() + 3} or nil
        if kept and OPLastSelectedObjectData == nil then OPLastSelectedObjectData = raw end
    end

    local function restoreKept()
        local token = EditMode.GetSelectionToken()
        if GetTime() > kept.expires and kept.restored and token == 0 and OPLastSelectedObjectData == kept.raw then
            -- The runtime never selected it (deleted in Edit Mode, or no longer loaded), so the
            -- dial does not keep naming an object that has no gizmo.
            OPLastSelectedObjectData, kept = nil, nil
        elseif not EditMode.ContextMatches(kept.context) or EditMode.Session.world ~= kept.world
            or GetTime() > kept.expires
            or (token ~= 0 and token ~= kept.generation) or EditMode.GetCurrentSpawn() ~= nil then
            kept = nil
        elseif token == 0 and not released and EditMode.Session.interruptionSequence ~= kept.sequence then
            if kept.restored then
                -- A later clear is a deselect of its own.
                kept = nil
            else
                kept.restored, kept.sequence = true, EditMode.Session.interruptionSequence
                if OPLastSelectedObjectData == nil then OPLastSelectedObjectData = kept.raw end
            end
        end
    end

    function self:Poll()
        -- A generation can be published and retired between two Session polls.
        if released and EditMode.GetSelectionToken() ~= released.generation then released = nil end
        if kept then restoreKept() end
        if held and EditMode.Session.foreground == 0 and not EditMode.Session:ManualSelectionHold() then
            held = false
            OPLastSelectedObjectData = nil
            publish(nil, 0)
        end
    end
    return self
end
