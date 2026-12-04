local EpsilonLib, EpsiLib = ...;

EpsiLib.Utils.NineSlice = {}
local NineSlice = EpsiLib.Utils.NineSlice

--#region [[ Constants & Frame File References ]] --

local addonPath = "Interface/AddOns/" .. tostring(EpsilonLib)

local ASSETS_PATH = addonPath .. "/Resources/"

local myNineSliceFile_corners = ASSETS_PATH .. "frame_border_corners"
local myNineSliceFile_vert = ASSETS_PATH .. "frame_border_vertical"
local myNineSliceFile_horz = ASSETS_PATH .. "frame_border_horizontal"

-- Forever Frame
local always_corners = ASSETS_PATH .. "uiframemetal2xc60"
local always_vert = ASSETS_PATH .. "uiframemetalvertical2xc60"
local always_horz = ASSETS_PATH .. "uiframemetalhorizontal2xc60"

local always_button_border = ASSETS_PATH .. "commonframedivider2xc60"

local always_leather_horz = ASSETS_PATH .. "uiframemetalhorizontal2xc60leather"
local always_leather_corners = ASSETS_PATH .. "uiframemetal2xc60leather"

--#endregion

local function cropByPixelCount(cropBy, fullSize, invert)
	return invert and (1 - (cropBy / fullSize)) or (cropBy / fullSize)
end

--#region [[ NineSlice Functions - Handles Setting Our Custom Layouts ]] --

local function SetupTextureCoordinates(piece, setupInfo, pieceLayout, userLayout)
	local left, right, top, bottom = 0, 1, 0, 1;
	left = pieceLayout.txl or left
	right = pieceLayout.txr or right
	top = pieceLayout.txt or top
	bottom = pieceLayout.txb or bottom

	-- Propogate userLayout mirror setting to piece if piece does not define it
	local pieceMirrored = pieceLayout.mirrorLayout;
	if pieceMirrored == nil then
		pieceMirrored = userLayout and userLayout.mirrorLayout;
	end

	if pieceMirrored then
		if setupInfo.mirrorVertical then
			top, bottom = bottom, top;
		end

		if setupInfo.mirrorHorizontal then
			left, right = right, left;
		end
	end

	piece:SetHorizTile(setupInfo.tileHorizontal);
	piece:SetVertTile(setupInfo.tileVertical);
	piece:SetTexCoord(left, right, top, bottom);
end

local function setupPieceVisualsFunction(container, piece, setupInfo, pieceLayout, textureKit, userLayout)
	--- Change texture coordinates before applying atlas.
	SetupTextureCoordinates(piece, setupInfo, pieceLayout, userLayout);

	-- textureKit is optional, that's fine; but if it's nil the caller should ensure that there are no format specifiers in .atlas
	--local atlasName = GetFinalNameFromTextureKit(pieceLayout.atlas, textureKit);
	--local info = C_Texture.GetAtlasInfo(atlasName);
	piece:SetHorizTile(pieceLayout and pieceLayout.tilesHorizontally or false);
	piece:SetVertTile(pieceLayout and pieceLayout.tilesVertically or false);
	piece:SetTexture(pieceLayout.tex, true, true);

	local baseSize = 132
	if pieceLayout.width then piece:SetWidth(pieceLayout.width) else piece:SetWidth(baseSize) end
	if pieceLayout.height then piece:SetHeight(pieceLayout.height) else piece:SetHeight(baseSize) end
end

--#endregion

--#region [[ Custom NineSlice Layouts ]] --

-- Layout 1: EpsilonGoldBorderFrameTemplate
NineSliceUtil.AddLayout("EpsilonGoldBorderFrameTemplate", {
	setupPieceVisualsFunction = setupPieceVisualsFunction,
	TopLeftCorner = { tex = myNineSliceFile_corners, txl = 0.263672, txr = 0.521484, txt = 0.263672, txb = 0.521484, x = -13, y = 16, },                  --0.263672, 0.521484, 0.263672, 0.521484
	TopRightCorner = { tex = myNineSliceFile_corners, txl = 0.12890625, txr = 0.259766, txt = 0.263672, txb = 0.521484, x = 4, y = 16, width = 132 / 2 }, -- 0.00195312, 0.259766, 0.263672, 0.521484
	BottomLeftCorner = { tex = myNineSliceFile_corners, txl = 0.00195312, txr = 0.259766, txt = 0.00195312, txb = 0.259766, x = -13, y = -3, },           -- 0.00195312, 0.259766, 0.00195312, 0.259766
	BottomRightCorner = { tex = myNineSliceFile_corners, txl = 0.392578, txr = 0.521484, txt = 0.00195312, txb = 0.259766, x = 4, y = -3, width = 132 / 2 }, -- 0.263672, 0.521484, 0.00195312, 0.259766
	TopEdge = { tex = myNineSliceFile_horz, txl = 0, txr = 1, txt = 0.263672, txb = 0.521484, },                                                          -- 0, 1, 0.263672, 0.521484
	BottomEdge = { tex = myNineSliceFile_horz, txl = 0, txr = 1, txt = 0.00195312, txb = 0.259766, },                                                     -- 0, 1, 0.00195312, 0.259766
	LeftEdge = { tex = myNineSliceFile_vert, txl = 0.00195312, txr = 0.259766, txt = 0, txb = 1, },                                                       -- 0.00195312, 0.259766, 0, 1
	RightEdge = { tex = myNineSliceFile_vert, txl = 0.263672, txr = 0.521484, txt = 0, txb = 1, },                                                        -- 0.263672, 0.521484, 0, 1
})

-- Layout 1, alt variant (Double buttons in top-right): EpsilonGoldBorderFrameDoubleButtonTemplate
local doubleButton = CopyTable(NineSliceUtil.GetLayout("EpsilonGoldBorderFrameTemplate"), true) -- Reuse the same layout as the main, modify TopRightCorner texcoord
doubleButton.TopRightCorner = CopyTable(doubleButton.TopRightCorner)
doubleButton.TopRightCorner.txt = 0.525391
doubleButton.TopRightCorner.txb = 0.783203
NineSliceUtil.AddLayout("EpsilonGoldBorderFrameDoubleButtonTemplate", doubleButton)


-- Layout 2: EpsilonGoldBorderFrameTemplateNoPortrait -- Variant of Layout 1 without portrait
NineSliceUtil.AddLayout("EpsilonGoldBorderFrameTemplateNoPortrait", {
	setupPieceVisualsFunction = setupPieceVisualsFunction,
	TopLeftCorner = { tex = myNineSliceFile_corners, txl = 0.525391, txr = 0.783203, txt = 0.00195312, txb = 0.259766, x = -12, y = 16, },
	TopRightCorner = { tex = myNineSliceFile_corners, txl = 0.12890625, txr = 0.259766, txt = 0.263672, txb = 0.521484, x = 4, y = 16, width = 132 / 2 },
	BottomLeftCorner = { tex = myNineSliceFile_corners, txl = 0.00195312, txr = 0.259766, txt = 0.00195312, txb = 0.259766, x = -12, y = -3, },
	BottomRightCorner = { tex = myNineSliceFile_corners, txl = 0.392578, txr = 0.521484, txt = 0.00195312, txb = 0.259766, x = 4, y = -3, width = 132 / 2 },
	TopEdge = { tex = myNineSliceFile_horz, txl = 0, txr = 1, txt = 0.263672, txb = 0.521484, tilesHorizontally = true },
	BottomEdge = { tex = myNineSliceFile_horz, txl = 0, txr = 1, txt = 0.00195312, txb = 0.259766, tilesHorizontally = true },
	LeftEdge = { tex = myNineSliceFile_vert, txl = 0.00195312, txr = 0.259766, txt = 0, txb = 1, tilesVertically = true },
	RightEdge = { tex = myNineSliceFile_vert, txl = 0.263672, txr = 0.521484, txt = 0, txb = 1, tilesVertically = true },
})

-- Layout 2, alt variant (Double buttons in top-right): EpsilonGoldBorderFrameDoubleButtonTemplateNoPortrait
local doubleButtonNoPortrait = CopyTable(NineSliceUtil.GetLayout("EpsilonGoldBorderFrameTemplateNoPortrait"), true) -- Reuse the same layout as the main, modify TopRightCorner texcoord
doubleButtonNoPortrait.TopRightCorner = CopyTable(doubleButtonNoPortrait.TopRightCorner)
doubleButtonNoPortrait.TopRightCorner.txt = 0.525391
doubleButtonNoPortrait.TopRightCorner.txb = 0.783203
NineSliceUtil.AddLayout("EpsilonGoldBorderFrameDoubleButtonTemplateNoPortrait", doubleButtonNoPortrait)

------- Always Layouts:
-- Layout 1: EpsilonAlwaysBorderFrameTemplate
--local dim190 = 116
local dim190 = 100
local dim200 = dim190 * (dim190 / 190)
local dim256 = 256

local leftXOffset = -6
local topYOffset = 3
local bottomYOffset = -2
local rightXOffset = 2

NineSliceUtil.AddLayout("EpsilonAlwaysBorderFrameTemplate", {
	setupPieceVisualsFunction = setupPieceVisualsFunction,
	TopLeftCorner = { tex = always_corners, x = -13 + leftXOffset, y = 16 + topYOffset, width = dim190, height = dim190, txl = 0.3759765625, txr = 0.5615234375, txt = 0.376953125, txb = 0.748046875, },
	TopRightCorner = { tex = always_corners, x = 4 + rightXOffset, y = 16 + topYOffset, width = dim190, height = dim190, txl = 0.1884765625, txr = 0.3740234375, txt = 0.376953125, txb = 0.748046875, },
	BottomLeftCorner = { tex = always_corners, x = -13 + leftXOffset, y = -3 + bottomYOffset, width = dim190, height = dim200, txl = 0.0009765625, txr = 0.1865234375, txt = 0.001953125, txb = 0.392578125, },
	BottomRightCorner = { tex = always_corners, x = 4 + rightXOffset, y = -3 + bottomYOffset, width = dim190, height = dim200, txl = 0.0009765625, txr = 0.1865234375, txt = 0.396484375, txb = 0.787109375, },
	TopEdge = { tex = always_horz, width = dim256, height = dim190, txl = 0.0, txr = 1.0, txt = 0.396484375, txb = 0.767578125 },
	BottomEdge = { tex = always_horz, width = dim256, height = dim200, txl = 0.0, txr = 1.0, txt = 0.001953125, txb = 0.392578125 },
	LeftEdge = { tex = always_vert, width = dim190, height = dim256, txl = 0.001953125, txr = 0.373046875, txt = 0.0, txb = 1.0 },
	RightEdge = { tex = always_vert, width = dim190, height = dim256, txl = 0.376953125, txr = 0.748046875, txt = 0.0, txb = 1.0 },
})

local epsiAlwaysBorderFrameTemplate_NoPortrait = CopyTable(NineSliceUtil.GetLayout("EpsilonAlwaysBorderFrameTemplate"), true) -- Reuse the same layout as the main, modify TopRightCorner texcoord
--epsiAlwaysBorderFrameTemplate_NoPortrait.TopLeftCorner = { tex = always_corners, x = -13 - 9, y = 16 + 8, width = dim190, height = dim190, txl = 0.1884765625, txr = 0.3740234375, txt = 0.001953125, txb = 0.373046875, }
epsiAlwaysBorderFrameTemplate_NoPortrait.TopLeftCorner = CopyTable(epsiAlwaysBorderFrameTemplate_NoPortrait.TopLeftCorner)    -- hard-copy this one so we don't modify it; the rest stay as a shallow copy so it inherits modifications
local newCornerTx = { txl = 0.1884765625, txr = 0.3740234375, txt = 0.001953125, txb = 0.373046875, }
MergeTable(epsiAlwaysBorderFrameTemplate_NoPortrait.TopLeftCorner, newCornerTx)
NineSliceUtil.AddLayout("EpsilonAlwaysBorderFrameTemplateNoPortrait", epsiAlwaysBorderFrameTemplate_NoPortrait)

--[[
	["interface/framegeneral/uiframemetal2xc60"] = { -- 8069116
		["UI-Frame-Metal-CornerBottomLeft"] = {width = 190, height = 200, txl = 0.0009765625, txr = 0.1865234375, txt = 0.001953125, txb = 0.392578125, },
		["UI-Frame-Metal-CornerBottomRight"] = {width = 190, height = 200, txl = 0.0009765625, txr = 0.1865234375, txt = 0.396484375, txb = 0.787109375, },
		["UI-Frame-Metal-CornerTopLeft"] = {width = 190, height = 190, txl = 0.1884765625, txr = 0.3740234375, txt = 0.001953125, txb = 0.373046875, },
		["UI-Frame-Metal-CornerTopRight"] = {width = 190, height = 190, txl = 0.1884765625, txr = 0.3740234375, txt = 0.376953125, txb = 0.748046875, },
		["UI-Frame-Metal-CornerTopRightDouble"] = {width = 190, height = 190, txl = 0.3759765625, txr = 0.5615234375, txt = 0.001953125, txb = 0.373046875, },
		["UI-Frame-PortraitMetal-CornerTopLeft"] = {width = 190, height = 190, txl = 0.3759765625, txr = 0.5615234375, txt = 0.376953125, txb = 0.748046875, },
		["ui-frame-portraitmetal-cornertopleftsmall"] = {width = 190, height = 190, txl = 0.5634765625, txr = 0.7490234375, txt = 0.001953125, txb = 0.373046875, },
	},
	["interface/framegeneral/uiframemetalhorizontal2xc60"] = { -- 8069118
		["_UI-Frame-Metal-EdgeTop"] = {width = 256, height = 190, txl = 0.0, txr = 1.0, txt = 0.396484375, txb = 0.767578125},
		["_UI-Frame-Metal-EdgeBottom"] = {width = 256, height = 200, txl = 0.0, txr = 1.0, txt = 0.001953125, txb = 0.392578125},
	},
	["interface/framegeneral/uiframemetalvertical2xc60"] = { -- 8069114
		["!UI-Frame-Metal-EdgeLeft"] = {width = 190, height = 256, txl = 0.001953125, txr = 0.373046875, txt = 0.0, txb = 1.0, },
		["!UI-Frame-Metal-EdgeRight"] = {width = 190, height = 256, txl = 0.376953125, txr = 0.748046875, txt = 0.0, txb = 1.0, },
	},
	["interface/common/commonframedivider2xc60"] = { -- 8245172
		["common-framedivider"] = {22, 100, 0.03125, 0.71875, 0.0078125, 0.7890625, false, false},
	},
--]]


-- You can add more custom templates if you want

--#endregion

--#region [[ NineSlice Util Functions ]] --

local function AddEpsilonAlwaysButtonBorders(frame, number, buttonWidth, barHeight)
	buttonWidth = buttonWidth or 32
	for i = 1, number do
		local texture = frame:CreateTexture()
		local layer, sublayer = frame.TopRightCorner:GetDrawLayer()
		texture:SetDrawLayer(layer, sublayer + 1)
		texture:SetTexture(always_button_border)
		texture:SetTexCoord(0.03125, 0.71875, 0.0078125, 0.7890625)
		local sizeScale = dim190 / 190
		texture:SetSize(22 * sizeScale, barHeight or (39 * sizeScale)) --[[barHeight: 20]]
		if frame.TopRightCorner then
			texture:SetPoint("TOPRIGHT", frame.TopRightCorner, "TOPRIGHT", -((i) * buttonWidth), -16)
		else
			texture:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -((i) * buttonWidth), 0)
		end
	end
end
NineSlice.AddEpsilonAlwaysButtonBorders = AddEpsilonAlwaysButtonBorders

local function _copyTextureProperties(source, target)
	if not target then target = source:GetParent():GetParent():CreateTexture() end
	if source and target then
		target:SetTexCoord(source:GetTexCoord())
		target:SetHorizTile(source:GetHorizTile())
		target:SetVertTile(source:GetVertTile())
		target:SetBlendMode(source:GetBlendMode())
		target:SetAlpha(source:GetAlpha())
		target:SetSize(source:GetSize())

		for i = 1, source:GetNumPoints() do
			local point, relativeTo, relativePoint, xOfs, yOfs = source:GetPoint(i)
			target:SetPoint(point, relativeTo, relativePoint, xOfs, yOfs)
		end
	end

	return target
end

local function CreateLeatherBar(frame, bg)
	local bgParent = bg:GetParent()
	local TopLeftLeather = _copyTextureProperties(frame.TopLeftCorner)
	frame.TopLeftLeather = TopLeftLeather
	TopLeftLeather:SetTexture(always_leather_corners, true, true)

	local TopRightLeather = _copyTextureProperties(frame.TopRightCorner)
	frame.TopRightLeather = TopRightLeather
	TopRightLeather:SetTexture(always_leather_corners, true, true)

	local TopEdgeLeather = _copyTextureProperties(frame.TopEdge)
	frame.TopEdgeLeather = TopEdgeLeather
	-- Forced reset on the tiling to ensure it tiles properly
	TopEdgeLeather:SetHorizTile(true)
	TopEdgeLeather:SetTexture(always_leather_horz)
	TopEdgeLeather:SetTexture(always_leather_horz, true, true)
end

local function SetupEpsilonAlwaysTitleBar(frame, color, text, addDragBar)
	do -- test bypass
		CreateLeatherBar(frame.NineSlice, frame.TitleBg)
	end

	--[[
	local background = frame.TitleBg
	background:SetTexture(always_leather_horz, true, true)
	background:SetTexCoord(0, 1, cropByPixelCount(239, 512), cropByPixelCount(242, 512, true))
	--]]

	frame.TitleBg:Hide()

	if color then
		local titleBgColor = frame:CreateTexture(nil, "BACKGROUND")
		titleBgColor:SetPoint("TOPLEFT", frame.TitleBg, 0, 6)
		titleBgColor:SetPoint("BOTTOMRIGHT", frame.TitleBg)
		titleBgColor:SetColorTexture(color:GetRGBA())
		local layer, sublayer = frame.NineSlice.TopEdgeLeather:GetDrawLayer()
		titleBgColor:SetDrawLayer(layer, sublayer + 1)
		frame.TitleBgColor = titleBgColor
	end

	if text then
		local titleText = frame.TitleText or frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		titleText:SetText(text)
		titleText:ClearAllPoints()
		titleText:SetPoint("TOP", frame, "TOP", 0, -1)
	end

	if addDragBar then
		EpsiLib.Utils.Misc.AddDragBarToFrame(frame, 20)
		frame.DragBar:SetPoint("TOPLEFT", 0, 6)
		frame.DragBar:SetHeight(26)
	end
end
NineSlice.SetupEpsilonAlwaysTitleBar = SetupEpsilonAlwaysTitleBar

local function CropNineSliceCorners(slice, cropFactor, horizontal)
	local function SafeSetTexCoordAndSize(region, fromTopOrLeft)
		if region and region.SetTexCoord then
			local ULx, ULy, LLx, LLy, URx, URy, LRx, LRy = region:GetTexCoord()

			-- Store original tex coords and size for reset
			if not region._orig then
				region._orig = {
					tex = { ULx, ULy, LLx, LLy, URx, URy, LRx, LRy },
					height = region:GetHeight(),
					width = region:GetWidth()
				}
			end

			if horizontal then
				if fromTopOrLeft then
					-- crop from left
					local croppedX = ULx + (URx - ULx) * (1 - cropFactor)
					region:SetTexCoord(croppedX, ULy, croppedX, LLy, URx, URy, URx, LRy)
				else
					-- crop from right
					local croppedX = ULx + (URx - ULx) * cropFactor
					region:SetTexCoord(ULx, ULy, LLx, LLy, croppedX, URy, croppedX, LRy)
				end
				region:SetWidth(region._orig.width * cropFactor)
			else
				-- vertical cropping
				if fromTopOrLeft then
					-- crop from top
					local croppedY = ULy + (LRy - ULy) * (1 - cropFactor)
					region:SetTexCoord(ULx, croppedY, LLx, LLy, URx, croppedY, LRx, LRy)
				else
					-- crop from bottom
					local croppedY = ULy + (LRy - ULy) * cropFactor
					region:SetTexCoord(ULx, ULy, LLx, croppedY, URx, URy, LRx, croppedY)
				end
				region:SetHeight(region._orig.height * cropFactor)
			end
		end
	end

	if horizontal then
		-- Left/right crop
		SafeSetTexCoordAndSize(slice.TopLeftCorner, false)
		SafeSetTexCoordAndSize(slice.BottomLeftCorner, false)
		SafeSetTexCoordAndSize(slice.TopRightCorner, true)
		SafeSetTexCoordAndSize(slice.BottomRightCorner, true)
	else
		-- Top/bottom crop
		SafeSetTexCoordAndSize(slice.TopLeftCorner, false)
		SafeSetTexCoordAndSize(slice.TopRightCorner, false)
		SafeSetTexCoordAndSize(slice.BottomLeftCorner, true)
		SafeSetTexCoordAndSize(slice.BottomRightCorner, true)
	end
end

local function ResetNineSliceCorners(slice)
	local function SafeReset(region)
		if region and region._orig then
			local t = region._orig.tex
			region:SetTexCoord(unpack(t))
			region:SetHeight(region._orig.height)
			region:SetWidth(region._orig.width)
		end
	end

	SafeReset(slice.TopLeftCorner)
	SafeReset(slice.TopRightCorner)
	SafeReset(slice.BottomLeftCorner)
	SafeReset(slice.BottomRightCorner)
end

NineSlice.CropNineSliceCorners = CropNineSliceCorners
NineSlice.ResetNineSliceCorners = ResetNineSliceCorners

--#endregion

local viewportTextures = {
	["highlight"] = ASSETS_PATH .. "ThumbprintHighlight",
	["background"] = ASSETS_PATH .. "MainBG",
}
-- Function to set a frame's background to a fixed viewport-aligned texture
local function SetBackgroundAsViewport(f, bg, texture)
	local frame = f
	bg = bg or f.Bg

	if not texture then texture = ASSETS_PATH .. "MainBG" end
	if viewportTextures[texture] then
		texture = viewportTextures[texture]
	end

	bg:SetTexture(texture, true, true)
	bg:SetHorizTile(false)
	bg:SetVertTile(false)
	bg:SetAlpha(0.99)

	local lastLeft, lastTop, lastW, lastH
	local texSize = 1024

	local function UpdateBackground(self)
		--local bg = self.Bg
		local left, top = frame:GetLeft(), frame:GetTop()
		local width, height = frame:GetWidth(), frame:GetHeight()
		if not left or not top then return end

		-- Only update if something actually changed
		if left == lastLeft and top == lastTop and width == lastW and height == lastH then
			return
		end

		-- Save last values
		lastLeft, lastTop, lastW, lastH = left, top, width, height

		-- Do the thing here
		local screenW, screenH = UIParent:GetWidth(), UIParent:GetHeight()

		-- Calculate slice of texture coords
		local u1 = (left % texSize) / texSize
		local v1 = ((screenH - top) % texSize) / texSize
		local u2 = ((left + width) % texSize) / texSize
		local v2 = ((screenH - (top - height)) % texSize) / texSize

		-- Handle wraparound (if the window spans across a tile boundary)
		if u2 < u1 then u2 = u2 + 1 end
		if v2 < v1 then v2 = v2 + 1 end

		bg:SetTexCoord(u1, u2, v1, v2)
	end

	-- Poll only while visible
	frame:HookScript("OnUpdate", UpdateBackground)

	-- Force update immediately on init
	UpdateBackground()

	-- Also force add sheen effects:
	NineSlice.CreateSheenCameraEffect(f, bg)
end
NineSlice.SetBackgroundAsViewport = SetBackgroundAsViewport

-- Create Sheen Effect
local sheenHighlightTexture = ASSETS_PATH .. "ThumbprintHighlight"
local sheenMaskTexture = "Environments/Stars/Deathsky_Mask"

local TWO_PI = math.pi * 2
local HALF_PI = math.pi / 2

-- Offset the center for pitch, as CenterCamera() is pitch 15
local PITCH_CENTER_OFFSET = math.rad(15)

local function SyncHighlightToBackground(highlight, bg)
	local tex = sheenHighlightTexture
	local left, top, _, bottom, right = bg:GetTexCoord()
	highlight:SetTexture(tex, true, true)
	highlight:SetHorizTile(bg:GetHorizTile())
	highlight:SetVertTile(bg:GetVertTile())
	if left then
		highlight:SetTexCoord(left, right, top, bottom)
	end
end

-- Maps yaw [0, 2*pi) -> [-1, 1] where 0 = full left, 2*pi = full right.
local function NormalizeYawToScreen(yaw)
	yaw = yaw % TWO_PI
	return (yaw / math.pi) - 1
end

-- Maps pitch [-halfPi, halfPi] -> [-1, 1] where `offset` maps to 0 (screen center).
-- Handled as two independent linear segments above/below the offset so the
-- asymmetric range (offset isn't the midpoint) doesn't distort or discontinue.
local function NormalizePitchToScreen(pitch, offset)
	pitch = pitch or 0
	offset = offset or PITCH_CENTER_OFFSET

	local t
	if pitch >= offset then
		local range = HALF_PI - offset
		t = (range > 0) and ((pitch - offset) / range) or 0
	else
		local range = offset + HALF_PI
		t = (range > 0) and ((pitch - offset) / range) or 0
	end

	-- Clamp defensively in case pitch arrives slightly outside the expected range.
	if t > 1 then t = 1 elseif t < -1 then t = -1 end
	return t
end

local function UpdateSheen(highlight, bg, mask, screenHeight)
	local yaw, pitch = C_Epsilon.GetCameraRotation(true)
	if not yaw then return end

	SyncHighlightToBackground(highlight, bg)

	local nx = NormalizeYawToScreen(yaw)                       -- -1 left .. 1 right
	local ny = NormalizePitchToScreen(pitch, PITCH_CENTER_OFFSET) -- -1 .. 1, 0 at offset

	local maskWidth = 100 - (math.abs(ny / 2 * 100))
	mask:SetWidth(maskWidth)

	local angle = math.rad(30)
	local screenWidth = math.abs(maskWidth * math.cos(angle))
		+ math.abs(screenHeight * math.sin(angle))

	ny = ny / 4 -- reduce force
	local width, height = UIParent:GetSize()
	local offsetX = nx * ((width + screenWidth) * 0.5)
	local offsetY = ny * (height * 0.5)

	mask:ClearAllPoints()
	mask:SetPoint("CENTER", UIParent, "CENTER", offsetX, offsetY)
end

local sharedMaskTexture
local function CreateSheenCameraEffect(f, bg)
	if not C_Epsilon.GetCameraRotation then return end
	local frame = f
	bg = bg or f.Bg
	if not bg then return end

	local highlight = bg.sheenHighlight or frame:CreateTexture(nil, "BACKGROUND", nil, 2)
	bg.sheenHighlight = highlight

	SyncHighlightToBackground(highlight, bg)
	highlight:SetBlendMode("ADD")
	highlight:SetAlpha(0.6)
	highlight:SetAllPoints(bg)

	local mask = sharedMaskTexture or UIParent:CreateMaskTexture()
	mask:SetTexture(sheenMaskTexture, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")

	local screenHeight = GetScreenHeight()
	mask:SetSize(100, screenHeight)
	mask:SetRotation(-math.rad(30))
	highlight:AddMaskTexture(mask)

	if not frame._sheenCameraEffectHooked then
		frame:HookScript("OnUpdate", function()
			UpdateSheen(highlight, bg, mask, screenHeight)
		end)
		frame._sheenCameraEffectHooked = true
	end

	UpdateSheen(highlight, bg, mask, screenHeight)
	return highlight
end
NineSlice.CreateSheenCameraEffect = CreateSheenCameraEffect
