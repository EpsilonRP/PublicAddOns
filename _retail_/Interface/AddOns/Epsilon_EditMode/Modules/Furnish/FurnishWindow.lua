local _, E = ...
-- Packed images are drawn from their sprite sheet (the Catalogue's Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = E.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
local function SheetCoord(texture, ...) local s = E.Sheets; if s then return s.TexCoord(texture, ...) end return texture:SetTexCoord(...) end
-- The Furnish WMO window, beside the Inspector and in its style: the WMO it furnishes, the doodad
-- sets to tick, how the furniture groups, and Furnish. It closes once its WMO is no longer selected.
-- State and requests live in FurnishWmo.lua; this file draws them.
local F, P = E.FurnishWmo, E.FurnishPlan
local Win = {}
E.FurnishWindow = Win
local Skin, Chips = E.DockSkin, E.BarChips
local Kit = E.LayoutsInspector.Kit
local WIDTH, INSET, BODY, ROW, ROWS = 330, 11, 308, 24, 8
local GLOW = 50 -- the Glow switch's width
local white, soft, muted, dim = { .937, .898, .812 }, { .812, .769, .671 }, { .663, .616, .518 }, { .549, .510, .439 }
local cyan = { .498, .863, .961 }
local function clean(value) return tostring(value or ""):gsub("|", "||"):gsub("%c", " ") end
local function place(frame, x, y) frame:ClearAllPoints(); frame:SetPoint("TOPLEFT", x, -y) end

-- A rounded box in the Inspector's tip colours: its mask filled, a white rim tinted.
local function box(parent, fill, rim)
    local f = CreateFrame("Frame", nil, parent)
    f.slices = {}
    for i = 1, 9 do
        local bg = f:CreateTexture(nil, "BACKGROUND"); bg:SetTexture(E.MEDIA .. "layouts/inspector-mask.tga")
        bg:SetVertexColor(unpack(fill))
        local edge = f:CreateTexture(nil, "BORDER"); SheetTexture(edge, E.MEDIA .. "layouts/inspector-rim-white.tga")
        edge:SetVertexColor(unpack(rim))
        f.slices[i] = { bg, edge }
    end
    function f:Paint()
        local w, h = self:GetWidth(), self:GetHeight()
        if self.boxWidth == w and self.boxHeight == h then return end
        self.boxWidth, self.boxHeight = w, h
        local xs, ys, uv = { 0, 8, w - 8, w }, { 0, 8, h - 8, h }, { 0, 12 / 128, 1 - 12 / 128, 1 }
        for row = 1, 3 do for col = 1, 3 do
            for _, t in ipairs(self.slices[(row - 1) * 3 + col]) do
                t:ClearAllPoints(); t:SetPoint("TOPLEFT", xs[col], -ys[row])
                t:SetSize(xs[col + 1] - xs[col], ys[row + 1] - ys[row]); SheetCoord(t, uv[col], uv[col + 1], uv[row], uv[row + 1])
            end
        end end
    end
    return f
end
-- A tip or warning: a box holding wrapped text. Fit sets its text and returns its height.
local function note(parent, fill, rim)
    local f = box(parent, fill, rim)
    f:SetWidth(BODY)
    f.Text = Kit.text(f, "", 8, -7, 10.5, BODY - 16, white)
    f.Text:SetWordWrap(true); f.Text:SetJustifyV("TOP")
    function f:Fit(text)
        if self.fitText ~= text then
            self.fitText = text
            self.Text:SetHeight(200); self.Text:SetText(text)
            local height = math.ceil(tonumber(self.Text:GetStringHeight()) or 14) + 1
            self.Text:SetHeight(height); self:SetHeight(height + 14); self:Paint()
        end
        return self:GetHeight()
    end
    return f
end
-- The progress bar's art is 128x8 with rounded ends 6 texels wide. Each bar is three slices, so the
-- ends keep that shape at the bar's 8 px height and only the middle stretches.
local BAR_ART, BAR_END = 128, 6
local function pill(parent, layer, file)
    local slices, edge = {}, BAR_END / BAR_ART
    for i, coords in ipairs({ { 0, edge }, { edge, 1 - edge }, { 1 - edge, 1 } }) do
        slices[i] = parent:CreateTexture(nil, layer); SheetTexture(slices[i], E.MEDIA .. file)
        slices[i]:SetHeight(8); SheetCoord(slices[i], coords[1], coords[2], 0, 1)
    end
    return slices
end
-- Lays a pill out `width` px from its parent's left. Narrower than its two ends, the ends share
-- the width; at 0 nothing shows.
local function stretchPill(slices, width)
    local cap = math.min(BAR_END, width / 2)
    for i, span in ipairs({ { 0, cap }, { cap, width - 2 * cap }, { width - cap, cap } }) do
        local t = slices[i]
        if span[2] > .01 then
            t:ClearAllPoints(); t:SetPoint("TOPLEFT", span[1], 0); t:SetWidth(span[2]); t:Show()
        else
            t:Hide()
        end
    end
end
local function face(b, surface, color)
    b.inspectorSurface = surface; b:RefreshSurface()
    if color then b.Label:SetTextColor(unpack(color)) end
end
local function ghost(b) b.inspectorGhost = true; b:RefreshSurface(); b.Label:SetTextColor(unpack(soft)) end

-- One row per doodad set: a checkbox, the name, its doodad count. The base set of a normal WMO
-- reads "Default, drawn by the WMO" with a house and can't be ticked.
local function makeRow(f, index)
    local row = CreateFrame("Button", nil, f.List)
    row:SetHeight(ROW); row:RegisterForClicks("LeftButtonUp")
    row.Selected = box(row, { 1, .82, 0, .1 }, { 1, .82, 0, .4 }); row.Selected:SetAllPoints()
    row.Hover = row:CreateTexture(nil, "BACKGROUND"); row.Hover:SetAllPoints(); row.Hover:SetColorTexture(1, 1, 1, .07)
    row.Check = row:CreateTexture(nil, "ARTWORK"); row.Check:SetSize(13, 13); row.Check:SetPoint("LEFT", 6, 0)
    SheetCoord(row.Check, 0, 13 / 16, 0, 13 / 16)
    row.House = Kit.glyph(row, "house", 12, 6); row.House:SetVertexColor(unpack(muted))
    row.Name = Kit.text(row, "", 26, 0, 11, BODY - 80, white); row.Name:ClearAllPoints(); row.Name:SetPoint("LEFT", 26, 0)
    row.Count = Kit.text(row, "", 0, 0, 11, 60, muted); row.Count:SetFont("Fonts\\ARIALN.TTF", 11, "")
    row.Count:ClearAllPoints(); row.Count:SetPoint("RIGHT", -6, 0); row.Count:SetJustifyH("RIGHT")
    -- The row cuts a long set name; its tooltip has the whole name.
    Skin.Tooltip(row, function() return row.Name:GetText() or "" end, nil, function() return row.nameCut == true end)
    row:SetScript("OnEnter", function(self) self.Hover:SetShown(self.tickable == true) end)
    row:SetScript("OnLeave", function(self) self.Hover:Hide() end)
    row:SetScript("OnClick", function(self) if self.tickable then F.Toggle(self.index) end end)
    row.Hover:Hide()
    f.rows[index] = row
    return row
end
local function bindRow(row, set, state, view, width)
    local copy = state.source and state.source.copy
    local held = false
    for _, index in ipairs(state.holding and state.holding.held or {}) do if index == set.index then held = true end end
    local base = set.base and not copy
    local ticked = view.ticked[set.index] == true
    row.index, row.tickable = set.index, not base and not held and not view.run and not view.gone
    row:SetWidth(width)
    row.House:SetShown(base); row.Check:SetShown(not base)
    SheetTexture(row.Check, E.MEDIA .. "layouts/inspector-" .. (ticked and "check-on" or "check") .. ".tga")
    SheetCoord(row.Check, 0, 13 / 16, 0, 13 / 16)
    row.Selected:SetShown(ticked); row.Selected:SetSize(width, ROW); row.Selected:Paint()
    local name = clean(base and (set.name .. ", drawn by the WMO") or set.name)
    if row.boundName ~= name or row.boundWidth ~= width then
        row.boundName, row.boundWidth = name, width
        row.Name:SetWidth(0); row.Name:SetText(name)
        row.nameCut = row.Name:GetStringWidth() > width - 96
    end
    row.Name:SetTextColor(unpack((base or held) and dim or white))
    -- The name stops short of the count column.
    row.Name:SetWidth(width - 96)
    row.Count:SetText(held and "placed" or tostring(set.count))
    row:SetAlpha(held and .75 or 1)
    if not row.tickable then row.Hover:Hide() end
end

function Win.Ensure()
    if Win.frame then return Win.frame end
    local parent = E.LayoutFrames and E.LayoutFrames.Ensure() or UIParent
    local f = CreateFrame("Frame", "EpsilonEditModeFurnish", parent)
    Win.frame, F.frame = f, f
    f:SetSize(WIDTH, 300); f:SetFrameStrata("HIGH"); f:SetToplevel(true); f:SetClampedToScreen(true)
    f:EnableMouse(true); f:SetMovable(true)
    f.Chrome = Skin.RoundedWindow(f, { header = true, resize = true })
    f.rule = f:CreateTexture(nil, "BORDER"); f.rule:SetColorTexture(.84, .70, .38, .22); f.rule:SetHeight(1)
    f.rule:SetPoint("TOPLEFT", 2, -32); f.rule:SetPoint("TOPRIGHT", -2, -32)
    f.Icon = Kit.glyph(f, "chair", 14, 10); f.Icon:ClearAllPoints(); f.Icon:SetPoint("TOPLEFT", 10, -9.5)
    f.Icon:SetVertexColor(unpack(Kit.gold))
    f.Title = Kit.text(f, "Furnish WMO", 31, -8.5, 13, 250, { 1, .82, 0 }); f.Title:SetHeight(16)
    f.Close = Skin.Close(f, function() F.Close() end); f.Close:ClearAllPoints(); f.Close:SetPoint("TOPRIGHT", -1.5, 0)
    f.Close:SetFrameLevel(f:GetFrameLevel() + 4)
    local drag = CreateFrame("Button", nil, f)
    drag:SetPoint("TOPLEFT", 6, -2); drag:SetPoint("TOPRIGHT", -32, -2); drag:SetHeight(28)
    drag:SetFrameLevel(f:GetFrameLevel() + 2); drag:RegisterForDrag("LeftButton")
    local function stop() if f.moving then f:StopMovingOrSizing(); f.moving = nil end end
    drag:SetScript("OnDragStart", function() if not InCombatLockdown() then f.moving = true; f:StartMoving() end end)
    drag:SetScript("OnDragStop", stop); f:HookScript("OnHide", stop)
    -- The WMO it furnishes, by name and IDs.
    f.Name = Kit.text(f, "", INSET, -39, 12, BODY, white)
    f.Meta = Kit.text(f, "", INSET, -55, 10.5, BODY, muted)
    f.Gone = note(f, { 1, .541, .235, .08 }, { 1, .588, .314, .45 })
    f.Problem = note(f, { 1, .541, .235, .08 }, { 1, .588, .314, .45 })
    f.Tip = note(f, { 1, .82, 0, .07 }, { 1, .82, 0, .3 })
    -- The Inspector's section notes are 85 wide; "Tick one or more" needs more.
    f.SetsHeading = Kit.section(f, "SETS", "Tick one or more", BODY); f.SetsHeading.note:SetWidth(BODY / 2)
    f.Well = Kit.well(f, BODY, ROW * 4 + 4, { 0, 0, 0, .45 }, false)
    f.Scroll = CreateFrame("ScrollFrame", nil, f.Well); f.Scroll:SetPoint("TOPLEFT", 2, -2); f.Scroll:SetWidth(BODY - 4)
    f.List = CreateFrame("Frame", nil, f.Scroll); f.List:SetSize(BODY - 4, ROW); f.Scroll:SetScrollChild(f.List)
    Skin.ScrollFrame(f.Scroll, f.List, { step = ROW }); f.rows = {}
    f.Eye = Kit.glyph(f, "eye", 13, 0); f.Eye:SetVertexColor(unpack(cyan))
    f.EyeText = Kit.text(f, "Selected sets are previewed on the WMO.", 0, 0, 10.5, BODY - 20, muted)
    f.EyeText:SetWordWrap(true); f.EyeText:SetJustifyV("TOP")
    -- The Glow switch, at the end of the eye line: native edge glow on otherwise solid models.
    f.Glow = CreateFrame("Button", nil, f); f.Glow:SetSize(GLOW, 16); f.Glow:RegisterForClicks("LeftButtonUp")
    f.Glow.Check = f.Glow:CreateTexture(nil, "ARTWORK"); f.Glow.Check:SetSize(13, 13); f.Glow.Check:SetPoint("LEFT", 0, 0)
    f.Glow.Label = Kit.text(f.Glow, "Glow", 0, 0, 10.5, GLOW - 18, soft)
    f.Glow.Label:ClearAllPoints(); f.Glow.Label:SetPoint("LEFT", 18, 0)
    f.Glow:SetScript("OnClick", function() F.SetPreviewGlow(not F.PreviewGlow()) end)
    Skin.Tooltip(f.Glow, "Preview glow",
        "Shows the preview doodads with a glow. Turn it off to see them as they'll look once placed.")
    f.Skipped = note(f, { 1, .541, .235, .08 }, { 1, .588, .314, .45 }); f.Skipped:EnableMouse(true)
    Skin.Tooltip(f.Skipped, function() return f.skippedTitle or "" end, function() return f.skippedNames or "" end)
    f.Big = note(f, { 1, .541, .235, .08 }, { 1, .588, .314, .45 })
    f.GroupHeading = Kit.section(f, "GROUP", nil, BODY)
    f.Switch = {}
    local modes = { { "wmo", "With the WMO" }, { "own", "Own group" }, { "none", "No group" } }
    local segment = BODY / 3
    for i, mode in ipairs(modes) do
        local b = Chips.Button(f, mode[2], 0, 0, segment, function() F.SetGroup(mode[1]) end,
            { height = 23, kind = "segment", fontSize = 10.5, center = true })
        Kit.labelFont(b.Label, 10.5); b.Label:ClearAllPoints(); b.Label:SetPoint("CENTER"); b.Label:SetWidth(segment - 6)
        b.mode = mode[1]; f.Switch[i] = b
    end
    -- "With the WMO" is off for a WMO this player can't change, and its tooltip says why.
    f.GroupHeading.note:SetWidth(BODY / 2)
    Skin.Tooltip(f.Switch[1], "With the WMO", F.JoinReason, function(self) return self.locked == true end)
    -- The footer: what will be placed, Cancel and Furnish; while furnishing, its progress and Stop.
    f.FootRule = f:CreateTexture(nil, "BORDER"); f.FootRule:SetColorTexture(.84, .70, .38, .18); f.FootRule:SetHeight(1)
    f.Count = Kit.text(f, "", INSET, 0, 10.5, 150, muted)
    f.Go = Kit.button(f, "Furnish", 60, function() F.Furnish() end)
    face(f.Go, "button-gold", { .106, .075, .043 })
    f.Go.Icon = Kit.glyph(f.Go, "chair", 13, 7); f.Go.Icon:SetVertexColor(.106, .075, .043)
    f.Cancel = Kit.button(f, "Cancel", 40, function() F.Close() end); ghost(f.Cancel); f.Cancel:FitLabel()
    f.ProgressName = Kit.text(f, "", INSET, 0, 10.5, BODY - 80, white)
    f.ProgressCount = Kit.text(f, "", 0, 0, 11, 80, muted); f.ProgressCount:SetFont("Fonts\\ARIALN.TTF", 11, "")
    f.ProgressCount:SetJustifyH("RIGHT")
    f.Bar = CreateFrame("Frame", nil, f); f.Bar:SetSize(BODY, 8)
    f.Bar.Track = pill(f.Bar, "BACKGROUND", "layouts/inspector-progress.tga"); stretchPill(f.Bar.Track, BODY)
    f.Bar.Fill = pill(f.Bar, "ARTWORK", "layouts/inspector-progress-fill.tga")
    f.StopRemove = Kit.button(f, "Stop and remove", 60, function() F.Stop(true) end); ghost(f.StopRemove); f.StopRemove:FitLabel()
    f.Stop = Kit.button(f, "Stop", 40, function() F.Stop(false) end); face(f.Stop, "button-red", { 1, .561, .502 })
    f.Stop.Icon = Kit.glyph(f.Stop, "stop", 11, 7); f.Stop.Icon:SetVertexColor(1, .561, .502)
    f.Stop.Label:ClearAllPoints(); f.Stop.Label:SetPoint("LEFT", 22, 0); f.Stop:SetWidth(22 + f.Stop.Label:GetStringWidth() + 9)
    -- Replacing a set the WMO holds asks first.
    f.Ask = box(f, { .071, .055, .035, .97 }, { .84, .70, .38, .6 })
    f.Ask:SetFrameLevel(f:GetFrameLevel() + 10); f.Ask:EnableMouse(true); f.Ask:SetWidth(250)
    f.Ask.Title = Kit.text(f.Ask, "", 10, -10, 12, 230, { 1, .82, 0 })
    f.Ask.Text = Kit.text(f.Ask, "", 10, -28, 10.5, 230, soft); f.Ask.Text:SetWordWrap(true); f.Ask.Text:SetJustifyV("TOP")
    f.Ask.Replace = Kit.button(f.Ask, "Replace", 40, function() F.Answer("replace") end)
    face(f.Ask.Replace, "button-gold", { .106, .075, .043 }); f.Ask.Replace:FitLabel()
    f.Ask.Both = Kit.button(f.Ask, "Add both", 40, function() F.Answer("add") end); f.Ask.Both:FitLabel()
    f.Ask.No = Kit.button(f.Ask, "Cancel", 40, function() F.Answer("cancel") end); ghost(f.Ask.No); f.Ask.No:FitLabel()
    local elapsed = 0
    f:SetScript("OnUpdate", function(_, delta)
        elapsed = elapsed + delta
        if elapsed >= .1 then elapsed = 0; Win.Refresh() end
    end)
    f:Hide()
    return f
end

-- Beside the Inspector, on whichever side has room.
local function position(f)
    local inspector = E.DockInspector and E.DockInspector.frame
    local layer = f:GetParent()
    f:ClearAllPoints()
    local left, top, right = inspector and inspector:IsShown() and inspector:GetLeft(), inspector and inspector:GetTop(),
        inspector and inspector:GetRight()
    if not (left and top and right and layer) then f:SetPoint("CENTER", layer or UIParent, "CENTER"); return end
    local scale = inspector:GetEffectiveScale() / layer:GetEffectiveScale()
    local x = left * scale - WIDTH - 12
    if x < 10 then x = right * scale + 12 end
    f:SetPoint("TOPLEFT", layer, "BOTTOMLEFT", x, top * scale)
end
function Win.Show(reposition)
    local f = Win.Ensure()
    if reposition or not f:IsShown() then position(f) end
    f:Show(); f:Raise()
    Win.Refresh()
end
function Win.Hide() if Win.frame then Win.frame:Hide() end end

local function skippedText(skipped)
    local counts, order = {}, {}
    for _, item in ipairs(skipped) do
        local name = item.name or "Unnamed model"
        if not counts[name] then counts[name] = 0; order[#order + 1] = name end
        counts[name] = counts[name] + 1
    end
    local lines = {}
    for i, name in ipairs(order) do
        if i > 15 then lines[#lines + 1] = ("and %d more"):format(#order - 15); break end
        lines[#lines + 1] = counts[name] > 1 and ("%s (%d)"):format(name, counts[name]) or name
    end
    return table.concat(lines, "\n")
end

function Win.Refresh()
    local f = Win.frame
    local view = F.view
    if not f then return end
    if not view then f:Hide(); return end
    local state, run, t = F.State(view), view.run, view.target
    local busy = run ~= nil
    -- A run ends with Stop or Stop and remove, not by closing the window.
    if f.Close:IsEnabled() == busy then f.Close:SetEnabled(not busy) end
    local y = 39
    local meta = "Entry " .. clean(t.entry) .. " · GUID " .. clean(t.spawn)
    if t.source.copy and t.source.fileID then meta = meta .. " · copy of file " .. t.source.fileID end
    local holding = state.holding
    if holding and #holding.names > 0 then meta = meta .. " · furnished with " .. clean(table.concat(holding.names, ", ")) end
    -- A long WMO name, or the sets it holds, wrap and move the rest of the window down.
    local name = E.ObjectRecords.ShownName(t.fileID, t.name ~= "" and t.name or ("GUID " .. t.spawn))
    place(f.Name, INSET, y); y = y + Kit.wrapped(f.Name, clean(name), 16)
    place(f.Meta, INSET, y); y = y + Kit.wrapped(f.Meta, meta, 16)
    Chips.SetShown(f.Gone, view.gone == true)
    if view.gone then
        place(f.Gone, INSET, y + 4)
        y = y + 4 + f.Gone:Fit("|cffffb36bThis building is gone|r or too far away, so it can't be furnished.")
    end
    -- A group read that failed says so while it is tried again, instead of a silent grey Furnish.
    local problem = not view.gone and state.problem
    Chips.SetShown(f.Problem, problem and true or false)
    if problem then
        place(f.Problem, INSET, y + 4)
        local head, rest = problem:match("^(.-%.)%s+(.+)$")
        y = y + 4 + f.Problem:Fit(head and ("|cffffb36b" .. head .. "|r " .. rest) or ("|cffffb36b" .. problem .. "|r"))
    end
    Chips.SetShown(f.Tip, t.source.copy == true)
    if t.source.copy then
        place(f.Tip, INSET, y + 4)
        y = y + 4 + f.Tip:Fit("|cffffd100Sets from the original.|r This copy's doodads were removed, so its sets are read from the WMO it was copied from. Default is offered too, since the copy draws none.")
    end
    f.SetsHeading:Refresh("SETS", "Tick one or more", false, y + 8); y = y + 25
    local sets = state.model and state.model.sets or {}
    local shown = math.max(1, math.min(ROWS, #sets))
    local height = shown * ROW + 4
    place(f.Well, INSET, y); f.Well:SetHeight(height); f.Well:Paint(); f.Scroll:SetHeight(height - 4)
    local width = BODY - 4 - (#sets > ROWS and 18 or 0)
    f.List:SetWidth(width); f.List:SetHeight(math.max(ROW, #sets * ROW))
    if f.Scroll.RefreshScroll then f.Scroll:RefreshScroll() end
    for i, set in ipairs(sets) do
        local row = f.rows[i] or makeRow(f, i)
        place(row, 0, (i - 1) * ROW); row:Show()
        bindRow(row, set, state, view, width)
    end
    for i = #sets + 1, #f.rows do f.rows[i]:Hide() end
    f.Well:SetAlpha(busy and .55 or 1)
    y = y + height + 6
    -- A selection the DLL can't draw whole is not previewed at all, and the eye line says so.
    local planned = run and run.plan or state.placed or {}
    local tooMany = #planned > P.PreviewLimit
    local eye = tooMany and ("Too many objects to preview (%d). Furnish still places them all."):format(#planned)
        or "Selected sets are previewed on the WMO."
    -- The Glow switch shares the line while there is a preview to change.
    local glow = F.glowSupported == true and not tooMany
    Chips.SetShown(f.Glow, glow)
    local eyeWidth = BODY - 20 - (glow and GLOW + 6 or 0)
    if f.EyeText:GetWidth() ~= eyeWidth then f.EyeText:SetWidth(eyeWidth); f.EyeText.fitText = nil end
    if f.EyeText.fitText ~= eye then
        f.EyeText.fitText = eye
        f.EyeText:SetHeight(200); f.EyeText:SetText(eye)
        f.EyeText:SetHeight(math.ceil(tonumber(f.EyeText:GetStringHeight()) or 13) + 1)
        f.Eye:SetVertexColor(unpack(tooMany and muted or cyan))
    end
    f.Eye:ClearAllPoints(); f.Eye:SetPoint("TOPLEFT", INSET, -y - 1); place(f.EyeText, INSET + 19, y)
    if glow then
        local on = F.PreviewGlow()
        SheetTexture(f.Glow.Check, E.MEDIA .. "layouts/inspector-" .. (on and "check-on" or "check") .. ".tga")
        SheetCoord(f.Glow.Check, 0, 13 / 16, 0, 13 / 16)
        f.Glow.Label:SetTextColor(unpack(on and soft or muted))
        f.Glow:ClearAllPoints(); f.Glow:SetPoint("TOPRIGHT", -INSET, -(y - 1))
    end
    y = y + math.max(18, f.EyeText:GetHeight() + 4)
    local skipped, placed = state.skipped or {}, state.placed or {}
    Chips.SetShown(f.Skipped, #skipped > 0 and not busy)
    if #skipped > 0 and not busy then
        local one = #skipped == 1
        f.skippedTitle = one and "1 doodad will be skipped." or (#skipped .. " doodads will be skipped.")
        f.skippedNames = skippedText(skipped)
        place(f.Skipped, INSET, y)
        y = y + 6 + f.Skipped:Fit("|cffffb36b" .. f.skippedTitle .. "|r " .. (one
            and "It can't be spawned on this realm. Hover to see which model."
            or "They can't be spawned on this realm. Hover to see which models."))
    end
    Chips.SetShown(f.Big, state.big == true and not busy)
    if state.big and not busy then
        place(f.Big, INSET, y)
        y = y + 6 + f.Big:Fit(("|cffffb36b%d objects.|r A set this size takes a few seconds and fills the area's object count. You can stop it partway."):format(#placed))
    end
    -- A WMO this player can't change takes no pieces into its group: "With the WMO" is off, and
    -- the pieces get their own group unless No group is picked. A run shows the group it uses.
    local locked = not F.CanJoin(F.Record(t))
    local mode = run and not run.removeOnly and run.group and run.group.mode or F.GroupMode(view)
    f.GroupHeading:Refresh("GROUP", locked and "Not your WMO" or nil, false, y + 4); y = y + 21
    for i, b in ipairs(f.Switch) do
        place(b, INSET + (i - 1) * (BODY / 3), y)
        b.locked = b.mode == "wmo" and locked
        Chips.SetSelected(b, mode == b.mode)
        b.Label:SetTextColor(unpack(mode == b.mode and { 1, .82, 0 } or b.locked and muted or soft))
        Chips.SetEnabled(b, not busy and not b.locked)
    end
    y = y + 31
    f.FootRule:ClearAllPoints(); f.FootRule:SetPoint("TOPLEFT", 2, -y); f.FootRule:SetPoint("TOPRIGHT", -2, -y)
    local progress = run and run.total > 0
    for _, control in ipairs({ f.Count, f.Go, f.Cancel }) do Chips.SetShown(control, not progress) end
    for _, control in ipairs({ f.ProgressName, f.ProgressCount, f.Bar, f.StopRemove, f.Stop }) do Chips.SetShown(control, progress) end
    if progress then
        local done = #run.placed
        place(f.ProgressName, INSET, y + 8)
        -- Several set names wrap; the bar and the buttons move down to make room.
        local extra = Kit.wrapped(f.ProgressName, "Furnishing " .. clean(table.concat(run.names or {}, ", ")), 14) - 14
        f.ProgressCount:ClearAllPoints(); f.ProgressCount:SetPoint("TOPRIGHT", -INSET, -(y + 8))
        f.ProgressCount:SetText(("%d of %d"):format(done, run.total))
        place(f.Bar, INSET, y + 28 + extra)
        stretchPill(f.Bar.Fill, BODY * math.min(1, done / run.total))
        f.Stop:ClearAllPoints(); f.Stop:SetPoint("TOPRIGHT", -INSET, -(y + 42 + extra))
        f.StopRemove:ClearAllPoints(); f.StopRemove:SetPoint("RIGHT", f.Stop, "LEFT", -5, 0)
        Chips.SetEnabled(f.Stop, not run.stop); Chips.SetEnabled(f.StopRemove, not run.stop)
        y = y + 72 + extra
    else
        local entries = state.entries or {}
        f.Count:SetText(state.entries and P.CountText(#placed, #entries) or "")
        place(f.Count, INSET, y + 12)
        f.Go:SetText(state.big and "Furnish anyway" or "Furnish")
        f.Go.Label:ClearAllPoints(); f.Go.Label:SetPoint("LEFT", 24, 0); f.Go.Label:SetWidth(0)
        f.Go:SetWidth(24 + f.Go.Label:GetStringWidth() + 9)
        f.Go:ClearAllPoints(); f.Go:SetPoint("TOPRIGHT", -INSET, -(y + 8))
        f.Cancel:ClearAllPoints(); f.Cancel:SetPoint("RIGHT", f.Go, "LEFT", -5, 0)
        Chips.SetEnabled(f.Go, #placed > 0 and not busy and not view.gone and not state.reading and not view.ask)
        Chips.SetEnabled(f.Cancel, not busy)
        y = y + 38
    end
    local ask = view.ask
    Chips.SetShown(f.Ask, ask ~= nil and not busy)
    if ask and not busy then
        local titleHeight = Kit.wrapped(f.Ask.Title, "Replace " .. clean(ask.old) .. "?", 16)
        f.Ask.Text:ClearAllPoints(); f.Ask.Text:SetPoint("TOPLEFT", 10, -(12 + titleHeight))
        f.Ask.Text:SetHeight(200)
        f.Ask.Text:SetText(("Remove its %d objects and furnish %s in their place. Objects you added to the group yourself stay.")
            :format(ask.count, clean(ask.new)))
        local textHeight = math.ceil(tonumber(f.Ask.Text:GetStringHeight()) or 28) + 1
        f.Ask.Text:SetHeight(textHeight)
        local buttons = 12 + titleHeight + textHeight + 9
        f.Ask.Replace:ClearAllPoints(); f.Ask.Replace:SetPoint("TOPLEFT", 10, -buttons)
        f.Ask.Both:ClearAllPoints(); f.Ask.Both:SetPoint("LEFT", f.Ask.Replace, "RIGHT", 5, 0)
        f.Ask.No:ClearAllPoints(); f.Ask.No:SetPoint("LEFT", f.Ask.Both, "RIGHT", 5, 0)
        f.Ask:SetHeight(buttons + 32); f.Ask:Paint()
        f.Ask:ClearAllPoints(); f.Ask:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -INSET, 42)
    end
    if f:GetHeight() ~= y + 9 then f:SetHeight(y + 9) end
    f.Chrome:Paint(false)
end

F.Show, F.Hide, F.Refresh = Win.Show, Win.Hide, Win.Refresh
