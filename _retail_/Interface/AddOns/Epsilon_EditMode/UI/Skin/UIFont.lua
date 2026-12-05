local ADDON, EditMode = ...
-- Friz, the WC3 Friz and the Inspector face have no Cyrillic, so a name typed in Russian drew as
-- boxes. These faces go through the font families in UIFonts.xml and the catalogue's Fonts.xml,
-- which keep the face for Latin and use the client's fonts for other alphabets. Fonts\ARIALN.TTF
-- has its own Cyrillic and stays a plain SetFont.
local UIFont = {}
EditMode.UIFont = UIFont
local MEDIA = EditMode.MEDIA or ("Interface/AddOns/" .. ADDON .. "/media/")
UIFont.FRIZ, UIFont.WC3 = "Fonts\\FRIZQT__.TTF", MEDIA .. "wc3/FRIZQT__.TTF"
UIFont.INSPECTOR = MEDIA .. "layouts/inspector-font.ttf"
local FAMILY = { [UIFont.FRIZ] = "EpsilonUIFontFriz", [UIFont.WC3] = "EpsilonUIFontWC3",
    [UIFont.INSPECTOR] = "EpsilonUIFontInspector" }

-- SetFont for labels and edit boxes. SetFontObject also takes the object's color, shadow and
-- justification, which SetFont leaves alone, so those are put back. A size or flag without a
-- family keeps SetFont, as does a renamed addon whose folder differs from the XML font paths.
function UIFont.Set(label, path, size, flags)
    local prefix = ADDON == "Epsilon_EditMode" and FAMILY[path]
    local tenths = prefix and (flags == nil or flags == "") and size * 10
    local key = tenths and math.floor(tenths + .5)
    local family = key and math.abs(tenths - key) < 1e-6 and _G[prefix .. key]
    if not family then return label:SetFont(path, size, flags or "") end
    local r, g, b, a = label:GetTextColor()
    local sr, sg, sb, sa = label:GetShadowColor()
    local sx, sy = label:GetShadowOffset()
    local justifyH, justifyV = label:GetJustifyH(), label:GetJustifyV()
    label:SetFontObject(family)
    label:SetTextColor(r, g, b, a); label:SetShadowColor(sr, sg, sb, sa); label:SetShadowOffset(sx, sy)
    label:SetJustifyH(justifyH); label:SetJustifyV(justifyV)
end
