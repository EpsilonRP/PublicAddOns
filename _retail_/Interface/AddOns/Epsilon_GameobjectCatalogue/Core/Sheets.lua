local _, Catalogue = ...
-- Sprite sheets: many small images packed into one file, so the addons ship far fewer files.
-- Code still names each image by its own path. Sheets.Texture draws a packed image from its
-- sheet (texture coordinates cut it out); any other path is set as before. The sheets and their
-- members are generated (Data/SheetIndex.lua here, Edit Mode registers its own) by
-- tools/build_addon_sheets.py.
local Sheets = { members = {} }
Catalogue.Sheets = Sheets

-- A path's lookup key: forward slashes, lower case, no extension.
local function key(path)
    if type(path) ~= "string" then return nil end
    return (path:gsub("\\", "/"):lower():gsub("%.[^./]+$", ""))
end

-- base: the addon's media folder path; sheet: { file, width, height, members = { [path in media] = { x, y, w, h } } }.
function Sheets.Register(base, sheet)
    for path, r in pairs(sheet.members) do
        Sheets.members[key(base .. path)] = { sheet.file, sheet.width, sheet.height, r[1], r[2], r[3], r[4] }
    end
end
function Sheets.Find(path)
    local k = key(path)
    return k and Sheets.members[k] or nil
end

-- Texture coordinates within an image (0 to 1) to coordinates on its sheet.
local function u(m, value) return (m[4] + value * m[6]) / m[2] end
local function v(m, value) return (m[5] + value * m[7]) / m[3] end
local function cut(texture, m, left, right, top, bottom)
    texture:SetTexCoord(u(m, left), u(m, right), v(m, top), v(m, bottom))
end

-- texture:SetTexture(path, ...) for a path that may be packed on a sheet.
function Sheets.Texture(texture, path, ...)
    local m = Sheets.Find(path)
    if m then
        texture.sheetMember = m
        local ok = texture:SetTexture(m[1])
        cut(texture, m, 0, 1, 0, 1)
        return ok
    end
    local was = texture.sheetMember
    texture.sheetMember = nil
    local ok = texture:SetTexture(path, ...)
    if was then texture:SetTexCoord(0, 1, 0, 1) end
    return ok
end
-- texture:SetTexCoord(...) in the image's own coordinates (4 or 8 values).
function Sheets.TexCoord(texture, ...)
    local m = texture.sheetMember
    if not m then return texture:SetTexCoord(...) end
    if select("#", ...) == 4 then return cut(texture, m, ...) end
    local a, b, c, d, e, f, g, h = ...
    return texture:SetTexCoord(u(m, a), v(m, b), u(m, c), v(m, d), u(m, e), v(m, f), u(m, g), v(m, h))
end
-- texture:GetTexCoord() in the image's own coordinates (8 values).
function Sheets.GetTexCoord(texture)
    local m = texture.sheetMember
    if not m then return texture:GetTexCoord() end
    local a, b, c, d, e, f, g, h = texture:GetTexCoord()
    local function iu(value) return (value * m[2] - m[4]) / m[6] end
    local function iv(value) return (value * m[3] - m[5]) / m[7] end
    return iu(a), iv(b), iu(c), iv(d), iu(e), iv(f), iu(g), iv(h)
end
-- texture:SetTexture(path) keeping the part of the image it shows (for art that swaps between
-- images of the same layout, such as a field's focused face).
function Sheets.Swap(texture, path)
    local a, b, c, d, e, f, g, h = Sheets.GetTexCoord(texture)
    Sheets.Texture(texture, path)
    return Sheets.TexCoord(texture, a, b, c, d, e, f, g, h)
end
-- button:Set<kind>Texture(path[, blend]) for kind Normal, Pushed, Highlight, Checked or Disabled.
function Sheets.Button(button, kind, path, blend)
    local m = Sheets.Find(path)
    if blend ~= nil then button["Set" .. kind .. "Texture"](button, m and m[1] or path, blend)
    else button["Set" .. kind .. "Texture"](button, m and m[1] or path) end
    local texture = button["Get" .. kind .. "Texture"](button)
    if not texture then return end
    if m then
        texture.sheetMember = m
        cut(texture, m, 0, 1, 0, 1)
    elseif texture.sheetMember then
        texture.sheetMember = nil
        texture:SetTexCoord(0, 1, 0, 1)
    end
end
-- A |T...|t chat and font string escape for a path that may be packed on a sheet.
function Sheets.Escape(path, height, width, x, y)
    local m = Sheets.Find(path)
    if not m then
        return ("|T%s:%d:%d:%d:%d|t"):format(path, height or 0, width or 0, x or 0, y or 0)
    end
    return ("|T%s:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d|t"):format(m[1], height or 0, width or 0, x or 0, y or 0,
        m[2], m[3], m[4], m[4] + m[6], m[5], m[5] + m[7])
end
