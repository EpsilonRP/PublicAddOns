local ADDON_NAME = ...
---@class ns
local ns = select(2, ...)

local Utils = ns.Utils
local cmd = Utils.cmd
local cmdChain = Utils.cmdChain
local op_cmd = Utils.op_cmd
local clearMsg = Utils.clearMsg
local sysMsg = Utils.sysMsg

local AceGUI = LibStub("AceGUI-3.0")

--[[
	Fence / Barrier Builder: mark points while walking the path, then Build.
	Height comes from your own position at each point - no terrain query needed.
]]

--#region State

---@type { x:number, y:number, z:number, map:number }[]
local points = {}

local function round(n)
	return math.floor(n + 0.5)
end

local function normalizeDegrees(deg)
	deg = deg % 360
	if deg < 0 then deg = deg + 360 end
	return deg
end

local function distanceBetweenXYCoords(a, b)
	local dx, dy = b.x - a.x, b.y - a.y
	return math.sqrt(dx * dx + dy * dy)
end

--#endregion

--#region Point Capture

local pointsLabel ---@type table? AceGUI Label widget, set once the window has been built

local function refreshPointsLabel()
	if pointsLabel then
		pointsLabel:SetText(("Points marked: |cffFFD700%d|r"):format(#points))
	end
end

local function markPoint()
	local x, y, z, mapID = C_Epsilon.GetPosition()
	if not x then
		sysMsg("Could not read your current position.")
		return
	end

	if #points > 0 and points[#points].map ~= mapID then
		sysMsg("You changed maps since the last point - clearing the fence path.")
		wipe(points)
	end

	table.insert(points, { x = x, y = y, z = z, map = mapID })
	sysMsg(("Fence point %d marked. (%.1f, %.1f, %.1f)"):format(#points, x, y, z))
	refreshPointsLabel()
end

local function undoPoint()
	if #points == 0 then
		sysMsg("No points to undo.")
		return
	end
	table.remove(points)
	sysMsg(("Removed last point. %d point(s) remaining."):format(#points))
	refreshPointsLabel()
end

local function clearPoints()
	if #points == 0 then return end
	wipe(points)
	sysMsg("Fence path cleared.")
	refreshPointsLabel()
end

local function startAutoPoints()

end

--#endregion

--#region Build

local buildConfig = {
	entry = "",
	segLength = "2",
	overlap = "0.1",
	sinkDepth = "0.15",
	scale = "1",
	turnOffset = "0",
	centerPivot = true,
	loop = false,
	endPostEntry = "",
	capStart = true,
	capEnd = true,
	overlapEndPosts = true,
	jointPosts = false,
	jointPostEntry = "",
	followSlope = false,
	slopeAxis = "pitch", -- "pitch" (Y) or "roll" (X) - whichever axis this model tilts vertically on
	invertSlope = false,
	pitchOffset = "0",
	rollOffset = "0",
	cornerAngle = "35",
}

--#region Preset Library

local DEFAULT_CONFIG = CopyTable(buildConfig)

---@type table<string, table> key = widget, filled in by buildWindow so loaded presets can refresh the UI
local configWidgets = {}
local selectedPreset ---@type string?
local presetDropdown ---@type table? AceGUI Dropdown widget

---@return table<string, table>
local function getPresets()
	OPMasterTable.FencePresets = OPMasterTable.FencePresets or {}
	return OPMasterTable.FencePresets
end

local function sortedPresetNames()
	local names = {}
	for name in pairs(getPresets()) do
		table.insert(names, name)
	end
	table.sort(names, function(a, b) return a:lower() < b:lower() end)
	return names
end

local function refreshPresetDropdown()
	if not presetDropdown then return end
	local list, order = {}, sortedPresetNames()
	for _, name in ipairs(order) do
		list[name] = name
	end
	presetDropdown:SetList(list, order)
	if selectedPreset and not list[selectedPreset] then selectedPreset = nil end
	presetDropdown:SetValue(selectedPreset)
	presetDropdown:SetText(selectedPreset or (#order == 0 and "|cff888888No presets saved|r" or "|cff888888Select a preset...|r"))
end

local function refreshConfigWidgets()
	for key, widget in pairs(configWidgets) do
		local value = buildConfig[key]
		if widget.type == "CheckBox" or widget.type == "Dropdown" then
			widget:SetValue(value)
		else
			widget:SetText(value)
		end
	end
end

local function loadPreset(name)
	local preset = getPresets()[name]
	if not preset then return end
	-- Keys missing from an older preset fall back to defaults, so new settings don't inherit leftovers.
	for key, default in pairs(DEFAULT_CONFIG) do
		if preset[key] ~= nil then
			buildConfig[key] = preset[key]
		else
			buildConfig[key] = default
		end
	end
	selectedPreset = name
	refreshConfigWidgets()
	refreshPresetDropdown()
	sysMsg(("Fence preset loaded: |cffFFD700%s|r"):format(name))
end

---Stores a config under a name, asking before overwriting an existing preset.
---@param name string
---@param config table
---@param verb? string word used in the confirmation chat message (default "saved")
---@param onSaved? fun(name: string) called once it's actually stored (after any overwrite confirmation)
local function storePreset(name, config, verb, onSaved)
	name = strtrim(name or "")
	if name == "" then return end
	local function doSave()
		getPresets()[name] = CopyTable(config)
		selectedPreset = name
		refreshPresetDropdown()
		sysMsg(("Fence preset %s: |cffFFD700%s|r"):format(verb or "saved", name))
		if onSaved then onSaved(name) end
	end
	if getPresets()[name] then
		-- Deferred: we're usually inside another popup's OnAccept, which hides its frame right after (could be this one).
		C_Timer.After(0, function()
			EpsilonLib.Utils.GenericDialogs.CustomConfirmation({
				text = ("Overwrite fence preset '%s'?"):format(name),
				acceptText = "Overwrite",
				showAlert = true,
				callback = doSave,
			})
		end)
	else
		doSave()
	end
end

local function promptSavePreset()
	EpsilonLib.Utils.GenericDialogs.CustomInput({
		text = "Save current fence settings as preset:",
		acceptText = SAVE,
		maxLetters = 48,
		inputText = selectedPreset,
		callback = function(name) storePreset(name, buildConfig) end,
	})
end

local EXPORT_PREFIX = "!FENCE1!"

---Keeps only known settings whose type matches the default, so a bad/hand-edited string can't inject junk.
---@param raw table
---@return table
local function sanitizeConfig(raw)
	local clean = {}
	for key, default in pairs(DEFAULT_CONFIG) do
		local v = raw[key]
		if type(default) == "string" and type(v) == "number" then v = tostring(v) end
		if type(v) == type(default) then
			clean[key] = v
		end
	end
	if clean.slopeAxis ~= "pitch" and clean.slopeAxis ~= "roll" then clean.slopeAxis = nil end
	return clean
end

local function encodePreset(name, config)
	local LibSerialize, LibDeflate = LibStub("LibSerialize"), LibStub("LibDeflate")
	local serialized = LibSerialize:Serialize({ name = name, config = config })
	return EXPORT_PREFIX .. LibDeflate:EncodeForPrint(LibDeflate:CompressDeflate(serialized))
end

---@return string? name, table? config, string? err
local function decodePreset(text)
	text = (text or ""):gsub("%s", "")
	if text:sub(1, #EXPORT_PREFIX) ~= EXPORT_PREFIX then
		return nil, nil, "This isn't a Fence Builder preset string."
	end
	local LibSerialize, LibDeflate = LibStub("LibSerialize"), LibStub("LibDeflate")
	local compressed = LibDeflate:DecodeForPrint(text:sub(#EXPORT_PREFIX + 1))
	local serialized = compressed and LibDeflate:DecompressDeflate(compressed)
	if not serialized then
		return nil, nil, "Preset string is corrupted or incomplete."
	end
	local ok, data = LibSerialize:Deserialize(serialized)
	if not ok or type(data) ~= "table" or type(data.config) ~= "table" then
		return nil, nil, "Preset string is corrupted or incomplete."
	end
	local name = type(data.name) == "string" and strtrim(data.name):sub(1, 48) or ""
	return name, sanitizeConfig(data.config)
end

local function exportPreset()
	local name, config = selectedPreset, selectedPreset and getPresets()[selectedPreset]
	if not config then
		-- No preset selected: export what's currently in the window.
		name, config = "Fence preset", buildConfig
	end
	EpsilonLib.Utils.GenericDialogs.CopyMultiLine(encodePreset(name, config))
end

local function promptImportPreset()
	EpsilonLib.Utils.GenericDialogs.CustomMultiLineInput({
		text = "Paste a Fence Builder preset string:",
		acceptText = "Import",
		editBoxWidth = 340,
		callback = function(text)
			local name, config, err = decodePreset(text)
			if not config then
				sysMsg(err)
				return
			end
			-- Let the user confirm/rename before it lands in the library (deferred out of this popup's OnAccept).
			C_Timer.After(0, function()
				EpsilonLib.Utils.GenericDialogs.CustomInput({
					text = "Import preset as:",
					acceptText = "Import",
					maxLetters = 48,
					inputText = (name ~= "" and name) or "Imported preset",
					callback = function(finalName)
						storePreset(finalName, config, "imported", loadPreset)
					end,
				})
			end)
		end,
	})
end

local function promptDeletePreset()
	local name = selectedPreset
	if not name or not getPresets()[name] then
		sysMsg("Select a preset to delete first.")
		return
	end
	EpsilonLib.Utils.GenericDialogs.CustomConfirmation({
		text = ("Delete fence preset '%s'?"):format(name),
		acceptText = DELETE,
		showAlert = true,
		callback = function()
			getPresets()[name] = nil
			if selectedPreset == name then selectedPreset = nil end
			refreshPresetDropdown()
			sysMsg(("Fence preset deleted: |cffFFD700%s|r"):format(name))
		end,
	})
end

--#endregion

local function spawnCommandFor(scale, p)
	return ("gobject spawn %d scale %s posx %.3f posy %.3f posz %.3f pitch %.3f roll %.3f face north turn %.3f")
		:format(round(p.entry), scale, p.x, p.y, p.z, p.pitch or 0, p.roll or 0, p.turn)
end

local function buildFence()
	if not EpsilonLib.GameObject.CanSpawn(true) then return end

	if #points < 2 then
		sysMsg("You need at least 2 marked points to build a fence.")
		return
	end

	local entry = tonumber(buildConfig.entry)
	if not entry or entry <= 0 then
		sysMsg("Enter a valid GameObject Entry ID for the fence segment first.")
		return
	end

	local segLength = tonumber(buildConfig.segLength)
	if not segLength or segLength <= 0 then
		sysMsg("Segment Length must be a positive number of yards.")
		return
	end

	local scale = tonumber(buildConfig.scale)
	if not scale or scale <= 0 then scale = 1 end

	local overlap = math.max(0, tonumber(buildConfig.overlap) or 0)
	local step = math.max(0.01, segLength - overlap)
	local sinkDepth = math.max(0, tonumber(buildConfig.sinkDepth) or 0)

	local turnOffsetDeg = tonumber(buildConfig.turnOffset) or 0
	local pitchOffsetDeg = tonumber(buildConfig.pitchOffset) or 0
	local rollOffsetDeg = tonumber(buildConfig.rollOffset) or 0
	local n = #points
	local CORNER_ANGLE_THRESHOLD = tonumber(buildConfig.cornerAngle) or 35 -- degrees; turns sharper than this stay crisp instead of getting smoothed

	-- rawDir[i]: unit direction from points[i] to points[i+1] (plus rawDir[n] for the loop-closing leg)
	local rawDir = {}
	local function computeRawDir(ia, ib)
		local a, b = points[ia], points[ib]
		local dx, dy = b.x - a.x, b.y - a.y
		local len = math.sqrt(dx * dx + dy * dy)
		return (len > 0.0001) and { x = dx / len, y = dy / len } or nil
	end
	for i = 1, n - 1 do
		rawDir[i] = computeRawDir(i, i + 1)
	end
	if buildConfig.loop and n > 2 then
		rawDir[n] = computeRawDir(n, 1)
	end

	local function incomingDir(i)
		if i > 1 then return rawDir[i - 1] end
		if buildConfig.loop then return rawDir[n] end
		return nil
	end
	local function outgoingDir(i)
		if i < n then return rawDir[i] end
		if buildConfig.loop then return rawDir[n] end
		return nil
	end

	-- Blend the in/out directions only for gentle turns (walking noise);
	-- sharp corners are left alone so they stay crisp.
	local tangents = {}
	for i = 1, n do
		local inD, outD = incomingDir(i), outgoingDir(i)
		if inD and outD then
			local dot = math.max(-1, math.min(1, inD.x * outD.x + inD.y * outD.y))
			local turnAngle = math.deg(math.acos(dot))
			if turnAngle <= CORNER_ANGLE_THRESHOLD then
				local sx, sy = inD.x + outD.x, inD.y + outD.y
				local slen = math.sqrt(sx * sx + sy * sy)
				tangents[i] = (slen > 0.0001) and { x = sx / slen, y = sy / slen } or outD
			end
			-- else: sharp corner, keep tangents[i] nil (legs fall back to their own direction)
		else
			tangents[i] = inD or outD
		end
	end

	-- Straight chords between consecutive points, with endpoint tangents for heading blending.
	local legs = {}
	local function addLeg(ia, ib)
		local a, b = points[ia], points[ib]
		local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
		local dist = math.sqrt(dx * dx + dy * dy)
		if dist >= 0.05 then
			local dir = { x = dx / dist, y = dy / dist }
			table.insert(legs, {
				a = a,
				b = b,
				dx = dx,
				dy = dy,
				dz = dz,
				length = dist,
				aTangent = tangents[ia] or dir,
				bTangent = tangents[ib] or dir,
				pitchDeg = math.deg(math.atan2(dz, dist)),
			})
		end
	end
	for i = 1, n - 1 do
		addLeg(i, i + 1)
	end
	if buildConfig.loop and n > 2 then
		addLeg(n, 1)
	end

	if #legs == 0 then
		sysMsg("Nothing to build - marked points are too close together.")
		return
	end

	---Path tangent (unit x/y, no calibration offset) at parameter legT (0 = a, 1 = b) along a leg.
	local function tangentAt(leg, legT)
		local tx = leg.aTangent.x + (leg.bTangent.x - leg.aTangent.x) * legT
		local ty = leg.aTangent.y + (leg.bTangent.y - leg.aTangent.y) * legT
		if tx == 0 and ty == 0 then tx, ty = leg.dx, leg.dy end
		local len = math.sqrt(tx * tx + ty * ty)
		return tx / len, ty / len
	end

	---Find which leg/legT corresponds to arc-length s along the whole path.
	local function findLegAt(s)
		local remaining = s
		for _, leg in ipairs(legs) do
			if remaining <= leg.length or leg == legs[#legs] then
				return leg, math.max(0, math.min(1, leg.length > 0 and (remaining / leg.length) or 0))
			end
			remaining = remaining - leg.length
		end
		return legs[#legs], 1
	end

	---Ground height at arc-length s along the whole path.
	local function zAt(s)
		local leg, legT = findLegAt(s)
		return leg.a.z + leg.dz * legT
	end

	local totalLength = 0
	for _, leg in ipairs(legs) do totalLength = totalLength + leg.length end

	for _, leg in ipairs(legs) do
		local atx, aty = tangentAt(leg, 0)
		local btx, bty = tangentAt(leg, 1)
		sysMsg(("Leg (%.1f, %.1f) -> (%.1f, %.1f): heading %.1f -> %.1f deg, slope %.1f deg, length %.1f"):format(
			leg.a.x, leg.a.y, leg.b.x, leg.b.y,
			normalizeDegrees(math.deg(math.atan2(aty, atx)) + turnOffsetDeg),
			normalizeDegrees(math.deg(math.atan2(bty, btx)) + turnOffsetDeg), leg.pitchDeg, leg.length))
	end

	-- Points are just a guide - pieces chain edge-to-edge (like a bike chain)
	-- so they always touch their neighbor, instead of drifting apart on curves.
	local count = math.max(1, round(totalLength / step))
	local sampleStep = totalLength / count

	local placements = {}
	local joints = {}
	local cursor = { x = points[1].x, y = points[1].y }
	local firstEdge = { x = points[1].x, y = points[1].y, z = points[1].z - sinkDepth }
	local lastEdge = firstEdge
	local firstTangent, lastTangent
	local firstHFactor, lastHFactor = 1, 1
	for i = 0, count - 1 do
		-- Sample heading/height at the piece's actual center (not its leading edge) -
		-- matters a lot for long pieces, where the two can be far apart.
		local edgeS = math.min(totalLength, i * sampleStep)
		local s = buildConfig.centerPivot and math.min(totalLength, edgeS + segLength / 2) or edgeS
		local leg, legT = findLegAt(s)
		local tx, ty = tangentAt(leg, legT)
		local z = leg.a.z + leg.dz * legT - sinkDepth
		local turnDeg = normalizeDegrees(math.deg(math.atan2(ty, tx)) + turnOffsetDeg)

		local pitchDeg, rollDeg = 0, 0
		-- Tilted pieces cover less horizontal ground (cos(tilt), like a leaning ladder) - shrink spacing to match.
		local horizontalFactor = 1
		if buildConfig.followSlope then
			-- The piece's OWN average slope, from its true start to its true end -
			-- not the local leg's slope, which can be noisy over a much shorter span.
			local pieceEndS = math.min(totalLength, edgeS + segLength)
			local pieceRun = math.max(0.01, pieceEndS - edgeS)
			local piecePitchDeg = math.deg(math.atan2(zAt(pieceEndS) - zAt(edgeS), pieceRun))
			local slopeDeg = buildConfig.invertSlope and -piecePitchDeg or piecePitchDeg
			if buildConfig.slopeAxis == "roll" then
				rollDeg = slopeDeg
			else
				pitchDeg = slopeDeg
				horizontalFactor = math.cos(math.rad(slopeDeg))
			end
		end
		-- Per-model calibration trim, on top of the computed tilt (or on its own if
		-- Follow Terrain Slope is off) - some models just aren't modeled dead level.
		pitchDeg = pitchDeg + pitchOffsetDeg
		rollDeg = rollDeg + rollOffsetDeg

		local px, py
		if buildConfig.centerPivot then
			px, py = cursor.x + tx * (segLength * horizontalFactor / 2), cursor.y + ty * (segLength * horizontalFactor / 2)
		else
			px, py = cursor.x, cursor.y
		end

		table.insert(placements, { entry = entry, x = px, y = py, z = z, turn = turnDeg, pitch = pitchDeg, roll = rollDeg })
		lastEdge = { x = cursor.x + tx * segLength * horizontalFactor, y = cursor.y + ty * segLength * horizontalFactor, z = z, turn = turnDeg }
		if i == 0 then
			firstTangent, firstHFactor = { x = tx, y = ty }, horizontalFactor
		end
		lastTangent, lastHFactor = { x = tx, y = ty }, horizontalFactor

		-- Joint with the next piece (or loop wrap), centered in their overlap zone.
		if i < count - 1 or buildConfig.loop then
			table.insert(joints, {
				x = cursor.x + tx * (segLength - overlap / 2) * horizontalFactor,
				y = cursor.y + ty * (segLength - overlap / 2) * horizontalFactor,
				z = z,
				turn = turnDeg,
			})
		end

		cursor.x = cursor.x + tx * step * horizontalFactor
		cursor.y = cursor.y + ty * step * horizontalFactor
	end

	-- Cap the open ends with a post, if one was set (skipped for a closed loop).
	local endPostEntry = tonumber(buildConfig.endPostEntry)
	if endPostEntry and endPostEntry > 0 and not buildConfig.loop then
		local postOverlap = buildConfig.overlapEndPosts and overlap or 0
		if buildConfig.capStart then
			table.insert(placements, {
				entry = endPostEntry,
				x = firstEdge.x + firstTangent.x * postOverlap * firstHFactor,
				y = firstEdge.y + firstTangent.y * postOverlap * firstHFactor,
				z = firstEdge.z,
				turn = placements[1].turn,
			})
		end
		if buildConfig.capEnd then
			table.insert(placements, {
				entry = endPostEntry,
				x = lastEdge.x - lastTangent.x * postOverlap * lastHFactor,
				y = lastEdge.y - lastTangent.y * postOverlap * lastHFactor,
				z = lastEdge.z,
				turn = lastEdge.turn,
			})
		end
	end

	-- Post at every joint too, using its own entry or falling back to End Post.
	local jointPostEntry = tonumber(buildConfig.jointPostEntry) or endPostEntry
	if buildConfig.jointPosts and jointPostEntry and jointPostEntry > 0 then
		for _, j in ipairs(joints) do
			table.insert(placements, { entry = jointPostEntry, x = j.x, y = j.y, z = j.z, turn = j.turn })
		end
	end

	sysMsg(("Building fence: %d segment(s)..."):format(#placements))

	local firstCmd = spawnCommandFor(scale, placements[1])

	local function onFirstSpawn(success, messages)
		if not success then
			sysMsg("Failed to spawn the first fence segment - build aborted.")
			return
		end

		if #placements == 1 then
			sysMsg("Fence built: 1 segment.")
			return
		end

		local leaderGUID
		for _, v in ipairs(messages or {}) do
			local clean = clearMsg(v)
			local id = clean:match("%(GUID: |Hgameobject_GUID:%d+|h(%d+)|h%)")
			if id then
				leaderGUID = id
				break
			end
		end

		if not leaderGUID then
			sysMsg("Fence spawned, but couldn't capture the group leader GUID - remaining segments won't be grouped.")
		end

		local chain = {}
		for i = 2, #placements do
			table.insert(chain, spawnCommandFor(scale, placements[i]))
			if leaderGUID then
				table.insert(chain, ("gobject group add %s"):format(leaderGUID))
			end
		end

		cmdChain(chain, function(success2)
			if success2 then
				if leaderGUID then
					cmd(("gobject group select %s"):format(leaderGUID))
					sysMsg(("Fence built: %d segments, grouped under leader GUID %s."):format(#placements, leaderGUID))
				else
					sysMsg(("Fence built: %d segments."):format(#placements))
				end
			else
				sysMsg("Fence build stopped partway through due to a command failure. Some segments may be missing.")
			end
		end, false)
	end

	op_cmd(firstCmd, nil, nil, onFirstSpawn)
end

--#endregion

--#region Window

local ttOpts = { delay = 0.1 }
local window ---@type table? AceGUI Window widget

local function buildWindow()
	local f = AceGUI:Create("Window")
	f:SetTitle("Fence Builder")
	f:SetLayout("Flow")
	f:SetWidth(560)
	f:SetHeight(560)
	f:EnableResize(false)
	f:SetCallback("OnClose", function(widget) widget:Hide() end)

	presetDropdown = AceGUI:Create("Dropdown")
	presetDropdown:SetLabel("Preset Library")
	presetDropdown:SetFullWidth(true)
	presetDropdown:SetCallback("OnValueChanged", function(widget, event, value) loadPreset(value) end)
	f:AddChild(presetDropdown)
	EpsilonLib.Utils.Tooltip.SetAce(presetDropdown, "Preset Library", "Pick a saved preset to load all its settings below. Marked points are not affected.", ttOpts)

	local savePresetBtn = AceGUI:Create("Button")
	savePresetBtn:SetText("Save")
	savePresetBtn:SetRelativeWidth(0.25)
	savePresetBtn:SetCallback("OnClick", promptSavePreset)
	f:AddChild(savePresetBtn)
	EpsilonLib.Utils.Tooltip.SetAce(savePresetBtn, "Save Preset", "Saves every setting below (object IDs, lengths, offsets, checkboxes) under a name. Shared across all your characters.", ttOpts)

	local deletePresetBtn = AceGUI:Create("Button")
	deletePresetBtn:SetText("Delete")
	deletePresetBtn:SetRelativeWidth(0.25)
	deletePresetBtn:SetCallback("OnClick", promptDeletePreset)
	f:AddChild(deletePresetBtn)
	EpsilonLib.Utils.Tooltip.SetAce(deletePresetBtn, "Delete Preset", "Deletes the currently selected preset.", ttOpts)

	local exportPresetBtn = AceGUI:Create("Button")
	exportPresetBtn:SetText("Export")
	exportPresetBtn:SetRelativeWidth(0.25)
	exportPresetBtn:SetCallback("OnClick", exportPreset)
	f:AddChild(exportPresetBtn)
	EpsilonLib.Utils.Tooltip.SetAce(exportPresetBtn, "Export Preset", "Gives you a text string of the selected preset (or of the current settings if none is selected) to share with other players.", ttOpts)

	local importPresetBtn = AceGUI:Create("Button")
	importPresetBtn:SetText("Import")
	importPresetBtn:SetRelativeWidth(0.25)
	importPresetBtn:SetCallback("OnClick", promptImportPreset)
	f:AddChild(importPresetBtn)
	EpsilonLib.Utils.Tooltip.SetAce(importPresetBtn, "Import Preset", "Paste a preset string from another player to add it to your library.", ttOpts)

	local presetSpacer = AceGUI:Create("Heading")
	presetSpacer:SetFullWidth(true)
	f:AddChild(presetSpacer)

	refreshPresetDropdown()

	-- Two columns: path/segment settings on the left, slope & posts on the right.
	local columns = AceGUI:Create("SimpleGroup")
	columns:SetLayout("Flow")
	columns:SetFullWidth(true)
	f:AddChild(columns)

	local leftCol = AceGUI:Create("SimpleGroup")
	leftCol:SetLayout("Flow")
	leftCol:SetRelativeWidth(0.5)
	columns:AddChild(leftCol)

	local rightCol = AceGUI:Create("SimpleGroup")
	rightCol:SetLayout("Flow")
	rightCol:SetRelativeWidth(0.5)
	columns:AddChild(rightCol)

	local entryBox = AceGUI:Create("MAW-Editbox")
	entryBox:SetLabel("Fence Segment Object ID")
	entryBox:SetText(buildConfig.entry)
	entryBox:SetFullWidth(true)
	entryBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.entry = text end)
	leftCol:AddChild(entryBox)
	EpsilonLib.Utils.Tooltip.SetAce(entryBox, "Fence Segment Object ID", "The GameObject Entry ID to spawn for each fence/barrier piece.", ttOpts)

	local segLenBox = AceGUI:Create("MAW-Editbox")
	segLenBox:SetLabel("Segment Length (yards)")
	segLenBox:SetText(buildConfig.segLength)
	segLenBox:SetFullWidth(true)
	segLenBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.segLength = text end)
	leftCol:AddChild(segLenBox)
	EpsilonLib.Utils.Tooltip.SetAce(segLenBox, "Segment Length", "The real length (in yards) of one fence piece. Pieces are chained end-to-end using this length.", ttOpts)

	-- AceGUI's SetText doesn't fire OnTextChanged, so update the config ourselves or Build would use the old length.
	local function setSegLength(value)
		buildConfig.segLength = tostring(value)
		segLenBox:SetText(buildConfig.segLength)
	end

	-- AceGUI buttons inset their text 15px per side, which leaves nothing for a 24px button: center it instead.
	-- Buttons are pooled, so put the default anchors back when this one is released.
	local function makeTinyButton(btn)
		btn.text:ClearAllPoints()
		btn.text:SetPoint("CENTER", 0, 0)
		btn:SetCallback("OnRelease", function(widget)
			widget.text:ClearAllPoints()
			widget.text:SetPoint("TOPLEFT", 15, -1)
			widget.text:SetPoint("BOTTOMRIGHT", -15, 1)
		end)
	end

	local autoSegLengthZButton = AceGUI:Create("Button")
	autoSegLengthZButton:SetText("Z")
	autoSegLengthZButton:SetWidth(24)
	autoSegLengthZButton:SetHeight(20)
	makeTinyButton(autoSegLengthZButton)
	autoSegLengthZButton.frame:SetPoint("TOPRIGHT", segLenBox.frame, "TOPRIGHT", 0, 1)
	autoSegLengthZButton.frame:SetParent(segLenBox.frame)
	autoSegLengthZButton.frame:SetFrameStrata(segLenBox.frame:GetFrameStrata())
	autoSegLengthZButton.frame:SetFrameLevel(segLenBox.frame:GetFrameLevel() + 1)
	autoSegLengthZButton.frame:Show()
	autoSegLengthZButton:SetCallback("OnClick", function()
		local object = EpsilonLib.GameObject:GetSelected()
		if not object then
			sysMsg("No object selected. Select an object first.")
			return
		end
		if object.isGroup then return end
		local size = object:GetSize(
			function(size)
				setSegLength(size.z)
			end
		)
	end)
	EpsilonLib.Utils.Tooltip.SetAce(autoSegLengthZButton, "Get Length from Selected Object (Z)", "Automatically grab the Z-axis length from the currently selected object (may not be the same object you have specified above - spawn & select the object first!).", ttOpts)

	local autoSegLengthYButton = AceGUI:Create("Button")
	autoSegLengthYButton:SetText("Y")
	autoSegLengthYButton:SetWidth(24)
	autoSegLengthYButton:SetHeight(20)
	makeTinyButton(autoSegLengthYButton)
	autoSegLengthYButton.frame:SetPoint("TOPRIGHT", autoSegLengthZButton.frame, "TOPLEFT", 0, 0)
	autoSegLengthYButton.frame:SetParent(segLenBox.frame)
	autoSegLengthYButton.frame:SetFrameStrata(segLenBox.frame:GetFrameStrata())
	autoSegLengthYButton.frame:SetFrameLevel(segLenBox.frame:GetFrameLevel() + 1)
	autoSegLengthYButton.frame:Show()
	autoSegLengthYButton:SetCallback("OnClick", function()
		local object = EpsilonLib.GameObject:GetSelected()
		if not object then
			sysMsg("No object selected. Select an object first.")
			return
		end
		if object.isGroup then return end
		local size = object:GetSize(
			function(size)
				setSegLength(size.y)
			end
		)
	end)
	EpsilonLib.Utils.Tooltip.SetAce(autoSegLengthYButton, "Get Length from Selected Object (Y)", "Automatically grab the Y-axis length from the currently selected object (may not be the same object you have specified above - spawn & select the object first!).", ttOpts)

	local autoSegLengthXButton = AceGUI:Create("Button")
	autoSegLengthXButton:SetText("X")
	autoSegLengthXButton:SetWidth(24)
	autoSegLengthXButton:SetHeight(20)
	makeTinyButton(autoSegLengthXButton)
	autoSegLengthXButton.frame:SetPoint("TOPRIGHT", autoSegLengthYButton.frame, "TOPLEFT", 0, 0)
	autoSegLengthXButton.frame:SetParent(segLenBox.frame)
	autoSegLengthXButton.frame:SetFrameStrata(segLenBox.frame:GetFrameStrata())
	autoSegLengthXButton.frame:SetFrameLevel(segLenBox.frame:GetFrameLevel() + 1)
	autoSegLengthXButton.frame:Show()
	autoSegLengthXButton:SetCallback("OnClick", function()
		local object = EpsilonLib.GameObject:GetSelected()
		if not object then
			sysMsg("No object selected. Select an object first.")
			return
		end
		if object.isGroup then return end
		local size = object:GetSize(
			function(size)
				setSegLength(size.x)
			end
		)
	end)
	EpsilonLib.Utils.Tooltip.SetAce(autoSegLengthXButton, "Get Length from Selected Object (X)", "Automatically grab the X-axis length from the currently selected object (may not be the same object you have specified above - spawn & select the object first!).", ttOpts)

	local cornerAngleBox = AceGUI:Create("MAW-Editbox")
	cornerAngleBox:SetLabel("Corner Smoothing (deg)")
	cornerAngleBox:SetText(buildConfig.cornerAngle)
	cornerAngleBox:SetFullWidth(true)
	cornerAngleBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.cornerAngle = text end)
	leftCol:AddChild(cornerAngleBox)
	EpsilonLib.Utils.Tooltip.SetAce(cornerAngleBox, "Corner Smoothing", "Turns sharper than this get smoothed into a curve; gentler ones stay crisp. Lower it (or set 0) if you're marking points densely and the path looks over-smoothed.", ttOpts)

	local overlapBox = AceGUI:Create("MAW-Editbox")
	overlapBox:SetLabel("Overlap (yards)")
	overlapBox:SetText(buildConfig.overlap)
	overlapBox:SetRelativeWidth(0.48)
	overlapBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.overlap = text end)
	leftCol:AddChild(overlapBox)
	EpsilonLib.Utils.Tooltip.SetAce(overlapBox, "Overlap", "How far each piece sinks into the next at the joint. A small amount (0.1-0.3) hides seam gaps. 0 = pieces touch edge-to-edge.", ttOpts)

	local scaleBox = AceGUI:Create("MAW-Editbox")
	scaleBox:SetLabel("Scale")
	scaleBox:SetText(buildConfig.scale)
	scaleBox:SetRelativeWidth(0.48)
	scaleBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.scale = text end)
	leftCol:AddChild(scaleBox)
	EpsilonLib.Utils.Tooltip.SetAce(scaleBox, "Scale", "Size multiplier applied to every piece. 1 = normal size.", ttOpts)

	local turnBox = AceGUI:Create("MAW-Editbox")
	turnBox:SetLabel("Turn Offset (deg)")
	turnBox:SetText(buildConfig.turnOffset)
	turnBox:SetRelativeWidth(0.48)
	turnBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.turnOffset = text end)
	leftCol:AddChild(turnBox)
	EpsilonLib.Utils.Tooltip.SetAce(turnBox, "Turn Offset", "Corrects the model's own 'forward' direction. If a test piece faces sideways or backwards, try 90, -90 or 180.", ttOpts)

	local sinkDepthBox = AceGUI:Create("MAW-Editbox")
	sinkDepthBox:SetLabel("Sink Into Ground")
	sinkDepthBox:SetText(buildConfig.sinkDepth)
	sinkDepthBox:SetRelativeWidth(0.48)
	sinkDepthBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.sinkDepth = text end)
	leftCol:AddChild(sinkDepthBox)
	EpsilonLib.Utils.Tooltip.SetAce(sinkDepthBox, "Sink Into Ground", "Pushes every piece down by this much (yards), so small height errors bury the base instead of leaving a gap. Too much and pieces clip visibly.", ttOpts)

	local centerPivotCheck = AceGUI:Create("CheckBox")
	centerPivotCheck:SetLabel("Center pivot on each segment")
	centerPivotCheck:SetValue(buildConfig.centerPivot)
	centerPivotCheck:SetFullWidth(true)
	centerPivotCheck:SetCallback("OnValueChanged", function(widget, event, value) buildConfig.centerPivot = value end)
	leftCol:AddChild(centerPivotCheck)
	EpsilonLib.Utils.Tooltip.SetAce(centerPivotCheck, "Center Pivot", "Most fence pieces are modeled around their center. Untick this if your object's pivot point is at one end instead, and pieces look shifted.", ttOpts)

	local loopCheck = AceGUI:Create("CheckBox")
	loopCheck:SetLabel("Close loop (last point back to first)")
	loopCheck:SetValue(buildConfig.loop)
	loopCheck:SetFullWidth(true)
	loopCheck:SetCallback("OnValueChanged", function(widget, event, value) buildConfig.loop = value end)
	leftCol:AddChild(loopCheck)
	EpsilonLib.Utils.Tooltip.SetAce(loopCheck, "Close Loop", "Adds one more piece connecting the last point back to the first, for a closed enclosure.", ttOpts)

	local followSlopeCheck = AceGUI:Create("CheckBox")
	followSlopeCheck:SetLabel("Follow terrain slope (tilt pieces)")
	followSlopeCheck:SetValue(buildConfig.followSlope)
	followSlopeCheck:SetFullWidth(true)
	followSlopeCheck:SetCallback("OnValueChanged", function(widget, event, value) buildConfig.followSlope = value end)
	rightCol:AddChild(followSlopeCheck)
	EpsilonLib.Utils.Tooltip.SetAce(followSlopeCheck, "Follow Terrain Slope", "Experimental: tilts each rail piece to match the ground slope instead of staying flat. End posts always stay upright.", ttOpts)

	local slopeAxisDropdown = AceGUI:Create("Dropdown")
	slopeAxisDropdown:SetLabel("Tilt Axis")
	slopeAxisDropdown:SetList({ pitch = "Pitch (Y)", roll = "Roll (X)" }, { "pitch", "roll" })
	slopeAxisDropdown:SetValue(buildConfig.slopeAxis)
	slopeAxisDropdown:SetFullWidth(true)
	slopeAxisDropdown:SetCallback("OnValueChanged", function(widget, event, value) buildConfig.slopeAxis = value end)
	rightCol:AddChild(slopeAxisDropdown)
	EpsilonLib.Utils.Tooltip.SetAce(slopeAxisDropdown, "Tilt Axis", "Which axis this model tilts vertically on. Test on a slope and switch if it tilts sideways instead of up/down.", ttOpts)

	local invertSlopeCheck = AceGUI:Create("CheckBox")
	invertSlopeCheck:SetLabel("Invert Tilt")
	invertSlopeCheck:SetValue(buildConfig.invertSlope)
	invertSlopeCheck:SetFullWidth(true)
	invertSlopeCheck:SetCallback("OnValueChanged", function(widget, event, value) buildConfig.invertSlope = value end)
	rightCol:AddChild(invertSlopeCheck)
	EpsilonLib.Utils.Tooltip.SetAce(invertSlopeCheck, "Invert Tilt", "Flips the tilt direction, if pieces lean uphill instead of downhill (or vice versa).", ttOpts)

	local pitchOffsetBox = AceGUI:Create("MAW-Editbox")
	pitchOffsetBox:SetLabel("Pitch Offset (deg)")
	pitchOffsetBox:SetText(buildConfig.pitchOffset)
	pitchOffsetBox:SetRelativeWidth(0.48)
	pitchOffsetBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.pitchOffset = text end)
	rightCol:AddChild(pitchOffsetBox)
	EpsilonLib.Utils.Tooltip.SetAce(pitchOffsetBox, "Pitch Offset", "Constant correction added to every piece's Pitch, for a model that isn't modeled dead level. Works even with Follow Terrain Slope off.", ttOpts)

	local rollOffsetBox = AceGUI:Create("MAW-Editbox")
	rollOffsetBox:SetLabel("Roll Offset (deg)")
	rollOffsetBox:SetText(buildConfig.rollOffset)
	rollOffsetBox:SetRelativeWidth(0.48)
	rollOffsetBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.rollOffset = text end)
	rightCol:AddChild(rollOffsetBox)
	EpsilonLib.Utils.Tooltip.SetAce(rollOffsetBox, "Roll Offset", "Same as Pitch Offset, but for Roll.", ttOpts)

	local endPostBox = AceGUI:Create("MAW-Editbox")
	endPostBox:SetLabel("End Post Object ID (optional)")
	endPostBox:SetText(buildConfig.endPostEntry)
	endPostBox:SetFullWidth(true)
	endPostBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.endPostEntry = text end)
	rightCol:AddChild(endPostBox)
	EpsilonLib.Utils.Tooltip.SetAce(endPostBox, "End Post", "Optional standalone post GameObject to cap each open end. Leave blank to skip. Ignored when Loop is checked.", ttOpts)

	local capStartCheck = AceGUI:Create("CheckBox")
	capStartCheck:SetLabel("Cap start")
	capStartCheck:SetValue(buildConfig.capStart)
	capStartCheck:SetRelativeWidth(0.48)
	capStartCheck:SetCallback("OnValueChanged", function(widget, event, value) buildConfig.capStart = value end)
	rightCol:AddChild(capStartCheck)
	EpsilonLib.Utils.Tooltip.SetAce(capStartCheck, "Cap Start", "Uncheck to skip the post at the first point, e.g. if this fence continues an existing structure.", ttOpts)

	local capEndCheck = AceGUI:Create("CheckBox")
	capEndCheck:SetLabel("Cap end")
	capEndCheck:SetValue(buildConfig.capEnd)
	capEndCheck:SetRelativeWidth(0.48)
	capEndCheck:SetCallback("OnValueChanged", function(widget, event, value) buildConfig.capEnd = value end)
	rightCol:AddChild(capEndCheck)
	EpsilonLib.Utils.Tooltip.SetAce(capEndCheck, "Cap End", "Uncheck to skip the post at the last point, e.g. if this fence continues into an existing structure.", ttOpts)

	local overlapEndPostsCheck = AceGUI:Create("CheckBox")
	overlapEndPostsCheck:SetLabel("Overlap end posts")
	overlapEndPostsCheck:SetValue(buildConfig.overlapEndPosts)
	overlapEndPostsCheck:SetFullWidth(true)
	overlapEndPostsCheck:SetCallback("OnValueChanged", function(widget, event, value) buildConfig.overlapEndPosts = value end)
	rightCol:AddChild(overlapEndPostsCheck)
	EpsilonLib.Utils.Tooltip.SetAce(overlapEndPostsCheck, "Overlap End Posts", "Sinks the start/end posts into their neighboring rail by the Overlap amount, same as rail-to-rail joints.", ttOpts)

	local jointPostsCheck = AceGUI:Create("CheckBox")
	jointPostsCheck:SetLabel("Post at every joint")
	jointPostsCheck:SetValue(buildConfig.jointPosts)
	jointPostsCheck:SetFullWidth(true)
	jointPostsCheck:SetCallback("OnValueChanged", function(widget, event, value) buildConfig.jointPosts = value end)
	rightCol:AddChild(jointPostsCheck)
	EpsilonLib.Utils.Tooltip.SetAce(jointPostsCheck, "Post At Every Joint", "Also spawns a post at every joint between rail pieces, not just the two open ends.", ttOpts)

	local jointPostBox = AceGUI:Create("MAW-Editbox")
	jointPostBox:SetLabel("Intermediate Post ID (optional)")
	jointPostBox:SetText(buildConfig.jointPostEntry)
	jointPostBox:SetFullWidth(true)
	jointPostBox:SetCallback("OnTextChanged", function(widget, event, text) buildConfig.jointPostEntry = text end)
	rightCol:AddChild(jointPostBox)
	EpsilonLib.Utils.Tooltip.SetAce(jointPostBox, "Intermediate Post ID", "GameObject Entry ID used for joint posts. Leave blank to reuse the End Post Object ID instead.", ttOpts)

	configWidgets = {
		entry = entryBox,
		segLength = segLenBox,
		cornerAngle = cornerAngleBox,
		overlap = overlapBox,
		scale = scaleBox,
		turnOffset = turnBox,
		sinkDepth = sinkDepthBox,
		centerPivot = centerPivotCheck,
		loop = loopCheck,
		followSlope = followSlopeCheck,
		slopeAxis = slopeAxisDropdown,
		invertSlope = invertSlopeCheck,
		pitchOffset = pitchOffsetBox,
		rollOffset = rollOffsetBox,
		endPostEntry = endPostBox,
		capStart = capStartCheck,
		capEnd = capEndCheck,
		overlapEndPosts = overlapEndPostsCheck,
		jointPosts = jointPostsCheck,
		jointPostEntry = jointPostBox,
	}

	-- Separator line doubling as the point counter (a Label here mis-sized itself and overlapped the buttons).
	pointsLabel = AceGUI:Create("Heading")
	pointsLabel:SetFullWidth(true)
	f:AddChild(pointsLabel)

	local markBtn = AceGUI:Create("Button")
	markBtn:SetText("Mark Point Here")
	markBtn:SetRelativeWidth(0.25)
	markBtn:SetCallback("OnClick", markPoint)
	f:AddChild(markBtn)
	EpsilonLib.Utils.Tooltip.SetAce(markBtn, "Mark Point Here", "Adds your current position to the fence path. Walk to the next corner/post and mark again. Can be bound to a key (Key Bindings > Object Mover).", ttOpts)

	local undoBtn = AceGUI:Create("Button")
	undoBtn:SetText("Undo Last")
	undoBtn:SetRelativeWidth(0.25)
	undoBtn:SetCallback("OnClick", undoPoint)
	f:AddChild(undoBtn)
	EpsilonLib.Utils.Tooltip.SetAce(undoBtn, "Undo Last", "Removes the last marked point.", ttOpts)

	local clearBtn = AceGUI:Create("Button")
	clearBtn:SetText("Clear Points")
	clearBtn:SetRelativeWidth(0.25)
	clearBtn:SetCallback("OnClick", function()
		EpsilonLib.Utils.GenericDialogs.CustomConfirmation({
			text = "Clear all marked fence points?",
			acceptText = "Clear",
			showAlert = true,
			callback = clearPoints,
		})
	end)
	f:AddChild(clearBtn)
	EpsilonLib.Utils.Tooltip.SetAce(clearBtn, "Clear Points", "Removes all marked points and starts over.", ttOpts)

	local buildBtn = AceGUI:Create("Button")
	buildBtn:SetText("Build Fence")
	buildBtn:SetRelativeWidth(0.25)
	buildBtn:SetCallback("OnClick", buildFence)
	f:AddChild(buildBtn)
	EpsilonLib.Utils.Tooltip.SetAce(buildBtn, "Build Fence", "Spawns the fence using the marked points and the settings above.", ttOpts)

	refreshPointsLabel()

	return f
end

local function toggleWindow()
	if window and window.frame:IsShown() then
		window:Hide()
		return
	end

	if not window then
		window = buildWindow()
	else
		window:Show()
		refreshPointsLabel()
	end
end

--#endregion

--#region Registration

OBJECT_TOOLBOX_API.FenceBuilder = {
	MarkPoint = markPoint,
	UndoPoint = undoPoint,
	Toggle = toggleWindow,
}

ns.AddTool({
	{
		text = "Fence / Barrier Builder",
		tooltipText = "Walk a path in-world, mark points along it, then auto-spawn a chain of fence/barrier GameObjects following the ground.",
		func = toggleWindow,
		disabled = function()
			return not EpsilonLib.GameObject.CanSpawn()
		end,
	},
})

--#endregion
