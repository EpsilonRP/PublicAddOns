local ADDON, EditMode = ...
local light = EpsilonEditModeBar
local axes = { "X", "Y", "Z" }
-- A code in plain words (EditMode.ReasonText, Feedback.lua); a sentence as it is.
local function plainReason(reason, context, rest)
    if EditMode.ReasonText then return EditMode.ReasonText(reason, context, rest) end
    return reason
end
local settings, grabSettings, refresh, clearInputs
local Actions = EditMode.LiteActions
local Noclip = EditMode.LiteNoclip
local stepFields, offsetFields, rotationFields = {}, {}, {}
local positionFields, objectRotationFields, scaleField = {}, {}
local PREFIX = "EPSILON_EDIT_MODE_"

-- Compare actual widget values so user edits normalize after focus loss.
-- Caching only the desired text would miss an external or interactive change.
local function SetText(widget, value)
    if widget:GetText() ~= value then widget:SetText(value) end
end
local function SetEnabled(widget, value)
    value = not not value
    local current = widget.IsEnabled and widget:IsEnabled()
    if current == nil or (current == true or current == 1) ~= value then widget:SetEnabled(value) end
end
local function SetChecked(widget, value)
    value = not not value
    if (not not widget:GetChecked()) ~= value then widget:SetChecked(value) end
end
local function SetShown(widget, value)
    value = not not value
    if not widget.IsShown or (not not widget:IsShown()) ~= value then widget:SetShown(value) end
end
local function SetValue(widget, value)
    if not widget.GetValue or widget:GetValue() ~= value then widget:SetValue(value) end
end
local function SetHeight(widget, value)
    if not widget.GetHeight or widget:GetHeight() ~= value then widget:SetHeight(value) end
end
local function SetTextColor(widget, r, g, b)
    local cr, cg, cb, ca
    if widget.GetTextColor then cr,cg,cb,ca=widget:GetTextColor() end
    if cr~=r or cg~=g or cb~=b or ca~=1 then widget:SetTextColor(r,g,b) end
end

local function Number(value)
    value = tonumber(value)
    if value and value == value and math.abs(value) < math.huge then return value end
end

local function Format(value)
    return ("%.6f"):format(value):gsub("0+$", ""):gsub("%.$", "")
end

local function GetWheelMode()
    if settings and (settings.wheelMode == "custom" or settings.wheelMode == "precise") then return settings.wheelMode end
    return "standard"
end
local function GetWheelTurn()
    local mode = GetWheelMode()
    return mode == "custom" and settings.wheelTurn or mode == "precise" and 1 or 15
end
local function GetWheelScale()
    local mode = GetWheelMode()
    return mode == "custom" and settings.wheelScale or mode == "precise" and 1.01 or 1.1
end
-- Snap has no scale step of its own: a snapped scale step is Precision's scale per notch less one
-- (0.1 for Standard, 0.01 for Precise). Rounded so 1.001 gives 0.001, not 0.000999...
local function GetScaleStep()
    return math.floor((GetWheelScale() - 1) * 1e6 + .5) / 1e6
end

local function Offset(value, step)
    -- Zero has no grid interval. Retain its offset so enabling that axis is reversible.
    return step > 0 and value % step or value
end

local function GridAxes()
    -- Match TranslationSnap::Frame::FromEuler and the object's X * Y * Z rotation.
    local x, y, z = math.rad(settings.gridRotationX), math.rad(settings.gridRotationY), math.rad(settings.gridRotationZ)
    local cx, sx, cy, sy, cz, sz = math.cos(x), math.sin(x), math.cos(y), math.sin(y), math.cos(z), math.sin(z)
    return {{cy*cz, cy*sz, -sy},
        {sx*sy*cz-cx*sz, sx*sy*sz+cx*cz, sx*cy},
        {cx*sy*cz+sx*sz, cx*sy*sz-sx*cz, cx*cy}}
end

local function Selected(allowGroup)
    if not EditMode.LiteMode.IsToolsActive() then return end
    local session = EditMode.Session
    local target = session and session.targets[session.foreground]
    if not target or not target.spawn or (target.isGroup and not allowGroup)
        or not EditMode.ContextMatches(target.context) then return end
    local record = session.observations[target.spawn]
    if not record or record.context ~= target.context
        or not EditMode.ObjectRecords.SameGuid(record.guid, target.guid) then return end
    return target, record
end

-- out, when given, is filled and returned instead of new tables. Only Publish passes one: it
-- runs on every dock refresh and keeps nothing it reads.
local function SelectionDimensions(out)
    local result = out or {}
    local target = Selected()
    local ready = target and tonumber(_G[PREFIX.."LITEDIMGEN"]) == target.generation
        and tonumber(_G[PREFIX.."LITEDIMWORLD"]) == tonumber(_G[PREFIX.."BRIDGEWORLD"])
        and tonumber(_G[PREFIX.."LITEDIMSPACE"]) == tonumber(EPSILON_EDIT_MODE_SPACE)
        and (tonumber(_G[PREFIX.."LITEDIMROTMODE"]) or 0) == settings.gridRotationMode
    if ready and settings.gridRotationMode == 1 then
        for _, axis in ipairs(axes) do
            if math.abs((tonumber(_G[PREFIX.."LITEDIMROT"..axis]) or -1000) - settings["gridRotation"..axis]) >= 0.0001 then
                ready = false
            end
        end
    end
    for i, axis in ipairs(axes) do
        local dimension=Number(_G[PREFIX.."LITEDIM"..axis])
        if not dimension or dimension<0 then ready=false end
        result[i]=dimension and math.max(0,dimension) or 0
    end
    if not ready then
        if out then out[1], out[2], out[3] = 0, 0, 0; return out, false, target end
        return {0,0,0}, false, target
    end
    return result, ready, target
end

local selectionScratch = {0, 0, 0}
local function Dimensions(out)
    local dimensions, ready = SelectionDimensions(out and selectionScratch or nil)
    local result = out or {}
    for i = 1, 3 do result[i] = settings.mode == 2 and dimensions[i] or settings.step[i] end
    return result, ready
end
local publishSteps = {0, 0, 0}

local function Publish()
    if not settings then return end
    if EditMode.LayoutsSnapping then EditMode.LayoutsSnapping.UpdateLinkedSteps(settings) end
    local instructionsChanged = _G[PREFIX.."LITESNAPMODE"] ~= (settings.enabled and settings.mode or 0)
        or _G[PREFIX.."LITESIZEMODE"] ~= settings.mode or _G[PREFIX.."LITESNAPTYPE"] ~= settings.snapType
    local config = settings.snapType == 0 and settings.incremental or settings.grid
    config.mode, config.step = settings.mode, settings.step
    _G[PREFIX.."LITESNAPMODE"] = settings.enabled and settings.mode or 0
    _G[PREFIX.."LITESIZEMODE"] = settings.mode
    _G[PREFIX.."LITESNAPTYPE"] = settings.snapType
    local wheelMode = GetWheelMode()
    settings.rotationPrecise = wheelMode == "precise" -- Retained preference compatibility.
    _G[PREFIX.."LITEROTPRECISE"] = wheelMode == "custom" and 2 or settings.rotationPrecise and 1 or 0
    _G[PREFIX.."GRABROT"] = GetWheelTurn()
    _G[PREFIX.."GRABSCALE"] = GetWheelScale()
    -- The runtime's snapped scale step (gizmo scale, nudge keys) follows Precision. Wheel scaling never snaps.
    _G[PREFIX.."SNAPSCALE"] = GetScaleStep()
    _G[PREFIX.."LITEROTSTEP"] = settings.rotationStep
    _G[PREFIX.."LITEPLACEMENT_BASE"] = grabSettings and grabSettings.collisionPoint or 2
    -- Legacy Full labels/options mirror the shared controls, never own them.
    _G[PREFIX.."SNAP"] = settings.enabled and 1 or 0
    _G[PREFIX.."SNAPMOVE"] = settings.mode == 2 and 2 or 1
    _G[PREFIX.."SNAPGRID"] = settings.step[1]
    _G[PREFIX.."SNAPROT"] = settings.rotationStep
    _G[PREFIX.."PLACEMENT_BASE"] = grabSettings and grabSettings.collisionPoint or 2
    local legacy = EpsilonEditModeDB.snap
    if legacy then
        legacy.on, legacy.move = _G[PREFIX.."SNAP"], _G[PREFIX.."SNAPMOVE"]
        legacy.grid, legacy.rot = settings.step[1], settings.rotationStep
    end
    local options = EpsilonEditModeDB.options
    if options then
        options.snap, options.snapMove = _G[PREFIX.."SNAP"], _G[PREFIX.."SNAPMOVE"]
        options.placementBase = _G[PREFIX.."PLACEMENT_BASE"]
    end
    _G[PREFIX.."LITEGRIDROTMODE"] = settings.gridRotationMode
    for _, axis in ipairs(axes) do _G[PREFIX.."LITEGRIDROT"..axis] = settings["gridRotation"..axis] end
    _G[PREFIX.."GRIDSURFACE"] = settings.gridProjection == "plane" and 0 or 1
    -- Height while placing or carrying with Snap on: 1 keeps the surface's height (Surface).
    _G[PREFIX.."LITESNAPREST"] = settings.placementHeight == "surface" and 1 or 0
    _G[PREFIX.."LITEGRIDALWAYS"] = settings.gridAlwaysOn and 1 or 0
    _G[PREFIX.."LITEGRIDPLANES"] = (settings.gridAxisX and 1 or 0)
        + (settings.gridAxisY and 2 or 0) + (settings.gridAxisZ and 4 or 0)
    local steps = Dimensions(publishSteps)
    -- Keep a sampled position fixed in world space when the custom grid turns.
    local anchor = settings.positionAnchor
    if anchor and settings.gridRotationMode == 1 then
        local basis = GridAxes()
        for i = 1, 3 do
            settings.offset[i] = anchor[1]*basis[i][1] + anchor[2]*basis[i][2] + anchor[3]*basis[i][3]
        end
    end
    for i, axis in ipairs(axes) do
        settings.offset[i] = Offset(settings.offset[i], steps[i])
        _G[PREFIX.."LITESTEP"..axis] = settings.step[i]
        _G[PREFIX.."LITEOFFSET"..axis] = settings.offset[i]
    end
    if instructionsChanged and EditMode.UpdateInstructions then EditMode.UpdateInstructions() end
end

local function SetSnapType(value)
    if not settings or (value ~= 0 and value ~= 1) then return end
    if clearInputs then clearInputs() end
    CloseDropDownMenus()
    Publish()
    settings.snapType = value
    if not settings.layoutsSnapSchema then
        local config = value == 0 and settings.incremental or settings.grid
        settings.mode, settings.step = config.mode, config.step
    end
    if refresh then refresh() end
end

local function SetMode(mode)
    if not settings then return end
    if settings.layoutsSnapSchema and EditMode.LayoutsSnapping and (mode == 2 or mode == 3) then
        return EditMode.LayoutsSnapping.LinkAll(mode == 2)
    end
    if mode == 0 then settings.enabled = false
    elseif mode == 3 or (mode == 2 and settings.snapType == 1) then
        if mode == 3 and settings.mode == 2 then settings.step = Dimensions() end
        settings.mode = mode
    else return end
    Publish()
    if refresh then refresh() end
end

local function SetNumber(kind, index, text)
    if not settings then return false end
    local value = Number(text)
    if (kind ~= "step" and kind ~= "offset" and kind ~= "rotation") or not axes[index] or not value
        or (kind == "step" and (value < 0 or value > 50000))
        or (kind == "offset" and math.abs(value) > 1000000) then return false end
    if kind == "step" then
        -- Capture all displayed dimensions before editing one of them.
        if settings.mode == 2 then
            settings.step = Dimensions()
            settings.mode = 3
        end
    end
    if settings.layoutsSnapSchema then
        if kind == "step" then
            settings.stepLink = {false, false, false}
            if settings.layoutsSnapSchema == 2 then
                settings.stepMode = "uniform"
                if settings.staticPerAxis and type(settings.staticSteps) == "table" then
                    -- A step for each axis keeps the other two.
                    settings.staticSteps[index] = value
                else
                    settings.uniformStep = value
                    settings.step = {value, value, value}
                end
            end
        else settings.positionAnchorEdited = true end
    end
    if kind == "rotation" then
        settings["gridRotation"..axes[index]] = value % 360
        settings.alignmentSource = nil
    elseif kind == "offset" then
        settings.positionAnchor[index] = value
        settings.alignmentSource = nil
    else settings.step[index] = value end
    Publish()
    return true
end

-- One sample of an object's position, rotation or both, named after it.
local function WriteSample(position, rotation, x, y, z, rx, ry, rz, name)
    if clearInputs then clearInputs() end
    if position and rotation and settings.layoutsSnapSchema then settings.snapType=1 end
    if position then settings.positionAnchor = {x, y, z} end
    if rotation then settings.gridRotationX, settings.gridRotationY, settings.gridRotationZ = rx % 360, ry % 360, rz % 360 end
    settings.alignmentSource = position and rotation and "selected" or nil
    settings.positionAnchorName = tostring(name):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    settings.positionAnchorEdited = not (position and rotation)
    Publish()
    if refresh then refresh() end
    return true
end

local function CaptureSelected(position, rotation, readyAction)
    local selected = Actions and Actions.Target()
    if selected and selected.isGroup then return false end
    if not readyAction and Actions then
        return Actions.Run(function() return CaptureSelected(position, rotation, true) end, true)
    end
    local target, record = Selected()
    if not target then return "pending" end
    -- Capture a single exact observation atomically. Selection geometry is not
    -- required: changing the angle invalidates its projection until the next pump.
    local x, y, z = Number(record.x), Number(record.y), Number(record.z)
    local rx, ry, rz = Number(record.rx), Number(record.ry), Number(record.rz)
    if EditMode.LayoutsSnapping then
        local sample=EditMode.LayoutsSnapping.ReadPivot(target)
        if not sample then return "pending" end
        -- The object's own rotation stays, in World as well as Local.
        x,y,z=sample.x,sample.y,sample.z
    end
    if position and (not x or not y or not z) then return false end
    if rotation and (not rx or not ry or not rz) then return false end
    local sampleName = tostring(EditMode.ObjectRecords.Name(record, "Object " .. tostring(target.spawn)))
    local count=EditMode.MultiSelection and EditMode.MultiSelection.Count() or 0
    if count>1 then sampleName=sampleName.." and "..(count-1).." more" end
    return WriteSample(position, rotation, x, y, z, rx, ry, rz, sampleName)
end

-- T while placing or carrying gives a Fixed grid a full sample of the object it lined up with,
-- exactly as Set From Selection would. It applies at once: a placement or carry keeps the
-- selection actions busy, so this never waits for them. Rotations are degrees (X, Y, Z).
local function ApplyAlignmentSample(x, y, z, rx, ry, rz, name)
    if not settings then return false end
    x, y, z, rx, ry, rz = Number(x), Number(y), Number(z), Number(rx), Number(ry), Number(rz)
    if not (x and y and z and rx and ry and rz) then return false end
    if math.abs(x) > 1000000 or math.abs(y) > 1000000 or math.abs(z) > 1000000 then return false end
    return WriteSample(true, true, x, y, z, rx, ry, rz, name or "Object")
end

local function SetFromSelected(readyAction)
    return CaptureSelected(true, false, readyAction)
end

local function AlignmentFromSelected(readyAction)
    return CaptureSelected(true, true, readyAction)
end

local function SetGridRotation(text, index)
    return SetNumber("rotation", index or 3, text)
end

local function GridRotationFromSelected(readyAction)
    return CaptureSelected(false, true, readyAction)
end

local function ResetGrid()
    if not settings then return end
    if clearInputs then clearInputs() end
    settings.positionAnchor = {0, 0, 0}
    settings.gridRotationX, settings.gridRotationY, settings.gridRotationZ = 0, 0, 0
    settings.alignmentSource = nil
    settings.positionAnchorName, settings.positionAnchorEdited = nil, false
    refresh()
end

local function SetMoveStep(text)
    local value = Number(text)
    if not settings or not value or value < 0 or value > 50000 then return false end
    settings.step = {value, value, value}
    if settings.layoutsSnapSchema then
        settings.stepLink = {false, false, false}
        -- One value on every axis is Static's one step.
        if settings.layoutsSnapSchema == 2 then settings.stepMode, settings.uniformStep, settings.staticPerAxis = "uniform", value, false end
    end
    settings.mode = 3
    Publish()
    return true
end

local function Busy(target)
    return not target or EPSILON_EDIT_MODE_CARRYACTIVE == 1
        or EPSILON_EDIT_MODE_PREVIEWACTIVE == 1 or EditMode.IsResolving()
        or EditMode.HasPendingAdoption() or EditMode.Clipboard.paste
        or EditMode.Session:HasPending(target.spawn)
end

local function TransformPose(record)
    if not record then return end
    local pose = {}
    for _, key in ipairs({"x", "y", "z", "rx", "ry", "rz", "scale"}) do
        pose[key] = Number(record[key])
        if not pose[key] then return end
    end
    if pose.scale <= 0 or pose.scale > 50 then return end
    return pose
end

-- A field edit sends a whole pose built from the selection's record, so it waits for an exact
-- one: legacy text rounds poses to six significant digits, and the read it starts replaces it.
local function ExactPose(record)
    if record and record.rounded then return end
    return TransformPose(record)
end

-- The point a typed scale keeps in place: the one the Scale gizmo scales about (a vertex picked
-- with V, Box center or Mesh bottom), in world space, as the runtime publishes it for this
-- selection. Nil when the gizmo would scale about the origin too: the Pivot is Origin, or its point
-- is not there (a Vertex pivot not picked yet, bounds still loading). "pending" while the point is
-- published for another selection or roster, which the next frame settles.
local function ScalePivot(target)
    if (tonumber(_G[PREFIX.."LITEPIVOTPOINT"]) or 0) == 0 then return end
    if tonumber(_G[PREFIX.."LITEPIVOTVALID"]) ~= 1 then return end
    local snapping = EditMode.LayoutsSnapping
    if not (snapping and snapping.ReadPivot) then return end
    return snapping.ReadPivot(target) or "pending"
end

-- Sets pose's scale and moves its origin so the pivot (a world point) stays where it is. The
-- rotation does not change, so for an even scale T' = W + k(T - W), with k the new scale over the
-- old, is W - R S' L without needing L or R.
local function ScaleAbout(pose, scale, pivot)
    local ratio = scale / pose.scale
    pose.x = pivot.x + (pose.x - pivot.x) * ratio
    pose.y = pivot.y + (pose.y - pivot.y) * ratio
    pose.z = pivot.z + (pose.z - pivot.z) * ratio
    pose.scale = scale
end

local transformDisplay, lastTransformPose

local function SameTransformTarget(a, b)
    return a and b and a.spawn == b.spawn and a.world == b.world
        and a.context == b.context
        and (a.generation == b.generation or EditMode.ObjectRecords.SameGuid(a.guid, b.guid))
end

local function CopyPose(pose)
    if not pose then return end
    local copy = {}
    for _, key in ipairs({"x", "y", "z", "rx", "ry", "rz", "scale"}) do copy[key] = pose[key] end
    return copy
end

local function StageTransform(target, apply)
    local pose
    if transformDisplay and SameTransformTarget(transformDisplay.target, target) then
        local op = transformDisplay.op
        if op and op.terminal then pose = TransformPose(op.observed)
        else pose = transformDisplay.pose end
    end
    local selected, record = Selected(true)
    if not pose and selected and SameTransformTarget(selected, target) then
        pose = TransformPose(record)
    end
    if not pose and lastTransformPose and SameTransformTarget(lastTransformPose.target, target) then
        pose = lastTransformPose.pose
    end
    if not pose then return end
    pose = CopyPose(pose)
    apply(pose)
    local display = { target=target, pose=pose }
    transformDisplay = display
    return display
end

local function TransformPreview(target)
    local display=transformDisplay
    if not display or display.op or not target or display.target.generation~=target.generation
        or not SameTransformTarget(display.target,target) then return end
    for _,item in ipairs(Actions.queue) do
        if item.target==display.target and item.context==target.context then return CopyPose(display.pose) end
    end
end

-- The generation whose target TransformPreview can answer for, if any: a caller asking about
-- many targets asks TransformPreview for that one alone.
local function TransformPreviewGeneration()
    local display=transformDisplay
    return display and not display.op and display.target and display.target.generation or nil
end

local function FinishTransformAction(display, result, submittedPose)
    if not display or transformDisplay ~= display then return result end
    if type(result) == "table" and result.manual then
        display.op = result
        display.pose = CopyPose(result.pose) or submittedPose or display.pose
    elseif result ~= "pending" then
        transformDisplay = nil
    end
    if refresh then refresh() end
    return result
end

local function AdmitTransform(target, tool, pose)
    local result, reason, reported = EditMode.Session:AdmitManualTransform(target, tool, pose)
    if result == nil and not reported and EditMode.Feedback and EditMode.Feedback.Error then
        EditMode.Feedback.Error(plainReason(reason) or "That change couldn't be sent. Try again.")
    end
    return result
end

local function SetTransform(kind, index, text, owner)
    local value = Number(text)
    local axis = axes[index]
    if kind ~= "position" and kind ~= "rotation" and kind ~= "scale" then return false end
    if kind ~= "scale" and not axis then return false end
    if kind == "scale" and (not value or value <= 0.0001 or value > 50) then
        if EditMode.Feedback and EditMode.Feedback.Error then
            EditMode.Feedback.Error("Scale must be above 0 and at most 50.")
        end
        return false
    end
    if not value or math.abs(value) > 1000000 then return false end
    local selected = Actions and Actions.Target()
    if not selected or (owner and not SameTransformTarget(selected, owner)) then return false end
    local key = kind == "scale" and "scale" or (kind == "rotation" and "r" or "")..axis:lower()
    -- A typed scale keeps the gizmo's pivot where it is, as the Scale gizmo does.
    local shown = kind == "scale" and ScalePivot(selected)
    local display = StageTransform(selected, function(pose)
        if type(shown) == "table" then ScaleAbout(pose, value, shown) else pose[key] = value end
    end)
    local accepted = Actions.Run(function()
        local target, record = Selected(true)
        if not target then return "pending" end
        if owner and not SameTransformTarget(target, owner) then
            return FinishTransformAction(display, false)
        end
        local pose = ExactPose(record)
        if not pose then return "pending" end
        local tool = kind == "position" and 1 or kind == "rotation" and 2 or 3
        if pose[key] == value then return FinishTransformAction(display, true) end
        -- Read the pivot now: an edit this one waited for can have moved it. Tool 4 sends the
        -- position with the scale, in one edit and one undo step.
        local pivot = kind == "scale" and ScalePivot(target)
        if pivot == "pending" then return "pending" end
        if pivot then ScaleAbout(pose, value, pivot); tool = 4 else pose[key] = value end
        return FinishTransformAction(display, AdmitTransform(target, tool, pose), pose)
    end, true)
    if not accepted and transformDisplay == display then transformDisplay = nil end
    return accepted
end

local function SetPose(desired, owner, tool)
    local selected = Actions and Actions.Target()
    if not selected or selected.isGroup or not SameTransformTarget(selected, owner) then return false end
    local frozen = TransformPose(desired)
    if not frozen then return false end
    for _,value in pairs(frozen) do if math.abs(value)>1000000 then return false end end
    local display = StageTransform(selected, function(pose)
        for key, value in pairs(frozen) do pose[key] = value end
    end)
    local accepted = Actions.Run(function()
        local target, record = Selected()
        if not target then return "pending" end
        if not SameTransformTarget(target, owner) then return FinishTransformAction(display, false) end
        local pose = ExactPose(record)
        if not pose then return "pending" end
        local changed = false
        for key, value in pairs(frozen) do
            changed = changed or math.floor(pose[key]*10000+.5) ~= math.floor(value*10000+.5)
        end
        if not changed then return FinishTransformAction(display, true) end
        return FinishTransformAction(display, AdmitTransform(target, tool, frozen), frozen)
    end, true)
    if not accepted and transformDisplay == display then transformDisplay = nil end
    return accepted
end

local function ResetTransform(kind, index, owner)
    local group=Actions and Actions.Target()
    if group and group.isGroup and kind=="position" then return false end
    if kind ~= "position" and kind ~= "rotation" and kind ~= "scale" then return false end
    if index and (kind == "scale" or not axes[index]) then return false end
    local selected = Actions and Actions.Target()
    if not selected or (owner and not SameTransformTarget(selected, owner)) then return false end
    -- Reset to 1 keeps the pivot where it is too, as a typed scale does.
    local shown = kind == "scale" and ScalePivot(selected)
    local display = StageTransform(selected, function(pose)
        if kind == "scale" then
            if type(shown) == "table" then ScaleAbout(pose, 1, shown) else pose.scale = 1 end
        else
            for i, axis in ipairs(axes) do
                if not index or index == i then
                    pose[(kind == "rotation" and "r" or "")..axis:lower()] = 0
                end
            end
        end
    end)
    local accepted = Actions.Run(function()
        local target, record = Selected(true)
        if not target then return "pending" end
        if owner and not SameTransformTarget(target, owner) then
            return FinishTransformAction(display, false)
        end
        local pose = ExactPose(record)
        if not pose then return "pending" end
        local tool, changed = kind == "position" and 1 or kind == "rotation" and 2 or 3, false
        if kind == "scale" then
            changed = pose.scale ~= 1
            local pivot = changed and ScalePivot(target)
            if pivot == "pending" then return "pending" end
            if pivot then ScaleAbout(pose, 1, pivot); tool = 4 else pose.scale = 1 end
        else
            for i, axis in ipairs(axes) do
                if not index or index == i then
                    local key = (kind == "rotation" and "r" or "") .. axis:lower()
                    changed = changed or pose[key] ~= 0
                    pose[key] = 0
                end
            end
        end
        if not changed then return FinishTransformAction(display, true) end
        return FinishTransformAction(display, AdmitTransform(target, tool, pose), pose)
    end, true)
    if not accepted and transformDisplay == display then transformDisplay = nil end
    -- Retail housing's Reset button sound.
    if accepted and EditMode.HousingSounds then EditMode.HousingSounds.Play("reset") end
    return accepted
end

local function Grab(copy, readyAction)
    if EditMode.SelectionClipboard and EditMode.SelectionClipboard.IsAssembly() then
        if copy then return EditMode.SelectionClipboard.Copy(true) end
        return EditMode.SelectionClipboard.Grab()
    end
    local selected = Actions and Actions.Target()
    if selected and selected.isGroup then return false end
    if not readyAction and Actions then return Actions.Run(function() return Grab(copy, true) end, true) end
    local target, record = Selected()
    if Busy(target) then return "pending" end
    if copy then
        if EditMode.Clipboard:Save(target.spawn, record) then EditMode.PasteClipboard(true) end
    else
        EditMode.AdoptSpawn(record.spawn, record.entry, record.x, record.y, record.z,
            nil, true, target.generation, record)
    end
end

local function Delete(readyAction)
    local selected = Actions and Actions.Target()
    if not readyAction and Actions then return Actions.Run(function() return Delete(true) end, true) end
    if selected and selected.isGroup then
        if Busy(selected) then return "pending" end
        return EditMode.GroupEditing.Delete(selected.spawn, selected.generation, selected.world)
    end
    local target, record = Selected()
    if Busy(target) then return "pending" end
    local generation, context = target.generation, target.context
    EditMode.DeleteSpawn(target.spawn, record.raw, function(success)
        if success and EditMode.GetSelectionToken() == generation
            and EditMode.ContextMatches(context) then EditMode.DropSelection() end
    end)
end

local function Tooltip(widget, title, body)
    local function Show(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title, 1, 1, 1)
        local text = type(body) == "function" and body() or body
        if text then GameTooltip:AddLine(text, 0.82, 0.82, 0.82, true) end
        GameTooltip:Show()
    end
    widget:SetScript("OnEnter", Show)
    widget:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return Show
end

local function Label(text, x, y, parent)
    local label = (parent or light):CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", x, y)
    label:SetText(text)
    EditMode.LiteButtonSkin.Font(label, 11)
    return label
end

local function Button(name, text, width, x, y, callback, parent)
    local button = CreateFrame("Button", name, parent or light)
    button:SetSize(width, 24)
    button:SetPoint("TOPLEFT", x, y)
    EditMode.LiteButtonSkin.Apply(button, "watch", 12)
    button:SetText(text)
    button:SetScript("OnClick", callback)
    return button
end

local function Dropdown(name, x, y, width, choices, getter, setter, parent)
    local dropdown = CreateFrame("Frame", name, parent or light, "UIDropDownMenuTemplate")
    dropdown:SetPoint("TOPLEFT", x - 16, y + 4)
    UIDropDownMenu_SetWidth(dropdown, width)
    EditMode.LiteButtonSkin.Dropdown(dropdown, width)
    UIDropDownMenu_Initialize(dropdown, function(_, level)
        for _, choice in ipairs(choices) do
            local value = choice[1]
            local info = UIDropDownMenu_CreateInfo()
            info.text, info.value = choice[2], value
            info.checked = getter() == value
            info.func = function() setter(value); refresh() end
            UIDropDownMenu_AddButton(info, level)
        end
    end)
    dropdown.Refresh = function()
        for index, choice in ipairs(choices) do
            if getter() == choice[1] then
                -- 9.2.7 selection setters redraw the shared popup for any owner.
                -- Store a row ID (also handles false-valued choices), then only
                -- refresh the popup when it belongs to this dropdown.
                dropdown.selectedName, dropdown.selectedValue = nil, nil
                dropdown.selectedID = index
                if UIDROPDOWNMENU_OPEN_MENU == dropdown then
                    UIDropDownMenu_Refresh(dropdown, nil, 1)
                end
                UIDropDownMenu_SetText(dropdown, choice[2])
                return
            end
        end
    end
    dropdown:HookScript("OnShow", dropdown.Refresh)
    dropdown.Refresh()
    return dropdown
end

local function Fields(kind, y, list, parent)
    for i, axis in ipairs(axes) do
        local x = 8 + (i - 1) * 94
        Label(axis, x, y - 6, parent)
        local field = CreateFrame("EditBox", "EpsilonEditModeLite"..(kind == "rotation" and "GridRotation" or kind)..axis, parent, "InputBoxTemplate")
        field:SetSize(65, 24)
        EditMode.LiteButtonSkin.Font(field, 11)
        field:SetPoint("TOPLEFT", x + 18, y)
        field:SetAutoFocus(false)
        field:SetMaxLetters(18)
        field:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
        field:SetScript("OnEscapePressed", function(self) self.dirty = false; self:ClearFocus(); refresh() end)
        field:SetScript("OnTextChanged", function(self, userInput)
            if userInput then
                self.dirty = true
                -- A valid keystroke immediately switches Object Size to Custom, while
                -- incomplete numeric input remains untouched until the edit is finished.
                if kind == "step" then SetNumber(kind, i, self:GetText()) end
            end
        end)
        field:SetScript("OnEditFocusLost", function(self)
            if self.dirty then SetNumber(kind, i, self:GetText()); self.dirty = false end
            refresh()
        end)
        field:SetScript("OnTabPressed", function(self)
            self:ClearFocus()
            list[i % 3 + 1]:SetFocus()
            list[i % 3 + 1]:HighlightText()
        end)
        Tooltip(field, (kind == "step" and "Snap " or kind == "rotation" and "Grid Rotation " or "Grid Position ")..axis,
            kind == "step" and "World units. Zero allows smooth movement on this axis. Editing Object Size dimensions selects Custom."
                or kind == "rotation" and "Grid orientation in degrees, using the same X, Y and Z rotation as objects. Independent of Pivot. From Selected copies all three angles."
                or "Grid origin in world coordinates. Changing grid size or rotation keeps this position fixed.")
        list[i] = field
    end
end

local grab = Button("EpsilonEditModeLiteGrab", "Grab", 128, 16, -143,
    function() Grab(EditMode.ModifierBindingDown("duplicate")) end)
Tooltip(grab, "Grab", function()
    return "Grab the selected object to place it. Hold " .. EditMode.FormatBindingKey(EditMode.GetModifierBinding("duplicate")) ..
        " while clicking to grab a copy. Right-click in the world to cancel placement."
end)
local delete = Button("EpsilonEditModeLiteDelete", "Delete", 128, 156, -143, function() Delete() end)
Tooltip(delete, "Delete", function()
    local target = Actions and Actions.Target()
    if target and target.isGroup then return "Delete the selected group. Group deletion cannot be undone in Edit Mode." end
    return "Delete the selected object. Use Undo to restore it."
end)
Label("Pivot", 16, -179)
local pivot = Dropdown("EpsilonEditModeLitePivot", 48, -171, 92,
    {{0, "Global"}, {1, "Local"}}, function() return EPSILON_EDIT_MODE_SPACE end,
    function(value) EditMode.SetPivotSpace(value) end)
Tooltip(pivot.Button, "Pivot Space", "Local: the gizmo axes follow the object's rotation, so movement and rotation follow its own directions.\n\nGlobal: the gizmo axes stay aligned with the world, regardless of the object's rotation.")

local function HistoryButton(direction, title, x)
    local function Available()
        local history = EditMode.History
        local check = history and history["Can"..title]
        return type(check) == "function" and check(history) and true or false
    end
    local button = Button("EpsilonEditModeLite"..title, title, 56, x, -171, function()
        local history = EditMode.History
        if Available() and type(history[title]) == "function" then history[title](history) end
        if refresh then refresh() end
    end)
    -- Disabled history still explains an empty stack or an edit awaiting confirmation.
    button:SetMotionScriptsWhileDisabled(true)
    button:SetEnabled(false)
    local showTooltip = Tooltip(button, title, function()
        local history = EditMode.History
        local text = history and type(history.GetTooltip) == "function" and history:GetTooltip(direction)
            or "No action to "..direction.."."
        local keys = {}
        for _, definition in ipairs(EditMode.liteBindingDefinitions or {}) do
            if definition.id == direction and type(GetBindingKey) == "function" then
                local bound = {GetBindingKey(definition.command)}
                for i = 1, 2 do
                    local key = bound[i]
                    if key then
                        keys[#keys + 1] = EditMode.FormatBindingKey and EditMode.FormatBindingKey(key) or key
                    end
                end
                break
            end
        end
        if #keys > 0 then return text.."\n\nKey: "..table.concat(keys, " / ") end
        return text
    end)
    button.Refresh = function()
        button:SetEnabled(Available())
        -- The next action can change while the mouse remains over the button.
        if GameTooltip and GameTooltip:IsOwned(button) then showTooltip(button) end
    end
    return button
end
local undo = HistoryButton("undo", "Undo", 164)
local redo = HistoryButton("redo", "Redo", 228)

local sections = {}
local layoutSnapType, layoutCount
local function Layout()
    local snapType = settings and settings.snapType
    local changed = layoutSnapType ~= snapType or layoutCount ~= #sections
    layoutSnapType, layoutCount = snapType, #sections
    for _, section in ipairs(sections) do
        local collapsed = settings and settings[section.key]
        if section.layoutHeight ~= section.contentHeight or section.layoutCollapsed ~= collapsed then changed = true end
        section.layoutHeight, section.layoutCollapsed = section.contentHeight, collapsed
    end
    if not changed then return end
    local y = 204
    for _, section in ipairs(sections) do
        section:ClearAllPoints()
        section:SetPoint("TOPLEFT", light, "TOPLEFT", 0, -y)
        section:SetPoint("TOPRIGHT", light, "TOPRIGHT", 0, -y)
        local expanded = not settings or not settings[section.key]
        section.expanded = expanded
        section.Button:RotateTextures(expanded and math.rad(-90) or 0)
        local height = 32 + (expanded and section.contentHeight or 0)
        section:SetHeight(height)
        section.Content:SetShown(expanded)
        y = y + height + (expanded and 4 or 0)
    end
    light:SetHeight(y + 20) -- Keep space below the sections for the corner grip.
end
local function Section(title, key, height)
    local section = CreateFrame("Frame", nil, light)
    section.key=key; section.contentHeight=height
    local header = CreateFrame("Button", nil, section)
    header:SetPoint("TOPLEFT"); header:SetPoint("TOPRIGHT"); header:SetHeight(32)
    -- ObjectMover draws this art across a 200 px window. Keep each outer quarter
    -- at its original 50 px width; only the undecorated middle grows with Lite.
    local function Piece(left, right)
        local texture = header:CreateTexture(nil, "BACKGROUND")
        texture:SetTexture(EditMode.MEDIA.."catalogue/pullout-wood.tga")
        texture:SetTexCoord(left, right, 12/128, 116/128)
        return texture
    end
    local left, middle, right = Piece(0, 0.25), Piece(0.25, 0.75), Piece(0.75, 1)
    left:SetPoint("TOPLEFT"); left:SetPoint("BOTTOMLEFT"); left:SetWidth(50)
    right:SetPoint("TOPRIGHT"); right:SetPoint("BOTTOMRIGHT"); right:SetWidth(50)
    middle:SetPoint("TOPLEFT", left, "TOPRIGHT")
    middle:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT")
    -- ObjectMover's ObjectToolboxPulloutTemplate geometry, font and native arrow art.
    -- Bundle the wood variant so the standalone addon does not require ObjectMover.
    local label = header:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    label:SetPoint("CENTER", header, "CENTER", -8, 0)
    label:SetHeight(10); label:SetJustifyH("RIGHT"); label:SetWordWrap(false)
    label:SetTextColor(1, 166/255, 0); label:SetText(title)
    local arrow = CreateFrame("Button", nil, header)
    section.Button = arrow
    arrow:SetSize(24, 24); arrow:SetPoint("CENTER", header, "TOPRIGHT", -16, -16)
    local textures = {
        {"Normal", "charactercreate-customize-nextbutton"},
        {"Pushed", "charactercreate-customize-nextbutton-down"},
        {"Disabled", "charactercreate-customize-nextbutton-disabled"},
        {"Highlight", "charactercreate-customize-dropdown-newtagglow"},
    }
    for _, info in ipairs(textures) do
        local texture = arrow:CreateTexture(nil, "ARTWORK")
        texture:SetAtlas(info[2]); texture:SetSize(24, 24); texture:SetPoint("RIGHT")
        if info[1] == "Highlight" then texture:SetBlendMode("ADD") end
        arrow["Set"..info[1].."Texture"](arrow, texture)
    end
    local animation = arrow:CreateAnimationGroup()
    local turn = animation:CreateAnimation("Rotation")
    turn:SetSmoothing("NONE"); turn:SetDuration(0.2); turn:SetOrder(1); turn:SetDegrees(-90)
    animation:SetScript("OnPlay", function() arrow:RotateTextures(0) end)
    animation:SetScript("OnFinished", function()
        arrow:RotateTextures(section.expanded and math.rad(-90) or 0)
    end)
    arrow:SetScript("OnHide", function()
        animation:Stop()
        arrow:RotateTextures(section.expanded and math.rad(-90) or 0)
    end)
    -- Match ObjectMover's genPulloutButton: native slide/fade beneath the header.
    -- Clip only the body so its controls cannot draw over neighboring categories.
    local clip = CreateFrame("Frame", nil, section)
    clip:SetClipsChildren(true)
    clip:SetPoint("TOPLEFT", 0, -32); clip:SetPoint("BOTTOMRIGHT")
    local content = CreateFrame("Frame", nil, clip)
    section.Content = content
    content:SetPoint("TOPLEFT", 8, 0); content:SetSize(284, height)
    local reveal = content:CreateAnimationGroup()
    local slide = reveal:CreateAnimation("Translation")
    slide:SetDuration(0.2); slide:SetSmoothing("OUT"); slide:SetOrder(1)
    local fade = reveal:CreateAnimation("Alpha")
    fade:SetDuration(0.2); fade:SetFromAlpha(0); fade:SetToAlpha(1); fade:SetOrder(1)
    reveal:SetToFinalAlpha(true)
    local function SettleContent()
        content:SetAlpha(1)
        content:SetPoint("TOPLEFT", 8, 0)
    end
    reveal:SetScript("OnPlay", function()
        local offset = content:GetHeight()
        slide:SetOffset(0, -offset)
        content:SetAlpha(0)
        content:SetPoint("TOPLEFT", 8, offset)
    end)
    reveal:SetScript("OnFinished", SettleContent)
    reveal:SetScript("OnStop", SettleContent)
    content:SetScript("OnShow", function()
        reveal:Stop()
        reveal:Play()
    end)
    content:SetScript("OnHide", function()
        reveal:Stop()
        SettleContent()
    end)
    -- Nested options can resize an open category during its reveal. Settle it
    -- immediately rather than continuing with the previous body's slide distance.
    content:SetScript("OnSizeChanged", function() reveal:Stop() end)
    local function Toggle()
        if not settings then return end
        if clearInputs then clearInputs() end
        animation:Stop()
        settings[key] = not settings[key]
        CloseDropDownMenus(); Layout()
        animation:Play(not section.expanded)
    end
    header:SetScript("OnClick", Toggle)
    arrow:SetScript("OnClick", Toggle)
    header:SetScript("OnEnter", function() arrow:LockHighlight() end)
    header:SetScript("OnLeave", function() arrow:UnlockHighlight() end)
    sections[#sections+1] = section
    return section.Content
end

local transforms = Section("TRANSFORMS", "transformsCollapsed", 160)
local transformsSection = sections[#sections]
local transformMenu = CreateFrame("Frame", "EpsilonEditModeLiteTransformMenu", UIParent, "UIDropDownMenuTemplate")
UIDropDownMenu_Initialize(transformMenu, function(_, level)
    if level ~= 1 or not transformMenu.context then return end
    local context = transformMenu.context
    local info = UIDropDownMenu_CreateInfo()
    info.text = context.kind == "scale" and "Reset to 1" or "Reset to 0"
    info.notCheckable = true
    info.func = function() ResetTransform(context.kind, context.index, context.owner) end
    UIDropDownMenu_AddButton(info, level)
end, "MENU")
local transformLabels = {}
local function TransformLabel(name, text, x, y, width, kind, index)
    local button = CreateFrame("Button", name, transforms)
    button:SetSize(width, 20)
    button:SetPoint("TOPLEFT", x, y)
    Label(text, 0, 0, button)
    button:RegisterForClicks("RightButtonUp")
    button:SetScript("OnClick", function(self, mouse)
        if mouse ~= "RightButton" then return end
        local owner = Actions and Actions.Target()
        if not owner or owner.isGroup then return end
        transformMenu.context = { kind=kind, index=index, owner=owner }
        ToggleDropDownMenu(1, nil, transformMenu, self, 0, 0)
    end)
    Tooltip(button, text, kind == "scale" and "Right-click to reset scale to 1."
        or "Right-click to reset "..(index and text or "all axes").." to 0.")
    transformLabels[#transformLabels + 1] = button
    return button
end

local function TransformField(name, parent, x, y, width, kind, index)
    local field = CreateFrame("EditBox", name, parent, "InputBoxTemplate")
    field:SetSize(width, 24)
    field:SetPoint("TOPLEFT", x, y)
    field:SetAutoFocus(false)
    field:SetMaxLetters(18)
    EditMode.LiteButtonSkin.Font(field, 11)
    field:SetScript("OnEditFocusGained", function(self)
        self.transformOwner = Actions and Actions.Target()
    end)
    field:SetScript("OnTextChanged", function(self, userInput)
        if userInput then self.dirty = true end
    end)
    field:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    field:SetScript("OnEscapePressed", function(self)
        self.dirty = false
        self:ClearFocus()
        refresh()
    end)
    field:SetScript("OnEditFocusLost", function(self)
        if self.dirty and self.transformOwner then
            SetTransform(kind, index, self:GetText(), self.transformOwner)
        end
        self.dirty, self.transformOwner = false, nil
        refresh()
    end)
    return field
end

local function TransformAxes(kind, y, fields)
    for i, axis in ipairs(axes) do
        local x = 8 + (i - 1) * 94
        TransformLabel("EpsilonEditModeLite"..kind.."Label"..axis,
            axis, x, y - 6, 18, kind:lower(), i)
        fields[i] = TransformField("EpsilonEditModeLite"..kind..axis,
            transforms, x + 18, y, 65, kind:lower(), i)
    end
    for i = 1, 3 do
        fields[i]:SetScript("OnTabPressed", function(self)
            self:ClearFocus()
            fields[i % 3 + 1]:SetFocus()
            fields[i % 3 + 1]:HighlightText()
        end)
    end
end

TransformLabel("EpsilonEditModeLitePositionHeader", "World Position", 8, -7, 140, "position")
TransformAxes("Position", -29, positionFields)
TransformLabel("EpsilonEditModeLiteRotationHeader", "Rotation (degrees)", 8, -67, 160, "rotation")
TransformAxes("Rotation", -89, objectRotationFields)
TransformLabel("EpsilonEditModeLiteScaleHeader", "Scale", 8, -129, 46, "scale")
scaleField = TransformField("EpsilonEditModeLiteScale", transforms, 62, -121, 120, "scale", 1)

local function Checkbox(name, parent, text, x, y, setter)
    local check = CreateFrame("CheckButton", name, parent)
    check:SetSize(22, 22); check:SetPoint("TOPLEFT", x, y)
    local art = EditMode.MEDIA.."housing-options-checkbox.blp"
    check:SetNormalTexture(art); check:SetPushedTexture(art)
    check:SetHighlightTexture(art, "ADD"); check:SetCheckedTexture(art)
    for _, texture in ipairs({check:GetNormalTexture(), check:GetPushedTexture(), check:GetHighlightTexture()}) do
        texture:SetTexCoord(1/64,31/64,1/64,30/64)
    end
    check:GetHighlightTexture():SetAlpha(0.35)
    check:GetCheckedTexture():SetTexCoord(1/64,31/64,32/64,61/64)
    local label = Label(text, 27, -6, check)
    check:SetScript("OnClick", function(self) setter(self:GetChecked()); refresh() end)
    return check, label
end
local grabbing = Section("GRABBING", "grabbingCollapsed", 110)
local grabbingSection = sections[#sections]
local grabTransformUI
if EditMode.GrabTransform then
    grabTransformUI = EditMode.GrabTransform.CreateControls(grabbing, function(height)
        grabbingSection.contentHeight = height
        grabbing:SetHeight(height); Layout()
    end)
end
local spawnWithGrab = Checkbox("EpsilonEditModeLiteSpawnWithGrab", grabbing, "Spawn with Grab", 8, -7,
    function(value) EditMode.SpawnWithGrab.SetEnabled(value) end)
spawnWithGrab:SetHitRectInsets(0, -94, 0, 0)
Tooltip(spawnWithGrab, "Spawn with Grab", "Spawn commands put the new object on your cursor. Click to place it. Escape or right-click cancels.")
Label("Collision point", 8, -47, grabbing)
local collisionPoint = Dropdown("EpsilonEditModeLiteCollisionPoint", 102, -39, 156,
    {{2, "Bottom of Mesh"}, {0, "Origin"}, {3, "Bottom of Collision"}},
    function() return grabSettings and grabSettings.collisionPoint or 2 end,
    function(value) grabSettings.collisionPoint=value; Publish() end, grabbing)
Tooltip(collisionPoint.Button, "Collision point", "Point used to rest the object on the cursor's surface, starting with your next Grab.\n\nBottom of Mesh: use the visible mesh's bottom.\nOrigin: use the model's origin.\nBottom of Collision: use the authored collision mesh's bottom, or Origin if collision data is unavailable.\n\nBottom options keep the model origin for horizontal placement.")
local wheelRow = CreateFrame("Frame", nil, grabbing)
wheelRow:SetPoint("TOPLEFT", 0, -73); wheelRow:SetSize(284, 24)
Label("Mouse wheel", 8, -8, wheelRow)
local wheel = Dropdown("EpsilonEditModeLiteRotationWheel", 152, 0, 106,
    {{"standard", "Standard"}, {"precise", "Precise"}, {"custom", "Custom"}},
    GetWheelMode, function(value) settings.wheelMode=value end, wheelRow)
Tooltip(wheel.Button, "Mouse wheel", "Controls free nudges, Grab and dragging a plane of the Move gizmo. Standard: 15 degrees and 1.1x scale per notch. Precise: 1 degree and 1.01x. Choose Custom in the wheel menu to edit both values. R switches Standard and Precise. While snapping, turns use the snap turn and the scale keys step by this scale less 1 (0.1 for Standard). Wheel scaling ignores snapping.")

local function SetWheelMode(value)
    if not settings or (value ~= "standard" and value ~= "precise" and value ~= "custom") then return false end
    settings.wheelMode = value
    refresh(); return true
end
local function SetWheelTurn(value)
    value = Number(value)
    if not settings or not value or value < 1 or value > 180 then return false end
    settings.wheelTurn = value; Publish(); return true
end
local function SetWheelScale(value)
    value = Number(value)
    if not settings or not value or value < 1.001 or value > 2 then return false end
    settings.wheelScale = value; Publish(); return true
end

-- Snapping is a setting, not an edit, so it never waits in the action queue. It applies at once
-- while carrying with Grab, placing from the Catalogue or dragging a gizmo; the runtime reads it
-- every frame, as it does the held temporary-snap key, so the grid and the object follow it.
local function ToggleSnap()
    if not settings then return false end
    settings.enabled = not settings.enabled
    refresh()
    return true
end
local function CycleMousewheelRotation()
    if not settings then return end
    SetWheelMode(GetWheelMode() == "precise" and "standard" or "precise")
end
local function Disclosure(name, text, parent, y, key)
    local button = Button(name, text, 268, 8, y, function()
        if not settings then return end
        if clearInputs then clearInputs() end
        settings[key] = not settings[key]
        refresh()
    end, parent)
    local arrow = button:CreateTexture(nil, "OVERLAY")
    arrow:SetAtlas("charactercreate-customize-nextbutton")
    arrow:SetSize(20, 20); arrow:SetPoint("LEFT", 2, 0)
    button.Refresh = function(expanded) arrow:SetRotation(expanded and math.rad(-90) or 0) end
    return button
end

local function Scalar(name, parent, x, y, width, setter)
    local field = CreateFrame("EditBox", name, parent, "InputBoxTemplate")
    field:SetSize(width, 24); field:SetPoint("TOPLEFT", x, y)
    field:SetAutoFocus(false); field:SetMaxLetters(18)
    EditMode.LiteButtonSkin.Font(field, 11)
    field:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    field:SetScript("OnEscapePressed", function(self) self.dirty=false; self:ClearFocus(); refresh() end)
    field:SetScript("OnTextChanged", function(self, userInput) if userInput then self.dirty=true end end)
    field:SetScript("OnEditFocusLost", function(self)
        if self.dirty then setter(self:GetText()); self.dirty=false end
        refresh()
    end)
    return field
end

local snapping = Section("SNAPPING", "snappingCollapsed", 174)
local snappingSection = sections[#sections]
-- Build transform controls early, but show the category directly below Snapping.
for index, section in ipairs(sections) do
    if section == transformsSection then table.remove(sections, index); break end
end
table.insert(sections, transformsSection)
local snapToggle = Checkbox("EpsilonEditModeLiteSnapToggle", snapping, "Snap", 8, -7,
    function() ToggleSnap() end)
snapToggle:SetHitRectInsets(0, -32, 0, 0)
Tooltip(snapToggle, "Snap", function()
    return "Enable movement and rotation snapping. Hold " .. EditMode.FormatBindingKey(EditMode.GetModifierBinding("tempSnap")) ..
        " to temporarily invert snapping. Settings remain editable when snapping is off."
end)
local incremental = Button("EpsilonEditModeLiteIncremental", "Incremental", 108, 82, -6,
    function() SetSnapType(0) end, snapping)
local gridType = Button("EpsilonEditModeLiteGridType", "Grid", 84, 192, -6,
    function() SetSnapType(1) end, snapping)
Tooltip(incremental, "Incremental snapping", "Move and rotate in steps relative to the object's position and rotation at the start of each transformation. The same move steps are used by Incremental and Fixed grids.")
Tooltip(gridType, "Grid snapping", "Move to a fixed grid. Rotation steps are aligned with the grid's rotation. Use From Selected to align the grid with a tile, then move and rotate other tiles to match.")
local description = Label("", 8, -39, snapping)
description:SetTextColor(0.75, 0.75, 0.75)
description:SetWidth(268); description:SetHeight(24); description:SetJustifyH("LEFT")
description:SetJustifyV("TOP")
local gridSize = CreateFrame("Frame", nil, snapping)
gridSize:SetPoint("TOPLEFT", 0, -72); gridSize:SetSize(284, 25)
Label("Grid Size", 8, -8, gridSize)
local snap = Dropdown("EpsilonEditModeLiteSnap", 90, 0, 168,
    {{2, "Selected Object Size"}, {3, "Custom"}},
    function() return settings and settings.mode or 3 end, SetMode, gridSize)
Tooltip(snap.Button, "Grid Size", "Selected Object Size follows the selected object's dimensions. Custom uses the values below. Editing a dimension switches to Custom.")
local incrementalSize = CreateFrame("Frame", nil, snapping)
incrementalSize:SetPoint("TOPLEFT", 0, -72); incrementalSize:SetSize(284, 25)
Label("Move step", 8, -8, incrementalSize)
local moveStep = Scalar("EpsilonEditModeLiteMoveStep", incrementalSize, 152, 0, 65, SetMoveStep)
Label("units", 228, -8, incrementalSize)
Tooltip(moveStep, "Move step", "Movement interval in world units, applied to all three axes. Zero allows smooth movement. Mixed means the per-axis values differ.")
local perAxis = Disclosure("EpsilonEditModeLitePerAxis", "Per-axis values", snapping, -104, "perAxisExpanded")
local stepRow = CreateFrame("Frame", nil, snapping)
stepRow:SetSize(284, 24)
Fields("step", 0, stepFields, stepRow)
local rotationRow = CreateFrame("Frame", nil, snapping)
rotationRow:SetSize(284, 24)
Label("Rotation step", 8, -8, rotationRow)
local function SetRotationStep(text)
    local value = Number(text)
    if not settings or not value or value < 0.1 or value > 180 then return false end
    settings.rotationStep=value; Publish(); return true
end
local rotationStep = Scalar("EpsilonEditModeLiteRotationStep", rotationRow, 152, 0, 65, SetRotationStep)
Label("deg", 228, -8, rotationRow)
Tooltip(rotationStep, "Rotation step", "Shared by both snap types. Turns reach the next angle notch in the fixed grid's rotation, including a partial first step. Range: 0.1 to 180 degrees.")

local alignment = CreateFrame("Frame", nil, snapping)
alignment:SetPoint("TOPLEFT", 0, -178); alignment:SetSize(284, 98)
Label("Grid Alignment", 8, -8, alignment)
local alignmentSummary = Label("World", 8, -38, alignment)
alignmentSummary:SetWidth(130); alignmentSummary:SetWordWrap(false)
local alignSelected = Button("EpsilonEditModeLiteAlignmentFromSelected", "From Selected", 130, 146, -30,
    function() AlignmentFromSelected() end, alignment)
Tooltip(alignSelected, "Align grid from selected", "Copy the selected object's world position and full X, Y and Z rotation together. The grid stays fixed when you select another object. Grid Size and Rotation step are unchanged.")
local editAlignment = Disclosure("EpsilonEditModeLiteEditAlignment", "Edit position & rotation", alignment, -64, "alignmentExpanded")
local alignmentDetails = CreateFrame("Frame", nil, alignment)
alignmentDetails:SetPoint("TOPLEFT", 0, -98); alignmentDetails:SetSize(284, 176)
Label("Grid Position", 8, -8, alignmentDetails)
local offset = Button("EpsilonEditModeLiteOffsetFromSelected", "From Selected", 130, 146, 0,
    function() SetFromSelected() end, alignmentDetails)
Tooltip(offset, "Grid position from selected", "Copy only the selected object's world position. The grid's rotation is unchanged.")
Fields("offset", -32, offsetFields, alignmentDetails)
Label("Grid Rotation", 8, -72, alignmentDetails)
local gridRotationSelected = Button("EpsilonEditModeLiteGridRotationFromSelected", "From Selected", 130, 146, -64,
    function() GridRotationFromSelected() end, alignmentDetails)
Tooltip(gridRotationSelected, "Grid rotation from selected", "Copy the selected object's full X, Y and Z rotation. Grid Position is unchanged.")
Fields("rotation", -96, rotationFields, alignmentDetails)
local resetGrid = Button("EpsilonEditModeLiteResetGrid", "Reset to World", 168, 58, -134, ResetGrid, alignmentDetails)
Tooltip(resetGrid, "Reset grid to world", "Set Grid Position and Grid Rotation to zero. Grid Size and Rotation step are unchanged.")

local function CreateGridAppearance(parent)
    local group = CreateFrame("Frame", nil, parent)
    group:SetSize(284, 34)
    group.Toggle = Disclosure("EpsilonEditModeLiteGridAppearance", "Grid Appearance", group, 0, "gridAppearanceExpanded")
    group.Details = CreateFrame("Frame", nil, group)
    group.Details:SetPoint("TOPLEFT", 0, -34); group.Details:SetSize(284, 90)
    group.Always = Checkbox("EpsilonEditModeLiteGridAlwaysOn", group.Details, "Grid always on", 16, 0,
        function(value) settings.gridAlwaysOn = not not value end)
    group.Always:SetHitRectInsets(0, -220, 0, 0)
    Tooltip(group.Always, "Grid always on", "Keep the grid visible around the selected or grabbed object even with Snap off, and while rotating or scaling. This only changes visibility; it does not enable snapping.")
    Label("Grid Visibility", 16, -36, group.Details)
    group.Axes = {}
    local planes = {"YZ", "XZ", "XY"}
    for i, axis in ipairs(axes) do
        local key = "gridAxis"..axis
        local check, label = Checkbox("EpsilonEditModeLiteGridAxis"..axis, group.Details,
            axis, 34 + (i - 1)*84, -56,
            function(value) settings[key] = not not value end)
        label:ClearAllPoints(); label:SetPoint("TOPLEFT", -18, -6)
        check:SetHitRectInsets(-18, -18, 0, 0)
        Tooltip(check, "Grid "..axis.." axis", "Show the "..planes[i].." grid plane, perpendicular to the grid's "..axis.." axis. It follows Grid Alignment. Hiding it does not change snapping on any axis.")
        group.Axes[i] = check
    end
    group.Refresh = function(y)
        if group.layoutY ~= y then
            group.layoutY = y; group:ClearAllPoints(); group:SetPoint("TOPLEFT", 0, y)
        end
        group.Toggle.Refresh(settings.gridAppearanceExpanded)
        SetShown(group.Details, settings.gridAppearanceExpanded)
        SetChecked(group.Always, settings.gridAlwaysOn)
        for i, axis in ipairs(axes) do SetChecked(group.Axes[i], settings["gridAxis"..axis]) end
        local height = settings.gridAppearanceExpanded and 124 or 34
        SetHeight(group, height)
        return height
    end
    return group
end
local gridAppearance = CreateGridAppearance(snapping)

local cameraControls = Section("CAMERA CONTROLS", "cameraControlsCollapsed", 230)
Label("Noclip", 8, -7, cameraControls)
local cameraNoclip = Checkbox("EpsilonEditModeLiteCameraNoclip", cameraControls,
    "Camera", 8, -29, function(value) if Noclip then Noclip.SetCamera(value) end end)
cameraNoclip:SetHitRectInsets(0, -90, 0, 0)
Tooltip(cameraNoclip, "Noclip camera",
    "The normal follow camera passes through walls.")
local movementNoclip = Checkbox("EpsilonEditModeLiteMovementNoclip", cameraControls,
    "Movement", 146, -29, function(value) if Noclip then Noclip.SetMovement(value) end end)
movementNoclip:SetHitRectInsets(0, -90, 0, 0)
Tooltip(movementNoclip, "Noclip movement",
    "Move through world collision while flying. Requires flight permission in your current phase and enables Fly Mode. Turning Fly Mode off separately also disables noclip movement. Turn this off in open space so collision does not trap your character inside geometry.")
local wmoInteriors = Checkbox("EpsilonEditModeLiteWmoInteriors", cameraControls,
    "Always Show WMO interiors", 8, -69,
    function(value) if Noclip then Noclip.SetWmoInteriors(value) end end)
wmoInteriors:SetHitRectInsets(0, -155, 0, 0)
Tooltip(wmoInteriors, "Always Show WMO interiors",
    "Show up to 64 loaded interior sections in each WMO while you are outside. This can cost performance in dense scenes.")
local extendedZoom = Checkbox("EpsilonEditModeLiteExtendedZoom", cameraControls,
    "Increase max camera zoomout", 8, -100,
    function(value) if Noclip then Noclip.SetExtendedZoom(value) end end)
extendedZoom:SetHitRectInsets(0, -155, 0, 0)
Tooltip(extendedZoom, "Increase max camera zoomout",
    "Raise the follow camera's maximum zoom distance. Use the slider below to choose 1 to 5 times your normal limit.")
local zoomMultiplier = CreateFrame("Slider", "EpsilonEditModeLiteZoomMultiplier", cameraControls, "OptionsSliderTemplate")
zoomMultiplier:SetSize(244, 17)
zoomMultiplier:SetPoint("TOPLEFT", 20, -154)
zoomMultiplier:SetMinMaxValues(1, 5)
zoomMultiplier:SetValueStep(0.25)
zoomMultiplier:SetObeyStepOnDrag(true)
zoomMultiplier.Low:SetText("1x")
zoomMultiplier.High:SetText("5x")
local updatingZoomMultiplier
zoomMultiplier:SetScript("OnValueChanged", function(_, value)
    if not updatingZoomMultiplier and Noclip then Noclip.SetExtendedZoomMultiplier(value) end
end)
Tooltip(zoomMultiplier, "Maximum camera zoom", "The maximum follow camera distance as a multiple of your normal limit. Set Increase max camera zoomout above to use this value.")
local cameraStatus = Label("", 8, -199, cameraControls)
cameraStatus:SetWidth(268)
cameraStatus:SetJustifyH("LEFT")
cameraStatus:SetTextColor(1, 0.66, 0.28)

Layout()

-- Keep each refresh below WoW's Lua 5.1 limit of 60 captured locals.
local function RefreshTransforms(target, hasObject)
    if grabTransformUI then grabTransformUI.Refresh() end
    local selectedTransformTarget, transformRecord = Selected()
    local observedPose = TransformPose(transformRecord)
    local session = EditMode.Session
    local displayTarget = Actions and Actions.Target()
    if not displayTarget and session and session.ManualSelectionHold then
        displayTarget = session:ManualSelectionHold()
    end
    if transformDisplay and not SameTransformTarget(transformDisplay.target, displayTarget) then
        transformDisplay = nil
    end
    if lastTransformPose and not SameTransformTarget(lastTransformPose.target, displayTarget) then
        lastTransformPose = nil
    end
    if observedPose and selectedTransformTarget then
        lastTransformPose = {target=selectedTransformTarget, pose=CopyPose(observedPose)}
    end
    local transformPose = observedPose
    if transformDisplay then
        local op = transformDisplay.op
        if not op or not op.terminal then
            transformPose = transformDisplay.pose
        else
            local finalPose = TransformPose(op.observed)
            if finalPose and observedPose and EditMode.ObjectRecords.SameGuid(
                transformRecord.guid, op.observed.guid) then
                transformDisplay = nil
            else
                transformPose = finalPose
                if not finalPose then transformDisplay = nil end
            end
        end
    elseif not transformPose and lastTransformPose and displayTarget and session and
        ((session.HasPending and session:HasPending(displayTarget.spawn)) or
            (session.refreshes and session.refreshes[displayTarget.spawn])) then
        transformPose = lastTransformPose.pose
    end
    local canTransform = transformPose ~= nil
    SetEnabled(grab, hasObject); SetEnabled(delete, target ~= nil)
    for _, button in ipairs(transformLabels) do SetEnabled(button, canTransform) end
    for i = 1, 3 do
        SetEnabled(positionFields[i], canTransform)
        SetEnabled(objectRotationFields[i], canTransform)
        if not positionFields[i]:HasFocus() then
            SetText(positionFields[i], transformPose and Format(transformPose[axes[i]:lower()]) or "")
        end
        if not objectRotationFields[i]:HasFocus() then
            SetText(objectRotationFields[i], transformPose and Format(transformPose["r"..axes[i]:lower()]) or "")
        end
    end
    SetEnabled(scaleField, canTransform)
    if not scaleField:HasFocus() then SetText(scaleField, transformPose and Format(transformPose.scale) or "") end
    SetEnabled(offset, hasObject); SetEnabled(alignSelected, hasObject)
    SetEnabled(gridRotationSelected, hasObject)
    SetChecked(snapToggle, settings.enabled)
    SetChecked(spawnWithGrab, EditMode.SpawnWithGrab and EditMode.SpawnWithGrab.enabled or false)
end

local function RefreshCamera()
    SetChecked(cameraNoclip, Noclip and Noclip.CameraEnabled() or false)
    SetChecked(movementNoclip, Noclip and Noclip.MovementEnabled() or false)
    SetChecked(wmoInteriors, Noclip and Noclip.WmoInteriorsEnabled() or false)
    SetChecked(extendedZoom, Noclip and Noclip.ExtendedZoomEnabled() or false)
    local zoomEnabled = Noclip and Noclip.ExtendedZoomEnabled() or false
    local zoomValue = Noclip and Noclip.ExtendedZoomMultiplier() or 2.5
    updatingZoomMultiplier = true
    SetValue(zoomMultiplier, zoomValue)
    updatingZoomMultiplier = false
    SetEnabled(zoomMultiplier, zoomEnabled)
    local zoomTint = zoomEnabled and 1 or 0.5
    SetText(zoomMultiplier.Text, ("Maximum zoom: %gx"):format(zoomValue))
    SetTextColor(zoomMultiplier.Text, zoomTint, zoomTint, zoomTint)
    SetTextColor(zoomMultiplier.Low, zoomTint, zoomTint, zoomTint)
    SetTextColor(zoomMultiplier.High, zoomTint, zoomTint, zoomTint)
    SetText(cameraStatus, Noclip and Noclip.StatusText() or "")
end

local function RefreshSnapping()
    local steps = Dimensions()
    pivot.Refresh(); snap.Refresh(); wheel.Refresh(); collisionPoint.Refresh()
    local isGrid = settings.snapType == 1
    EditMode.LiteButtonSkin.SetSelected(incremental, not isGrid)
    EditMode.LiteButtonSkin.SetSelected(gridType, isGrid)
    SetText(description, isGrid and "Aligned to a fixed grid" or "Relative to the starting pose")
    SetShown(gridSize, isGrid); SetShown(incrementalSize, not isGrid); SetShown(perAxis, not isGrid)
    perAxis.Refresh(settings.perAxisExpanded)
    SetShown(stepRow, isGrid or settings.perAxisExpanded)
    local stepY = isGrid and -106 or -136
    if stepRow.layoutY ~= stepY then
        stepRow.layoutY = stepY; stepRow:ClearAllPoints(); stepRow:SetPoint("TOPLEFT", 0, stepY)
    end
    local extra = not isGrid and settings.perAxisExpanded and 34 or 0
    local rotationY = -140-extra
    if rotationRow.layoutY ~= rotationY then
        rotationRow.layoutY = rotationY; rotationRow:ClearAllPoints(); rotationRow:SetPoint("TOPLEFT", 0, rotationY)
    end
    SetShown(alignment, isGrid)
    SetShown(alignmentDetails, settings.alignmentExpanded)
    editAlignment.Refresh(settings.alignmentExpanded)
    local alignmentHeight = settings.alignmentExpanded and 274 or 98
    SetHeight(alignment, alignmentHeight)
    local appearanceY = 174 + extra + (isGrid and alignmentHeight + 12 or 0)
    snappingSection.contentHeight = appearanceY + gridAppearance.Refresh(-appearanceY)
    SetHeight(snapping, snappingSection.contentHeight)
    local position = settings.positionAnchor
    local tilted = settings.gridRotationX ~= 0 or settings.gridRotationY ~= 0
    local world = position[1] == 0 and position[2] == 0 and position[3] == 0 and not tilted and settings.gridRotationZ == 0
    SetText(alignmentSummary, world and "World" or
        (settings.alignmentSource == "selected" and "Selected" or "Custom").." / "..(tilted and "tilted" or Format(settings.gridRotationZ).." deg"))
    if not rotationStep:HasFocus() then SetText(rotationStep, Format(settings.rotationStep)) end
    if not moveStep:HasFocus() then
        SetText(moveStep, steps[1] == steps[2] and steps[2] == steps[3] and Format(steps[1]) or "Mixed")
    end
    for i = 1, 3 do
        if not stepFields[i]:HasFocus() then SetText(stepFields[i], Format(steps[i])) end
        if not offsetFields[i]:HasFocus() then SetText(offsetFields[i], Format(position[i])) end
        if not rotationFields[i]:HasFocus() then SetText(rotationFields[i], Format(settings["gridRotation"..axes[i]])) end
    end
    Layout()
end

refresh = function()
    light.RefreshSelectionName()
    undo.Refresh(); redo.Refresh()
    if not settings then return end
    Publish()
    local target = Actions and Actions.Target() or Selected()
    RefreshTransforms(target, target ~= nil and not target.isGroup)
    RefreshCamera()
    RefreshSnapping()
end
EditMode.RefreshLiteControls = refresh

local function SanitizeStep(values, fallback)
    values = type(values) == "table" and values or {}
    local result = {}
    for i = 1, 3 do
        result[i] = math.min(50000, math.max(0, Number(values[i]) or fallback[i]))
    end
    return result
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(self, _, name)
    if name ~= ADDON then return end
    -- Preserve established menu settings. Only an older Full-only installation
    -- without any menu settings imports its former snapping preferences once.
    if type(EpsilonEditModeDB.liteSnap) ~= "table" then
        local old = EpsilonEditModeDB.snap or {}
        local step = (Number(old.grid) or 1) * (Number(old.mult) or 1)
        EpsilonEditModeDB.liteSnap = { enabled=old.on == 1, mode=old.move == 2 and 2 or 3,
            step={step,step,step}, rotationStep=Number(old.rot) or 15 }
    end
    EpsilonEditModeDB.liteSnap = type(EpsilonEditModeDB.liteSnap) == "table" and EpsilonEditModeDB.liteSnap or {}
    settings = EpsilonEditModeDB.liteSnap
    EpsilonEditModeDB.liteGrab = type(EpsilonEditModeDB.liteGrab) == "table" and EpsilonEditModeDB.liteGrab or {}
    grabSettings = EpsilonEditModeDB.liteGrab
    local contact = grabSettings.collisionPoint
    if contact == nil and EpsilonEditModeDB.options then contact = EpsilonEditModeDB.options.placementBase end
    grabSettings.collisionPoint = (contact == 0 or contact == 3) and contact or 2
    -- Category expansion lasts for this UI session; keep the settings inside each category.
    for _, section in ipairs(sections) do
        settings[section.key] = true
    end
    settings.transformsCollapsed = true
    if settings.enabled == nil then settings.enabled = settings.mode == 2 or settings.mode == 3 end
    settings.enabled = settings.enabled == true
    settings.rotationStep = math.min(180, math.max(0.1, Number(settings.rotationStep) or 15))
    settings.rotationSync = nil
    settings.snapType = settings.snapType == 0 and 0 or 1
    settings.rotationPrecise = settings.rotationPrecise == true
    local oldWheelScale = type(EpsilonEditModeDB.dock1) == "table" and Number(EpsilonEditModeDB.dock1.wheelScale)
    if settings.wheelMode ~= "standard" and settings.wheelMode ~= "precise" and settings.wheelMode ~= "custom" then
        settings.wheelMode = settings.rotationPrecise and "precise" or "standard"
        if oldWheelScale and oldWheelScale >= 1.001 and oldWheelScale <= 2 and oldWheelScale ~= 1.1 then
            settings.wheelMode = "custom"
            settings.wheelTurn = settings.rotationPrecise and 1 or 15
        end
    end
    settings.wheelTurn = math.min(180, math.max(1, Number(settings.wheelTurn) or 15))
    settings.wheelScale = math.min(2, math.max(1.001, Number(settings.wheelScale) or oldWheelScale or 1.1))
    if type(EpsilonEditModeDB.dock1) == "table" then EpsilonEditModeDB.dock1.wheelScale = nil end
    -- Preserve old values in both new profiles once, then save each independently.
    local oldSteps = SanitizeStep(settings.step, {1, 1, 1})
    local grid = type(settings.grid) == "table" and settings.grid or {mode=settings.mode}
    local incrementalConfig = type(settings.incremental) == "table" and settings.incremental or {}
    grid.mode = grid.mode == 2 and 2 or 3
    grid.step = SanitizeStep(grid.step, oldSteps)
    incrementalConfig.mode = 3
    incrementalConfig.step = SanitizeStep(incrementalConfig.step, oldSteps)
    settings.grid, settings.incremental = grid, incrementalConfig
    local active = settings.snapType == 0 and incrementalConfig or grid
    settings.mode, settings.step = active.mode, active.step
    if EditMode.LayoutsSnapping then EditMode.LayoutsSnapping.Migrate(settings) end
    local oldRotationMode = settings.gridRotationMode
    for _, axis in ipairs(axes) do
        settings["gridRotation"..axis] = oldRotationMode == 1 and (Number(settings["gridRotation"..axis]) or 0) % 360 or 0
    end
    local anchor = settings.positionAnchor
    if type(anchor) ~= "table" or not Number(anchor[1]) or not Number(anchor[2]) or not Number(anchor[3]) then
        local offset = type(settings.offset) == "table" and settings.offset or {}
        local x, y, z = Number(offset[1]) or 0, Number(offset[2]) or 0, Number(offset[3]) or 0
        local basis = GridAxes()
        -- Older offsets used grid axes; the new editable position uses world axes.
        anchor = {}
        for i = 1, 3 do anchor[i] = x*basis[1][i] + y*basis[2][i] + z*basis[3][i] end
    end
    settings.positionAnchor = {Number(anchor[1]), Number(anchor[2]), Number(anchor[3])}
    settings.offset = {0, 0, 0}
    settings.gridRotationMode = 1 -- Fixed world/custom frame, independent of gizmo Pivot.
    settings.alignmentCollapsed = nil
    settings.alignmentExpanded = settings.alignmentExpanded == true
    settings.gridAppearanceExpanded = settings.gridAppearanceExpanded == true
    settings.gridProjection = settings.gridProjection == "plane" and "plane" or "surface"
    settings.placementHeight = settings.placementHeight == "surface" and "surface" or "grid"
    settings.gridAlwaysOn = settings.gridAlwaysOn == true
    settings.gridAxisX = settings.gridAxisX == true
    settings.gridAxisY = settings.gridAxisY == true
    if settings.gridAxisZ == nil then settings.gridAxisZ = true end
    settings.gridAxisZ = settings.gridAxisZ == true
    if settings.perAxisExpanded == nil then
        settings.perAxisExpanded = incrementalConfig.step[1] ~= incrementalConfig.step[2]
            or incrementalConfig.step[2] ~= incrementalConfig.step[3]
    end
    settings.toolsCollapsed = nil
    EpsilonEditModeDB.litePivot = EpsilonEditModeDB.litePivot == 0 and 0 or 1
    -- Local or Global comes back after a reload whether or not gizmos are kept outside Edit Mode.
    EPSILON_EDIT_MODE_SPACE = EpsilonEditModeDB.litePivot
    Publish(); refresh()
    self:UnregisterEvent("ADDON_LOADED")
end)
clearInputs = function()
    rotationStep:ClearFocus(); moveStep:ClearFocus()
    for i = 1, 3 do stepFields[i]:ClearFocus(); offsetFields[i]:ClearFocus(); rotationFields[i]:ClearFocus() end
    for i = 1, 3 do positionFields[i]:ClearFocus(); objectRotationFields[i]:ClearFocus() end
    scaleField:ClearFocus()
end
local elapsed = 0
light:HookScript("OnUpdate", function(_, dt)
    elapsed = elapsed + dt
    if elapsed >= 0.1 then elapsed = 0; refresh() end
end)
light:HookScript("OnShow", function()
    if EpsilonEditModeDB then EditMode.SetPivotSpace(EpsilonEditModeDB.litePivot == 0 and 0 or 1) end
end)
light:HookScript("OnHide", function()
    CloseDropDownMenus()
    for i = 1, 3 do positionFields[i].dirty=false; objectRotationFields[i].dirty=false end
    scaleField.dirty=false
    clearInputs()
end)

-- The state facade is also exercised by the offline UI harness.
local function ApplyLegacySetting(field, value)
    if not settings then return false end
    if field == "on" then settings.enabled = value == true or value == 1
    elseif field == "move" then SetSnapType(1); SetMode(value == 2 and 2 or 3)
    elseif field == "grid" then SetSnapType(1); SetMoveStep(value)
    elseif field == "rot" then SetRotationStep(value)
    elseif field == "placementBase" then grabSettings.collisionPoint = (value == 0 or value == 3) and value or 2
    else return false end
    refresh()
    return true
end
local legacySet = EditMode.SetSnapSetting
EditMode.SetSnapSetting = function(field, globalName, value)
    legacySet(field, globalName, value)
    ApplyLegacySetting(field, value)
end
EditMode.LiteControls = { TransformPreview=TransformPreview, TransformPreviewGeneration=TransformPreviewGeneration, SetMode=SetMode, SetNumber=SetNumber, SetFromSelected=SetFromSelected,
    ApplyLegacySetting=ApplyLegacySetting, Publish=Publish,
    Dimensions=Dimensions, SelectionDimensions=SelectionDimensions, Grab=Grab, Delete=Delete, ToggleSnap=ToggleSnap, SetRotationStep=SetRotationStep,
    CycleMousewheelRotation=CycleMousewheelRotation,
    GetWheelMode=GetWheelMode, SetWheelMode=SetWheelMode,
    GetWheelTurn=GetWheelTurn, SetWheelTurn=SetWheelTurn,
    GetWheelScale=GetWheelScale, SetWheelScale=SetWheelScale, GetScaleStep=GetScaleStep,
    SetGridRotation=SetGridRotation, GridRotationFromSelected=GridRotationFromSelected,
    SetSnapType=SetSnapType, SetMoveStep=SetMoveStep, AlignmentFromSelected=AlignmentFromSelected,
    ApplyAlignmentSample=ApplyAlignmentSample,
    ResetGrid=ResetGrid, SetTransform=SetTransform, SetPose=SetPose, ResetTransform=ResetTransform }

-- Optional tools use the same section layout and widgets as the core controls.
EditMode.MenuUI = { Button=Button, Tooltip=Tooltip, Label=Label, Dropdown=Dropdown,
    ShowSection=function(key)
        if not settings then return end
        settings[key] = false
        EditMode.SetMenuOpen(true)
        refresh()
    end,
    AddSection=function(title, key, height)
        local content = Section(title, key, height)
        table.insert(sections, 1, table.remove(sections))
        Layout()
        return content
    end }
