local _, EditMode = ...
local Transform = {}
EditMode.GrabTransform = Transform
local fallback = {}
local keys = {"z", "scale"}

local function Number(value)
    value = tonumber(value)
    if value and value == value and math.abs(value) < math.huge then return value end
end

function Transform.Settings()
    local db = EditMode.db or EpsilonEditModeDB
    if not db then return fallback end
    if type(db.liteGrab) ~= "table" then db.liteGrab = {} end
    if type(db.liteGrab.initialTransform) ~= "table" then db.liteGrab.initialTransform = {} end
    return db.liteGrab.initialTransform
end

function Transform.Range(key, minimum, maximum)
    local low, high = Number(minimum), Number(maximum)
    local floor, ceiling = key == "scale" and 0.001 or -360, key == "scale" and 50 or 360
    if not low or not high or low < floor or high > ceiling or low > high then
        return nil, key == "scale" and "Scale range must be from 0.001 to 50, smallest first."
            or "Turn range must be from -360 to 360, smallest first."
    end
    return {min=low, max=high}
end

local function Sample(range)
    if range.min == range.max then return range.min end
    return range.min + math.random() * (range.max - range.min)
end

local function Choose()
    local settings, chosen = Transform.Settings(), {}
    for _, key in ipairs(keys) do
        local range = settings[key]
        if type(range) == "table" and range.enabled == true then
            local valid, reason = Transform.Range(key, range.min, range.max)
            if not valid then return nil, reason end
            chosen[key] = Sample(valid)
        end
    end
    return chosen
end

function Transform.PreparePose(pose)
    local chosen, reason = Choose()
    if not chosen then return nil, reason end
    return {x=pose.x, y=pose.y, z=pose.z,
        rx=chosen.z ~= nil and 0 or pose.rx, ry=chosen.z ~= nil and 0 or pose.ry,
        rz=chosen.z or pose.rz, scale=chosen.scale or pose.scale}, nil, chosen
end

function Transform.Prepare(command)
    local chosen, reason = Choose()
    if not chosen then return nil, reason end
    -- An unchanged request retains its original transport bytes and byte limit.
    -- In particular, expanding a short command alias must not reject its envelope.
    if chosen.z == nil and chosen.scale == nil then return command, chosen end
    if chosen.z ~= nil then
        -- Spawn macro Euler arguments are X/Y/Z. Its quaternion reconstruction
        -- reverses X/Z, unlike the ordinary selected-object rotate command.
        chosen.x, chosen.y = 0, 0
        command = command..(" rotate 0 0 %.9f"):format(chosen.z)
    end
    if chosen.scale then command = command..(" scale %.6f"):format(chosen.scale) end
    if #command >= 250 then return nil, "The spawn command is too long with the Spawn turn and scale." end
    return command, chosen
end

local function Defaults(settings, key)
    local range = settings[key]
    local valid = type(range) == "table" and Transform.Range(key, range.min, range.max)
    if valid then valid.enabled = range.enabled == true; return valid end
    return {enabled=false, min=key == "scale" and 1 or 0, max=key == "scale" and 2 or 360}
end

function Transform.ToggleEnabled(key)
    if key ~= "z" and key ~= "scale" then return end
    local settings = Transform.Settings()
    local range = Defaults(settings, key)
    range.enabled = not range.enabled
    local old = type(settings[key]) == "table" and settings[key] or {}
    range.fixed, range.rangeMin, range.rangeMax = old.fixed, old.rangeMin, old.rangeMax
    settings[key] = range
    if EditMode.RefreshLiteControls then EditMode.RefreshLiteControls() end
end

-- The bar's Spawn menu shows each value as off (Camera, 1x), Fixed or Random. The saved shape
-- is unchanged: a Fixed value is a range whose two ends match. fixed, rangeMin and rangeMax only
-- remember the other mode's numbers, so switching back finds them again.
local DEFAULT_RANGE = {z={0, 360}, scale={1, 2}}
local LIMITS = {z={-360, 360}, scale={0.001, 50}}

local function Refresh()
    if EditMode.RefreshLiteControls then EditMode.RefreshLiteControls() end
    -- The bar's Spawn chip shows the new values.
    if EditMode.DockUI and EditMode.DockUI.Refresh then EditMode.DockUI.Refresh() end
end

local function Entry(key)
    local settings = Transform.Settings()
    local range = settings[key]
    if type(range) ~= "table" then range = {}; settings[key] = range end
    if not Transform.Range(key, range.min, range.max) then
        range.min, range.max = DEFAULT_RANGE[key][1], DEFAULT_RANGE[key][2]
    end
    range.enabled = range.enabled == true
    return range
end

function Transform.Mode(key)
    local range = Transform.Settings()[key]
    if type(range) ~= "table" or range.enabled ~= true then return "off" end
    local valid = Transform.Range(key, range.min, range.max)
    return valid and valid.min == valid.max and "fixed" or "random"
end

local function InLimits(key, value)
    value = Number(value)
    if value and value >= LIMITS[key][1] and value <= LIMITS[key][2] then return value end
end

local function LimitText(key)
    return key == "scale" and "Enter a scale from 0.001 to 50." or "Enter a turn from -360 to 360."
end

function Transform.SetMode(key, mode)
    if not LIMITS[key] or (mode ~= "off" and mode ~= "fixed" and mode ~= "random") then return false end
    if Transform.Mode(key) == mode then return true end
    local range = Entry(key)
    if range.min < range.max then range.rangeMin, range.rangeMax = range.min, range.max
    else range.fixed = range.min end
    if mode == "off" then
        range.enabled = false
    elseif mode == "fixed" then
        local value = InLimits(key, range.fixed) or range.min
        range.min, range.max, range.enabled = value, value, true
    else
        local low, high = Number(range.rangeMin), Number(range.rangeMax)
        if not (low and high and low < high and Transform.Range(key, low, high)) then
            low, high = DEFAULT_RANGE[key][1], DEFAULT_RANGE[key][2]
        end
        range.min, range.max, range.enabled = low, high, true
    end
    Refresh()
    return true
end

function Transform.SetFixed(key, value)
    if not LIMITS[key] then return false end
    value = InLimits(key, value)
    if not value then return false, LimitText(key) end
    local range = Entry(key)
    range.min, range.max, range.fixed, range.enabled = value, value, value, true
    Refresh()
    return true
end

-- One end of a Random range. Ends that come to match make the value Fixed.
function Transform.SetBound(key, bound, value)
    if not LIMITS[key] or (bound ~= "min" and bound ~= "max") then return false end
    local range = Entry(key)
    local valid, reason = Transform.Range(key, bound == "min" and value or range.min, bound == "max" and value or range.max)
    if not valid then return false, reason end
    range.min, range.max, range.enabled = valid.min, valid.max, true
    Refresh()
    return true
end

-- What the Settings rows send: {mode=...}, {fixed=v}, {min=v} or {max=v}.
function Transform.Apply(key, request)
    if type(request) ~= "table" then return false end
    if request.mode then return Transform.SetMode(key, request.mode) end
    if request.fixed ~= nil then return Transform.SetFixed(key, request.fixed) end
    if request.min ~= nil then return Transform.SetBound(key, "min", request.min) end
    if request.max ~= nil then return Transform.SetBound(key, "max", request.max) end
    return false
end

local function Round(value, places) return tonumber(("%." .. places .. "f"):format(value)) end

-- Fixed turn and scale from the selected object: its yaw (a spawn keeps no tilt) and its scale.
function Transform.TakeFromSelection()
    local state = EditMode.DockState and EditMode.DockState.Snapshot()
    local target, record = state and state.target, state and state.record
    if not target then return false, "Select an object first." end
    if target.isGroup then return false, "Select one object, not a group." end
    local yaw, scale = Number(record and record.rz), Number(record and record.scale)
    if not yaw or not scale or scale <= 0 then return false, "The selected object has not loaded yet." end
    yaw = Round(yaw % 360, 2)
    if yaw >= 360 then yaw = 0 end
    scale = math.max(LIMITS.scale[1], math.min(LIMITS.scale[2], Round(scale, 3)))
    Transform.SetFixed("z", yaw); Transform.SetFixed("scale", scale)
    return true, yaw, scale
end

local function Short(value, places)
    local text = (("%." .. places .. "f"):format(value):gsub("0+$", ""):gsub("%.$", ""))
    return text == "-0" and "0" or text
end

-- The chip's text, whether anything is random, whether anything is on, and a sentence for its
-- tooltip. The chip keeps numbers short; the tooltip has them in full.
function Transform.Summary()
    local settings, parts, details = Transform.Settings(), {}, {}
    local on, random, count = false, false, 0
    for _, key in ipairs(keys) do
        local mode, range = Transform.Mode(key), settings[key]
        local unit, name = key == "z" and "°" or "×", key == "z" and "Turn" or "Scale"
        if mode == "off" then
            details[#details + 1] = key == "z" and "Turn: faces the camera." or "Scale: its own size."
        else
            on, count = true, count + 1
            if mode == "fixed" then
                parts[#parts + 1] = {key=key, text=Short(range.min, key == "z" and 1 or 2) .. unit}
                details[#details + 1] = name .. ": always " .. Short(range.min, 3) .. unit .. "."
            else
                random = true
                parts[#parts + 1] = {key=key, random=true}
                local valid = Transform.Range(key, range.min, range.max)
                details[#details + 1] = valid and (name .. ": random, " .. Short(valid.min, 3) .. unit .. " to "
                    .. Short(valid.max, 3) .. unit .. ".") or (name .. ": the range is not valid.")
            end
        end
    end
    local text
    -- With nothing set, the chip reads just "Spawn".
    if count == 0 then text = ""
    elseif count == 1 then
        local part = parts[1]
        text = part.random and (part.key == "z" and "Random turn" or "Random scale") or part.text
    elseif parts[1].random and parts[2].random then text = "Random"
    else text = (parts[1].text or "Random") .. " · " .. (parts[2].text or "Random") end
    return text, random, on, table.concat(details, " ")
end

function Transform.CreateControls(parent, resize)
    local ui, expanded = {}, false
    local status
    local function Label(text, x, y)
        local label = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        label:SetPoint("TOPLEFT", x, y); label:SetText(text)
        return label
    end
    local body = CreateFrame("Frame", nil, parent)
    body:SetPoint("TOPLEFT", 8, -137); body:SetSize(268, 80); body:Hide()
    local function Resize()
        local height = status and status:IsShown() and 110 or 80
        body:SetHeight(height); resize(expanded and height + 144 or 140)
    end
    local toggle = CreateFrame("Button", nil, parent)
    toggle:SetSize(268, 24); toggle:SetPoint("TOPLEFT", 8, -105)
    EditMode.LiteButtonSkin.Apply(toggle, "watch", 11); toggle:SetText("Spawn Randomization")
    toggle:SetScript("OnClick", function()
        expanded = not expanded
        if not expanded then for _, field in ipairs(ui.fields) do field:ClearFocus() end end
        body:SetShown(expanded); Resize()
        EditMode.LiteButtonSkin.SetSelected(toggle, expanded)
        ui.Refresh()
    end)
    ui.ToggleButton = toggle
    parent = body
    status = Label("", 0, -84)
    status:SetWidth(268); status:SetHeight(30); status:SetJustifyH("LEFT")
    status:SetTextColor(0.8, 0.8, 0.8); status:Hide()
    local function Check(text, y, callback)
        local check = CreateFrame("CheckButton", nil, body)
        check:SetSize(22, 22); check:SetPoint("TOPLEFT", 0, y)
        local art = EditMode.MEDIA.."housing-options-checkbox.blp"
        check:SetNormalTexture(art); check:SetPushedTexture(art)
        check:SetHighlightTexture(art, "ADD"); check:SetCheckedTexture(art)
        for _, texture in ipairs({check:GetNormalTexture(), check:GetPushedTexture(), check:GetHighlightTexture()}) do
            texture:SetTexCoord(1/64,31/64,1/64,30/64)
        end
        check:GetHighlightTexture():SetAlpha(0.35)
        check:GetCheckedTexture():SetTexCoord(1/64,31/64,32/64,61/64)
        Label(text, 27, y-6)
        check:SetHitRectInsets(0, -64, 0, 0)
        check:SetScript("OnClick", function(self) callback(not not self:GetChecked()); ui.Refresh() end)
        return check
    end
    Label("Randomize", 0, 0); Label("Minimum", 105, 0); Label("Maximum", 189, 0)
    ui.rows, ui.fields = {}, {}
    for index, key in ipairs(keys) do
        local y = -16-(index-1)*31
        local row = {}
        row.check = Check(key == "scale" and "Scale" or "Turn (deg)", y, function(value)
            local settings = Transform.Settings()
            settings[key] = Defaults(settings, key); settings[key].enabled=value
        end)
        local function Field(bound, x)
            local field = CreateFrame("EditBox", nil, body, "InputBoxTemplate")
            field:SetSize(70, 24); field:SetPoint("TOPLEFT", x, y)
            field:SetAutoFocus(false); field:SetMaxLetters(12)
            EditMode.LiteButtonSkin.Font(field, 11)
            field:SetScript("OnTextChanged", function(self, user) if user then self.dirty=true end end)
            field:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
            field:SetScript("OnEscapePressed", function(self) self.dirty=false; self:ClearFocus(); ui.Refresh() end)
            field:SetScript("OnEditFocusLost", function(self)
                if self.dirty then
                    local settings = Transform.Settings()
                    local range = Defaults(settings, key); range[bound] = self:GetText()
                    local valid, reason = Transform.Range(key, range.min, range.max)
                    if valid then valid.enabled=range.enabled; settings[key]=valid end
                    status:SetText(reason or ""); status:SetShown(reason ~= nil); Resize()
                    self.dirty = false
                end
                ui.Refresh()
            end)
            ui.fields[#ui.fields+1] = field
            return field
        end
        row.min, row.max = Field("min", 105), Field("max", 189)
        ui.rows[key] = row
    end
    function ui.Refresh()
        if not expanded or not body:IsVisible() then return end
        local settings = Transform.Settings()
        for _, key in ipairs(keys) do
            local range, row = Defaults(settings, key), ui.rows[key]
            if (not not row.check:GetChecked()) ~= range.enabled then row.check:SetChecked(range.enabled) end
            for _, bound in ipairs({"min", "max"}) do
                local field, value = row[bound], ("%g"):format(range[bound])
                if not field:HasFocus() and field:GetText() ~= value then field:SetText(value) end
            end
        end
    end
    resize(140); ui.Refresh()
    return ui
end
