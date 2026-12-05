local _, EditMode = ...

-- The selected object's display record follows the session's verified records.
function EditMode.CanRefreshSelectedObject(target)
    -- GetCurrentSpawn is cleared synchronously on deselect, before native has
    -- consumed CLROVR and published foreground zero. Never revive that selection.
    local selected = OPLastSelectedObjectData
    local full = EditMode.IsEditMode()
    return target.generation == EditMode.GetSelectionToken() and
        tostring(EditMode.GetCurrentSpawn()) == target.spawn and
        ((selected and tostring(selected[1]) == target.spawn) or (not selected and full)) and
        not EditMode.HasPendingAdoption() and
        (full or EditMode.LiteMode.IsSelectionActive(selected))
end

function EditMode.RefreshSelectedObject(op, record)
    local session = EditMode.Session
    local target = session.targets[EditMode.GetSelectionToken()]
    if not target and session.ManualSelectionHold then target = session:ManualSelectionHold() end
    local selected = OPLastSelectedObjectData
    if target and target.spawn == op.spawn and record.raw and
        ((selected and tostring(selected[1]) == op.spawn) or
            (op.external and EditMode.CanRefreshSelectedObject(target))) then
        OPLastSelectedObjectData = record.raw
    end
end
