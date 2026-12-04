--[[

   ____       _  __     ___
  / ___| ___ | |_\ \   / (_) _____      _____ _ __
 | |  _ / _ \| '_ \ \ / /| |/ _ \ \ /\ / / _ \ '__|
 | |_| | (_) | |_) \ V / | |  __/\ V  V /  __/ |
  \____|\___/|_.__/ \_/  |_|\___| \_/\_/ \___|_|

               by Warli 🇫🇷 for Epsilon
---------------------------------------------------------

Hi! Enter here at you're own risk, you will probably see some bad code.
Let me know if you have any better ways to do anything you see in there!
I should probably work on getting it more readable...

A fraction of this code is based on the Brikabrok's model viewer.
Brikabrok was an all-in-one addon created by BinarySpace for Kuretar, a french GM-RP server (RIP 20/03/2024).

## Thanks: BinarySpace, Prosper, EpsilonDevTeam

]]

local addonName, utils = ...
local ui = utils.ui
print("\124cFF4594C1[Epsilon_Viewer]\124r | /viewer (new layout) - /viewerold (classic layout)")
local gobs = true


local default = {
   sessions = 0,
   columns = 4,
   rows = 2,
   maxgobs = 5000,
   catalogNameList = { {text = 'Default', value = 1}, },
   userCatalogs = {},
   userDisplayCatalogs = {},
   userAnimKitCatalogs = {},
   userTilesetCatalogs = {},
   showTilesetVariants = false,
   includeEpsilonTiles = true
}

local object_name_replacements = {
	["eps_secret"] = "eps",
	["secret_eps"] = "eps",
}

local function perform_name_replacements(text)
	for pat, repl in pairs(object_name_replacements) do
		text = text:gsub(pat, repl)
	end
	return text
end

local object_names_hidden = {
	-- Broken objects, so hide them from viewer until they're fixed :(
	-- Warning: Broken objects may crash client when displayed
	"alphabet_caligo",
	"alphabet_futhark",
	"alphabet_mechanical",
	"alphabet_morpheus",
	"alphabet_romansd",
	"alphabet_suastornad",
	"collections_"
}

local function OnEvent(self, event, addOnName)
   if addOnName == addonName then
      Epsilon_ViewerDB = Epsilon_ViewerDB or {}
      self.db = Epsilon_ViewerDB
      self:InitializeOptions()
      for k, v in pairs(default) do
         if self.db[k] == nil then
            self.db[k] = v
         end
      end
      self.db.sessions = self.db.sessions + 1
   end
end

local g = CreateFrame("Frame")

function g:InitializeOptions() --Interfaces options
   self.panel = CreateFrame("Frame")
   self.panel.name = "Epsilon_Viewer"

   local OptionsLabel = ui.Label(self.panel, "Epsilon_Viewer - Options", nil, nil, nil, "GameFontNormalLarge")
   OptionsLabel:SetPoint("TOP", self.panel, "TOP", 0, -10)
   local OptionsLabel2 = ui.Label(self.panel, "Search options (max results, Epsilon tiles) are in the viewer's search options panel.")
   OptionsLabel2:SetPoint("TOP", self.panel, "TOP", 0, -30)

   local gridNote = ui.Label(self.panel, "The number of rows and columns follows the size of the viewer window.\nDrag the grip in its bottom-right corner to resize it.", nil, 560)
   gridNote:SetJustifyH("CENTER")
   gridNote:SetPoint("TOP", self.panel, "TOP", 0, -70)

   InterfaceOptions_AddCategory(self.panel)

end


g:RegisterEvent("ADDON_LOADED")
g:SetScript("OnEvent", OnEvent)

local isOVOpen = nil
local function toggleOV(frame)
   if not isOVOpen then
      isOVOpen = frame
   elseif isOVOpen:IsVisible() then
      isOVOpen:Hide()
   else
      isOVOpen:Show()
   end
end

local currentCatalog = nil

local VIEW_OBJECTS, VIEW_DISPLAYS, VIEW_ANIMKITS, VIEW_TILESETS = "objects", "displays", "animkits", "tilesets"
local viewMode = VIEW_OBJECTS

local CATALOG_STORAGE = {
   [VIEW_OBJECTS] = "userCatalogs",
   [VIEW_DISPLAYS] = "userDisplayCatalogs",
   [VIEW_ANIMKITS] = "userAnimKitCatalogs",
   [VIEW_TILESETS] = "userTilesetCatalogs",
}

local function getCatalogTable(slot, mode)
   local key = CATALOG_STORAGE[mode or viewMode]
   g.db[key] = g.db[key] or {}
   g.db[key][slot] = g.db[key][slot] or {}
   return g.db[key][slot]
end

local function selectedCatalog(value)
   if value > 1 then
      currentCatalog = getCatalogTable(value - 1)
   else
      currentCatalog = nil
   end
end

local function getCatalogKeyAndEntry(data)
   if not data or not data.fid then return nil end
   if viewMode == VIEW_DISPLAYS then
      return data.displayid, { name = data.name, displayid = data.displayid }
   elseif viewMode == VIEW_ANIMKITS then
      return data.fid, { name = data.name, animkit = data.fid }
   elseif viewMode == VIEW_TILESETS then
      return data.fid, { name = data.name, tile = data.fid }
   end
   return data.fid, { name = data.name, displayid = data.displayid }
end

local FAVOURITES_NAME = "Favourites"

local function ensureFavouritesCatalog()
   local list = g.db.catalogNameList
   for _, entry in ipairs(list) do
      if entry.favourites then return end
   end
   local usedSlots = #list - 1
   for _, key in pairs(CATALOG_STORAGE) do
      local t = g.db[key] or {}
      g.db[key] = t
      for i = usedSlots, 1, -1 do t[i + 1] = t[i] end
      t[1] = {}
   end
   tinsert(list, 2, { text = FAVOURITES_NAME, value = 2, favourites = true })
   for i, entry in ipairs(list) do entry.value = i end
end

local function getFavouritesValue()
   for i, entry in ipairs(g.db.catalogNameList) do
      if entry.favourites then return i end
   end
end

local function isFavouritesValue(value)
   local entry = value and g.db.catalogNameList[value]
   return entry and entry.favourites or false
end

local function isFavourite(data)
   local value = getFavouritesValue()
   local key = getCatalogKeyAndEntry(data)
   if not value or key == nil then return false end
   return getCatalogTable(value - 1)[key] ~= nil
end

-- This searches a string to see if it contains ANY of the items in the filter array. I.e., searching a ban list and hiding if it matches any of the banned names
local function searchStringForAnyFilterItem(text, filterArray)
	if #filterArray == 0 then
		return true
	end

	for _, filter in pairs(filterArray) do
		if text:find(filter) then
			return true
		end
	end
	return false
end

-- This searches a string to see if it contains ALL of the items in the filter array. I.e., searching a gob name for two different name parts to find only objects with those keywords
local function searchStringForAllFilterItems(text, filterArray)
   if #filterArray == 0 then
      return true
   end

   -- Run through each searchTerm in the filterArray, and check if it does not exist - if found, continue, if not, return false out
   for _, filter in pairs(filterArray) do
      if not string.find(text, filter, 1, true) then
         return false
      end
   end

   -- Made it through the whole search and did not fail, so return true
   return true
end

---@param text string the text to search inside
---@param token_string string the token string, i.e., "chair void"
local panelFilterGroups = {}

local function containsAny(text, words)
	if not words then return false end
	for _, word in ipairs(words) do
		if text:find(word, 1, true) then return true end
	end
	return false
end

local PANEL_GLOBAL_EXCLUDE = { "8anim", "8template" }
local function matchesPanelFilters(text)
	if panelFilterGroups[1] and (string.find(text, "[item]", 1, true) or containsAny(text, PANEL_GLOBAL_EXCLUDE)) then
		return false
	end
	if panelFilterGroups[1] and string.find(text, "fx_", 1, true) then
		local allowFx = false
		for _, group in ipairs(panelFilterGroups) do
			if group.allowFx then allowFx = true end
		end
		if not allowFx then return false end
	end
	for _, group in ipairs(panelFilterGroups) do
		if not containsAny(text, group.keywords) or containsAny(text, group.exclude) then
			return false
		end
	end
	return true
end

local function splitSearchTerms(token_string)
	local terms = {}
	for term in (token_string or ""):lower():gmatch("[^%s,]+") do
		terms[#terms + 1] = term
	end
	return terms
end

local function matchesCatalogueFilter(text, catalogue)
	if string.find(text, "[item]", 1, true) or containsAny(text, PANEL_GLOBAL_EXCLUDE) then
		return false
	end
	return containsAny(text, catalogue.keywords) and not containsAny(text, catalogue.exclude)
end

local function tokenizedSearch(text, token_string)
	local lower = text:lower()
	return searchStringForAllFilterItems(lower, splitSearchTerms(token_string)) and matchesPanelFilters(lower)
end

local function longestSearchTerm(token_string)
	local longest = ""
	for _, term in ipairs(splitSearchTerms(token_string)) do
		if #term > #longest then longest = term end
	end
	return longest
end


--local function getListFromEpsilon(filter, filterArray, maxgobs) --C_Epsilon is the best
local function getListFromEpsilon(filter, maxgobs) --C_Epsilon is the best
   currentCatalog = {}

   local queries = { longestSearchTerm(filter) }
   if queries[1] == "" and panelFilterGroups[1] then
      queries = panelFilterGroups[1].keywords
   end
   local found = 0
   for _, query in ipairs(queries) do
   for i = 0, C_Epsilon.GODI_Search(query)-1 do -- 0 indexed
      found = found + 1
      if found > maxgobs then print("\124cFF4594C1[Epsilon_Viewer]\124r - Too many results ("..maxgobs.."+), ending the search.") break; end
      local result = C_Epsilon.GODI_RetrieveSearch(i)
      if not currentCatalog[result.fileid] then
		if not string.find(result.name, "%.wmo") then -- No WMOs!!
		if (not searchStringForAnyFilterItem(result.name, object_names_hidden)) then

				result.name = perform_name_replacements(result.name)

				currentCatalog[result.fileid] = result
				currentCatalog[result.fileid].entries = {} --for future usage
			end
		end
         --[[
      else
         local insert = {text = result.displayid, value = #currentCatalog[result.fileid].entries+1}
         tinsert(currentCatalog[result.fileid].entries, insert)
         ]]
      end
   end
   if found > maxgobs then break end
   end
end

local function getDisplayIDs(filter, maxgobs)
   currentCatalog = {}

   for i, entry in ipairs (utils.displayIDs) do
      if tokenizedSearch(utils.displayIDs[i].name, filter) then
         local result = utils.displayIDs[i]
         currentCatalog[result.displayid] = result
      end
   end
end

do
   local kits = {}
   for i, record in ipairs(utils.AnimKitRecords or {}) do
      local id, names = record:match("^(%d+)=?(.*)$")
      kits[i] = { tonumber(id), names ~= "" and names:gsub("|", "\n") or nil }
   end
   utils.DB_AnimKits = kits
   utils.AnimKitRecords = nil

   local tiles = {}
   for folder, list in pairs(utils.TileSetFolders or {}) do
      for i = 1, #list, 2 do
         tiles[#tiles + 1] = { list[i], "tileset/" .. folder .. "/" .. list[i + 1] .. ".blp" }
      end
   end
   table.sort(tiles, function(a, b) return a[1] < b[1] end)
   utils.DB_TileSets = tiles
   utils.TileSetFolders = nil
end

local animKitNameCache, animKitRowById = {}, nil

local function getAnimKitName(row)
   local id = row[1]
   local name = animKitNameCache[id]
   if not name then
      name = id .. ": " .. (row[2] and row[2]:gsub("\n", " / ") or "(unnamed)")
      animKitNameCache[id] = name
   end
   return name
end

local function getAnimKitRow(id)
   if not animKitRowById then
      animKitRowById = {}
      for _, row in ipairs(utils.DB_AnimKits or {}) do animKitRowById[row[1]] = row end
   end
   return animKitRowById[id]
end

local function getAnimKits(filter, maxgobs)
   currentCatalog = {}
   local count = 0
   for _, row in ipairs(utils.DB_AnimKits or {}) do
      local name = getAnimKitName(row)
      if tokenizedSearch(name:lower(), filter) then
         count = count + 1
         if count > maxgobs then print("\124cFF4594C1[Epsilon_Viewer]\124r - Too many results ("..maxgobs.."+), ending the search.") break end
         currentCatalog[row[1]] = { name = name, animkit = row[1] }
      end
   end
end

local TILE_ZONES = {
   ["6.0/ashrand"] = "Ashran",
   ["6.0/frostwind"] = "Frostfire Ridge",
   ["6.0/general"] = "Draenor",
   ["6.0/nagrand"] = "Nagrand (Draenor)",
   ["6.0/shadowmoon"] = "Shadowmoon Valley (Draenor)",
   ["6.0/spiresofarrak"] = "Spires of Arak",
   ["6.0/talador"] = "Talador",
   ["6.0/tanaanjungle"] = "Tanaan Jungle",
   ["7.0/araknashal"] = "Stormheim",
   ["7.0/arathi basin winter"] = "Arathi Basin (Winter)",
   ["7.0/argus"] = "Argus",
   ["7.0/aszuna"] = "Azsuna",
   ["7.0/general"] = "Broken Isles",
   ["7.0/highmountain"] = "Highmountain",
   ["7.0/suramar"] = "Suramar",
   ["7.0/valsharah"] = "Val'sharah",
   ["8.0"] = "@Battle for Azeroth",
   ["8.0/desert"] = "Vol'dun",
   ["8.0/drustvar"] = "Drustvar",
   ["8.0/kultiras"] = "Kul Tiras",
   ["8.0/river"] = "Stormsong Valley",
   ["8.0/swamp"] = "Nazmir",
   ["8.0/underrot"] = "The Underrot",
   ["8.0/westfall"] = "Westfall",
   ["8.0/zuldazar"] = "Zuldazar",
   ["9.0"] = "@Shadowlands",
   ["aerie peaks"] = "The Hinterlands",
   ["alteracmtns"] = "Alterac Mountains",
   ["araithihighlands"] = "Arathi Highlands",
   ["ashenvale"] = "Ashenvale",
   ["ashzara"] = "Azshara",
   ["barrens"] = "The Barrens",
   ["blackrockspire"] = "Blackrock Spire",
   ["boreantundra"] = "Borean Tundra",
   ["burningstepps"] = "Burning Steppes",
   ["darkshore"] = "Darkshore",
   ["deadwind pass"] = "Deadwind Pass",
   ["deepholm"] = "Deepholm",
   ["demo/demoa"] = "Demo",
   ["desolace"] = "Desolace",
   ["dragonblight"] = "Dragonblight",
   ["durotar"] = "Durotar",
   ["duskwallow marsh"] = "Dustwallow Marsh",
   ["duskwood"] = "Duskwood",
   ["elwynn"] = "Elwynn Forest",
   ["emeralddream"] = "Emerald Dream",
   ["emeralddreamcanyon"] = "Emerald Dream",
   ["expansion01/bladesedge"] = "Blade's Edge Mountains",
   ["expansion01/bloodmyst"] = "Bloodmyst Isle",
   ["expansion01/bonewastes"] = "Terokkar Forest",
   ["expansion01/eversong"] = "Eversong Woods",
   ["expansion01/ghostlands"] = "Ghostlands",
   ["expansion01/nagrand"] = "Nagrand (Outland)",
   ["expansion01/netherstorm"] = "Netherstorm",
   ["expansion01/portallegion"] = "Portal Worlds (Legion)",
   ["expansion01/shadowmoonvalley"] = "Shadowmoon Valley (Outland)",
   ["expansion01/silvermyst"] = "Azuremyst Isle",
   ["expansion01/terokkar"] = "Terokkar Forest",
   ["expansion01/zangarmarsh"] = "Zangarmarsh",
   ["expansion02/boreantundra"] = "Borean Tundra",
   ["expansion02/dragonblight"] = "Dragonblight",
   ["expansion02/grizzlyhills"] = "Grizzly Hills",
   ["expansion02/howlingfjord"] = "Howling Fjord",
   ["expansion02/icecrown"] = "Icecrown",
   ["expansion02/lakewintergrasp"] = "Wintergrasp",
   ["expansion02/sholazarbasin"] = "Sholazar Basin",
   ["expansion02/stormpeaks"] = "The Storm Peaks",
   ["expansion02/zuldrak"] = "Zul'Drak",
   ["expansion03/deepholm"] = "Deepholm",
   ["expansion03/firelands"] = "Firelands",
   ["expansion03/gilneas"] = "Gilneas",
   ["expansion03/lostisles"] = "The Lost Isles",
   ["expansion03/twilighthighlands"] = "Twilight Highlands",
   ["expansion03/uldum"] = "Uldum",
   ["expansion03/vashjir"] = "Vashj'ir",
   ["expansion04/isleofthethunderking"] = "Isle of Thunder",
   ["expansion04/kunlaisummit"] = "Kun-Lai Summit",
   ["expansion04/turtlezone"] = "The Wandering Isle",
   ["expansion04/valeofeternalblossoms"] = "Vale of Eternal Blossoms",
   ["expansion04/valleyoffourwinds"] = "Valley of the Four Winds",
   ["expansion04/zoneb"] = "Valley of the Four Winds",
   ["expansion04/zoned"] = "Dread Wastes",
   ["expansion05"] = "Draenor",
   ["expansion05/ashran"] = "Ashran",
   ["expansion05/ashrand"] = "Ashran",
   ["expansion05/frostwind"] = "Frostfire Ridge",
   ["expansion05/nagrand"] = "Nagrand (Draenor)",
   ["expansion05/shadowmoon"] = "Shadowmoon Valley (Draenor)",
   ["expansion05/spiresofarrak"] = "Spires of Arak",
   ["expansion05/talador"] = "Talador",
   ["expansion05/tanaanjungle"] = "Tanaan Jungle",
   ["expansion05/zangar"] = "Zangar Sea",
   ["expansion06"] = "Broken Isles",
   ["expansion06/araknashal"] = "Stormheim",
   ["expansion06/arathibasinwinter"] = "Arathi Basin (Winter)",
   ["expansion06/argus"] = "Argus",
   ["expansion06/azerite"] = "BFA Miscellaneous",
   ["expansion06/azsuna"] = "Azsuna",
   ["expansion06/bladesedgearena"] = "Blade's Edge Arena",
   ["expansion06/brokenshore"] = "Broken Shore",
   ["expansion06/highmountain"] = "Highmountain",
   ["expansion06/nagrandarena"] = "Nagrand Arena",
   ["expansion06/silithus"] = "Silithus",
   ["expansion06/suramar"] = "Suramar",
   ["expansion06/valsharah"] = "Val'sharah",
   ["expansion07"] = "@Battle for Azeroth",
   ["expansion07/arathibg"] = "Arathi Basin",
   ["expansion07/barbarianzone"] = "Drustvar",
   ["expansion07/desertzone"] = "Vol'dun",
   ["expansion07/general"] = "Battle for Azeroth",
   ["expansion07/kultiraszone"] = "Kul Tiras",
   ["expansion07/riverzone"] = "Stormsong Valley",
   ["expansion07/swampzone"] = "Nazmir",
   ["expansion07/underrotzone"] = "The Underrot",
   ["expansion07/warfronts"] = "Warfronts",
   ["expansion07/warsongbg"] = "Warsong Gulch",
   ["expansion07/westfall"] = "Westfall",
   ["expansion07/zuldazarzone"] = "Zuldazar",
   ["expansion08"] = "@Shadowlands",
   ["expansion09"] = "@Dragonflight",
   ["expansion10"] = "@The War Within",
   ["fellwood"] = "Felwood",
   ["felwood"] = "Felwood",
   ["feralas"] = "Feralas",
   ["firelands"] = "Firelands",
   ["generic"] = "Generic",
   ["grizzlyhills"] = "Grizzly Hills",
   ["hyjal"] = "Mount Hyjal",
   ["ironforge"] = "Ironforge",
   ["isleofthethunderking"] = "Isle of Thunder",
   ["jadeforest"] = "The Jade Forest",
   ["kalidar"] = "Kalidar",
   ["kunlaisummit"] = "Kun-Lai Summit",
   ["loch modan"] = "Loch Modan",
   ["lostisles"] = "The Lost Isles",
   ["mantid zone"] = "Dread Wastes",
   ["moonglade"] = "Moonglade",
   ["mullgore"] = "Mulgore",
   ["nazjatar"] = "Nazjatar",
   ["orgrimmar"] = "Orgrimmar",
   ["outland"] = "Outland",
   ["plaguelands"] = "Plaguelands",
   ["plaguelandseast"] = "Eastern Plaguelands",
   ["plaguelandswest"] = "Western Plaguelands",
   ["portalworlds/legion"] = "Portal Worlds (Legion)",
   ["quelthalas"] = "Quel'Thalas",
   ["razorfen"] = "Razorfen",
   ["redridge"] = "Redridge Mountains",
   ["sholazarbasin"] = "Sholazar Basin",
   ["silithis"] = "Silithus",
   ["silverpine"] = "Silverpine Forest",
   ["stonetalon mts"] = "Stonetalon Mountains",
   ["stormwindcity"] = "Stormwind City",
   ["stranglethorn"] = "Stranglethorn Vale",
   ["swamp of sorrows"] = "Swamp of Sorrows",
   ["tanaris"] = "Tanaris",
   ["terrain cube maps"] = "Terrain Cube Maps",
   ["test"] = "Test",
   ["the badlands"] = "Badlands",
   ["the blasted lands"] = "Blasted Lands",
   ["thousandneedles"] = "Thousand Needles",
   ["tirisfall"] = "Tirisfall Glades",
   ["tol barad"] = "Tol Barad",
   ["turtle"] = "The Wandering Isle",
   ["twilight highlands"] = "Twilight Highlands",
   ["ungoro"] = "Un'Goro Crater",
   ["unused"] = "Unused",
   ["valeofeternalblossoms"] = "Vale of Eternal Blossoms",
   ["valleyofthefourwinds_zoneb"] = "Valley of the Four Winds",
   ["vashjir"] = "Vashj'ir",
   ["westfall"] = "Westfall",
   ["westwood"] = "Westfall",
   ["wetlands"] = "Wetlands",
   ["winterspring grove"] = "Winterspring",
   ["zulaman"] = "Zul'Aman",
   ["zulgurub"] = "Zul'Gurub",
}

local TILE_ZONE_PREFIXES = {
   ["10can"] = "Volcanic",
   ["10cav"] = "Zaralek Cavern",
   ["10dg"] = "Draconic",
   ["10ed"] = "Emerald Dream",
   ["10gsl"] = "Grasslands",
   ["10hgl"] = "Highlands Grasslands",
   ["10ti"] = "Titanic",
   ["11ar"] = "Hallowfall",
   ["11ea"] = "Isle of Dorn",
   ["11nr"] = "Azj-Kahet",
   ["11udm"] = "Undermine",
   ["8cre"] = "Crestfall",
   ["8naj"] = "Nazjatar",
   ["8riv"] = "Stormsong Valley",
   ["9ard"] = "Ardenweald",
   ["9bas"] = "Bastion",
   ["9cas"] = "Revendreth",
   ["9du"] = "Shadowlands Dungeon",
   ["9mal"] = "Maldraxxus",
   ["9maw"] = "The Maw",
   ["9mxt"] = "Korthia",
   ["9npe"] = "Exile's Reach",
   ["9pln"] = "Bastion",
   ["9prg"] = "Zereth Mortis",
}

local TILE_SUBFOLDERS = { data = true, gary = true, jkunz = true, justin = true, tina = true, gus = true, matt = true, ["256"] = true, ["current used"] = true, old = true }
local tileZoneCache = {}

local function getTileZone(path)
   if not path then return nil end
   local zone = tileZoneCache[path]
   if zone then return zone end
   local folder, file = path:match("^tileset/(.+)/([^/]+)%.blp$")
   if not folder then return nil end
   local parts = {}
   for part in folder:gmatch("[^/]+") do
      if not TILE_SUBFOLDERS[part] then parts[#parts + 1] = part end
   end
   zone = TILE_ZONES[table.concat(parts, "/")]
   if zone and zone:sub(1, 1) == "@" then
      zone = TILE_ZONE_PREFIXES[file:match("^(%d*%a+)_")] or zone:sub(2)
   end
   tileZoneCache[path] = zone or false
   return zone
end

local tileRowsCache, tileRowsCacheVariants

local function isTilesetVariant(path)
   return path:find("_[sh]%.blp$") or path:find("_height%.blp$")
end

local function getTileRows()
   local showVariants = g.db and g.db.showTilesetVariants or false
   if not tileRowsCache or tileRowsCacheVariants ~= showVariants then
      local all = utils.DB_TileSets or {}
      if showVariants then
         tileRowsCache = all
      else
         tileRowsCache = {}
         for _, row in ipairs(all) do
            if not isTilesetVariant(row[2]) then tileRowsCache[#tileRowsCache + 1] = row end
         end
      end
      tileRowsCacheVariants = showVariants
   end
   return tileRowsCache
end

local function getTilesets(filter, maxgobs)
   currentCatalog = {}
   local count = 0
   for _, row in ipairs(getTileRows()) do
      if tokenizedSearch(row[1] .. " " .. row[2] .. " " .. (getTileZone(row[2]) or ""), filter) then
         count = count + 1
         if count > maxgobs then print("\124cFF4594C1[Epsilon_Viewer]\124r - Too many results ("..maxgobs.."+), ending the search.") break end
         currentCatalog[row[1]] = { name = row[2], tile = row[1] }
      end
   end
end

local getList = getListFromEpsilon

---Get's the name of a gob by either fid or gobData if provided. FileID must be from a currentCatalog, cannot access the GODI results directly
---@param fid number
---@param gobData? table
---@return string
local function getGobName(fid, gobData)

	if gobData and type(gobData) == "table" and gobData.name then return gobData.name end

   if fid == 1 or fid == false then
      return " "
   elseif fid == 130738 then
      return "talktomequestionmark.m2" --Since i'm not using the GobList anymore, need to make sure of that.
   else
	  if not currentCatalog or not currentCatalog[fid] then return "(no name found)" end
      --local baseName = currentCatalog[fid].name or "(no name found)"
      --local gobName = string.match(baseName, ".*/(.-%.m2)")
      local gobName = currentCatalog[fid].name or "(no name found)"
      return gobName
   end
end

--[[ Don't need this anymore
local function getGobPath(fid)
   if fid == 1 then
      return " "
   elseif fid == 130738 then
      return "talktomequestionmark.m2" --Since i'm not using the GobList anymore, need to make sure of that.
   else
      local baseName = currentCatalog[fid].name or currentCatalog[fid]
      local gobPath = string.match(baseName, "(.-%.m2)")
      return gobPath
   end
end]]

local function getGobList(filter, catalogValue, maxgobs, epstiles)  --Filter to build resultTable
   --no filter or bad filter
   local usedList = currentCatalog
   local resultList = {}
   local firstKeyword = strsplit(" ", filter)

   if (filter == nil or filter:len() < 2) and catalogValue == 1 and not panelFilterGroups[1] then
      return nil
   elseif catalogValue > 1 then --Will permit no filter to show every gob in a catalog if it's not the default one.
      local catalogue = g.db.catalogNameList[catalogValue]
      if catalogue and catalogue.keywords and catalogue.keywords[1] then
         local saved = usedList or {}
         local activeGroups = { unpack(panelFilterGroups) }
         wipe(panelFilterGroups)
         tinsert(panelFilterGroups, { keywords = catalogue.keywords, exclude = catalogue.exclude, allowFx = true })
         getList(" ", maxgobs)
         wipe(panelFilterGroups)
         for _, group in ipairs(activeGroups) do tinsert(panelFilterGroups, group) end
         local merged = {}
         for key, data in pairs(currentCatalog or {}) do
            if viewMode ~= VIEW_OBJECTS or matchesCatalogueFilter(getGobName(key, data):lower(), catalogue) then
               merged[key] = data
            end
         end
         for key, data in pairs(saved) do merged[key] = data end
         currentCatalog = merged
         usedList = merged
      end
      for iFileData, gobData in pairs(usedList) do
         local fid = iFileData
         if viewMode == VIEW_DISPLAYS then
            fid = gobData.displayid
         end
         local gobName = getGobName(iFileData, gobData)
         local searchText = gobName
         if viewMode == VIEW_TILESETS then
            searchText = iFileData .. " " .. gobName .. " " .. (getTileZone(gobName) or "")
         end
         if tokenizedSearch(searchText, (filter and filter:len() >= 2) and filter or "") then --string.match(gobName:lower(), filter) then
            if not epstiles then --don't insert if includeEpsilonTiles is false
               if not string.match(gobName:lower(), 'buildingtile') and not string.match(gobName:lower(), 'buildingplane') then
                  tinsert(resultList, {fid = fid, name = gobName, displayid = gobData.displayid--[[, entries = gobData.entries]]})
               end
            else
               tinsert(resultList, {fid = fid, name = gobName, displayid = gobData.displayid--[[, entries = gobData.entries]]})
            end
         end
      end
   else
      --getListFromEpsilon(filter, filterArray, maxgobs)
      getList(filter, maxgobs)
      usedList = currentCatalog
      for iFileData, gobData in pairs (usedList) do
         local gobName = getGobName(iFileData, gobData)
         local fid = iFileData
         if viewMode == VIEW_DISPLAYS then
            fid = gobData.displayid
         end
         local searchText = gobName
         if viewMode == VIEW_TILESETS then
            searchText = iFileData .. " " .. gobName .. " " .. (getTileZone(gobName) or "")
         end
         if tokenizedSearch(searchText, filter) then
            if not epstiles then  --don't insert if includeEpsilonTiles is false
               if not string.match(gobName:lower(), 'buildingtile') and not string.match(gobName:lower(), 'buildingplane') then
                  tinsert(resultList, {fid = fid, name = gobName, displayid = gobData.displayid--[[, entries = gobData.entries]]})
               end
            else
               tinsert(resultList, {fid = fid, name = gobName, displayid = gobData.displayid--[[, entries = gobData.entries]]})
            end
         else --remove from Epsilon's results catalog the unwanted results
            currentCatalog[iFileData] = nil
         end
      end
   end

   if viewMode == VIEW_ANIMKITS or viewMode == VIEW_TILESETS then
      table.sort(resultList, function(a, b) return a.fid < b.fid end)
   else
      table.sort(resultList, function(a, b)
         return a.name < b.name
      end)
   end

   return resultList

end

local function favouritesFirst(rawList)
   if rawList == nil then return nil end
   local ordered, rest = {}, {}
   for _, data in ipairs(rawList) do
      if isFavourite(data) then tinsert(ordered, data) else tinsert(rest, data) end
   end
   for _, data in ipairs(rest) do tinsert(ordered, data) end
   return ordered
end

local function divideGobList(rawList, c, r)
   if rawList == nil then return nil end
   local perPage = c * r
   local finalList = {}
   local numberOfPage = math.max(1, math.ceil(#rawList / perPage))
   for p = 1, numberOfPage do
      local page = {}
      for k = 1, perPage do
         page[k] = rawList[(p - 1) * perPage + k] or { fid = false }
      end
      finalList[p] = page
   end
   return finalList
end

local function useAnimKit(data)
   local animKitID = data and data.fid
   if not animKitID then return end
   print("\124cFF4594C1[Epsilon_Viewer]\124r - Using Anim Kit : " .. (data.name or tostring(animKitID)) .. " (" .. animKitID .. ")")
   SendChatMessage(".mod animkit " .. animKitID, "GUILD")
end

local function getSpawnTooltipText(gridObject, gobData)
   if viewMode == VIEW_ANIMKITS then
      local data = gobData or gridObject.gobData or {}
      return ("Left Click to apply %s (%s) to yourself."):format(data.name or "this anim kit", tostring(data.fid or "?"))
   end
   local null = {}
   if not gobData then gobData = null end
   local gobName = (gobData and gobData.name) or (gridObject.gobData and gridObject.gobData.name) or getGobName(gridObject:GetModelFileID())
   local gobDisplay = (gobData and gobData.displayid) or (gridObject.gobData and gridObject.gobData.displayid) or 804602
   local text = ''
   if gobs then
      text = "Left Click to spawn %s (%s).\nRight Click to look up."
   else
      text = "Left Click to morph into %s (%s).\nRight Click to look up."
   end
   return (text):format(gobName, gobDisplay)
end

local fakePaginationGODITableOffset = 1
local numPerPage = 8

local fakeFavPrefix = {}
local function buildFavouritesPrefix()
   local list = {}
   local value = g.db and getFavouritesValue()
   if value then
      for key, entry in pairs(getCatalogTable(value - 1)) do
         if viewMode == VIEW_DISPLAYS then
            tinsert(list, { fid = key, name = entry.name, displayid = key })
         elseif viewMode == VIEW_ANIMKITS then
            tinsert(list, { fid = key, name = entry.name, animkit = key })
         elseif viewMode == VIEW_TILESETS then
            tinsert(list, { fid = key, name = entry.name, tile = key })
         else
            tinsert(list, { fid = key, name = entry.name, displayid = entry.displayid })
         end
      end
      if viewMode == VIEW_ANIMKITS or viewMode == VIEW_TILESETS then
         table.sort(list, function(a, b) return a.fid < b.fid end)
      else
         table.sort(list, function(a, b) return tostring(a.name) < tostring(b.name) end)
      end
   end
   fakeFavPrefix = list
   return list
end

local function favouritePrefixEntry(v)
   local n = #fakeFavPrefix
   if v <= n then
      local e = fakeFavPrefix[v]
      return { fid = e.fid, name = e.name, displayid = e.displayid, animkit = e.animkit, tile = e.tile }
   end
   return nil, v - n
end

local page_meta_displays = {
	__index = function(tbl, key)
		if type(key) ~= "number" then return rawget(tbl, key) end
		local favourite, realEntry = favouritePrefixEntry(fakePaginationGODITableOffset + key)
		if favourite then return favourite end

		if realEntry > (#utils.displayIDs-1) then
			return { fid = false }
		end

		local GODI_Data = utils.displayIDs[realEntry]
		GODI_Data.fid = GODI_Data.displayid
		return GODI_Data
	end,
}

local page_meta = {
	__index = function(tbl, key)
		if type(key) ~= "number" then return rawget(tbl, key) end
		local favourite, position = favouritePrefixEntry(fakePaginationGODITableOffset + key)
		if favourite then return favourite end
		local realEntry = position - 1

		if realEntry > (C_Epsilon.GODI_Count()-1) then
			return { fid = false }
		end

		local GODI_Data = C_Epsilon.GODI_Get(realEntry)
		GODI_Data.fid = GODI_Data.fileid
		return GODI_Data
	end,
}
local genericPageTable = setmetatable({}, page_meta)

local top_meta = {
	__index = function(tbl, key)
		if type(key) ~= "number" then return tbl[key] end
		fakePaginationGODITableOffset = (key-1)*numPerPage
		buildFavouritesPrefix()
		return genericPageTable
	end,
}

local fakePaginationGODITable = setmetatable({}, top_meta)

local function getGODIPageCountObjects()
   return math.ceil((C_Epsilon.GODI_Count()-1 + #buildFavouritesPrefix())/numPerPage)
end

local function getGODIPageCountDisplays()
   return math.ceil((#utils.displayIDs-1 + #buildFavouritesPrefix())/numPerPage)
end

local page_meta_animkits = {
	__index = function(tbl, key)
		if type(key) ~= "number" then return rawget(tbl, key) end
		local favourite, position = favouritePrefixEntry(fakePaginationGODITableOffset + key)
		if favourite then return favourite end
		local row = (utils.DB_AnimKits or {})[position]
		if not row then
			return { fid = false }
		end
		return { fid = row[1], name = getAnimKitName(row), animkit = row[1] }
	end,
}

local function getGODIPageCountAnimKits()
   return math.max(1, math.ceil((#(utils.DB_AnimKits or {}) + #buildFavouritesPrefix()) / numPerPage))
end

local page_meta_tilesets = {
	__index = function(tbl, key)
		if type(key) ~= "number" then return rawget(tbl, key) end
		local favourite, position = favouritePrefixEntry(fakePaginationGODITableOffset + key)
		if favourite then return favourite end
		local row = getTileRows()[position]
		if not row then
			return { fid = false }
		end
		return { fid = row[1], name = row[2], tile = row[1] }
	end,
}

local function getGODIPageCountTilesets()
   return math.max(1, math.ceil((#getTileRows() + #buildFavouritesPrefix()) / numPerPage))
end

local getGODIPageCount = getGODIPageCountObjects
getGODIPageCount()

local function ShowGobBrowser()

   ensureFavouritesCatalog()

   local maxgobs = g.db.maxgobs or 5000
   includeEpsilonTiles = g.db.includeEpsilonTiles
   local currentGobList = {}
   local currentRawList = nil
   local selectedGobs = {}
   local currentPage = 1

   local DEFAULT_COLUMNS, DEFAULT_ROWS = 4, 3
   local MIN_W, MIN_H = 500, 420
   local TABS_BOTTOM = -146
   local GRID_LEFT, GRID_TOP = 20, -160
   local BOTTOM_BREAK_Y = 48
   local GRID_RIGHT_PAD = 20
   local SLIDER_GAP, SLIDER_W = 14, 15
   local GRID_BOTTOM_PAD = 62
   local GRID_GUTTER = 10
   local GRID_ROW_GAP = 10
   local CELL_BASE_W, CELL_BASE_H = 160, 180
   local CELL_SCALE_MIN, CELL_SCALE_MAX = 0.8, 2.0
   local CELL_SCALE_DEFAULT = 0.85
   local MAX_COLUMNS, MAX_ROWS = 12, 8

   local CELL_SCALE_VERSION = 1
   if g.db.cellScaleVersion ~= CELL_SCALE_VERSION then
      g.db.cellScale = nil
      g.db.cellScaleVersion = CELL_SCALE_VERSION
   end
   g.db.cellScale = math.max(CELL_SCALE_MIN, math.min(CELL_SCALE_MAX, g.db.cellScale or CELL_SCALE_DEFAULT))

   local function getCellSize(spanW, spanH)
      local w, h = CELL_BASE_W * g.db.cellScale, CELL_BASE_H * g.db.cellScale
      local fit = math.min(1, spanW / w, spanH / h)
      return math.floor(w * fit), math.floor(h * fit)
   end

   local defaultCellW, defaultCellH = math.floor(CELL_BASE_W * g.db.cellScale), math.floor(CELL_BASE_H * g.db.cellScale)
   local DEFAULT_W = math.max(MIN_W, GRID_LEFT + DEFAULT_COLUMNS * defaultCellW + (DEFAULT_COLUMNS - 1) * GRID_GUTTER
      + SLIDER_GAP + SLIDER_W + GRID_RIGHT_PAD + 1)
   local DEFAULT_H = math.max(MIN_H, -GRID_TOP + DEFAULT_ROWS * defaultCellH + (DEFAULT_ROWS - 1) * GRID_ROW_GAP
      + GRID_BOTTOM_PAD + 1)

   local VIEWER_SIZE_VERSION = 12
   if g.db.viewerSizeVersion ~= VIEWER_SIZE_VERSION then
      g.db.viewerWidth, g.db.viewerHeight = nil, nil
      g.db.viewerSizeVersion = VIEWER_SIZE_VERSION
   end

   g.db.idleAlpha = math.max(0.1, math.min(1, g.db.idleAlpha or 1))
   ui.SetIdleAlpha(g.db.idleAlpha)

   local gobFrame = ui.Window(UIParent, g.db.viewerWidth or DEFAULT_W, g.db.viewerHeight or DEFAULT_H, 'Epsilon Viewer');
   gobFrame:Show()

   ui.MakeResizable(gobFrame, MIN_W, MIN_H, nil, nil, function(frame)
      g.db.viewerWidth, g.db.viewerHeight = frame:GetSize()
   end)

   local function computeGrid()
      local w, h = gobFrame:GetSize()
      local spanW = w - GRID_LEFT - GRID_RIGHT_PAD - SLIDER_GAP - SLIDER_W
      local spanH = h + GRID_TOP - GRID_BOTTOM_PAD
      local cw, ch = getCellSize(spanW, spanH)
      local c = math.floor((spanW + GRID_GUTTER) / (cw + GRID_GUTTER))
      local r = math.floor((spanH + GRID_ROW_GAP) / (ch + GRID_ROW_GAP))
      c = math.max(1, math.min(MAX_COLUMNS, c))
      r = math.max(1, math.min(MAX_ROWS, r))
      return c, r, spanW, spanH
   end

   local columns, rows = computeGrid()
   numPerPage = columns * rows

   local function pageResults(rawList)
      return divideGobList(favouritesFirst(rawList), columns, rows)
   end

   local function setResults(rawList)
      currentRawList = rawList
      return pageResults(rawList)
   end

   local PAGE_BREAK_PAD = 8
   local PAGE_BREAK_HEIGHT = 16
   local function createPageBreak()
      local tex = gobFrame:CreateTexture(nil, "ARTWORK")
      tex:SetTexture(ui.ASSETS .. "ViewerPageBreak")
      tex:SetTexCoord(7 / 512, 504 / 512, 0, 1)
      tex:SetHeight(PAGE_BREAK_HEIGHT)
      return tex
   end
   local pageBreakTop = createPageBreak()
   local pageBreakBottom = createPageBreak()

   local GRID_CORNER_H, GRID_CORNER_OFFSET = 48, 6
   local GRID_CORNER_W = GRID_CORNER_H * 2
   local gridCorners = CreateFrame("Frame", nil, gobFrame)
   gridCorners.lines = {}
   local cornerSpecs = {
      { "BOTTOMLEFT", "ViewerPanelCorner", 0, 1, 0, 1 },
      { "TOPRIGHT", "ViewerPanelCornerTop", 0, 1, 0, 1 },
      { "TOPLEFT", "ViewerPanelCorner", 0, 1, 1, 0 },
      { "BOTTOMRIGHT", "ViewerPanelCorner", 1, 0, 0, 1 },
   }
   for _, spec in ipairs(cornerSpecs) do
      local corner = gobFrame:CreateTexture(nil, "BORDER", nil, 7)
      corner:SetTexture(ui.ASSETS .. spec[2])
      corner:SetTexCoord(spec[3], spec[4], spec[5], spec[6])
      corner:SetSize(GRID_CORNER_W, GRID_CORNER_H)
      corner:SetPoint(spec[1], gridCorners, spec[1], 0, 0)
      corner:Hide()
      tinsert(gridCorners.lines, corner)
   end
   function gridCorners:SetCornersShown(shown)
      for _, line in ipairs(self.lines) do line:SetShown(shown) end
   end
   function gridCorners:SetColor(r, g, b)
      for _, line in ipairs(self.lines) do line:SetVertexColor(r, g, b) end
   end

   local gobFrameSlider
   local tabs
   local cells = {}

   local model_actor_OnModelLoaded = function(self)
	local x1, y1, z1, x2, y2, z2 = self:GetActiveBoundingBox()
	if x2 == nil then return end

	local lx = x2 - x1
	local ly = y2 - y1
	local lz = z2 - z1

	if lx == 0 then lx = 12 end
	if ly == 0 then ly = 12 end
	if lz == 0 then lz = 12 end

	local size = math.sqrt(lx ^ 2 + ly ^ 2 + lz ^ 2) * 1.5
	local angle = math.max(lx, ly) < lz and 45 / 3 or 45 / 2
	local camera = self:GetParent():GetActiveCamera()
	if not camera then return end
	camera:SetPitch(math.rad(angle))
	camera:SetYaw(0)
	camera:SetRoll(0)
	camera:SetTarget(0, 0, 0)
	camera:SetMinZoomDistance(size * 0.5)
	camera:SetMaxZoomDistance(size * 2)
	camera:SetZoomDistance(size * 1.43)
	camera:SnapAllInterpolatedValues();

	-- Reset the cameras internal panning offsets
	camera.panningXOffset = 0
	camera.panningYOffset = 0

	-- Always face slightly left
	self:SetYaw(math.pi/1.2)
	self:SetPosition(0,0,0)
   end

   local showCellMenu

   local function createCell()
         local cell = CreateFrame("ModelScene", nil, gobFrame, "ModelSceneMixinTemplate, EpsilonViewerEntryFrameTemplate")
		 local actor = cell:CreateActor(nil, "ModelSceneActorTemplate")

		 actor.onModelLoadedCallback = model_actor_OnModelLoaded
		 actor:SetUseCenterForOrigin(true, true, true)

		 actor._modelScene = cell

		 cell:SetCameraNearClip(0.01)
		 cell:SetCameraFarClip(2 ^ 64)
		 cell.Camera = cell:CreateCameraFromScene(114)
		 cell.Camera:SetPitch(0)
		 cell.Actor = actor

		 actor:SetModelByFileID(130738) --"interface/buttons/talktomequestionmark.m2"

		 cell:EnableMouseWheel(true)
		 cell:SetScript("OnMouseWheel", function(self, delta)
			if viewMode == VIEW_TILESETS then
				local pageScroll = gobFrame:GetScript("OnMouseWheel")
				if pageScroll then pageScroll(gobFrame, delta) end
				return
			end
			local cam = self:GetActiveCamera()
			if not cam then return end
			if cam.OnMouseWheel then
				cam:OnMouseWheel(delta)
			elseif cam.GetZoomDistance and cam.SetZoomDistance then
				local step = (cam:GetMaxZoomDistance() - cam:GetMinZoomDistance()) * 0.1
				local zoom = cam:GetZoomDistance() - delta * step
				zoom = math.max(cam:GetMinZoomDistance(), math.min(cam:GetMaxZoomDistance(), zoom))
				cam:SetZoomDistance(zoom)
			end
		 end)

		 local camera = cell.Camera
		 camera:SetRightMouseButtonXMode(ORBIT_CAMERA_MOUSE_PAN_HORIZONTAL, true);
    	 camera:SetRightMouseButtonYMode(ORBIT_CAMERA_MOUSE_PAN_VERTICAL, true);
		 camera:SetLeftMouseButtonYMode(ORBIT_CAMERA_MOUSE_MODE_PITCH_ROTATION, true);
		 camera.OnUpdate = function(self, elapsed) -- override
			if self:IsLeftMouseButtonDown() then
				local deltaX, deltaY = GetScaledCursorDelta();
				if IsShiftKeyDown() then
					self:HandleMouseMovement(ORBIT_CAMERA_MOUSE_MODE_ROLL_ROTATION, deltaX * self:GetDeltaModifierForCameraMode(ORBIT_CAMERA_MOUSE_MODE_ROLL_ROTATION), not self.buttonModes.leftXinterpolate);
					self:HandleMouseMovement(ORBIT_CAMERA_MOUSE_MODE_ROLL_ROTATION, -deltaY * self:GetDeltaModifierForCameraMode(ORBIT_CAMERA_MOUSE_MODE_ROLL_ROTATION), not self.buttonModes.leftYinterpolate);
				else
					self:HandleMouseMovement(self.buttonModes.leftX, deltaX * self:GetDeltaModifierForCameraMode(self.buttonModes.leftX), not self.buttonModes.leftXinterpolate);
					self:HandleMouseMovement(self.buttonModes.leftY, deltaY * self:GetDeltaModifierForCameraMode(self.buttonModes.leftY), not self.buttonModes.leftYinterpolate);
				end
			end

			if self:IsRightMouseButtonDown() then
				local deltaX, deltaY = GetScaledCursorDelta();
				self:HandleMouseMovement(self.buttonModes.rightX, deltaX * self:GetDeltaModifierForCameraMode(self.buttonModes.rightX), not self.buttonModes.rightXinterpolate);
				self:HandleMouseMovement(self.buttonModes.rightY, -deltaY * self:GetDeltaModifierForCameraMode(self.buttonModes.rightY), not self.buttonModes.rightYinterpolate);
			end

			self:UpdateInterpolationTargets(elapsed);
			self:SynchronizeCamera();
		end

      local BUTTON_H, BUTTON_Y = 20, 6
      function cell:SetButtons()
         local buttonW = math.max(44, math.min(76, math.floor((self:GetWidth() - 40) / 2)))
         self.buttonSelect:ClearAllPoints()
         self.buttonSpawn:ClearAllPoints()
         self.buttonSelect:SetSize(buttonW, BUTTON_H)
         self.buttonSpawn:SetSize(buttonW, BUTTON_H)
         self:LayoutTile()
         if viewMode == VIEW_TILESETS then
            self.buttonSpawn:Hide()
            self.buttonSelect:SetPoint("BOTTOM", self, "BOTTOM", 0, BUTTON_Y)
            return
         end
         self.buttonSpawn:Show()
         self.buttonSpawn:SetText((viewMode == VIEW_ANIMKITS and "Apply") or (gobs and "Spawn") or "Morph")
         self.buttonSelect:SetPoint("BOTTOMRIGHT", self, "BOTTOM", -2, BUTTON_Y)
         self.buttonSpawn:SetPoint("BOTTOMLEFT", self, "BOTTOM", 2, BUTTON_Y)
		 end

		 -- Pass thru functions for the actor:
		 local function stopAnimKit()
			if cell.playingAnimKit then
				actor:StopAnimationKit()
				cell.playingAnimKit = nil
			end
		 end
		 cell.TileTexture = cell:CreateTexture(nil, "ARTWORK")
		 cell.TileTexture:Hide()
		 cell.TileMask = cell:CreateMaskTexture()
		 cell.TileMask:SetTexture(ui.ASSETS .. "ViewerTileMask.tga", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
		 cell.TileMask:SetAllPoints(cell.TileTexture)
		 cell.TileTexture:AddMaskTexture(cell.TileMask)
		 local TILE_TOP, TILE_BOTTOM, TILE_SIDE = 24, 32, 10
		 function cell:LayoutTile()
			local size = math.max(16, math.min(self:GetWidth() - TILE_SIDE * 2, self:GetHeight() - TILE_TOP - TILE_BOTTOM))
			self.TileTexture:ClearAllPoints()
			self.TileTexture:SetSize(size, size)
			self.TileTexture:SetPoint("CENTER", self, "TOP", 0, -TILE_TOP - (self:GetHeight() - TILE_TOP - TILE_BOTTOM) / 2)
		 end
		 local function hideTile()
			cell.TileTexture:Hide()
			actor:Show()
		 end
		 function cell:SetTile(fileID)
			stopAnimKit()
			actor:ClearModel()
			actor:Hide()
			self.TileTexture:SetTexture(fileID)
			self:LayoutTile()
			self.TileTexture:Show()
		 end

		 function cell:SetModel(id)
         stopAnimKit()
         hideTile()
         if gobs or id == 130738 then
            actor:SetModelByFileID(id)
         else
            actor:SetModelByCreatureDisplayID(id)
         end
		 end
		 function cell:SetAnimKit(kitId)
			stopAnimKit()
			hideTile()
			actor:SetModelByUnit("player")
			actor:PlayAnimationKit(kitId, true)
			cell.playingAnimKit = kitId
		 end
		 function cell:GetModelFileID()
			return actor:GetModelFileID()
		 end
		 function cell:GetItemID()
			if viewMode == VIEW_ANIMKITS or viewMode == VIEW_TILESETS then return self.gobData and self.gobData.fid end
			return actor:GetModelFileID()
		 end

		 cell.FavouriteStar = cell:CreateTexture(nil, "OVERLAY", nil, 7)
		 cell.FavouriteStar:SetAtlas("collections-icon-favorites")
		 cell.FavouriteStar:SetDesaturated(true)
		 cell.FavouriteStar:SetVertexColor(unpack(ui.HIGHLIGHT_COLOR))
		 cell.FavouriteStar:SetSize(35, 35)
		 cell.FavouriteStar:SetPoint("TOPLEFT", cell, "TOPLEFT", -9, 9)
		 cell.FavouriteStar:Hide()
		 function cell:UpdateFavouriteStar()
			self.FavouriteStar:SetShown(self.gobData and self.gobData.fid and isFavourite(self.gobData) or false)
		 end

		 cell:HookScript("OnMouseDown", function(self, button)
			if button == "RightButton" then
				self.rightDownX, self.rightDownY = GetCursorPosition()
			end
		 end)
		 cell:HookScript("OnMouseUp", function(self, button)
			if button ~= "RightButton" or not self.rightDownX then return end
			local x, y = GetCursorPosition()
			local moved = math.abs(x - self.rightDownX) + math.abs(y - self.rightDownY)
			self.rightDownX, self.rightDownY = nil, nil
			if moved < 6 and showCellMenu then showCellMenu(self) end
		 end)

		 cell:HookScript("OnEnter", function(self)
			if viewMode ~= VIEW_ANIMKITS or not (self.gobData and self.gobData.fid) then return end
			local row = getAnimKitRow(self.gobData.fid)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText("Anim Kit " .. self.gobData.fid, 1, 1, 1)
			if row and row[2] then
				for name in row[2]:gmatch("[^\n]+") do GameTooltip:AddLine(name, 1, 0.82, 0) end
			else
				GameTooltip:AddLine("(no animation names)", 0.6, 0.6, 0.6)
			end
			GameTooltip:AddLine("Right-click for options", 0.5, 0.8, 1)
			GameTooltip:Show()
		 end)
		 cell:HookScript("OnEnter", function(self)
			if viewMode ~= VIEW_TILESETS or not (self.gobData and self.gobData.fid) then return end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(tostring(self.gobData.fid), 1, 1, 1)
			local zone = getTileZone(self.gobData.name)
			if zone then GameTooltip:AddLine("Zone: " .. zone, 1, 1, 1) end
			if self.gobData.name then GameTooltip:AddLine(self.gobData.name, 1, 0.82, 0, true) end
			GameTooltip:Show()
		 end)
		 cell:HookScript("OnLeave", function(self)
			if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
		 end)

         local gobName = getGobName(cell:GetModelFileID()) --Keep only the name of the game object
         cell.label = ui.Label(cell, gobName, 10);
         cell.label:SetJustifyH("CENTER")
         cell.label:SetWordWrap(false)
         cell.label:SetPoint("TOP", cell, "TOP", 0, -9);

         --Button for gob selection
         local ButtonWSize = 76
         local ButtonHSize = 20
         cell.buttonSelect = ui.ViewerButton(cell, ButtonWSize, ButtonHSize, "Select");
         cell.buttonSelect:SetPoint("BOTTOMRIGHT", cell, "BOTTOM", -2, 6);
         cell.buttonSelect:SetScript("OnClick", function()


            local isGobAlreadyInThere = false --In case someone want to glitch it.
            for k, v in pairs(selectedGobs) do
               if cell.label:GetText() == getGobName(v.id, {name = v.name}) then
                  isGobAlreadyInThere = true
               end
            end

            if not cell.buttonSelect.selected and not isGobAlreadyInThere then
                  cell.buttonSelect.selected = true
                  cell.buttonSelect:LockHighlight()
                  tinsert(selectedGobs, { id = cell:GetItemID(), displayid = cell.gobData.displayid, name = cell.gobData.name} )
            elseif cell.buttonSelect.selected then
               cell.buttonSelect.selected = false
               cell.buttonSelect:UnlockHighlight()
               for k, v in ipairs(selectedGobs) do
                  if v.id == cell:GetItemID() then
                     table.remove(selectedGobs, k)
                  end
               end
            else
               print("\124cFF4594C1[Epsilon_Viewer]\124r - Can't select the same gob twice.")
            end
         end)
         ui.Tooltip(cell.buttonSelect, "Select this object to add/remove it from a catalog.")

         --Button for gob spawn
         cell.buttonSpawn = ui.ViewerButton(cell, ButtonWSize, ButtonHSize, "Spawn");
         cell.buttonSpawn:RegisterForClicks("RightButtonUp", "LeftButtonUp")
         cell.buttonSpawn:SetScript("OnClick", function(self, arg1) --Will tell us what button was used to click it.
			local gobData = cell.gobData
			if viewMode == VIEW_ANIMKITS then
				if arg1 == "LeftButton" then useAnimKit(gobData) end
				return
			end
			local gobName = gobData.name or getGobName(cell:GetModelFileID())
			local gobDisplayID

         if gobs then
            if arg1 == "LeftButton" then --Spawning
                  if cell:GetModelFileID() == 130738 then gobDisplayID = -804602 else gobDisplayID = cell.gobData.displayid end --if talktomequestion_ltblue then displayid is...
                  print("\124cFF4594C1[Epsilon_Viewer]\124r - Spawning : "..gobName)
                  SendChatMessage(".gob spawn "..gobDisplayID, "GUILD")
               else --Lookup
               gobName = gobName:gsub("%.m2", ""):gsub("%.wmo", "")
               local command = ".lookup object "
               if gobName:find("buildingtile") then
               command = ".lookup tile "
               gobName = gobName:gsub("_[0-9]+$", "")
               elseif gobName:find("buildingplane") then
               command = ".lookup plane "
               gobName = gobName:gsub("_[0-9]+$", "")
               end
               print("\124cFF4594C1[Epsilon_Viewer]\124r - Searching : "..gobName)
                  SendChatMessage(command..gobName, "GUILD")
               end
            else
               if arg1 == "LeftButton" then
                  if cell:GetModelFileID() == 130738 then gobDisplayID = -804602 else gobDisplayID = cell.gobData.displayid end --if talktomequestion_ltblue then displayid is...
                     if not IsShiftKeyDown() then
                        print("\124cFF4594C1[Epsilon_Viewer]\124r - Morphing into : "..gobName)
                        SendChatMessage(".morph "..gobDisplayID, "GUILD")
                     else
                        SendChatMessage(".phase forge npc create " .. gobDisplayID, "GUILD")
                  end
               else
                  print("\124cFF4594C1[Epsilon_Viewer]\124r - Searching : "..gobName)
                  SendChatMessage(".lookup displayid creature "..gobName, "GUILD")
               end
            end
         end)
         cell.buttonSpawn:SetPoint("BOTTOMLEFT", cell, "BOTTOM", 2, 6);
         cell.buttonSpawn:SetFrameLevel(10) --Force SpawnButton to be on top of displayidDropdown
         ui.ApplyEntryFrameArt(cell)
         ui.AttachEntryHighlight(cell, cell.buttonSelect, cell.buttonSpawn)
         ui.AttachHoverRotation(cell, actor)
         ui.Tooltip(cell.buttonSpawn, function()
            return getSpawnTooltipText(cell, cell.gobData)
         end)

         return cell
   end

   local function layoutCells()
      local count = columns * rows
      for k = #cells + 1, count do
         cells[k] = createCell()
      end

      local _, _, spanW, spanH = computeGrid()
      local cellW, cellH = getCellSize(spanW, spanH)
      local gridW = columns * cellW + (columns - 1) * GRID_GUTTER
      local gridH = rows * cellH + (rows - 1) * GRID_ROW_GAP
      local left = GRID_LEFT + math.floor((spanW - gridW) / 2)
      local top = GRID_TOP - math.floor((spanH - gridH) / 2)

      for k, cell in ipairs(cells) do
         if k <= count then
            local i = math.floor((k - 1) / columns) + 1
            local j = ((k - 1) % columns) + 1
            cell:ClearAllPoints()
            cell:SetSize(cellW, cellH)
            cell:SetPoint("TOPLEFT", gobFrame, "TOPLEFT",
               left + (j - 1) * (cellW + GRID_GUTTER),
               top - (i - 1) * (cellH + GRID_ROW_GAP))
            cell.label:SetWidth(cellW - 20)
            cell:SetButtons()
            cell:SetShown(not cell.isEmpty)
         else
            cell:Hide()
         end
      end

      gridCorners:ClearAllPoints()
      gridCorners:SetPoint("TOPLEFT", gobFrame, "TOPLEFT", left - GRID_CORNER_OFFSET, top + GRID_CORNER_OFFSET)
      gridCorners:SetSize(gridW + GRID_CORNER_OFFSET * 2, gridH + GRID_CORNER_OFFSET * 2)

      local breakLeft = left - PAGE_BREAK_PAD
      local breakRight = left + gridW + SLIDER_GAP + SLIDER_W + PAGE_BREAK_PAD
      pageBreakTop:ClearAllPoints()
      pageBreakTop:SetPoint("LEFT", gobFrame, "TOPLEFT", breakLeft, TABS_BOTTOM)
      pageBreakTop:SetPoint("RIGHT", gobFrame, "TOPLEFT", breakRight, TABS_BOTTOM)
      pageBreakBottom:ClearAllPoints()
      pageBreakBottom:SetPoint("LEFT", gobFrame, "BOTTOMLEFT", breakLeft, BOTTOM_BREAK_Y)
      pageBreakBottom:SetPoint("RIGHT", gobFrame, "BOTTOMLEFT", breakRight, BOTTOM_BREAK_Y)

      if tabs then
         tabs:ClearAllPoints()
         tabs:SetPoint("BOTTOM", gobFrame, "TOPLEFT", math.floor((breakLeft + breakRight) / 2), TABS_BOTTOM + 2)
      end

      if gobFrameSlider then
         gobFrameSlider:ClearAllPoints()
         gobFrameSlider:SetPoint("TOPLEFT", gobFrame, "TOPLEFT", left + gridW + SLIDER_GAP, top)
         gobFrameSlider:SetSize(SLIDER_W, gridH)
      end
   end

   layoutCells()


   local currentPageLabel = ui.Label(gobFrame, "1/1", 14, 150, 30) --Label indicating page number
   currentPageLabel:SetJustifyH('CENTER');

   gobFrameSlider = ui.VerticalSlider(gobFrame, SLIDER_W, 520, 1, 1, 1)
   gobFrameSlider:SetFrameLevel(15)
   layoutCells()
   local function scrollPages(_, delta)
      local value = gobFrameSlider:GetValue()
      if delta >= 1 then
         gobFrameSlider:SetValue(value-1)
      else
         gobFrameSlider:SetValue(value+1)
      end
   end
   gobFrameSlider:SetScript("OnMouseWheel", scrollPages)
   gobFrame:EnableMouseWheel(true)
   gobFrame:SetScript("OnMouseWheel", scrollPages)

   local function updateNamesLabel() --Called to update the names
      for k = 1, columns * rows do
         local cell = cells[k]
         local gobName = (cell.gobData and cell.gobData.name) or getGobName(cell:GetModelFileID())
         if viewMode == VIEW_TILESETS and cell.gobData and cell.gobData.fid then gobName = tostring(cell.gobData.fid) end
         if not gobName then gobName = "<no name found>" end
         if string.len(gobName) > 32 then gobName = string.sub(gobName, 1, 32)..".." end
         cell.label:SetText(gobName);
      end
   end

   local function updateGobGrid(resultList, page)
      if resultList == nil then return nil end
      local localResult = utils.deepcopy(resultList)
      for index = 1, columns * rows do
         local cell = cells[index]
			local resultData = localResult[page][index]

			local gobName = resultData.name or getGobName(resultData.fid)
			if gobName == "" then gobName = ("<INVALID DISPLAY-%s>"):format(resultData.fid) end
			cell.isEmpty = not resultData.fid
			cell:SetShown(not cell.isEmpty)
			cell:SetButtons()
			if cell.isEmpty then
			elseif viewMode == VIEW_ANIMKITS then
            cell:SetAnimKit(resultData.fid)
			elseif viewMode == VIEW_TILESETS then
            cell:SetTile(resultData.fid)
			elseif not gobName:find("%.m2") then
            if gobs then
               cell:SetModel(130738)
            else
               cell:SetModel(75065)
            end
			else
				cell:SetModel(resultData.fid)
			end
            cell.buttonSelect.selected = false
            cell.buttonSelect:UnlockHighlight()
            cell.gobData = resultData
            cell:UpdateFavouriteStar()
      end
      updateNamesLabel()
      currentPage = page
	  selectedGobs = {}
	  local numPages = ((resultList == fakePaginationGODITable) and getGODIPageCount()) or #localResult
      currentPageLabel:SetText(page..'/'..numPages)
      gobFrameSlider:SetMinMaxValues(1, numPages)
      if currentPage == 1 then
         gobFrameSlider:SetValue(1)
      end

   end

   local function goToPage(page)
      if currentGobList and currentGobList ~= fakePaginationGODITable and currentRawList then
         currentGobList = pageResults(currentRawList)
         page = math.max(1, math.min(page, #currentGobList))
      end
      updateGobGrid(currentGobList, page)
   end

   gobFrameSlider:SetScript("OnValueChanged", function(self,value,userInput)

      if value ~= currentPage then
         goToPage(value)
      end

   end)

   local function onWindowResized()
      local newColumns, newRows = computeGrid()
      if newColumns == columns and newRows == rows then
         layoutCells()
         return
      end

      local firstIndex = (currentPage - 1) * columns * rows + 1
      columns, rows = newColumns, newRows
      numPerPage = columns * rows
      layoutCells()

      if currentGobList ~= fakePaginationGODITable and currentRawList then
         currentGobList = pageResults(currentRawList)
      end
      if currentGobList and (currentGobList == fakePaginationGODITable or currentGobList[1]) then
         local newPage = math.floor((firstIndex - 1) / numPerPage) + 1
         local numPages = ((currentGobList == fakePaginationGODITable) and getGODIPageCount()) or #currentGobList
         newPage = math.max(1, math.min(newPage, numPages))
         updateGobGrid(currentGobList, newPage)
         gobFrameSlider:SetValue(newPage)
      end
   end

   gobFrame:HookScript("OnSizeChanged", onWindowResized)


   local catalogListScrollDown = ui.Dropdown(gobFrame, 140, g.db.catalogNameList, 1) --List all catalogs so that the player can chose which one he wants
   catalogListScrollDown.OnValueChanged = function(self, value)

      if value > 1 then --if not default, show everything in the catalog

         selectedCatalog(value)
         currentGobList = setResults(getGobList(" ", value, maxgobs, includeEpsilonTiles))
         updateGobGrid(currentGobList, 1)

      else --if default, show all objects using the fakePaginationGODITable system

         selectedCatalog(value)
		   currentGobList = fakePaginationGODITable
         updateGobGrid(currentGobList, 1)

      end

   end;


   local cellMenuFrame = CreateFrame("Frame", "EpsilonViewerCellMenu", gobFrame, "UIDropDownMenuTemplate")

   local function toggleFavourite(cell)
      local value = getFavouritesValue()
      local key, entry = getCatalogKeyAndEntry(cell.gobData)
      if not value or key == nil then return end
      local favourites = getCatalogTable(value - 1)
      local name = cell.gobData.name or tostring(key)
      if favourites[key] then
         favourites[key] = nil
         print("\124cFF4594C1[Epsilon_Viewer]\124r - Removed from Favourites: " .. name)
      else
         favourites[key] = entry
         print("\124cFF4594C1[Epsilon_Viewer]\124r - Added to Favourites: " .. name)
      end

      if catalogListScrollDown:GetValue() == value then
         selectedCatalog(value)
         currentGobList = setResults(getGobList(" ", value, maxgobs, includeEpsilonTiles))
         if currentGobList then
            updateGobGrid(currentGobList, math.max(1, math.min(currentPage, #currentGobList)))
            gobFrameSlider:SetValue(currentPage)
         end
      else
         cell:UpdateFavouriteStar()
      end
   end

   local function addToCatalogue(cell, value)
      local key, entry = getCatalogKeyAndEntry(cell.gobData)
      local catalogue = g.db.catalogNameList[value]
      if key == nil or not catalogue then return end
      local t = getCatalogTable(value - 1)
      local name = cell.gobData.name or tostring(key)
      if t[key] then
         print("\124cFF4594C1[Epsilon_Viewer]\124r - " .. name .. " is already in '" .. catalogue.text .. "'.")
         return
      end
      t[key] = entry
      print("\124cFF4594C1[Epsilon_Viewer]\124r - Added " .. name .. " to '" .. catalogue.text .. "'.")
      if catalogListScrollDown:GetValue() == value then
         selectedCatalog(value)
         currentGobList = setResults(getGobList(" ", value, maxgobs, includeEpsilonTiles))
         if currentGobList then
            updateGobGrid(currentGobList, math.max(1, math.min(currentPage, #currentGobList)))
            gobFrameSlider:SetValue(currentPage)
         end
      end
   end

   showCellMenu = function(cell)
      local data = cell.gobData
      if not data or not data.fid then return end
      local menu = {
         { text = data.name or tostring(data.fid), isTitle = true, notCheckable = true },
         {
            text = isFavourite(data) and "Remove Favourite" or "Add Favourite",
            notCheckable = true,
            func = function() toggleFavourite(cell) end,
         },
      }
      local key = getCatalogKeyAndEntry(data)
      local catalogues = {}
      for _, catalogue in ipairs(g.db.catalogNameList) do
         if catalogue.value > 1 and not catalogue.favourites then
            local value = catalogue.value
            local already = key ~= nil and getCatalogTable(value - 1)[key] ~= nil
            tinsert(catalogues, {
               text = catalogue.text,
               checked = already,
               disabled = already,
               func = function()
                  addToCatalogue(cell, value)
                  CloseDropDownMenus()
               end,
            })
         end
      end
      if #catalogues == 0 then
         tinsert(catalogues, { text = "No catalogues yet", notCheckable = true, disabled = true })
      end
      tinsert(menu, {
         text = "Add to Catalogue",
         notCheckable = true,
         hasArrow = true,
         keepShownOnClick = true,
         menuList = catalogues,
      })

      if viewMode == VIEW_OBJECTS then
         tinsert(menu, {
            text = "Spawn Object",
            notCheckable = true,
            func = function()
               local entryID = data.displayid
               if cell:GetModelFileID() == 130738 then entryID = -804602 end
               if not entryID then return end
               print("\124cFF4594C1[Epsilon_Viewer]\124r - Spawning : " .. (data.name or tostring(entryID)))
               SendChatMessage(".gob spawn " .. entryID, "GUILD")
            end,
         })


         tinsert(menu, {
            text = "Lookup Object",
            notCheckable = true,
            func = function()
               local lookupName = (data.name or ""):gsub("%.m2$", ""):gsub("%.wmo$", "")
               print("\124cFF4594C1[Epsilon_Viewer]\124r - Searching : " .. lookupName)
               SendChatMessage(".look object " .. lookupName, "GUILD")
            end,
         })
      end
      if viewMode == VIEW_ANIMKITS then
         tinsert(menu, {
            text = "Apply Anim Kit",
            notCheckable = true,
            func = function() useAnimKit(data) end,
         })
      end
      tinsert(menu, { text = CANCEL, notCheckable = true, func = function() CloseDropDownMenus() end })
      EasyMenu(menu, cellMenuFrame, "cursor", 0, 0, "MENU")
   end

   local function deleteCatalog(catalogValue)
      if isFavouritesValue(catalogValue) then
         print("\124cFF4594C1[Epsilon_Viewer]\124r - The Favourites catalog can't be deleted.")
         return
      end
      -- Verify if catalog's position is valid
      if catalogValue > 1 and catalogValue <= #g.db.catalogNameList then
         local usedSlots = #g.db.catalogNameList - 1
         for _, key in pairs(CATALOG_STORAGE) do
            local t = g.db[key]
            if t then
               for i = catalogValue - 1, usedSlots do t[i] = t[i + 1] end
            end
         end

         -- Delete the displayid of catalogNameList
         local deletedName = g.db.catalogNameList[catalogValue].text
         table.remove(g.db.catalogNameList, catalogValue)

         -- Update other's catalog positions
         for _, catalog in ipairs(g.db.catalogNameList) do
               if catalog.value > catalogValue then
                  catalog.value = catalog.value - 1
               end
         end

         catalogListScrollDown:SetOptions(g.db.catalogNameList)
         catalogListScrollDown:SetValue(1)

         print("\124cFF4594C1[Epsilon_Viewer]\124r - Catalog '"..deletedName.."' deleted successfully.")

      else
         print("\124cFF4594C1[Epsilon_Viewer]\124r - Can't delete the default catalog.")
      end
   end


   local function addCatalog(name)

      if name ~= nil and name:len() > 2 then
         local value = #g.db.catalogNameList+1
         for mode in pairs(CATALOG_STORAGE) do
            g.db[CATALOG_STORAGE[mode]] = g.db[CATALOG_STORAGE[mode]] or {}
            g.db[CATALOG_STORAGE[mode]][value - 1] = {}
         end
         tinsert(g.db.catalogNameList, {text = name, value = value})
         catalogListScrollDown:SetOptions(g.db.catalogNameList)
         print("\124cFF4594C1[Epsilon_Viewer]\124r - Catalog '"..name.."' added successfully !")
         return value
      else
         print("\124cFF4594C1[Epsilon_Viewer]\124r - Catalog could not be added, please enter a valid name.")
         return nil
      end
   end

   local function importCatalog(name, importString, importType)
      local catalogPos =  addCatalog(name)
      if catalogPos ~= nil then
         catalogPos = catalogPos - 1
         local mode = (importType == 2 and VIEW_DISPLAYS) or (importType == 3 and VIEW_ANIMKITS) or (importType == 4 and VIEW_TILESETS) or VIEW_OBJECTS
         g.db[CATALOG_STORAGE[mode]][catalogPos] = utils.deserialize(importString)
      end
   end


   local catalogNewOrDelete = ui.Button(gobFrame, 120, 26, 'Catalogue Manager'); --Catalog Manager, to create and remove catalogs.
   local catalogManager, catalogManagerList, deleteCatalogLabel, deleteCatalogButton, newCatalogName, newCatalogLabel, newCatalogButton, renameCatalogLabel, renameCatalogList, renameCatalogName, renameCatalogButton
   catalogNewOrDelete:SetScript("OnClick", function()

      if not catalogManager then
         catalogManager = ui.Window(UIParent, 300, 500, "Catalogue Manager", { strata = "HIGH" })
         catalogManager:Show()


         --Delete a catalog

         catalogManagerList = ui.Dropdown(catalogManager, 225, g.db.catalogNameList, 1)
         catalogManagerList:SetFrameLevel(21)
         deleteCatalogLabel = ui.Label(catalogManager, "-- Delete a Catalog --", nil, nil, nil, "GameFontNormal")
         --deleteCatalogLabel:SetFrameLevel(21)
         deleteCatalogButton = ui.Button(catalogManager, 80, 24, "Confirm")
         deleteCatalogButton:SetScript('OnClick', function()

            local deleteValue = catalogManagerList:GetValue()
            if not deleteValue or deleteValue <= 1 or not g.db.catalogNameList[deleteValue] then
               print("\124cFF4594C1[Epsilon_Viewer]\124r - Can't delete the default catalog.")
               return
            end
            if isFavouritesValue(deleteValue) then
               print("\124cFF4594C1[Epsilon_Viewer]\124r - The Favourites catalog can't be deleted.")
               return
            end

            ui.Confirm("Delete "..g.db.catalogNameList[deleteValue].text.."?", "Are you sure you want to delete this catalog?", function()
               deleteCatalog(deleteValue)
               catalogManagerList:SetOptions(g.db.catalogNameList)
               catalogManagerList:SetValue(1)
               catalogManager.closeBtn:Click()
            end, "Delete")

         end);
         deleteCatalogButton:SetFrameLevel(21)


         --Add a catalog
         newCatalogName = ui.EditBox(catalogManager, 225, 22, "Name");
         newCatalogName:SetFrameLevel(21)
         newCatalogLabel = ui.Label(catalogManager, "-- Create a Catalog --", nil, nil, nil, "GameFontNormal")
         --newCatalogLabel:SetFrameLevel(21)
         newCatalogButton = ui.Button(catalogManager, 80, 24, "Confirm")
         newCatalogButton:SetScript('OnClick', function()

            local catalogTitle = newCatalogName:GetText()
            addCatalog(catalogTitle)
            catalogManagerList:SetOptions(g.db.catalogNameList)
            catalogManager.closeBtn:Click()

         end);
         newCatalogButton:SetFrameLevel(21)

         --Rename a Catalog
         renameCatalogLabel = ui.Label(catalogManager, "-- Rename a Catalog --", nil, nil, nil, "GameFontNormal")
         renameCatalogList = ui.Dropdown(catalogManager, 225, g.db.catalogNameList, 1)
         renameCatalogList:SetFrameLevel(21)
         renameCatalogName = ui.EditBox(catalogManager, 225, 22, "New Catalog's name");
         renameCatalogName:SetFrameLevel(21)
         renameCatalogButton = ui.Button(catalogManager, 80, 24, "Confirm")
         renameCatalogButton:SetScript('OnClick', function()

            local renameValue =  renameCatalogList:GetValue()
            local newName = renameCatalogName:GetText()
            if isFavouritesValue(renameValue) then
               print("\124cFF4594C1[Epsilon_Viewer]\124r - The Favourites catalog can't be renamed.")
            elseif renameValue > 1 and newName:len() <= 2 then
               print("\124cFF4594C1[Epsilon_Viewer]\124r - Please enter a valid new name (3+ characters).")
            elseif renameValue > 1 then
               local oldName = g.db.catalogNameList[renameValue].text
               g.db.catalogNameList[renameValue].text = newName
               print("\124cFF4594C1[Epsilon_Viewer]\124r - Changed name of "..oldName.." to "..newName..". ")
               catalogManagerList:SetOptions(g.db.catalogNameList)
               if renameValue == catalogListScrollDown:GetValue() then catalogListScrollDown:SetValue(renameValue, newName) end
               catalogListScrollDown:SetOptions(g.db.catalogNameList)
               catalogManager.closeBtn:Click()
            else
               print("\124cFF4594C1[Epsilon_Viewer]\124r - You can't rename the default catalog. ")
            end

         end);
         renameCatalogButton:SetFrameLevel(21)

         --Positionning
         catalogManagerList:SetPoint("TOP", catalogManager, "TOP", 0, -80);
         deleteCatalogLabel:SetPoint("BOTTOM", catalogManagerList, "TOP", 0, 8);
         deleteCatalogButton:SetPoint("TOP", catalogManagerList, "BOTTOM", 0, -12);
         newCatalogName:SetPoint("TOP", deleteCatalogButton, "BOTTOM", 0, -55);
         newCatalogLabel:SetPoint("BOTTOM", newCatalogName, "TOP", 0, 12);
         newCatalogButton:SetPoint("TOP", newCatalogName, "BOTTOM", 0, -16);
         renameCatalogLabel:SetPoint("BOTTOM", renameCatalogList, "TOP", 0, 8);
         renameCatalogList:SetPoint("TOP", newCatalogButton, "BOTTOM", 0, -50);
         renameCatalogName:SetPoint("TOP", renameCatalogList, "BOTTOM", 0, -16);
         renameCatalogButton:SetPoint("TOP", renameCatalogName, "BOTTOM", 0, -16);
      else
         catalogManagerList:SetOptions(g.db.catalogNameList)
         renameCatalogList:SetOptions(g.db.catalogNameList)
         newCatalogName:SetText("")
         renameCatalogName:SetText("")
         catalogManager:Show()
      end
   end)


   local function isGobInUserCatalog(value, fid)
      return getCatalogTable(value)[fid] ~= nil
   end

   local function selectedKeyAndEntry(j)
      return getCatalogKeyAndEntry({ fid = j.id, displayid = j.displayid, name = j.name or getGobName(j.id) })
   end


   local addOrRemoveFromCatalog = ui.Button(gobFrame, 104, 26, 'Add / Remove'); -- Add or Remove Gob(s) from a catalog
   addOrRemoveFromCatalog:RegisterForClicks("RightButtonUp", "LeftButtonUp")
   ui.Tooltip(addOrRemoveFromCatalog, "Left Click to add or remove selected gobs from a catalog.\nRight Click to convert the current result to a new catalog.")
   local listLabel, catalogGOBWindow, addOrRemoveLabel, catalogGOBlist, optionDropDown, confirmButton
   addOrRemoveFromCatalog:SetScript("OnClick", function(self, arg1)
      if arg1 == 'LeftButton' then
         if #selectedGobs > 0 then
            listLabel = "You selected "..#selectedGobs.." gobs."
            if not catalogGOBWindow then
               --[[ I never found a way to implement this properly, so i prefer not to. - Warli
               local listLabel = "list of selected Gobs:"
               local countOfDot = 0
               local status = 2
               for i, j in pairs(selectedGobs) do
                  listLabel = listLabel.." "..(j.name or getGobName(j.id))..";"
                  countOfDot = countOfDot + 1 --Window adapt
               end

               if countOfDot > 2 then status = countOfDot end --Yes, it is dumb
               ]]

               catalogGOBWindow = ui.Window(UIParent, 320, 220, "Add or Remove", { strata = "HIGH" })
               catalogGOBWindow:Show()

               --

               addOrRemoveLabel = ui.Label(catalogGOBWindow, listLabel, 11, 260);
               addOrRemoveLabel:SetJustifyH('CENTER');

               catalogGOBlist = ui.Dropdown(catalogGOBWindow, 180, g.db.catalogNameList, 1)
               catalogGOBlist:SetFrameLevel(21)

               local options = {
                  {text = "Add", value = 1},
                  {text = "Remove", value = 2}
               }

               optionDropDown = ui.Dropdown(catalogGOBWindow, 180, options, 1)
               optionDropDown:SetFrameLevel(21)

               confirmButton = ui.Button(catalogGOBWindow, 180, 24, 'Confirm');
               confirmButton:SetFrameLevel(21)
               confirmButton:SetScript('OnClick', function()

                  local value = catalogGOBlist:GetValue() - 1

                  if catalogGOBlist:GetValue() ~= 1 then

                     if optionDropDown:GetValue() == 1 then --Add

                        local addedGobs = "\124cFF4594C1[Epsilon_Viewer]\124r - Those gobs were successfully added to the catalog : "
                        local notAddedGobs = "\124cFF4594C1[Epsilon_Viewer]\124r - Those gobs already are in the catalog : "
                        local DoesAnyGobWereAdded = false
                        local WasThereAnyGobInHereAlready = false

                        for i, j in pairs(selectedGobs) do
                           local id, entry = selectedKeyAndEntry(j)
                           if isGobInUserCatalog(value, id) then --Already in there
                              notAddedGobs = notAddedGobs..""..(j.name or getGobName(j.id)).."; "
                              WasThereAnyGobInHereAlready = true
                           else
                              DoesAnyGobWereAdded = true
                              addedGobs = addedGobs..""..(j.name or getGobName(j.id)).."; "
                              getCatalogTable(value)[id] = entry
                           end
                        end

                        if catalogListScrollDown:GetValue() == (value + 1) then --refresh if same catalog
                           selectedCatalog(catalogListScrollDown:GetValue())
                           currentGobList = setResults(getGobList(" ", catalogListScrollDown:GetValue(), maxgobs, includeEpsilonTiles))
                           updateGobGrid(currentGobList, 1)
                        end

                        if DoesAnyGobWereAdded then print(addedGobs) else print(addedGobs.." None.") end
                        if  WasThereAnyGobInHereAlready then print(notAddedGobs) end
                        catalogGOBWindow.closeBtn:Click()

                     else --Remove

                        local removedGobs = "\124cFF4594C1[Epsilon_Viewer]\124r - Those gobs were successfully removed from the catalog : "
                        local gobNotInUserCatalog = "\124cFF4594C1[Epsilon_Viewer]\124r - Those gobs were not in the catalog : "
                        local WasThereAnyRemovedGob = false
                        local WasThereAnyMissingGob = false

                        local function confirmRemove()
                                 for i, j in pairs(selectedGobs) do
                                    local id = selectedKeyAndEntry(j)
                                    if isGobInUserCatalog(value, id) then --In there, as expected.
                                       WasThereAnyRemovedGob = true
                                       removedGobs = removedGobs..""..(j.name or getGobName(j.id)).."; "
                                       getCatalogTable(value)[id] = nil
                                    else
                                       WasThereAnyMissingGob = true
                                       gobNotInUserCatalog = gobNotInUserCatalog..""..(j.name or getGobName(j.id)).."; "
                                    end
                                 end
                                 if catalogListScrollDown:GetValue() == (value + 1) then --refresh if same catalog
                                    selectedCatalog(catalogListScrollDown:GetValue())
                                    currentGobList = setResults(getGobList(" ", catalogListScrollDown:GetValue(), maxgobs, includeEpsilonTiles))
                                    updateGobGrid(currentGobList, 1)
                                 end
                                 if WasThereAnyRemovedGob then print(removedGobs) else print(removedGobs.." None.") end
                                 if WasThereAnyMissingGob then print(gobNotInUserCatalog) end
                                 catalogGOBWindow.closeBtn:Click()
                        end

                        ui.Confirm("Remove all "..#selectedGobs.." gobs from this catalog?", "Are you sure?", confirmRemove, "Remove")
                     end

                  else print("\124cFF4594C1[Epsilon_Viewer]\124r - You can't add or remove gobs from the Default list.") end

               end)


               addOrRemoveLabel:SetPoint("TOP", catalogGOBWindow, "TOP", 0, -40);
               catalogGOBlist:SetPoint("BOTTOM", optionDropDown, "TOP", 0, 4);
               optionDropDown:SetPoint("BOTTOM", confirmButton, "TOP", 0, 6);
               confirmButton:SetPoint("BOTTOM", catalogGOBWindow, "BOTTOM", 0, 22);
            else
               addOrRemoveLabel:SetText(listLabel)
               catalogGOBlist:SetOptions(g.db.catalogNameList)
               catalogGOBWindow:Show()
            end

         else
            print("\124cFF4594C1[Epsilon_Viewer]\124r - No GOB has been selected.")
         end
      else --if right click, add the whole research as a catalog

         local newCatalogFromSearchResult = ui.Window(UIParent, 260, 180, "Result to Catalog", { strata = "HIGH" })
         newCatalogFromSearchResult:Show()

         local AddLabel = ui.Label(newCatalogFromSearchResult, "You will create a catalog from your current result, enter a name for it.", 11, 220, 50)
         AddLabel:SetJustifyH('CENTER');

         local editBox = ui.EditBox(newCatalogFromSearchResult, 210, 22, "Catalog's Name");
         editBox:SetFrameLevel(21)

         local confirmButton = ui.Button(newCatalogFromSearchResult, 80, 24, "Confirm")
         confirmButton:SetFrameLevel(21)
         confirmButton:SetScript('OnClick', function()

            local importTypeForTab = (viewMode == VIEW_DISPLAYS and 2) or (viewMode == VIEW_ANIMKITS and 3) or (viewMode == VIEW_TILESETS and 4) or 1
            importCatalog(editBox:GetText(), utils.serialize(currentCatalog), importTypeForTab)
            newCatalogFromSearchResult.closeBtn:Click()

         end)

         AddLabel:SetPoint("TOP", newCatalogFromSearchResult, "TOP", 0, -30);
         editBox:SetPoint("TOP", AddLabel, "BOTTOM", 0, -4);
         confirmButton:SetPoint("TOP", editBox, "BOTTOM", 0, -10);
      end

   end)


   local importButton = ui.Button(gobFrame, 60, 26, 'Import'); --Import a catalog (not is JSON)
   local importWindow, importName, importString, importType
   importButton:SetScript("OnClick", function()
      if not importWindow then
         importWindow = ui.Window(UIParent, 260, 255, "Catalog Import", { strata = "HIGH" })
         importWindow:Show()

         importName = ui.EditBox(importWindow, 210, 22, "Catalog's name");
         importName:SetFrameLevel(21)

         importType = ui.Dropdown(importWindow, 210, {
            {text = 'Game Objects', value = 1},
            {text = 'Creature Displays', value = 2},
            {text = 'Anim Kits', value = 3},
            {text = 'Tilesets', value = 4},
         }, 1)
         importType:SetFrameLevel(21)

         importString = ui.EditBox(importWindow, 210, 22, "Catalog's table");
         importString:SetFrameLevel(21)

         local confirmButton = ui.Button(importWindow, 80, 24, "Import")
         confirmButton:SetScript('OnClick', function()

            local catalogTitle = importName:GetText()
            local catalogString = importString:GetText()
            local catalogType = importType:GetValue()
            importCatalog(catalogTitle, catalogString, catalogType)
            importWindow.closeBtn:Click()

         end);
         confirmButton:SetFrameLevel(21)

         importName:SetPoint("TOP", importWindow, "TOP", 0, -50);
         importType:SetPoint("TOP", importName, "BOTTOM", 0, -12)
         importString:SetPoint("TOP", importType, "BOTTOM", 0, -12);
         confirmButton:SetPoint("TOP", importString, "BOTTOM", 0, -20);
      else
         importName:SetText("")
         importString:SetText("")
         importWindow:Show()
      end
   end)


   local exportButton = ui.Button(gobFrame, 60, 26, 'Export'); --Export a catalog (not is JSON)
   local exportCatalogValue, exportCatalogName, exportWindow, exportEditBox
   exportButton:SetScript("OnClick", function()

      exportCatalogValue = catalogListScrollDown:GetValue()

      if exportCatalogValue > 1 then
         local catalog = getCatalogTable(exportCatalogValue-1)
         if not exportWindow then
            exportCatalogName = g.db.catalogNameList[exportCatalogValue].text
            exportWindow = ui.Window(UIParent, 260, 160, "Export "..exportCatalogName, { strata = "HIGH" })
            exportWindow:Show()
            exportEditBox = ui.EditBox(exportWindow, 210, 22, nil, utils.serialize(catalog)); --Well, json is a shitty option for that case, glad I fund something else.
            exportEditBox:SetFrameLevel(21)
            exportEditBox:SetPoint("TOP", exportWindow, "TOP", 0, -55)

	-- Add a Copy All button
	    local copyAllButton = ui.Button(exportWindow, 100, 24, "Copy All")
	    copyAllButton:SetPoint("TOP", exportEditBox, "BOTTOM", 0, -12)
	    copyAllButton:SetScript("OnClick", function()
            exportEditBox:SetFocus()
    	    exportEditBox:HighlightText()
    	    print("|cff00ff00[Epsilon_Viewer]|r Export text highlighted — press Ctrl+C to copy.")
 		end)
         else
            exportCatalogName = g.db.catalogNameList[exportCatalogValue].text
            exportWindow:SetWindowTitle("Export "..exportCatalogName)
            exportEditBox:SetText(utils.serialize(catalog))
            exportEditBox:SetCursorPosition(0)
            exportWindow:Show()
         end
      else
         print("\124cFF4594C1[Epsilon_Viewer]\124r - You can't export the default catalog ! Trust me, you don't want to do that.")
      end


   end)


   local previousButton = ui.PageButton(gobFrame, 'PREV', 32); --Previous page button
   previousButton:SetScript("OnClick", function()
      local numPages = ((currentGobList == fakePaginationGODITable) and getGODIPageCount()) or #currentGobList
      if currentPage > 1 then
         goToPage(currentPage-1)
      else
         goToPage(numPages)
      end
      gobFrameSlider:SetValue(currentPage)
   end)


   local nextButton = ui.PageButton(gobFrame, 'NEXT', 32); --Next page button
   nextButton:SetScript("OnClick", function()
      local numPages = ((currentGobList == fakePaginationGODITable) and getGODIPageCount()) or #currentGobList
      if currentPage < numPages then
         goToPage(currentPage+1)
      else
         goToPage(1)
      end
      gobFrameSlider:SetValue(currentPage)
   end)


   local searchBox = ui.SearchBox(gobFrame, 400, 30, 'Keywords')

   local function startSearch()
      local input = searchBox:GetText():lower()
      if input:len() <= 1 and panelFilterGroups[1] then
         local value = catalogListScrollDown:GetValue()
         selectedCatalog(value)
         currentGobList = setResults(getGobList(" ", value, maxgobs, includeEpsilonTiles))
         updateGobGrid(currentGobList, 1)
      elseif input:len() > 1 then
         selectedCatalog(catalogListScrollDown:GetValue())
         currentGobList = setResults(getGobList(input, catalogListScrollDown:GetValue(), maxgobs, includeEpsilonTiles))
         updateGobGrid(currentGobList, 1)
	  elseif input:len() == 1 then
		print("\124cFF4594C1[Epsilon_Viewer]\124r - Cannot search for a single letter, sorry. Try again.")
	  elseif catalogListScrollDown:GetValue() > 1 then
         catalogListScrollDown:SetValue(catalogListScrollDown:GetValue())
	  else
         selectedCatalog(1)
		 currentGobList = fakePaginationGODITable
         updateGobGrid(currentGobList, 1)
      end
   end

   local searchTimer = C_Timer.NewTimer(0, function() end)
   searchBox:SetScript('OnEnterPressed', function(self)
      searchTimer:Cancel()
	  startSearch()
	  self:ClearFocus()
   end);

   searchBox:HookScript('OnTextChanged', function(self, userInput)
	  if not userInput then return end
	  -- Cancel last timer, start a new one
	  searchTimer:Cancel()
	  searchTimer = C_Timer.NewTimer(1, startSearch)
   end)

   if searchBox.clearButton then
      searchBox.clearButton:HookScript("OnClick", function()
         searchTimer:Cancel()
         startSearch()
      end)
   end

   --Search Options
   local searchOptionsShowed = false
   local searchOptionsButton = ui.IconButton(gobFrame, 30, 30, 'DOWN');
   ui.Tooltip(searchOptionsButton, "Show searching options.")
   local optsFrame = ui.Panel(gobFrame, 460, 246)
   optsFrame:SetFrameLevel(22)
   optsFrame:Hide()

   local showEpsTilesCheckBox = ui.Checkbox(optsFrame, "Include Epsilon's buildingplanes/buildingtiles in search results.", 420) --Include tiles or not
   showEpsTilesCheckBox:SetChecked(g.db.includeEpsilonTiles)
   showEpsTilesCheckBox.OnValueChanged = function(self, state)
      g.db.includeEpsilonTiles = state
      includeEpsilonTiles = state
   end
   showEpsTilesCheckBox:SetPoint("TOPLEFT", optsFrame, "TOPLEFT", 12, -10);

   local showTileVariantsCheckBox = ui.Checkbox(optsFrame, "Show _s and _h tileset variants in the Tilesets tab.", 420)
   showTileVariantsCheckBox:SetChecked(g.db.showTilesetVariants or false)
   showTileVariantsCheckBox.OnValueChanged = function(self, state)
      g.db.showTilesetVariants = state and true or false
      if viewMode == VIEW_TILESETS and tabs then
         tabs:SelectTab("Tilesets", true)
      end
   end
   showTileVariantsCheckBox:SetPoint("TOPLEFT", showEpsTilesCheckBox, "BOTTOMLEFT", 0, -2);

   local sliderMaxGobs = CreateFrame("Slider", "Max GOB Result", optsFrame, "OptionsSliderTemplate") --Max gobs
   sliderMaxGobs:SetWidth(300)
   sliderMaxGobs:SetHeight(20)
   sliderMaxGobs:SetOrientation('HORIZONTAL')
   sliderMaxGobs:SetMinMaxValues(1000, 10000)
   sliderMaxGobs:SetValueStep(100)
   sliderMaxGobs:SetValue(g.db.maxgobs, true)
   sliderMaxGobs:SetEnabled(true)
   sliderMaxGobs:SetObeyStepOnDrag(true)
   _G[sliderMaxGobs:GetName() .. 'Low']:SetText('1000')
   _G[sliderMaxGobs:GetName() .. 'High']:SetText('10000')
   sliderMaxGobs:SetPoint("TOP", optsFrame, "TOP", 0, -91)
   sliderMaxGobs:Show()

   local sliderMaxGobsLabel = ui.GetSliderTexts(sliderMaxGobs)
   sliderMaxGobsLabel:SetText("Max Gobs in Result: "..g.db.maxgobs)

   sliderMaxGobs:SetScript("OnValueChanged", function(self,value,userInput)
      if userInput then
         sliderMaxGobsLabel:SetText("Max Gobs in Result: "..value)
         g.db.maxgobs = value
         maxgobs = value
      end
   end)


   local sliderCellScale = CreateFrame("Slider", "EpsilonViewerPreviewSizeSlider", optsFrame, "OptionsSliderTemplate")
   sliderCellScale:SetWidth(300)
   sliderCellScale:SetHeight(20)
   sliderCellScale:SetOrientation('HORIZONTAL')
   sliderCellScale:SetMinMaxValues(CELL_SCALE_MIN * 100, CELL_SCALE_MAX * 100)
   sliderCellScale:SetValueStep(5)
   sliderCellScale:SetObeyStepOnDrag(true)
   sliderCellScale:SetValue(math.floor(g.db.cellScale * 100 + 0.5), true)
   local cellScaleText, cellScaleLow, cellScaleHigh = ui.GetSliderTexts(sliderCellScale)
   cellScaleLow:SetText("Smaller")
   cellScaleHigh:SetText("Bigger")
   local function updateCellScaleText()
      cellScaleText:SetText(("Preview Size: %d%% (%dx%d)"):format(math.floor(g.db.cellScale * 100 + 0.5), math.floor(CELL_BASE_W * g.db.cellScale), math.floor(CELL_BASE_H * g.db.cellScale)))
   end
   updateCellScaleText()
   sliderCellScale:SetPoint("TOP", optsFrame, "TOP", 0, -146)
   sliderCellScale:SetScript("OnValueChanged", function(self, value, userInput)
      if not userInput then return end
      g.db.cellScale = value / 100
      updateCellScaleText()
      onWindowResized()
   end)

   local sliderIdleAlpha = CreateFrame("Slider", "EpsilonViewerTransparencySlider", optsFrame, "OptionsSliderTemplate")
   sliderIdleAlpha:SetWidth(300)
   sliderIdleAlpha:SetHeight(20)
   sliderIdleAlpha:SetOrientation('HORIZONTAL')
   sliderIdleAlpha:SetMinMaxValues(10, 100)
   sliderIdleAlpha:SetValueStep(5)
   sliderIdleAlpha:SetObeyStepOnDrag(true)
   sliderIdleAlpha:SetValue(math.floor(g.db.idleAlpha * 100 + 0.5), true)
   local idleAlphaText, idleAlphaLow, idleAlphaHigh = ui.GetSliderTexts(sliderIdleAlpha)
   idleAlphaLow:SetText("Faint")
   idleAlphaHigh:SetText("Solid")
   local function updateIdleAlphaText()
      idleAlphaText:SetText(("Opacity When Not Hovered: %d%%"):format(math.floor(g.db.idleAlpha * 100 + 0.5)))
   end
   updateIdleAlphaText()
   sliderIdleAlpha:SetPoint("TOP", optsFrame, "TOP", 0, -201)
   sliderIdleAlpha:SetScript("OnValueChanged", function(self, value, userInput)
      if not userInput then return end
      g.db.idleAlpha = value / 100
      ui.SetIdleAlpha(g.db.idleAlpha)
      updateIdleAlphaText()
   end)

   searchOptionsButton:SetScript("OnClick", function()

      if not searchOptionsShowed then
         searchOptionsShowed = true
         optsFrame:Show()
      else
         searchOptionsShowed = false
         optsFrame:Hide()
      end

   end)


   local searchButton = ui.IconButton(gobFrame, 30, 30, "Interface\\Common\\UI-Searchbox-Icon"); --SearchButton
   ui.Tooltip(searchButton, "Search")
   searchButton:SetScript("OnClick", function()
      startSearch()
   end)

   tabs = ui.Tabs(gobFrame, {
      {
         name = "GameObjects",
         title = "Game Objects",
         onSelect = function()
            genericPageTable = setmetatable({}, page_meta)
            getGODIPageCount = getGODIPageCountObjects
            getList = getListFromEpsilon
            gobs = true
            viewMode = VIEW_OBJECTS
            currentGobList = fakePaginationGODITable
            local currentCatalog = catalogListScrollDown:GetValue()
            if currentCatalog > 1 then
               selectedCatalog(currentCatalog)
               currentGobList = setResults(getGobList(" ", currentCatalog, maxgobs, includeEpsilonTiles))
            end
            updateGobGrid(currentGobList, 1)
         end,
      },
      {
         name = "DisplayIDs",
         title = "Creature Displays",
         onSelect = function()
            genericPageTable = setmetatable({}, page_meta_displays)
            getGODIPageCount = getGODIPageCountDisplays
            getList = getDisplayIDs
            gobs = false
            viewMode = VIEW_DISPLAYS
            currentGobList = fakePaginationGODITable
            local currentCatalog = catalogListScrollDown:GetValue()

            for index, _ in pairs (g.db.userCatalogs) do
               if g.db.userDisplayCatalogs[index] == nil then
                  g.db.userDisplayCatalogs[index] = {}
               end
            end

            if currentCatalog > 1 then
               selectedCatalog(currentCatalog)
               currentGobList = setResults(getGobList(" ", currentCatalog, maxgobs, includeEpsilonTiles))
            end
            updateGobGrid(currentGobList, 1)
         end,
      },
      {
         name = "AnimKits",
         title = "Anim Kits",
         onSelect = function()
            genericPageTable = setmetatable({}, page_meta_animkits)
            getGODIPageCount = getGODIPageCountAnimKits
            getList = getAnimKits
            gobs = false
            viewMode = VIEW_ANIMKITS
            currentGobList = fakePaginationGODITable
            local currentCatalog = catalogListScrollDown:GetValue()
            if currentCatalog > 1 then
               selectedCatalog(currentCatalog)
               currentGobList = setResults(getGobList(" ", currentCatalog, maxgobs, includeEpsilonTiles))
            end
            updateGobGrid(currentGobList, 1)
         end,
      },
      {
         name = "Tilesets",
         title = "Tilesets",
         onSelect = function()
            genericPageTable = setmetatable({}, page_meta_tilesets)
            getGODIPageCount = getGODIPageCountTilesets
            getList = getTilesets
            gobs = false
            viewMode = VIEW_TILESETS
            currentGobList = fakePaginationGODITable
            local currentCatalog = catalogListScrollDown:GetValue()
            if currentCatalog > 1 then
               selectedCatalog(currentCatalog)
               currentGobList = setResults(getGobList(" ", currentCatalog, maxgobs, includeEpsilonTiles))
            end
            updateGobGrid(currentGobList, 1)
         end,
      },
   })

   do
      local PANEL_WIDTH = 236
      local HEADER_HEIGHT = 26
      local ENTRY_HEIGHT = 34
      local SECTION_GAP = 6
      local PAD = 10
      local TITLE_OFFSET = 30
      local HEADER_CONTENT_GAP = 3
      local RESIZE_GRIP_HEIGHT = 16
      local DEFAULT_CATALOGUE_ICON = "Interface\\Icons\\INV_Misc_Book_09"
      local CATALOGUE_ENTRY_HEIGHT = 41
      local CATALOGUE_ICON_SIZE = 24
      local CATALOGUE_FRAME_SIZE = 33
      local CATALOGUE_RING_SIZE = 30
      local CORNER_TEXTURE_W, CORNER_TEXTURE_H = 128, 64
      local CATALOGUE_RING_ICON_SIZE = 26
      local CIRCLE_MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"

      local function applyCircleMask(owner, texture)
         local mask = owner:CreateMaskTexture()
         mask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
         mask:SetAllPoints(texture)
         texture:AddMaskTexture(mask)
         return mask
      end
      local FAVOURITES_ICON = "Interface\\Icons\\eps_veilguard_tempest"
      local FAVOURITES_COLOR = "995DA7"

      local TYPE_ATLAS = ui.ASSETS .. "TypeAtlas"
      local TYPE_ATLAS_COLUMNS, TYPE_ATLAS_ROWS = 8, 4
      local FILTER_TYPES = {
         { text = "Architecture", atlas = 1, keywords = { "wall", "floor", "tile", "roof", "stair", "step", "ladder", "pillar", "column", "arch", "beam", "bridge" }, exclude = { "wallow", "steppes", "search", "archer", "projectile", "wallart", "wallcurtain", "wallsconce", "wallplant", "bramblewall", "wallmap", "walllamp", "waterwall", "walllight", "static_wall", "blockout", "candelabratallwall", "cavewallbones", "wallshield", "bannerwall", "walllantern", "doodad_hand", "skywall", "wallhanging", "banner", "stovewall", "walldeco", "wallmushroomclump", "wallrack", "rackwall", "wallflower", "wallshelf", "wallflag", "polewall", "walltorch", "hostile", "textile", "volatile", "fertile", "monarch", "parchment", "march", "archaeolog", "footstep", "spell" } },
         { text = "Beds", atlas = 2, keywords = { "bed", "hammock" }, exclude = { "bedrock", "riverbed", "seabed", "flowerbed", "webbed" } },
         { text = "Bookshelves", atlas = 3, keywords = { "bookcase", "book", "scroll", "bookshelf" }, exclude = { "lasherorchid_scroll" } },
         { text = "Chairs", atlas = 4, keywords = { "chair", "couch", "stool", "bench" } },
         { text = "Clutter", atlas = 5, keywords = { "bottle", "book", "knickknack", "scroll", "roundbox", "vial", "jar0", "inkwell", "pillow", "spyglass", "vase", "plushie", "sack" }, exclude = { "bookshelf", "bookcase", "sacksign", "eggsack" } },
         { text = "Doors", atlas = 6, keywords = { "door", "gate" } },
         { text = "Fireplaces", atlas = 7, keywords = { "fireplace", "hearth", "campfire" }, exclude = { "hearthstone", "portal" } },
         { text = "Flora", atlas = 8, keywords = { "bush", "flower", "shrub", "leaf", "leav", "grass", "moss", "ground", "dirt", "mud", "mushroom", "shroom", "fungus", "root" }, exclude = { "shedmossy", "groundfx", "groundrock", "cleaver", "mossyrock", "rockmoss", "groundmound" } },
         { text = "Food & Crops", atlas = 9, keywords = { "food", "plate", "bowl", "mug", "pot", "oven", "stove", "crop", "wheat", "hay", "pumpkin", "farm" }, exclude = { "breastplate", "spot", "covenant", "woven", "smuggl", "farmfence", "farmfountain", "farmtrellis", "coven", "scrying", "armor", "helm_plate", "backplate", "depot", "human_farm", "dwr_plate", "steelplate", "splash_state", "hotplates", "farm_magicdust", "necropolis", "potbroken" } },
         { text = "Lighting", atlas = 10, keywords = { "lamp", "lantern", "candle", "torch", "chandelier", "brazier" }, exclude = { "clamp", "lampandpost" } },
         { text = "Rocks", atlas = 11, keywords = { "rock", "boulder", "stone", "cliff", "crystal" }, exclude = { "blackrock", "cliffplant", "wall", "fence", "hearthstone", "whetstone", "tombstone", "rocket", "helm", "flayer", "state", "headstone", "banner_rockarch", "7az_rock_04", "7az_rock_05", "7az_rock_07", "7az_rock_08", "7az_rock_09", "7az_rockcluster", "9mal_bonerock", "primusarmor", "waystone", "progenitor_crystal", "placeholder", "eps_crystaljungle", "curbstone", "eps_door", "crystaldeco", "defense_crystal", "crystalpylon", "eps_ethereal", "eps_eversong", "eps_forsakenrevendreth", "fire_crystalline", "crystalflower", "crystalgrass", "crystalbulb", "eps_pathdecal", "basketcrystal", "eps_valhalla", "gravestone", "golemcannon", "golemstone", "rockcutter", "grindstone", "lostone", "missile_wave", "lamppost_stone", "lightningrod", "waterfalls", "nightmarestone", "stonegiant", "orcstone", "stoneblock", "stonebacket", "stone_spear", "stonecore_altar", "stonegolemstatue", "stonekeeper", "stonepyre", "stonesign", "stonetalon", "stonetree", "stonethrower", "stoneface", "banner_rock", "stonemarker", "aspirants_cliff", "vampire_rubblerocks01", "vampire_rubblerocks02corn", "vampire_rubblerocks03", "kultiras_shipsounddry", "aquaduct", "diremaulstone", "elvenstone", "crystallight", "candypile", "crystal_pool", "sandfury_crystal", "felrockwaterfall", "pa_banner", "pa_stone_post", "stonelogo", "soulstone", "winterorc_rocks_02", "worgen_rocking", "stonecage", "worgen_stonecorner" } },
         { text = "Rugs & Banners", atlas = 12, keywords = { "rug", "carpet", "banner", "tapestry", "flag", "drape", "walldeco" }, exclude = { "drug", "rugged" } },
         { text = "Ruins", atlas = 13, keywords = { "ruin", "broken", "debris" } },
         { text = "Shop & Market", atlas = 14, keywords = { "stall", "counter", "cart", "sign", "booth", "tradeskill" }, exclude = { "design", "dangersign", "counterspell", "crystallight", "rocketcart", "fishschool" } },
         { text = "Statues", atlas = 15, keywords = { "statue", "bust", "idol", "monument" }, exclude = { "combust", "robust" } },
         { text = "Storage", atlas = 16, keywords = { "chest", "crate", "barrel", "cabinet", "wardrobe", "drawer" }, exclude = { "consecrated", "statechest", "impactchest", "buffchest", "state_chest", "impact_chest", "crater", "impact", "felhunter_chest", "low_chest", "precast_chest", "arcane_chest", "lightning_chest", "cast_chest", "shadow_chest", "template_chest" } },
         { text = "Surfaces", atlas = 17, keywords = { "table", "shelf" }, exclude = { "stable", "tablecoral", "vegetables", "torchtable", "shelfmushroom", "tablet", "selectable", "lootable", "turnthetables", "inevitable", "untargetable", "nestshelf", "sea_shelf" } },
         { text = "Tents & Awnings", atlas = 18, keywords = { "tent", "canopy", "awning" }, exclude = { "content", "tree_canopy", "treecanopy", "canopytree", "bigcanopy", "tentacle", "tentbazaar", "awninggem", "downs_canopy", "primals_canopy" } },
         { text = "Trees", atlas = 19, keywords = { "tree", "trunk", "stump", "root" }, exclude = { "street", "treebanner" } },
         { text = "Walls & Fences", atlas = 20, keywords = { "wall", "fence", "railing" }, exclude = { "wallow", "wallart", "wallcurtain", "wallsconce", "wallplant", "bramblewall", "wallmap", "walllamp", "waterwall", "walllight", "static_wall", "blockout", "candelabratallwall", "cavewallbones", "wallshield", "bannerwall", "walllantern", "doodad_hand", "skywall", "wallhanging", "banner", "stovewall", "walldeco", "wallmushroomclump", "wallrack", "rackwall", "wallflower", "wallshelf", "wallflag", "polewall", "walltorch", "lanternwall", "pillow" } },
         { text = "Weapons & Armour", atlas = 21, keywords = { "sword", "axe", "shield", "armor", "armour", "weapon", "rack" }, exclude = { "crack", "track", "barrack", "weaponenchant", "rackofribs", "shattrathshield", "auchindounshield", "impact", "low_chest", "_state", "bearmount", "sign_" } },
         { text = "Windows", atlas = 22, keywords = { "window" }, exclude = { "windowplanter" } },
         { text = "Effects", atlas = 23, keywords = { "fx", "glow", "smoke", "fire", "spell" }, allowFx = true },
      }

      local FILTER_RACES = {
         { text = "Human", icon = "Interface\\Icons\\Achievement_Character_Human_Male", keywords = { "human", "hu_", "kultirasalliance", "stormwind_", "7du_kara", "7af_paladin", "7af_rogue" }, exclude = { "humanmale", "humanfemale", "8hu_kultiras" } },
         { text = "Orc", icon = "Interface\\Icons\\Achievement_Character_Orc_Male", keywords = { "orc", "oc_", "6or_", "6ih_" }, exclude = { "torch", "force", "porch", "scorch", "orchid", "orcmale", "orcfemale", "doorcurtain", "murloc_", "mirrorcage", "errorcube", "floorcandle" } },
         { text = "Dwarf", icon = "Interface\\Icons\\Achievement_Character_Dwarf_Male", keywords = { "dwarf", "dwarven", "wildhammer" }, exclude = { "dwarfmale", "dwarffemale" } },
         { text = "Night Elf", icon = "Interface\\Icons\\Achievement_Character_Nightelf_Male", keywords = { "nightelf", "kaldorei", "7ne_", "8ne_" }, exclude = { "nightelfmale", "nightelffemale" } },
         { text = "Undead", icon = "Interface\\Icons\\Achievement_Character_Undead_Male", keywords = { "undead", "forsaken", "fk_" }, exclude = { "undeadmale", "undeadfemale" } },
         { text = "Tauren", icon = "Interface\\Icons\\Achievement_Character_Tauren_Male", keywords = { "tauren", "wt_" }, exclude = { "taurenmale", "taurenfemale" } },
         { text = "Gnome", icon = "Interface\\Icons\\Achievement_Character_Gnome_Male", keywords = { "gnome", "gn_", "mechagon" }, exclude = { "gnomemale", "gnomefemale", "sign_" } },
         { text = "Troll", icon = "Interface\\Icons\\Achievement_Character_Troll_Male", keywords = { "troll", "tr_" }, exclude = { "controll", "trollmale", "trollfemale" } },
         { text = "Goblin", icon = "Interface\\Icons\\Ability_Racial_RocketJump", keywords = { "goblin", "go_" }, exclude = { "goblinmale", "goblinfemale" } },
         { text = "Worgen", icon = "Interface\\Icons\\Ability_Racial_Darkflight", keywords = { "worgen", "gilnea" }, exclude = { "worgenmale", "worgenfemale" } },
         { text = "Blood Elf", icon = "Interface\\Icons\\Achievement_Character_Bloodelf_Male", keywords = { "bloodelf", "silvermoon", "be_", "eversong", "ghostlands", "eps_royal" }, exclude = { "bloodelfmale", "bloodelffemale", "tube_", "cube_", "globe_", "robe_" } },
         { text = "High Elf", icon = "Interface\\Icons\\Achievement_Character_Bloodelf_Female", keywords = { "he_", "highelf", "eps_pristine", "dalaran", "7dl_" }, exclude = { "highelfmale", "highelffemale", "scythe", "tirna", "eps_7dl" } },
         { text = "Draenei", icon = "Interface\\Icons\\Achievement_Character_Draenei_Male", keywords = { "draenei", "exodar", "azuremyst", "7er_", "dr_" }, exclude = { "draeneimale", "draeneifemale" } },
         { text = "Pandaren", icon = "Interface\\Icons\\Achievement_Character_Pandaren_Female", keywords = { "pandaren", "panda", "pa_", "pandaria", "7af_monk" }, exclude = { "pandarenmale", "pandarenfemale" } },
         { text = "Nightborne", icon = "Interface\\Icons\\Achievement_AlliedRace_Nightborne", keywords = { "nightborne", "suramar", "nightborn_", "7nb_", "7sr_", "7du_suramar" }, exclude = { "nightbornemale", "nightbornefemale" } },
         { text = "Highmountain", icon = "Interface\\Icons\\Achievement_AlliedRace_HighmountainTauren", keywords = { "highmountain", "7hm_" }, exclude = { "highmountainmale", "highmountainfemale", "highmountaintaurenmale", "highmountaintaurenfemale" } },
         { text = "Void Elf", icon = "Interface\\Icons\\Achievement_AlliedRace_VoidElf", keywords = { "voidelf", "eps_voidtouched", "opulent" }, exclude = { "voidelfmale", "voidelffemale" } },
         { text = "Lightforged", icon = "Interface\\Icons\\Achievement_AlliedRace_LightforgedDraenei", keywords = { "lightforged", "7lf_" }, exclude = { "lightforgedmale", "lightforgedfemale", "lightforgeddraeneimale", "lightforgeddraeneifemale" } },
         { text = "Zandalari", icon = "Interface\\Icons\\Achievement_AlliedRace_ZandalariTroll", keywords = { "zandalar", "8tr" }, exclude = { "zandalarimale", "zandalarifemale", "zandalaritrollmale", "zandalaritrollfemale" } },
         { text = "Kul Tiran", icon = "Interface\\Icons\\Achievement_AlliedRace_KulTiranHuman", keywords = { "kultira", "waycrest", "drustvar", "8wi_" }, exclude = { "kultiranmale", "kultiranfemale", "kultirasalliance" } },
         { text = "Dark Iron", icon = "Interface\\Icons\\Achievement_AlliedRace_DarkIronDwarf", keywords = { "darkiron" }, exclude = { "darkironmale", "darkironfemale", "darkirondwarfmale", "darkirondwarffemale" } },
         { text = "Vulpera", icon = "Interface\\Icons\\Achievement_AlliedRace_Vulpera", keywords = { "vulpera", "8vp_" }, exclude = { "vulperamale", "vulperafemale" } },
         { text = "Mechagnome", icon = "Interface\\Icons\\Achievement_AlliedRace_Mechagnome", keywords = { "mechagnome", "mechagon" }, exclude = { "mechagnomemale", "mechagnomefemale" } },
         { text = "Quilboar", icon = 134172, keywords = { "qb_", "quilboar" } },
         { text = "Naga", icon = 1391617, keywords = { "7ng_", "8ng_", "naga", "nazjatar" } },
         { text = "Ogre", icon = 1017861, keywords = { "6og_", "ogre", "ograid" }, exclude = { "trog" } },
         { text = "Dragon", icon = 797547, keywords = { "dragon", "draconic" } },
         { text = "Taunka", icon = "Interface\\Icons\\Achievement_Character_Tauren_Male", keywords = { "taunka", "yakmen" } },
         { text = "Titan", icon = 254117, keywords = { "ti_", "titan", "7ti_" } },
         { text = "Arakkoa", icon = 1117882, keywords = { "outcast", "6ak_", "arakkoa" } },
         { text = "Legion", icon = 1380867, keywords = { "legion", "patchfel", "7arg_fel", "7bs_fel", "argus_fel", "7xp_fel", "fire_fel", "hellfireraid_exterior", "7dh_" } },
         { text = "Kyrian", icon = 3257748, keywords = { "9pln", "9vl" } },
         { text = "Necrolord", icon = 3257749, keywords = { "9mal", "9nc_" } },
         { text = "Night Fae", icon = 3257750, keywords = { "9ard", "9fa" } },
         { text = "Venthyr", icon = 3257751, keywords = { "9cas", "9vm_" } },
         { text = "Vrykul", icon = 237375, keywords = { "vrykul", "7vr_", "vr_", "7sg_" }, exclude = { "vrykulfemale", "zombifiedvrykul", "vrykulmystic", "vrykulmale", "zombiefiedvrykul", "helm_mail", "ed_largevrykulhut", "ed_smallvrykulhut", "ed_vrykulmediumscale", "stormforgedvrykul.m2" } },
         { text = "Elemental", icon = 538566, keywords = { "skywall", "7af_shaman", "firelands", "abyssal", "deepholm", "earthen_" }, exclude = { "eps_ethereal" } },
         { text = "Sethrak", icon = 2011106, keywords = { "8se_", "sethraliss", "sethrak", "eps_sandfury" } },
      }

      local CUSTOM_TYPE_ICON = ui.ASSETS .. "Epsilon_Icon"
      local FILTER_CUSTOM = {
         { text = "All", icon = CUSTOM_TYPE_ICON, keywords = { "eps_" } },
         { text = "Alien", icon = CUSTOM_TYPE_ICON, keywords = { "eps_alien" } },
         { text = "Ancient", icon = CUSTOM_TYPE_ICON, keywords = { "eps_ancient" }, exclude = { "eps_ancientdraenei" } },
         { text = "Ancient Draenei", icon = CUSTOM_TYPE_ICON, keywords = { "eps_ancientdraenei" } },
         { text = "Arcana", icon = CUSTOM_TYPE_ICON, keywords = { "eps_arcana" } },
         { text = "Arcanum", icon = CUSTOM_TYPE_ICON, keywords = { "eps_arcanum" } },
         { text = "Astronomer", icon = CUSTOM_TYPE_ICON, keywords = { "eps_astronomer" } },
         { text = "Badlands", icon = CUSTOM_TYPE_ICON, keywords = { "eps_badlands" } },
         { text = "Bird", icon = CUSTOM_TYPE_ICON, keywords = { "eps_bird" } },
         { text = "Black Empire", icon = CUSTOM_TYPE_ICON, keywords = { "eps_bl" } },
         { text = "Builder's Haven", icon = CUSTOM_TYPE_ICON, keywords = { "eps_buildershaven", "eps_tint", "eps_coin", "arcana_tint", "arcana_stone_tint" } },
         { text = "Classic", icon = CUSTOM_TYPE_ICON, keywords = { "eps_classic" } },
         { text = "Curb", icon = CUSTOM_TYPE_ICON, keywords = { "eps_curb" } },
         { text = "Dalaran", icon = CUSTOM_TYPE_ICON, keywords = { "eps_7dl" } },
         { text = "Door", icon = CUSTOM_TYPE_ICON, keywords = { "eps_door" } },
         { text = "Draconic", icon = CUSTOM_TYPE_ICON, keywords = { "eps_draconic" } },
         { text = "Draenei", icon = CUSTOM_TYPE_ICON, keywords = { "eps_draenei" } },
         { text = "Durotar", icon = CUSTOM_TYPE_ICON, keywords = { "eps_durotar" } },
         { text = "Eredar", icon = CUSTOM_TYPE_ICON, keywords = { "eps_eredar" } },
         { text = "Ethereal", icon = CUSTOM_TYPE_ICON, keywords = { "eps_ethereal" } },
         { text = "Eversong", icon = CUSTOM_TYPE_ICON, keywords = { "eps_eversong" } },
         { text = "Fire", icon = CUSTOM_TYPE_ICON, keywords = { "eps_fire" }, exclude = { "eps_fireworks" } },
         { text = "Fireworks", icon = CUSTOM_TYPE_ICON, keywords = { "eps_fireworks" } },
         { text = "Food", icon = CUSTOM_TYPE_ICON, keywords = { "eps_partyfood", "eps_produce" } },
         { text = "Forsaken", icon = CUSTOM_TYPE_ICON, keywords = { "eps_fk" } },
         { text = "Forsaken Revendreth", icon = CUSTOM_TYPE_ICON, keywords = { "eps_forsakenrevendreth" } },
         { text = "Goblin", icon = CUSTOM_TYPE_ICON, keywords = { "eps_goblin", "eps_gb" } },
         { text = "Godswood", icon = CUSTOM_TYPE_ICON, keywords = { "eps_godswood" } },
         { text = "Kul Tiras Alliance", icon = CUSTOM_TYPE_ICON, keywords = { "eps_kultirasalliance" } },
         { text = "Legion", icon = CUSTOM_TYPE_ICON, keywords = { "eps_legion" } },
         { text = "Lightblessed", icon = CUSTOM_TYPE_ICON, keywords = { "eps_lightblessed" } },
         { text = "Lightforged", icon = CUSTOM_TYPE_ICON, keywords = { "eps_lightforged" } },
         { text = "Mystic", icon = CUSTOM_TYPE_ICON, keywords = { "eps_mystic" } },
         { text = "Opulent", icon = CUSTOM_TYPE_ICON, keywords = { "eps_opulent", "eps_temporalmagic" } },
         { text = "Plushie", icon = CUSTOM_TYPE_ICON, keywords = { "eps_plushie" } },
         { text = "Portal", icon = CUSTOM_TYPE_ICON, keywords = { "eps_portal", "eps_nebulous_portal" } },
         { text = "Prismatic", icon = CUSTOM_TYPE_ICON, keywords = { "eps_prismatic" } },
         { text = "Pristine", icon = CUSTOM_TYPE_ICON, keywords = { "eps_pristine" } },
         { text = "Quilboar", icon = CUSTOM_TYPE_ICON, keywords = { "eps_quilboar" } },
         { text = "Rock", icon = CUSTOM_TYPE_ICON, keywords = { "eps_rock" } },
         { text = "Royal", icon = CUSTOM_TYPE_ICON, keywords = { "eps_royal" } },
         { text = "Sandfury", icon = CUSTOM_TYPE_ICON, keywords = { "eps_sandfury" } },
         { text = "Solstice", icon = CUSTOM_TYPE_ICON, keywords = { "eps_solstice" } },
         { text = "Starbloom", icon = CUSTOM_TYPE_ICON, keywords = { "eps_starbloom" } },
         { text = "Starway", icon = CUSTOM_TYPE_ICON, keywords = { "eps_crystaljungle", "eps_sw", "eps_timegarden" } },
         { text = "Statue", icon = CUSTOM_TYPE_ICON, keywords = { "eps_statue" } },
         { text = "Storehouse", icon = CUSTOM_TYPE_ICON, keywords = { "eps_storehouse" } },
         { text = "Tauren", icon = CUSTOM_TYPE_ICON, keywords = { "eps_tauren" } },
         { text = "Tree", icon = CUSTOM_TYPE_ICON, keywords = { "eps_tree", "eps_hillsbrad", "eps_snow", "eps_magictree" } },
         { text = "Trinket", icon = CUSTOM_TYPE_ICON, keywords = { "eps_trinket" } },
         { text = "Valhalla", icon = CUSTOM_TYPE_ICON, keywords = { "eps_valhalla" } },
         { text = "Void", icon = CUSTOM_TYPE_ICON, keywords = { "eps_voidelf", "eps_voidtouched" } },
         { text = "Winter Night Elf", icon = CUSTOM_TYPE_ICON, keywords = { "eps_winternightelf" } },
         { text = "Winter Pack", icon = CUSTOM_TYPE_ICON, keywords = { "eps_winterpack" } },
         { text = "Winter's Veil", icon = CUSTOM_TYPE_ICON, keywords = { "eps_winterveil", "eps_xmas" } },
      }

      local ADD_CATALOGUE_ICON = "Interface\\PaperDollInfoFrame\\Character-Plus"

      g.db.filterPanel = g.db.filterPanel or { open = true, collapsed = {} }
      local panelState = g.db.filterPanel
      panelState.collapsed = panelState.collapsed or {}
      panelState.sectionRows = panelState.sectionRows or {}
      local layoutPanel
      local panelFits
      local fitSections
      local maxRowsFor

      local filterPanel = CreateFrame("Frame", nil, gobFrame, "ButtonFrameTemplate")
      if ButtonFrameTemplate_HidePortrait then ButtonFrameTemplate_HidePortrait(filterPanel) end
      if ButtonFrameTemplate_HideButtonBar then ButtonFrameTemplate_HideButtonBar(filterPanel) end
      filterPanel:SetPoint("TOPRIGHT", gobFrame, "TOPLEFT", -2, 0)
      filterPanel:SetPoint("BOTTOMRIGHT", gobFrame, "BOTTOMLEFT", -2, 0)
      filterPanel:SetWidth(PANEL_WIDTH)
      filterPanel:EnableMouse(true)
      if filterPanel.TitleText then filterPanel.TitleText:SetText("Filters") end
      ui.ApplyAlwaysFixes(filterPanel, { title = "Filters", titleColor = ui.GetTitleColor(), dragBar = false })

      local panelToggle = ui.IconButton(gobFrame, 22, 44, "LEFT")
      ui.Tooltip(panelToggle, function() return filterPanel:IsShown() and "Hide filters" or "Show filters" end, "ANCHOR_LEFT")

      gobFrame.extraMouseFrames = { filterPanel, panelToggle }

      local selected = { type = nil, race = nil, custom = nil }

      local function applyPanelFilters()
         wipe(panelFilterGroups)
         if selected.type then tinsert(panelFilterGroups, FILTER_TYPES[selected.type]) end
         if selected.race then tinsert(panelFilterGroups, FILTER_RACES[selected.race]) end
         if selected.custom then tinsert(panelFilterGroups, FILTER_CUSTOM[selected.custom]) end
         startSearch()
      end

      local function createEntry(parent, width)
         local entry = CreateFrame("Button", nil, parent)
         entry:SetSize(width, ENTRY_HEIGHT - 2)
         entry:RegisterForClicks("LeftButtonUp", "RightButtonUp")

         entry.bg = entry:CreateTexture(nil, "BACKGROUND")
         entry.bg:SetAllPoints()
         entry.bg:SetTexture(ui.ASSETS .. "ViewerPanelBG")
         entry.bg:SetTexCoord(0, 1, 0, 1)

         entry.selectedBg = entry:CreateTexture(nil, "BORDER")
         entry.selectedBg:SetAllPoints()
         entry.selectedBg:SetColorTexture(0, 0.6, 0.9, 0.25)
         entry.selectedBg:Hide()

         local highlight = entry:CreateTexture(nil, "HIGHLIGHT")
         highlight:SetAllPoints()
         highlight:SetTexture(ui.ASSETS .. "ViewerPanelBGHighlight")
         highlight:SetBlendMode("BLEND")

         local iconSize = ENTRY_HEIGHT - 10
         local frameSize = math.floor(iconSize * CATALOGUE_FRAME_SIZE / CATALOGUE_ICON_SIZE + 0.5)
         entry.icon = entry:CreateTexture(nil, "ARTWORK")
         entry.icon:SetSize(iconSize, iconSize)
         entry.icon:SetPoint("LEFT", 5, 0)
         entry.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

         entry.iconFrame = entry:CreateTexture(nil, "OVERLAY")
         entry.iconFrame:SetTexture(ui.ASSETS .. "ViewerIconFrame")
         entry.iconFrame:SetSize(frameSize, frameSize)
         entry.iconFrame:SetPoint("CENTER", entry.icon, "CENTER")

         entry.label = entry:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
         entry.label:SetPoint("LEFT", entry.icon, "RIGHT", 8, 0)
         entry.label:SetPoint("RIGHT", entry, "RIGHT", -2, 0)
         entry.label:SetJustifyH("LEFT")
         entry.label:SetWordWrap(false)

         entry.checkmark = entry:CreateTexture(nil, "OVERLAY", nil, 7)
         entry.checkmark:SetTexture(ui.ASSETS .. "Viewer_Checkmark")
         entry.checkmark:SetSize(iconSize, iconSize)
         entry.checkmark:SetPoint("CENTER", entry.icon, "CENTER")
         entry.checkmark:Hide()

         function entry:SetSelected(isSelected)
            self.selectedBg:SetShown(isSelected and true or false)
            self.checkmark:SetShown(isSelected and true or false)
         end
         return entry
      end

      local SCROLL_SLIDER_W = 15
      local SCROLL_SLIDER_GAP = 5

      local function attachViewerScroll(scroll, child, wheelStep)
         local slider = ui.VerticalSlider(scroll:GetParent(), SCROLL_SLIDER_W, 10, 0, 0, 0)
         slider:SetPoint("TOPLEFT", scroll, "TOPRIGHT", SCROLL_SLIDER_GAP, 0)
         slider:SetPoint("BOTTOMLEFT", scroll, "BOTTOMRIGHT", SCROLL_SLIDER_GAP, 0)
         slider:SetScript("OnValueChanged", function(_, value)
            scroll:SetVerticalScroll(value)
         end)
         local function update()
            local range = math.max(0, math.floor(child:GetHeight() - scroll:GetHeight() + 0.5))
            slider:SetMinMaxValues(0, range)
            if slider:GetValue() > range then slider:SetValue(range) end
            slider:SetShown(range > 0)
            scroll:SetVerticalScroll(slider:GetValue())
         end
         local function wheel(_, delta)
            slider:SetValue(slider:GetValue() - delta * wheelStep)
         end
         scroll:EnableMouseWheel(true)
         scroll:SetScript("OnMouseWheel", wheel)
         slider:SetScript("OnMouseWheel", wheel)
         scroll:HookScript("OnSizeChanged", update)
         child:HookScript("OnSizeChanged", update)
         update()
         return slider
      end

      local sections = {}

      local function createSection(key, title)
         local section = {}
         section.key = key
         section.header = ui.ViewerButton(filterPanel, PANEL_WIDTH - PAD * 2, HEADER_HEIGHT, title)
         section.arrow = section.header:CreateTexture(nil, "OVERLAY")
         section.arrow:SetTexture("Interface\\Buttons\\SquareButtonTextures")
         section.arrow:SetSize(14, 14)
         section.arrow:SetPoint("RIGHT", section.header, "RIGHT", -8, 0)
         section.content = CreateFrame("Frame", nil, filterPanel)
         section.content:SetWidth(PANEL_WIDTH - PAD * 2)
         function section:IsCollapsed() return panelState.collapsed[self.key] and true or false end
         function section:UpdateArrow()
            if self:IsCollapsed() then
               self.arrow:SetTexCoord(0.45312500, 0.64062500, 0.01562500, 0.20312500)
            else
               self.arrow:SetTexCoord(0.45312500, 0.64062500, 0.20312500, 0.01562500)
            end
         end
         tinsert(sections, section)
         return section
      end

      local function createGridSection(key, title, list, selectKey, maxRows)
         local section = createSection(key, title)
         local rows = math.ceil(#list / 2)
         local scrolls = rows > 1
         local gridParent = section.content
         local gridWidth = PANEL_WIDTH - PAD * 2
         if scrolls then
            local scroll = CreateFrame("ScrollFrame", nil, section.content)
            scroll:SetPoint("TOPLEFT", 0, 0)
            scroll:SetPoint("BOTTOMRIGHT", -(SCROLL_SLIDER_W + SCROLL_SLIDER_GAP), 0)
            gridWidth = gridWidth - (SCROLL_SLIDER_W + SCROLL_SLIDER_GAP)
            gridParent = CreateFrame("Frame", nil, scroll)
            gridParent:SetSize(gridWidth, rows * ENTRY_HEIGHT)
            scroll:SetScrollChild(gridParent)
            attachViewerScroll(scroll, gridParent, ENTRY_HEIGHT)
         end
         local colWidth = scrolls and math.floor((gridWidth + 2) / 2) or math.floor(gridWidth / 2)
         section.entries = {}
         for i, def in ipairs(list) do
            local entry = createEntry(gridParent, colWidth - 2)
            if def.atlas then
               local col, row = (def.atlas - 1) % TYPE_ATLAS_COLUMNS, math.floor((def.atlas - 1) / TYPE_ATLAS_COLUMNS)
               entry.icon:SetTexture(TYPE_ATLAS)
               entry.icon:SetTexCoord(col / TYPE_ATLAS_COLUMNS, (col + 1) / TYPE_ATLAS_COLUMNS, row / TYPE_ATLAS_ROWS, (row + 1) / TYPE_ATLAS_ROWS)
            else
               entry.icon:SetTexture(def.icon)
            end
            entry.label:SetText(def.text)
            local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
            entry:SetPoint("TOPLEFT", gridParent, "TOPLEFT", col * colWidth, -row * ENTRY_HEIGHT)
            ui.Tooltip(entry, function()
               local text = def.text .. "\n|cffaaaaaa" .. table.concat(def.keywords, ", ") .. "|r"
               return text
            end, "ANCHOR_RIGHT")
            entry:SetScript("OnClick", function(_, button)
               if button ~= "LeftButton" then return end
               selected[selectKey] = (selected[selectKey] ~= i) and i or nil
               for j, other in ipairs(section.entries) do other:SetSelected(selected[selectKey] == j) end
               applyPanelFilters()
            end)
            section.entries[i] = entry
         end
         local function setVisibleRows(count)
            count = math.max(1, math.min(rows, count))
            section.contentHeight = count * ENTRY_HEIGHT
            return count
         end
         setVisibleRows(panelState.sectionRows[key] or maxRows)
         function section:SetVisibleRows(count)
            local applied = setVisibleRows(count)
            panelState.sectionRows[key] = applied
            return applied
         end

         local grip = CreateFrame("Button", nil, filterPanel)
         grip:SetSize(PANEL_WIDTH - PAD * 2, RESIZE_GRIP_HEIGHT)
         grip.line = grip:CreateTexture(nil, "ARTWORK")
         grip.line:SetTexture(ui.ASSETS .. "ViewerPageBreak")
         grip.line:SetTexCoord(7 / 512, 504 / 512, 0, 1)
         grip.line:SetPoint("LEFT", -4, 0)
         grip.line:SetPoint("RIGHT", 4, 0)
         grip.line:SetHeight(RESIZE_GRIP_HEIGHT)
         grip.line:SetAlpha(0.85)
         grip.arrowUp = grip:CreateTexture(nil, "OVERLAY")
         grip.arrowUp:SetTexture("Interface\\Buttons\\SquareButtonTextures")
         grip.arrowUp:SetTexCoord(0.45312500, 0.64062500, 0.01562500, 0.20312500)
         grip.arrowUp:SetSize(10, 10)
         grip.arrowUp:SetPoint("BOTTOM", grip, "CENTER", 0, -1)
         grip.arrowDown = grip:CreateTexture(nil, "OVERLAY")
         grip.arrowDown:SetTexture("Interface\\Buttons\\SquareButtonTextures")
         grip.arrowDown:SetTexCoord(0.45312500, 0.64062500, 0.20312500, 0.01562500)
         grip.arrowDown:SetSize(10, 10)
         grip.arrowDown:SetPoint("TOP", grip, "CENTER", 0, 1)
         grip:SetScript("OnEnter", function(self)
            self.line:SetAlpha(1)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine("Drag to resize", 1, 1, 1)
            GameTooltip:Show()
         end)
         grip:SetScript("OnLeave", function(self)
            if not self.dragging then self.line:SetAlpha(0.85) end
            GameTooltip_Hide()
         end)
         grip:SetScript("OnMouseDown", function(self, button)
            if button ~= "LeftButton" then return end
            local _, cursorY = GetCursorPosition()
            self.dragging = true
            self.startY = cursorY / self:GetEffectiveScale()
            self.startHeight = section.contentHeight
            self:SetScript("OnUpdate", function()
               if not IsMouseButtonDown("LeftButton") then
                  self:StopResize()
                  return
               end
               local _, nowY = GetCursorPosition()
               nowY = nowY / self:GetEffectiveScale()
               local wanted = self.startHeight + (self.startY - nowY)
               local count = math.floor(wanted / ENTRY_HEIGHT + 0.5)
               count = setVisibleRows(math.min(count, maxRowsFor(section)))
               if panelState.sectionRows[key] ~= count then
                  panelState.sectionRows[key] = count
                  layoutPanel()
               end
            end)
         end)
         function grip:StopResize()
            self.dragging = false
            self:SetScript("OnUpdate", nil)
            if not self:IsMouseOver() then self.line:SetAlpha(0.85) end
         end
         grip:SetScript("OnMouseUp", function(self) self:StopResize() end)
         grip:SetScript("OnHide", function(self) self:StopResize() end)
         section.grip = grip
         return section
      end

      local typeSection = createGridSection("type", "By Type", FILTER_TYPES, "type", 4)
      local raceSection = createGridSection("race", "By Race", FILTER_RACES, "race", 4)
      local customSection = createGridSection("custom", "Epsilon Custom Types", FILTER_CUSTOM, "custom", 4)
      local catalogueSection = createSection("catalogue", "Catalogues")

      local catalogueScroll = CreateFrame("ScrollFrame", nil, catalogueSection.content)
      catalogueScroll:SetPoint("TOPLEFT", 0, 0)
      catalogueScroll:SetPoint("BOTTOMRIGHT", -(SCROLL_SLIDER_W + SCROLL_SLIDER_GAP), 0)
      local catalogueList = CreateFrame("Frame", nil, catalogueScroll)
      catalogueList:SetSize(PANEL_WIDTH - PAD * 2 - (SCROLL_SLIDER_W + SCROLL_SLIDER_GAP), 10)
      catalogueScroll:SetScrollChild(catalogueList)
      attachViewerScroll(catalogueScroll, catalogueList, CATALOGUE_ENTRY_HEIGHT)
      local catalogueEntries = {}

      local function createCatalogueEntry(parent, width)
         local entry = CreateFrame("Button", nil, parent)
         entry:SetSize(width, CATALOGUE_ENTRY_HEIGHT - 4)
         entry:RegisterForClicks("LeftButtonUp", "RightButtonUp")

         entry.bg = entry:CreateTexture(nil, "BACKGROUND")
         entry.bg:SetTexture(ui.ASSETS .. "ViewerPanelBG")
         entry.bg:SetTexCoord(0, 1, 0, 1)
         entry.bg:SetAllPoints()

         entry.selectedBg = entry:CreateTexture(nil, "BORDER")
         entry.selectedBg:SetAllPoints()
         entry.selectedBg:SetColorTexture(0, 0.6, 0.9, 0.18)
         entry.selectedBg:Hide()

         entry.border = entry:CreateTexture(nil, "ARTWORK", nil, 0)
         entry.border:SetTexture(ui.ASSETS .. "ViewerPanelBorder")
         entry.border:SetAllPoints()

         local cornerHeight = CATALOGUE_ENTRY_HEIGHT - 4
         local cornerWidth = cornerHeight * CORNER_TEXTURE_W / CORNER_TEXTURE_H

         entry.corner = entry:CreateTexture(nil, "ARTWORK", nil, 1)
         entry.corner:SetTexture(ui.ASSETS .. "ViewerPanelCorner")
         entry.corner:SetTexCoord(0, 1, 0, 1)
         entry.corner:SetSize(cornerWidth, cornerHeight)
         entry.corner:SetPoint("BOTTOMLEFT")

         entry.cornerTop = entry:CreateTexture(nil, "ARTWORK", nil, 1)
         entry.cornerTop:SetTexture(ui.ASSETS .. "ViewerPanelCornerTop")
         entry.cornerTop:SetTexCoord(0, 1, 0, 1)
         entry.cornerTop:SetSize(cornerWidth, cornerHeight)
         entry.cornerTop:SetPoint("TOPRIGHT")

         function entry:SetTint(r, g, b)
            self.corner:SetVertexColor(r, g, b)
            self.cornerTop:SetVertexColor(r, g, b)
            self.border:SetVertexColor(r, g, b)
         end

         local highlight = entry:CreateTexture(nil, "HIGHLIGHT")
         highlight:SetAllPoints()
         highlight:SetTexture(ui.ASSETS .. "ViewerPanelBGHighlight")
         highlight:SetBlendMode("BLEND")

         entry.icon = entry:CreateTexture(nil, "ARTWORK", nil, 2)
         entry.icon:SetSize(CATALOGUE_RING_ICON_SIZE, CATALOGUE_RING_ICON_SIZE)
         entry.icon:SetPoint("LEFT", 5, 0)
         entry.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
         applyCircleMask(entry, entry.icon)

         entry.iconFrame = entry:CreateTexture(nil, "OVERLAY")
         entry.iconFrame:SetTexture(ui.ASSETS .. "ViewerRing")
         entry.iconFrame:SetSize(CATALOGUE_RING_SIZE, CATALOGUE_RING_SIZE)
         entry.iconFrame:SetPoint("CENTER", entry.icon, "CENTER")

         entry.label = entry:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
         entry.label:SetPoint("LEFT", entry.icon, "RIGHT", 10, 0)
         entry.label:SetPoint("RIGHT", entry, "RIGHT", -6, 0)
         entry.label:SetJustifyH("LEFT")
         entry.label:SetWordWrap(false)

         function entry:SetSelected(isSelected)
            self.selectedBg:SetShown(isSelected and true or false)
         end
         return entry
      end

      local function catalogueIcon(catalogue)
         if catalogue.icon then return catalogue.icon end
         if catalogue.favourites then return FAVOURITES_ICON end
         return DEFAULT_CATALOGUE_ICON
      end

      local function catalogueColor(catalogue)
         if catalogue.color then return catalogue.color end
         if catalogue.favourites then return FAVOURITES_COLOR end
      end

      local refreshCatalogues
      local openCatalogueDialog

      local catalogueMenuFrame = CreateFrame("Frame", nil, filterPanel, "UIDropDownMenuTemplate")
      local function showCatalogueMenu(catalogue)
         local menu = {
            { text = catalogue.text, isTitle = true, notCheckable = true },
            {
               text = "Edit Catalogue",
               notCheckable = true,
               disabled = catalogue.value <= 1 or catalogue.favourites,
               func = function() openCatalogueDialog(catalogue) end,
            },
            {
               text = "Set Colour",
               notCheckable = true,
               func = function()
                  if not EpsilonLibColourPicker_Open then
                     print("\124cFF4594C1[Epsilon_Viewer]\124r - The colour picker needs EpsilonLib.")
                     return
                  end
                  EpsilonLibColourPicker_Open(function(hex)
                     catalogue.color = hex
                     refreshCatalogues()
                  end, nil, true, true)
               end,
            },
            {
               text = "Set Icon",
               notCheckable = true,
               func = function()
                  if not EpsilonLibIconPicker_Open then
                     print("\124cFF4594C1[Epsilon_Viewer]\124r - The icon picker needs EpsilonLib.")
                     return
                  end
                  EpsilonLibIconPicker_Open(function(path, _, fileID)
                     catalogue.icon = fileID or path
                     refreshCatalogues()
                  end, true, true, filterPanel, true)
               end,
            },
            {
               text = "Reset Colour & Icon",
               notCheckable = true,
               disabled = not (catalogue.color or catalogue.icon),
               func = function()
                  catalogue.color, catalogue.icon = nil, nil
                  refreshCatalogues()
               end,
            },
            { text = CANCEL, notCheckable = true, func = function() CloseDropDownMenus() end },
         }
         EasyMenu(menu, catalogueMenuFrame, "cursor", 0, 0, "MENU")
      end


      local catalogueDialog
      openCatalogueDialog = function(existing)
         if not catalogueDialog then
            local DIALOG_W, FIELD_W = 340, 300
            local dialog = ui.Window(UIParent, DIALOG_W, 300, "Catalogue", { strata = "DIALOG" })
            dialog:Hide()

            local function field(labelText, placeholder, y)
               local label = ui.Label(dialog, labelText, nil, nil, nil, "GameFontNormal")
               label:SetPoint("TOPLEFT", dialog, "TOPLEFT", 22, y)
               local box = ui.EditBox(dialog, FIELD_W - 4, 22, placeholder)
               box:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 4, -4)
               return box
            end

            dialog.nameBox = field("Name", "My catalogue", -36)
            dialog.includeBox = field("Keywords to include (optional)", "e.g. lamp, lantern candle", -86)
            dialog.excludeBox = field("Keywords to exclude (optional)", "e.g. clamp", -136)

            local iconLabel = ui.Label(dialog, "Icon", nil, nil, nil, "GameFontNormal")
            iconLabel:SetPoint("TOPLEFT", dialog, "TOPLEFT", 22, -186)
            dialog.iconButton = CreateFrame("Button", nil, dialog)
            dialog.iconButton:SetSize(32, 32)
            dialog.iconButton:SetPoint("TOPLEFT", iconLabel, "BOTTOMLEFT", 2, -6)
            dialog.iconButton.icon = dialog.iconButton:CreateTexture(nil, "ARTWORK")
            dialog.iconButton.icon:SetAllPoints()
            dialog.iconButton.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            applyCircleMask(dialog.iconButton, dialog.iconButton.icon)
            local iconFrame = dialog.iconButton:CreateTexture(nil, "OVERLAY")
            iconFrame:SetTexture(ui.ASSETS .. "ViewerRing")
            iconFrame:SetSize(37, 37)
            iconFrame:SetPoint("CENTER")
            local iconHighlight = dialog.iconButton:CreateTexture(nil, "HIGHLIGHT")
            iconHighlight:SetAllPoints()
            iconHighlight:SetTexture(CIRCLE_MASK)
            iconHighlight:SetBlendMode("ADD")
            iconHighlight:SetAlpha(0.25)
            ui.Tooltip(dialog.iconButton, "Choose an icon\n|cffaaaaaaRight-click to reset|r", "ANCHOR_RIGHT")

            local colourLabel = ui.Label(dialog, "Colour", nil, nil, nil, "GameFontNormal")
            colourLabel:SetPoint("LEFT", iconLabel, "LEFT", 90, 0)
            dialog.colourButton = CreateFrame("Button", nil, dialog)
            dialog.colourButton:SetSize(128, 32)
            dialog.colourButton:SetPoint("TOPLEFT", colourLabel, "BOTTOMLEFT", -4, -6)
            dialog.colourButton.swatch = dialog.colourButton:CreateTexture(nil, "ARTWORK")
            dialog.colourButton.swatch:SetAllPoints()
            dialog.colourButton.swatch:SetTexture(ui.ASSETS .. "InterfaceSwatch")
            local swatchHighlight = dialog.colourButton:CreateTexture(nil, "HIGHLIGHT")
            swatchHighlight:SetAllPoints()
            swatchHighlight:SetTexture(ui.ASSETS .. "InterfaceSwatch")
            swatchHighlight:SetBlendMode("ADD")
            swatchHighlight:SetAlpha(0.35)
            ui.Tooltip(dialog.colourButton, "Choose a colour\n|cffaaaaaaRight-click to reset|r", "ANCHOR_RIGHT")

            function dialog:UpdateAppearance()
               self.iconButton.icon:SetTexture(self.pendingIcon or DEFAULT_CATALOGUE_ICON)
               if self.pendingColor then
                  local color = CreateColorFromHexString("FF" .. self.pendingColor)
                  self.colourButton.swatch:SetVertexColor(color:GetRGB())
               else
                  self.colourButton.swatch:SetVertexColor(1, 1, 1)
               end
            end

            dialog.iconButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            dialog.iconButton:SetScript("OnClick", function(_, button)
               if button == "RightButton" then
                  dialog.pendingIcon = nil
                  dialog:UpdateAppearance()
                  return
               end
               if not EpsilonLibIconPicker_Open then
                  print("\124cFF4594C1[Epsilon_Viewer]\124r - The icon picker needs EpsilonLib.")
                  return
               end
               EpsilonLibIconPicker_Open(function(path, _, fileID)
                  dialog.pendingIcon = fileID or path
                  dialog:UpdateAppearance()
               end, true, true, dialog, true)
            end)

            dialog.colourButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            dialog.colourButton:SetScript("OnClick", function(_, button)
               if button == "RightButton" then
                  dialog.pendingColor = nil
                  dialog:UpdateAppearance()
                  return
               end
               if not EpsilonLibColourPicker_Open then
                  print("\124cFF4594C1[Epsilon_Viewer]\124r - The colour picker needs EpsilonLib.")
                  return
               end
               EpsilonLibColourPicker_Open(function(hex)
                  dialog.pendingColor = hex
                  dialog:UpdateAppearance()
               end, nil, true, true)
            end)

            local boxes = { dialog.nameBox, dialog.includeBox, dialog.excludeBox }
            for i, box in ipairs(boxes) do
               box:SetScript("OnTabPressed", function()
                  local nextIndex = IsShiftKeyDown() and (i - 2) % #boxes + 1 or i % #boxes + 1
                  boxes[nextIndex]:SetFocus()
               end)
            end

            dialog.saveButton = ui.Button(dialog, 100, 24, ADD)
            dialog.saveButton:SetPoint("BOTTOMRIGHT", dialog, "BOTTOM", -4, 16)
            local cancelButton = ui.Button(dialog, 100, 24, CANCEL)
            cancelButton:SetPoint("BOTTOMLEFT", dialog, "BOTTOM", 4, 16)
            cancelButton:SetScript("OnClick", function() dialog:Hide() end)

            dialog.saveButton:SetScript("OnClick", function()
               local name = strtrim(dialog.nameBox:GetText() or "")
               local keywords = splitSearchTerms(dialog.includeBox:GetText() or "")
               local exclude = splitSearchTerms(dialog.excludeBox:GetText() or "")
               if name:len() <= 2 then
                  print("\124cFF4594C1[Epsilon_Viewer]\124r - Please enter a catalogue name of at least 3 characters.")
                  dialog.nameBox:SetFocus()
                  return
               end
               local catalogue = dialog.editing
               if catalogue then
                  catalogue.text = name
               else
                  local value = addCatalog(name)
                  if not value then return end
                  catalogue = g.db.catalogNameList[value]
               end
               catalogue.keywords = (#keywords > 0) and keywords or nil
               catalogue.icon = dialog.pendingIcon
               catalogue.color = dialog.pendingColor
               catalogue.exclude = (#keywords > 0 and #exclude > 0) and exclude or nil
               dialog:Hide()
               catalogListScrollDown:SetOptions(g.db.catalogNameList)
               if catalogListScrollDown:GetValue() == catalogue.value then
                  catalogListScrollDown:SetValue(catalogue.value)
               end
               refreshCatalogues()
            end)
            for _, box in ipairs(boxes) do
               box:SetScript("OnEnterPressed", function() dialog.saveButton:Click() end)
            end

            catalogueDialog = dialog
         end

         local dialog = catalogueDialog
         dialog.editing = existing
         dialog.nameBox:SetText(existing and existing.text or "")
         dialog.includeBox:SetText(existing and table.concat(existing.keywords or {}, ", ") or "")
         dialog.excludeBox:SetText(existing and table.concat(existing.exclude or {}, ", ") or "")
         dialog.saveButton:SetText(existing and SAVE or ADD)
         dialog.pendingIcon = existing and existing.icon or nil
         dialog.pendingColor = existing and existing.color or nil
         dialog:UpdateAppearance()
         dialog:ClearAllPoints()
         dialog:SetPoint("CENTER", UIParent, "CENTER")
         dialog:Show()
         dialog:Raise()
         dialog.nameBox:SetFocus()
      end

      refreshCatalogues = function()
         local selectedCatalogue
         local current = catalogListScrollDown:GetValue()
         local shown = 0
         for _, catalogue in ipairs(g.db.catalogNameList) do
            shown = shown + 1
            local entry = catalogueEntries[shown]
            if not entry then
               entry = createCatalogueEntry(catalogueList, catalogueList:GetWidth())
               entry:SetPoint("TOPLEFT", catalogueList, "TOPLEFT", 0, -(shown - 1) * CATALOGUE_ENTRY_HEIGHT)
               catalogueEntries[shown] = entry
            end
            entry.icon:SetTexture(catalogueIcon(catalogue))
            local text = catalogue.text
            if catalogueColor(catalogue) then
               local color = CreateColorFromHexString("FF" .. catalogueColor(catalogue))
               entry:SetTint(color:GetRGB())
            else
               entry:SetTint(1, 1, 1)
            end
            entry.label:SetText(text)
            entry:SetSelected(catalogue.value == current)
            if catalogue.value == current then
               selectedCatalogue = catalogue
            end
            entry:SetScript("OnClick", function(_, button)
               if button == "RightButton" then
                  showCatalogueMenu(catalogue)
               else
                  catalogListScrollDown:SetValue(catalogue.value)
               end
            end)
            if catalogue.keywords and catalogue.keywords[1] then
               entry:SetScript("OnEnter", function(self)
                  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                  GameTooltip:AddLine(catalogue.text, 1, 1, 1)
                  GameTooltip:AddLine(table.concat(catalogue.keywords, ", "), 0.67, 0.67, 0.67, true)
                  GameTooltip:Show()
               end)
               entry:SetScript("OnLeave", GameTooltip_Hide)
            else
               entry:SetScript("OnEnter", nil)
               entry:SetScript("OnLeave", nil)
            end
            entry:Show()
         end

         local function nextEntry()
            shown = shown + 1
            local entry = catalogueEntries[shown]
            if not entry then
               entry = createCatalogueEntry(catalogueList, catalogueList:GetWidth())
               entry:SetPoint("TOPLEFT", catalogueList, "TOPLEFT", 0, -(shown - 1) * CATALOGUE_ENTRY_HEIGHT)
               catalogueEntries[shown] = entry
            end
            return entry
         end

         local addEntry = nextEntry()
         addEntry.icon:SetTexture(ADD_CATALOGUE_ICON)
         addEntry:SetTint(1, 1, 1)
         addEntry.label:SetText("Add Catalogue")
         addEntry:SetSelected(false)
         addEntry:SetScript("OnClick", function(_, button)
            if button == "LeftButton" then openCatalogueDialog() end
         end)
         addEntry:SetScript("OnEnter", nil)
         addEntry:SetScript("OnLeave", nil)
         addEntry:Show()

         for i = shown + 1, #catalogueEntries do catalogueEntries[i]:Hide() end
         catalogueList:SetHeight(math.max(10, shown * CATALOGUE_ENTRY_HEIGHT))

         if selectedCatalogue and selectedCatalogue.value > 1 then
            if catalogueColor(selectedCatalogue) then
               gridCorners:SetColor(CreateColorFromHexString("FF" .. catalogueColor(selectedCatalogue)):GetRGB())
            else
               gridCorners:SetColor(1, 1, 1)
            end
            gridCorners:SetCornersShown(true)
         else
            gridCorners:SetCornersShown(false)
         end
      end

      local CATALOGUE_MIN_HEIGHT = CATALOGUE_ENTRY_HEIGHT

      local function neededHeight()
         local total = TITLE_OFFSET
         for _, section in ipairs(sections) do
            total = total + HEADER_HEIGHT + 2 + HEADER_CONTENT_GAP
            if not section:IsCollapsed() then
               if section == catalogueSection then
                  total = total + CATALOGUE_MIN_HEIGHT
               else
                  total = total + section.contentHeight + (section.grip and RESIZE_GRIP_HEIGHT or 0)
               end
            end
            total = total + SECTION_GAP
         end
         return total
      end

      local PANEL_BOTTOM_MARGIN = PAD + 6

      local function panelLimit()
         local height = filterPanel:GetHeight()
         if not height or height <= 0 then return nil end
         return height - PANEL_BOTTOM_MARGIN
      end

      panelFits = function()
         local limit = panelLimit()
         return not limit or neededHeight() <= limit
      end

      maxRowsFor = function(section)
         local limit = panelLimit()
         if not limit then return math.huge end
         local others = neededHeight() - section.contentHeight
         return math.max(1, math.floor((limit - others) / ENTRY_HEIGHT))
      end

      fitSections = function(keep)
         while not panelFits() do
            local victim
            for i = #sections, 1, -1 do
               local section = sections[i]
               if section ~= keep and not section:IsCollapsed() then
                  victim = section
                  break
               end
            end
            if not victim then break end
            panelState.collapsed[victim.key] = true
         end
         for i = #sections, 1, -1 do
            local section = sections[i]
            if panelFits() then break end
            if section.SetVisibleRows and not section:IsCollapsed() then
               section:SetVisibleRows(math.min(section.contentHeight / ENTRY_HEIGHT, maxRowsFor(section)))
            end
         end
      end

      layoutPanel = function()
         local y = -TITLE_OFFSET
         local catalogueTop
         for _, section in ipairs(sections) do
            section.header:ClearAllPoints()
            section.header:SetPoint("TOP", filterPanel, "TOP", 0, y)
            section:UpdateArrow()
            y = y - HEADER_HEIGHT - 2 - HEADER_CONTENT_GAP
            section.content:ClearAllPoints()
            section.content:SetPoint("TOPLEFT", filterPanel, "TOPLEFT", PAD, y)
            if section:IsCollapsed() then
               section.content:Hide()
               if section.grip then section.grip:Hide() end
            else
               section.content:Show()
               if section == catalogueSection then
                  catalogueTop = y
               else
                  section.content:SetHeight(section.contentHeight)
                  y = y - section.contentHeight
                  if section.grip then
                     section.grip:ClearAllPoints()
                     section.grip:SetPoint("TOPLEFT", filterPanel, "TOPLEFT", PAD, y)
                     section.grip:Show()
                     y = y - RESIZE_GRIP_HEIGHT
                  end
               end
            end
            y = y - SECTION_GAP
         end
         if catalogueTop then
            catalogueSection.content:SetPoint("BOTTOMRIGHT", filterPanel, "BOTTOMRIGHT", -PAD, PAD)
         end
      end

      for _, section in ipairs(sections) do
         section.header:SetScript("OnClick", function()
            panelState.collapsed[section.key] = not section:IsCollapsed() or nil
            if not section:IsCollapsed() then fitSections(section) end
            layoutPanel()
         end)
      end

      local function updateToggle()
         panelToggle:ClearAllPoints()
         if filterPanel:IsShown() then
            panelToggle:SetPoint("RIGHT", filterPanel, "LEFT", 2, 0)
            panelToggle.icon:SetTexCoord(0.42187500, 0.23437500, 0.01562500, 0.20312500)
         else
            panelToggle:SetPoint("RIGHT", gobFrame, "LEFT", 2, 0)
            panelToggle.icon:SetTexCoord(0.23437500, 0.42187500, 0.01562500, 0.20312500)
         end
      end

      panelToggle:SetScript("OnClick", function()
         filterPanel:SetShown(not filterPanel:IsShown())
         panelState.open = filterPanel:IsShown()
         updateToggle()
      end)

      filterPanel:SetScript("OnShow", function()
         fitSections()
         layoutPanel()
         refreshCatalogues()
      end)
      filterPanel:HookScript("OnSizeChanged", function()
         fitSections()
         layoutPanel()
      end)
      if filterPanel.CloseButton then
         filterPanel.CloseButton:SetScript("OnClick", function()
            filterPanel:Hide()
            panelState.open = false
            updateToggle()
         end)
      end

      local originalOnValueChanged = catalogListScrollDown.OnValueChanged
      catalogListScrollDown.OnValueChanged = function(...)
         originalOnValueChanged(...)
         if panelFilterGroups[1] then startSearch() end
         if filterPanel:IsShown() then refreshCatalogues() end
      end
      hooksecurefunc(catalogListScrollDown, "SetOptions", function()
         if filterPanel:IsShown() then refreshCatalogues() end
      end)
      hooksecurefunc(tabs, "SelectTab", function(_, _, runCallback)
         if runCallback and panelFilterGroups[1] then startSearch() end
      end)

      if g.db.filterCatalogues then
         for _, old in ipairs(g.db.filterCatalogues) do
            local name = old.text or ""
            if name:len() <= 2 then name = name .. " Catalogue" end
            local value = addCatalog(name)
            if value then
               local catalogue = g.db.catalogNameList[value]
               catalogue.keywords, catalogue.exclude = old.keywords, old.exclude
               catalogue.color, catalogue.icon = old.color, old.icon
            end
         end
         g.db.filterCatalogues = nil
      end

      layoutPanel()
      filterPanel:SetShown(panelState.open and true or false)
      if filterPanel:IsShown() then refreshCatalogues() end
      updateToggle()
   end

   --Layout
   local ddX, ddY = ui.DROPDOWN_INSET_X, ui.DROPDOWN_OFFSET_Y
   currentPageLabel:SetPoint("BOTTOM", gobFrame, "BOTTOM", 0, 10);

   local TOOLBAR_MARGIN = 20
   local ROW1_Y = -55
   local SEARCHBOX_ART_LEFT = 5
   searchOptionsButton:SetPoint("RIGHT", gobFrame, "TOPRIGHT", -TOOLBAR_MARGIN, ROW1_Y);
   searchButton:SetPoint("RIGHT", searchOptionsButton, "LEFT", -2, 0);
   searchBox:SetPoint("LEFT", gobFrame, "TOPLEFT", TOOLBAR_MARGIN + SEARCHBOX_ART_LEFT, ROW1_Y);
   searchBox:SetPoint("RIGHT", searchButton, "LEFT", -4, 0);
   optsFrame:SetPoint("TOPRIGHT", searchOptionsButton, "BOTTOMRIGHT", 0, -2)

   local ROW2_Y = -36
   exportButton:SetPoint("RIGHT", searchOptionsButton, "RIGHT", 0, ROW2_Y);
   importButton:SetPoint("RIGHT", exportButton, "LEFT", -5, 0);
   addOrRemoveFromCatalog:SetPoint("RIGHT", importButton, "LEFT", -5, 0);
   catalogListScrollDown:SetPoint("RIGHT", addOrRemoveFromCatalog, "LEFT", -5 + ddX, -ddY);
   catalogNewOrDelete:SetPoint("LEFT", searchBox, "LEFT", -SEARCHBOX_ART_LEFT, ROW2_Y);
   catalogNewOrDelete:SetPoint("RIGHT", catalogListScrollDown, "LEFT", ddX - 5, ddY);
   layoutCells()
   previousButton:SetPoint("BOTTOMLEFT", gobFrame, "BOTTOMLEFT", 25, 8);
   nextButton:SetPoint("BOTTOMRIGHT", gobFrame, "BOTTOMRIGHT", -25, 8);
   do
      local topLevel = math.max(20, gobFrame:GetFrameLevel(), gobFrame.NineSlice and gobFrame.NineSlice:GetFrameLevel() or 0,
         gobFrame.ResizeGrip and gobFrame.ResizeGrip:GetFrameLevel() or 0) + 10
      for _, button in ipairs({ previousButton, nextButton }) do
         button:SetFrameLevel(topLevel)
      end
   end

   updateNamesLabel()
   toggleOV(gobFrame)

   -- Page / search / tab memory: the open tab, page and Keywords text are
   -- kept when the window closes, and saved (g.db.lastViewMode, lastPage,
   -- lastSearch) so they also come back after a /reload.
   local function clampPage(list, page)
      local numPages = (list == fakePaginationGODITable) and getGODIPageCount() or #list
      return math.max(1, math.min(page or 1, math.max(numPages or 1, 1)))
   end

   local function showPage(page)
      if not currentGobList or (currentGobList ~= fakePaginationGODITable and #currentGobList == 0) then
         currentGobList = fakePaginationGODITable
      end
      page = clampPage(currentGobList, page)
      updateGobGrid(currentGobList, page)
      gobFrameSlider:SetValue(page)
   end

   local VIEW_TAB_NAMES = {
      [VIEW_OBJECTS] = "GameObjects",
      [VIEW_DISPLAYS] = "DisplayIDs",
      [VIEW_ANIMKITS] = "AnimKits",
      [VIEW_TILESETS] = "Tilesets",
   }
   local savedSearch = g.db.lastSearch
   local savedPage = g.db.lastPage or 1
   currentGobList = fakePaginationGODITable
   local savedTab = VIEW_TAB_NAMES[g.db.lastViewMode]
   if savedTab and g.db.lastViewMode ~= VIEW_OBJECTS and tabs and tabs.SelectTab then
      -- Runs the tab's own setup (data source, page count, catalogue).
      tabs:SelectTab(savedTab, true)
   end
   if savedSearch and savedSearch:len() > 1 then
      searchBox:SetText(savedSearch)
      startSearch()
   end
   showPage(savedPage)

   gobFrame:HookScript("OnHide", function()
      g.db.lastPage = currentPage
      g.db.lastSearch = searchBox:GetText()
      g.db.lastViewMode = viewMode
   end)

   -- Making the models reappear after closing, on the page that was open.
   gobFrame:HookScript("OnShow", function(self)
      showPage(currentPage)
   end)


end


SLASH_EPSV1 = "/epsilonviewer"
SLASH_EPSV2 = "/viewer"
SlashCmdList["EPSV"] = function(msg)
   if isOVOpen then
      toggleOV()
   else ShowGobBrowser()
   end
end
