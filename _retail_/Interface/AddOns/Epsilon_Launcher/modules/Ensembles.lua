-------------------------------------------------------------------------------
-- Initialize Variables
-------------------------------------------------------------------------------
---@class ns
local ns = select(2, ...)

local ADDON_NAME = ...
local tooltip = ns.Utils.Tooltip

local _depAddOn = "Epsilon_Ensembles"
local icon = ns.Launcher.CONSTANTS.assetsPath .. "EpsilonTrayIconEnsembles"

-------------------------------------------------------------------------------
-- Register Icon
-------------------------------------------------------------------------------

local function init()
	local depAddOnLoaded = ns.Utils.isAddOnLoaded(_depAddOn)

	if depAddOnLoaded then
		local addonVersion, addonAuthor, addonName = GetAddOnMetadata(depAddOnLoaded, "Version"), GetAddOnMetadata(depAddOnLoaded, "Author"), GetAddOnMetadata(depAddOnLoaded, "Title")

		local onClick = function()
			if EpsilonEnsembles_MainFrame:IsShown() then
				EpsilonEnsembles_MainFrame:Hide()
			else
				EpsilonEnsembles_MainFrame:Show()
			end
		end

		ns.Launcher.new(
			"Epsilon Ensembles",
			onClick,
			icon,
			{
				" ",
				"|cffFFD700Left-Click|r to toggle the Epsilon Ensembles window!",
				tooltip.createDoubleLine(" ", addonName .. " v" .. addonVersion, nil, nil, nil, 0.8, 0.8, 0.8),
				tooltip.createDoubleLine(" ", "by " .. addonAuthor, nil, nil, nil, 0.8, 0.8, 0.8),
			}
		)--:RegisterForClicks("LeftButtonUp", "RightButtonUp", "MiddleButtonUp")
	end
end

ns.Launcher.registerForInit(init)
