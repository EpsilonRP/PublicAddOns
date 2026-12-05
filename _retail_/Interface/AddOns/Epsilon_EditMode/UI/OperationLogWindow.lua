local _, EditMode = ...
local Log, Skin = EditMode.OperationLog, EditMode.DockSkin
local window
local DEFAULT_WIDTH, DEFAULT_HEIGHT, MIN_WIDTH, MIN_HEIGHT = 640, 320, 360, 180
local colors = { info = { .86, .84, .8 }, success = { .45, .9, .55 }, warning = { 1, .8, .3 }, error = { 1, .4, .4 } }

local function Number(value, fallback)
    value = tonumber(value)
    if not value or value ~= value or value == math.huge or value == -math.huge then return fallback end
    return value
end

local function CreateWindow()
    if window then return window end
    local f = CreateFrame("Frame", "EpsilonEditModeLogWindow", UIParent)
    window = f
    f:SetSize(DEFAULT_WIDTH, DEFAULT_HEIGHT)
    -- Popovers use DIALOG. Sharing that strata let the log's child frames
    -- outrank a popover while its own background sat beneath it, so the log
    -- stays one layer below them and raises as a whole among editor windows.
    f:SetFrameStrata("HIGH")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f.Bg = f:CreateTexture(nil, "BACKGROUND")
    f.Bg:SetAllPoints()
    f.Bg:SetColorTexture(0, 0, 0, .4)
    local header = f:CreateTexture(nil, "BORDER")
    header:SetPoint("TOPLEFT"); header:SetPoint("TOPRIGHT"); header:SetHeight(26)
    header:SetColorTexture(0, 0, 0, .25)
    f.Title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.Title:SetPoint("TOPLEFT", 10, -8)
    f.Title:SetText("Operation Log")
    f.Title:SetJustifyH("LEFT")
    f.Title:SetWordWrap(false)
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetSize(24, 24)
    close:SetPoint("TOPRIGHT", 0, 0)
    close:SetScript("OnClick", function() f:Hide() end)
    local saved = type(EditMode.db.operationLogWindow) == "table" and EditMode.db.operationLogWindow or {}
    local width = math.max(MIN_WIDTH, Number(saved.width, DEFAULT_WIDTH))
    local height = math.max(MIN_HEIGHT, Number(saved.height, DEFAULT_HEIGHT))
    local left, top = Number(saved.x), Number(saved.y)
    -- This unscaled anchor keeps the top-left fixed when the shared UI scale changes.
    local anchor = CreateFrame("Frame", nil, UIParent)
    anchor:SetSize(1, 1)
    local function SavePosition()
        left, top = f:GetLeft() * f:GetScale(), f:GetTop() * f:GetScale()
        EditMode.db.operationLogWindow = { width = width, height = height, x = left, y = top }
    end
    local function Place()
        local scale = f:GetScale()
        local w, h = f:GetWidth() * scale, f:GetHeight() * scale
        local screenWidth, screenHeight = UIParent:GetWidth(), UIParent:GetHeight()
        local x = math.max(12, math.min(screenWidth - w - 12, left or (screenWidth - w) / 2))
        local y = math.max(h + 12, math.min(screenHeight - 12, top or (screenHeight + h) / 2))
        anchor:ClearAllPoints()
        anchor:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
        f:ClearAllPoints()
        f:SetPoint("TOPLEFT", anchor, "TOPLEFT", 0, 0)
    end
    local drag = CreateFrame("Button", nil, f)
    f.Drag = drag
    drag:SetPoint("TOPLEFT")
    drag:SetPoint("TOPRIGHT", -140, 0)
    drag:SetHeight(26)
    drag:RegisterForDrag("LeftButton")
    drag:SetScript("OnDragStart", function() f.moving = true; f:StartMoving() end)
    local function StopMoving()
        if not f.moving then return end
        f:StopMovingOrSizing(); f.moving = false
        SavePosition(); Place()
    end
    drag:SetScript("OnDragStop", StopMoving)

    local messages = CreateFrame("ScrollingMessageFrame", nil, f)
    f.Messages = messages
    messages:SetPoint("TOPLEFT", 8, -32)
    messages:SetPoint("BOTTOMRIGHT", -8, 16)
    messages:SetFontObject(ChatFontNormal)
    messages:SetJustifyH("LEFT")
    messages:SetIndentedWordWrap(true)
    messages:SetFading(false)
    messages:SetMaxLines(Log.limit)
    messages:EnableMouseWheel(true)
    local revision, last, full = -1, 0, nil
    local function Refresh(force)
        if f.copying then return end
        -- The server grants the full log when the editor connects, which can happen while this window is
        -- open. The history is then listed again, so the window and Copy show the same entries.
        local view = Log.Full()
        if view ~= full then full, force = view, true end
        if revision == Log.revision and not force then return end
        local offset, added = messages:GetScrollOffset(), 0
        if force or Log.count == 0 then messages:Clear(); last, offset = 0, 0 end
        Log.EachAfter(last, function(entry)
            local color = colors[entry.level]
            -- Server text is inert in the log; no hyperlinks or texture escapes.
            messages:AddMessage(entry.text:gsub("|", "||"), color[1], color[2], color[3])
            last = entry.id
            added = added + 1
        end)
        revision = Log.revision
        -- Keep the same history in view while new entries arrive, as chat does.
        if offset > 0 then messages:SetScrollOffset(offset + added)
        else messages:ScrollToBottom() end
    end
    f.Refresh = Refresh
    local function Button(label, x, action)
        local b = CreateFrame("Button", nil, f)
        b:SetSize(52, 22)
        b:SetPoint("TOPRIGHT", x, -2)
        b:SetNormalFontObject("GameFontHighlightSmall")
        b:SetHighlightFontObject("GameFontNormalSmall")
        local highlight = b:CreateTexture(nil, "HIGHLIGHT")
        highlight:SetAllPoints(); highlight:SetColorTexture(1, 1, 1, .08)
        b:SetText(label)
        b:SetScript("OnClick", action)
        return b
    end
    local copyScroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
    copyScroll:SetPoint("TOPLEFT", 8, -32)
    copyScroll:SetPoint("BOTTOMRIGHT", -30, 16)
    copyScroll:Hide()
    local edit = CreateFrame("EditBox", nil, copyScroll)
    f.CopyEdit = edit
    edit:SetMultiLine(true)
    edit:SetAutoFocus(false)
    edit:SetFontObject(ChatFontNormal)
    edit:SetMaxLetters(0)
    edit:SetHeight(1)
    edit:EnableMouse(true)
    copyScroll:SetScrollChild(edit)
    edit:SetScript("OnTextChanged", function() copyScroll:UpdateScrollChildRect() end)
    edit:SetScript("OnCursorChanged", function(_, _, y, _, lineHeight)
        local offset = copyScroll:GetVerticalScroll()
        y = -y
        if y < offset then copyScroll:SetVerticalScroll(y)
        elseif y + lineHeight > offset + copyScroll:GetHeight() then
            copyScroll:SetVerticalScroll(y + lineHeight - copyScroll:GetHeight())
        end
    end)
    edit:SetScript("OnEditFocusGained", function() EditMode.SetKeyboardCapture(f, true) end)
    edit:SetScript("OnEditFocusLost", function() EditMode.SetKeyboardCapture(f, false) end)
    local function EndCopy()
        f.copying = false
        f.CopyButton:SetText("Copy")
        edit:ClearFocus()
        EditMode.SetKeyboardCapture(f, false)
        copyScroll:Hide()
        messages:Show()
    end
    local function Live()
        EndCopy()
        Refresh(true)
    end
    f.Live = Live
    f.ClearButton = Button("Clear", -28, function() Log.Clear(); Live() end)
    Skin.Tooltip(f.ClearButton, "Clear log", "Clear this session's recorded history.")
    f.CopyButton = Button("Copy", -84, function()
        GameTooltip:Hide()
        if f.copying then Live(); return end
        f.copying = true
        f.CopyButton:SetText("Live")
        messages:Hide()
        copyScroll:Show()
        edit:SetText(Log.Text():gsub("|", "||"))
        edit:SetCursorPosition(0)
        copyScroll:SetVerticalScroll(0)
        edit:HighlightText()
        edit:SetFocus()
    end)
    f.CopyButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(f.copying and "Return to live log" or "Copy log")
        GameTooltip:AddLine(f.copying and "Show the newest entries. Recording continues while you copy."
            or "Select text and press Ctrl+C. This button returns to Live.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    f.CopyButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    edit:SetScript("OnEscapePressed", function() f:Hide() end)
    messages:SetScript("OnMouseWheel", function(_, delta)
        if delta > 0 then messages:ScrollUp()
        else messages:ScrollDown() end
    end)

    local function SizeContents(_, w)
        f.Title:SetWidth(w - 150)
        edit:SetWidth(w - 38)
        copyScroll:UpdateScrollChildRect()
    end
    f:SetScript("OnSizeChanged", SizeContents)
    SizeContents(f, f:GetWidth())
    local screenWidth, screenHeight, previousScale, previousWidth, previousHeight
    local function Layout()
        if f.moving then return end
        local sw, sh = UIParent:GetWidth(), UIParent:GetHeight()
        local preferred = math.max(.5, math.min(2, Number(EditMode.db.liteWindowScale, 1)))
        -- Reduce dimensions before text scale; even the minimum layout must fit.
        local scale = math.min(preferred, math.max(1, sw - 24) / MIN_WIDTH, math.max(1, sh - 24) / MIN_HEIGHT)
        local w, h = math.min(width, (sw - 24) / scale), math.min(height, (sh - 24) / scale)
        if sw == screenWidth and sh == screenHeight and scale == previousScale
            and w == previousWidth and h == previousHeight then return end
        screenWidth, screenHeight, previousScale, previousWidth, previousHeight = sw, sh, scale, w, h
        f:SetScale(scale)
        f:SetSize(w, h)
        Place()
    end
    local grip = CreateFrame("Button", nil, f)
    f.ResizeDragger = grip
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", -2, 2)
    grip:SetFrameLevel(f:GetFrameLevel() + 3)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    Skin.Tooltip(grip, "Resize log", "Drag to resize. Right-click to reset size and position. Text scale follows Edit Mode windows in Options.")
    local resize
    local function StopResize()
        if not resize then return end
        resize = nil; SavePosition()
    end
    grip:SetScript("OnMouseDown", function(_, button)
        if button == "RightButton" then
            resize = nil; width, height, left, top = DEFAULT_WIDTH, DEFAULT_HEIGHT, nil, nil
            previousWidth = nil; Layout(); SavePosition()
        elseif button == "LeftButton" then
            SavePosition(); Place()
            local x, y = GetCursorPosition()
            resize = { x = x, y = y, width = f:GetWidth(), height = f:GetHeight(), scale = f:GetEffectiveScale(),
                maxWidth = (UIParent:GetWidth() - left - 12) / f:GetScale(), maxHeight = (top - 12) / f:GetScale() }
            GameTooltip:Hide()
        end
    end)
    grip:SetScript("OnMouseUp", function(_, button) if button == "LeftButton" then StopResize() end end)
    grip:SetScript("OnHide", StopResize)
    f:SetScript("OnHide", function() StopMoving(); StopResize(); EndCopy() end)
    f:SetScript("OnShow", function() Layout(); Live() end)
    local elapsed = 0
    f:SetScript("OnUpdate", function(_, dt)
        if resize then
            if not IsMouseButtonDown("LeftButton") then StopResize()
            else
                local x, y = GetCursorPosition()
                width = math.max(MIN_WIDTH, math.min(resize.maxWidth, resize.width + (x - resize.x) / resize.scale))
                height = math.max(MIN_HEIGHT, math.min(resize.maxHeight, resize.height + (resize.y - y) / resize.scale))
                Layout()
            end
        end
        elapsed = elapsed + dt
        if elapsed >= .2 then elapsed = 0; Layout(); Refresh() end
    end)
    UISpecialFrames[#UISpecialFrames + 1] = "EpsilonEditModeLogWindow"
    f:Hide()
    return f
end

EditMode.slash.log = function(rest)
    rest = (rest or ""):match("^%s*(.-)%s*$"):lower()
    if rest == "hide" then if window then window:Hide() end; return end
    if rest ~= "" and rest ~= "show" and rest ~= "clear" then
        print(EditMode.CHAT_SENTINEL .. " Usage: /editmode log [show|hide|clear]")
        return
    end
    if rest == "clear" then Log.Clear() end
    local f = CreateWindow()
    f:Show()
    f:Raise()
    f.Live()
end
EditMode.RegisterEditModeCallback(function() Log.Add("info", "Editor", "Entered Edit Mode") end,
    function() Log.Add("info", "Editor", "Exited Edit Mode") end)
local whenAwake = EditMode.WhenAwake or EditMode.RegisterLoginCallback
whenAwake(function()
    Log.Add("info", "Session", EditMode.GameObjectTransport.StatusText())
end)
