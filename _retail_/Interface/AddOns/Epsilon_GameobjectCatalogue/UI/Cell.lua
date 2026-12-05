local ADDON, EditMode = ...
-- Packed images are drawn from their sprite sheet (Core/Sheets.lua); the rest from their own files.
local function SheetTexture(texture, file, ...) local s = EditMode.Sheets; if s then return s.Texture(texture, file, ...) end return texture:SetTexture(file, ...) end
-- Catalogue cell: the 97x97 pooled tile the grid stamps records into.
--
-- Two render paths per cell, chosen by ONE predicate (WantsIcon, below):
--   scene path -- a pooled ModelScene showing the model, or
--   icon  path -- a static icon + name text.
-- WmoScene fits native WMO bounds/poses using the earlier Edit Mode perspective fit.
-- The stock-loader predicate is a crash gate. SetModelByFileID on a WMO (or a known-bad M2) is a
-- NATIVE crash, not a Lua error, so every clause that can identify one has to be checked
-- before the model call: the FileDataID type index, the unstable-model blacklist, the
-- classification override and the record's own earlier failures. A typeless record (its name,
-- listfile and patch data prove neither WMO nor M2) keeps the icon until the DLL has read its
-- file: a byte-verified family from AssetFamily is proof too, and its answer refreshes the grid.
-- Previews are not a user switch; every eligible record shows one.
--
-- Everything that touches the model API runs inside pcall: SetRecord is invoked from the
-- ScrollBox row initializer, where an uncaught error aborts the layout pass for the WHOLE
-- grid, not just the one cell that failed.
--
-- P5 (favourites badge): Interface\Common\FavoritesIcon is probed once, when the first cell is
-- created, the same way Categories/Filters probe their arrows -- SetTexture inside pcall, then
-- GetTexture -- and a failed probe switches every badge to the gold star FontString. A client
-- that DRAWS the missing-texture green square without failing the probe cannot be detected
-- from Lua, so `EditMode.db.catalogue.favGlyph = true` forces the glyph by hand.

local Cell = {}
local WmoScene = EditMode.Cat and EditMode.Cat.WmoScene
local FrozenTiles = EditMode.Cat and EditMode.Cat.FrozenTiles
local IsWmoRecord

-- Geometry (DESIGN 3.6 / spec rows 26-30) ---------------------------------------------------
local SIZE       = 97
local INSET      = 5      -- icon area is 87x87 inside the cell
local SCENE_SIZE, WATER_SCENE_SIZE = 80, 92
-- The navy preview well is slightly see-through, so the window shows faintly behind previews.
-- Its art is drawn twice (the cell surface and the octagon-masked fill); each layer's alpha
-- composes to WELL_OPACITY. Tiles, Planes and Watertiles still cover the well with their
-- material: the texture swatch or the sheet seen face-on, and water seen from above.
local WELL_OPACITY = .8
local WELL_LAYER_ALPHA = 1 - math.sqrt(1 - WELL_OPACITY)
-- The window behind the well is see-through as well, so about 5% of whatever is behind the
-- Catalogue (the world, Edit Mode's world overlays) showed through every tile, and a frozen
-- WMO tile kept a faint copy of what was behind it when it was copied. An opaque backing in
-- the window's own colour (its body art at its tint and alpha over a dark world) sits under
-- the well instead, so the window still shows faintly and nothing behind it does.
local WELL_BACKING = { .07, .07, .10 }
local ROW_PITCH  = 107    -- extent 97 + spacing 10; SceneCap divides the viewport by this
local DEF_COLS   = 5      -- fallbacks for SceneCap before Grid.Init has run
local DEF_VIEWPT = 540
local FIXED_ZOOM = 8      -- camera distance used when the bounding box is nil/degenerate

Cell.SIZE = SIZE

local media
local function Media()
    if not media then media = (EditMode.MEDIA or "Interface/AddOns/Epsilon_GameobjectCatalogue/media/") .. "catalogue/" end
    return media
end

local function DB()
    return EditMode.db and EditMode.db.catalogue or nil
end

local function QuickCollectionAssignEnabled()
    if EditMode.GetOption then return EditMode.GetOption("catalogueQuickCollectionAssign") == true end
    local options = EditMode.db and EditMode.db.options
    return options and options.catalogueQuickCollectionAssign == true
end

-- Folder cells show a recursive file count; BreakUpLargeNumbers is probed rather than assumed
-- (a 40k-file branch reads as noise without the separators, but it is not worth an error).
local function FmtCount(n)
    n = tonumber(n) or 0
    if BreakUpLargeNumbers then
        local ok, s = pcall(BreakUpLargeNumbers, n)
        if ok and type(s) == "string" then return s end
    end
    return tostring(n)
end

local function Stem(name)
    name = tostring(name or "")
    name = name:gsub("%[.-%]", ""):gsub("[%s%c]+$", "")   -- Epsilon names carry [tags]/junk
    name = name:match("([^\\/]+)$") or name
    return (name:gsub("%.%w+$", ""):gsub("^[%s%c]+", ""):gsub("[%s%c]+$", ""))
end
-- A model's shown name is its stem in lower case, as the object list writes file names, so
-- Epsilon's own mixed-case names ("EPS_RockArch_...") read like the rest. Folders keep theirs.
local function ShownName(name)
    return (Stem(name):lower())
end
Cell.ShortName = ShownName

-- GODI records use negative display IDs, but Epsilon validates gameobject_entry hyperlink data
-- as uint32 and silently drops the whole chat message when it sees the minus sign. Carry the
-- signed value in its exact uint32 representation instead; our chat-link handler below decodes
-- that reserved high range before GLink can mistake it for a real template entry.
local U32, SIGN_BIT = 4294967296, 2147483648

local function GameObjectChatLink(cell)
    local entry = tonumber(cell and cell.displayid)
    if not entry or entry == 0 then return nil end
    local payload = entry < 0 and (U32 + entry) or entry
    if payload < 0 or payload >= U32 or payload ~= math.floor(payload) then return nil end

    local name = tostring(cell.name or "")
    name = name:gsub("%[.-%]%s*", "")
    name = name:gsub("[\r\n]+", " "):gsub("[%c]+", " "):gsub("|", "")
    name = name:match("([^\\/]+)$") or name
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    -- A Catalogue display reads as the Catalogue shows it; a template keeps the server's name.
    if entry < 0 then name = name:lower() end
    if name == "" then name = "GameObject" end

    -- A player reads the ID to type it: `.gob spawn -175599` picks that display, while 175599 is
    -- a different template entry. So a display ID keeps its sign, which is its only separator.
    return ("|cff00CCFF|Hgameobject_entry:%s|h[%s%s%s]|h|r")
        :format(tostring(payload), name, entry < 0 and " " or " - ", tostring(entry))
end
Cell.GameObjectChatLink = GameObjectChatLink

local function CatalogueDisplayIDFromLink(link)
    if type(link) ~= "string" then return nil end
    local payload = tonumber(link:match("^gameobject_entry:(%d+)$"))
    if not payload or payload < SIGN_BIT or payload >= U32 then return nil end
    return payload - U32
end

-- The server treats gameobject_entry hyperlinks as template IDs. Only a signed
-- numeric spawn operand selects by display ID; keep encoded links intact in chat.
local function NormalizeSpawnLinkCommand(text, chat)
    if type(text) ~= "string" then return text end
    local command, marker = text, ""
    if chat then
        if not text:match("^[.!][^.!]") then return text end
        marker, command = text:sub(1, 1), text:sub(2)
    end
    local header, family, verb, operand = command:match("^(%s*(%S+)%s+(%S+)%s+)(.*)$")
    if not family then return text end
    family, verb = family:lower(), verb:lower()
    if #family < 3 or ("gobject"):sub(1, #family) ~= family
        or #verb < 2 or ("spawn"):sub(1, #verb) ~= verb then return text end
    operand = operand:gsub("^|c%x%x%x%x%x%x%x%x", "")
    local link, suffix = operand:match("^|H(gameobject_entry:%d+)|h%[[^|]*%]|h(.*)$")
    local displayID = CatalogueDisplayIDFromLink(link)
    if not displayID then return text end
    suffix = suffix:gsub("^|r", "")
    -- The server reads text straight after a link, such as a second Shift-clicked link, as the next
    -- argument. Keep it as one: left alone, the encoded link is read as a template entry.
    if suffix ~= "" and not suffix:match("^%s") then suffix = " " .. suffix end
    return marker .. header .. tostring(displayID) .. suffix
end
EditMode.Cat.NormalizeSpawnLinkCommand = NormalizeSpawnLinkCommand

local function InstallCatalogueCommandLinks()
    if EditMode.catalogueCommandLinksInstalled then return end
    EditMode.catalogueCommandLinksInstalled = true
    -- A `.gobject spawn` command carrying a catalogue link becomes the plain display ID the
    -- server expects. Every other message passes through untouched.
    local sendChatMessage = SendChatMessage
    if type(sendChatMessage) == "function" then
        local function SendChatMessageWithCatalogueSpawnLinks(text, ...)
            return sendChatMessage(NormalizeSpawnLinkCommand(text, true), ...)
        end
        SendChatMessage = SendChatMessageWithCatalogueSpawnLinks
    end
    local function convertEpsilonLibCatalogueSpawnLinks(original)
        return function(prefix, payload, channel, ...)
            if prefix == "Command" and channel == "GUILD" and type(payload) == "string" then
                local header, command = payload:match("^(i[%w][%w][%w][%w])(.*)$")
                if header then payload = header .. NormalizeSpawnLinkCommand(command) end
            end
            return original(prefix, payload, channel, ...)
        end
    end
    if C_ChatInfo and type(C_ChatInfo.SendAddonMessage) == "function" then
        C_ChatInfo.SendAddonMessage = convertEpsilonLibCatalogueSpawnLinks(C_ChatInfo.SendAddonMessage)
    end
    if type(SendAddonMessage) == "function" then
        SendAddonMessage = convertEpsilonLibCatalogueSpawnLinks(SendAddonMessage)
    end
end

local IsChatLinkClick
local function InstallCatalogueChatLinkHandler()
    if EditMode.catalogueChatLinkHandlerInstalled then return end
    if type(ChatFrame_OnHyperlinkShow) ~= "function" then return end

    local original = ChatFrame_OnHyperlinkShow
    ChatFrame_OnHyperlinkShow = function(frame, link, text, button, ...)
        if button == "LeftButton" and not IsChatLinkClick() then
            if EditMode.HandleDeleteUndoLink and EditMode.HandleDeleteUndoLink(link) then return end

            local C = EditMode.Cat and EditMode.Cat.Collections
            if C and C.HandleUndoLink and C.HandleUndoLink(link) then return end

            local A = EditMode.Cat and EditMode.Cat.Assignments
            if A and A.HandleUndoLink and A.HandleUndoLink(link) then return end

            local displayID = CatalogueDisplayIDFromLink(link)
            if displayID then
                local spawn = EditMode.Cat and EditMode.Cat.Spawn
                if spawn and type(spawn.RequestDisplayID) == "function" then
                    spawn.RequestDisplayID(displayID)
                end
                return
            end
        end
        return original(frame, link, text, button, ...)
    end
    EditMode.catalogueChatLinkHandlerInstalled = true
end

local function InsertGameObjectChatLink(cell)
    local link = GameObjectChatLink(cell)
    if not link then return false end

    -- Only link into an edit box the player has already opened. This matches ordinary
    -- shift-linking: holding Shift for another addon must not open chat or steal the click.
    if type(ChatEdit_GetActiveWindow) == "function" and ChatEdit_GetActiveWindow() then
        if type(ChatEdit_InsertLink) == "function" then
            return ChatEdit_InsertLink(link) and true or false
        end
    end
    return false
end

-- The link for an object known by its model, or nil and the reason there is none. A model can have
-- several rows; the server-facing display ID names the row a click on the link spawns.
function Cell.ChatLinkForFile(fileid)
    local Data = EditMode.Cat and EditMode.Cat.Data
    if not (Data and Data.IsReady and Data.IsReady()) then return nil, "The Catalogue is still loading." end
    local index = Data.GetIndexByFileID(fileid)
    local displayid = index and Data.GetSpawnDisplayID(index)
    -- A positive ID would name a template, not this display.
    if not displayid or displayid >= 0 then return nil, "This object isn't in the Catalogue." end
    local _, _, name = Data.Get(index)
    local link = GameObjectChatLink({ displayid = displayid, name = name })
    if not link then return nil, "This object isn't in the Catalogue." end
    return link
end

-- A menu choice asks for the link outright, so unlike Shift-click it opens chat when none is open.
-- Its plain click took the keyboard from a box holding a draft (UIParent's mouse-down rule), though
-- the box stays active; hand the keyboard back so Enter sends the message rather than reopening chat.
function Cell.InsertChatLink(link)
    if not link then return false end
    if ChatEdit_InsertLink(link) then
        local box = ChatEdit_GetActiveWindow()
        if box then ChatEdit_ActivateChat(box) end
        return true
    end
    ChatFrame_OpenChat(link)
    return true
end

IsChatLinkClick = function()
    return (type(IsModifiedClick) == "function" and IsModifiedClick("CHATLINK"))
        or (type(IsShiftKeyDown) == "function" and IsShiftKeyDown())
end

-- PLAYER_LOGIN runs after every addon has installed its file-load hooks, making this wrapper
-- outermost even when GLink is enabled. Modified clicks still fall through to normal chat-link
-- insertion; only an ordinary left-click consumes a catalogue display link.
if type(EditMode.RegisterLoginCallback) == "function" then
    EditMode.RegisterLoginCallback(InstallCatalogueChatLinkHandler)
    EditMode.RegisterLoginCallback(InstallCatalogueCommandLinks)
end

-- ========================================================================================
-- ModelScene pool
--   Scenes are the expensive resource, so they are pooled independently of the cells and
--   handed out only while a cell is on screen. SetModelByFileID happens on acquire and
--   nowhere else -- never on reflow, never while pooled.
-- ========================================================================================
local scenePool, sceneLive = {}, 0
local badFileids = {}          -- session-local: unsafe assets or permanent scene failures
local sceneHolder              -- hidden parent for pooled scenes
local allCells = {}            -- every cell ever created (small; used for release-all)

-- Model-load throttle (crash hardening, v0.3.1). Firing SetModelByFileID for every visible
-- cell in one frame means ~40 concurrent async model streams of ARBITRARY files from a 170k
-- corpus -- and a native fault inside the streamer is unpcallable and kills the client
-- (observed: deterministic ERROR #132 on panel open). Scenes are therefore created AND
-- loaded through a queue: at most INFLIGHT_MAX streams at once, paced by a ticker, so
-- models pop in progressively and a poisonous file is identifiable by which cell was
-- filling when the client died.
local INFLIGHT_MAX, LOAD_TIMEOUT, PUMP_PERIOD = 12, 2.5, 0.1
-- Admit a second batch while the first is still streaming, without creating
-- every cached scene in a single UI tick when callbacks finish synchronously.
local STARTS_PER_PUMP = 6
-- WMO previews come in more slowly than M2s. The client parses a WMO's groups on the main
-- thread and hands their buffers and textures to the GPU together, so a page that started a
-- dozen at once read 200+ MiB in one frame, and on DirectX 11 such a frame is followed by a
-- 300-500 ms freeze. At most
-- WMO_STARTS_PER_PUMP WMOs start per pump and WMO_INFLIGHT_MAX load at once; the runtime's
-- own load pacing spreads what they finish across frames. A slow one (downloading, timing
-- out) gives its place back after WMO_PACE_TIMEOUT seconds so it cannot hold up the page.
local WMO_INFLIGHT_MAX, WMO_STARTS_PER_PUMP, WMO_PACE_TIMEOUT = 6, 2, 4
-- A WMO that times out, or finds the runtime full, starts again by itself this many times,
-- WMO_RETRY_DELAY seconds later. Only then does its tile say "Unavailable".
local WMO_RETRIES, WMO_RETRY_DELAY = 2, 5
local loadQueue, activeLoads, inflight = {}, {}, 0
local wmoPaced, wmoInflight = {}, 0
local loadTicker

-- What a tile's tooltip says when its WMO preview failed (kind: WmoScene's failure kinds). The
-- native reason stays on the cell as egModelSceneError.
local function PreviewFailureText(reason, retryable, kind)
    if kind == "runtime" or kind == "lifetime" then return "Previews stopped working. Restart the game." end
    if kind == "sdk" then return reason end
    if kind == "unavailable" or kind == "busy" or kind == "capacity" then
        return "Preview unavailable. Scroll away and back to retry."
    end
    if retryable then return "Preview took too long. Scroll away and back to retry." end
    return "No preview for this model."
end

local function ClearWmoPace(actor)
    if actor and wmoPaced[actor] then
        wmoPaced[actor] = nil
        wmoInflight = wmoInflight - 1
        if wmoInflight < 0 then wmoInflight = 0 end
    end
end

-- Single point of load-slot accounting. MUST be called whenever a mid-stream scene leaves
-- its cell (release/recycle): ClearModel cancels the stream, so no callback will ever fire
-- for it, and a leaked slot permanently reduces pump capacity.
local function ClearLoadSlot(actor)
    ClearWmoPace(actor)
    if actor and activeLoads[actor] then
        activeLoads[actor] = nil
        inflight = inflight - 1
        if inflight < 0 then inflight = 0 end
    end
end

-- Worst case of instantiated cells: the linear view keeps the recycled rows above and below
-- the viewport alive while scrolling, so a flat cap makes on-screen cells randomly fall to
-- the icon path depending on scroll direction.
function Cell.SceneCap()
    local G = EditMode.Cat and EditMode.Cat.Grid
    local cols = (G and G.GetCols and G.GetCols()) or DEF_COLS
    local vh   = (G and G.GetViewportHeight and G.GetViewportHeight()) or DEF_VIEWPT
    if not cols or cols < 1 then cols = DEF_COLS end
    if not vh or vh < ROW_PITCH then vh = DEF_VIEWPT end
    local pitch = ROW_PITCH
    if G and G.GetRowMetrics then local extent, gap = G.GetRowMetrics(); pitch = extent + gap
    elseif EditMode.Cat.SidePanel then pitch = 114 end
    -- Recent picks share this pool but do not occupy virtualized grid rows.
    -- Reserve their actual visible bindings instead of letting them steal the
    -- last grid row's slots, especially after a resize narrows the grid budget.
    local recent = 0
    for i = 1, #allCells do
        local cell = allCells[i]
        if cell.egCompact and cell.recordIdx and cell:IsVisible() then recent = recent + 1 end
    end
    return cols * (math.ceil(vh / pitch) + 2) + recent
end

local function finite(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- Auto-framing. Fits the camera to the model's own bounding box so no per-model tuning is
-- ever needed; a nil or degenerate box (some M2s return garbage) falls back to a fixed zoom
-- instead of erroring inside the loaded callback.
-- Building Tiles get a MATERIAL view instead of the 3/4 model view (user request): the models
-- are flat sheets, so the camera looks straight down at the surface, zoomed so the sheet
-- fills the square scene -- the preview reads as the texture itself. There is no Lua API to
-- extract a model's texture file, so face-on framing IS the texture preview.
local FLAT_PITCH = math.rad(88)   -- ~overhead; a hair off 90 avoids gimbal ambiguity
-- The resolved category alone chooses the framing policy. Personal and folder
-- assignments must affect arbitrary M2s and WMOs just like the built-in records.
local function PreviewProfile(idx)
    local D = EditMode.Cat and EditMode.Cat.Data
    if not (idx and D and D.GetClass) then return "model" end
    local cat, sub = D.GetClass(idx)
    if cat == "water" then return "water" end
    if cat == "tile" or cat == "plane" then return "material" end
    return "model"
end

-- Epsilon's generated building tiles and planes embed their SOURCE TEXTURE's FileDataID in
-- the model filename ("buildingplane_ograid_engine_alpha_877758.m2" -> texture 877758).
-- Those records skip 3D entirely: the cell displays the BLP itself via SetTexture(fdid).
-- Return the taxonomy subtype too because tiles deliberately preview as opaque materials,
-- while planes preserve the source texture's alpha. Require the 6+ digits used by real embedded
-- FileDataIDs: stock tile names also end in resolution markers such as "_1024.m2", and treating
-- those as texture IDs produces WoW's green missing-texture placeholder. The category is still
-- returned when there is no embedded ID so those tiles use the face-on ModelScene path and receive
-- the same octagonal presentation as direct-texture tiles.
local function TileTextureInfo(idx)
    local D = EditMode.Cat and EditMode.Cat.Data
    if not (D and idx and D.GetClass and D.GetSearchName) then return nil end
    local cat, sub = D.GetClass(idx)
    if cat ~= "tile" and cat ~= "plane" then return nil end
    local sn = D.GetSearchName(idx)
    local fdid = sn and sn:match("_(%d%d%d%d%d%d+)%.m2$")
    return fdid and tonumber(fdid) or nil, cat
end

-- Epsilon's original building tiles (names without an embedded texture ID, such as
-- "buildingtile_6hu_garrison_shutters.m2") are 4 x 4 x 0.25 slabs whose top and bottom faces
-- share one planar UV map with V running toward +X. The overhead material camera has +X at the
-- top of the frame, so the top face showed the texture flipped top to bottom (curtains hung
-- upward). The underside shows the same map the right way round, so these sheets are turned
-- over for the preview and read like the BLP swatches of the generated tiles. A
-- scan of all 10,324 such models found this one layout; generated tiles (embedded ID, V toward
-- -X) never reach the 3D path, and other models assigned to Tiles keep the plain top view.
local function IsLegacyBuildingTile(idx)
    local D = EditMode.Cat and EditMode.Cat.Data
    if not (D and idx and D.GetSearchName) or IsWmoRecord(idx) then return false end
    local sn = D.GetSearchName(idx)
    sn = type(sn) == "string" and sn:lower() or ""
    return sn:find("buildingtile", 1, true) ~= nil and sn:match("%.m2$") ~= nil
        and sn:match("_%d%d%d%d%d%d+%.m2$") == nil
end

-- Projector (decal) models draw only onto the surfaces under them, so a ModelScene preview
-- stays empty. Catalogue/ProjectorIndex.lua (tools/gen_projector_index.py) lists them by
-- model FileDataID with the texture each previews as (0 keeps the 3D preview: particles,
-- ribbons or layered materials still show there), how that texture blends, and for atlas or
-- non-square decals the shape { left, right, top, bottom, width / height } they cover.
local PROJECTOR_BLEND = { o = "DISABLE", a = "ADD", b = "BLEND" }
local function ProjectorInfo(fileid)
    local P = EditMode.Cat and EditMode.Cat.ProjectorIndex
    local models = P and P.models
    if type(models) ~= "table" or type(fileid) ~= "number" then return nil end
    local lo, hi = 1, #models
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local value = models[mid]
        if value == fileid then
            local texture = P.textures and P.textures[mid]
            local code = type(P.blends) == "string" and P.blends:sub(mid, mid) or ""
            if type(texture) == "number" and texture > 0 and PROJECTOR_BLEND[code] then
                local shape = P.shapes and P.shapes[mid]
                return true, texture, PROJECTOR_BLEND[code], type(shape) == "table" and shape or nil
            end
            return true
        elseif value < fileid then lo = mid + 1 else hi = mid - 1 end
    end
    return nil
end

-- Show a projector shape on a texture: crop to its rectangle and, inside a square of
-- `extent`, keep its proportions centred on `anchor`. Without a shape the caller's own
-- anchors stay.
function Cell.ApplyProjectorShape(texture, shape, anchor, extent)
    if not shape then return end
    texture:SetTexCoord(shape[1] or 0, shape[2] or 1, shape[3] or 0, shape[4] or 1)
    local aspect = tonumber(shape[5]) or 1
    if aspect > 0 and aspect ~= 1 then
        texture:ClearAllPoints()
        texture:SetPoint("CENTER", anchor, "CENTER", 0, 0)
        if aspect > 1 then texture:SetSize(extent, extent / aspect)
        else texture:SetSize(extent * aspect, extent) end
    end
end

local function RecordProjector(idx)
    local D = EditMode.Cat and EditMode.Cat.Data
    if not (D and D.Get and idx) or IsWmoRecord(idx) then return nil end
    return ProjectorInfo((D.Get(idx)))
end

function Cell.IsProjector(idx)
    return RecordProjector(idx) == true
end

local function MaterialInset()
    return EditMode.Cat.SidePanel and SIZE * 3 / 128 or INSET
end

local function PreviewSceneSize(idx, profile)
    if profile == "water" then return WATER_SCENE_SIZE end
    if profile == "material" and not IsWmoRecord(idx) then
        return SIZE - 2 * MaterialInset()
    end
    return SCENE_SIZE
end

local function FrameActor(actor, recordIdx)
    local cell = actor.egCell
    local idx = recordIdx or (cell and cell.recordIdx)
    local profile = PreviewProfile(idx)
    local scene = actor.egScene
    -- Material models meet the same inner frame edge as direct BLP swatches.
    -- Reclassification resets pooled/retained scenes to their normal aperture.
    if cell and scene then
        local size = PreviewSceneSize(idx, profile)
        scene:SetSize(size, size)
    end
    if actor.egWmo or (actor.GetModelType and actor:GetModelType() == "wmo") then
        WmoScene.FrameActor(actor, profile)
        actor.egScene.egWmoCameraScale = WmoScene.GetCameraScale(actor.egScene)
        if cell then cell.scenePreviewProfile = profile end
        if cell and FrozenTiles then FrozenTiles.Framed(cell) end
        return profile
    end
    local cam = scene and (scene.egCamera or (scene.GetActiveCamera and scene:GetActiveCamera()))
    if not cam then return end

    local x1, y1, z1, x2, y2, z2 = actor:GetActiveBoundingBox()
    local lx, ly, lz, size
    if finite(x1) and finite(y1) and finite(z1) and finite(x2) and finite(y2) and finite(z2) then
        lx, ly, lz = x2 - x1, y2 - y1, z2 - z1
        if lx > 0 and ly > 0 and lz > 0 then
            size = math.sqrt(lx * lx + ly * ly + lz * lz) * 1.1
        end
    end
    if not finite(size) or not size or size <= 0 then size = FIXED_ZOOM end

    -- Ordinary tiles retain their material view. The thinnest bounding-box axis is the
    -- sheet's surface normal; a sheet standing upright is ROTATED FLAT (actor pitch/roll,
    -- where this client's actors support it) so the same overhead camera sees its face --
    -- no camera-axis guesswork. Fill distance comes from the sheet's face, never the 3D
    -- diagonal (which includes the near-zero thickness and over-zooms).
    -- Actors are pooled: orientation is reset on every framing pass so a laid-flat sheet
    -- never leaks its rotation into the next model's 3/4 view.
    if actor.SetPitch then pcall(actor.SetPitch, actor, 0) end
    if actor.SetRoll  then pcall(actor.SetRoll,  actor, 0) end
    -- Cover the material well with the sheet's face, including rectangular
    -- sheets and genuinely zero-thickness planes. The ordinary model fit stays
    -- conservative; only the material view crops its longer dimension.
    local pitch, ayaw = math.rad(20), math.rad(150)      -- default 3/4 model view
    if profile == "water" then
        -- Watertiles always show authored +Z from above. Their bounds can include
        -- tall empty volumes, so never derive a surface normal from the box.
        -- Keep the conservative model fit when no liquid surface bounds exist.
        pitch, ayaw = FLAT_PITCH, 0
    elseif profile == "material" and finite(lx) and finite(ly) and finite(lz)
        and lx >= 0 and ly >= 0 and lz >= 0 then
        local faceWidth, faceHeight, thickness
        if lz <= lx and lz <= ly then                    -- lying flat already
            faceWidth, faceHeight, thickness = ly, lx, lz
            -- Half a turn about Y shows the underside with +X at the bottom of the frame.
            if IsLegacyBuildingTile(idx) and actor.SetPitch then
                pcall(actor.SetPitch, actor, math.pi)
            end
        elseif lx <= ly then                             -- upright, normal along X: pitch flat
            if actor.SetPitch then pcall(actor.SetPitch, actor, math.rad(90)) end
            faceWidth, faceHeight, thickness = ly, lz, lx
        else                                             -- upright, normal along Y: roll flat
            if actor.SetRoll then pcall(actor.SetRoll, actor, math.rad(90)) end
            faceWidth, faceHeight, thickness = lz, lx, ly
        end
        local fov = scene:GetCameraFieldOfView()
        if faceWidth > 0 and faceHeight > 0 and finite(fov) and fov > 0.01 and fov < math.pi then
            -- Exact 45745 ModelScene projection uses a diagonal FOV, shared
            -- with WmoScene's fit. A perpendicular camera removes perspective
            -- gaps at the far edge; the far face must cover both scene axes.
            local aspect = scene:GetWidth() / scene:GetHeight()
            local tanY = math.tan(fov / (2 * math.sqrt(1 + aspect * aspect)))
            local tanX = tanY * aspect
            size = math.max(thickness * 0.5 + 0.001,
                math.min(faceWidth / (2 * tanX), faceHeight / (2 * tanY)) - thickness * 0.5)
            pitch, ayaw = math.rad(90), 0
        end
    end

    -- Both M2 and WMO previews use finite clipping around the fitted asset.
    -- The former 2^64 far plane loses the near/far separation in float camera
    -- math and cannot provide a useful finite WMO culling volume.
    scene:SetCameraNearClip(math.max(0.001, size * 0.001))
    scene:SetCameraFarClip(math.max(10, size * 4))
    cam:SetTarget(0, 0, 0)
    cam:SetPitch(pitch)
    cam:SetYaw(0)
    cam:SetRoll(0)
    cam:SetMinZoomDistance(size * 0.5)
    cam:SetMaxZoomDistance(size * 2)
    cam:SetZoomDistance(size)
    if cam.SnapAllInterpolatedValues then cam:SnapAllInterpolatedValues() end
    actor:SetYaw(ayaw)
    actor:SetPosition(0, 0, 0)
    if cell then cell.scenePreviewProfile = profile end
    if cell and FrozenTiles then FrozenTiles.Framed(cell) end
    return profile
end

-- Compact pickups and hotbar slots use this same category-dependent camera policy.
Cell.FramePreview = FrameActor

local ReleaseSceneObject, ReleaseCellScene, QueueSceneLoad

local function OnModelLoaded(actor)
    if WmoScene and WmoScene.Owns(actor.egScene) then
        WmoScene.AnchorLoaded(actor.egScene)
        return
    end
    -- Load-slot accounting first: the stream is done whether or not framing succeeds.
    ClearLoadSlot(actor)
    -- Models hidden in Stand play the animation that shows them, before framing reads bounds.
    local cell = actor.egCell
    if EditMode.Cat.Animations and cell then pcall(EditMode.Cat.Animations.Apply, actor, cell.sceneFileID) end
    local ok, err = pcall(FrameActor, actor)
    if ok then return end
    -- Framing blew up on this model: burn the fileid for the session and rebind the cell,
    -- which now trips predicate clause 7 and lands on the icon path.
    local fid = cell and cell.sceneFileID
    if fid then badFileids[fid] = true end
    geterrorhandler()(err)
    if cell and cell.recordIdx then Cell.SetRecord(cell, cell.recordIdx) end
end

-- WMO geometry stays in native scene units while the camera follows frame
-- scale. Refit retained catalogue actors before rendering after a UI, cell or
-- screen-aspect change. The stock M2 camera/model scales cancel each other.
local function RefreshWmoCamera(scene)
    local actor = scene.egActor
    local cell = actor and actor.egCell
    if not (cell and cell.scene == scene and actor.egWmo and scene.egWmoCameraScale)
        or not scene:IsVisible() then return end
    local ok, scale = pcall(WmoScene.GetCameraScale, scene)
    if ok and scale == scene.egWmoCameraScale then return end
    local framed, err = pcall(FrameActor, actor)
    if framed then return end
    local fileid = cell.sceneFileID
    if fileid then badFileids[fileid] = true end
    ReleaseCellScene(cell)
    geterrorhandler()(err)
    if cell.recordIdx then Cell.SetRecord(cell, cell.recordIdx) end
end

local function CreateScene()
    if not sceneHolder then
        sceneHolder = CreateFrame("Frame", nil, UIParent)
        sceneHolder:Hide()
    end
    local scene = CreateFrame("ModelScene", nil, sceneHolder, "ModelSceneMixinTemplate")
    scene:SetSize(SCENE_SIZE, SCENE_SIZE)
    scene:EnableMouse(false)              -- clicks and wheel belong to the cell / the grid
    scene:EnableMouseWheel(false)
    scene:SetCameraNearClip(0.01)
    scene:SetCameraFarClip(10000)         -- finite bootstrap, as in the working proof scene
    local modelScene = _G.EpsilonLib and _G.EpsilonLib.ModelScene
    local actor = modelScene and modelScene.CreateActor(scene, nil, "ModelSceneActorTemplate")
        or scene:CreateActor(nil, "ModelSceneActorTemplate")
    actor.egScene = scene
    actor.onModelLoadedCallback = OnModelLoaded
    scene.egActor = actor
    scene.egCamera = scene:CreateCameraFromScene(114)   -- housing scene ids do not exist here
    scene:HookScript("OnUpdate", RefreshWmoCamera)
    scene:HookScript("OnShow", RefreshWmoCamera)
    scene:HookScript("OnSizeChanged", function(self)
        local cell = self.egActor and self.egActor.egCell
        if FrozenTiles and cell and cell.scene == self then FrozenTiles.Framed(cell) end
    end)
    return scene
end

local function RecycleSceneObject(scene)
    pcall(function()
        scene:Hide()
        local actor = scene.egActor
        if actor then
            actor.egCell = nil
            if actor.ClearModel then actor:ClearModel() end
        end
    end)
    scene:ClearAllPoints()
    scene:SetAlpha(1)                     -- a scene released mid-pending must not stay dimmed
    scene:SetParent(sceneHolder)
    scenePool[#scenePool + 1] = scene
end

ReleaseSceneObject = function(scene)
    ClearLoadSlot(scene.egActor)
    if WmoScene and WmoScene.Release(scene, function() RecycleSceneObject(scene) end) then return end
    RecycleSceneObject(scene)
end

ReleaseCellScene = function(cell)
    local scene = cell.scene
    if not scene then return end
    if FrozenTiles then FrozenTiles.Release(cell) end
    scene.egWmoCameraScale = nil
    cell.scene, cell.sceneFileID, cell.sceneKind, cell.scenePreviewProfile = nil, nil, nil, nil
    sceneLive = sceneLive - 1
    if sceneLive < 0 then sceneLive = 0 end
    ReleaseSceneObject(scene)
end

-- Material, plane and projector tiles bind a source texture to cell.Material. Hiding alone
-- keeps that texture referenced by a pooled cell, so every path that abandons the swatch
-- also unbinds it. The native WMO overlays only hide it briefly and restore it, so they
-- keep the binding.
local function ClearMaterial(cell)
    local material = cell and cell.Material
    if not material then return end
    material:Hide()
    material:SetTexture(nil)
end

-- Attach a pooled/new scene to the cell WITHOUT streaming a model yet; the pump does that.
local function AttachScene(cell, fileid)
    local scene = table.remove(scenePool)
    if not scene then
        local ok, s = pcall(CreateScene)
        if not ok or not s then
            if fileid then badFileids[fileid] = true end
            return nil
        end
        scene = s
    end
    scene.egWmoCameraScale = nil
    scene:SetParent(cell)
    local size = PreviewSceneSize(cell.recordIdx, PreviewProfile(cell.recordIdx))
    scene:SetSize(size, size)
    scene:ClearAllPoints()
    scene:SetPoint("CENTER", cell, "CENTER", 0, 0)
    scene:SetFrameLevel(cell:GetFrameLevel() + 2)
    scene:Show()
    scene:SetAlpha(cell.pending and 0.55 or 1)   -- honor an in-flight spawn's dim state
    scene.egActor.egCell = cell
    sceneLive = sceneLive + 1
    cell.scene, cell.sceneFileID, cell.scenePreviewProfile = scene, fileid, nil
    cell.sceneKind = WmoScene and IsWmoRecord(cell.recordIdx) and "wmo" or "m2"
    -- Loading is asynchronous and may begin after ScrollBox's layout update
    -- has stopped. Apply viewport ownership before a cached model can render.
    local grid = EditMode.Cat and EditMode.Cat.Grid
    if grid and grid.ClipScenes then grid.ClipScenes() end
    return scene
end

local function StartModelLoad(cell, fileid)
    local scene = cell.scene
    if not scene then return end
    local actor = scene.egActor
    -- Register the slot BEFORE the call: a cached model can fire onModelLoadedCallback
    -- synchronously inside SetModelByFileID, and its ClearLoadSlot must find the entry.
    ClearLoadSlot(actor)
    inflight = inflight + 1
    local wmo = WmoScene and IsWmoRecord(cell.recordIdx)
    activeLoads[actor] = GetTime() + (wmo and 35 or LOAD_TIMEOUT)
    if wmo then
        wmoPaced[actor] = GetTime() + WMO_PACE_TIMEOUT
        wmoInflight = wmoInflight + 1
    end
    local ok, err = pcall(function()
        if wmo then
            cell.egWmoRetry, cell.egModelSceneError, cell.egModelSceneErrorText = nil, nil, nil
            Cell.SetNativeWmoPreviewStatus(cell, "loading")
            local function failed(reason, retryable, kind)
                if cell.scene ~= scene or cell.sceneFileID ~= fileid then return end
                -- Without the runtime a new start can't help.
                local retries = cell.egWmoRetries or 0
                if retryable and retries < WMO_RETRIES and WmoScene.IsAvailable() then
                    cell.egWmoRetries = retries + 1
                    ReleaseCellScene(cell)
                    QueueSceneLoad(cell, cell.recordIdx, fileid, WMO_RETRY_DELAY)
                    return
                end
                cell.egModelSceneError = reason
                cell.egModelSceneErrorText = PreviewFailureText(reason, retryable, kind)
                if retryable then
                    -- Out of retries for this visible binding. Ordinary refreshes must
                    -- not turn a timeout/capacity failure into an endless load loop.
                    cell.egWmoRetry = { fileID = fileid, available = WmoScene.IsAvailable() == true }
                else
                    badFileids[fileid] = true
                end
                ReleaseCellScene(cell)
                if cell.recordIdx then Cell.SetRecord(cell, cell.recordIdx) end
                Cell.SetNativeWmoPreviewStatus(cell, "failed")
            end
            local accepted, reason, retryable, kind = WmoScene.Start(scene, fileid, FrameActor, function()
                ClearLoadSlot(actor)
                if cell.scene == scene and cell.sceneFileID == fileid then
                    scene:SetAlpha(cell.pending and 0.55 or 1)
                    Cell.SetNativeWmoPreviewStatus(cell, nil)
                    if FrozenTiles then FrozenTiles.Framed(cell) end
                end
            end, failed)
            -- Expected admission failures are already represented by the tile.
            -- Early SDK absence returns before installing its callback.
            if not accepted then failed(reason, retryable, kind) end
            return
        end
        -- Managed actors retain a common transform contract across M2/WMO reuse.
        if actor.SetScale then actor:SetScale(1) end
        if actor.SetAlpha then actor:SetAlpha(1) end
        actor:SetUseCenterForOrigin(true, true, true)
        actor:SetModelByFileID(fileid)
    end)
    if not ok then
        badFileids[fileid] = true
        ReleaseCellScene(cell)         -- ReleaseSceneObject clears the load slot
        geterrorhandler()(err)
        if cell.recordIdx then Cell.SetRecord(cell, cell.recordIdx) end   -- degrade to icon path
        return
    end
end

function Cell.ReleaseAllScenes()
    if wipe then wipe(loadQueue) else loadQueue = {} end
    for i = 1, #allCells do
        allCells[i].egWmoRetry, allCells[i].egWmoRetries = nil, nil
        allCells[i].egQueuedSceneLoad = nil
        ReleaseCellScene(allCells[i])
        -- The panel is hidden; PANEL_SHOWN rebinds every visible cell, which sets it again.
        ClearMaterial(allCells[i])
    end
end

-- Presentation-only readiness for the visible catalogue page. Inspect existing
-- leases and queue entries; this never requests a model or changes admission limits.
function Cell.IsPreviewLoading(cell)
    if not cell or not cell.recordIdx then return false end
    local queued = cell.egQueuedSceneLoad
    if queued and queued.idx == cell.recordIdx and queued.fileid == cell.fileid
        and queued.token == cell.egNativeBindingToken then return true end
    local actor = cell.scene and cell.scene.egActor
    if actor and activeLoads[actor] and GetTime() <= activeLoads[actor] then return true end
    local status = cell.egNativeWmoPreviewStatusBinding == cell.egNativeBindingToken
        and cell.egNativeWmoPreviewStatus or nil
    return status == "loading"
end

-- ========================================================================================
-- Icon-path predicate -- the single gate deciding scene vs icon
--   Asset safety only. Capacity is queue admission, never a reason to permanently replace a
--   valid preview with an icon.
-- ========================================================================================
local function WantsIcon(idx, cell)
    local D = EditMode.Cat and EditMode.Cat.Data
    if not (D and idx) then return true end
    local wmo = IsWmoRecord(idx)
    if wmo and not WmoScene then return true end                                 -- 1 separate native path
    if D.IsBlacklisted and D.IsBlacklisted(idx) then return true end              -- 2 unstable models
    -- 4b (v0.3.1 hardening): ONLY records proven to be M2/MDX assets are ever streamed. GODI's
    -- name is presentation text, so friendly Blizzard names such as "Bed Roll" and "Fel FX"
    -- cannot safely be classified by a filename suffix. Data uses the generated FileDataID type
    -- index first and retains the suffix only as a fallback for unindexed Epsilon customs.
    if wmo then
        -- Accepted only by the native root index or the file's own bytes. Never feed this ID
        -- to an M2 actor.
    elseif D.IsM2 then
        if not D.IsM2(idx) then
            -- Typeless and not proven yet: ask the DLL to read the file (deduplicated, queued).
            if D.RequestAssetFamily then D.RequestAssetFamily(idx) end
            return true
        end
    else
        local sn = D.GetSearchName and D.GetSearchName(idx)
        if not sn or not (sn:sub(-3) == ".m2" or sn:sub(-4) == ".mdx") then return true end
    end
    local fileid = D.Get and select(1, D.Get(idx))
    if type(fileid) ~= "number" or fileid <= 0 then return true end
    if badFileids[fileid] then return true end                                    -- 7 errored before
    local retry = cell and cell.egWmoRetry
    if wmo and retry and retry.fileID == fileid then
        -- Capability recovery is checked only during an existing rebind/load
        -- admission, never by a background timer on a settled failed page.
        if not retry.available and WmoScene.IsAvailable() then
            cell.egWmoRetry, cell.egModelSceneError, cell.egModelSceneErrorText = nil, nil, nil
        else return true end
    end
    return false
end

-- One presentation policy for catalogue cells, cursor pickups and object slots.
-- Generated swatches and projector textures never stream a model. A texture result's fifth
-- value is its blend mode (nil means the material default: planes blend, tiles are opaque)
-- and its sixth a projector's shape for Cell.ApplyProjectorShape.
function Cell.GetPreviewPresentation(idx, cell)
    local texid, materialCategory = TileTextureInfo(idx)
    local profile = PreviewProfile(idx)
    if texid then
        return "texture", texid, materialCategory, profile
    end
    local projector, projected, blend, shape = RecordProjector(idx)
    if projected then
        return "texture", projected, "projector", profile, blend, shape
    end
    return WantsIcon(idx, cell) and "icon" or "model", nil, materialCategory, profile
end

function IsWmoRecord(idx)
    local D = EditMode.Cat and EditMode.Cat.Data
    if not (D and idx) then return false end
    if D.IsWMO and D.IsWMO(idx) then return true end
    if D.GetClass and select(1, D.GetClass(idx)) == "wmo" then return true end
    return false
end

-- ========================================================================================
-- Throttled scene loading (see the header note at the pool section)
--   Queue entries are validated at pump time against the cell's CURRENT binding, so recycled
--   or re-bound cells simply drop their stale entries -- no bookkeeping on release needed.
-- ========================================================================================
local function PumpLoads()
    -- Expire overdue streams so a stalled file never wedges the queue. The scene stays: a
    -- slow model that finishes later still frames itself via the loaded callback.
    local now = GetTime()
    for actor, deadline in pairs(activeLoads) do
        if now > deadline then
            activeLoads[actor] = nil
            inflight = inflight - 1
            if inflight < 0 then inflight = 0 end
        end
    end
    for actor, deadline in pairs(wmoPaced) do
        if now > deadline then ClearWmoPace(actor) end
    end
    local started, wmoStarted, remaining, capacity = 0, 0, #loadQueue, Cell.SceneCap()
    -- Only inspect this pump's queue once. A row can bind before ScrollBox
    -- retires its outgoing row, or before resize reflow releases old columns.
    -- Keep capacity-blocked bindings pending until those scenes are returned. A
    -- waiting entry keeps its place, so the page still fills from the top, and an
    -- M2 behind a paced WMO is not held up by it.
    local index = 1
    while remaining > 0 and inflight < INFLIGHT_MAX and started < STARTS_PER_PUMP do
        local e = table.remove(loadQueue, index)
        if not e then break end
        remaining = remaining - 1
        local cell = e.cell
        if cell and cell.egQueuedSceneLoad == e then
            cell.egQueuedSceneLoad = nil
            if cell.recordIdx == e.idx and cell.fileid == e.fileid
                and cell.egNativeBindingToken == e.token and cell:IsVisible() and not cell.scene then
                local wmo = WmoScene and IsWmoRecord(e.idx)
                if WantsIcon(e.idx, cell) then
                    -- Eligibility can change while waiting (override, filter or
                    -- shared-fileid failure). Re-decide using the current binding.
                    Cell.SetRecord(cell, e.idx)
                elseif sceneLive >= capacity or (e.due and now < e.due)
                    or (wmo and (wmoInflight >= WMO_INFLIGHT_MAX
                    or wmoStarted >= WMO_STARTS_PER_PUMP)) then
                    cell.egQueuedSceneLoad = e
                    table.insert(loadQueue, index, e)
                    index = index + 1
                elseif AttachScene(cell, e.fileid) then
                    started = started + 1
                    if wmo then wmoStarted = wmoStarted + 1 end
                    StartModelLoad(cell, e.fileid)
                end
            end
        end
    end
    if #loadQueue == 0 and inflight == 0 and loadTicker then
        loadTicker:Cancel()
        loadTicker = nil
    end
end

QueueSceneLoad = function(cell, idx, fileid, delay)
    local pending = cell.egQueuedSceneLoad
    if pending and pending.idx == idx and pending.fileid == fileid
        and pending.token == cell.egNativeBindingToken then return end
    local entry = { cell = cell, idx = idx, fileid = fileid, token = cell.egNativeBindingToken,
        due = delay and GetTime() + delay }
    cell.egQueuedSceneLoad = entry
    loadQueue[#loadQueue + 1] = entry
    if not loadTicker then
        loadTicker = C_Timer.NewTicker(PUMP_PERIOD, PumpLoads)
    end
end

-- ========================================================================================
-- Cell construction + pool
-- ========================================================================================
local cellPool, cellHolder = {}, nil

local function CellArt(name)
    if not EditMode.Cat.SidePanel then return Media() .. name end
    local files = { ["cell-default.tga"] = "layout-cell.tga", ["cell-pressed.tga"] = "layout-cell-pressed.tga",
        ["cell-active.tga"] = "layout-cell-pressed.tga", ["cell-preview-navy.tga"] = "layout-cell-fill.tga",
        ["cell-mask.tga"] = "layout-cell-mask.tga", ["cell-border-mask.tga"] = "layout-cell-border-mask.tga" }
    return Media() .. (files[name] or name)
end
local function UpdateBackdrop(cell)
    local path = CellArt((cell.pressed or cell.pending) and "cell-pressed.tga" or "cell-default.tga")
    cell.Background:SetTexture(EditMode.Cat.SidePanel and CellArt("cell-preview-navy.tga") or path)
    local shade = EditMode.Cat.SidePanel and .5 or 1
    cell.Background:SetVertexColor(shade, shade, shade)
    cell.Background:SetAlpha(EditMode.Cat.SidePanel and WELL_LAYER_ALPHA or 1)
    cell.Hover:SetTexture(EditMode.Cat.SidePanel and (Media() .. "layout-cell-hover.tga") or path)
    cell.FrameOverlay:SetTexture(path)
    if cell.Caption then
        cell.Caption:SetText(cell.name and ShownName(cell.name)
            or Stem(cell.folderEntry and cell.folderEntry.name or ""))
        cell.Caption:SetShown(not cell.egCompact and (cell.recordIdx ~= nil or cell.folderEntry ~= nil))
    end
end

local FAV_TEX = "Interface\\Common\\FavoritesIcon"
local favTexOk                     -- P5 probe result; nil until the first cell is created

local function UpdateFavorite(cell)
    local db = DB()
    local on = cell.displayid and db and db.favorites and db.favorites[cell.displayid] and true or false
    -- P5 fallback (see header note): the probe drives it, the db flag forces it.
    local glyph = (favTexOk == false) or (db and db.favGlyph and true or false)
    cell.Fav:SetShown(on and not glyph)
    cell.FavGlyph:SetShown(on and glyph)
    -- The star overlaps the scene's corner, so a frozen picture holds it too.
    local was = cell.egFavShown
    cell.egFavShown = on
    if FrozenTiles and was ~= nil and was ~= on then FrozenTiles.Framed(cell) end
end

-- Folder cells carry no record, so the record tooltip below would read nothing and bail; they
-- get their own three lines instead.
local function ShowFolderTooltip(cell)
    local e = cell.folderEntry
    GameTooltip:SetOwner(cell, "ANCHOR_RIGHT")
    GameTooltip:SetText(e.name or "", 1, 1, 1)
    GameTooltip:AddLine(FmtCount(e.total) .. " files", 0.8, 0.8, 0.8)
    GameTooltip:AddLine("Click to open", 0.2, 1, 0.2)
    GameTooltip:Show()
end

local function TooltipShiftDown()
    return type(IsShiftKeyDown) == "function" and not not IsShiftKeyDown() or false
end

local function RecordFolderPath(record)
    local F, D = EditMode.Cat and EditMode.Cat.Folders, EditMode.Cat and EditMode.Cat.Data
    local path = F and F.PathOf and F.PathOf(record.recordIdx)
        or D and D.GetFolderPath and D.GetFolderPath(record.recordIdx)
        or F and F.PathForFile and F.PathForFile(record.fileid,
            D and D.GetStoredSearchName and D.GetStoredSearchName(record.recordIdx) or record.name)
    if type(path) ~= "string" or path == "" then return nil end
    local node = F and F.GetNode and F.GetNode(path)
    if node then
        if node.displayPath then return node.displayPath end
        if node.unfiled then return node.name or "Epsilon" end
        if node.epsilonVirtual then return "Epsilon/" .. node.name .. "/" end
    end
    -- Virtual folders use an internal sentinel that must not appear in tooltips.
    return (path:gsub("^\1unfiled/", "Epsilon/"))
end

-- A grid tile picked while the grid shows the Interactable view spawns the model's usable
-- template. The choice is made here, when the tile is clicked, dragged or its menu opens, and
-- rides with that pick; Recent and every other view return nil and spawn the plain object.
local function PickOptions(cell)
    local I = EditMode.Cat and EditMode.Cat.Interactables
    return I and I.PickOptions and I.PickOptions(cell) or nil
end

-- In a personal collection's view, the collection a grid tile's object can be removed from: the
-- viewed one, or else the first of its sub-collections that has the object. The second result
-- says the view offers removal, so another Alt-click on a tile whose object is already out does
-- not spawn it. Recent and every other view return nil.
local function RemovalCollection(cell)
    local S, C = EditMode.Cat and EditMode.Cat.Searcher, EditMode.Cat and EditMode.Cat.Collections
    if not (cell.egGridCell and S and S.GetQuery and C and C.IsPatch) then return nil, false end
    local q = S.GetQuery()
    local viewed = q.mode == "collections" and q.collectionId
    if not viewed or C.IsPatch(viewed) then return nil, false end
    for _, row in ipairs(C.Flatten(viewed)) do
        if C.IsDirectMember(row.id, cell.fileid) then return row.id, true end
    end
    return nil, true
end

local function InteractableKind(cell)
    local I = EditMode.Cat and EditMode.Cat.Interactables
    if not (I and I.ForCell) then return nil end
    local entry, kind = I.ForCell(cell)
    return entry and I.KindLabel(kind) or nil
end

local function ShowTooltip(cell)
    if cell.folderEntry then return ShowFolderTooltip(cell) end
    local idx = cell.recordIdx
    local D, T = EditMode.Cat and EditMode.Cat.Data, EditMode.Cat and EditMode.Cat.Taxonomy
    if not (idx and D and D.Get) then return end
    local path
    if T and T.PathString and D.GetClass then
        local cat, sub = D.GetClass(idx)
        path = T.PathString(cat, sub)
    end
    GameTooltip:SetOwner(cell, "ANCHOR_RIGHT")
    cell.egTooltipShiftDown = TooltipShiftDown()
    GameTooltip:SetText(ShownName(cell.name), 1, 1, 1)
    if path then GameTooltip:AddLine(path, 1, 1, 1) end
    -- In the Interactable view: what the spawned object does (Sittable, Door, Mailbox, Lever).
    local kind = InteractableKind(cell)
    if kind then GameTooltip:AddLine(kind, 1, 0.82, 0) end
    if cell.egTooltipShiftDown then
        GameTooltip:AddLine(("Display ID: %s  \226\128\162  File ID: %s")
            :format(tostring(cell.displayid), tostring(cell.fileid)), 0.8, 0.8, 0.8)
        -- The raw name/path helps identify and classify records when requested.
        if cell.name and cell.name ~= "" then
            GameTooltip:AddLine(cell.name, 0.55, 0.55, 0.55, true)
        end
        -- A Blizzard model is shown by its listfile file name; its object list name, which
        -- search still matches, can be anything ("Table", "rename_unknown_460").
        local objectListName = D.GetLookupName and D.GetLookupName(idx)
        if type(objectListName) == "string" and objectListName ~= ""
            and objectListName:lower() ~= tostring(cell.name or ""):lower() then
            GameTooltip:AddLine("Object list: " .. objectListName, 0.55, 0.55, 0.55, true)
        end
        local folderPath = RecordFolderPath(cell)
        if folderPath then
            GameTooltip:AddLine("Folder: " .. folderPath, 0.55, 0.55, 0.55, true)
        end
    end
    if IsWmoRecord(idx) then
        local status = cell.egNativeWmoPreviewStatusBinding == cell.egNativeBindingToken
            and cell.egNativeWmoPreviewStatus or nil
        local messages = {
            loading = "Loading WMO geometry and materials...",
            failed = cell.egModelSceneErrorText or "Preview unavailable. Scroll away and back to retry.",
        }
        if messages[status] then
            GameTooltip:AddLine(messages[status], 0.70, 0.88, 0.94, true)
        end
    end
    if RecordProjector(idx) then
        GameTooltip:AddLine("Projected texture: draws onto the ground and surfaces under it.",
            0.70, 0.88, 0.94, true)
    end
    if D.IsBlacklisted and D.IsBlacklisted(idx) then
        GameTooltip:AddLine("Preview disabled (unstable model)", 1, 0.3, 0.3)
    end
    local animated = EditMode.Cat.Animations and not IsWmoRecord(idx)
        and EditMode.Cat.Animations.Describe(cell.fileid)
    if animated then GameTooltip:AddLine(animated, 0.70, 0.88, 0.94, true) end
    local C = EditMode.Cat and EditMode.Cat.Collections
    if QuickCollectionAssignEnabled() then
        local last = C and C.GetLastItemCollection and C.GetLastItemCollection() or nil
        local path = last and C.PathString and C.PathString(last) or nil
        if not path then
            GameTooltip:AddLine("Ctrl-click quick add: choose an Assign to Collection first",
                0.7, 0.67, 0.60, true)
        elseif not C.IsDirectMember(last, cell.fileid) then
            GameTooltip:AddLine("Ctrl-click to add to " .. path, 1, 0.82, 0)
        end
    end
    local removal = RemovalCollection(cell)
    local removalPath = removal and C.PathString(removal)
    if removalPath then GameTooltip:AddLine("Alt-click to remove from " .. removalPath, 1, 0.82, 0) end
    GameTooltip:Show()
end

local function RefreshTooltipOnUpdate(self)
    local cell = self.cell
    if not cell or not cell.recordIdx or not GameTooltip:IsOwned(cell)
        or not GameTooltip:IsShown() then
        self.cell = nil
        self:Hide()
        return
    end
    if TooltipShiftDown() ~= cell.egTooltipShiftDown then
        ShowTooltip(cell)
    end
end

local tooltipUpdater
local function StartTooltipUpdates(cell)
    if not tooltipUpdater then
        -- Follow the visible tooltip even when a preview cell is parked during reflow.
        tooltipUpdater = CreateFrame("Frame", nil, GameTooltip)
        tooltipUpdater:SetScript("OnUpdate", RefreshTooltipOnUpdate)
    end
    tooltipUpdater.cell = cell
    tooltipUpdater:Show()
end

local OpenMenu   -- forward ref (context menu section)

local function CreateCell()
    if not cellHolder then
        cellHolder = CreateFrame("Frame", nil, UIParent)
        cellHolder:Hide()
    end
    local m = Media()
    local c = CreateFrame("Button", nil, cellHolder)
    c.egCatalogueTile = true   -- the panel's tile input check recognises tiles by this
    c:SetSize(SIZE, SIZE)
    c:RegisterForClicks("LeftButtonUp", "RightButtonUp")

    c.Background = c:CreateTexture(nil, "BACKGROUND")
    c.Background:SetTexture(CellArt("cell-default.tga"))
    c.Background:SetAllPoints(c)

    -- Keep the retail gold frame art intact and replace only its opaque black preview well.
    -- The bundled surface has an opaque navy base plus a restrained lower gold glow whose fade
    -- begins late, rather than a full-height procedural gradient.
    local fill = c:CreateTexture(nil, "BACKGROUND", nil, 1)
    fill:SetTexture(CellArt("cell-preview-navy.tga"))
    fill:SetVertexColor(.5, .5, .5)
    fill:SetAlpha(EditMode.Cat.SidePanel and WELL_LAYER_ALPHA or 1)
    fill:SetAllPoints(c)
    local fillMask = c:CreateMaskTexture(nil, "BACKGROUND", nil, 1)
    fillMask:SetTexture(CellArt("cell-mask.tga"), "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    fillMask:SetAllPoints(c)
    fill:AddMaskTexture(fillMask)
    c.PreviewFill, c.PreviewFillMask = fill, fillMask
    local backing = c:CreateTexture(nil, "BACKGROUND", nil, -8)
    backing:SetColorTexture(WELL_BACKING[1], WELL_BACKING[2], WELL_BACKING[3], 1)
    backing:SetAllPoints(c)
    backing:AddMaskTexture(fillMask)
    c.PreviewBacking = backing

    -- Icon-path content lives on its own frame so it always draws above the cell art but
    -- below the fx layer.
    c.Content = CreateFrame("Frame", nil, c)
    c.Content:SetPoint("TOPLEFT", c, "TOPLEFT", INSET, -INSET)
    c.Content:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -INSET, INSET)
    c.Content:SetFrameLevel(c:GetFrameLevel() + 1)

    -- Anchor the WMO loading/error indicator inside the ordinary preview well.
    c.WmoPreviewAnchor = CreateFrame("Frame", nil, c.Content)
    c.WmoPreviewAnchor:SetSize(SCENE_SIZE, SCENE_SIZE)
    c.WmoPreviewAnchor:SetPoint("CENTER", c.Content, "CENTER", 0, 0)
    c.WmoPreviewAnchor.egCell = c

    c.Icon = c.Content:CreateTexture(nil, "ARTWORK")
    c.Icon:SetSize(48, 48)
    c.Icon:SetPoint("TOP", c.Content, "TOP", 0, -8)
    c.Icon:Hide()

    -- Flat material swatch (generated building tiles / planes): the raw BLP fills the entire
    -- preview well. The same octagonal mask as the cell surface clips its four chamfered
    -- corners, so an edge-to-edge texture never leaks over the gold frame.
    c.Material = c.Content:CreateTexture(nil, "ARTWORK", nil, 1)
    c.Material:SetAllPoints(c.Content)
    c.MaterialMask = c.Content:CreateMaskTexture(nil, "ARTWORK", nil, 1)
    c.MaterialMask:SetTexture(CellArt("cell-mask.tga"), "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    c.MaterialMask:SetAllPoints(c.Content)
    c.Material:AddMaskTexture(c.MaterialMask)
    c.Material:Hide()
    -- Additive decals show their colour on black. A decal narrower than the well would leave
    -- a black box on the navy well, so this black floor fills the whole well behind it.
    c.ProjectorFloor = c.Content:CreateTexture(nil, "ARTWORK", nil, 0)
    c.ProjectorFloor:SetColorTexture(0, 0, 0, 1)
    c.ProjectorFloor:SetAllPoints(c.Content)
    c.ProjectorFloor:AddMaskTexture(c.MaterialMask)
    c.ProjectorFloor:Hide()

    c.Name = c.Content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    c.Name:SetWidth(85)
    c.Name:SetHeight(26)
    c.Name:SetPoint("BOTTOM", c.Content, "BOTTOM", 0, 8)
    c.Name:SetJustifyH("CENTER")
    c.Name:SetWordWrap(true)
    if c.Name.SetMaxLines then c.Name:SetMaxLines(2) end
    c.Name:Hide()

    -- Folder-cell only: the subtree's file count, above the folder name. Created with every
    -- cell (one FontString) rather than lazily, so no cell can be recycled into folder mode
    -- without it.
    -- Centered on the folder icon's body (the icon's tab occupies the top ~fifth, so dead
    -- center of the BODY sits a touch below the icon's midpoint) -- per the approved mock,
    -- the count reads as written ON the folder, not floating under it.
    c.Count = c.Content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    c.Count:SetPoint("CENTER", c.Icon, "CENTER", 0, -2)
    c.Count:SetJustifyH("CENTER")
    c.Count:Hide()

    -- Fx layer: flash + favorite badge must render OVER the ModelScene child frame.
    c.Fx = CreateFrame("Frame", nil, c)
    c.Fx:SetAllPoints(c)
    c.Fx:SetFrameLevel(c.Content:GetFrameLevel() + 1)

    c.Hover = (EditMode.Cat.SidePanel and c.Fx or c):CreateTexture(nil, EditMode.Cat.SidePanel and "OVERLAY" or "BORDER", nil, 2)
    c.Hover:SetTexture(CellArt("cell-default.tga"))
    c.Hover:SetAllPoints(c)
    c.Hover:SetBlendMode("ADD")
    c.Hover:SetAlpha(EditMode.Cat.SidePanel and 1 or 0.75)
    c.Hover:Hide()

    -- Opaque tile textures use DISABLE blending, which ignores texture masks on this client.
    -- Draw the inverse octagonal mask itself as blue-black border art. Using the mask's own
    -- alpha makes the diagonal edge deterministic. The tint is the exact central/median colour
    -- of cell-preview-navy.tga (11, 10, 19), which is the viewport visible behind model assets.
    c.MaterialBorder = c.Fx:CreateTexture(nil, "ARTWORK", nil, 0)
    c.MaterialBorder:SetTexture(CellArt("cell-border-mask.tga"))
    c.MaterialBorder:SetVertexColor(11 / 255, 10 / 255, 19 / 255, 1)
    c.MaterialBorder:SetBlendMode("BLEND")
    c.MaterialBorder:SetAllPoints(c.Content)
    c.MaterialBorder:Hide()

    -- DISABLE blending is required for opaque building-tile materials, but this client does
    -- not apply a Texture mask to that blend path. Draw only the retail frame chrome again
    -- above all preview paths so neither an opaque material nor a ModelScene can cover it.
    -- The inverse mask keeps the preview well fully transparent; UpdateBackdrop swaps this
    -- overlay with the pressed art along with the underlying cell.
    c.FrameOverlay = c.Fx:CreateTexture(nil, "ARTWORK", nil, 1)
    c.FrameOverlay:SetTexture(CellArt("cell-default.tga"))
    c.FrameOverlay:SetAllPoints(c)
    c.FrameOverlayMask = c.Fx:CreateMaskTexture(nil, "ARTWORK", nil, 1)
    c.FrameOverlayMask:SetTexture(CellArt("cell-border-mask.tga"), "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    c.FrameOverlayMask:SetAllPoints(c)
    c.FrameOverlay:AddMaskTexture(c.FrameOverlayMask)
    if EditMode.Cat.SidePanel then
        c.Hover:SetBlendMode("BLEND")
        local hoverMask = c:CreateMaskTexture(nil, "BORDER")
        hoverMask:SetTexture(CellArt("cell-border-mask.tga"), "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        hoverMask:SetAllPoints(c); c.Hover:AddMaskTexture(hoverMask); c.LayoutHoverMask = hoverMask
        -- Labels belong above every preview path, including live ModelScenes. The
        -- old icon fallback's two-line label remains owned by its native state machine.
        c.Caption = EditMode.Cat.Style.Text(c.Fx, 11, "text", true)
        c.Caption:SetPoint("BOTTOMLEFT", c, "BOTTOMLEFT", 3, 3)
        c.Caption:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -3, 3)
        c.Caption:SetHeight(13); c.Caption:SetJustifyH("CENTER"); c.Caption:Hide()
    end

    c.Flash = c.Fx:CreateTexture(nil, "OVERLAY")
    c.Flash:SetTexture(CellArt("cell-active.tga"))
    c.Flash:SetAllPoints(c)
    c.Flash:SetAlpha(0)
    c.Flash:Hide()

    local ag = c.Flash:CreateAnimationGroup()
    local up = ag:CreateAnimation("Alpha")
    up:SetFromAlpha(0); up:SetToAlpha(1); up:SetDuration(0.15); up:SetOrder(1)
    local down = ag:CreateAnimation("Alpha")
    down:SetFromAlpha(1); down:SetToAlpha(0); down:SetDuration(0.45); down:SetOrder(2)
    ag:SetScript("OnPlay", function() c.Flash:Show() end)
    local function endFlash() c.Flash:SetAlpha(0); c.Flash:Hide() end
    ag:SetScript("OnFinished", endFlash)
    ag:SetScript("OnStop", endFlash)
    c.FlashAnim = ag

    c.Fav = c.Fx:CreateTexture(nil, "OVERLAY", nil, 2)
    local drawn = pcall(c.Fav.SetTexture, c.Fav, FAV_TEX)  -- P5 probe: fallback is the star glyph
    if favTexOk == nil then favTexOk = (drawn and c.Fav:GetTexture()) and true or false end
    c.Fav:SetTexCoord(0.03125, 0.8125, 0.03125, 0.8125)   -- the star occupies this sub-rect
    c.Fav:SetSize(24, 24)
    c.Fav:SetPoint("TOPRIGHT", c, "TOPRIGHT", -2, -2)
    c.Fav:Hide()

    c.FavGlyph = c.Fx:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    c.FavGlyph:SetPoint("TOPRIGHT", c, "TOPRIGHT", -4, -3)
    c.FavGlyph:SetText("\226\152\133")                     -- P5 fallback star
    c.FavGlyph:SetTextColor(1, 0.82, 0)
    c.FavGlyph:Hide()

    c:SetScript("OnEnter", function(self)
        if FrozenTiles then FrozenTiles.SetHover(self, true) end
        self.Hover:Show()
        -- Retail's catalog entries and category buttons each have a hover sound.
        if EditMode.UISound and (self.recordIdx or self.folderEntry) then
            EditMode.UISound(self.folderEntry and "categoryHover" or "itemHover", nil, 0.03)
        end
        ShowTooltip(self)
        if self.recordIdx then StartTooltipUpdates(self) end
        local I = EditMode.Cat and EditMode.Cat.Interactables
        if I and I.AskSizeForCell and self.recordIdx then I.AskSizeForCell(self) end
    end)
    c:SetScript("OnLeave", function(self)
        if FrozenTiles then FrozenTiles.SetHover(self, false) end
        self.Hover:Hide()
        GameTooltip:Hide()
    end)
    c:RegisterForDrag("LeftButton")
    c:SetScript("OnDragStart", function(self)
        local D = EditMode.Cat.CollectionDrag
        local pick = PickOptions(self)
        if D and self.recordIdx and D.BeginRecord(self.recordIdx, self, pick and pick.entry) then
            self.suppressDragClick = true
            -- A drag can consume the mouse-up that normally releases this tile.
            self.pressed = nil
            self.Hover:Hide()
            UpdateBackdrop(self)
        end
    end)
    c:SetScript("OnDragStop", function()
        local D = EditMode.Cat.CollectionDrag
        if D then D.Finish(nil, true) end
    end)
    c:SetScript("OnMouseDown", function(self)
        self.suppressDragClick = nil
        self.pressed = true
        UpdateBackdrop(self)
    end)
    c:SetScript("OnMouseUp", function(self)
        self.pressed = nil
        UpdateBackdrop(self)
    end)
    c:SetScript("OnHide", function(self)
        self.egWmoRetry, self.egWmoRetries = nil, nil
        Cell.SetNativeWmoPreviewStatus(self, nil)
        self.pressed = nil
        self.Hover:Hide()
    end)
    c:SetScript("OnClick", function(self, button)
        if self.suppressDragClick then self.suppressDragClick = nil; return end
        -- Folder cells never reach the spawn path. The modern Files tree owns their category
        -- menu, so legacy/grid folder cells delegate right-clicks there as well.
        if self.folderEntry then
            if button == "RightButton" then
                local T = EditMode.Cat and EditMode.Cat.Tree
                if T and T.OpenFolderMenu then T.OpenFolderMenu(self.folderEntry) end
                return
            end
            local F = EditMode.Cat and EditMode.Cat.FolderNav
            if F and F.Open then
                if EditMode.UISound then EditMode.UISound("subcategorySelect", 856)
                elseif PlaySound then PlaySound(856) end
                F.Open(self.folderEntry)
            end
            return
        end
        if not self.recordIdx then return end
        if button == "RightButton" then OpenMenu(self); return end
        if button == "LeftButton" and QuickCollectionAssignEnabled()
            and type(IsControlKeyDown) == "function" and IsControlKeyDown()
            and not (type(IsShiftKeyDown) == "function" and IsShiftKeyDown()) then
            local C = EditMode.Cat and EditMode.Cat.Collections
            local assigned = C and C.AssignLastItemCollection
                and C.AssignLastItemCollection(self.fileid)
            GameTooltip:Hide()
            if assigned then
                if PlaySound then PlaySound(856) end
            else
                EditMode.Feedback.Warning(
                    "Choose an object's Assign to Collection before using Ctrl-click quick add.")
            end
            return                              -- never spawn on an intended quick-collection click
        end
        if button == "LeftButton" and type(IsAltKeyDown) == "function" and IsAltKeyDown()
            and not (type(IsControlKeyDown) == "function" and IsControlKeyDown())
            and not (type(IsShiftKeyDown) == "function" and IsShiftKeyDown()) then
            local removal, offered = RemovalCollection(self)
            if offered then
                GameTooltip:Hide()
                if removal and EditMode.Cat.Collections.SetMember(removal, self.fileid, false)
                    and PlaySound then
                    PlaySound(856)
                end
                return
            end
        end
        if button == "LeftButton" and IsChatLinkClick()
            and InsertGameObjectChatLink(self) then
            return
        end
        local S = EditMode.Cat and EditMode.Cat.Spawn
        if S and S.BeginPlacement then
            -- In Edit Mode the placement's pickup sound replaces the click.
            if EditMode.UIClick then EditMode.UIClick(856) elseif PlaySound then PlaySound(856) end
            S.BeginPlacement(self.recordIdx, PickOptions(self))
        end
    end)

    allCells[#allCells + 1] = c
    return c
end

-- Explicit levels stop auto-tracking the parent, so they are re-stated whenever the cell may
-- have moved: the scene sits at +2, and the flash and favourite badge must stay above it.
local function SyncLevels(cell)
    local base = cell:GetFrameLevel()
    cell.Content:SetFrameLevel(base + 1)
    cell.Fx:SetFrameLevel(base + 5)
    if cell.WmoStreamIndicator then cell.WmoStreamIndicator:SetFrameLevel(base + 3) end
    if cell.scene then cell.scene:SetFrameLevel(base + 2) end
end
Cell.SyncFrameLevels = SyncLevels

function Cell.Acquire(parent)
    local c = table.remove(cellPool) or CreateCell()
    c:SetParent(parent or cellHolder)
    c:SetScale(1) -- Grid and Recent apply their own display scale after acquiring.
    SyncLevels(c)
    c:Show()
    return c
end

function Cell.IsWmo(cell)
    return cell and cell.recordIdx and IsWmoRecord(cell.recordIdx) and true or false
end

-- Presentation-only ModelScene status; failure remains visible.
function Cell.SetNativeWmoPreviewStatus(cell, status)
    if not cell then return end
    local stream = EditMode.AssetStream
    if not Cell.IsWmo(cell) then status = nil end
    local label = status == "failed" and "Unavailable" or nil
    local indicator = cell.WmoStreamIndicator
    if label and not indicator and stream and stream.CreateIndicator then
        indicator = stream.CreateIndicator(cell.WmoPreviewAnchor, 28, true)
        cell.WmoStreamIndicator = indicator
        if indicator then
            -- Keep the catalogue's navy well and filename. Only the fallback
            -- icon is replaced, with no rectangular shade or raised strata.
            if indicator.shade then indicator.shade:Hide() end
            indicator:EnableMouse(false)
            indicator.spinner:EnableMouse(false)
            indicator.spinner:ClearAllPoints()
            indicator.spinner:SetPoint("CENTER", 0, 16)
            indicator.failure:ClearAllPoints()
            indicator.failure:SetPoint("CENTER", 0, 16)
            indicator:SetFrameLevel(cell:GetFrameLevel() + 3)
        end
    end
    local active = label and indicator and true or false
    if active and cell.egNativeWmoPreviewStatus == status and
        cell.egNativeWmoPreviewStatusBinding == cell.egNativeBindingToken and
        indicator:IsShown() then return end
    -- Keep the exact-lease stage for the tooltip without making it a spinner.
    cell.egNativeWmoPreviewStatus = status
    cell.egNativeWmoPreviewStatusBinding = status and cell.egNativeBindingToken or nil
    if cell.Icon then cell.Icon:SetAlpha(active and 0 or 1) end
    if indicator then
        if active then
            indicator:SetStreamState(status == "failed" and "failed" or "loading", label)
        else
            indicator:Hide()
        end
    end
end

-- Every rebind releases the old frozen image and restores the ordinary tile art.
local function ResetCellPresentation(cell)
    if not cell then return end
    if FrozenTiles then FrozenTiles.Release(cell) end
    Cell.SetNativeWmoPreviewStatus(cell, nil)
    if cell.Background then cell.Background:Show() end
    if cell.PreviewFill then cell.PreviewFill:Show() end
    if cell.Hover then cell.Hover:Hide() end
end

function Cell.Release(cell)
    if not cell then return end
    ResetCellPresentation(cell)
    if cell.Icon then cell.Icon:Show() end
    if cell.Name then cell.Name:Show() end
    cell.egNativeBindingToken = (cell.egNativeBindingToken or 0) + 1
    cell.egQueuedSceneLoad = nil
    ReleaseCellScene(cell)
    if cell.FlashAnim:IsPlaying() then cell.FlashAnim:Stop() end
    cell.recordIdx, cell.fileid, cell.displayid, cell.name = nil, nil, nil, nil
    cell.folderEntry = nil
    cell.egGridCell = nil       -- Grid marks the tiles it lists; a pooled cell may go to Recent next
    cell.Count:Hide()
    ClearMaterial(cell)
    cell.MaterialBorder:Hide()
    cell.ProjectorFloor:Hide()
    cell.pending, cell.pressed, cell.egCompact = nil, nil, nil
    if cell.Caption then cell.Caption:Hide() end
    cell.Content:SetAlpha(1)
    cell:Hide()
    cell:ClearAllPoints()
    cell:SetParent(cellHolder)
    cellPool[#cellPool + 1] = cell
end

-- ========================================================================================
-- Binding
-- ========================================================================================
-- A record that cannot be previewed shows its category's sidebar icon. The icons are read from
-- the sidebar's own category rows, so the placeholder and the sidebar can never disagree.
local categoryIcons
local function CategoryIcon(cat)
    if not categoryIcons then
        local side = EditMode.Cat.SidePanel
        local rows = side and side.CategoryRows and side.CategoryRows()
        if not rows then return "barrel" end
        categoryIcons = {}
        for _, spec in ipairs(rows) do
            if spec.cat and spec.icon and not categoryIcons[spec.cat] then categoryIcons[spec.cat] = spec.icon end
        end
    end
    return categoryIcons[cat] or categoryIcons.m2 or "barrel"
end

local function ShowIconPath(cell, idx)
    local m = Media()
    if EditMode.Cat.SidePanel then
        local cat = EditMode.Cat.Data.GetClass(idx)
        SheetTexture(cell.Icon, m .. "layout-" .. CategoryIcon(cat) .. ".tga")
        cell.Icon:SetSize(22,22); cell.Icon:ClearAllPoints(); cell.Icon:SetPoint("CENTER",cell,"TOP",0,-SIZE*.42)
    else
        SheetTexture(cell.Icon, IsWmoRecord(idx) and (m .. "cat-wmo-active.tga") or (m .. "chest-icon.tga"))
    end
    cell.Icon:Show()
    cell.Name:SetText(ShownName(cell.name))
    cell.Name:SetShown(not EditMode.Cat.SidePanel)
end

local function HideIconPath(cell)
    cell.Icon:Hide()
    cell.Name:Hide()
end

local function ConfigureMaterial(cell, sub)
    -- The layouts frame's inner edge is three texels into its 128px artwork.
    -- Fill that well without the legacy five-pixel gutter or an inset second
    -- frame. Keep opaque tile pixels inside the chrome even on DISABLE blending,
    -- which ignores texture masks; planes share the full cell's rounded mask.
    local layouts = EditMode.Cat.SidePanel ~= nil
    local inset = MaterialInset()
    local maskInset = layouts and 0 or inset
    cell.Material:ClearAllPoints()
    cell.Material:SetPoint("TOPLEFT", cell, "TOPLEFT", inset, -inset)
    cell.Material:SetPoint("BOTTOMRIGHT", cell, "BOTTOMRIGHT", -inset, inset)
    cell.ProjectorFloor:ClearAllPoints()
    cell.ProjectorFloor:SetPoint("TOPLEFT", cell, "TOPLEFT", inset, -inset)
    cell.ProjectorFloor:SetPoint("BOTTOMRIGHT", cell, "BOTTOMRIGHT", -inset, inset)
    cell.MaterialMask:ClearAllPoints()
    cell.MaterialMask:SetPoint("TOPLEFT", cell, "TOPLEFT", maskInset, -maskInset)
    cell.MaterialMask:SetPoint("BOTTOMRIGHT", cell, "BOTTOMRIGHT", -maskInset, maskInset)
    cell.Material:RemoveMaskTexture(cell.MaterialMask)
    cell.Material:AddMaskTexture(cell.MaterialMask)
    cell.MaterialBorder:ClearAllPoints()
    cell.MaterialBorder:SetPoint("TOPLEFT", cell, "TOPLEFT", inset, -inset)
    cell.MaterialBorder:SetPoint("BOTTOMRIGHT", cell, "BOTTOMRIGHT", -inset, inset)
end

local function ShowMaterialBorder(cell, sub)
    if sub ~= "tile" and sub ~= "plane" and sub ~= "projector" then
        cell.MaterialBorder:Hide()
        return
    end
    ConfigureMaterial(cell, sub)
    -- The current frame already supplies its border. The separate dark cover
    -- belongs only to the earlier octagonal artwork.
    cell.MaterialBorder:SetShown(not EditMode.Cat.SidePanel)
end

local function Blank(cell)
    ResetCellPresentation(cell)
    cell.egNativeBindingToken = (cell.egNativeBindingToken or 0) + 1
    cell.egQueuedSceneLoad = nil
    ReleaseCellScene(cell)
    HideIconPath(cell)
    ClearMaterial(cell)
    cell.MaterialBorder:Hide()
    cell.ProjectorFloor:Hide()
    cell.Count:Hide()
    cell.recordIdx, cell.fileid, cell.displayid, cell.name = nil, nil, nil, nil
    cell.folderEntry = nil
    cell.pending = nil
    cell.Content:SetAlpha(1)
    cell.Fav:Hide(); cell.FavGlyph:Hide()
    UpdateBackdrop(cell)
end

function Cell.SetRecord(cell, idx)
    if not cell then return end
    local D = EditMode.Cat and EditMode.Cat.Data
    if not (idx and D and D.Get and D.GetCount and idx >= 1 and idx <= D.GetCount()) then
        Blank(cell)
        return
    end
    local fileid, displayid, name = D.Get(idx)
    local bindingChanged = idx ~= cell.recordIdx or fileid ~= cell.fileid
    if bindingChanged then
        cell.egWmoRetry, cell.egWmoRetries = nil, nil
        cell.egModelSceneError, cell.egModelSceneErrorText = nil, nil
        ResetCellPresentation(cell)
        cell.egNativeBindingToken = (cell.egNativeBindingToken or 0) + 1
        cell.egQueuedSceneLoad = nil
    end
    -- Rebinding to a DIFFERENT record drops the pending state with the record that owned it:
    -- the grid recycles cell frames in place (no Release between rebinds), and the confirm /
    -- timeout that would clear it looks the cell up by recordIdx, so a pending flag left here
    -- would dim an unrelated record forever. Same-record rebinds (Refresh, the OnModelLoaded
    -- retry) keep it -- that spawn is still in flight.
    if idx ~= cell.recordIdx then
        Cell.SetPending(cell, false)
    end

    -- A cell recycled out of folder mode has to stop BEING a folder before anything below
    -- reads it: the click router and the tooltip both branch on folderEntry.
    cell.folderEntry = nil
    cell.Count:Hide()

    cell.recordIdx, cell.fileid, cell.displayid, cell.name = idx, fileid, displayid, name
    -- Keeping an already-loaded scene for the same model is what stops a Refresh (favorites,
    -- flash, filter toggle) from re-loading every visible model.
    local kind = WmoScene and IsWmoRecord(idx) and "wmo" or "m2"
    local keep = cell.scene and cell.sceneFileID == fileid and cell.sceneKind == kind
    if not keep then ReleaseCellScene(cell) end

    -- Generated building tiles / planes: the raw source texture, no 3D anywhere near it.
    -- Tiles disable source-alpha blending so their material fills the swatch; planes use
    -- normal blending because their transparency is part of the object being previewed.
    -- Projector textures blend the way their decal does (additive ones show on black).
    local presentation, texid, materialCategory, _, blend, shape = Cell.GetPreviewPresentation(idx, cell)
    if presentation == "texture" then
        ReleaseCellScene(cell)
        HideIconPath(cell)
        ShowMaterialBorder(cell, materialCategory)
        cell.Material:SetTexture(texid)
        cell.Material:SetTexCoord(0, 1, 0, 1)
        Cell.ApplyProjectorShape(cell.Material, shape, cell, SIZE - 2 * MaterialInset())
        cell.Material:SetBlendMode(blend or (materialCategory == "plane" and "BLEND" or "DISABLE"))
        cell.Material:SetVertexColor(1, 1, 1, 1)
        cell.Material:Show()
    elseif presentation == "icon" then
        ClearMaterial(cell)
        cell.MaterialBorder:Hide()
        ReleaseCellScene(cell)
        ShowIconPath(cell, idx)
    elseif keep then
        ClearMaterial(cell)
        ShowMaterialBorder(cell, materialCategory)
        HideIconPath(cell)
        -- A retained file can acquire a different resolved category. Reframe
        -- loaded actors in place; pending loads read the current category when
        -- their bounds arrive. Never restart streaming just to change the view.
        if cell.scenePreviewProfile and cell.scenePreviewProfile ~= PreviewProfile(idx) then
            local ok, err = pcall(FrameActor, cell.scene.egActor)
            if not ok then
                badFileids[fileid] = true
                ReleaseCellScene(cell)
                geterrorhandler()(err)
                return Cell.SetRecord(cell, idx)
            end
        elseif bindingChanged and FrozenTiles and cell.scenePreviewProfile
            and not (WmoScene and WmoScene.IsLoading(cell.scene)) then
            -- The rebind dropped the old picture; the kept, framed scene freezes again.
            FrozenTiles.Framed(cell)
        end
    else
        -- Scene + model arrive via the throttled pump; until then the cell shows its plain
        -- background (models pop in progressively, retail-style).
        ClearMaterial(cell)
        ShowMaterialBorder(cell, materialCategory)
        HideIconPath(cell)
        QueueSceneLoad(cell, idx, fileid)
    end

    cell.ProjectorFloor:SetShown(presentation == "texture" and materialCategory == "projector"
        and blend == "DISABLE")
    UpdateFavorite(cell)
    UpdateBackdrop(cell)
    SyncLevels(cell)
end

-- Folder-mode binding. A folder cell is the icon path with no record behind it at all: the
-- scene is RELEASED rather than merely hidden (a recycled cell can arrive here still holding
-- one, and a scene left parented to a folder cell is both a leaked slot and a model rendering
-- over a folder icon), and every record field is cleared so the queued-load validator
-- (cell.recordIdx == e.idx) drops any stream this cell had in flight.
function Cell.SetFolder(cell, entry)
    ResetCellPresentation(cell)
    if not (cell and type(entry) == "table") then return end
    cell.egNativeBindingToken = (cell.egNativeBindingToken or 0) + 1
    cell.egQueuedSceneLoad = nil
    ReleaseCellScene(cell)
    Cell.SetPending(cell, false)
    cell.recordIdx, cell.fileid, cell.displayid, cell.name = nil, nil, nil, nil
    ClearMaterial(cell)
    cell.MaterialBorder:Hide()
    cell.ProjectorFloor:Hide()
    cell.Fav:Hide(); cell.FavGlyph:Hide()
    cell.folderEntry = entry

    local m = Media()
    SheetTexture(cell.Icon, m .. (entry.unfiled and "folder-grey.tga" or "folder.tga"))
    cell.Icon:SetSize(48, 48)
    if EditMode.Cat.SidePanel then
        SheetTexture(cell.Icon, m .. "layout-folder.tga"); cell.Icon:SetSize(30,30)
        cell.Icon:ClearAllPoints(); cell.Icon:SetPoint("CENTER",cell,"TOP",0,-SIZE*.4)
    end
    cell.Icon:Show()
    -- The trailing slash is what makes a folder read as a folder in a grid of file names --
    -- except on the synthetic "(unfiled)" bucket, which is not a path.
    cell.Name:SetText((entry.name or "") .. (entry.unfiled and "" or "/"))
    cell.Name:SetShown(not EditMode.Cat.SidePanel)
    cell.Count:SetText(FmtCount(entry.total))
    cell.Count:Show()

    UpdateBackdrop(cell)
    SyncLevels(cell)
end

function Cell.SetPending(cell, on)
    if not cell then return end
    local changed = cell.pending ~= (on and true or nil)
    cell.pending = on and true or nil
    local a = on and 0.55 or 1
    cell.Content:SetAlpha(a)
    if cell.scene then
        if not (WmoScene and WmoScene.IsLoading(cell.scene)) then cell.scene:SetAlpha(a) end
    end
    -- A dimmed tile is shown live; it freezes again once the spawn settles.
    if changed and FrozenTiles then FrozenTiles.Framed(cell) end
    UpdateBackdrop(cell)
end

local function Flash(cell, r, g, b)
    if not cell then return end
    Cell.SetPending(cell, false)
    cell.Flash:SetVertexColor(r, g, b)
    if cell.FlashAnim:IsPlaying() then cell.FlashAnim:Stop() end
    cell.FlashAnim:Play()
end

function Cell.FlashSuccess(cell) Flash(cell, 1, 1, 1) end
function Cell.FlashFail(cell)    Flash(cell, 1, 0.25, 0.25) end

function Cell.RefreshFavorite(cell) UpdateFavorite(cell) end

-- ========================================================================================
-- Context menu (UIDropDownMenu at the cursor, "MENU" display mode)
-- ========================================================================================
-- menuRec is a SNAPSHOT of the right-clicked record, never the live cell frame: the grid
-- recycles cells in place, and a wheel-scroll does not close an open dropdown, so reading the
-- frame at click time would aim every entry at whatever record took the frame over meanwhile.
local menuFrame, menuRec

local function AddCollectionEntry(level, row, emit)
    local C = EditMode.Cat and EditMode.Cat.Collections
    local fileid = menuRec and menuRec.fileid
    local id = row and row.id
    if not (C and fileid and id) then return end
    local info = UIDropDownMenu_CreateInfo()
    info.text = string.rep("   ", tonumber(row.depth) or 0) .. tostring(row.name or id)
    info.isNotRadio = true
    info.checked = C.IsDirectMember and C.IsDirectMember(id, fileid) or false
    info.tooltipTitle = C.PathString and C.PathString(id) or row.name
    info.tooltipText = "Toggle direct membership in this collection. Sub-collection memberships remain independent."
    info.tooltipOnButton = true
    -- One toggle finishes the job: close the whole menu first, since the change can hide the
    -- object (a hidden collection) and leave the menu pointing at a tile that is gone.
    info.func = function()
        Cell.CloseMenu()
        if C.ToggleMember then C.ToggleMember(id, fileid) end
    end
    (emit or UIDropDownMenu_AddButton)(info, level)
end

local function BuildMenu(_, level, menuList, emit)
    local rec = menuRec
    if not (rec and rec.recordIdx) then return end
    level = level or 1

    if level == 1 then
        local info = UIDropDownMenu_CreateInfo()
        info.text = ShownName(rec.name)
        info.isTitle = true
        info.notCheckable = true
        (emit or UIDropDownMenu_AddButton)(info, level)

        local db = DB()
        local fav = db and db.favorites and rec.displayid and db.favorites[rec.displayid]
        info = UIDropDownMenu_CreateInfo()
        info.text = fav and "Unfavorite" or "Favorite"
        info.notCheckable = true
        info.catalogueGlyph = "star"
        info.catalogueGlyphColor = fav and { 1, .82, 0 } or nil
        info.func = function()
            local d = DB()
            if not (d and rec.displayid) then return end
            d.favorites = d.favorites or {}
            d.favorites[rec.displayid] = (not d.favorites[rec.displayid]) or nil
            EditMode.Cat.Fire("FAVORITES_CHANGED", rec.recordIdx)
        end
        (emit or UIDropDownMenu_AddButton)(info, level)

        info = UIDropDownMenu_CreateInfo()
        info.text = "Navigate to Folder"
        info.notCheckable = true
        info.catalogueGlyph = "tree"
        info.tooltipTitle = RecordFolderPath(rec) or "Folder path unavailable."
        info.tooltipPlainText = true
        info.tooltipOnButton = true
        info.func = function()
            CloseDropDownMenus()
            local N = EditMode.Cat and EditMode.Cat.Tree
            if N and N.NavigateToRecord then N.NavigateToRecord(rec.recordIdx) end
        end
        (emit or UIDropDownMenu_AddButton)(info, level)

        info = UIDropDownMenu_CreateInfo()
        info.text = "Spawn"
        info.notCheckable = true
        info.catalogueIcon = Media() .. "menu-spawn.tga"   -- the housing icon kit's Spawn glyph
        info.func = function()
            local S = EditMode.Cat and EditMode.Cat.Spawn
            if S and S.BeginPlacement then S.BeginPlacement(rec.recordIdx, rec.pick) end
        end
        (emit or UIDropDownMenu_AddButton)(info, level)

        info = UIDropDownMenu_CreateInfo()
        info.text = "Assign to Collection"
        info.notCheckable = true
        info.hasArrow = true
        info.menuList = "ASSIGN_COLLECTION"
        info.catalogueGlyph = "folder"
        (emit or UIDropDownMenu_AddButton)(info, level)

        local C = EditMode.Cat and EditMode.Cat.Collections
        local removalPath = rec.removal and C.PathString(rec.removal)
        if removalPath then
            info = UIDropDownMenu_CreateInfo()
            info.text = "Remove from " .. removalPath
            info.notCheckable = true
            info.catalogueGlyph = "x"
            -- The object can leave the grid, so the menu closes first, as for Assign to Collection.
            info.func = function()
                Cell.CloseMenu()
                C.SetMember(rec.removal, rec.fileid, false)
            end
            (emit or UIDropDownMenu_AddButton)(info, level)
        end

        return
    end

    if level == 2 and menuList == "ASSIGN_COLLECTION" then
        local C = EditMode.Cat and EditMode.Cat.Collections
        local rows = {}
        for _, row in ipairs(C and C.Flatten and C.Flatten() or {}) do
            if not (C.IsPatch and C.IsPatch(row.id)) then rows[#rows + 1] = row end
        end
        if #rows == 0 then
            local info = UIDropDownMenu_CreateInfo()
            info.text = "No personal collections yet"
            info.notCheckable = true
            info.disabled = true
            (emit or UIDropDownMenu_AddButton)(info, level)

            info = UIDropDownMenu_CreateInfo()
            info.text = "Create Collection..."
            info.notCheckable = true
            info.func = function()
                CloseDropDownMenus()
                local side = EditMode.Cat and EditMode.Cat.SidePanel
                if side then side.NewCollection(); return end
                local B = EditMode.Cat and EditMode.Cat.CollectionBar
                if B and B.ShowCreate then B.ShowCreate(nil) end
            end
            (emit or UIDropDownMenu_AddButton)(info, level)
            return
        end
        for i = 1, #rows do AddCollectionEntry(level, rows[i], emit) end
        return
    end

end


OpenMenu = function(cell)
    menuRec = {
        recordIdx = cell.recordIdx,
        fileid    = cell.fileid,
        displayid = cell.displayid,
        name      = cell.name,
        pick      = PickOptions(cell),     -- decided when the menu opens, like a click
        removal   = RemovalCollection(cell),
    }
    if EditMode.Cat.SidePanel and EditMode.Cat.Style then
        EditMode.Cat.Style.Menu(EditMode.Cat.Panel.GetFrame(), cell, BuildMenu); return
    end
    if not menuFrame then
        menuFrame = CreateFrame("Frame", "EpsilonEditModeCatalogueCellMenu", UIParent, "UIDropDownMenuTemplate")
        UIDropDownMenu_Initialize(menuFrame, BuildMenu, "MENU")
    end
    ToggleDropDownMenu(1, nil, menuFrame, "cursor", 0, 0)
end

function Cell.CloseMenu()
    if EditMode.Cat.Style then EditMode.Cat.Style.CloseMenu() end
    if menuFrame then CloseDropDownMenus() end
end

EditMode.Cat.Cell = Cell
