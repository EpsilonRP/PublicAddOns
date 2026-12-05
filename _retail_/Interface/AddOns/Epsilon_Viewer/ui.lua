local addonName, utils = ...

local ui = {}
utils.ui = ui

local ADDON_TAG = "\124cFF4594C1[Epsilon_Viewer]\124r"

local function FindAssetsPath()
	for _, lib in ipairs({ "EpsilonLib-dev", "EpsilonLib" }) do
		if IsAddOnLoaded(lib) then
			return "Interface\\AddOns\\" .. lib .. "\\Resources\\"
		end
	end
	return "Interface\\AddOns\\" .. addonName .. "\\assets\\"
end
local ASSETS = FindAssetsPath()
ui.ASSETS = ASSETS

local nameCounter = 0
local function UniqueName(kind)
	nameCounter = nameCounter + 1
	return "EpsilonViewer" .. kind .. nameCounter
end


local ALWAYS_LAYOUT = "EpsilonAlwaysBorderFrameTemplate"
local ALWAYS_LAYOUT_NO_PORTRAIT = "EpsilonAlwaysBorderFrameTemplateNoPortrait"

local function GetAlwaysLib()
	local lib = _G.EpsilonLib
	local ns = lib and lib.Utils and lib.Utils.NineSlice
	if not ns or not ns.SetupEpsilonAlwaysTitleBar then return nil end
	if not (NineSliceUtil and NineSliceUtil.GetLayout and NineSliceUtil.GetLayout(ALWAYS_LAYOUT_NO_PORTRAIT)) then return nil end
	return ns
end

function ui.IsAlwaysAvailable()
	return GetAlwaysLib() ~= nil
end

local warnedMissingAlways = false

ui.TITLE_COLOR = { 80 / 255, 45 / 255, 169 / 255, 0.5 }

function ui.GetTitleColor()
	if not CreateColor then return nil end
	return CreateColor(unpack(ui.TITLE_COLOR))
end

local VIEWPORT_TEX_SIZE = 1024

local function GetEpsilonLibResourcesPath()
	local folder = "EpsilonLib"
	local isLoaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
	if isLoaded and not isLoaded("EpsilonLib") and isLoaded("EpsilonLib-dev") then
		folder = "EpsilonLib-dev"
	end
	return "Interface\\AddOns\\" .. folder .. "\\Resources\\"
end

local VIEWPORT_TEXTURES = { background = "MainBG", highlight = "ThumbprintHighlight" }

local function ApplyViewportBackground(frame, bg, texture, ns)
	texture = texture or "background"
	if VIEWPORT_TEXTURES[texture] then
		texture = GetEpsilonLibResourcesPath() .. VIEWPORT_TEXTURES[texture]
	end

	bg:SetTexture(texture, true, true)
	bg:SetHorizTile(false)
	bg:SetVertTile(false)
	bg:SetAlpha(0.99)

	local T = VIEWPORT_TEX_SIZE
	local lastLeft, lastTop, lastW, lastH
	local function Update()
		local left, top = bg:GetLeft(), bg:GetTop()
		if not left or not top then return end
		local w, h = bg:GetSize()
		if left == lastLeft and top == lastTop and w == lastW and h == lastH then return end
		lastLeft, lastTop, lastW, lastH = left, top, w, h

		local screenH = UIParent:GetHeight()
		local u1 = (left % T) / T
		local v1 = ((screenH - top) % T) / T
		bg:SetTexCoord(u1, u1 + w / T, v1, v1 + h / T)
	end

	frame:HookScript("OnUpdate", Update)
	frame:HookScript("OnSizeChanged", Update)
	Update()

	if ns and ns.CreateSheenCameraEffect then
		ns.CreateSheenCameraEffect(frame, bg)
	end
end

function ui.ApplyAlwaysFixes(frame, opts)
	opts = opts or {}
	if not frame or not frame.NineSlice then return false end
	if frame.epsilonAlwaysApplied then return true end

	local ns = GetAlwaysLib()
	if not ns then
		if not warnedMissingAlways then
			warnedMissingAlways = true
			print(ADDON_TAG .. " - EpsilonLib's Always framing not found, using the default Blizzard frames.")
		end
		return false
	end

	if not opts.portrait then
		if ButtonFrameTemplate_HidePortrait and frame.portrait then
			ButtonFrameTemplate_HidePortrait(frame)
		elseif frame.portrait then
			frame.portrait:Hide()
		end
		if frame.PortraitButton then frame.PortraitButton:Hide() end
	end

	NineSliceUtil.ApplyLayoutByName(frame.NineSlice, opts.portrait and ALWAYS_LAYOUT or ALWAYS_LAYOUT_NO_PORTRAIT)

	if frame.Inset and not opts.keepInset then
		frame.Inset:Hide()
	end

	local buttonBorders = opts.buttonBorders == nil and 1 or opts.buttonBorders
	if buttonBorders > 0 and ns.AddEpsilonAlwaysButtonBorders then
		ns.AddEpsilonAlwaysButtonBorders(frame.NineSlice, buttonBorders, opts.buttonWidth or 24)
	end
	if frame.CloseButton then
		frame.CloseButton:ClearAllPoints()
		frame.CloseButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 4, 9)
	end

	if frame.TitleBg then
		local title = opts.title or (frame.TitleText and frame.TitleText:GetText())
		ns.SetupEpsilonAlwaysTitleBar(frame, opts.titleColor, title, opts.dragBar ~= false)
	end
	if frame.DragBar then
		frame.DragBar:SetScript("OnMouseDown", function(_, button)
			if button ~= "LeftButton" then return end
			frame:Raise()
			ui.StartWindowDrag(frame)
		end)
		frame.DragBar:SetScript("OnMouseUp", function()
			ui.StopWindowDrag(frame)
		end)
	end

	if frame.Bg and opts.background ~= false then
		ApplyViewportBackground(frame, frame.Bg, opts.background, ns)
	end

	local sliceLevel = frame.NineSlice:GetFrameLevel()
	if frame.CloseButton then
		frame.CloseButton:SetFrameLevel(sliceLevel + 2)
	end
	if frame.DragBar then
		frame.DragBar:SetFrameLevel(sliceLevel + 1)
	end
	if frame.TitleText then
		frame.TitleText:SetDrawLayer("OVERLAY", 7)
	end

	frame.epsilonAlwaysApplied = true
	return true
end


ui.idleAlpha = 1
local IDLE_FADE_SPEED = 4

function ui.SetIdleAlpha(value)
	ui.idleAlpha = math.max(0.1, math.min(1, value or 1))
end

local function IsInside(child, frame)
	while child do
		if child == frame then return true end
		child = child:GetParent()
	end
	return false
end

local function WantsOpaque(frame)
	if frame:IsMouseOver() or frame.isSizing then return true end
	if frame.extraMouseFrames then
		for _, extra in ipairs(frame.extraMouseFrames) do
			if extra:IsShown() and extra:IsMouseOver() then return true end
		end
	end
	local focus = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
	if focus and IsInside(focus, frame) then return true end
	if DropDownList1 and DropDownList1:IsShown() and IsInside(UIDROPDOWNMENU_OPEN_MENU, frame) then return true end
	return false
end

function ui.AttachIdleFade(frame)
	frame:HookScript("OnUpdate", function(self, elapsed)
		local target = WantsOpaque(self) and 1 or ui.idleAlpha
		local alpha = self:GetAlpha()
		if math.abs(alpha - target) < 0.005 then
			if alpha ~= target then self:SetAlpha(target) end
			return
		end
		local step = elapsed * IDLE_FADE_SPEED
		if alpha < target then
			alpha = math.min(target, alpha + step)
		else
			alpha = math.max(target, alpha - step)
		end
		self:SetAlpha(alpha)
	end)
end


function ui.NormalizeAnchor(frame)
	local left, top = frame:GetLeft(), frame:GetTop()
	if not left or not top then return end
	frame:ClearAllPoints()
	frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
end

local function ScreenSizeInFrameUnits(frame)
	local ratio = UIParent:GetEffectiveScale() / frame:GetEffectiveScale()
	return UIParent:GetWidth() * ratio, UIParent:GetHeight() * ratio
end

local function DragUpdate(driver)
	local frame = driver.window
	local start = frame.dragStart
	if not start or not IsMouseButtonDown("LeftButton") then
		ui.StopWindowDrag(frame)
		return
	end
	local scale = frame:GetEffectiveScale()
	local cx, cy = GetCursorPosition()
	local left = start.left + (cx / scale - start.cx)
	local top = start.top + (cy / scale - start.cy)

	local screenW, screenH = ScreenSizeInFrameUnits(frame)
	local w, h = frame:GetSize()
	left = math.max(0, math.min(left, screenW - w))
	top = math.max(h, math.min(top, screenH))

	frame:ClearAllPoints()
	frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
end

function ui.StartWindowDrag(frame)
	if frame.isSizing or frame.dragStart then return end
	local left, top = frame:GetLeft(), frame:GetTop()
	if not left or not top then return end
	local scale = frame:GetEffectiveScale()
	local cx, cy = GetCursorPosition()
	frame.dragStart = { cx = cx / scale, cy = cy / scale, left = left, top = top }
	ui.NormalizeAnchor(frame)

	local driver = frame.dragDriver
	if not driver then
		driver = CreateFrame("Frame", nil, frame)
		driver.window = frame
		frame.dragDriver = driver
	end
	driver:SetScript("OnUpdate", DragUpdate)
end

function ui.StopWindowDrag(frame)
	if frame.dragDriver then frame.dragDriver:SetScript("OnUpdate", nil) end
	frame.dragStart = nil
end

function ui.Window(parent, width, height, title, opts)
	opts = opts or {}
	local name = UniqueName("Window")
	local frame = CreateFrame("Frame", name, parent or UIParent, "ButtonFrameTemplate")
	frame:SetSize(width, height)
	frame:SetPoint("CENTER")
	frame:SetClampedToScreen(true)
	if opts.strata then frame:SetFrameStrata(opts.strata) end

	if ButtonFrameTemplate_HidePortrait then ButtonFrameTemplate_HidePortrait(frame) end
	if ButtonFrameTemplate_HideButtonBar then ButtonFrameTemplate_HideButtonBar(frame) end

	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", ui.StartWindowDrag)
	frame:SetScript("OnDragStop", ui.StopWindowDrag)

	tinsert(UISpecialFrames, name)

	ui.AttachIdleFade(frame)

	frame.closeBtn = frame.CloseButton

	function frame:SetWindowTitle(text)
		if self.TitleText then
			self.TitleText:SetText(text)
		elseif self.SetTitle then
			self:SetTitle(text)
		end
	end

	frame:SetWindowTitle(title)

	local alwaysOpts = CopyTable(opts)
	alwaysOpts.title = title
	alwaysOpts.titleColor = alwaysOpts.titleColor or ui.GetTitleColor()
	ui.ApplyAlwaysFixes(frame, alwaysOpts)

	return frame
end


function ui.Label(parent, text, size, width, height, fontObject)
	local fs = parent:CreateFontString(nil, "OVERLAY", fontObject or "GameFontHighlight")
	fs:SetText(text or "")
	fs:SetJustifyH("LEFT")
	fs:SetJustifyV("MIDDLE")
	if size then
		local font, _, flags = fs:GetFont()
		fs:SetFont(font, size, flags)
	end
	if width then fs:SetWidth(width) end
	if height then fs:SetHeight(height) end
	return fs
end

local BUTTON_TEXT_PADDING = 6
function ui.FitButtonText(button)
	local fs = button:GetFontString()
	if not fs then return end
	fs:SetWordWrap(false)
	if fs.SetMaxLines then fs:SetMaxLines(1) end
	local function fit()
		fs:SetWidth(math.max(1, button:GetWidth() - BUTTON_TEXT_PADDING * 2))
	end
	fit()
	button:HookScript("OnSizeChanged", fit)
end

function ui.Button(parent, width, height, text)
	local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	button:SetSize(width, height)
	button:SetText(text or "")
	ui.FitButtonText(button)
	return button
end

local VIEWER_BUTTON_COORDS = { 10 / 512, 502 / 512, 1 / 128, 127 / 128 }

function ui.ViewerButton(parent, width, height, text)
	local button = CreateFrame("Button", nil, parent)
	button:SetSize(width, height)

	button:SetNormalTexture(ASSETS .. "ViewerButton1")
	button:SetPushedTexture(ASSETS .. "ViewerButton1")
	button:SetDisabledTexture(ASSETS .. "ViewerButton1")
	button:SetHighlightTexture(ASSETS .. "ViewerButton1highlight", "BLEND")

	local normal, pushed, disabled, highlight = button:GetNormalTexture(), button:GetPushedTexture(), button:GetDisabledTexture(), button:GetHighlightTexture()
	for _, tex in ipairs({ normal, pushed, disabled, highlight }) do
		tex:SetTexCoord(unpack(VIEWER_BUTTON_COORDS))
		tex:SetAllPoints()
	end
	pushed:SetVertexColor(0.75, 0.75, 0.75)
	disabled:SetDesaturated(true)
	disabled:SetVertexColor(0.6, 0.6, 0.6)

	button:SetNormalFontObject("GameFontNormalSmall")
	button:SetHighlightFontObject("GameFontHighlightSmall")
	button:SetDisabledFontObject("GameFontDisableSmall")
	button:SetPushedTextOffset(1, -1)
	button:SetText(text or "")
	ui.FitButtonText(button)

	return button
end

local SQUARE_ICON_COORDS = {
	UP     = { 0.45312500, 0.64062500, 0.01562500, 0.20312500 },
	DOWN   = { 0.45312500, 0.64062500, 0.20312500, 0.01562500 },
	LEFT   = { 0.23437500, 0.42187500, 0.01562500, 0.20312500 },
	RIGHT  = { 0.42187500, 0.23437500, 0.01562500, 0.20312500 },
	DELETE = { 0.01562500, 0.20312500, 0.01562500, 0.20312500 },
}

function ui.IconButton(parent, width, height, icon)
	local button = CreateFrame("Button", nil, parent)
	button:SetSize(width, height)
	button:SetNormalTexture("Interface\\Buttons\\UI-SquareButton-Up")
	button:SetPushedTexture("Interface\\Buttons\\UI-SquareButton-Down")
	button:SetDisabledTexture("Interface\\Buttons\\UI-SquareButton-Disabled")
	button:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")

	local tex = button:CreateTexture(nil, "OVERLAY")
	tex:SetPoint("CENTER")
	local coords = SQUARE_ICON_COORDS[icon]
	if coords then
		tex:SetTexture("Interface\\Buttons\\SquareButtonTextures")
		tex:SetTexCoord(unpack(coords))
		tex:SetSize(16, 16)
	else
		tex:SetTexture(icon)
		tex:SetSize(width * 0.55, height * 0.55)
	end
	button.icon = tex

	button:HookScript("OnMouseDown", function(self)
		if self:IsEnabled() then tex:SetPoint("CENTER", -1, -1) end
	end)
	button:HookScript("OnMouseUp", function()
		tex:SetPoint("CENTER", 0, 0)
	end)

	return button
end

function ui.PageButton(parent, direction, size)
	local button = CreateFrame("Button", nil, parent)
	button:SetSize(size or 32, size or 32)
	local base = (direction == "PREV") and "Interface\\Buttons\\UI-SpellbookIcon-PrevPage-" or "Interface\\Buttons\\UI-SpellbookIcon-NextPage-"
	button:SetNormalTexture(base .. "Up")
	button:SetPushedTexture(base .. "Down")
	button:SetDisabledTexture(base .. "Disabled")
	button:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
	return button
end

function ui.Tooltip(owner, text, anchor)
	owner.tooltipText = text
	owner:HookScript("OnEnter", function(self)
		local t = self.tooltipText
		if type(t) == "function" then t = t(self) end
		if not t or t == "" then return end
		GameTooltip:SetOwner(self, anchor or "ANCHOR_TOPRIGHT")
		GameTooltip:SetText(t, 1, 1, 1, 1, true)
		GameTooltip:Show()
	end)
	owner:HookScript("OnLeave", function(self)
		if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
	end)
end

function ui.Panel(parent, width, height)
	local frame = CreateFrame("Frame", nil, parent, "BackdropTemplate")
	frame:SetSize(width, height)
	frame:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		tile = true, tileSize = 16, edgeSize = 16,
		insets = { left = 4, right = 4, top = 4, bottom = 4 },
	})
	frame:SetBackdropColor(0.05, 0.05, 0.08, 0.95)
	frame:SetBackdropBorderColor(0.6, 0.6, 0.6, 1)
	frame:EnableMouse(true)
	return frame
end

local ENTRY_FRAME_PIECES = {
	"FrameTopLeft", "FrameTopRight", "FrameBottomLeft", "FrameBottomRight",
	"FrameTopEdge", "FrameBottomEdge", "FrameLeftEdge", "FrameRightEdge", "FrameCenter",
}

function ui.ApplyEntryFrameArt(cell)
	for prefix, file in pairs({ Frame = "ViewerModelFrame", Highlight = "ViewerModelFrameHighlight" }) do
		for _, piece in ipairs(ENTRY_FRAME_PIECES) do
			local tex = cell[prefix .. piece:gsub("^Frame", "")]
			if tex then
				local coords = { tex:GetTexCoord() }
				tex:SetTexture(ASSETS .. file)
				tex:SetTexCoord(unpack(coords))
			end
		end
	end
end

ui.HIGHLIGHT_COLOR = { 0 / 255, 235 / 255, 245 / 255, 1 }

function ui.AttachEntryHighlight(cell, ...)
	if not cell.HighlightTextures then return end


	local function Update()
		local lit = cell:IsVisible() and cell:IsMouseOver()
		cell.entryHovered = lit
		for _, tex in ipairs(cell.HighlightTextures) do
			tex:SetShown(lit)
		end
	end
	cell.UpdateEntryHighlight = Update

	cell:HookScript("OnEnter", Update)
	cell:HookScript("OnLeave", Update)
	cell:HookScript("OnHide", Update)
	for i = 1, select("#", ...) do
		local child = select(i, ...)
		if child then
			child:HookScript("OnEnter", Update)
			child:HookScript("OnLeave", Update)
		end
	end
end

function ui.AttachHoverRotation(cell, actor, speed)
	speed = speed or ui.HOVER_ROTATION_SPEED or 0.6
	local TWO_PI = math.pi * 2
	cell:HookScript("OnUpdate", function(self, elapsed)
		if not self.entryHovered then return end
		if IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton") then return end
		local a = actor or self.Actor
		if a and a.GetYaw and a.SetYaw then
			a:SetYaw(((a:GetYaw() or 0) + elapsed * speed) % TWO_PI)
		end
	end)
end


function ui.MakeResizable(frame, minW, minH, maxW, maxH, onResized)
	maxW = maxW or math.floor(UIParent:GetWidth())
	maxH = maxH or math.floor(UIParent:GetHeight())
	frame:SetResizable(true)
	if frame.SetResizeBounds then
		frame:SetResizeBounds(minW, minH, maxW, maxH)
	else
		if frame.SetMinResize then frame:SetMinResize(minW, minH) end
		if frame.SetMaxResize then frame:SetMaxResize(maxW, maxH) end
	end

	local w, h = frame:GetSize()
	local cw = math.min(math.max(w, minW), maxW)
	local ch = math.min(math.max(h, minH), maxH)
	if cw ~= w or ch ~= h then
		frame:SetSize(cw, ch)
	end

	local grip = CreateFrame("Button", nil, frame)
	grip:SetSize(16, 16)
	grip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -6, 6)
	grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
	grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
	grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
	local baseLevel = frame.NineSlice and frame.NineSlice:GetFrameLevel() or frame:GetFrameLevel()
	grip:SetFrameLevel(baseLevel + 5)

	local sizer = CreateFrame("Frame", nil, grip)
	local start
	local function stopSizing()
		if not start then return end
		sizer:SetScript("OnUpdate", nil)
		start = nil
		frame.isSizing = nil
		ui.NormalizeAnchor(frame)
		if onResized then onResized(frame) end
	end
	sizer:SetScript("OnUpdate", nil)
	local function sizeUpdate()
		if not IsMouseButtonDown("LeftButton") then
			stopSizing()
			return
		end
		local scale = frame:GetEffectiveScale()
		local cx, cy = GetCursorPosition()
		cx, cy = cx / scale, cy / scale
		local left, top = frame:GetLeft(), frame:GetTop()
		local screenW = UIParent:GetWidth() * UIParent:GetEffectiveScale() / scale
		local newW = math.min(math.max(start.w + (cx - start.cx), minW), maxW, screenW - left)
		local newH = math.min(math.max(start.h - (cy - start.cy), minH), maxH, top)
		frame:SetSize(math.max(minW, newW), math.max(minH, newH))
	end

	grip:SetScript("OnMouseDown", function(_, button)
		if button ~= "LeftButton" then return end
		ui.NormalizeAnchor(frame)
		local scale = frame:GetEffectiveScale()
		local cx, cy = GetCursorPosition()
		local w, h = frame:GetSize()
		start = { cx = cx / scale, cy = cy / scale, w = w, h = h }
		frame.isSizing = true
		sizer:SetScript("OnUpdate", sizeUpdate)
	end)
	grip:SetScript("OnMouseUp", stopSizing)
	ui.Tooltip(grip, "Drag to resize")

	frame.ResizeGrip = grip
	return grip
end


function ui.EditBox(parent, width, height, placeholder, text)
	local editBox = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	editBox:SetSize(width, height or 22)
	editBox:SetAutoFocus(false)
	editBox:SetMaxLetters(0)
	editBox:SetScript("OnEscapePressed", editBox.ClearFocus)
	editBox:SetScript("OnEnterPressed", editBox.ClearFocus)

	if placeholder then
		local ph = editBox:CreateFontString(nil, "ARTWORK", "GameFontDisable")
		ph:SetPoint("LEFT", editBox, "LEFT", 2, 0)
		ph:SetPoint("RIGHT", editBox, "RIGHT", -2, 0)
		ph:SetJustifyH("LEFT")
		ph:SetText(placeholder)
		editBox.Placeholder = ph
		editBox:HookScript("OnTextChanged", function(self)
			ph:SetShown(self:GetText() == "")
		end)
	end

	editBox:SetText(text or "")
	editBox:SetCursorPosition(0)
	return editBox
end

function ui.SearchBox(parent, width, height, placeholder)
	local name = UniqueName("SearchBox")
	local editBox = CreateFrame("EditBox", name, parent, "SearchBoxTemplate")
	editBox:SetSize(width, height or 22)
	editBox:SetAutoFocus(false)

	local h = height or 22
	local CAP_TEX = 19 / 512
	local capW = math.floor(19 * h / 32 + 0.5)
	for _, key in ipairs({ "Left", "Middle", "Right" }) do
		local tex = editBox[key] or _G[name .. key]
		if tex then tex:Hide() end
	end
	local function slice(u1, u2)
		local tex = editBox:CreateTexture(nil, "BACKGROUND")
		tex:SetTexture(ui.ASSETS .. "ViewerSearchbar")
		tex:SetTexCoord(u1, u2, 0, 1)
		return tex
	end
	local left, middle, right = slice(0, CAP_TEX), slice(CAP_TEX, 1 - CAP_TEX), slice(1 - CAP_TEX, 1)
	left:SetPoint("TOPLEFT", editBox, "TOPLEFT", -5, 0)
	left:SetPoint("BOTTOMLEFT", editBox, "BOTTOMLEFT", -5, 0)
	left:SetWidth(capW)
	right:SetPoint("TOPRIGHT", editBox, "TOPRIGHT", 0, 0)
	right:SetPoint("BOTTOMRIGHT", editBox, "BOTTOMRIGHT", 0, 0)
	right:SetWidth(capW)
	middle:SetPoint("TOPLEFT", left, "TOPRIGHT")
	middle:SetPoint("BOTTOMRIGHT", right, "BOTTOMLEFT")
	editBox.BorderLeft, editBox.BorderMiddle, editBox.BorderRight = left, middle, right
	if editBox.Instructions and placeholder then
		editBox.Instructions:SetText(placeholder)
	end
	return editBox
end


ui.DROPDOWN_INSET_X = 16
ui.DROPDOWN_OFFSET_Y = 2

function ui.Dropdown(parent, width, options, value)
	local dropdown = CreateFrame("Frame", UniqueName("Dropdown"), parent, "UIDropDownMenuTemplate")
	dropdown.options = options or {}

	UIDropDownMenu_SetWidth(dropdown, math.max(40, width - 16))
	UIDropDownMenu_JustifyText(dropdown, "LEFT")

	function dropdown:FindValueText(v)
		for _, opt in ipairs(self.options) do
			if opt.value == v then return opt.text end
		end
		return ""
	end

	function dropdown:SetValue(v, text)
		self.value = v
		UIDropDownMenu_SetText(self, text or self:FindValueText(v))
		if self.OnValueChanged then
			self.OnValueChanged(self, v, text or self:FindValueText(v))
		end
	end

	function dropdown:GetValue()
		return self.value
	end

	function dropdown:SetOptions(newOptions)
		self.options = newOptions or {}
		UIDropDownMenu_SetText(self, self:FindValueText(self.value))
	end

	local function OnSelect(_, v)
		dropdown:SetValue(v)
		CloseDropDownMenus()
	end

	UIDropDownMenu_Initialize(dropdown, function(self, level)
		for _, opt in ipairs(self.options) do
			local info = UIDropDownMenu_CreateInfo()
			info.text = opt.text
			info.arg1 = opt.value
			info.func = OnSelect
			info.checked = (opt.value == self.value)
			UIDropDownMenu_AddButton(info, level)
		end
	end)

	if value ~= nil then
		dropdown:SetValue(value)
	end

	return dropdown
end


function ui.Checkbox(parent, text, width)
	local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	cb:SetSize(26, 26)

	local label = cb.text or cb.Text
	if not label then
		label = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		label:SetPoint("LEFT", cb, "RIGHT", 2, 1)
	end
	label:SetFontObject("GameFontHighlight")
	label:SetText(text or "")
	label:SetJustifyH("LEFT")
	if width then label:SetWidth(width - 30) end
	cb.label = label

	cb:SetScript("OnClick", function(self)
		local checked = self:GetChecked() and true or false
		PlaySound(checked and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF)
		if self.OnValueChanged then
			self:OnValueChanged(checked)
		end
	end)

	return cb
end

function ui.VerticalSlider(parent, width, height, minValue, maxValue, value)
	local slider = CreateFrame("Slider", nil, parent, "BackdropTemplate")
	slider:SetOrientation("VERTICAL")
	slider:SetSize(width, height)
	slider:SetBackdrop({
		bgFile = "Interface\\Buttons\\UI-SliderBar-Background",
		edgeFile = "Interface\\Buttons\\UI-SliderBar-Border",
		tile = true, tileSize = 8, edgeSize = 8,
		insets = { left = 3, right = 3, top = 6, bottom = 6 },
	})
	slider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Vertical")
	local thumb = slider:GetThumbTexture()
	if thumb then thumb:SetSize(32, 32) end
	slider:SetMinMaxValues(minValue or 0, maxValue or 100)
	slider:SetValueStep(1)
	slider:SetObeyStepOnDrag(true)
	slider:SetValue(value or minValue or 0)
	slider:EnableMouseWheel(true)
	return slider
end

function ui.GetSliderTexts(slider)
	local name = slider:GetName()
	local text = slider.Text or (name and _G[name .. "Text"])
	local low = slider.Low or (name and _G[name .. "Low"])
	local high = slider.High or (name and _G[name .. "High"])
	return text, low, high
end


local TAB_COORDS = { 2 / 256, 255 / 256, 11 / 64, 1 }
local TAB_HEIGHT = 29
local TAB_MIN_WIDTH = 90
local TAB_SPACING = 2

local function SetTabSelected(button, selected)
	button.isSelected = selected
	button:SetNormalTexture(ASSETS .. (selected and "ViewerTabSelected" or "ViewerTabInactive"))
	local normal = button:GetNormalTexture()
	normal:SetTexCoord(unpack(TAB_COORDS))
	normal:SetAllPoints()
	button:GetHighlightTexture():SetAlpha(selected and 0 or 1)
	button:SetNormalFontObject(selected and "GameFontHighlight" or "GameFontNormal")
end

function ui.Tabs(parent, tabs)
	local holder = CreateFrame("Frame", nil, parent)
	holder:SetSize(10, TAB_HEIGHT)
	holder.tabs = {}

	local prev
	for i, def in ipairs(tabs) do
		local button = CreateFrame("Button", nil, holder)
		button:SetID(i)
		button.def = def
		button.name = def.name

		button:SetHighlightTexture(ASSETS .. "ViewerTabHighlighted", "BLEND")
		local highlight = button:GetHighlightTexture()
		highlight:SetTexCoord(unpack(TAB_COORDS))
		highlight:SetAllPoints()

		button:SetNormalFontObject("GameFontNormal")
		button:SetHighlightFontObject("GameFontHighlight")
		button:SetText(def.title)
		local fs = button:GetFontString()
		fs:ClearAllPoints()
		fs:SetPoint("CENTER", button, "CENTER", 0, -1)
		button:SetSize(math.max(TAB_MIN_WIDTH, fs:GetStringWidth() + 32), TAB_HEIGHT)
		SetTabSelected(button, false)

		if prev then
			button:SetPoint("BOTTOMLEFT", prev, "BOTTOMRIGHT", TAB_SPACING, 0)
		else
			button:SetPoint("BOTTOMLEFT", holder, "BOTTOMLEFT", 0, 0)
		end

		button:SetScript("OnClick", function(self)
			if self.isSelected then return end
			PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
			holder:SelectTab(self:GetID(), true)
		end)
		holder.tabs[i] = button
		prev = button
	end

	function holder:SelectTab(key, runCallback)
		local selected
		for i, button in ipairs(self.tabs) do
			local isThis = (i == key or button.name == key)
			SetTabSelected(button, isThis)
			if isThis then selected = button end
		end
		self.selectedTab = selected
		if runCallback and selected and selected.def.onSelect then
			selected.def.onSelect(selected)
		end
	end

	local totalW = 0
	for i, button in ipairs(holder.tabs) do
		totalW = totalW + button:GetWidth() + (i > 1 and TAB_SPACING or 0)
	end
	holder:SetWidth(math.max(10, totalW))

	if #holder.tabs > 0 then
		holder:SelectTab(1, false)
	end

	return holder
end


StaticPopupDialogs["EPSILON_VIEWER_CONFIRM"] = {
	text = "%s",
	button1 = ACCEPT,
	button2 = CANCEL,
	OnAccept = function(self, data)
		if data and data.onConfirm then data.onConfirm() end
	end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

function ui.Confirm(title, message, onConfirm, confirmText)
	StaticPopupDialogs["EPSILON_VIEWER_CONFIRM"].button1 = confirmText or ACCEPT
	local text = title
	if message and message ~= "" then
		text = title .. "\n\n" .. message
	end
	StaticPopup_Show("EPSILON_VIEWER_CONFIRM", text, nil, { onConfirm = onConfirm })
end

