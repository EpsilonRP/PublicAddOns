local _, E = ...
-- The edits to step back or forward through: the bar's History popover and the Gizmo Dial's Edit
-- panel each hold a list.
local List = {hosts={}}
E.HistoryList = List
local function timeline()
    local H, rows = E.History, {}
    H:SyncContext()
    for _, action in ipairs(H.undoStack) do rows[#rows+1] = action end
    for i = #H.redoStack, 1, -1 do rows[#rows+1] = H.redoStack[i] end
    return rows, #H.undoStack
end
List.Timeline = timeline
function List.Cancel() List.job = nil end
local function stop(reason)
    List.job = nil
    if reason and E.Feedback and E.Feedback.Warning then E.Feedback.Warning(reason) end
    List.Render()
    return false, reason
end
function List.Tick()
    local job, H = List.job, E.History
    if not job then return end
    local rows, position = timeline()
    if not E.ContextMatches(job.context) or #rows ~= #job.rows then return stop("History changed; choose the step again.") end
    for i, action in ipairs(rows) do if action ~= job.rows[i] then return stop("History changed; choose the step again.") end end
    if H.pending then return end -- Unknown results stay pending. Never resubmit.
    if job.waiting then
        if position ~= job.expected then return stop("The history action did not complete. The jump stopped.") end
        job.waiting = nil
    end
    if position == job.target then return stop() end
    local reason = H:Unavailable()
    if reason then
        -- A step can leave the selection settling for a moment. Only a wait that lasts ends the jump.
        job.blocked = (job.blocked or 0) + 1
        if job.blocked < 120 then return end
        return stop(reason)
    end
    job.blocked = nil
    local direction = position > job.target and "undo" or "redo"
    job.expected = position + (direction == "undo" and -1 or 1)
    job.waiting = true
    if not H:Run(direction) then return stop("That step can't be undone or redone right now.") end
end
function List.JumpTo(position)
    local rows, current = timeline()
    position = tonumber(position)
    if not position or position ~= math.floor(position) or position < 0 or position > #rows then return false end
    if List.job then return false, "A history jump is still in progress." end
    local reason = E.History:Unavailable()
    if reason then return stop(reason) end
    if position == current then return true end
    List.job = {rows=rows,target=position,context=E.GetOperationContext()}
    List.Tick()
    return List.job ~= nil or #E.History.undoStack == position
end
local function renderHost(f, rows, current, reason)
    for i, action in ipairs(rows) do
        local row = f.Rows[i]
        if not row then
            row = CreateFrame("Button",nil,f.Content);row:SetSize(274,23)
            row.Background=row:CreateTexture(nil,"BACKGROUND");row.Background:SetAllPoints()
            row.Mark=row:CreateTexture(nil,"BORDER");row.Mark:SetPoint("TOPLEFT");row.Mark:SetPoint("BOTTOMLEFT");row.Mark:SetWidth(3);row.Mark:SetColorTexture(1,.82,0,1)
            row.Rule=row:CreateTexture(nil,"BORDER");row.Rule:SetPoint("BOTTOMLEFT");row.Rule:SetPoint("BOTTOMRIGHT");row.Rule:SetHeight(1);row.Rule:SetColorTexture(.84,.7,.38,.12)
            E.BarChips.Glyph(row,"clock",14,8,0)
            row.Label=E.BarChips.Label(row,"",29,0,10.5,237);row.Label:ClearAllPoints();row.Label:SetPoint("LEFT",29,0)
            row:SetHighlightTexture("Interface/Buttons/WHITE8X8","ADD");row:GetHighlightTexture():SetAlpha(.06)
            row:SetScript("OnClick",function(self) if not InCombatLockdown() then List.JumpTo(self.position) end end)
            E.DockSkin.Tooltip(row, function() return row.action and row.action.label or "History" end,
                function() return E.History:Unavailable() or "Go to this step, in order." end)
            f.Rows[i] = row
        end
        row.position, row.action = i, action
        row:ClearAllPoints(); row:SetPoint("TOPLEFT",0,-(i-1)*23); row:Show()
        row.Label:SetText(tostring(action.label or "Edit object"):gsub("|","||"))
        row.Background:SetColorTexture(115/255,71/255,15/255,i==current and .7 or 0);row.Mark:SetShown(i==current);row.Rule:SetShown(i<#rows)
        row:SetEnabled(not reason and not List.job)
        row.Label:SetTextColor(unpack(i == current and {1,.82,0} or i > current and {143/255,133/255,112/255} or {236/255,226/255,201/255}))
    end
    -- A row past the timeline lets go of its step (history may have dropped it).
    for i = #rows+1, #f.Rows do f.Rows[i]:Hide(); f.Rows[i].action = nil end
    f.Content:SetHeight(math.max(23,#rows*23)); f.Empty:SetShown(#rows==0)
    f:SetHeight(78-f.historyRise+math.min(8,math.max(1,#rows))*23)
    if f.Scroll.RefreshScroll then f.Scroll:RefreshScroll() end
    f.Hotkeys:SetShown(not List.job and not reason)
    f.State:SetShown(List.job~=nil or reason~=nil)
    f.State:SetText(List.job and (E.History.pending and E.History.pending.uncertain and "Waiting for confirmation" or "Going to step "..List.job.target)
        or reason or "")
end
-- Draws every list on screen.
function List.Render()
    if #List.hosts == 0 then return end
    local rows, current = timeline()
    local reason = E.History:Unavailable()
    for _, f in ipairs(List.hosts) do
        if f:IsShown() or f == List.panel then renderHost(f, rows, current, reason) end
    end
end
function List.RenderKeys(f)
    f=f or List.panel;if not f or not f.Badges then return end
    for _,badge in ipairs(f.Badges) do
        local key=E.DockState.Key(badge.id)
        E.BarChips.SetText(badge.Label,key);badge:SetWidth(math.max(24,badge.Label:GetStringWidth()+10));badge:SetShown(key~="")
    end
    -- A long binding moves Redo along, so its word and key never sit on the Undo key.
    local undo,redo=f.Badges[1],f.Badges[2]
    local redoX=math.max(70,32+undo:GetWidth()+8)
    f.RedoLabel:ClearAllPoints();f.RedoLabel:SetPoint("TOPLEFT",redoX,-6)
    redo:ClearAllPoints();redo:SetPoint("TOPLEFT",redoX+30.5,-4.5)
end
-- Closing one list leaves a jump running while another is on screen.
local function cancelUnseen()
    for _, f in ipairs(List.hosts) do if f:IsVisible() then return end end
    List.Cancel()
end
-- Fills a 300 wide frame with the keys and the list, and sets its height. rise is how much higher
-- they start than in the History popover, which leaves 37 for its title.
function List.Fill(f, rise)
    rise = rise or 0
    f.Rows, f.historyRise = {}, rise
    List.hosts[#List.hosts+1] = f
    f.State=E.BarChips.Label(f,"",13,rise-43,10,274,{.65,.61,.54})
    -- The longest reason takes two lines, which end at the list below.
    f.State:SetWordWrap(true);f.State:SetHeight(24);f.State:SetJustifyV("TOP")
    f.Hotkeys=CreateFrame("Frame",nil,f);f.Hotkeys:SetSize(274,24);f.Hotkeys:SetPoint("TOPLEFT",13,rise-37)
    E.BarChips.Label(f.Hotkeys,"Undo",0,-6,10.5,nil,{.65,.61,.54})
    f.RedoLabel=E.BarChips.Label(f.Hotkeys,"Redo",70,-6,10.5,nil,{.65,.61,.54})
    -- The badges name the keys bound to Undo and Redo now (List.RenderKeys).
    f.Badges={}
    for i,key in ipairs({{"undo",32},{"redo",100.5}}) do
        local badge=CreateFrame("Frame",nil,f.Hotkeys);badge:SetPoint("TOPLEFT",key[2],-4.5);badge:SetSize(32,15)
        E.BarChips.Surface(badge,"keycap")
        local label=E.BarChips.Label(badge,"",0,0,11,nil,{242/255,230/255,200/255})
        label:SetFont("Fonts\\ARIALN.TTF",11,"");label:ClearAllPoints();label:SetPoint("CENTER")
        badge.id,badge.Label=key[1],label;f.Badges[i]=badge
    end
    f.Scroll=CreateFrame("ScrollFrame",nil,f,"BackdropTemplate"); f.Scroll:SetPoint("TOPLEFT",13,rise-67); f.Scroll:SetPoint("BOTTOMRIGHT",-13,11)
    f.Scroll:SetBackdrop({bgFile="Interface/Buttons/WHITE8X8",edgeFile="Interface/Buttons/WHITE8X8",edgeSize=1})
    f.Scroll:SetBackdropColor(0,0,0,.35);f.Scroll:SetBackdropBorderColor(.84,.7,.38,.25)
    f.Scroll:SetClipsChildren(true); f.Scroll:EnableMouseWheel(true)
    f.Content=CreateFrame("Frame",nil,f.Scroll); f.Content:SetSize(274,23); f.Scroll:SetScrollChild(f.Content)
    E.DockSkin.ScrollFrame(f.Scroll,f.Content,{step=46})
    f.Empty=E.BarChips.Label(f,"Nothing to undo yet",21,rise-73,10.5,258,{143/255,133/255,112/255})
    f.Refresh=List.Render
    f:SetScript("OnUpdate",function(self,elapsed)
        List.Tick(); self.elapsed=(self.elapsed or 0)+elapsed
        if self.elapsed>=.1 then self.elapsed=0; List.Render() end
    end)
    f:HookScript("OnHide",cancelUnseen)
end
-- The keys as bound now, and the list scrolled to the current step.
function List.ShowCurrent(f)
    List.RenderKeys(f); List.Render()
    local _,current=timeline()
    f.Scroll:SetVerticalScroll(math.max(0,(current-5)*23))
end
function List.Toggle(anchor)
    if not (E.History and E.BarMenus and E.BarChips) then return end
    local f = List.panel
    if not f then
        f = E.BarMenus.Popup("EpsilonEditModeHistoryList",300,162,"History"); List.panel=f
        List.Fill(f)
    end
    List.RenderKeys(); List.Render(); E.BarMenus.Toggle(f,anchor)
    local _,current=timeline()
    f.Scroll:SetVerticalScroll(math.max(0,(current-5)*23))
end
