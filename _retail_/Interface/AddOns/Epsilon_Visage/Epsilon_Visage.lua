BINDING_HEADER_VISAGE = "Epsilon_Visage"
BINDING_NAME_VISAGE_TOGGLE = "Toggle Dracthyr / Visage form"

local CHAT_CHANNEL = "GUILD"

local SEQUENCES = {

    visage = {
        { delay = 0.0, cmd = ".aura 305449 self" },
        { delay = 0.4, cmd = ".aura 98274 self" },
        { delay = 0.2, cmd = ".morph 23742" },
        { delay = 0.6, cmd = ".demorph self" },
		{ delay = 0.8, cmd = ".unaura 305449 self" },
    },

    dracthyr = {
        { delay = 0.0, cmd = ".aura 305449 self" },
        { delay = 0.4, cmd = ".unaura 98274 self" },
        { delay = 0.2, cmd = ".morph 23742" },
        { delay = 0.6, cmd = ".demorph self" },
		{ delay = 0.8, cmd = ".unaura 305449 self" },
    },
}

local COLOUR_EXTRA_IDS = { 128987 }
local CUSTOM_UNAURA_DELAY = 1.5

local COLOUR_EXTRA_EXCLUDE = {
    ["Black Dragonflight"]   = true,
    ["Red Dragonflight"]     = true,
    ["Bronze Dragonflight"]  = true,
    ["Twilight Dragonflight"] = true,
}

local COLOUR_EXTRA_CASTS = {
    ["Green Dragonflight"]  = { 126971 },
    ["Bronze Dragonflight"] = { 108646 },
	["Red Dragonflight"] = { 173194 },
	["Black Dragonflight"] = { 145218 },
}

local CAST_HOLD = { [108646] = 0.5 }

local CAST_MATCH_FINAL = { [145218] = true }
local EXTRA_UNAURA_DELAY = 1.2

local PRESS_COMMAND = ".mod hp 1"

local COLOURS = {
    { name = "Blue Dragonflight",     id = 147268, extra = { { id = 47329, duration = 3.0 }, { id = 233429, duration = 4.0 }, { id = 263545, duration = 4.0 } }  },
    { name = "Black Dragonflight",    id = 147273, extra = { { id = 354518, duration = 3.0 }, { id = 283529, duration = 3.0 }, { id = 358423, duration = 3.0 }, { id = 342272, duration = 4.0 }, { id = 358988, duration = 3.0 } }   },
    { name = "Green Dragonflight",    id = 147270, extra = { { id = 213872, duration = 3.0 }, { id = 348890, duration = 4.0 } }    },
    { name = "Red Dragonflight",      id = 147273, extra = { { id = 146200, duration = 3.0 }, { id = 283529, duration = 3.0 }, { id = 355236, duration = 4.0 } }     },
    { name = "Bronze Dragonflight",   id = 147271, extra = { { id = 283177, duration = 3.0 }, { id = 289775, duration = 4.0 } } },
    { name = "Infinite Dragonflight", id = 345068, extra = { { id = 341511, duration = 3.0 }, { id = 312412, duration = 3.0 }, { id = 350651, duration = 3.0 }, { id = 232369, duration = 4.0 } } },
	{ name = "Twilight Dragonflight", id = 295176, extra = { { id = 207811, duration = 4.0 }, { id = 373011, duration = 3.0 }, { id = 265468, duration = 3.0 } } },
	{ name = "Puff of Smoke", id = 66985 },
}

local COLOUR_END_CAST_WITH_OUTFIT = { ["Puff of Smoke"] = true }

local SIZES = {
    { name = "Very Large", px = 128 },
    { name = "Large",      px = 100 },
    { name = "Medium",     px = 80 },
    { name = "Small",      px = 64 },
    { name = "Very Small", px = 32 },
}

local CLEANUP_DELAY = 0.5

local SUPPRESS_DURATION = 3.0
local SUPPRESS_COUNT = math.huge

local RefreshTooltip
local PlayClickAnimation
local PlaySwapAnimation
local StartCooldown

local CUSTOM = -1
local ARCANUM = -2
local arcanumText = nil
local selected = 1
local customIds = nil
local selectedSize = 3

local SNAP_RANGE = 40
local MINIMAP_OFFSET = 10

local ATTACHED_SIZES = {
    { name = "Large",  px = 64 },
    { name = "Medium", px = 40 },
    { name = "Small",  px = 32 },
}
local attachedSize = 2
local attached = false
local attachedAngle = 0
local isVisage = false
local busy = false

local active = false

local OUTFIT_DELAY = 0.0
local OUTFIT_UNAURA_DELAY = 1.8
local outfits = { dracthyr = nil, visage = nil }
local outfitsEnabled = true
local profile = nil

local function MogitProfile()
    local name = profile
    if not name or name == "" then name = UnitName("player") or "" end
    if name:find("%s") then name = "'" .. name .. "'" end
    return name
end

local DEFAULT_POINT = { "BOTTOM", "BOTTOM", 0, 200 }

local COOLDOWN = 4.5
local COOLDOWN_DISC_ALPHA = 1.0
local COOLDOWN_DISC_SCALE = 1.0
local COOLDOWN_SWEEP = true
local COOLDOWN_SWEEP_ALPHA = 0.6
local cooldownEnd = 0

local function Print(msg)
    print("|cff66ccffEpsilon_Visage:|r " .. msg)
end

local function IsDracthyr()
    local raceName, raceFile, raceID = UnitRace("player")
    local text = ((raceFile or "") .. " " .. (raceName or "")):lower()
    return text:find("dracthyr", 1, true) ~= nil or raceID == 52 or raceID == 70
end

local function SendCommand(cmd)
    if not IsDracthyr() then return end
    SendChatMessage(cmd, CHAT_CHANNEL)
end

local suppressLeft = 0
local suppressUntil = 0
local suppressedLines = {}

local function SystemFilter(_, _, msg, ...)
    if not IsDracthyr() then return false end
    if VisageDB and VisageDB.quiet == false then return false end
    if suppressLeft <= 0 or GetTime() > suppressUntil then return false end

    local key = select(10, ...) or (tostring(msg) .. GetTime())
    if suppressedLines[key] then return true end
    suppressedLines[key] = true
    suppressLeft = suppressLeft - 1
    return true
end
ChatFrame_AddMessageEventFilter("CHAT_MSG_SYSTEM", SystemFilter)

local function RunSlash(text)
    local name, arg = text:match("^(/%S+)%s*(.*)$")
    if not name then return end
    local editBox = DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.editBox

    for key, handler in pairs(SlashCmdList) do
        for i = 1, 20 do
            local alias = _G["SLASH_" .. key .. i]
            if not alias then break end
            if alias:lower() == name:lower() then
                handler(arg, editBox)
                return
            end
        end
    end

    if editBox then
        editBox:SetText(text)
        ChatEdit_SendText(editBox, 0)
    end
end

local function Execute(cmd)
    if not IsDracthyr() then return end
    if cmd:sub(1, 1) == "/" then
        RunSlash(cmd)
    else
        SendCommand(cmd)
    end
end

local function BuildSequence(base, noColour)
    local seq = {}
    for _, step in ipairs(base) do
        seq[#seq + 1] = step
    end
    if noColour or selected == 0 then return seq end
    if selected == ARCANUM then

        seq[#seq + 1] = { delay = 0.1, cmd = "/sf " .. arcanumText }
        return seq
    end
    local picked, extras = nil, {}
    local own = {}
    if selected == CUSTOM then
        picked = customIds
    else
        picked = { COLOURS[selected].id }
        for _, id in ipairs(COLOUR_EXTRA_CASTS[COLOURS[selected].name] or {}) do
            picked[#picked + 1] = id
        end
        for _, e in ipairs(COLOURS[selected].extra or {}) do own[#own + 1] = e end
        if not COLOUR_EXTRA_EXCLUDE[COLOURS[selected].name] then
            for _, extra in ipairs(COLOUR_EXTRA_IDS) do
                if extra ~= picked[1] then extras[#extras + 1] = extra end
            end
        end
    end
    for _, id in ipairs(picked) do
        seq[#seq + 1] = { delay = 0.0, cmd = ".cast " .. id .. " self" }
    end
    for _, e in ipairs(own) do
        seq[#seq + 1] = { delay = 0.0, cmd = ".aura " .. e.id .. " self" }
        seq[#seq + 1] = { delay = e.duration, cmd = ".unaura " .. e.id .. " self" }
    end
    for _, id in ipairs(extras) do
        seq[#seq + 1] = { delay = 0.0, cmd = ".cast " .. id .. " self" }
    end
    for _, id in ipairs(picked) do
        local d = (selected == CUSTOM) and CUSTOM_UNAURA_DELAY or (0.4 + (CAST_HOLD[id] or 0))
        seq[#seq + 1] = { delay = d, cmd = ".unaura " .. id .. " self" }
    end

    for _, id in ipairs(extras) do
        seq[#seq + 1] = { delay = EXTRA_UNAURA_DELAY, cmd = ".unaura " .. id .. " self" }
    end

    if CLEANUP_DELAY then
        local seen = {}
        local ids = {}
        for _, c in ipairs(COLOURS) do ids[#ids + 1] = c.id end
        for _, list in pairs(COLOUR_EXTRA_CASTS) do
            for _, id in ipairs(list) do ids[#ids + 1] = id end
        end
        if customIds and selected ~= CUSTOM then
            for _, id in ipairs(customIds) do ids[#ids + 1] = id end
        end
        for _, cid in ipairs(ids) do
            if not seen[cid] then
                seen[cid] = true
                seq[#seq + 1] = { delay = CLEANUP_DELAY + (CAST_HOLD[cid] or 0), cmd = ".unaura " .. cid .. " self" }
            end
        end
    end
    return seq
end

local LANGUAGE_BY_FACTION = { Alliance = "Common", Horde = "Orcish" }
local LANGUAGE_RESET_DELAY = 1.0

local function ResetLanguage()
    local LANGUAGE_NAME = LANGUAGE_BY_FACTION[UnitFactionGroup("player") or ""]
    if not LANGUAGE_NAME then return end
    local id
    for i = 1, (GetNumLanguages and GetNumLanguages() or 0) do
        local name, langId = GetLanguageByIndex(i)
        if name == LANGUAGE_NAME then id = langId break end
    end
    if not id then return end
    for i = 1, (NUM_CHAT_WINDOWS or 10) do
        local eb = _G["ChatFrame" .. i .. "EditBox"]
        if eb then
            eb.language = LANGUAGE_NAME
            eb.languageID = id
            if ChatEdit_UpdateHeader then ChatEdit_UpdateHeader(eb) end
        end
    end
end

function Visage_Toggle(restore)
    restore = (restore == true)
    if not IsDracthyr() or not active then
        if not restore then
            Print("Visage is disabled: it only works on Dracthyr characters.")
        end
        return
    end
    if busy then return end
    if GetTime() < cooldownEnd then return end
    busy = true
    cooldownEnd = GetTime() + COOLDOWN
    StartCooldown()

    C_Timer.After(LANGUAGE_RESET_DELAY, ResetLanguage)

    local nextState = restore or not isVisage
    if not restore then
        PlayClickAnimation(nextState)
        PlaySwapAnimation(nextState)
    end
    local seq = BuildSequence(nextState and SEQUENCES.visage or SEQUENCES.dracthyr, restore)

    local outfit = outfitsEnabled and outfits[nextState and "dracthyr" or "visage"] or nil
    if outfit and outfit ~= "" then
        seq[#seq + 1] = { delay = OUTFIT_DELAY,
            cmd = "/moge " .. MogitProfile() .. " " .. outfit }

        for i, step in ipairs(seq) do
            if step.cmd == ".unaura 305449 self" then
                seq[i] = { delay = OUTFIT_UNAURA_DELAY, cmd = step.cmd }
            end
        end
    end

    if PRESS_COMMAND then
        table.insert(seq, 1, { delay = 0.0, cmd = PRESS_COMMAND })
    end

    local finalDelay
    for _, step in ipairs(seq) do
        if step.cmd == ".unaura 305449 self" then finalDelay = step.delay end
    end

    local picked = (not restore) and COLOURS[selected] or nil
    if finalDelay and outfit and outfit ~= "" and picked and COLOUR_END_CAST_WITH_OUTFIT[picked.name] then
        seq[#seq + 1] = { delay = finalDelay, cmd = ".cast " .. picked.id .. " self" }
        seq[#seq + 1] = { delay = finalDelay + 0.4, cmd = ".unaura " .. picked.id .. " self" }
    end

    if finalDelay then
        for i, step in ipairs(seq) do
            local id = step.cmd:match("^%.%a+ (%d+) self$")
            if id and CAST_MATCH_FINAL[tonumber(id)] then
                seq[i] = { delay = finalDelay + step.delay, cmd = step.cmd }
            end
        end
    end

    local lastDelay = 0
    for _, step in ipairs(seq) do
        if step.delay > lastDelay then lastDelay = step.delay end
        if step.delay <= 0 then
            Execute(step.cmd)
        else
            C_Timer.After(step.delay, function() Execute(step.cmd) end)
        end
    end

    suppressLeft = SUPPRESS_COUNT
    suppressUntil = GetTime() + SUPPRESS_DURATION
    wipe(suppressedLines)

    C_Timer.After(lastDelay + 0.05, function()
        busy = false
        isVisage = nextState
        Print(isVisage and "Dracthyr Form" or "Visage Form")
        if Visage_UpdateButton then Visage_UpdateButton() end
    end)
end

local function ColourLabel()
    if selected == 0 then return "Disabled" end
    if selected == CUSTOM then return "Custom (" .. table.concat(customIds, ", ") .. ")" end
    if selected == ARCANUM then return "Arcanum (" .. tostring(arcanumText) .. ")" end
    return COLOURS[selected].name
end

local function SelectColour(index)
    selected = index
    VisageDB = VisageDB or {}
    if index == 0 then
        VisageDB.colour = "Disabled"
    elseif index == CUSTOM then
        VisageDB.colour = "Custom"
    elseif index == ARCANUM then
        VisageDB.colour = "Arcanum"
    else
        VisageDB.colour = COLOURS[index].name
    end
    Print("Option set to " .. ColourLabel())
    RefreshTooltip()
end

local function SetArcanum(text)
    text = tostring(text or ""):match("^%s*(.-)%s*$")
    if text == "" or text:sub(1, 1) == "/" then
        Print("Enter the Arcanum string only, e.g. VisageEffect (without /sf).")
        return
    end
    arcanumText = text
    VisageDB = VisageDB or {}
    VisageDB.arcanum = text
    SelectColour(ARCANUM)
end

local function SetCustom(ids)
    customIds = ids
    VisageDB = VisageDB or {}
    VisageDB.customIds = ids
    SelectColour(CUSTOM)
end

local function ParseIds(text)
    local ids, seen = {}, {}
    for part in tostring(text):gmatch("[^,]+") do
        part = part:match("^%s*(.-)%s*$")
        if part ~= "" then
            if not part:match("^%d+$") or tonumber(part) <= 0 then
                return nil, part
            end
            local id = tonumber(part)
            if not seen[id] then
                seen[id] = true
                ids[#ids + 1] = id
            end
        end
    end
    if #ids == 0 then return nil end
    return ids
end

local function ApplyCustomText(text)
    local ids, bad = ParseIds(text)
    if ids then
        SetCustom(ids)
    else
        Print("Invalid spell ID" .. (bad and (" '" .. bad .. "'") or "")
            .. ". Use whole numbers separated by commas, e.g. 147267, 147270")
    end
end

StaticPopupDialogs["VISAGE_CUSTOM_ID"] = {
    text = "Enter one or more spell IDs, separated by commas:",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = 1,
    maxLetters = 200,
    OnShow = function(self)
        local eb = self.editBox or _G[self:GetName() .. "EditBox"]
        eb:SetText(customIds and table.concat(customIds, ", ") or "")
        eb:HighlightText()
        eb:SetFocus()
    end,
    OnAccept = function(self)
        local eb = self.editBox or _G[self:GetName() .. "EditBox"]
        ApplyCustomText(eb:GetText())
    end,
    EditBoxOnEnterPressed = function(self)
        ApplyCustomText(self:GetText())
        self:GetParent():Hide()
    end,
    EditBoxOnEscapePressed = function(self)
        self:GetParent():Hide()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["VISAGE_ARCANUM"] = {
    text = "Enter the Arcanum string (it will be run as /sf <string>):",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = 1,
    maxLetters = 100,
    OnShow = function(self)
        local eb = self.editBox or _G[self:GetName() .. "EditBox"]
        eb:SetText(arcanumText or "")
        eb:HighlightText()
        eb:SetFocus()
    end,
    OnAccept = function(self)
        local eb = self.editBox or _G[self:GetName() .. "EditBox"]
        SetArcanum(eb:GetText())
    end,
    EditBoxOnEnterPressed = function(self)
        SetArcanum(self:GetText())
        self:GetParent():Hide()
    end,
    EditBoxOnEscapePressed = function(self)
        self:GetParent():Hide()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

local function FormLabel(key)
    return key == "dracthyr" and "Dracthyr Form" or "Visage Form"
end

local function SetOutfit(key, text)
    text = tostring(text or ""):match("^%s*(.-)%s*$")
    local lower = text:lower()
    VisageDB = VisageDB or {}
    VisageDB.outfits = VisageDB.outfits or {}
    if text == "" or lower == "off" or lower == "none" or lower == "clear" then
        outfits[key] = nil
        VisageDB.outfits[key] = nil
        Print(FormLabel(key) .. " outfit cleared.")
    else
        outfits[key] = text
        VisageDB.outfits[key] = text
        Print(FormLabel(key) .. " outfit set to " .. text .. ".")
    end
    RefreshTooltip()
end

local function SetOutfitsEnabled(on)
    outfitsEnabled = on and true or false
    VisageDB = VisageDB or {}
    VisageDB.outfitsEnabled = outfitsEnabled
    Print("Mogit outfits " .. (outfitsEnabled and "enabled." or "disabled."))
end

local function SetProfile(text)
    text = tostring(text or ""):match("^%s*(.-)%s*$")
    VisageDB = VisageDB or {}
    local lower = text:lower()
    if text == "" or lower == "off" or lower == "none" or lower == "clear" then
        profile = nil
        VisageDB.profile = nil
        Print("Mogit profile cleared (using character name: " .. (UnitName("player") or "?") .. ").")
    else
        profile = text
        VisageDB.profile = text
        Print("Mogit profile set to " .. text .. ".")
    end
    RefreshTooltip()
end

StaticPopupDialogs["VISAGE_PROFILE"] = {
    text = "Mogit profile name used in /moge (leave empty to use your character name):",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = 1,
    maxLetters = 100,
    OnShow = function(self)
        local eb = self.editBox or _G[self:GetName() .. "EditBox"]
        eb:SetText(profile or "")
        eb:HighlightText()
        eb:SetFocus()
    end,
    OnAccept = function(self)
        local eb = self.editBox or _G[self:GetName() .. "EditBox"]
        SetProfile(eb:GetText())
    end,
    EditBoxOnEnterPressed = function(self)
        local parent = self:GetParent()
        SetProfile(self:GetText())
        parent:Hide()
    end,
    EditBoxOnEscapePressed = function(self)
        self:GetParent():Hide()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["VISAGE_OUTFIT"] = {
    text = "Mogit outfit to equip when changing into %s (leave empty for none):",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = 1,
    maxLetters = 100,
    OnShow = function(self)
        local eb = self.editBox or _G[self:GetName() .. "EditBox"]
        eb:SetText(outfits[self.data] or "")
        eb:HighlightText()
        eb:SetFocus()
    end,
    OnAccept = function(self)
        local eb = self.editBox or _G[self:GetName() .. "EditBox"]
        SetOutfit(self.data, eb:GetText())
    end,
    EditBoxOnEnterPressed = function(self)
        local parent = self:GetParent()
        SetOutfit(parent.data, self:GetText())
        parent:Hide()
    end,
    EditBoxOnEscapePressed = function(self)
        self:GetParent():Hide()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

local function AskOutfit(key)
    StaticPopup_Show("VISAGE_OUTFIT", FormLabel(key), nil, key)
end

local ICON_DRACTHYR = "Interface\\AddOns\\Epsilon_Visage\\Textures\\DracthyrGem.blp"
local ICON_VISAGE   = "Interface\\AddOns\\Epsilon_Visage\\Textures\\VisageGem.blp"
local HIGHLIGHT_DRACTHYR = "Interface\\AddOns\\Epsilon_Visage\\Textures\\DracthyrGemHighlight.blp"
local HIGHLIGHT_VISAGE   = "Interface\\AddOns\\Epsilon_Visage\\Textures\\VisageGemHighlight.blp"
local CIRCLE_MASK   = "Interface\\CharacterFrame\\TempPortraitAlphaMask"

local btn = CreateFrame("Button", "VisageButton", UIParent)
btn:SetSize(SIZES[selectedSize].px, SIZES[selectedSize].px)
btn:SetPoint(DEFAULT_POINT[1], UIParent, DEFAULT_POINT[2], DEFAULT_POINT[3], DEFAULT_POINT[4])
btn:SetMovable(true)
btn:EnableMouse(true)
btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
btn:RegisterForDrag("LeftButton")
btn:SetClampedToScreen(true)
btn:Hide()

local icon = btn:CreateTexture(nil, "ARTWORK")
icon:SetAllPoints(btn)
local iconMask = btn:CreateMaskTexture()
iconMask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
iconMask:SetAllPoints(btn)
icon:AddMaskTexture(iconMask)

local glow = btn:CreateTexture(nil, "OVERLAY")
glow:SetAllPoints(btn)
glow:Hide()

local function CurrentSize()
    if attached then return ATTACHED_SIZES[attachedSize] end
    return SIZES[selectedSize]
end

local function ApplySize()
    local px = CurrentSize().px
    if btn:GetWidth() ~= px or btn:GetHeight() ~= px then
        btn:SetSize(px, px)
    end
end

local function SelectSizeByName(name)
    VisageDB = VisageDB or {}
    local lname = name:lower()
    if attached then
        for i, z in ipairs(ATTACHED_SIZES) do
            if z.name:lower() == lname then
                attachedSize = i
                VisageDB.minimapSizePx = z.px
                ApplySize()
                Print("Minimap size set to " .. z.name .. " (" .. z.px .. "x" .. z.px .. ")")
                RefreshTooltip()
                return
            end
        end
        Print("While stuck to the minimap the sizes are Large, Medium and Small.")
        return
    end
    for i, z in ipairs(SIZES) do
        if z.name:lower() == lname then
            selectedSize = i
            VisageDB.sizePx = z.px
            VisageDB.size = nil
            ApplySize()
            Print("Size set to " .. z.name .. " (" .. z.px .. "x" .. z.px .. ")")
            RefreshTooltip()
            return
        end
    end
end

local function PlaceOnMinimap(angle)
    attachedAngle = angle
    ApplySize()
    local r = (Minimap:GetWidth() / 2 + MINIMAP_OFFSET)
        * Minimap:GetEffectiveScale() / btn:GetEffectiveScale()
    btn:ClearAllPoints()
    btn:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * r, math.sin(angle) * r)
end

local function SetAttached(state, angle)
    if state ~= attached then
        attached = state
        ApplySize()
        if attached then
            Print("Stuck to the minimap (" .. ATTACHED_SIZES[attachedSize].name .. ").")
        else
            Print("Detached from the minimap (" .. SIZES[selectedSize].name .. ").")
        end
        RefreshTooltip()
    end
    if state then PlaceOnMinimap(angle) end
end

local function UpdateActive()
    active = IsDracthyr()
    VisageDB = VisageDB or {}
    if active and not VisageDB.hidden then
        btn:Show()
    else
        btn:Hide()
    end
end

local function SetButtonHidden(hidden)
    VisageDB = VisageDB or {}
    VisageDB.hidden = hidden or nil
    if hidden then
        UpdateActive()
        Print("Button hidden. Type /visage show to bring it back.")
    else
        if not IsDracthyr() then
            Print("Visage is disabled: it only works on Dracthyr characters.")
            return
        end
        UpdateActive()
        Print("Button shown.")
    end
end

local ANIM_TEXTURE = "Interface\\AddOns\\Epsilon_Visage\\Textures\\ClickAnimation.blp"
local ANIM_COLS, ANIM_ROWS = 4, 4
local ANIM_FPS   = 24
local ANIM_SCALE = 1.25

local ANIM_COLOUR_DRACTHYR = { 1.0, 1.0, 0.2 }
local ANIM_COLOUR_VISAGE   = { 1.0, 1.0, 0.2 }

local ANIM_HEX = {
    ["Blue Dragonflight"]     = "00b4ff",
    ["Black Dragonflight"]    = "ff5400",
    ["Green Dragonflight"]    = "00ff48",
    ["Red Dragonflight"]      = "ff5353",
    ["Bronze Dragonflight"]   = "ffd34b",
    ["Infinite Dragonflight"] = "abf2ff",
    ["Twilight Dragonflight"] = "861bff",
}

local function OptionAnimColour()
    local c = COLOURS[selected]
    local hex = c and ANIM_HEX[c.name]
    if not hex then return nil end
    return {
        tonumber(hex:sub(1, 2), 16) / 255,
        tonumber(hex:sub(3, 4), 16) / 255,
        tonumber(hex:sub(5, 6), 16) / 255,
    }
end

local animFrame = CreateFrame("Frame", nil, btn)
animFrame:SetFrameLevel(btn:GetFrameLevel() + 5)
animFrame:SetPoint("CENTER", btn, "CENTER")
animFrame:Hide()

local animTex = animFrame:CreateTexture(nil, "OVERLAY")
animTex:SetAllPoints(animFrame)
animTex:SetTexture(ANIM_TEXTURE)
animTex:SetBlendMode("ADD")

local animTex2 = animFrame:CreateTexture(nil, "OVERLAY", nil, 1)
animTex2:SetAllPoints(animFrame)
animTex2:SetTexture(ANIM_TEXTURE)
animTex2:SetBlendMode("ADD")

btn:SetScript("OnSizeChanged", function(_, w, h)
    animFrame:SetSize(w * ANIM_SCALE, h * ANIM_SCALE)
end)
animFrame:SetSize(btn:GetWidth() * ANIM_SCALE, btn:GetHeight() * ANIM_SCALE)

local function ShowAnimFrame(index)
    local col = index % ANIM_COLS
    local row = math.floor(index / ANIM_COLS)
    local l, r = col / ANIM_COLS, (col + 1) / ANIM_COLS
    local t, b = row / ANIM_ROWS, (row + 1) / ANIM_ROWS
    animTex:SetTexCoord(l, r, t, b)
    animTex2:SetTexCoord(l, r, t, b)
end

PlayClickAnimation = function(toVisage)
    local c = OptionAnimColour() or (toVisage and ANIM_COLOUR_VISAGE or ANIM_COLOUR_DRACTHYR)
    animTex:SetVertexColor(c[1], c[2], c[3])
    animTex2:SetVertexColor(c[1], c[2], c[3])
    local total = ANIM_COLS * ANIM_ROWS
    local elapsed = 0
    ShowAnimFrame(0)
    animFrame:Show()
    animFrame:SetScript("OnUpdate", function(self, dt)
        elapsed = elapsed + dt
        local index = math.floor(elapsed * ANIM_FPS)
        if index >= total then
            self:SetScript("OnUpdate", nil)
            self:Hide()
        else
            ShowAnimFrame(index)
        end
    end)
end

local SWAP_TEXTURE = "Interface\\AddOns\\Epsilon_Visage\\Textures\\SwapAnimation.blp"
local SWAP_SHEET_W, SWAP_SHEET_H = 512, 512
local SWAP_CELL = 100
local SWAP_COLS = 5
local SWAP_FRAMES = 20
local SWAP_FPS   = 40
local SWAP_SCALE = 1.5
local SWAP_FRAME = 8

local SWAP_COLOUR_DRACTHYR = { 1.0, 1.0, 0.2 }
local SWAP_COLOUR_VISAGE   = { 1.0, 1.0, 0.2 }

local FLASH_PEAK = 0.7
local FLASH_FADE = 0.25

local FLASH_TEXTURE = "Interface\\AddOns\\Epsilon_Visage\\Textures\\VisageFlash.blp"
local FLASH_SCALE = 1.0

local flash = btn:CreateTexture(nil, "OVERLAY", nil, 2)
flash:SetPoint("CENTER", btn, "CENTER")
flash:SetTexture(FLASH_TEXTURE)
flash:SetAlpha(0)
flash:Hide()

local RADIAL_TEXTURE = "Interface\\AddOns\\Epsilon_Visage\\Textures\\VisageRadial.blp"

local cdDisc = btn:CreateTexture(nil, "OVERLAY", nil, 1)
cdDisc:SetPoint("CENTER", btn, "CENTER")
cdDisc:SetTexture(RADIAL_TEXTURE)
cdDisc:SetAlpha(COOLDOWN_DISC_ALPHA)
cdDisc:Hide()

local cooldown = CreateFrame("Cooldown", "VisageCooldown", btn, "CooldownFrameTemplate")
cooldown:SetPoint("CENTER", btn, "CENTER")
cooldown:SetFrameLevel(btn:GetFrameLevel() + 2)
cooldown:EnableMouse(false)
cooldown:SetDrawEdge(false)
cooldown:SetDrawBling(false)
cooldown:SetHideCountdownNumbers(true)
cooldown:SetSwipeTexture(RADIAL_TEXTURE)
cooldown:SetSwipeColor(0, 0, 0, COOLDOWN_SWEEP_ALPHA)
cooldown:SetScript("OnCooldownDone", function() cdDisc:Hide() end)

StartCooldown = function()
    cdDisc:Show()
    if COOLDOWN_SWEEP then
        cooldown:SetCooldown(GetTime(), COOLDOWN)
    else

        C_Timer.After(COOLDOWN, function()
            if GetTime() >= cooldownEnd - 0.05 then cdDisc:Hide() end
        end)
    end
end

local function SetIcons(showVisage)
    icon:SetTexture(showVisage and ICON_VISAGE or ICON_DRACTHYR)
    glow:SetTexture(showVisage and HIGHLIGHT_VISAGE or HIGHLIGHT_DRACTHYR)
end

local swapFrame = CreateFrame("Frame", nil, btn)
swapFrame:SetFrameLevel(btn:GetFrameLevel() + 6)
swapFrame:SetPoint("CENTER", btn, "CENTER")
swapFrame:Hide()

local swapTex = swapFrame:CreateTexture(nil, "OVERLAY")
swapTex:SetAllPoints(swapFrame)
swapTex:SetTexture(SWAP_TEXTURE)
swapTex:SetBlendMode("ADD")

local function ResizeSwapFrame(w, h)
    swapFrame:SetSize(w * SWAP_SCALE, h * SWAP_SCALE)
    flash:SetSize(w * FLASH_SCALE, h * FLASH_SCALE)
    cdDisc:SetSize(w * COOLDOWN_DISC_SCALE, h * COOLDOWN_DISC_SCALE)
    cooldown:SetSize(w * COOLDOWN_DISC_SCALE, h * COOLDOWN_DISC_SCALE)
end
ResizeSwapFrame(btn:GetWidth(), btn:GetHeight())
btn:HookScript("OnSizeChanged", function(_, w, h) ResizeSwapFrame(w, h) end)

local function ShowSwapFrame(index)
    local col = index % SWAP_COLS
    local row = math.floor(index / SWAP_COLS)
    swapTex:SetTexCoord(col * SWAP_CELL / SWAP_SHEET_W, (col + 1) * SWAP_CELL / SWAP_SHEET_W,
                        row * SWAP_CELL / SWAP_SHEET_H, (row + 1) * SWAP_CELL / SWAP_SHEET_H)
end

PlaySwapAnimation = function(toVisage)
    local total = SWAP_FRAMES
    local elapsed = 0
    local swapped = false
    local optionColour = OptionAnimColour()
    local c = optionColour or (toVisage and SWAP_COLOUR_VISAGE or SWAP_COLOUR_DRACTHYR)
    swapTex:SetVertexColor(c[1], c[2], c[3])
    if optionColour then

        flash:SetVertexColor(c[1], c[2], c[3])
    else

        flash:SetVertexColor((c[1] + 1) / 2, (c[2] + 1) / 2, (c[3] + 1) / 2)
    end
    local swapTime = SWAP_FRAME / SWAP_FPS
    ShowSwapFrame(0)
    swapFrame:Show()
    flash:SetAlpha(0)
    flash:Show()
    swapFrame:SetScript("OnUpdate", function(self, dt)
        elapsed = elapsed + dt
        local index = math.floor(elapsed * SWAP_FPS)

        local f
        if elapsed < swapTime then
            f = elapsed / swapTime
        else
            f = 1 - (elapsed - swapTime) / FLASH_FADE
        end
        flash:SetAlpha(FLASH_PEAK * math.max(0, math.min(1, f)))

        if not swapped and index >= SWAP_FRAME then
            swapped = true
            SetIcons(toVisage)
        end
        if index >= total then
            if not swapped then SetIcons(toVisage) end
            flash:SetAlpha(0)
            flash:Hide()
            self:SetScript("OnUpdate", nil)
            self:Hide()
        else
            ShowSwapFrame(index)
        end
    end)
end

local menuFrame = CreateFrame("Frame", "VisageMenu", UIParent, "UIDropDownMenuTemplate")

local clickWatcher = CreateFrame("Frame")
clickWatcher:RegisterEvent("GLOBAL_MOUSE_DOWN")
clickWatcher:SetScript("OnEvent", function()
    if UIDROPDOWNMENU_OPEN_MENU == menuFrame and DropDownList1:IsShown()
        and not DropDownList1:IsMouseOver() then
        CloseDropDownMenus()
    end
end)

local function ShowMenu()
    local menu = { { text = "Spell Visual Option", isTitle = true, notCheckable = true } }
    for i, c in ipairs(COLOURS) do
        menu[#menu + 1] = {
            text = c.name,
            checked = function() return selected == i end,
            func = function() SelectColour(i) end,
        }
    end
    menu[#menu + 1] = {
        text = customIds and ("Custom (" .. table.concat(customIds, ", ") .. ")") or "Custom...",
        checked = function() return selected == CUSTOM end,
        func = function() StaticPopup_Show("VISAGE_CUSTOM_ID") end,
    }
    menu[#menu + 1] = {
        text = arcanumText and ("Arcanum (" .. arcanumText .. ")") or "Arcanum...",
        checked = function() return selected == ARCANUM end,
        func = function() StaticPopup_Show("VISAGE_ARCANUM") end,
    }
    menu[#menu + 1] = {
        text = "Disabled",
        checked = function() return selected == 0 end,
        func = function() SelectColour(0) end,
    }
    menu[#menu + 1] = { text = " ", isTitle = true, notCheckable = true }
    menu[#menu + 1] = {
        text = attached and "Size (on minimap)" or "Size",
        isTitle = true, notCheckable = true,
    }
    local list = attached and ATTACHED_SIZES or SIZES
    for i, z in ipairs(list) do
        menu[#menu + 1] = {
            text = z.name .. " (" .. z.px .. "x" .. z.px .. ")",
            checked = function()
                return (attached and attachedSize or selectedSize) == i
            end,
            func = function() SelectSizeByName(z.name) end,
        }
    end
    menu[#menu + 1] = { text = " ", isTitle = true, notCheckable = true }
    menu[#menu + 1] = { text = "Mogit Outfits", isTitle = true, notCheckable = true }
    menu[#menu + 1] = {
        text = "Enabled",
        isNotRadio = true,
        checked = outfitsEnabled,
        func = function() SetOutfitsEnabled(not outfitsEnabled) end,
    }
    menu[#menu + 1] = {
        text = "Profile: " .. (profile or (UnitName("player") or "character name")),
        notCheckable = true,
        func = function() StaticPopup_Show("VISAGE_PROFILE") end,
    }
    menu[#menu + 1] = {
        text = "Dracthyr Form: " .. (outfits.dracthyr or "not set"),
        notCheckable = true,
        func = function() AskOutfit("dracthyr") end,
    }
    menu[#menu + 1] = {
        text = "Visage Form: " .. (outfits.visage or "not set"),
        notCheckable = true,
        func = function() AskOutfit("visage") end,
    }
    menu[#menu + 1] = { text = " ", isTitle = true, notCheckable = true }
    menu[#menu + 1] = {
        text = "Hide button",
        notCheckable = true,
        func = function() SetButtonHidden(true) end,
    }
    EasyMenu(menu, menuFrame, "cursor", 0, 0, "MENU")
end

local dragging = false
local dragOffX, dragOffY = 0, 0

local function DragUpdate()
    local curX, curY = GetCursorPosition()
    local dx, dy = curX + dragOffX, curY + dragOffY
    local mmX, mmY = Minimap:GetCenter()
    if mmX then
        local ms = Minimap:GetEffectiveScale()
        mmX, mmY = mmX * ms, mmY * ms
        local radius = (Minimap:GetWidth() / 2) * ms
        local vx, vy = dx - mmX, dy - mmY
        local dist = math.sqrt(vx * vx + vy * vy)
        if dist > 0 and math.abs(dist - radius) <= SNAP_RANGE * UIParent:GetEffectiveScale() then
            SetAttached(true, math.atan2(vy, vx))
            return
        end
    end
    SetAttached(false)
    local s = UIParent:GetEffectiveScale()
    btn:ClearAllPoints()
    btn:SetPoint("CENTER", UIParent, "BOTTOMLEFT", dx / s, dy / s)
end

btn:SetScript("OnDragStart", function(self)
    dragging = true
    CloseDropDownMenus()
    GameTooltip:Hide()
    local bx, by = self:GetCenter()
    local sc = self:GetEffectiveScale()
    local curX, curY = GetCursorPosition()
    dragOffX, dragOffY = bx * sc - curX, by * sc - curY
    self:SetScript("OnUpdate", DragUpdate)
end)
btn:SetScript("OnDragStop", function(self)
    self:SetScript("OnUpdate", nil)
    VisageDB = VisageDB or {}
    if attached then
        VisageDB.attached = true
        VisageDB.angle = attachedAngle
    else
        VisageDB.attached = false
        local point, _, relPoint, x, y = self:GetPoint()
        VisageDB.pos = { point, relPoint, x, y }
    end
    C_Timer.After(0.05, function() dragging = false end)
    RefreshTooltip()
end)

btn:SetScript("OnClick", function(_, mouseButton)
    if dragging then return end
    if mouseButton == "LeftButton" then
        Visage_Toggle()
    elseif mouseButton == "RightButton" then
        ShowMenu()
    end
end)

local DETECT_AURA = 98274

local function HasAura(spellId)
    for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
        for i = 1, 100 do
            local name, _, _, _, _, _, _, _, _, id = UnitAura("player", i, filter)
            if not name then break end
            if id == spellId then return true end
        end
    end
    return false
end

local function CheckForm()

    if not active or busy or GetTime() < cooldownEnd then return end
    local detected = HasAura(DETECT_AURA)
    if detected ~= isVisage then
        isVisage = detected
        Visage_UpdateButton()
        Print("Form detected: " .. (isVisage and "Dracthyr Form" or "Visage Form"))
    end
end

local function FillTooltip()
    GameTooltip:SetText("Epsilon_Visage")
    GameTooltip:AddLine("Current: " .. (isVisage and "Dracthyr Form" or "Visage Form"), 1, 1, 1)
    GameTooltip:AddLine("Spell Visual Option: " .. ColourLabel(), 1, 1, 1)
    GameTooltip:AddLine("Size: " .. CurrentSize().name .. (attached and " (minimap)" or ""), 1, 1, 1)
    GameTooltip:AddLine("Left-click: toggle form", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("Left-drag: move (optionally snaps to minimap edge)", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("Right-click: options", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end

RefreshTooltip = function()
    if GameTooltip:IsShown() and GameTooltip:GetOwner() == btn then
        GameTooltip:ClearLines()
        FillTooltip()
    end
end

btn:SetScript("OnEnter", function(self)
    glow:Show()
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    FillTooltip()
    C_Timer.After(1, CheckForm)
end)
btn:SetScript("OnLeave", function()
    glow:Hide()
    GameTooltip:Hide()
end)

function Visage_UpdateButton()
    SetIcons(isVisage)
    RefreshTooltip()
end
Visage_UpdateButton()

local DISGUISE_AURA_MATCH = "Worgen Altered Form"
local DISGUISE_NAME = "Visage Form"
local DISGUISE_DESCRIPTION = "Looking Draconique!"
local DISGUISE_ICON = 237585

local function IsDisguised(unit, index, filter)
    if not IsDracthyr() then return false end
    local name = UnitAura(unit or "player", index, filter or "HELPFUL")
    return name ~= nil and name:find(DISGUISE_AURA_MATCH, 1, true) ~= nil
end

local function ProcessBuffButton(btn, index, filter)
    if not btn or not index then return end
    if IsDisguised("player", index, filter) then
        local icon = btn.Icon or _G[btn:GetName() .. "Icon"]
        if icon then icon:SetTexture(DISGUISE_ICON) end
    end
end

local function RefreshBuffButtons()
    for i = 1, (BUFF_MAX_DISPLAY or 32) do
        local btn = _G["BuffButton" .. i]
        if btn and btn:IsShown() then ProcessBuffButton(btn, btn:GetID(), "HELPFUL") end
    end
end

if AuraButton_Update then
    hooksecurefunc("AuraButton_Update", function(buttonName, index, filter)
        if buttonName == "BuffButton" then
            ProcessBuffButton(_G[buttonName .. index], index, filter)
        end
    end)
end

local function FixTooltip(tip, unit, index, filter)
    if unit == "player" and IsDisguised(unit, index, filter) then
        local title = _G[tip:GetName() .. "TextLeft1"]
        if title then title:SetText(DISGUISE_NAME) end
        local desc = _G[tip:GetName() .. "TextLeft2"]
        if desc and desc:GetText() then desc:SetText(DISGUISE_DESCRIPTION) end
        tip:Show()
    end
end
for _, fn in ipairs({ "SetUnitAura", "SetUnitBuff" }) do
    if GameTooltip and GameTooltip[fn] then
        hooksecurefunc(GameTooltip, fn, function(tip, unit, index, filter)
            FixTooltip(tip, unit, index, fn == "SetUnitBuff" and "HELPFUL" or filter)
        end)
    end
end

local disguiseFrame = CreateFrame("Frame")
disguiseFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
disguiseFrame:SetScript("OnEvent", RefreshBuffButtons)

local RESTORE_DELAY = 3.0

local LOGIN_COMMAND = ".mod hp 1"
local LOGIN_COMMAND_DELAY = 1.0

local function CharKey()
    return (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
end

local loader = CreateFrame("Frame")
loader:RegisterEvent("PLAYER_LOGIN")
loader:RegisterEvent("PLAYER_ENTERING_WORLD")
loader:RegisterEvent("PLAYER_LOGOUT")
loader:SetScript("OnEvent", function(_, event, isLogin, isReload)
    if event == "PLAYER_LOGOUT" then
        if not IsDracthyr() then return end
        VisageDB = VisageDB or {}
        VisageDB.dracthyrAtLogout = VisageDB.dracthyrAtLogout or {}

        VisageDB.dracthyrAtLogout[CharKey()] = isVisage and true or false
        return
    end
    if event == "PLAYER_ENTERING_WORLD" then
        UpdateActive()
        local restoring = false
        if isLogin and VisageDB and type(VisageDB.dracthyrAtLogout) == "table"
            and VisageDB.dracthyrAtLogout[CharKey()] then
            restoring = true
            C_Timer.After(RESTORE_DELAY, function()

                Visage_Toggle(true)
            end)
        end
        if isLogin and active and LOGIN_COMMAND and not restoring then
            C_Timer.After(LOGIN_COMMAND_DELAY, function()
                if active then SendCommand(LOGIN_COMMAND) end
            end)
        end

        if (isLogin or isReload) and not restoring then
            C_Timer.After(1.5, CheckForm)
        end
        return
    end
    VisageDB = VisageDB or {}
    local p = VisageDB.pos
    if type(p) == "table" and type(p[1]) == "string" then
        btn:ClearAllPoints()
        btn:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    end

    local savedPx = VisageDB.sizePx
    if not savedPx and VisageDB.size then
        savedPx = ({ Large = 128, Medium = 64, Small = 32 })[VisageDB.size]
    end
    if savedPx then
        for i, z in ipairs(SIZES) do
            if z.px == savedPx then selectedSize = i end
        end
    end
    if VisageDB.minimapSizePx then
        for i, z in ipairs(ATTACHED_SIZES) do
            if z.px == VisageDB.minimapSizePx then attachedSize = i end
        end
    end
    if VisageDB.attached then
        attached = true
        ApplySize()
        PlaceOnMinimap(tonumber(VisageDB.angle) or 0)
    else
        ApplySize()
    end
    UpdateActive()
    if type(VisageDB.customIds) == "table" and #VisageDB.customIds > 0 then
        customIds = VisageDB.customIds
    elseif type(VisageDB.customId) == "number" then

        customIds = { VisageDB.customId }
        VisageDB.customIds = customIds
    end
    if type(VisageDB.arcanum) == "string" and VisageDB.arcanum ~= "" then
        arcanumText = VisageDB.arcanum
    end
    profile = VisageDB.profile
    outfitsEnabled = VisageDB.outfitsEnabled ~= false
    if type(VisageDB.outfits) == "table" then
        outfits.dracthyr = VisageDB.outfits.dracthyr
        outfits.visage = VisageDB.outfits.visage
    end
    if VisageDB.colour == "Disabled" then
        selected = 0
    elseif VisageDB.colour == "Arcanum" and arcanumText then
        selected = ARCANUM
    elseif VisageDB.colour == "Custom" and customIds then
        selected = CUSTOM
    elseif VisageDB.colour then
        for i, c in ipairs(COLOURS) do
            if c.name == VisageDB.colour then selected = i end
        end
    end

end)

SLASH_VISAGE1 = "/visage"

local function PrintHelp()
    local names = {}
    for _, c in ipairs(COLOURS) do names[#names + 1] = c.name:lower() end
    Print("Commands:")
    print("  /visage - toggle form")
    print("  /visage size <very large | large | medium | small | very small>")
    print("  /visage colour <" .. table.concat(names, " | ") .. ">")
    print("  /visage colour custom <id, id, ...>   /visage colour arcanum <text>")
    print("  /visage colour disabled")
    print("  /visage outfit <on | off>   (enable / disable the Mogit options)")
    print("  /visage outfit profile <Mogit profile name | off>")
    print("  /visage outfit <dracthyr | visage> <outfit name | off>")
    print("  /visage show | hide | resetpos | reset | quiet | race")
end

local function SlashSize(arg)
    local want = arg:lower():gsub("%s+", "")
    if want ~= "" then
        for _, z in ipairs(SIZES) do
            if (z.name:lower():gsub("%s+", "")) == want then
                SelectSizeByName(z.name)
                return
            end
        end
    end
    Print("Sizes: very large, large, medium, small, very small. Example: /visage size medium")
end

local function SlashColour(arg)
    local sub, subRest = arg:match("^(%S*)%s*(.-)$")
    local subLower = sub:lower()
    if subLower == "custom" then
        if subRest ~= "" then ApplyCustomText(subRest) else StaticPopup_Show("VISAGE_CUSTOM_ID") end
        return
    elseif subLower == "arcanum" then
        if subRest ~= "" then SetArcanum(subRest) else StaticPopup_Show("VISAGE_ARCANUM") end
        return
    elseif subLower == "disabled" or subLower == "none" or subLower == "off" then
        SelectColour(0)
        return
    end
    local want = arg:lower()
    for i, c in ipairs(COLOURS) do
        if c.name:lower() == want then
            SelectColour(i)
            return
        end
    end
    local names = {}
    for _, c in ipairs(COLOURS) do names[#names + 1] = c.name:lower() end
    Print("Colours: " .. table.concat(names, ", ") .. ", custom, arcanum, disabled. Example: /visage colour "
        .. names[1])
end

local function SlashOutfit(arg)
    local which, name = arg:match("^(%S*)%s*(.-)$")
    which = which:lower()
    if which == "on" or which == "enable" or which == "enabled" then
        SetOutfitsEnabled(true)
        return
    elseif which == "off" or which == "disable" or which == "disabled" then
        SetOutfitsEnabled(false)
        return
    end
    if which == "profile" then
        if name == "" then StaticPopup_Show("VISAGE_PROFILE") else SetProfile(name) end
        return
    end
    if which ~= "dracthyr" and which ~= "visage" then
        Print("Usage: /visage outfit <dracthyr | visage> <outfit name | off>")
        return
    end
    if name == "" then AskOutfit(which) else SetOutfit(which, name) end
end

SlashCmdList["VISAGE"] = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if not IsDracthyr() and cmd ~= "race" then
        Print("Visage is disabled: it only works on Dracthyr characters.")
        return
    end
    if cmd == "" or cmd == "toggle" then
        Visage_Toggle()
    elseif cmd == "size" then
        SlashSize(rest)
    elseif cmd == "colour" or cmd == "color" then
        SlashColour(rest)
    elseif cmd == "outfit" then
        SlashOutfit(rest)
    elseif cmd == "reset" then
        isVisage = false
        Visage_UpdateButton()
        Print("State reset to Visage Form (no commands sent).")
    elseif cmd == "quiet" then
        VisageDB = VisageDB or {}
        VisageDB.quiet = (VisageDB.quiet == false)
        Print("Hiding server replies: " .. (VisageDB.quiet and "on" or "off"))
    elseif cmd == "resetpos" then
        VisageDB = VisageDB or {}
        VisageDB.pos = nil
        VisageDB.attached = false
        attached = false
        ApplySize()
        btn:ClearAllPoints()
        btn:SetPoint(DEFAULT_POINT[1], UIParent, DEFAULT_POINT[2], DEFAULT_POINT[3], DEFAULT_POINT[4])
        RefreshTooltip()
        Print("Button position reset to the default.")
    elseif cmd == "race" then
        local raceName, raceFile, raceID = UnitRace("player")
        Print("Race: " .. tostring(raceName) .. " / " .. tostring(raceFile) .. " / " .. tostring(raceID)
            .. " - Dracthyr: " .. tostring(IsDracthyr()) .. ", active: " .. tostring(active))
    elseif cmd == "hide" then
        SetButtonHidden(true)
    elseif cmd == "show" then
        SetButtonHidden(false)
    else
        PrintHelp()
    end
end
