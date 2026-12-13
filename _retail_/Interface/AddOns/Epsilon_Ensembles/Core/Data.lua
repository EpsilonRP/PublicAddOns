-- ===========================================================================
--  Core/Data.lua — pure functions
--
--  No frame access, no C_Ensemble calls. Every function takes data, returns
--  new/transformed data. UI and API layers call these to build provider data.
-- ===========================================================================

local _, EpsilonEnsembles = ...

local Data = {}
EpsilonEnsembles.Core = EpsilonEnsembles.Core or {}
EpsilonEnsembles.Core.Data = Data

-- Resolved lazily in the users below; Core/AttachmentPoints.lua must simply
-- load before this file's functions run, not before its top-level code.
local function attachmentPoints()
    return EpsilonEnsembles.Core.AttachmentPoints
end

--------------------------------------------------------------------------
-- Build list entries for the ensembles list (itemId + name + id + icon).
-- name + icon are derived from the bound item by Ensemble.FromApi, so this
-- stays pure and free of C_Ensemble / frame calls.
-- @param ensembles EnsembleData[]
-- @return table[]  { id, name, itemId }
--------------------------------------------------------------------------
function Data.BuildEnsembleListEntries(ensembles)
    local entries = {}
    for _, ens in ipairs(ensembles or {}) do
        entries[#entries + 1] = {
            id     = ens.ensembleId,
            name   = ens.name or "",
            itemId = ens.itemId or 0,
            icon   = ens.icon,
            -- Marks owned ensembles for the list UI: the per-entry delete
            -- button is only shown for these (public search entries lack it).
            mine   = true,
            -- Drives the per-entry public badge in the list UI.
            isPublic = ens.isPublic == true,
        }
    end
    return entries
end

--------------------------------------------------------------------------
-- Build flat component list entries for the create window.
-- Model components and texture components are merged; each entry carries
-- its 1-based array index into the respective component list and an
-- isTexture flag so the API can identify which array to operate on, plus
-- the display id of the look it was added with (component.id; 0 when a
-- component carries none).
-- Labels show the attach point / body section only; the filedataID lives in
-- the row tooltip (UIUXSuggestions.md). When several components of one look
-- share an attach point or section, every one of them is numbered.
-- @param ensembleData EnsembleData
-- @return table[]  { componentIndex, label, isModel, isTexture, displayId, component }
--------------------------------------------------------------------------
function Data.BuildComponentListEntries(ensembleData)
    local entries = {}
    for i, comp in ipairs(ensembleData.modelComponents or {}) do
        entries[#entries + 1] = {
            componentIndex = i,
            label          = attachmentPoints().GetAttachPointLabel(comp.attachmentId),
            isModel        = true,
            isTexture      = false,
            displayId      = comp.id or 0,
            component      = comp,
        }
    end
    for i, comp in ipairs(ensembleData.textureComponents or {}) do
        entries[#entries + 1] = {
            componentIndex = i,
            label          = attachmentPoints().GetSectionName(comp.sectionId),
            isModel        = false,
            isTexture      = true,
            displayId      = comp.id or 0,
            component      = comp,
        }
    end

    -- Number duplicates: two components of one look at the same attach point
    -- become "Right Shoulder 1" and "Right Shoulder 2"; single components
    -- stay unnumbered. Keyed by look + kind + attachment/section id, so the
    -- numbers restart in every item group.
    local function duplicateKey(entry)
        return entry.isTexture and ("%s:t%s"):format(entry.displayId, entry.component.sectionId)
            or ("%s:m%s"):format(entry.displayId, entry.component.attachmentId)
    end
    local counts = {}
    for _, entry in ipairs(entries) do
        local key = duplicateKey(entry)
        counts[key] = (counts[key] or 0) + 1
    end
    local seen = {}
    for _, entry in ipairs(entries) do
        local key = duplicateKey(entry)
        if counts[key] > 1 then
            seen[key] = (seen[key] or 0) + 1
            entry.label = ("%s %d"):format(entry.label, seen[key])
        end
    end
    return entries
end

--------------------------------------------------------------------------
-- Group the component list entries by look, for the item groups of the
-- create window: one group per display id. Entries keep the flat list's
-- order inside a group, so a group lists its models first.
--
-- Groups without textures come first, in the order their models appear.
-- Groups with textures follow, top layer first: a group higher in the list
-- is worn over the ones below it. The game paints texture components in the
-- order they are stored, a later one over an earlier one on the same body
-- section, so that is the reverse of the paint order: the group painted
-- last is listed first, and an item newly added to the ensemble (its
-- textures are stored last) appears at the top of them. Such a group
-- carries paintIndex, its place in the paint order (1 = painted first,
-- underneath, so listed last). The stored order itself is not changed here.
-- @param ensembleData EnsembleData
-- @return table[] groups   { kind = "group", displayId, entries = entry[], paintIndex? }
-- @return table[] entries  the flat list the groups were built from
--------------------------------------------------------------------------
function Data.BuildComponentGroups(ensembleData)
    local entries = Data.BuildComponentListEntries(ensembleData)
    local found, byDisplay, painted = {}, {}, {}
    for _, entry in ipairs(entries) do
        local group = byDisplay[entry.displayId]
        if not group then
            group = { kind = "group", displayId = entry.displayId, entries = {} }
            byDisplay[entry.displayId] = group
            found[#found + 1] = group
        end
        group.entries[#group.entries + 1] = entry
        -- The flat list holds the textures in list order, so the groups meet
        -- their first texture in paint order.
        if entry.isTexture and not group.paintIndex then
            painted[#painted + 1] = group
            group.paintIndex = #painted
        end
    end
    local groups = {}
    for _, group in ipairs(found) do
        if not group.paintIndex then
            groups[#groups + 1] = group
        end
    end
    -- Top layer first: the paint order from its end.
    for place = #painted, 1, -1 do
        groups[#groups + 1] = painted[place]
    end
    return groups, entries
end

--------------------------------------------------------------------------
-- The texture order that moves one item group a place up or down the list,
-- among the groups with textures. Each group's textures stay together and
-- keep their own order.
-- @param groups table[]  as returned by BuildComponentGroups, in list order
-- @param displayId number  the group to move
-- @param delta number  -1 = one place up the list (painted a step later,
--                       worn over one more item), 1 = one place down the
--                       list (painted a step earlier, worn under one more)
-- @return number[]|nil  1-based indices into textureComponents in the new
--                       stored order, which is the paint order (for
--                       Ensemble:SetTextureOrder); nil when the group has
--                       no textures or is already at that end of the list
--------------------------------------------------------------------------
function Data.GroupTextureOrderAfterMove(groups, displayId, delta)
    local listed, from = {}, nil
    for _, group in ipairs(groups or {}) do
        if group.paintIndex then
            listed[#listed + 1] = group
            if group.displayId == displayId then
                from = #listed
            end
        end
    end
    local to = from and from + delta
    if not to or to == from or not listed[to] then
        return nil
    end
    listed[from], listed[to] = listed[to], listed[from]
    -- The list is top layer first, so the textures are stored from its
    -- bottom up: the lowest group is painted first.
    local order = {}
    for place = #listed, 1, -1 do
        for _, entry in ipairs(listed[place].entries) do
            if entry.isTexture then
                order[#order + 1] = entry.componentIndex
            end
        end
    end
    return order
end

--------------------------------------------------------------------------
-- The order that puts a rebuilt ensemble's texture components back into
-- the order of a saved copy. An import adds the saved looks again, which
-- lists the textures of the looks with models first; the saved order, which
-- is the paint order, can be another one.
--
-- A texture component is known by its body section and its material
-- (sectionId, filedataid). The DLL keeps one component per such pair,
-- whichever look brought it first, so the pair names one component in a
-- list and the look (id) is no part of it.
--
-- A rebuilt component the saved copy does not hold (the author had removed
-- it; adding the look again brings it back) goes next to its own look's
-- textures: behind the look's nearest texture before it in the rebuilt
-- list, or in front of the look's first one when it comes before them all.
-- The look keeps its place in the order that way, and the piece is layered
-- where it was before it was removed. When the saved copy holds none of the
-- look's textures, the look has no place of its own: its textures go first,
-- painted underneath everything the saved copy does hold.
-- @param fresh table[]|nil  the rebuilt list (textureComponents)
-- @param saved table[]|nil  the saved list
-- @return number[]|nil  1-based indices into `fresh` in the wanted order,
--                       each once (for Ensemble:SetTextureOrder); nil when
--                       `fresh` is in that order already
--------------------------------------------------------------------------
function Data.TextureOrderLikeSaved(fresh, saved)
    local function keyOf(comp)
        return ("%s:%s"):format(tostring(comp.sectionId), tostring(comp.filedataid))
    end
    local savedPlace = {}
    for place, comp in ipairs(saved or {}) do
        local key = keyOf(comp)
        savedPlace[key] = savedPlace[key] or place
    end

    -- A slot per rebuilt component: its place in the saved order, a step
    -- within that place (0 = the saved component itself, below 0 in front of
    -- it, above 0 behind it) and its own index, which keeps the rebuilt
    -- order among equals.
    local slots, latest, waiting = {}, {}, {}
    for index, comp in ipairs(fresh or {}) do
        local look = comp.id or 0
        local slot = { index = index, place = savedPlace[keyOf(comp)], step = 0 }
        slots[index] = slot
        if slot.place then
            -- The look's components that came before any saved one of it.
            for n, early in ipairs(waiting[look] or {}) do
                early.place, early.step = slot.place, n - #waiting[look] - 1
            end
            waiting[look] = nil
            latest[look] = slot
        elseif latest[look] then
            slot.place, slot.step = latest[look].place, latest[look].step + 1
            latest[look] = slot
        else
            waiting[look] = waiting[look] or {}
            table.insert(waiting[look], slot)
        end
    end
    -- Looks without a saved texture: in front of every saved place.
    for _, slot in ipairs(slots) do
        slot.place = slot.place or 0
    end

    table.sort(slots, function(a, b)
        if a.place ~= b.place then return a.place < b.place end
        if a.step ~= b.step then return a.step < b.step end
        return a.index < b.index
    end)
    local order, changed = {}, false
    for position, slot in ipairs(slots) do
        order[position] = slot.index
        changed = changed or slot.index ~= position
    end
    return changed and order or nil
end

--------------------------------------------------------------------------
-- The particle switch of a model component. A model component's geosets
-- list can hold one entry that is no geoset: its id is the reserved
-- PARTICLES_GEOSET_ID (ENSEMBLE_GEOSET_ID_PARTICLES in the DLL's
-- EnsembleService.h) and its `active` says whether the piece's particle
-- effects play. A component without the entry has them on. The entry is
-- saved with the ensemble like a geoset and keeps its place in the list, so
-- the geosets around it keep the positions the DLL addresses them by.
--------------------------------------------------------------------------
Data.PARTICLES_GEOSET_ID = 32767

---@param component table|nil  a modelComponent
---@return boolean  false only when the component carries the entry switched off
function Data.ComponentParticlesEnabled(component)
    for _, geo in ipairs(component and component.geosets or {}) do
        if geo.id == Data.PARTICLES_GEOSET_ID then
            return geo.active and true or false
        end
    end
    return true
end

---@param component table|nil  a modelComponent
---@return boolean  true when the component carries the particle entry, on or off
function Data.ComponentHasParticlesEntry(component)
    for _, geo in ipairs(component and component.geosets or {}) do
        if geo.id == Data.PARTICLES_GEOSET_ID then
            return true
        end
    end
    return false
end

--------------------------------------------------------------------------
-- The light switch of a model component, the same way: an entry with the
-- reserved LIGHTS_GEOSET_ID (ENSEMBLE_GEOSET_ID_LIGHTS in the DLL) whose
-- `active` says whether the lights of the piece's own model shine, such as
-- the glow a wand throws around it. A component without the entry has them
-- on. It is no geoset either.
--------------------------------------------------------------------------
Data.LIGHTS_GEOSET_ID = 32766

---@param id number|nil  the id of an entry in a model component's geosets list
---@return boolean  true for a switch entry (particles or lights), which is no geoset
function Data.IsSwitchId(id)
    return id == Data.PARTICLES_GEOSET_ID or id == Data.LIGHTS_GEOSET_ID
end

---@param component table|nil  a modelComponent
---@return boolean  false only when the component carries the light entry switched off
function Data.ComponentLightsEnabled(component)
    for _, geo in ipairs(component and component.geosets or {}) do
        if geo.id == Data.LIGHTS_GEOSET_ID then
            return geo.active and true or false
        end
    end
    return true
end

---@param component table|nil  a modelComponent
---@return boolean  true when the component carries the light entry, on or off
function Data.ComponentHasLightsEntry(component)
    for _, geo in ipairs(component and component.geosets or {}) do
        if geo.id == Data.LIGHTS_GEOSET_ID then
            return true
        end
    end
    return false
end

-- Whether a switch row is shown (see Data.ShowParticleSwitch).
local function showSwitch(hasEntry, canSwitch, canTell, hasEffect)
    if not canSwitch then
        return false
    end
    if not canTell then
        return true
    end
    if hasEffect ~= nil then
        return hasEffect and true or false
    end
    return hasEntry and true or false
end

--------------------------------------------------------------------------
-- Whether a model component's Toggle Geosets list shows the particle
-- switch. The switch only acts on the particle emitters of the piece's own
-- model, so a model without any gets no row.
-- @param component table|nil  the modelComponent
-- @param canSwitch boolean  the DLL can switch particles (Ensemble.CanSetParticles)
-- @param canTell boolean  the DLL and EpsilonLib can say whether a model has
--   particles (Ensemble.CanGetModelParticles)
-- @param hasParticles boolean|nil  Ensemble.ModelHasParticles(component):
--   true, false, or nil while the model has not been seen loaded
-- @return boolean
--   no switch call                 -> no row
--   cannot tell                    -> a row on every piece, as before the DLL could tell
--   known                          -> a row exactly when the model has particles
--   not known yet                  -> a row only on a piece that carries the
--                                     particle entry, so effects that were
--                                     saved off can be put back on meanwhile
--------------------------------------------------------------------------
function Data.ShowParticleSwitch(component, canSwitch, canTell, hasParticles)
    return showSwitch(Data.ComponentHasParticlesEntry(component), canSwitch, canTell, hasParticles)
end

--------------------------------------------------------------------------
-- Whether a model component's Toggle Geosets list shows the light switch,
-- by the same rules as the particle switch: the switch only acts on the
-- lights of the piece's own model, so a model without any gets no row.
-- @param component table|nil  the modelComponent
-- @param canSwitch boolean  the DLL can switch lights (Ensemble.CanSetLights)
-- @param canTell boolean  the DLL and EpsilonLib can say whether a model has
--   lights (Ensemble.CanGetModelLights)
-- @param hasLights boolean|nil  Ensemble.ModelHasLights(component): true,
--   false, or nil while the model has not been seen loaded
-- @return boolean
--------------------------------------------------------------------------
function Data.ShowLightSwitch(component, canSwitch, canTell, hasLights)
    return showSwitch(Data.ComponentHasLightsEntry(component), canSwitch, canTell, hasLights)
end

--------------------------------------------------------------------------
-- Whether something about a model component's Toggle Geosets list is still
-- on its way: its geosets (they arrive when the model's skin has loaded),
-- or the answer whether its model has particles or lights. The editor looks
-- again while this is true.
-- @param component table|nil  the modelComponent
-- @param canSwitch boolean, canTell boolean, hasParticles boolean|nil  as for
--   Data.ShowParticleSwitch
-- @param canSwitchLights boolean|nil, canTellLights boolean|nil,
--   hasLights boolean|nil  as for Data.ShowLightSwitch
-- @return boolean
--------------------------------------------------------------------------
function Data.GeosetListAwaited(component, canSwitch, canTell, hasParticles, canSwitchLights, canTellLights, hasLights)
    if not component then
        return false
    end
    if Data.CountComponentGeosets(component) == 0 then
        return true
    end
    if canSwitch and canTell and hasParticles == nil then
        return true
    end
    return (canSwitchLights and canTellLights and hasLights == nil) and true or false
end

---@param component table|nil  a modelComponent
---@return number  how many geosets the component has, the switches not counted
function Data.CountComponentGeosets(component)
    local count = 0
    for _, geo in ipairs(component and component.geosets or {}) do
        if not Data.IsSwitchId(geo.id) then
            count = count + 1
        end
    end
    return count
end

--------------------------------------------------------------------------
-- Pair the geosets of a model component with those of a saved copy of the
-- same piece (an imported ensemble), for putting the saved states back.
-- Both lists come from the same model, so their geosets pair off in list
-- order. The particle and light switches are no geosets and are left out on
-- both sides, wherever they sit in either list: a geoset behind one still
-- meets its own geoset and not its neighbour.
-- @param component table|nil  the component the states go back onto
-- @param saved table|nil  the saved copy of it
-- @return table[]  { index, geoset, saved } per pair: index = the geoset's
--   position in component.geosets (what ToggleGeoset/ToggleSubmesh take),
--   geoset = component.geosets[index], saved = its counterpart. A geoset
--   without a counterpart has no pair.
--------------------------------------------------------------------------
function Data.PairComponentGeosets(component, saved)
    local savedGeosets = {}
    for _, savedGeo in ipairs(saved and saved.geosets or {}) do
        if not Data.IsSwitchId(savedGeo.id) then
            savedGeosets[#savedGeosets + 1] = savedGeo
        end
    end

    local paired, place = {}, 0
    for gi, geo in ipairs(component and component.geosets or {}) do
        if not Data.IsSwitchId(geo.id) then
            place = place + 1
            if savedGeosets[place] then
                paired[#paired + 1] = { index = gi, geoset = geo, saved = savedGeosets[place] }
            end
        end
    end
    return paired
end

--------------------------------------------------------------------------
-- Build a flat geoset+submesh entry list for a model component.
-- Geoset entries come first, each followed by its submesh entries (indented
-- in the UI). Each entry carries enough context for the toggle handler:
--   componentId    -> the component's `id` field (reference only)
--   componentIndex -> 1-based array index into modelComponents (feeds
--                     ToggleGeoset/ToggleSubmesh; the Ensemble wrapper
--                     converts to the API's 0-based componentIndex)
-- The particle and light switches never get a geoset entry; the geosets
-- keep their geosetIndex, the position in the full list. With withParticles
-- the list starts with one entry for the particle switch instead, and with
-- withLights one for the light switch follows.
-- @param component table  a modelComponent with .geosets and .id
-- @param componentIndex number  1-based index into modelComponents
-- @param withParticles boolean|nil  true when the particle effects can be
--   switched (Ensemble.CanSetParticles)
-- @param withLights boolean|nil  true when the lights can be switched
--   (Ensemble.CanSetLights)
-- @return table[]  entries:
--   particles: { kind="particles", active, componentId, componentIndex }
--   lights:    { kind="lights",    active, componentId, componentIndex }
--   geoset:    { kind="geoset",  id, active, componentId, componentIndex, geosetIndex }
--   submesh:   { kind="submesh", id, active, componentId, componentIndex, geosetIndex, submeshIndex }
--------------------------------------------------------------------------
function Data.BuildGeosetEntries(component, componentIndex, withParticles, withLights)
    local entries = {}
    if not component or not component.geosets then return entries end

    if withParticles then
        entries[#entries + 1] = {
            kind           = "particles",
            active         = Data.ComponentParticlesEnabled(component),
            componentId    = component.id,
            componentIndex = componentIndex,
        }
    end
    if withLights then
        entries[#entries + 1] = {
            kind           = "lights",
            active         = Data.ComponentLightsEnabled(component),
            componentId    = component.id,
            componentIndex = componentIndex,
        }
    end

    for gi, geo in ipairs(component.geosets) do
        if not Data.IsSwitchId(geo.id) then
            entries[#entries + 1] = {
                kind           = "geoset",
                id             = geo.id,
                active         = geo.active,
                componentId    = component.id,
                componentIndex = componentIndex,
                geosetIndex    = gi,
            }
            for si, sub in ipairs(geo.submeshes or {}) do
                entries[#entries + 1] = {
                    kind           = "submesh",
                    id             = sub.id,
                    active         = sub.active,
                    componentId    = component.id,
                    componentIndex = componentIndex,
                    geosetIndex    = gi,
                    submeshIndex   = si,
                }
            end
        end
    end
    return entries
end

--------------------------------------------------------------------------
-- The bare body, geoset 0000, sits in the model's group 0 with the hair
-- styles (0001 and up). The list gives it a group of its own, "Body",
-- listed above every other group, so it isn't filed under Hair Style.
--------------------------------------------------------------------------
local BODY_GROUP = -1

--------------------------------------------------------------------------
-- Character geoset ids from here up are barber shop models (collection
-- pieces): the DLL's CHARACTER_COLLECTION_ID_BASE plus the
-- ChrCustomizationSkinnedModel row id. The game wears one choice per
-- customization option, so of the barber shop pieces of one option only
-- one shows at a time, however many the ensemble turns on.
--------------------------------------------------------------------------
local COLLECTION_ID_BASE = 50000

-- What a group's header adds for that: "Only One" when two or more of its
-- barber shop pieces belong to one option and no other option has pieces
-- in it, "One Each" when they belong to several options (one per option),
-- nil otherwise or without the DB2 labels (which name each piece's option).
-- Like the header's name, pieces players can pick decide it when the group
-- has any; NPC-only pieces otherwise.
local function characterGeosetGroupLimit(geosets, labels)
    if not labels then
        return nil
    end
    local pieces, anyPlayer = {}, false
    for _, geo in ipairs(geosets) do
        if geo.id >= COLLECTION_ID_BASE then
            local uses = labels.geosets and labels.geosets[geo.id]
            local use = uses and uses[1] or {}
            pieces[#pieces + 1] = use
            if not use.npcOnly then
                anyPlayer = true
            end
        end
    end
    local perOption, options, limited = {}, 0, false
    for _, use in ipairs(pieces) do
        if not (anyPlayer and use.npcOnly) then
            local optionId = use.optionId or 0
            if not perOption[optionId] then
                perOption[optionId] = 0
                options = options + 1
            end
            perOption[optionId] = perOption[optionId] + 1
            if perOption[optionId] > 1 then
                limited = true
            end
        end
    end
    if not limited then
        return nil
    end
    return options == 1 and "Only One" or "One Each"
end

--------------------------------------------------------------------------
-- Which barber shop piece of an option an ensemble wears. Turning a piece
-- on swaps the character's choice of the piece's customization option for
-- the choice the DLL picks for it (a player choice first, then the lowest
-- choice id), and of the pieces that are on, the one listed last wins.
-- These need the DB2 labels; without them they change nothing.
--------------------------------------------------------------------------
local function barberPieceChoice(geosetId, labels)
    if geosetId < COLLECTION_ID_BASE then
        return nil
    end
    local uses = labels and labels.geosets and labels.geosets[geosetId]
    local best
    for _, use in ipairs(uses or {}) do
        if not best then
            best = use
        elseif (not best.npcOnly) == (not use.npcOnly) then
            if use.choiceId < best.choiceId then
                best = use
            end
        elseif best.npcOnly then
            best = use
        end
    end
    return best
end

---@return number|nil  the customization option a barber shop piece swaps
function Data.GetBarberPieceOption(geosetId, labels)
    local use = barberPieceChoice(geosetId, labels)
    return use and use.optionId
end

---@param overrides table  ensemble.data.characterGeosets
---@return table|nil  per option id: { geosetId, choiceId } of the piece worn
function Data.GetWornBarberChoices(overrides, labels)
    if not (labels and labels.geosets) then
        return nil
    end
    local worn = {}
    for _, ov in ipairs(overrides or {}) do
        if ov.active then
            local use = barberPieceChoice(ov.id, labels)
            if use then
                worn[use.optionId] = { geosetId = ov.id, choiceId = use.choiceId }
            end
        end
    end
    return worn
end

-- Whether a barber shop piece's row shows as on. Once the ensemble wears a
-- piece of the option, only the pieces of the choice it wears are on (one
-- choice can show more than one piece); a piece the ensemble turns off
-- stays off. Every other row keeps the state it has.
function Data.IsBarberPieceShown(geosetId, active, overridden, worn, labels)
    if not worn or geosetId < COLLECTION_ID_BASE or (overridden and not active) then
        return active
    end
    local use = barberPieceChoice(geosetId, labels)
    local wornChoice = use and worn[use.optionId]
    if not wornChoice then
        return active
    end
    for _, other in ipairs(labels.geosets[geosetId]) do
        if other.optionId == use.optionId and other.choiceId == wornChoice.choiceId then
            return true
        end
    end
    return false
end

-- The ensemble's other pieces of the same option that are on: they come
-- off when a piece is picked, so the pick is the one worn.
function Data.GetOtherBarberPiecesOn(overrides, geosetId, labels)
    local optionId = Data.GetBarberPieceOption(geosetId, labels)
    local others = {}
    if not optionId then
        return others
    end
    for _, ov in ipairs(overrides or {}) do
        if ov.id ~= geosetId and ov.active and Data.GetBarberPieceOption(ov.id, labels) == optionId then
            others[#others + 1] = ov.id
        end
    end
    return others
end

--------------------------------------------------------------------------
-- Build a nested geoset group structure for character geosets, suitable
-- for a tree data provider. Geosets are grouped by type = floor(id / 100)
-- (a collection piece by the group it sits in, when labels are given).
-- Each group is a header; each geoset carries its submeshes as children.
-- A group whose barber shop pieces show one at a time lists them under a
-- header of their own, "<name> (Only One)", after its plain geosets.
-- @param characterGeosets table  merged catalog (Ensemble.MergeCharacterGeosets)
-- @param labels table|nil  Ensemble.GetCharacterGeosetLabels(); nil = the
--   fixed type names
-- @return table[]  groups:
--   header:  { kind="header", typeId, label, geosets = geoset[] }
--   geoset:  { kind="geoset", id, active, overridden, geosetId, submeshCount, submeshes = submesh[],
--              typeLabel, label (nil without a DB2 name), uses (DB2 labels or nil), fromDB2 }
--   submesh: { kind="submesh", id, active, overridden, geosetId, submeshId }
--------------------------------------------------------------------------
function Data.BuildCharacterGeosetGroups(characterGeosets, labels)
    -- Bucket geosets by type id. A geoset id is listed once: a collection
    -- piece several choices show can come more than once, and it is on when
    -- any of them is.
    local groups = {}
    local order  = {}
    local seen   = {}
    for _, geo in ipairs(characterGeosets or {}) do
        local first = seen[geo.id]
        if first then
            first.active = first.active or geo.active
            first.overridden = first.overridden or geo.overridden
        else
            seen[geo.id] = geo
            local typeId = Data.GetCharacterGeosetGroupId(geo.id, labels)
            if not groups[typeId] then
                groups[typeId] = {}
                order[#order + 1] = typeId
            end
            groups[typeId][#groups[typeId] + 1] = geo
        end
    end
    table.sort(order)

    -- Groups whose names would be the same (several groups can belong to
    -- one option, e.g. three "Hair Style" groups) get their group number in
    -- the header, so each header can be told apart.
    local labelCount = {}
    for _, typeId in ipairs(order) do
        local label = Data.GetCharacterGeosetGroupLabel(typeId, labels)
        labelCount[label] = (labelCount[label] or 0) + 1
    end

    -- Plain geosets layer; barber shop pieces of one option show one at a
    -- time. A group with both lists the pieces under a header of their own
    -- (same name plus the limit) right after the plain ones, so the plain
    -- ones' header does not claim the limit.
    local sections = {}
    for _, typeId in ipairs(order) do
        local limit = characterGeosetGroupLimit(groups[typeId], labels)
        local plain, pieces = {}, {}
        for _, geo in ipairs(groups[typeId]) do
            local list = (limit and geo.id >= COLLECTION_ID_BASE) and pieces or plain
            list[#list + 1] = geo
        end
        if #plain > 0 then
            sections[#sections + 1] = { typeId = typeId, geosets = plain }
        end
        if #pieces > 0 then
            sections[#sections + 1] = { typeId = typeId, geosets = pieces, limit = limit }
        end
    end

    local result = {}
    for _, section in ipairs(sections) do
        local typeId = section.typeId
        -- Same string the header shows; carried on every child so rows can
        -- always render "Type — id", even for type ids beyond the known
        -- names table (bare numbers otherwise, user report).
        local typeLabel = Data.GetCharacterGeosetGroupLabel(typeId, labels)
        local headerLabel = typeLabel
        if labelCount[typeLabel] > 1 and typeId ~= BODY_GROUP then
            headerLabel = ("%s - Group %d"):format(typeLabel, typeId)
        end
        if section.limit then
            headerLabel = ("%s (%s)"):format(headerLabel, section.limit)
        end
        local geosets = {}
        for _, geo in ipairs(section.geosets) do
            local subs = {}
            for _, sub in ipairs(geo.submeshes or {}) do
                subs[#subs + 1] = {
                    kind       = "submesh",
                    id         = sub.id,
                    active     = sub.active,
                    overridden = sub.overridden,
                    geosetId   = geo.id,
                    submeshId  = sub.id,
                }
            end
            geosets[#geosets + 1] = {
                kind          = "geoset",
                id            = geo.id,
                active        = geo.active,
                overridden    = geo.overridden,
                geosetId      = geo.id,
                submeshCount  = #subs,
                submeshes     = subs,
                typeLabel     = typeLabel,
                label         = Data.GetCharacterGeosetLabel(geo.id, labels),
                uses          = labels and labels.geosets and labels.geosets[geo.id],
                fromDB2       = labels ~= nil,
            }
        end
        result[#result + 1] = {
            kind    = "header",
            typeId  = typeId,
            -- Name only, no raw type number (UIUXSuggestions.md), unless
            -- another header would read the same; the raw id stays
            -- available for tooltips. "(Only One)" / "(One Each)" on the
            -- header of a group's barber shop pieces when they show one at
            -- a time.
            label   = headerLabel,
            geosets = geosets,
        }
    end
    return result
end

--------------------------------------------------------------------------
-- Character geoset type names (wowdev ChrCustomizationGeoset).
-- Key = floor(id / 100), the two-digit type group.
--------------------------------------------------------------------------
local CharacterGeosetTypeNames = {
    [0]  = "Head / Hair",
    [1]  = "Beard / Facial 1",
    [2]  = "Sideburns / Facial 2",
    [3]  = "Moustache / Facial 3",
    [4]  = "Gloves",
    [5]  = "Boots",
    [6]  = "Shirt / Tail (Draenei F)",
    [7]  = "Ears",
    [8]  = "Sleeves",
    [9]  = "Legs (Kneepads / Legcuffs)",
    [10] = "Shirt Length",
    [11] = "Legs",
    [12] = "Tabard",
    [13] = "Robe",
    [14] = "Loincloth (DH/Pandaren F)",
    [15] = "Cape",
    [16] = "Facial Jewelry",
    [17] = "Eye Effects",
    [18] = "Belt / Bellypack",
    [19] = "Skin (Bone/Tail)",
    [20] = "Feet",
    [21] = "Skull",
    [22] = "Torso",
    [23] = "Hands",
    [24] = "Head Attachments (Horns)",
    [25] = "Facewear (Blindfolds/Runes)",
    [26] = "Shoulder",
    [27] = "Helm",
    [28] = "Arm Upper",
    [29] = "Arms Replace (Mechagnome)",
    [30] = "Legs Replace (Mechagnome)",
    [31] = "Feet Replace (Mechagnome)",
    [32] = "Head Swap",
    [33] = "Eyes",
    [34] = "Eyebrows",
    [35] = "Piercings / Earrings",
    [36] = "Necklaces",
    [37] = "Headdress",
    [38] = "Tail (Draenei)",
    [39] = "Misc Accessory",
    [40] = "Misc Feature (Chins/Tusks)",
    [41] = "Noses (Goblins)",
    [42] = "Hair Decoration (Lightforged)",
    [43] = "Horn Decoration (Highmountain)",
    [44] = "Body Size",
    [45] = "Unused / Unknown",
    [46] = "Unknown (Dracthyr)",
    [47] = "Unused / Unknown",
    [48] = "Unused / Unknown",
    [49] = "Unused / Unknown",
    [50] = "Unused / Unknown",
    [51] = "Eye Glow (all races)",
}

---@param typeId number
---@return string
function Data.GetCharacterGeosetTypeName(typeId)
    return CharacterGeosetTypeNames[typeId] or ("Type %d"):format(typeId)
end

-------------------------------------------------------------------------------
--- nil when the type group has no known name — lets callers distinguish a
--- real name from the "Type %d" placeholder without string matching.
---@param typeId number
---@return string|nil
function Data.GetKnownCharacterGeosetTypeName(typeId)
    return CharacterGeosetTypeNames[typeId]
end

--------------------------------------------------------------------------
-- Character geoset names from the character customization DB2s.
-- `labels` is Ensemble.GetCharacterGeosetLabels(): the option and choice
-- names the DB2s give each geoset of the previewed model, which the DLL
-- reads from the client's DB2s (ChrCustomizationOption -> Choice ->
-- Element -> Geoset), so they are right for every race and sex and follow
-- DB2 updates. nil (a DLL without the call) keeps the fixed names above.
-- Groups no customization uses keep their fixed name only when items set
-- them (gloves, boots, cape...); the client's item code fixes those.
--------------------------------------------------------------------------
local EquipmentGeosetTypes = {
    [4] = true, [5] = true, [8] = true, [9] = true, [10] = true, [11] = true,
    [12] = true, [13] = true, [15] = true, [18] = true, [20] = true, [22] = true,
    [23] = true, [26] = true, [27] = true, [28] = true,
}

---@param label table  one DB2 label { option, choice, npcOnly, ... }
---@return string  "Option: Choice", "Option" without a choice name, " (NPC)" for NPC-only choices
function Data.FormatCharacterGeosetLabel(label)
    local text = label.option or ""
    if label.choice and label.choice ~= "" then
        text = text ~= "" and ("%s: %s"):format(text, label.choice) or label.choice
    end
    if label.npcOnly then
        text = text .. " (NPC)"
    end
    return text
end

---@param geosetId number
---@param labels table|nil
---@return number  the group a geoset sits in: floor(id / 100), BODY_GROUP
---                for the body 0000, or for a collection piece the group its
---                DB2 row names
function Data.GetCharacterGeosetGroupId(geosetId, labels)
    if geosetId == 0 then
        return BODY_GROUP
    end
    local uses = labels and labels.geosets and labels.geosets[geosetId]
    if geosetId >= 10000 and uses and uses[1] then
        return uses[1].geosetType
    end
    return math.floor(geosetId / 100)
end

---@param typeId number
---@param labels table|nil
---@return string  header name: the options that use the group (player ones,
---                else NPC ones marked "(NPC)"), the fixed name for item
---                groups, "Group N" otherwise; the fixed names without labels
function Data.GetCharacterGeosetGroupLabel(typeId, labels)
    if typeId == BODY_GROUP then
        return "Body"
    end
    if not labels then
        return Data.GetCharacterGeosetTypeName(typeId)
    end
    local options = labels.groups and labels.groups[typeId] or {}
    local playerNames, npcNames = {}, {}
    for _, label in ipairs(options) do
        if label.option and label.option ~= "" then
            local names = label.npcOnly and npcNames or playerNames
            names[#names + 1] = label.option
        end
    end
    if #playerNames > 0 then
        return table.concat(playerNames, " / ")
    end
    if #npcNames > 0 then
        return table.concat(npcNames, " / ") .. " (NPC)"
    end
    if EquipmentGeosetTypes[typeId] then
        return CharacterGeosetTypeNames[typeId]
    end
    return ("Group %d"):format(typeId)
end

---@param geosetId number
---@param labels table|nil
---@return string|nil  the geoset's own DB2 name ("Sideburns: Tails"), "Body"
---                    for 0000; nil without labels or without a DB2 name
function Data.GetCharacterGeosetLabel(geosetId, labels)
    if not labels then
        return nil
    end
    if geosetId == 0 then
        return "Body"
    end
    local uses = labels.geosets and labels.geosets[geosetId]
    if uses and uses[1] then
        return Data.FormatCharacterGeosetLabel(uses[1])
    end
    return nil
end


