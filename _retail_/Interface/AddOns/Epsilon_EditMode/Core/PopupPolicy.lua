-- The 9.2.7 dropdown handler has no per-menu outside-click option. Scope this
-- exception to our own menu owners; the shared list frames also host game UI.
local function walk(menu)
    -- The walk is bounded: a frame stand-in can name itself as its own parent.
    for _=1,64 do
        if not menu or menu == UIParent then return false end
        if menu.IsForbidden and menu:IsForbidden() then return false end
        local name = menu:GetName()
        -- Context menus follow ordinary outside-click dismissal. Tool-window
        -- dropdowns still stay available while the player moves the camera.
        if menu.egContextMenu or (name and name:match("^EpsilonEditModeCatalogue")) then return false end
        if name and name:match("^EpsilonEditMode") then return true end
        menu = menu:GetParent()
    end
    return false
end
-- This runs on every click for whatever menu is open, and another addon's menu need
-- not be a frame: MogIt's Libra dropdown is a plain table that inherits frame methods,
-- which throw when called on it. Anything that is not plainly ours is not ours.
local function owned(menu)
    if type(menu) ~= "table" then return false end
    local ok, result = pcall(walk, menu)
    return ok and result
end
local handleMouse = UIDropDownMenu_HandleGlobalMouseEvent
if type(handleMouse) == "function" then
    function UIDropDownMenu_HandleGlobalMouseEvent(button, event)
        if event == "GLOBAL_MOUSE_DOWN" and (button == "LeftButton" or button == "RightButton")
            and owned(UIDROPDOWNMENU_OPEN_MENU) then return end
        return handleMouse(button, event)
    end
end
-- Escape, item selection and opening/toggling another menu still use the game's
-- unchanged CloseDropDownMenus/ToggleDropDownMenu paths. No mouse input is eaten.
