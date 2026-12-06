local ADDON, Catalogue = ...
-- Presentation owned by the standalone catalogue. No editor dependency or global
-- template mutation: the same controls render when Edit Mode is disabled.
local Style = {}
Catalogue.Cat.Style = Style
local M = Catalogue.MEDIA .. "catalogue/"
-- Packed images are drawn from their sprite sheet (Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = Catalogue.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetCoord(texture, ...) local s = Catalogue.Sheets; if s then return s.TexCoord(texture, ...) end return texture:SetTexCoord(...) end
local function SheetButton(button, kind, file, blend) local s = Catalogue.Sheets; if s then return s.Button(button, kind, file, blend) end if blend ~= nil then return button["Set" .. kind .. "Texture"](button, file, blend) end return button["Set" .. kind .. "Texture"](button, file) end
-- title/body/accent/dim/cream follow the Edit Mode inspector (LayoutsInspector.lua), which the
-- catalogue's window, sidebar and grid chrome share.
Style.COLORS = { gold = {1, .82, 0}, text = {.902, .863, .776}, muted = {.663, .616, .518},
    title = {1, .82, 0}, body = {.937, .898, .812}, accent = {.851, .698, .353}, dim = {.549, .510, .439},
    cream = {.788, .725, .561}, white = {1, 1, 1}, rule = {.84, .70, .38, .25} }
-- Shared by catalogue windows, the inspector and Edit Mode dialogs. Only the
-- background fades; labels, borders and controls keep their own opacity.
Style.WINDOW_BACKGROUND = { .45, .45, .45, .75 }
function Style.WindowBackground(texture)
    local color = Style.WINDOW_BACKGROUND
    texture:SetVertexColor(color[1], color[2], color[3])
    texture:SetAlpha(color[4])
end
-- Friz and the inspector face have no Cyrillic, so a name typed in Russian drew as boxes. They go
-- through the font families in Fonts.xml, which keep the face for Latin and use the client's fonts
-- for other alphabets. Fonts\ARIALN.TTF has its own Cyrillic and stays a plain SetFont.
local FRIZ, INSPECTOR_FACE = "Fonts\\FRIZQT__.TTF", M .. "context-font.ttf"
local FAMILY = { [FRIZ] = "EpsilonUIFontFriz", [INSPECTOR_FACE] = "EpsilonUIFontInspector" }
-- SetFont for labels and edit boxes. SetFontObject also takes the object's color, shadow and
-- justification, which SetFont leaves alone, so those are put back. A size or flag without a
-- family keeps SetFont, as does a renamed addon whose folder differs from the XML font paths.
function Style.SetFont(label, path, size, flags)
    local prefix = ADDON == "Epsilon_GameobjectCatalogue" and FAMILY[path]
    local tenths = prefix and (flags == nil or flags == "") and size * 10
    local key = tenths and math.floor(tenths + .5)
    local family = key and math.abs(tenths - key) < 1e-6 and _G[prefix .. key]
    if not family then return label:SetFont(path, size, flags or "") end
    local r, g, b, a = label:GetTextColor()
    local sr, sg, sb, sa = label:GetShadowColor()
    local sx, sy = label:GetShadowOffset()
    local justifyH, justifyV = label:GetJustifyH(), label:GetJustifyV()
    label:SetFontObject(family)
    label:SetTextColor(r, g, b, a); label:SetShadowColor(sr, sg, sb, sa); label:SetShadowOffset(sx, sy)
    label:SetJustifyH(justifyH); label:SetJustifyV(justifyV)
end
function Style.Font(label, size, color, narrow)
    Style.SetFont(label, narrow and "Fonts\\ARIALN.TTF" or FRIZ, size or 11, "")
    label:SetTextColor(unpack(type(color) == "table" and color or Style.COLORS[color or "text"]))
    label:SetShadowColor(0, 0, 0, 1); label:SetShadowOffset(1, -1)
end
-- The inspector's own face (layouts/inspector-font.ttf, bundled here as context-font.ttf).
function Style.InspectorFont(label, size, color)
    Style.SetFont(label, INSPECTOR_FACE, size or 11, "")
    label:SetTextColor(unpack(type(color) == "table" and color or Style.COLORS[color or "body"]))
    label:SetShadowColor(0, 0, 0, 1); label:SetShadowOffset(1, -1)
end
function Style.InspectorText(parent, size, color, layer)
    local label = parent:CreateFontString(nil, layer or "OVERLAY", "GameFontNormalSmall")
    Style.InspectorFont(label, size, color)
    label:SetJustifyH("LEFT"); label:SetWordWrap(false)
    return label
end
function Style.Text(parent, size, color, narrow)
    local label = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    Style.Font(label, size, color, narrow)
    label:SetJustifyH("LEFT"); label:SetWordWrap(false)
    return label
end
-- The catalogue and editor browsers share this shell. Callers own positioning,
-- controls and lifetime; changing the catalogue art here updates every consumer.
function Style.Window(frame, options)
    options = options or {}
    local legacy = options.legacy == true
    local inset = 1
    local body = frame:CreateTexture(nil, "BACKGROUND", nil, 0)
    body:SetPoint("TOPLEFT", frame, "TOPLEFT", inset, -inset)
    body:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -inset, inset)
    local nineSlice = EpsilonLib and EpsilonLib.Utils and EpsilonLib.Utils.NineSlice
    if not legacy then
        body:SetTexture(M .. "panel-bg-tile.tga", "REPEAT", "REPEAT")
        body:SetHorizTile(true); body:SetVertTile(true)
        Style.WindowBackground(body)
    elseif nineSlice and type(nineSlice.SetBackgroundAsViewport) == "function" then
        nineSlice.SetBackgroundAsViewport(frame, body)
        body:SetAlpha(1)
    elseif options.bodyTiled ~= false then
        body:SetTexture(M .. "panel-bg-tile.tga", "REPEAT", "REPEAT")
        body:SetHorizTile(true); body:SetVertTile(true)
    else
        body:SetTexture(M .. "panel-bg-tile.tga")
    end
    local edges = {}
    local function Edge(name, horizontal, thickness, color, first, last, x1, y1, x2, y2)
        local edge = frame:CreateTexture(nil, "BORDER", nil, 1)
        edge:SetColorTexture(unpack(color))
        if horizontal then edge:SetHeight(thickness) else edge:SetWidth(thickness) end
        edge:SetPoint(first, frame, first, x1, y1)
        edge:SetPoint(last, frame, last, x2, y2)
        edges[name] = edge
    end
    Edge("top", true, 1, {0.72,0.48,0.16,0.9}, "TOPLEFT", "TOPRIGHT", 2,-1,-2,-1)
    Edge("bottom", true, 2, {0.32,0.20,0.07,0.95}, "BOTTOMLEFT", "BOTTOMRIGHT", 2,1,-2,1)
    Edge("left", false, 2, {0.40,0.26,0.09,0.95}, "TOPLEFT", "BOTTOMLEFT", 1,-2,1,2)
    Edge("right", false, 2, {0.40,0.26,0.09,0.95}, "TOPRIGHT", "BOTTOMRIGHT", -1,-2,-1,2)

    local headerTop = options.headerTop or (legacy and 36 or 2)
    local headerBottom = options.headerBottom or (legacy and 88 or 31)
    local headerInset = legacy and inset or 2
    local header = frame:CreateTexture(nil, "BACKGROUND", nil, 1)
    header:SetTexture(M .. (legacy and "edit-mode-header-bronze-2.tga" or "nav-bg-primary-h.tga"), "REPEAT", "CLAMP")
    header:SetHorizTile(true); header:SetVertTile(false)
    header:SetPoint("TOPLEFT", frame, "TOPLEFT", headerInset, -headerTop)
    header:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", -headerInset, -headerBottom)
    local rules = {}
    local function Rule(y, r, g, b, a)
        local rule = frame:CreateTexture(nil, "BORDER", nil, 0)
        rule:SetColorTexture(r, g, b, a); rule:SetHeight(1)
        rule:SetPoint("TOPLEFT", frame, "TOPLEFT", inset + 1, y)
        rule:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -inset - 1, y)
        rules[#rules + 1] = rule
    end
    if legacy then
        Rule(-headerTop, 0, 0, 0, 0.55)
        Rule(-headerBottom, 0, 0, 0, 0.55)
        Rule(-headerTop - 1, 1, 1, 1, 0.06)
    else Rule(-headerBottom, 0, 0, 0, 0.7) end
    return { body = body, header = header, edges = edges, rules = rules }
end

-- Fixed corners keep the reference radius and one-pixel edge at every size. A
-- stretched single texture would turn a 320px dialog's corners into broad curves.
-- Native HIGHLIGHT layers own hover visibility even when tooltip scripts change.
-- Mask each slice separately: stacking nine masks on one texture would intersect
-- their disjoint rectangles instead of covering the complete button. Pill artwork
-- can supply its own alpha directly, keeping its cropped caps independent of masks.
function Style.Highlight(frame, surface, alpha, texture)
    -- Ordinary button alpha avoids seams from sampling nine independent masks.
    if not texture and surface and surface == frame.catalogueSurface and frame.catalogueSurfaceKind == "button" then
        texture = M .. "layout-button-highlight.tga"
    end
    local highlight = frame.catalogueHighlight
    if not highlight then
        highlight = {pieces = {}, masks = {}}; frame.catalogueHighlight = highlight
        frame:SetHighlightTexture(nil)
    end
    highlight.alpha = alpha or highlight.alpha or .08
    local count = surface and #surface or 1
    for i = 1, count do
        local glow, mask = highlight.pieces[i], highlight.masks[i]
        if not glow then
            glow = frame:CreateTexture(nil, "HIGHLIGHT")
            glow:SetColorTexture(1, 1, 1, 1); glow:SetBlendMode("ADD")
            highlight.pieces[i] = glow
        end
        glow:ClearAllPoints(); glow:SetAlpha(highlight.alpha)
        if texture then
            -- Baked alpha keeps pill caps rounded without engine mask sampling.
            glow:SetTexture(texture); glow:SetTexCoord(surface[i]:GetTexCoord())
        else
            glow:SetColorTexture(1, 1, 1, 1); glow:SetTexCoord(0, 1, 0, 1)
        end
        if surface and not texture then
            if not mask then
                mask = frame:CreateMaskTexture(nil, "ARTWORK")
                highlight.masks[i] = mask
            end
            mask:SetTexture(surface[i]:GetTexture(), "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            mask:SetTexCoord(surface[i]:GetTexCoord())
            mask:ClearAllPoints(); mask:SetAllPoints(surface[i]); mask:Show()
            glow:SetAllPoints(surface[i])
            if glow.catalogueMask ~= mask then glow:AddMaskTexture(mask); glow.catalogueMask = mask end
        else
            if glow.catalogueMask then glow:RemoveMaskTexture(glow.catalogueMask); glow.catalogueMask = nil end
            glow:SetAllPoints(surface and surface[i] or frame)
            if mask then mask:Hide() end
        end
        glow:Show()
    end
    for i = count + 1, #highlight.pieces do
        highlight.pieces[i]:Hide()
        if highlight.masks[i] then highlight.masks[i]:Hide() end
    end
end
function Style.Surface(frame, kind)
    frame.catalogueSurfaceKind = kind or "popup"
    -- Cell artwork is 128px; the other surfaces are 32px. Keep 8px corners.
    local corner = kind == "cell" and 8 / 128 or .25
    local coords = {0, corner, 1 - corner, 1}
    local pieces = frame.catalogueSurface
    if type(pieces) ~= "table" then
        pieces = {}; frame.catalogueSurface = pieces
        for row = 1, 3 do for col = 1, 3 do
            local t = frame:CreateTexture(nil, "BACKGROUND", nil, -6)
            local x = col == 2 and 8 or 0
            local y = row == 2 and -8 or 0
            local anchor = (row == 3 and "BOTTOM" or "TOP") .. (col == 3 and "RIGHT" or "LEFT")
            t:SetPoint(anchor, frame, anchor, x, y)
            if col == 2 then t:SetPoint(row == 3 and "BOTTOMRIGHT" or "TOPRIGHT", frame,
                row == 3 and "BOTTOMRIGHT" or "TOPRIGHT", -8, y) else t:SetWidth(8) end
            if row == 2 then t:SetPoint(col == 3 and "BOTTOMRIGHT" or "BOTTOMLEFT", frame,
                col == 3 and "BOTTOMRIGHT" or "BOTTOMLEFT", x, 8) else t:SetHeight(8) end
            pieces[#pieces + 1] = t
        end end
    end
    for _, t in ipairs(frame.cataloguePill or {}) do t:Hide() end
    for i, t in ipairs(pieces) do
        local row, col = math.floor((i - 1) / 3) + 1, (i - 1) % 3 + 1
        t:SetTexCoord(coords[col], coords[col + 1], coords[row], coords[row + 1])
        t:SetTexture(M .. "layout-" .. (kind or "popup") .. ".tga"); t:Show()
    end
    if frame.catalogueHighlight then Style.Highlight(frame, pieces) end
end
function Style.ClearSurface(frame)
    for _, t in ipairs(type(frame.catalogueSurface) == "table" and frame.catalogueSurface or {}) do t:Hide() end
    for _, t in ipairs(frame.cataloguePill or {}) do t:Hide() end
    if frame.catalogueHighlight then Style.Highlight(frame) end
end
function Style.Button(parent, label, width, callback, flat)
    local b = CreateFrame("Button", nil, parent, "BackdropTemplate")
    b:SetSize(width or 80, 24)
    if not flat then Style.Surface(b, "button") end
    local fs = Style.Text(b, 10.5, {1, .847, .447}); fs:SetPoint("CENTER"); fs:SetText(label); b.Label = fs
    b:SetFontString(fs)
    Style.Highlight(b, b.catalogueSurface)
    b:SetScript("OnClick", callback)
    b:SetScript("OnEnable", function() b:SetAlpha(1) end)
    b:SetScript("OnDisable", function() b:SetAlpha(.45) end)
    return b
end
function Style.Close(parent, callback, small)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(small and 24 or 32, small and 24 or 32)
    SheetButton(b, "Normal", M .. "layout-close-up.tga")
    SheetButton(b, "Pushed", M .. "layout-close-down.tga")
    SheetButton(b, "Highlight", M .. "layout-close-highlight.tga", "ADD")
    b:SetScript("OnClick", callback)
    return b
end
-- Windows types Ctrl+Backspace as a DEL character, which the client puts into the text and draws
-- as a box; saved names drop it, so only the field showed it. Name and search fields take it as
-- "delete the word before the cursor", like other Windows text boxes, and drop any other control
-- character typed or pasted. Returns the text and the cursor's new byte position.
function Style.TypedText(text, cursor)
    cursor = cursor or #text
    local kept, n, at = {}, 0, cursor <= 0 and 0 or nil
    for i = 1, #text do
        local byte = text:byte(i)
        if byte == 127 then
            -- Back over spaces, then over the word. A space is one byte, so no letter is split.
            while n > 0 and kept[n] == " " do n = n - 1 end
            while n > 0 and kept[n] ~= " " do n = n - 1 end
        elseif byte >= 32 then
            n = n + 1; kept[n] = string.char(byte)
        end
        if i == cursor then at = n end
    end
    return table.concat(kept, "", 1, n), at or n
end
function Style.TypedControls(box)
    box:HookScript("OnTextChanged", function(self, userInput)
        if not userInput then return end
        local text = self:GetText() or ""
        if not text:find("[%z\1-\31\127]") then return end
        local clean, cursor = Style.TypedText(text, self:GetCursorPosition())
        self:SetText(clean); self:SetCursorPosition(cursor)
    end)
end
function Style.Field(box, search)
    -- Actual 9.2.7 InputBoxTemplate regions (SecureUIPanelTemplates.xml).
    for _, key in ipairs({"Left", "Middle", "Right"}) do
        local region = box[key]
        if (type(region) == "table" or type(region) == "userdata") and region.Hide then region:Hide() end
    end
    Style.Surface(box, "input"); Style.Font(box, search and 11.5 or 11, {1,1,1})
    box:SetTextInsets(search and 27 or 7, search and 23 or 7, 0, 0)
    local instructions = box.Instructions
    if (type(instructions) == "table" or type(instructions) == "userdata") and instructions.SetFont then
        Style.Font(instructions, 11.5, {.549,.510,.439}); instructions:SetJustifyH("LEFT")
        instructions:ClearAllPoints(); instructions:SetPoint("LEFT", search and 27 or 7, 0); instructions:SetPoint("RIGHT", -23, 0)
    end
    if search and (type(box.searchIcon) == "table" or type(box.searchIcon) == "userdata") then
        box.searchIcon:ClearAllPoints(); box.searchIcon:SetPoint("LEFT", 8, 0); box.searchIcon:SetSize(13,13)
        box.searchIcon:SetVertexColor(.81,.77,.67)
    end
    box:HookScript("OnEditFocusGained", function() Style.Surface(box, "input-focus") end)
    box:HookScript("OnEditFocusLost", function() Style.Surface(box, "input") end)
    Style.TypedControls(box)
end
function Style.ScrollBar(bar)
    -- Retain MinimalScrollBar's original track, framed thumb and arrow buttons.
    if bar then bar:SetWidth(8) end
end
function Style.DismissOnOutsideClick(frame, owner)
    frame:RegisterEvent("GLOBAL_MOUSE_DOWN")
    frame:HookScript("OnEvent", function(self, event, button)
        if event == "GLOBAL_MOUSE_DOWN" and self:IsShown() and (button == "LeftButton" or button == "RightButton")
            and not MouseIsOver(self) and not (owner and MouseIsOver(owner)) then self:Hide() end
    end)
end

-- Register the current instance by a stable catalogue-owned name. Reopened dialogs
-- replace the alias instead of growing UISpecialFrames on every use.
local escapeNames = {}
-- While shown, the frame tells Edit Mode that Escape is its own, so Edit Mode lets the key reach
-- the game's close-windows path instead of clearing the world selection first.
local function captureEscape(self, on)
    local editor = on and type(Catalogue.GetEditor) == "function" and Catalogue.GetEditor() or self.escapeEditor
    self.escapeEditor = on and editor or nil
    if editor and type(editor.SetEscapeCapture) == "function" then editor.SetEscapeCapture(self, on) end
end
function Style.CaptureEscape(frame)
    if frame.catalogueEscapeCaptured then return end
    frame.catalogueEscapeCaptured = true
    frame:HookScript("OnShow", function(self) captureEscape(self, true) end)
    frame:HookScript("OnHide", function(self) captureEscape(self, false) end)
    if frame:IsShown() then captureEscape(frame, true) end
end
function Style.Escape(frame, name)
    _G[name] = frame
    if not escapeNames[name] and UISpecialFrames then
        UISpecialFrames[#UISpecialFrames + 1] = name; escapeNames[name] = true
    end
    Style.CaptureEscape(frame)
end

-- A menu chain owns one outside-click boundary. Child panes stay beside their
-- parent, including while membership edits rebuild catalogue rows underneath.
local openMenus = {}
local function closeFrom(level)
    for i = #openMenus, level, -1 do
        local frame = openMenus[i]; openMenus[i] = nil
        -- The row that opened a submenu stays lit only while that submenu is open.
        local anchor = frame.menuAnchor
        if anchor and anchor.OpenArt then Style.ShowSlices(anchor.OpenArt, false) end
        frame:Hide()
    end
end
function Style.CloseMenu() closeFrom(1) end
function Style.AdoptMenu(frame, owner, parentMenu)
    if frame.catalogueMenuAdopted then frame.menuOwner = owner; return end
    frame.catalogueMenuAdopted, frame.menuOwner, frame.parentMenu = true, owner, parentMenu
    frame:EnableKeyboard(true); frame:SetPropagateKeyboardInput(true)
    frame:RegisterEvent("GLOBAL_MOUSE_DOWN")
    frame:HookScript("OnShow", function(self)
        local level = self.parentMenu and self.parentMenu.menuLevel + 1 or 1
        closeFrom(level); self.menuLevel = level; openMenus[level] = self
        self:SetPropagateKeyboardInput(true)
        local editor = type(Catalogue.GetEditor)=="function" and Catalogue.GetEditor()
        self.menuEditor=editor
        if editor and type(editor.SetEscapeCapture)=="function" then editor.SetEscapeCapture(self,true) end
        if UIDROPDOWNMENU_OPEN_MENU and CloseDropDownMenus then CloseDropDownMenus() end
    end)
    frame:HookScript("OnHide", function(self)
        if openMenus[self.menuLevel] == self then closeFrom(self.menuLevel) end
        local editor=self.menuEditor;self.menuEditor=nil
        if editor and type(editor.SetEscapeCapture)=="function" then editor.SetEscapeCapture(self,false) end
        if GameTooltip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
    end)
    frame:HookScript("OnKeyDown", function(self, key)
        self:SetPropagateKeyboardInput(key ~= "ESCAPE")
        if key == "ESCAPE" then Style.CloseMenu() end
    end)
    frame:HookScript("OnEvent", function(self, event, button)
        if event ~= "GLOBAL_MOUSE_DOWN" or self ~= openMenus[1]
            or (button ~= "LeftButton" and button ~= "RightButton") then return end
        for _, menu in ipairs(openMenus) do if MouseIsOver(menu) then return end end
        if self.menuExcludeOwner ~= false and self.menuOwner and MouseIsOver(self.menuOwner) then return end
        Style.CloseMenu()
    end)
end

-- Catalogue-owned artwork keeps these menus available with the editor disabled.
-- Tile the stone at its native scale; alpha corners and an outer shadow leave
-- the translucent interior and rounded edges free of rectangular overlays.
function Style.MenuSurface(frame)
    if frame.menuChrome then return frame.menuChrome end
    Style.ClearSurface(frame)
    local chrome = {fill={}, rim={}, shadow={}}; frame.menuChrome = chrome; chrome.shadows=chrome.shadow
    for i=1,7 do chrome.fill[i]=frame:CreateTexture(nil,"BACKGROUND",nil,1); Style.WindowBackground(chrome.fill[i]) end
    for i=1,9 do
        chrome.rim[i]=frame:CreateTexture(nil,"BORDER")
        chrome.shadow[i]=frame:CreateTexture(nil,"BACKGROUND",nil,-3)
    end
    function chrome.Paint()
        local w,h,cap=frame:GetWidth(),frame:GetHeight(),12
        local rects={{12,0,w-24,12},{0,12,w,h-24},{12,h-12,w-24,12}}
        for i,r in ipairs(rects) do
            local t=chrome.fill[i];t:ClearAllPoints();t:SetPoint("TOPLEFT",r[1],-r[2]);t:SetSize(r[3],r[4])
            t:SetTexture(M.."panel-bg-tile.tga","REPEAT","REPEAT")
            t:SetTexCoord(r[1]/512,(r[1]+r[3])/512,r[2]/512,(r[2]+r[4])/512)
        end
        for i=1,4 do
            local right,bottom=i%2==0,i>2;local t=chrome.fill[i+3]
            t:ClearAllPoints();t:SetPoint("TOPLEFT",right and w-cap or 0,bottom and -h+cap or 0);t:SetSize(cap,cap)
            if bottom then
                local slot=(math.floor(h+.5)%512)*2+(right and 1 or 0)
                local x,y=(slot%32)*16,math.floor(slot/32)*16
                t:SetTexture(M.."context-background-bottom.tga");t:SetTexCoord(x/512,(x+cap)/512,y/512,(y+cap)/512)
            else
                local x=right and 16 or 0
                t:SetTexture(M.."context-background-top.tga");t:SetTexCoord(x/32,(x+cap)/32,0,cap/16)
            end
        end
        local xs,ys,uv={0,cap,w-cap,w},{0,cap,h-cap,h},{0,cap/128,1-cap/128,1}
        local sx,sy,su,sv={-22,12,w-12,w+22},{32,-12,-h+12,-h-32},{0,34/128,94/128,1},{0,44/128,84/128,1}
        for row=1,3 do for col=1,3 do
            local i=(row-1)*3+col;local rim,shadow=chrome.rim[i],chrome.shadow[i]
            rim:ClearAllPoints();rim:SetPoint("TOPLEFT",xs[col],-ys[row]);rim:SetSize(xs[col+1]-xs[col],ys[row+1]-ys[row])
            rim:SetTexture(M.."context-gold.tga");rim:SetTexCoord(uv[col],uv[col+1],uv[row],uv[row+1])
            shadow:ClearAllPoints();shadow:SetPoint("TOPLEFT",sx[col],sy[row]);shadow:SetSize(sx[col+1]-sx[col],sy[row]-sy[row+1])
            shadow:SetTexture(M.."context-shadow.tga");shadow:SetTexCoord(su[col],su[col+1],sv[row],sv[row+1])
        end end
    end
    frame:HookScript("OnSizeChanged",chrome.Paint);chrome.Paint();return chrome
end
function Style.MenuRule(parent, y)
    local t=parent:CreateTexture(nil,"BORDER");t:SetColorTexture(.84,.70,.38,.25);t:SetHeight(1)
    t:SetPoint("TOPLEFT",10,-y);t:SetPoint("TOPRIGHT",-10,-y);return t
end
function Style.MenuFont(label, size, color)
    Style.Font(label,size,color);Style.SetFont(label,INSPECTOR_FACE,size or 11,"")
end

local menuPool = {}
local renderMenu, openSubmenu
local function checked(info)
    return type(info.checked)=="function" and info.checked() or (type(info.checked)~="function" and info.checked)
end
local function refreshChain(root)
    -- Render in place so a pooled cell/folder refresh cannot change the snapshot,
    -- pointer position, submenu anchor or scroll offset of an active action.
    for _,frame in ipairs(openMenus) do if frame.menuRoot==root then renderMenu(frame) end end
end
-- A menu sets its own layer from fixed values, like the Folders window (Tree.lua). On this
-- client SetParent gives a frame its new parent's strata (Blizzard code sets strata again after
-- every SetParent), and an ancestor's layer change is handed down. A reopened menu therefore
-- fell to the Catalogue's layer, under the Folders window, which takes its own back every
-- frame. The menu layer is above Edit Mode's Gizmo Dial (FULLSCREEN), 30 levels over the
-- parent, and low enough that the scroll frame, content and rows fit above the background.
local MENU_STRATA, MENU_ABOVE, LEVEL_CEILING, MENU_HEADROOM = "FULLSCREEN_DIALOG", 30, 10000, 3
local function setMenuLayer(frame, level)
    if not frame then return end
    if frame:GetFrameStrata()~=MENU_STRATA then frame:SetFrameStrata(MENU_STRATA) end
    if frame:GetFrameLevel()~=level then frame:SetFrameLevel(level) end
end
local function menuLayerLevel(f)
    local parent=f:GetParent()
    return math.max(1,math.min((parent and parent:GetFrameLevel() or 0)+MENU_ABOVE,LEVEL_CEILING-MENU_HEADROOM))
end
-- Explicit child levels: after a level clamped at the ceiling they would all tie with the
-- menu's background, which then draws over the rows and takes their clicks.
local function syncMenuLayer(f)
    local level=menuLayerLevel(f)
    setMenuLayer(f,level);setMenuLayer(f.Scroll,level+1);setMenuLayer(f.Content,level+2)
    for _,row in ipairs(f.rows) do setMenuLayer(row,level+3) end
end
local function menuFrame(level, parent)
    local f=menuPool[level]
    if not f then
        f=CreateFrame("Frame",nil,parent or UIParent);menuPool[level]=f;f:Hide()
        f:SetSize(230,32);f:SetFrameStrata("FULLSCREEN_DIALOG");f:SetClampedToScreen(true);f:EnableMouse(true)
        Style.MenuSurface(f);Style.AdoptMenu(f)
        -- A layer handed down while the menu is open is undone on the next frame.
        f:HookScript("OnUpdate",function(self)
            if self:GetFrameStrata()~=MENU_STRATA or self:GetFrameLevel()~=menuLayerLevel(self) then syncMenuLayer(self) end
        end)
        f.rows={};f.Scroll=CreateFrame("ScrollFrame",nil,f)
        f.Scroll:SetPoint("TOPLEFT",5,-7);f.Scroll:SetPoint("BOTTOMRIGHT",-5,7)
        f.Scroll:SetClipsChildren(true);f.Scroll:EnableMouseWheel(true)
        f.Content=CreateFrame("Frame",nil,f.Scroll);f.Content:SetWidth(220);f.Scroll:SetScrollChild(f.Content)
        f.Scroll:SetScript("OnMouseWheel",function(self,delta)
            self:SetVerticalScroll(math.max(0,math.min(math.max(0,f.Content:GetHeight()-self:GetHeight()),self:GetVerticalScroll()-delta*48)))
            closeFrom(f.menuLevel+1)
        end)
    end
    f:SetParent(parent or UIParent);syncMenuLayer(f)
    return f
end
-- Inspector menu row: the rounded hover wash, then a checkbox (membership rows), an icon
-- (action rows, info.catalogueIcon or info.catalogueGlyph) or nothing, the label and a gold
-- chevron for submenus. OpenArt keeps the row lit while its submenu is open.
local function menuRow(parent)
    local row=CreateFrame("Button",nil,parent);row:SetSize(220,24)
    row.HoverArt=Style.PaintSlices(Style.Slices(row,"HIGHLIGHT"),M.."row-hover.tga",4,128,128,22,32)
    row.OpenArt=Style.PaintSlices(Style.Slices(row,"BACKGROUND",2),M.."row-highlight.tga",4,128,128,22,32)
    Style.ShowSlices(row.OpenArt,false)
    row.Label=Style.InspectorText(row,11,"body")
    row.Check=row:CreateTexture(nil,"ARTWORK");row.Check:SetSize(14,14);row.Check:SetPoint("LEFT",9,0)
    row.Icon=row:CreateTexture(nil,"ARTWORK");row.Icon:SetSize(16,16);row.Icon:SetPoint("LEFT",8,0)
    row.Arrow=row:CreateTexture(nil,"ARTWORK");row.Arrow:SetSize(12,12);row.Arrow:SetPoint("RIGHT",-7,0)
    Style.Glyph(row.Arrow,"chevron");row.Arrow:SetVertexColor(unpack(Style.COLORS.accent))
    row.Rule=Style.MenuRule(row,24)
    return row
end
local function paintMenuRow(row,info)
    local checkable=not info.isTitle and not info.notCheckable
    local on=checkable and checked(info) and true or false
    if checkable then row.checkState=on else row.checkState=nil end
    row.Check:SetShown(checkable)
    -- info.paintCheck(texture, on) draws another mark, such as Edit Mode's radio art, and returns true.
    row.Check:SetSize(14,14)
    if checkable and not (info.paintCheck and info.paintCheck(row.Check,on)) then
        Style.Glyph(row.Check,on and "checkbox-selected" or "checkbox-default")
    end
    local icon=not checkable and not info.isTitle and (info.catalogueGlyph or info.catalogueIcon)
    row.Icon:SetShown(icon and true or false)
    if info.catalogueGlyph then
        Style.Glyph(row.Icon,info.catalogueGlyph);row.Icon:SetVertexColor(unpack(info.catalogueGlyphColor or Style.COLORS.accent))
    elseif info.catalogueIcon then
        SheetTexture(row.Icon,info.catalogueIcon);SheetCoord(row.Icon,0,1,0,1);row.Icon:SetVertexColor(1,1,1)
    end
    row.Label:ClearAllPoints();row.Label:SetPoint("LEFT",info.isTitle and 11 or 31,0);row.Label:SetPoint("RIGHT",-22,0)
end
renderMenu=function(f)
    local items={};f.menuRoot.build(nil,f.menuLevel,f.menuList,function(info) items[#items+1]=info end)
    -- The menu is as wide as its longest label, so object and collection names are never cut.
    local y,width=0,220
    for _,row in ipairs(f.rows) do row:Hide();row.Rule:Hide() end
    for i,info in ipairs(items) do
        local row=f.rows[i]
        if not row then
            row=menuRow(f.Content);f.rows[i]=row
            row:SetScript("OnEnter",function(self)
                local item=self.info;if not item or item.disabled or item.isTitle then return end
                if item.hasArrow then openSubmenu(f,self,item) else closeFrom(f.menuLevel+1) end
                if item.tooltipTitle and GameTooltip then
                    GameTooltip:SetOwner(self,"ANCHOR_RIGHT")
                    if item.tooltipPlainText then
                        GameTooltip:SetText(item.tooltipTitle,1,1,1,true)
                    else
                        GameTooltip:SetText(item.tooltipTitle)
                        if item.tooltipText then GameTooltip:AddLine(item.tooltipText,1,1,1,true) end
                    end
                    GameTooltip:Show()
                end
            end)
            row:SetScript("OnLeave",function(self) if GameTooltip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end end)
            row:HookScript("OnHide",function(self) if GameTooltip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end end)
            row:SetScript("OnClick",function(self)
                local item=self.info
                if not item or item.disabled or item.isTitle or openMenus[f.menuLevel]~=f then return end
                if item.hasArrow then openSubmenu(f,self,item);return end
                local root=f.menuRoot
                if not item.keepShownOnClick then closeFrom(f.menuLevel) end
                if item.func then item.func(self,item.arg1,item.arg2,not checked(item)) end
                if openMenus[1]==root then refreshChain(root) end
            end)
        end
        row.info=info;row:SetHeight(info.isTitle and 28 or 24);row:ClearAllPoints();row:SetPoint("TOPLEFT",0,-y)
        row.Label:SetText(tostring(info.text or ""));row.Label:SetTextColor(unpack(Style.COLORS[info.isTitle and "title" or "body"]))
        row.Label:ClearAllPoints();row.Label:SetPoint("LEFT");row.Label:SetWidth(0)
        width=math.max(width,(info.isTitle and 11 or 31)+math.ceil(tonumber((row.Label:GetStringWidth())) or 0)+22)
        paintMenuRow(row,info);row.Arrow:SetShown(not not info.hasArrow)
        row:SetEnabled(not info.disabled and not info.isTitle);row:SetAlpha(info.isTitle and 1 or info.disabled and .45 or 1)
        row.Rule:SetShown(not not info.isTitle);row:Show();y=y+row:GetHeight()
    end
    for i=1,#items do f.rows[i]:SetWidth(width) end
    f.Content:SetWidth(width);f:SetWidth(width+10)
    f.Content:SetHeight(math.max(1,y));f:SetHeight(math.max(32,math.min(410,y+14)))
    f.Scroll:SetVerticalScroll(math.max(0,math.min(f.Scroll:GetVerticalScroll(),math.max(0,y-f.Scroll:GetHeight()))))
end
local function dockSubmenu(f,parent,row)
    f.Scroll:SetVerticalScroll(0);renderMenu(f);f:ClearAllPoints()
    -- Open toward the available screen space at the menu's effective UI scale.
    local right=(parent:GetRight() or 0)*parent:GetEffectiveScale()
    local screenRight=UIParent:GetWidth()*UIParent:GetEffectiveScale()
    local left=right+f:GetWidth()*f:GetEffectiveScale()+4>screenRight
    -- Docked: the submenu's rim overlaps its parent's by two units and its first row is level
    -- with the row that opened it (rows sit 5 in from the sides and 7 below the top).
    f:SetPoint(left and "TOPRIGHT" or "TOPLEFT",row,left and "TOPLEFT" or "TOPRIGHT",left and -3 or 3,7)
    Style.ShowSlices(row.OpenArt,true)
    f:Show()
end
openSubmenu=function(parent,row,info)
    local level=parent.menuLevel+1;local current=openMenus[level]
    if current and current.parentMenu==parent and current.menuList==info.menuList and current.menuAnchor==row then return end
    closeFrom(level)
    local f=menuFrame(level,parent.menuRoot:GetParent());f.parentMenu=parent;f.menuRoot=parent.menuRoot
    f.menuLevel,f.menuList,f.menuAnchor=level,info.menuList,row
    dockSubmenu(f,parent,row)
end
-- A menu from outside the catalogue (Edit Mode's Inspector "..." menu, adopted with AdoptMenu)
-- opens a catalogue submenu beside one of its rows. build(_, level, menuList, emit) fills it as a
-- Style.Menu builder does. The submenu is its own root, so rows with hasArrow open further panes.
function Style.Submenu(parent,row,build)
    local level=parent and parent.menuLevel
    if not (level and openMenus[level]==parent and row and type(build)=="function") then return end
    local current=openMenus[level+1]
    if current and current.parentMenu==parent and current.menuAnchor==row and current.build==build then return current end
    closeFrom(level+1)
    local f=menuFrame(level+1,parent:GetParent());f.parentMenu=parent;f.menuRoot=f;f.build=build
    f.menuLevel,f.menuList,f.menuAnchor=level+1,nil,row
    dockSubmenu(f,parent,row);return f
end
-- Closes what is open beside an adopted menu's rows, as the pointer moves to another of its rows.
function Style.CloseSubmenus(parent)
    local level=parent and parent.menuLevel
    if level and openMenus[level]==parent then closeFrom(level+1) end
end
function Style.Menu(parent, anchor, build)
    Style.CloseMenu()
    local f=menuFrame(1,parent);f.parentMenu=nil;f.menuRoot=f;f.menuLevel=1;f.menuList=nil;f.build=build
    f.menuOwner=anchor;f.menuExcludeOwner=false;f.Scroll:SetVerticalScroll(0)
    renderMenu(f);f:ClearAllPoints()
    local x,y=GetCursorPosition();local scale=f:GetEffectiveScale()
    f:SetPoint("TOPLEFT",UIParent,"BOTTOMLEFT",x/scale,y/scale)
    Style.Escape(f,"EpsilonCatalogueContextMenu");f:Show();return f
end


function Style.Pill(frame)
    Style.ClearSurface(frame)
    frame.cataloguePill = frame.cataloguePill or {}
    for i=1,3 do
        local t=frame.cataloguePill[i] or frame:CreateTexture(nil,"BACKGROUND",nil,-6)
        frame.cataloguePill[i] = t
        t:ClearAllPoints()
        t:SetTexture(M.."layout-folder-button.tga")
        if i==1 then t:SetTexCoord(0,15/32,0,1);t:SetPoint("TOPLEFT");t:SetPoint("BOTTOMLEFT");t:SetWidth(15)
        elseif i==2 then t:SetTexCoord(15/32,17/32,0,1);t:SetPoint("TOPLEFT",15,0);t:SetPoint("BOTTOMRIGHT",-15,0)
        else t:SetTexCoord(17/32,1,0,1);t:SetPoint("TOPRIGHT");t:SetPoint("BOTTOMRIGHT");t:SetWidth(15) end
        t:Show()
    end
    Style.Highlight(frame, frame.cataloguePill, nil, M .. "layout-folder-button-highlight.tga")
end

-- ==========================================================================================
-- Inspector style
-- ==========================================================================================
-- The catalogue window, its sidebar, folder flyout and menus share the Edit Mode inspector's
-- look. Every texture below is bundled in this addon (tools/build_catalogue_inspector_art.py),
-- so it renders the same with Edit Mode disabled.

-- Glyphs cut from the inspector controls atlas into media/catalogue/inspector-glyphs.tga.
local GLYPH_ATLAS, GLYPH_W, GLYPH_H = M .. "inspector-glyphs.tga", 512, 256
Style.GLYPHS = {
    ["search"] = {0, 0, 64, 64}, ["x"] = {64, 0, 64, 64}, ["filter"] = {128, 0, 64, 64},
    ["more"] = {192, 0, 64, 64}, ["plus"] = {256, 0, 64, 64}, ["share"] = {320, 0, 64, 64},
    ["tree"] = {384, 0, 64, 64}, ["chevron"] = {448, 0, 64, 64}, ["down"] = {0, 64, 64, 64},
    ["eye"] = {64, 64, 64, 64}, ["eyeoff"] = {128, 64, 64, 64}, ["star"] = {192, 64, 64, 64},
    ["folder"] = {256, 64, 64, 64}, ["catalogue"] = {320, 64, 64, 64}, ["cat-all"] = {384, 64, 64, 64},
    ["close-default"] = {448, 64, 32, 32}, ["close-hover"] = {480, 64, 32, 32}, ["close-pressed"] = {0, 128, 32, 32},
    ["checkbox-default"] = {32, 128, 14, 14}, ["checkbox-selected"] = {46, 128, 14, 14},
    ["help"] = {60, 128, 64, 64},
}
function Style.Glyph(texture, name, mirror)
    local r = Style.GLYPHS[name]
    if not r then return false end
    local left, right = r[1] / GLYPH_W, (r[1] + r[3]) / GLYPH_W
    if mirror then left, right = right, left end
    SheetTexture(texture, GLYPH_ATLAS)
    texture:SetTexCoord(left, right, r[2] / GLYPH_H, (r[2] + r[4]) / GLYPH_H)
    return true
end

-- Horizontal three-slice art: the caps keep their texel width and the middle stretches.
function Style.Slices(frame, layer, sublevel)
    local slices = {}
    for i = 1, 3 do slices[i] = frame:CreateTexture(nil, layer or "BACKGROUND", nil, sublevel or 0) end
    return slices
end
function Style.PaintSlices(slices, file, cap, artWidth, textureWidth, artHeight, textureHeight)
    local u, v, c = artWidth / textureWidth, artHeight / textureHeight, cap / textureWidth
    local left, middle, right = slices[1], slices[2], slices[3]
    for _, t in ipairs(slices) do SheetTexture(t, file); t:ClearAllPoints() end
    left:SetPoint("TOPLEFT"); left:SetPoint("BOTTOMLEFT"); left:SetWidth(cap); SheetCoord(left, 0, c, 0, v)
    right:SetPoint("TOPRIGHT"); right:SetPoint("BOTTOMRIGHT"); right:SetWidth(cap); SheetCoord(right, u - c, u, 0, v)
    middle:SetPoint("TOPLEFT", cap, 0); middle:SetPoint("BOTTOMRIGHT", -cap, 0); SheetCoord(middle, c, u - c, 0, v)
    return slices
end
function Style.ShowSlices(slices, shown, alpha)
    for _, t in ipairs(slices or {}) do
        t:SetShown(shown and true or false)
        if alpha then t:SetAlpha(alpha) end
    end
end

-- Window chrome from DockSkin.RoundedWindow: a soft shadow, the catalogue tile and a 12px gold
-- rim. RoundedWindow bakes its corner fills for one width; this window resizes freely, so each
-- corner fill samples the tile at its own phase and is clipped by the inspector mask
-- (window-mask.tga). The client ignores texture coordinates on mask textures, so each corner
-- gets the whole 128-unit mask (one texel per unit, like the rim) pinned to its own window
-- corner. The centre fill is `body`: Panel opens native preview holes in it.
local WINDOW_CAP, TILE_SIZE, MASK_SIZE = 12, 512, 128
local CORNER_POINTS = { [1] = "TOPLEFT", [3] = "TOPRIGHT", [7] = "BOTTOMLEFT", [9] = "BOTTOMRIGHT" }
function Style.InspectorWindow(frame, options)
    options = options or {}
    local c = { fill = {}, masks = {}, rim = {}, shadow = {} }
    for i = 1, 9 do
        local fill = frame:CreateTexture(nil, "BACKGROUND", nil, 1)
        fill:SetTexture(M .. "panel-bg-tile.tga", "REPEAT", "REPEAT")
        Style.WindowBackground(fill)
        c.fill[i] = fill
        c.rim[i] = frame:CreateTexture(nil, "BORDER", nil, 2)
        c.rim[i]:SetTexture(M .. "context-gold.tga")
        c.shadow[i] = frame:CreateTexture(nil, "BACKGROUND", nil, -3)
        c.shadow[i]:SetTexture(M .. "context-shadow.tga")
    end
    for i, point in pairs(CORNER_POINTS) do
        local mask = frame:CreateMaskTexture(nil, "BACKGROUND", nil, 1)
        mask:SetTexture(M .. "window-mask.tga", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        mask:SetSize(MASK_SIZE, MASK_SIZE); mask:SetPoint(point, frame, point)
        c.fill[i]:AddMaskTexture(mask)
        c.masks[i] = mask
    end
    c.body = c.fill[5]
    if options.header ~= false then
        -- The header strip is 298 texels of a 512px texture, cut as DockSkin.RoundedWindow cuts it.
        local header = Style.Slices(frame, "BACKGROUND", 3)
        for _, t in ipairs(header) do t:SetTexture(M .. "window-header.tga"); t:SetHeight(32) end
        header[1]:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1); header[1]:SetWidth(12); header[1]:SetTexCoord(0, 12 / 512, 0, 1)
        header[3]:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -1, -1); header[3]:SetWidth(12); header[3]:SetTexCoord(286 / 512, 298 / 512, 0, 1)
        header[2]:SetPoint("TOPLEFT", frame, "TOPLEFT", 13, -1); header[2]:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -13, -1)
        header[2]:SetTexCoord(12 / 512, 286 / 512, 0, 1)
        c.header = header
        local rule = frame:CreateTexture(nil, "BORDER")
        rule:SetColorTexture(.84, .70, .38, .22); rule:SetHeight(1)
        rule:SetPoint("TOPLEFT", frame, "TOPLEFT", 2, -32); rule:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -32)
        c.headerRule = rule
    end
    function c.Paint()
        local w, h = frame:GetWidth(), frame:GetHeight()
        if not (w and h) or w < 2 * WINDOW_CAP or h < 2 * WINDOW_CAP then return end
        local cap = WINDOW_CAP
        local xs, ys, uv = { 0, cap, w - cap, w }, { 0, cap, h - cap, h }, { 0, cap / 128, 1 - cap / 128, 1 }
        -- Match the shadow art's 32-unit top padding so its blur ends at zero alpha.
        local sx, sy = { -22, 12, w - 12, w + 22 }, { 32, -12, -h + 12, -h - 32 }
        local su, sv = { 0, 34 / 128, 94 / 128, 1 }, { 0, 44 / 128, 84 / 128, 1 }
        for row = 1, 3 do for col = 1, 3 do
            local i = (row - 1) * 3 + col
            local x, y, sw, sh = xs[col], ys[row], xs[col + 1] - xs[col], ys[row + 1] - ys[row]
            local fill = c.fill[i]
            fill:ClearAllPoints(); fill:SetPoint("TOPLEFT", frame, "TOPLEFT", x, -y); fill:SetSize(sw, sh)
            fill:SetTexCoord(x / TILE_SIZE, (x + sw) / TILE_SIZE, y / TILE_SIZE, (y + sh) / TILE_SIZE)
            local rim = c.rim[i]
            rim:ClearAllPoints(); rim:SetPoint("TOPLEFT", frame, "TOPLEFT", x, -y); rim:SetSize(sw, sh)
            rim:SetTexCoord(uv[col], uv[col + 1], uv[row], uv[row + 1])
            local shade = c.shadow[i]
            shade:ClearAllPoints(); shade:SetPoint("TOPLEFT", frame, "TOPLEFT", sx[col], sy[row])
            shade:SetSize(sx[col + 1] - sx[col], sy[row] - sy[row + 1])
            shade:SetTexCoord(su[col], su[col + 1], sv[row], sv[row + 1])
        end end
    end
    frame:HookScript("OnSizeChanged", c.Paint)
    c.Paint()
    return c
end

-- Header text: a 15px glyph (or icon file) and the title, left-aligned in the header strip.
function Style.WindowTitle(frame, glyph, text, iconFile)
    local icon = frame:CreateTexture(nil, "ARTWORK")
    icon:SetSize(15, 15); icon:SetPoint("TOPLEFT", frame, "TOPLEFT", 11, -9)
    if iconFile then SheetTexture(icon, iconFile)
    else Style.Glyph(icon, glyph); icon:SetVertexColor(unpack(Style.COLORS.accent)) end
    local title = Style.InspectorText(frame, 13, "title")
    title:SetPoint("TOPLEFT", frame, "TOPLEFT", 32, -9.5); title:SetText(text)
    return icon, title
end

-- The inspector's close button (default, hover and pressed faces).
function Style.InspectorClose(parent, callback)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(32, 32)
    local face = b:CreateTexture(nil, "ARTWORK"); face:SetAllPoints(b); b.Face = face
    local over, down = false, false
    local function paint() Style.Glyph(face, down and "close-pressed" or over and "close-hover" or "close-default") end
    b:SetScript("OnEnter", function() over = true; paint() end)
    b:SetScript("OnLeave", function() over, down = false, false; paint() end)
    b:SetScript("OnMouseDown", function() down = true; paint() end)
    b:SetScript("OnMouseUp", function() down = false; paint() end)
    b:SetScript("OnClick", callback)
    paint()
    return b
end

local function plateSlices(frame, file, sublevel)
    return Style.PaintSlices(Style.Slices(frame, "BACKGROUND", sublevel or 2), file, 7, 128, 128, 22, 32)
end

-- Inspector plate button: an optional leading glyph, a label and an optional trailing caret.
-- Width follows the label (at least options.minWidth).
function Style.PlateButton(parent, text, glyph, options)
    options = options or {}
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(80, 22)
    b.plateArt = plateSlices(b, M .. "plate-button.tga")
    b.glowArt = plateSlices(b, M .. "plate-button.tga", 3)
    for _, t in ipairs(b.glowArt) do t:SetBlendMode("ADD"); t:SetAlpha(.22); t:Hide() end
    b.Glyph = b:CreateTexture(nil, "ARTWORK"); b.Glyph:SetSize(14, 14); b.Glyph:SetPoint("LEFT", 7, 0)
    b.Glyph:SetVertexColor(unpack(Style.COLORS.accent))
    b.Label = Style.InspectorText(b, 10.5, "body")
    b.minWidth, b.tooltip = options.minWidth, options.tooltip
    if options.caret then
        b.Caret = b:CreateTexture(nil, "ARTWORK"); b.Caret:SetSize(10, 10); b.Caret:SetPoint("RIGHT", -7, 0)
        Style.Glyph(b.Caret, "down"); b.Caret:SetVertexColor(unpack(Style.COLORS.accent))
    end
    -- Compact plates sit on a section heading's line: 20 tall, a smaller glyph, tighter padding.
    local labelLeft, labelRight = 25, 8
    function b:SetLabel(label, glyphName)
        self.Label:SetText(label or "")
        if glyphName then self.Glyph:Show(); if not Style.Glyph(self.Glyph, glyphName) then SheetTexture(self.Glyph, glyphName); SheetCoord(self.Glyph, 0, 1, 0, 1) end
        elseif glyphName == false then self.Glyph:Hide() end
        local left = self.Glyph:IsShown() and labelLeft or 8
        local right = self.Caret and 21 or labelRight
        self.Label:ClearAllPoints(); self.Label:SetPoint("LEFT", left, 0); self.Label:SetWidth(0)
        local width = math.max(self.minWidth or 0, left + (tonumber((self.Label:GetStringWidth())) or 0) + right)
        self:SetWidth(width)
        self.Label:SetWidth(width - left - right + 1)
    end
    function b:SetCompact()
        self:SetHeight(20); Style.InspectorFont(self.Label, 10, "body")
        self.Glyph:SetSize(11, 11); self.Glyph:ClearAllPoints(); self.Glyph:SetPoint("LEFT", 6, 0)
        labelLeft, labelRight = 20, 7
        self:SetLabel(self.Label:GetText())
    end
    function b:SetToggled(on)
        self.toggled = on and true or false
        self.Label:SetTextColor(unpack(on and Style.COLORS.title or Style.COLORS.body))
    end
    b:SetScript("OnEnter", function(self)
        Style.ShowSlices(self.glowArt, self:IsEnabled())
        if self.tooltip then
            GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:SetText(self.Label:GetText(), 1, 1, 1)
            GameTooltip:AddLine(self.tooltip, .82, .82, .82, true); GameTooltip:Show()
        end
    end)
    b:SetScript("OnLeave", function(self) Style.ShowSlices(self.glowArt, false); if GameTooltip:IsOwned(self) then GameTooltip:Hide() end end)
    b:SetScript("OnMouseDown", function(self) if self:IsEnabled() then for _, t in ipairs(self.plateArt) do t:SetAlpha(.75) end end end)
    b:SetScript("OnMouseUp", function(self) for _, t in ipairs(self.plateArt) do t:SetAlpha(1) end end)
    b:SetScript("OnEnable", function(self) self:SetAlpha(1) end)
    b:SetScript("OnDisable", function(self) self:SetAlpha(.45); Style.ShowSlices(self.glowArt, false) end)
    b:SetLabel(text, glyph or false)
    return b
end

-- Small square inspector icon button. Toggled lights its plate and turns its glyph gold.
function Style.IconButton(parent, glyph, size, tooltip, body)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(size or 22, size or 22)
    b.plateArt = plateSlices(b, M .. "plate-icon.tga")
    b.litArt = plateSlices(b, M .. "plate-icon.tga", 3)
    for _, t in ipairs(b.litArt) do t:SetBlendMode("ADD"); t:SetAlpha(.3); t:Hide() end
    b.Glyph = b:CreateTexture(nil, "ARTWORK"); b.Glyph:SetSize(14, 14); b.Glyph:SetPoint("CENTER")
    if glyph then Style.Glyph(b.Glyph, glyph) end
    b.tooltip, b.body = tooltip, body
    function b:SetToggled(on)
        self.toggled = on and true or false
        self.Glyph:SetVertexColor(unpack(on and Style.COLORS.title or Style.COLORS.accent))
        Style.ShowSlices(self.litArt, on)
    end
    b:SetScript("OnEnter", function(self)
        self.Glyph:SetVertexColor(1, .9, .55)
        if self.tooltip then
            GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:SetText(self.tooltip, 1, 1, 1)
            if self.body then GameTooltip:AddLine(self.body, .82, .82, .82, true) end
            GameTooltip:Show()
        end
    end)
    b:SetScript("OnLeave", function(self) self:SetToggled(self.toggled); if GameTooltip:IsOwned(self) then GameTooltip:Hide() end end)
    b:SetScript("OnMouseDown", function(self) self.Glyph:SetPoint("CENTER", 0, -1) end)
    b:SetScript("OnMouseUp", function(self) self.Glyph:SetPoint("CENTER", 0, 0) end)
    b:SetToggled(false)
    return b
end

-- The inspector's slider: a dark channel, a gold fill up to the handle, and a diamond that brightens
-- under the pointer and while held. slider.tga (tools/build_catalogue_slider_art.py) holds its parts
-- at 4 texels a unit. A drag moves in whole steps, with the value in a bubble over the handle;
-- SetValue can also rest between steps. Pressing the diamond only picks it up, and pressing
-- elsewhere brings it there first. The pointer is read against where the slider was when it was
-- pressed, so a slider that moves during the drag cannot change its own value.
-- options: min, max, step, format (the value's text), tooltip (heading), body (format of the value's
-- text), onStart, onChange(value) and onStop.
local SLIDER_ART, SLIDER_UNITS, SLIDER_INSET, SLIDER_HANDLE = M .. "slider.tga", 32, 7, 16
function Style.Slider(parent, width, options)
    local s = CreateFrame("Frame", nil, parent)
    s:SetSize(width, 19); s:EnableMouse(true)
    local low, high, step = options.min, options.max, options.step
    local travel = width - 2 * SLIDER_INSET
    local value, over, drag = low, false, nil
    local function crop(texture, x, y, w, h)
        texture:SetTexCoord(x / SLIDER_UNITS, (x + w) / SLIDER_UNITS, y / SLIDER_UNITS, (y + h) / SLIDER_UNITS)
    end
    local function art(layer, x, y, w, h)
        local texture = s:CreateTexture(nil, layer)
        texture:SetTexture(SLIDER_ART); texture:SetSize(w, h); crop(texture, x, y, w, h)
        return texture
    end
    local left, middle, right = art("BACKGROUND", 0, 0, 4, 7), art("BACKGROUND", 4, 0, 24, 7), art("BACKGROUND", 28, 0, 4, 7)
    left:SetPoint("LEFT"); right:SetPoint("RIGHT")
    middle:SetPoint("TOPLEFT", left, "TOPRIGHT"); middle:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT")
    s.Fill = s:CreateTexture(nil, "BORDER"); s.Fill:SetHeight(3); s.Fill:SetPoint("LEFT", 2, 0)
    s.Fill:SetColorTexture(1, 1, 1, 1)
    s.Fill:SetGradientAlpha("HORIZONTAL", 110 / 255, 82 / 255, 38 / 255, 1, 217 / 255, 178 / 255, 90 / 255, 1)
    s.Handle = art("ARTWORK", 0, 16, SLIDER_HANDLE, SLIDER_HANDLE)
    local bubble = CreateFrame("Frame", nil, s)
    s.Bubble = bubble
    Style.Surface(bubble, "popup"); bubble:SetSize(44, 20); bubble:SetPoint("BOTTOM", s.Handle, "TOP", 0, 1)
    bubble.Label = Style.InspectorText(bubble, 11, "title"); bubble.Label:SetPoint("CENTER")
    bubble:Hide()
    local function handleAt() return SLIDER_INSET + (value - low) / (high - low) * travel end
    local function paint()
        local at = handleAt()
        s.Fill:SetWidth(at - 2)
        s.Handle:SetPoint("CENTER", s, "LEFT", at, 0)
        bubble.Label:SetText(options.format:format(value))
    end
    local function light() crop(s.Handle, (over or drag) and SLIDER_HANDLE or 0, 16, SLIDER_HANDLE, SLIDER_HANDLE) end
    local function follow()
        local x = GetCursorPosition()
        if x == drag.x then return end
        drag.x = x
        local at = (x / drag.scale - drag.left - drag.grab - SLIDER_INSET) / travel * (high - low)
        local wanted = math.max(low, math.min(high, low + math.floor(at / step + .5) * step))
        if wanted ~= value then value = wanted; paint(); options.onChange(value) end
    end
    local function stop()
        if not drag then return end
        drag = nil
        s:SetScript("OnUpdate", nil); bubble:Hide(); light()
        options.onStop()
    end
    s:SetScript("OnMouseDown", function(self, button)
        if button ~= "LeftButton" or drag then return end
        if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
        options.onStart()
        local x, scale, edge = GetCursorPosition(), self:GetEffectiveScale(), self:GetLeft() or 0
        local grab = x / scale - edge - handleAt()
        local held = math.abs(grab) <= SLIDER_HANDLE / 2
        drag = { scale = scale, left = edge, grab = held and grab or 0, x = held and x or nil }
        -- A new parent hands its layer down, so the bubble takes its own again on every press.
        bubble:SetFrameStrata("TOOLTIP"); bubble:Show(); light()
        self:SetScript("OnUpdate", function()
            if IsMouseButtonDown("LeftButton") then follow() else stop() end
        end)
        follow()
    end)
    -- The pointer may have moved since the last frame, so it is read once more.
    s:SetScript("OnMouseUp", function(_, button)
        if button == "LeftButton" and drag then follow(); stop() end
    end)
    s:SetScript("OnEnter", function(self)
        over = true; light()
        if drag then return end
        GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:SetText(options.tooltip, 1, 1, 1)
        GameTooltip:AddLine(options.body:format(options.format:format(value)), .82, .82, .82, true)
        GameTooltip:Show()
    end)
    s:SetScript("OnLeave", function(self)
        over = false; light()
        if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
    end)
    s:SetScript("OnHide", function() over = false; stop(); light() end)
    -- A held handle keeps the drag's value.
    function s:SetValue(newValue)
        if drag then return end
        value = math.max(low, math.min(high, tonumber(newValue) or low))
        paint()
    end
    paint(); light()
    return s
end

-- Section heading: an uppercase gold label, then a rule to the heading's right edge. A caller
-- may end the rule earlier (SetRuleEnd), e.g. at controls sharing the heading's line.
function Style.Section(parent, text)
    local s = CreateFrame("Frame", nil, parent)
    s:SetSize(200, 13)
    s.Label = Style.InspectorText(s, 10, "accent"); s.Label:SetPoint("LEFT")
    s.Rule = s:CreateTexture(nil, "BORDER"); s.Rule:SetColorTexture(unpack(Style.COLORS.rule)); s.Rule:SetHeight(1)
    function s:SetHeading(value)
        self.Label:SetText(value and tostring(value):upper() or "")
        self:SetRuleEnd(nil)
    end
    function s:SetRuleEnd(frame, offset)
        self.Rule:ClearAllPoints()
        self.Rule:SetPoint("LEFT", self.Label, "RIGHT", 8, 0)
        if frame then self.Rule:SetPoint("RIGHT", frame, "LEFT", offset or -7, 0)
        else self.Rule:SetPoint("RIGHT", self, "RIGHT", 0, 0) end
    end
    s:SetHeading(text)
    return s
end
function Style.Rule(parent, layer)
    local t = parent:CreateTexture(nil, layer or "BORDER")
    t:SetColorTexture(unpack(Style.COLORS.rule)); t:SetHeight(1)
    return t
end

-- Row hover and selection art: the inspector's rounded hover wash and a gold highlight (a wash
-- that fades from the left with an accent bar), both painted as 3-slices.
function Style.RowArt(frame)
    local hover = Style.PaintSlices(Style.Slices(frame, "BACKGROUND", 1), M .. "row-hover.tga", 4, 128, 128, 22, 32)
    local selected = Style.PaintSlices(Style.Slices(frame, "BACKGROUND", 2), M .. "row-highlight.tga", 4, 128, 128, 22, 32)
    Style.ShowSlices(hover, false); Style.ShowSlices(selected, false)
    return hover, selected
end

-- Thin gold scrollbar from DockSkin's compact popovers. The caller owns the scrolled value;
-- Sync only reflects it, and dragging reports through onChange.
function Style.ThinBar(parent, onChange)
    local bar = CreateFrame("Slider", nil, parent)
    bar:SetWidth(4); bar:SetOrientation("VERTICAL"); bar:SetValueStep(1); bar:SetMinMaxValues(0, 0)
    if bar.SetObeyStepOnDrag then bar:SetObeyStepOnDrag(false) end
    local track = bar:CreateTexture(nil, "BACKGROUND"); track:SetAllPoints(bar); track:SetColorTexture(0, 0, 0, .55)
    bar:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
    local thumb = bar:GetThumbTexture()
    local idle, lit = { 184 / 255, 138 / 255, 44 / 255, 1 }, { 214 / 255, 178 / 255, 98 / 255, 1 }
    if thumb then thumb:SetVertexColor(unpack(idle)); thumb:SetSize(4, 24) end
    local quiet = false
    bar:SetScript("OnValueChanged", function(_, value) if not quiet and onChange then onChange(value) end end)
    bar:SetScript("OnEnter", function() if thumb then thumb:SetVertexColor(unpack(lit)) end end)
    bar:SetScript("OnLeave", function() if thumb then thumb:SetVertexColor(unpack(idle)) end end)
    function bar:Sync(value, range, view)
        quiet = true
        range = math.max(0, tonumber(range) or 0)
        self:SetMinMaxValues(0, range)
        local total = (tonumber(view) or 0) + range
        if thumb then thumb:SetSize(4, math.min(view, math.max(24, view * view / math.max(1, total)))) end
        self:SetValue(math.max(0, math.min(range, tonumber(value) or 0)))
        self:SetShown(range > .5)
        quiet = false
    end
    bar:Hide()
    return bar
end

-- The grid's silver MinimalScrollBar without its step arrows, for a plain ScrollFrame. Same
-- contract as ThinBar: the caller owns the scrolled value, Sync reflects it, and dragging the
-- thumb or paging the track reports through onChange. Falls back to ThinBar without the template.
function Style.SilverBar(parent, onChange)
    local ok, bar = pcall(CreateFrame, "EventFrame", nil, parent, "MinimalScrollBar")
    if not ok or not bar then ok, bar = pcall(CreateFrame, "Frame", nil, parent, "MinimalScrollBar") end
    local event = ScrollBarMixin and ScrollBarMixin.Event and ScrollBarMixin.Event.OnScroll
    if not (ok and bar and bar.Track and bar.SetScrollPercentage and bar.RegisterCallback and event) then
        if ok and bar then bar:Hide() end
        return Style.ThinBar(parent, onChange)
    end
    -- The track normally stops 19 units short of each end for the arrows; it spans the bar here.
    for _, stepper in ipairs({ bar.Back, bar.Forward }) do
        if stepper then stepper:Hide(); stepper:EnableMouse(false) end
    end
    bar.Track:ClearAllPoints(); bar.Track:SetPoint("TOP", bar, "TOP"); bar.Track:SetPoint("BOTTOM", bar, "BOTTOM")
    bar:SetWidth(8)
    local quiet, range = false, 0
    bar:RegisterCallback(event, function(_, percentage)
        if not quiet and onChange then onChange((tonumber(percentage) or 0) * range) end
    end, bar)
    function bar:Sync(value, newRange, view)
        range = math.max(0, tonumber(newRange) or 0)
        view = math.max(0, tonumber(view) or 0)
        quiet = true
        self:SetVisibleExtentPercentage(view + range > 0 and view / (view + range) or 1)
        if self.SetPanExtentPercentage then self:SetPanExtentPercentage(range > 0 and math.min(1, 48 / range) or 0) end
        self:SetScrollPercentage(range > 0 and math.max(0, math.min(1, (tonumber(value) or 0) / range)) or 0, true)
        quiet = false
        self:SetShown(range > .5)
    end
    bar:Hide()
    return bar
end

-- SearchBoxTemplate in the inspector field: its template art, magnifier and clear icon are
-- replaced. The template re-tints its own magnifier on every focus change, so it is hidden and
-- the inspector glyph drawn instead; the clear button keeps the template's behaviour.
function Style.SearchField(box)
    for _, key in ipairs({ "Left", "Middle", "Right" }) do
        local region = box[key]
        if (type(region) == "table" or type(region) == "userdata") and region.Hide then region:Hide() end
    end
    box.fieldArt = Style.Slices(box, "BACKGROUND", 1)
    local function paint()
        Style.PaintSlices(box.fieldArt, M .. (box.HasFocus and box:HasFocus() and "field-focus.tga" or "field.tga"), 6, 65, 128, 21, 32)
    end
    paint()
    Style.InspectorFont(box, 11.5, "white")
    box:SetTextInsets(27, 24, 0, 0)
    local template = box.searchIcon
    if (type(template) == "table" or type(template) == "userdata") and template.Hide then template:Hide() end
    box.Glyph = box:CreateTexture(nil, "OVERLAY")
    box.Glyph:SetSize(13, 13); box.Glyph:SetPoint("LEFT", 9, 0)
    Style.Glyph(box.Glyph, "search"); box.Glyph:SetVertexColor(.81, .77, .67)
    local instructions = box.Instructions
    if (type(instructions) == "table" or type(instructions) == "userdata") and instructions.SetFont then
        Style.InspectorFont(instructions, 11.5, "dim"); instructions:SetJustifyH("LEFT")
        instructions:ClearAllPoints(); instructions:SetPoint("LEFT", 27, 0); instructions:SetPoint("RIGHT", -24, 0)
    end
    local clear = box.clearButton
    if (type(clear) == "table" or type(clear) == "userdata") and clear.ClearAllPoints then
        clear:ClearAllPoints(); clear:SetPoint("RIGHT", -4, 0)
        local icon = clear.texture
        if (type(icon) == "table" or type(icon) == "userdata") and icon.SetVertexColor then
            Style.Glyph(icon, "x"); icon:SetVertexColor(unpack(Style.COLORS.cream)); icon:SetSize(12, 12)
        end
    end
    box:HookScript("OnEditFocusGained", paint)
    box:HookScript("OnEditFocusLost", paint)
    Style.TypedControls(box)
end
