local _, E = ...
local Keys={}
E.DockKeys=Keys
local function finish()
    if not Keys.frame then return end
    Keys.pending=nil;Keys.definition=nil;Keys.frame:Hide()
    if E.DockSettings then E.DockSettings.Refresh() end
end
Keys.Cancel=finish
local function apply(key)
    local d=Keys.definition
    if not d or InCombatLockdown() then return false end
    local ok,reason
    if Keys.kind=="full" then ok,reason=E.SetBinding(d.id,key)
    elseif Keys.kind=="modifier" then ok,reason=E.SetModifierBinding(d.id,key)
    else
        -- A click replaces the primary slot only. As the game's Key Bindings do, both keys are
        -- cleared and the new key bound before the second, so the second slot keeps its key
        -- whatever order the client lists a command's keys in.
        local first,second=GetBindingKey(d.command)
        if first then SetBinding(first) end
        if second then SetBinding(second) end
        ok=SetBinding(key,d.command)
        if ok and second and second~=key then SetBinding(second,d.command) end
        if not ok then
            if first then SetBinding(first,d.command) end
            if second then SetBinding(second,d.command) end
        end
        if ok then SaveBindings(GetCurrentBindingSet()) end
        reason="The game could not save this binding."
    end
    if ok then finish() else Keys.frame.Prompt:SetText(reason or "That binding is unavailable.") end
    return ok
end
function Keys.Begin(kind,definition)
    if InCombatLockdown() then return end
    if not Keys.frame then
        local f=E.DockSkin.Frame("EpsilonEditModeKeyCapture",UIParent,430,160,"Assign key")
        Keys.frame=f;f:SetPoint("CENTER");f:SetFrameStrata("FULLSCREEN_DIALOG")
        f.Prompt=E.DockSkin.Text(f,"",18,-43,12,394)
        f.Prompt:SetHeight(60)
        f.Confirm=E.DockSkin.Button(f,nil,"Replace binding",18,-117,180,25,function()
            if Keys.pending then apply(Keys.pending) end end)
        -- An Edit Mode action that may have no key can be unbound here, in Confirm's place.
        f.Unbind=E.DockSkin.Button(f,nil,"Unbind",18,-117,180,25,function()
            if Keys.definition and Keys.kind=="full" then apply("") end end)
        E.DockSkin.Button(f,nil,"Cancel",232,-117,180,25,finish)
        f:EnableKeyboard(true);f:SetPropagateKeyboardInput(false)
        f:SetScript("OnKeyDown",function(_,raw)
            if raw=="ESCAPE" then finish();return end
            if InCombatLockdown() then finish();return end
            local key,reason
            if Keys.kind=="full" then
                key,reason=E.NormalizeCapturedBinding(raw,Keys.definition.id)
                if reason=="wait" then return end -- a modifier pressed first: wait for the key
            elseif Keys.kind=="modifier" then key,reason=E.NormalizeModifierKey(raw)
            else
                key,reason=E.NormalizeModifierKey(raw)
                -- Keys this window cannot read (Enter, Caps Lock, Print Screen, F13 and up, mouse
                -- buttons) can still be set in the game's own Key Bindings.
                if not key and reason~="cancel" then
                    reason=E.FormatBindingKey(raw).." can't be set here. Use Open Key Bindings for it."
                end
                if key=="SHIFT" or key=="CTRL" or key=="ALT" then key=nil;reason="Press a key with the modifier held." end
                if key then key=(IsAltKeyDown() and "ALT-" or "")..(IsControlKeyDown() and "CTRL-" or "")..
                    (IsShiftKeyDown() and "SHIFT-" or "")..key end
            end
            Keys.pending=nil;f.Confirm:Hide()
            if not key then f.Prompt:SetText(reason or "Unsupported key.");return end
            if Keys.kind=="menu" then
                local conflict=GetBindingAction(key)
                if conflict and conflict~="" and conflict~=Keys.definition.command then
                    Keys.pending=key;f.Confirm:Show()
                    -- The game's own name for the action, as its Key Bindings show it.
                    local name=GetBindingName and GetBindingName(conflict) or conflict
                    f.Prompt:SetText(E.FormatBindingKey(key).." is assigned to "..(name~="" and name or conflict)..". Replace it?")
                    return
                end
            end
            apply(key)
        end)
        f:SetScript("OnShow",function(self) E.SetKeyboardCapture(self,true);E.ReleaseLiteNudges(true) end)
        f:SetScript("OnHide",function(self) E.SetKeyboardCapture(self,false);Keys.definition=nil;Keys.pending=nil end)
        f:RegisterEvent("PLAYER_REGEN_DISABLED");f:SetScript("OnEvent",finish)
        f:Hide()
    end
    Keys.kind,Keys.definition=kind,definition
    Keys.frame.Title:SetText("Bind "..definition.label)
    Keys.frame.Prompt:SetText(kind=="menu" and "Press a key or chord. This changes the first game-binding slot. Escape cancels."
        or "Press a key. Existing Edit Mode assignments use the current swap rules. Escape cancels.")
    Keys.frame.Confirm:Hide()
    Keys.frame.Unbind:SetShown(kind=="full" and definition.optional==true and E.GetBinding(definition.id)~="")
    Keys.frame:Show()
end
function Keys.Label(kind,definition)
    if kind=="full" then return E.FormatBindingKey(E.GetBinding(definition.id)) end
    if kind=="modifier" then return E.FormatBindingKey(E.GetModifierBinding(definition.id)) end
    local a,b=GetBindingKey(definition.command)
    return (a and E.FormatBindingKey(a) or "Unbound")..(b and (" / "..E.FormatBindingKey(b)) or "")
end
