-------------------------------------------------------------------------------
-- Initialize Variables
-------------------------------------------------------------------------------
---@class ns
local ns = select(2, ...)

local ADDON_NAME = ...
local tooltip = ns.Utils.Tooltip

local _depAddOn = "Epsilon_Viewer"
local icon = ns.Launcher.CONSTANTS.assetsPath .. "EpsilonTrayIconViewer"

-------------------------------------------------------------------------------
-- Register Icon
-------------------------------------------------------------------------------

local function init()

	local depAddOnLoaded = ns.Utils.isAddOnLoaded(_depAddOn)

	if depAddOnLoaded then

		local addonVersion, addonAuthor, addonName = GetAddOnMetadata(depAddOnLoaded, "Version"), GetAddOnMetadata(depAddOnLoaded, "Author"), GetAddOnMetadata(depAddOnLoaded, "Title")

		local hasOldViewer = SlashCmdList["EPSVOLD"] ~= nil
		local onClick = function(self, button)
			if button == "RightButton" then
				if SlashCmdList["EPSVOLD"] then SlashCmdList["EPSVOLD"]("") end
			else
				SlashCmdList["EPSV"]("")
			end
		end

		local tooltipLines = {
			" ",
			"|cffFFD700Left-Click|r to open the Epsilon Viewer!",
		}
		if hasOldViewer then
			tinsert(tooltipLines, "|cffFFD700Right-Click|r to open the old Epsilon Viewer!")
		end
		tinsert(tooltipLines, tooltip.createDoubleLine(" ", addonName.." v"..addonVersion, nil, nil, nil, 0.8, 0.8, 0.8))
		tinsert(tooltipLines, tooltip.createDoubleLine(" ", "by "..addonAuthor, nil, nil, nil, 0.8, 0.8, 0.8))

		ns.Launcher.new(
			"Epsilon Viewer",
			onClick,
			icon,
			tooltipLines
		):RegisterForClicks("LeftButtonUp", "RightButtonUp")
	end
end

ns.Launcher.registerForInit(init)
