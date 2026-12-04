local _, EditMode = ...
local Menu = {}
EditMode.Menu = Menu
local Actions = EditMode.LiteActions

function Menu.Run(action)
    if action == "world" then
        if EditMode.ToggleEditMode then EditMode.ToggleEditMode(); return true end
        return false
    end
    if action == "options" then
        if EditMode.slash.options then EditMode.slash.options(""); return true end
        return false
    end
    if not EditMode.LiteMode.IsToolsActive() or InCombatLockdown() then return false end
    if action == "copy" then return EditMode.CopySelection() end
    if action == "paste" then return EditMode.PasteClipboard() end
    if action ~= "customize" then return false end
    -- A multi-selection edits every member's appearance together.
    if EditMode.MultiSelection and EditMode.MultiSelection.Count() > 1 and EditMode.DockCustomize then
        if EditMode.DockCustomize.OpenSelection() then return true end
        EditMode.Feedback.Info("Wait for every selected object to load and finish its edits, then try again.")
        return false
    end
    local target = Actions.Target()
    if not target or target.isGroup then
        EditMode.Feedback.Info("Select one gameobject to customize it.")
        return false
    end
    return Actions.Run(function()
        if EditMode.ShowCustomization then EditMode.ShowCustomization() end
    end, true)
end

-- The dock and inspector own the presentation; this module only routes actions.
EditMode.slash.copy = EditMode.CopySelection
EditMode.slash.paste = EditMode.PasteClipboard
