local ADDON, Catalogue = ...
local Tour = {}
local Style = Catalogue.Cat.Style
local frame, ring, step, owner
Tour.STEPS = {
    { "all", "All", "All shows everything whose eye is open. A click on All brings you back." },
    { "spells", "Look at one group", "Click any row to look only at it: a category or one of your collections. Back to All, over the grid, returns." },
    { "weapon", "The eye", "Hide a category to leave it out of All. Hide a collection to leave its objects out of All and categories. Open any category or collection to browse it.", eye = true },
    { "tile", "Kept out at first", "Broken, Tiles, Planes and Watertiles start with closed eyes. Open any eye to change that." },
    { "collections", "Collections", "Drag a cell onto a collection to add it, or onto New collection to start one. A Patch tag marks a collection a patch added." },
    { "collections", "Folders in folders", "Drag a collection onto another to put it inside. Drop near a row's top or bottom to reorder. Right-click for rename, share, color and delete. Import previews a shared string." },
    { "search", "Search", "Search looks inside the row you are looking at. Counts beside other rows show where else there are matches." },
    { "filter", "Filter", "The funnel sorts by Name or Display ID, hides objects with multiple skins (they appear white), and its Expansion section shows only the expansions you tick." },
    { "resize", "Narrow or wide", "Drag this corner for more columns and rows. When narrow, the panel becomes a strip of icons: hover one for its row and eye." },
    -- The arrow hangs off the window's right edge, so this step's card sits clear of it.
    { "collapse", "Put it away", "This arrow tucks the Catalogue into a small tab. Drag the tab along any screen edge, and click it to bring the Catalogue back.", cardX = 44 },
}
function Tour.Close()
    step = nil
    if frame then frame:Hide() end
    if ring then ring:Hide() end
end
function Tour.Show(index)
    if not frame then return end
    step = math.max(1, math.min(#Tour.STEPS, index or 1))
    local item = Tour.STEPS[step]
    local Side, target = Catalogue.Cat.SidePanel, nil
    if item.eye then target = Side.ShowTourEye(item[1]) else Side.ShowTourEye(nil) end
    target = target or Side.GetTourTarget(item[1]) or owner
    ring:ClearAllPoints(); ring:SetPoint("TOPLEFT", target, "TOPLEFT", -2, 2); ring:SetPoint("BOTTOMRIGHT", target, "BOTTOMRIGHT", 2, -2); ring:Show()
    frame:ClearAllPoints(); frame:SetPoint("TOPLEFT", owner, "TOPRIGHT", item.cardX or 12, -36)
    frame.Title:SetText(item[2]); frame.Body:SetText(item[3]); frame.Count:SetText(step .. " / " .. #Tour.STEPS)
    frame.Back:SetEnabled(step > 1); frame.Next.Label:SetText(step == #Tour.STEPS and "Done" or "Next"); frame:Show()
end
function Tour.Create(panel)
    if frame then return end
    owner = panel
    -- The inspector's icon plate at the right of the header strip.
    local help = Style.IconButton(panel, "help", 19, "Catalogue tour",
        "A quick tour of All, groups, the eye, collections, search, filter, resizing and putting it away.")
    help:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -9, -6.5)
    help:SetScript("OnClick", function() Tour.Show(1) end)
    Tour.Button = help
    frame = CreateFrame("Frame", "EpsilonCatalogueWalkthrough", panel, "BackdropTemplate")
    frame:SetSize(264, 186); frame:SetFrameStrata("FULLSCREEN_DIALOG"); frame:SetFrameLevel(panel:GetFrameLevel()+40); frame:SetClampedToScreen(true); frame:EnableMouse(true)
    Style.Surface(frame,"popup")
    frame.Title = Style.Text(frame,14,"gold"); frame.Title:SetPoint("TOPLEFT", 12, -12)
    frame.Body = Style.Text(frame,11.5,"text")
    frame.Body:SetPoint("TOPLEFT", 12, -38); frame.Body:SetWidth(240); frame.Body:SetJustifyH("LEFT"); frame.Body:SetWordWrap(true)
    frame.Count = Style.Text(frame,12,"muted",true); frame.Count:SetPoint("BOTTOMLEFT", 12, 17)
    local function control(label, width, fn)
        local b = Style.Button(frame,label,width,fn); b:SetHeight(22); return b
    end
    frame.Back = control("Back", 54, function() Tour.Show(step - 1) end); frame.Back:SetPoint("BOTTOMRIGHT", -76, 12)
    frame.Next = control("Next", 54, function() if step == #Tour.STEPS then Tour.Close() else Tour.Show(step + 1) end end); frame.Next:SetPoint("BOTTOMRIGHT", -12, 12)
    Style.Close(frame,Tour.Close,true):SetPoint("TOPRIGHT",3,3)
    ring = CreateFrame("Frame", nil, panel, "BackdropTemplate"); ring:EnableMouse(false); ring:SetFrameStrata("FULLSCREEN_DIALOG")
    ring:SetBackdrop({ edgeFile = "Interface/Buttons/WHITE8X8", edgeSize = 2 }); ring:SetBackdropBorderColor(1, 0.82, 0, 1)
    frame:SetScript("OnHide", function() ring:Hide(); Catalogue.Cat.SidePanel.ShowTourEye(nil) end)
    if UISpecialFrames then table.insert(UISpecialFrames, "EpsilonCatalogueWalkthrough") end
    Style.CaptureEscape(frame)
    Tour.Close()
end
Catalogue.Cat.Walkthrough = Tour
Catalogue.Cat.On("PANEL_HIDDEN", Tour.Close)
