local _, Catalogue = ...

-- Retail housing's inspect control, bundled as a texture for the 9.2.7 client.
local SHEET = Catalogue.MEDIA .. "housing-decor-controls.blp"
local registered, button = false, nil
local events = CreateFrame("Frame")
local function texture(parent, left, right, top, bottom)
    local value = parent:CreateTexture(nil, "ARTWORK")
    value:SetTexture(SHEET)
    value:SetTexCoord(left / 512, right / 512, top / 128, bottom / 128)
    value:SetAllPoints(parent)
    return value
end

local function refreshChecked()
    local panel = Catalogue.Cat.Panel
    if button then button:SetChecked(panel and panel.IsOpen and panel.IsOpen() or false) end
end
Catalogue.Cat.On("CATALOGUE_OPEN_CHANGED", refreshChecked)

-- With Edit Mode, the Catalogue opens from Edit Mode and the Gizmo Dial, so it has no tray entry of
-- its own. Without Edit Mode this button stays the way in. Edit Mode registers as the editor when it
-- loads, so the choice waits for login, when every addon has loaded.
local loggedIn = false
local function editorLoaded()
    return type(Catalogue.GetEditor) == "function" and Catalogue.GetEditor() ~= nil
end
local function register()
    if registered or not loggedIn then return end
    if editorLoaded() then
        events:UnregisterEvent("ADDON_LOADED")
        return
    end
    local launcher = EpsilonLib and EpsilonLib.AddOnLauncher
    if not (launcher and type(launcher.new) == "function") and LibStub then
        local library = LibStub("EpsiLauncher-1.0", true)
        launcher = library and library.API
    end
    if not (launcher and type(launcher.new) == "function") then return end
    button = button or CreateFrame("CheckButton", "EpsilonGameobjectCatalogueTrayButton", UIParent)
    button:SetSize(32, 32)
    button.name = "Gameobject Catalogue"
    button:SetNormalTexture(texture(button, 141, 177, 85, 121))
    button:SetPushedTexture(texture(button, 287, 323, 47, 83))
    button:SetCheckedTexture(texture(button, 141, 177, 47, 83))
    button:SetHighlightTexture(texture(button, 141, 177, 47, 83), "ADD")
    button:GetHighlightTexture():SetAlpha(0.5)
    function button:UpdateHighlightSize()
        self:GetHighlightTexture():SetAllPoints(self)
    end
    button:SetScript("OnClick", function()
        Catalogue.Toggle()
        refreshChecked()
    end)
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText("Gameobject Catalogue")
        GameTooltip:AddLine("Browse objects, favorites and collections.", 1, 1, 1)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    launcher.new(button)
    refreshChecked()
    registered = true
    events:UnregisterEvent("ADDON_LOADED")
end

events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(_, _, name)
    if name == "Epsilon_Launcher" or name == "EpsilonLib" then register() end
end)
Catalogue.RegisterLoginCallback(function()
    loggedIn = true
    register()
end)
