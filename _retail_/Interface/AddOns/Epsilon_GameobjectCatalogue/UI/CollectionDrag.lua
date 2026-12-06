local ADDON, Catalogue = ...
-- Packed images are drawn from their sprite sheet (Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = Catalogue.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
-- One local drag payload serves collections and the editor hotbar. No native placement or
-- server request occurs during a drag; a drop target explicitly accepts the immutable pick.
local Drag = {}
local targets, order, payload, ghost, source = {}, {}, nil, nil, nil
local function currentRecord(value)
    local D = Catalogue.Cat.Data
    if not (D and D.Get and value and value.recordIndex) then return false end
    local fid, did = D.Get(value.recordIndex)
    return fid == value.fileid and did == value.displayid
end
function Drag.RecordPayload(index)
    local D = Catalogue.Cat.Data
    if not (D and D.Get) then return nil end
    local fid, did, name = D.Get(index)
    if not fid or not did then return nil end
    return { kind = "catalogue-object", recordIndex = index, fileid = fid, displayid = did,
        name = name or tostring(did), generation = D.GetGeneration and D.GetGeneration() }
end
function Drag.RegisterTarget(id, frame, accept, drop, clip)
    if type(id) ~= "string" or not frame or type(drop) ~= "function" then return false end
    if not targets[id] then order[#order + 1] = id end
    targets[id] = { frame = frame, accept = accept, drop = drop, clip = clip }
    return true
end
function Drag.UnregisterTarget(id)
    targets[id] = nil
    for i = #order, 1, -1 do if order[i] == id then table.remove(order, i) end end
end
local function hovered()
    for i = #order, 1, -1 do
        local t = targets[order[i]]
        local visible = t and (not t.frame.IsVisible and t.frame:IsShown() or t.frame.IsVisible and t.frame:IsVisible())
        if visible and MouseIsOver(t.frame)
            and (not t.clip or MouseIsOver(t.clip))
            and (not t.accept or t.accept(payload, t.frame)) then return t end
    end
end
-- Drag capture can leave GetMouseFocus on the source tile. Test actual rectangles, as
-- collection targets do, once at release. Noninteractive decoration does not intercept a drop.
local function overUI()
    if type(EnumerateFrames) ~= "function" then return true end
    local frame = EnumerateFrames()
    while frame do
        if frame ~= UIParent and frame ~= WorldFrame and frame ~= ghost
            and not frame:IsForbidden() and frame:IsVisible() and frame:IsMouseEnabled()
            and MouseIsOver(frame) then return true end
        frame = EnumerateFrames(frame)
    end
    return false
end
function Drag.GetPayload() return payload end
function Drag.Cancel()
    payload, source = nil, nil
    if ghost then
        ghost.previews:Set(ghost.preview, nil)
        ghost:Hide(); ghost:EnableKeyboard(false)
    end
    Catalogue.Cat.Fire("COLLECTION_DRAG_CHANGED")
end
function Drag.Finish(targetID, fromDragStop)
    if not payload then return false end
    local value, t = payload, targetID and targets[targetID] or hovered()
    local valid = value.kind ~= "catalogue-object" or currentRecord(value)
    local x, y
    local spawn = Catalogue.Cat.Spawn
    if fromDragStop and valid and not t and not targetID and value.kind == "catalogue-object"
        and spawn and spawn.DropAtScreen and not overUI() then
        local scale = UIParent:GetEffectiveScale()
        local width, height = GetScreenWidth() * scale, GetScreenHeight() * scale
        if width and height and width > 0 and height > 0 then
            x, y = GetCursorPosition()
            x, y = x / width, 1 - y / height
        end
    end
    Drag.Cancel()
    if valid and t and (not t.accept or t.accept(value, t.frame)) then
        return t.drop(value, t.frame) ~= false
    end
    if x then return spawn.DropAtScreen(value.recordIndex, x, y, value) end
    return false
end
local function positionGhost()
    local x, y = GetCursorPosition()
    local scale = ghost:GetEffectiveScale()
    ghost:ClearAllPoints()
    if payload.kind == "catalogue-object" then
        ghost:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x / scale + 12, y / scale - 12)
    else
        ghost:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x / scale + 12, y / scale + 10)
    end
end
local backdrop = { bgFile = "Interface/Buttons/WHITE8X8", edgeFile = "Interface/Buttons/WHITE8X8", edgeSize = 1 }
local function ensureGhost()
    if ghost then return end
    ghost = CreateFrame("Frame", "EpsilonCatalogueDrag", UIParent, "BackdropTemplate")
    ghost:SetSize(180, 30); ghost:SetFrameStrata("TOOLTIP"); ghost:EnableMouse(false)
    ghost.icon = ghost:CreateTexture(nil, "ARTWORK"); ghost.icon:SetSize(20, 20); ghost.icon:SetPoint("LEFT", 5, 0)
    ghost.text = ghost:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ghost.text:SetPoint("LEFT", 30, 0); ghost.text:SetJustifyH("LEFT")
    ghost:SetScript("OnUpdate", function()
        if not payload then return end
        if payload.kind == "catalogue-object" and not currentRecord(payload) then Drag.Cancel(); return end
        if not IsMouseButtonDown("LeftButton") then Drag.Finish(); return end
        positionGhost()
    end)
    ghost.modelIcon = ghost:CreateTexture(nil, "ARTWORK")
    ghost.modelIcon:SetSize(22, 22); ghost.modelIcon:SetPoint("CENTER")
    SheetTexture(ghost.modelIcon, Catalogue.MEDIA .. "catalogue/layout-m2.tga")
    ghost.previews = Catalogue.Cat.CompactPreviews.Create(ghost)
    ghost.preview = ghost.previews:Add(ghost, ghost.modelIcon)
    ghost:SetScript("OnHide", function() if payload then Drag.Cancel() end end)
    for _, event in ipairs({"PLAYER_LEAVING_WORLD", "PLAYER_REGEN_DISABLED", "PLAYER_LOGOUT"}) do ghost:RegisterEvent(event) end
    ghost:SetScript("OnEvent", Drag.Cancel)
    ghost:SetScript("OnKeyDown", function(self, key)
        if key == "ESCAPE" then self:SetPropagateKeyboardInput(false); Drag.Cancel()
        else self:SetPropagateKeyboardInput(true) end
    end)
end
local function begin(value, frame)
    if not value then return false end
    Drag.Cancel(); payload, source = value, frame
    ensureGhost()
    local object = value.kind == "catalogue-object"
    local panel = Catalogue.Cat.Panel and Catalogue.Cat.Panel.GetFrame()
    ghost:SetScale(panel and panel:GetEffectiveScale() / UIParent:GetEffectiveScale() or 1)
    if object then
        local size = Catalogue.Cat.CompactPreviews.SIZE
        ghost:SetSize(size, size); ghost:SetBackdrop(nil)
        Catalogue.Cat.Style.Surface(ghost, "cell")
    else
        Catalogue.Cat.Style.ClearSurface(ghost)
        ghost:SetSize(180, 30); ghost:SetBackdrop(backdrop)
        ghost:SetBackdropColor(0.16, 0.11, 0.05, 0.95); ghost:SetBackdropBorderColor(1, 0.82, 0, 1)
    end
    SheetTexture(ghost.icon, Catalogue.MEDIA .. "catalogue/layout-folder.tga"); ghost.icon:SetShown(not object)
    ghost.text:SetText(value.name); ghost.text:SetShown(not object)
    -- A collection's ghost is as wide as its name.
    if not object then ghost:SetWidth(math.max(180, 35 + math.ceil(tonumber((ghost.text:GetStringWidth())) or 0))) end
    ghost.previews:Set(ghost.preview, object and value or nil)
    positionGhost()
    ghost:EnableKeyboard(true); ghost:SetPropagateKeyboardInput(true); ghost:Show()
    ghost.previews:Tick()
    if GameTooltip then GameTooltip:Hide() end
    Catalogue.Cat.Fire("COLLECTION_DRAG_CHANGED", value)
    return true
end
-- entry: the template a tile dragged from the Interactable view spawns when dropped in the
-- world (Spawn.DropAtScreen reads it from the payload). Collections and the hotbar keep only
-- the model, so they spawn the plain object.
function Drag.BeginRecord(index, frame, entry)
    local payload = Drag.RecordPayload(index)
    if payload and entry then payload.entry = entry end
    return begin(payload, frame)
end
function Drag.BeginCollection(id, frame)
    local C = Catalogue.Cat.Collections; local node = C and C.Get(id)
    if not node or (C.IsPatch and C.IsPatch(id)) then return false end
    return begin({ kind = "collection", collectionId = id, name = node.name }, frame)
end
function Drag.Zone(frame)
    local _, y = GetCursorPosition()
    local scale = frame:GetEffectiveScale()
    local top, bottom = frame:GetTop() * scale, frame:GetBottom() * scale
    local edge = math.min(6 * scale, (top - bottom) / 4)
    if y >= top - edge then return "before" end
    if y <= bottom + edge then return "after" end
    return "inside"
end
Catalogue.Cat.CollectionDrag = Drag
if Catalogue.Cat.On then Catalogue.Cat.On("PANEL_HIDDEN", Drag.Cancel) end
