local EpsilonLib, EpsiLib = ...;

--===========================================================================
--  EpsilonLib.Classes.Ensemble
--
--  Sole boundary to the C_Ensemble DLL interface. Every method that mutates
--  state calls C_Ensemble, receives the updated ensemble table, and re-maps
--  it onto self.data via the pure Ensemble.FromApi function. Methods return
--  self for chaining.
--
--  Index bases:
--    * componentIndex -> 1-based Lua array index into model/texture
--                        components, used by RemoveComponent,
--                        ToggleGeoset, ToggleSubmesh, SetParticles and
--                        SetLights (-> 0-based)
--    * geosetIndex    -> 1-based Lua array index into component.geosets
--                        (converted to 0-based for C_Ensemble)
--    * submeshIndex   -> 1-based Lua array index into geoset.submeshes
--                        (converted to 0-based for C_Ensemble)
--    * geosetId       -> the geoset's `id` field (skinSectionId)      (no -1)
--    * submeshId      -> the submesh's `id` field (mesh array index)  (no -1)
--===========================================================================

local Ensemble = {}
local EnsembleMixin = {}

-------------------------------------------------------------------------------
-- Pure: build a data table from a C_Ensemble return table.
-- Does not touch C_Ensemble. Safe to call on cached/exported snapshots.
-------------------------------------------------------------------------------
---@param api table  ensemble table returned by C_Ensemble.Query / mutations
---@return EnsembleData
function Ensemble.FromApi(api)
    if not api then return nil end

    local function mapGeosets(geosets)
        local out = {}
        for i, geo in ipairs(geosets or {}) do
            local subs = {}
            for s, sub in ipairs(geo.submeshes or {}) do
                subs[s] = { id = sub.id, active = sub.active }
            end
            out[i] = { id = geo.id, active = geo.active, submeshes = subs }
        end
        return out
    end

    local data = {
        ensembleId       = api.ensembleId or 0,
        itemId           = api.itemId or 0,
        name             = api.name or "",
        isPublic         = api.isPublic or false,
        ownerGuid        = api.ownerGuid or 0,
        inventoryType    = api.inventoryType or 0,
        modelComponents  = {},
        textureComponents = {},
        characterGeosets = {},
    }

    for i, comp in ipairs(api.modelComponents or {}) do
        data.modelComponents[i] = {
            id             = comp.id,
            filedataid     = comp.filedataid,
            attachmentId   = comp.attachmentId or 0,
            geosets        = mapGeosets(comp.geosets),
        }
    end

    for i, comp in ipairs(api.textureComponents or {}) do
        data.textureComponents[i] = {
            id         = comp.id,
            filedataid = comp.filedataid,
            sectionId  = comp.sectionId,
            geosets    = mapGeosets(comp.geosets),
        }
    end

    data.characterGeosets = mapGeosets(api.characterGeosets)

    -- Derive icon + name from the bound item. The server does not return an
    -- icon field; the item is the authoritative source for existing
    -- ensembles. Falls back to api.name when the item is not yet cached.
    if data.itemId and data.itemId ~= 0 then
        if C_Item and C_Item.GetItemIconByID then
            local iconId = C_Item.GetItemIconByID(data.itemId)
            if iconId then data.icon = iconId end
        end
        local itemName = GetItemInfo(data.itemId)
        if itemName then data.name = itemName end
    end

    return data
end

-------------------------------------------------------------------------------
-- Pure: merge a character-geoset catalog (from GetCharacterGeosets) with the
-- active overrides stored on an ensemble's characterGeosets. Returns a new
-- list where each catalog entry's active/submesh states reflect the ensemble
-- overrides when present, otherwise the catalog default.
-------------------------------------------------------------------------------
---@param catalog table   output of Ensemble.GetCharacterGeosets()
---@param overrides table ensemble.characterGeosets (may be empty)
---@return table merged catalog with override states applied
function Ensemble.MergeCharacterGeosets(catalog, overrides)
    local overrideBy = {}
    for _, ov in ipairs(overrides or {}) do
        overrideBy[ov.id] = ov
    end

    local merged = {}
    for i, geo in ipairs(catalog or {}) do
        local ov = overrideBy[geo.id]
        local subs = {}
        for s, sub in ipairs(geo.submeshes or {}) do
            local ovSub
            if ov then
                for _, os in ipairs(ov.submeshes or {}) do
                    if os.id == sub.id then ovSub = os break end
                end
            end
            local subActive = sub.active
            if ovSub then subActive = ovSub.active end
            subs[s] = { id = sub.id, active = subActive, overridden = ovSub ~= nil }
        end
        local geoActive = geo.active
        if ov then geoActive = ov.active end
        merged[i] = {
            id         = geo.id,
            active     = geoActive,
            overridden = ov ~= nil,
            submeshes  = subs,
        }
    end
    return merged
end

-------------------------------------------------------------------------------
-- Create an unsaved ensemble object (scratch, ensembleId == 0).
-- Ensembles do not own a name/icon server-side; both are derived from the
-- bound item (see FromApi). For scratch ensembles (itemId == 0) the UI
-- EditBox / icon picker are the sole source of truth until the item is
-- forged on first Save.
-------------------------------------------------------------------------------
---@param name string
---@param inventoryType number
---@return EnsembleClass
function Ensemble:Create(name, inventoryType)
    local ensemble = CreateFromMixins(EnsembleMixin)
    ensemble.data = Ensemble.FromApi({
        ensembleId    = 0,
        itemId        = 0,
        name          = name or "",
        isPublic      = false,
        ownerGuid     = 0,
        inventoryType = inventoryType or 0,
        modelComponents   = {},
        textureComponents = {},
        characterGeosets  = {},
    })
    return ensemble
end

-------------------------------------------------------------------------------
-- Create an ensemble object from an existing data snapshot (SavedVariable or
-- import payload). Does not call C_Ensemble.
-------------------------------------------------------------------------------
---@param data EnsembleData
---@return EnsembleClass
function Ensemble:FromData(data)
    local ensemble = CreateFromMixins(EnsembleMixin)
    ensemble.data = data
    return ensemble
end

-------------------------------------------------------------------------------
-- Internal: call C_Ensemble, re-map result onto self.data.
-- Returns self unchanged if C_Ensemble is not available yet.
-------------------------------------------------------------------------------
local function applyResult(self, api)
    if api then
        self.data = Ensemble.FromApi(api)
    end
    return self
end

---@param itemDisplayInfoId number  ItemDisplayInfo db id
---@param attachPoint? number  -2 body item, >= 0 M2 attachment-point index; nil = omit (texture-only entries, server derives sections)
---@param modelIndex? number  0 or 1 (default 0)
---@return EnsembleClass
function EnsembleMixin:AddItem(itemDisplayInfoId, attachPoint, modelIndex)
    if not C_Ensemble or not C_Ensemble.AddItem then return self end
    local api
    if attachPoint == nil then
        api = C_Ensemble.AddItem(itemDisplayInfoId, self.data.ensembleId)
    else
        api = C_Ensemble.AddItem(itemDisplayInfoId, self.data.ensembleId, attachPoint, modelIndex or 0)
    end
    return applyResult(self, api)
end

---@param componentIndex number  1-based Lua index into model/texture components (converted to 0-based)
---@param isTexture boolean
---@return EnsembleClass
function EnsembleMixin:RemoveComponent(componentIndex, isTexture)
    if not C_Ensemble or not C_Ensemble.RemoveComponent then return self end
    local api = C_Ensemble.RemoveComponent(componentIndex - 1, self.data.ensembleId, isTexture or false)
    return applyResult(self, api)
end

---Put the texture components in a new order. They are painted in list order,
---a later one over an earlier one on the same body section, so the order is
---the layering.
---@param order number[]  the components' current 1-based Lua indices in the
---                       order wanted, each exactly once (converted to 0-based)
---@return EnsembleClass  unchanged when the DLL has no C_Ensemble.SetTextureOrder
function EnsembleMixin:SetTextureOrder(order)
    if not C_Ensemble or not C_Ensemble.SetTextureOrder then return self end
    local zeroBased = {}
    for i, index in ipairs(order) do
        zeroBased[i] = index - 1
    end
    local api = C_Ensemble.SetTextureOrder(zeroBased, self.data.ensembleId)
    return applyResult(self, api)
end

---@param componentIndex number  1-based Lua index into modelComponents (converted to 0-based)
---@param geosetIndex number  1-based Lua index (converted to 0-based)
---@return EnsembleClass
function EnsembleMixin:ToggleGeoset(componentIndex, geosetIndex)
    if not C_Ensemble or not C_Ensemble.ToggleGeoset then return self end
    local api = C_Ensemble.ToggleGeoset(self.data.ensembleId, componentIndex - 1, geosetIndex - 1)
    return applyResult(self, api)
end

---@param componentIndex number  1-based Lua index into modelComponents (converted to 0-based)
---@param geosetIndex number  1-based Lua index (converted to 0-based)
---@param submeshIndex number 1-based Lua index (converted to 0-based)
---@return EnsembleClass
function EnsembleMixin:ToggleSubmesh(componentIndex, geosetIndex, submeshIndex)
    if not C_Ensemble or not C_Ensemble.ToggleGeoset then return self end
    local api = C_Ensemble.ToggleGeoset(self.data.ensembleId, componentIndex - 1, geosetIndex - 1, submeshIndex - 1)
    return applyResult(self, api)
end

---Switch the particle effects of one model component on or off. The choice
---is part of the ensemble and is saved with it.
---@param componentIndex number  1-based Lua index into modelComponents (converted to 0-based)
---@param enabled boolean  false = the piece shows no particle effects
---@return EnsembleClass  unchanged when the DLL has no C_Ensemble.SetParticles
function EnsembleMixin:SetParticles(componentIndex, enabled)
    if not C_Ensemble or not C_Ensemble.SetParticles then return self end
    local api = C_Ensemble.SetParticles(componentIndex - 1, enabled and true or false, self.data.ensembleId)
    return applyResult(self, api)
end

---Switch the lights of one model component on or off: the light sources of
---the piece's own model, such as the glow around a wand. The choice is part
---of the ensemble and is saved with it.
---@param componentIndex number  1-based Lua index into modelComponents (converted to 0-based)
---@param enabled boolean  false = the piece's lights stay dark
---@return EnsembleClass  unchanged when the DLL has no C_Ensemble.SetLights
function EnsembleMixin:SetLights(componentIndex, enabled)
    if not C_Ensemble or not C_Ensemble.SetLights then return self end
    local api = C_Ensemble.SetLights(componentIndex - 1, enabled and true or false, self.data.ensembleId)
    return applyResult(self, api)
end

---@param geosetId number  geoset id (skinSectionId)
---@param actor? table  ModelSceneActor to seed from (preview); nil = live player
---@return EnsembleClass
function EnsembleMixin:ToggleCharacterGeoset(geosetId, actor)
    if not C_Ensemble or not C_Ensemble.ToggleCharacterGeoset then return self end
    local api = C_Ensemble.ToggleCharacterGeoset(self.data.ensembleId, geosetId, nil, actor)
    return applyResult(self, api)
end

---@param geosetId number  geoset id (skinSectionId)
---@param submeshId number submesh id (mesh array index)
---@param actor? table  ModelSceneActor to seed from (preview); nil = live player
---@return EnsembleClass
function EnsembleMixin:ToggleCharacterSubmesh(geosetId, submeshId, actor)
    if not C_Ensemble or not C_Ensemble.ToggleCharacterGeoset then return self end
    local api = C_Ensemble.ToggleCharacterGeoset(self.data.ensembleId, geosetId, submeshId, actor)
    return applyResult(self, api)
end

---Send one character geoset row back to what the character itself shows:
---drops the stored geoset (with its submesh rows), or only the submesh.
---@param geosetId number  geoset id (skinSectionId)
---@param submeshId? number  submesh id (mesh array index); nil = the whole geoset
---@return EnsembleClass  unchanged when the DLL has no C_Ensemble.ClearCharacterGeoset
function EnsembleMixin:ClearCharacterGeoset(geosetId, submeshId)
    if not C_Ensemble or not C_Ensemble.ClearCharacterGeoset then return self end
    local api = C_Ensemble.ClearCharacterGeoset(self.data.ensembleId, geosetId, submeshId)
    return applyResult(self, api)
end

---Whether this DLL can send a single character geoset row back (ClearCharacterGeoset).
---@return boolean
function Ensemble.CanClearCharacterGeoset()
    return C_Ensemble ~= nil and C_Ensemble.ClearCharacterGeoset ~= nil
end

---@param actor table  ModelSceneActor frame
function EnsembleMixin:EquipOnActor(actor)
    if not C_Ensemble or not C_Ensemble.EquipEnsembleOnActor then return end
    C_Ensemble.EquipEnsembleOnActor(self.data.ensembleId, actor)
end

-------------------------------------------------------------------------------
-- Save. C signature: C_Ensemble.Save([ensembleId], name, iconId, inventoryType)
--   ensembleId    — 0 / scratch creates a new ensemble; a cached id updates it.
--   name          — required string; on create the server forges the carrier
--                   item from name/iconId/inventoryType. On update the name
--                   is applied to the ensemble + carrier item (empty =
--                   "no change").
--   iconId        — carrier item icon (default 0). Applied to the carrier on
--                   create and update alike (0 = "no change" on update).
--   inventoryType — carrier item inventory type (default 0). Applied on
--                   create and update alike (0 = "no change" on update).
-- Result arrives asynchronously; the service wipes the scratch ensemble on
-- the save result.
-------------------------------------------------------------------------------
---@param name string  ensemble name
---@param iconId? number  carrier item icon fileID
---@param inventoryType? number  carrier item inventory type
function EnsembleMixin:Save(name, iconId, inventoryType)
    if not C_Ensemble or not C_Ensemble.Save then return end
    C_Ensemble.Save(self.data.ensembleId, name, iconId or 0, inventoryType or 0)
end

-------------------------------------------------------------------------------
-- Statics
-------------------------------------------------------------------------------

---@return EnsembleClass|nil  fresh scratch ensemble; nil when DLL absent
function Ensemble.NewEnsemble()
    if not C_Ensemble or not C_Ensemble.NewEnsemble then return nil end
    local api = C_Ensemble.NewEnsemble()
    if not api then return nil end
    return Ensemble:FromData(Ensemble.FromApi(api))
end

---@param itemEntry number  item entry, or an itemDisplayInfoId when isDisplayId
---@param isDisplayId boolean|nil  true: treat itemEntry as a display id directly
---@return table  {[itemDisplayInfoId] = validModelSlotCount}
function Ensemble.GetItemDisplayInfoIDs(itemEntry, isDisplayId)
    if not C_Ensemble or not C_Ensemble.GetItemDisplayInfoIDs then return {} end
    return C_Ensemble.GetItemDisplayInfoIDs(itemEntry, isDisplayId)
end

---@param ensembleId number
---@return EnsembleClass|nil  nil when not cached or stale (server fetch triggered)
function Ensemble.Query(ensembleId)
    if not C_Ensemble or not C_Ensemble.Query then return nil end
    local api = C_Ensemble.Query(ensembleId)
    if not api then return nil end
    return Ensemble:FromData(Ensemble.FromApi(api))
end

function Ensemble.RequestList()
    if not C_Ensemble or not C_Ensemble.RequestList then return end
    C_Ensemble.RequestList()
end

-------------------------------------------------------------------------------
-- Delete an ensemble server-side. Fire-and-forget like Save: the result
-- arrives asynchronously, so the caller refreshes the owned-ensemble list
-- afterwards to reconcile.
-------------------------------------------------------------------------------
---@param ensembleId number
function Ensemble.Delete(ensembleId)
    if not C_Ensemble or not C_Ensemble.Delete then return end
    C_Ensemble.Delete(ensembleId)
end

-------------------------------------------------------------------------------
-- Ask the server again for an ensemble's saved definition. When it arrives
-- it replaces the cached copy, which drops every change made since the last
-- save. IsReloading is true until then; Query returns the saved copy after.
-------------------------------------------------------------------------------
---@param ensembleId number
---@return boolean  false when there is nothing to fetch (a never-saved
---                 ensemble, an id that is not cached) or the DLL has no
---                 C_Ensemble.Reload
function Ensemble.Reload(ensembleId)
    if not C_Ensemble or not C_Ensemble.Reload then return false end
    return C_Ensemble.Reload(ensembleId) == true
end

---@param ensembleId number
---@return boolean  true while the definition Reload asked for has not arrived
function Ensemble.IsReloading(ensembleId)
    if not C_Ensemble or not C_Ensemble.IsReloading then return false end
    return C_Ensemble.IsReloading(ensembleId) == true
end

---@return number[]  array of owned ensemble ids
function Ensemble.GetListIds()
    if not C_Ensemble or not C_Ensemble.GetListIds then return {} end
    return C_Ensemble.GetListIds()
end

---@param actor? table  ModelSceneActor whose model the catalog describes
---                      (preview); nil = live player
---@return table  catalog of character-model geosets with current active state
function Ensemble.GetCharacterGeosets(actor)
    if not C_Ensemble or not C_Ensemble.GetCharacterGeoset then return {} end
    if actor then
        return C_Ensemble.GetCharacterGeoset(actor)
    end
    return C_Ensemble.GetCharacterGeoset()
end

---@param actor? table  ModelSceneActor whose model the labels describe
---                      (preview); nil = live player
---@return table|nil  names the character customization DB2s give each geoset
---                   of the model, read by the DLL:
---                   { geosets = { [geosetId] = label[] }, groups = { [geosetType] = label[] } },
---                   label = { option, choice, optionId, choiceId, geosetType, npcOnly };
---                   nil when the DLL has no C_Ensemble.GetCharacterGeosetLabels
function Ensemble.GetCharacterGeosetLabels(actor)
    if not C_Ensemble or not C_Ensemble.GetCharacterGeosetLabels then return nil end
    if actor then
        return C_Ensemble.GetCharacterGeosetLabels(actor)
    end
    return C_Ensemble.GetCharacterGeosetLabels()
end

-- What a DLL without C_Ensemble.GetMaxModelPieces stops at.
local MAX_MODEL_PIECES_OLD_DLL = 12

---@return number  how many model pieces one ensemble holds. AddItem adds no
---                further model past it and raises no error; textures are
---                not counted
function Ensemble.GetMaxModelPieces()
    local max = C_Ensemble and C_Ensemble.GetMaxModelPieces and C_Ensemble.GetMaxModelPieces()
    return type(max) == "number" and max or MAX_MODEL_PIECES_OLD_DLL
end

---@return boolean  true when the DLL can reorder texture components
---                 (C_Ensemble.SetTextureOrder)
function Ensemble.CanSetTextureOrder()
    return C_Ensemble ~= nil and C_Ensemble.SetTextureOrder ~= nil
end

---@return boolean  true when the DLL can fetch an ensemble's saved copy
---                 again (C_Ensemble.Reload)
function Ensemble.CanReload()
    return C_Ensemble ~= nil and C_Ensemble.Reload ~= nil and C_Ensemble.IsReloading ~= nil
end

---@return boolean  true when the DLL can switch a model component's particle
---                 effects (C_Ensemble.SetParticles)
function Ensemble.CanSetParticles()
    return C_Ensemble ~= nil and C_Ensemble.SetParticles ~= nil
end

---@return boolean  true when the DLL can say how many particle emitters a
---                 model file has (C_Ensemble.GetModelParticleEmitterCount)
function Ensemble.CanGetModelParticles()
    return C_Ensemble ~= nil and C_Ensemble.GetModelParticleEmitterCount ~= nil
end

---Whether the model of a model component has particle effects, which is what
---the piece's particle switch (SetParticles) turns on and off.
---@param component table  model component ({ filedataid, ... })
---@return boolean|nil  true = it has some, false = it has none, nil = not
---                     known: the DLL has not seen a loaded model of that
---                     file yet, or has no C_Ensemble.GetModelParticleEmitterCount
function Ensemble.ModelHasParticles(component)
    if not C_Ensemble or not C_Ensemble.GetModelParticleEmitterCount then return nil end
    if type(component) ~= "table" or not component.filedataid then return nil end
    local count = C_Ensemble.GetModelParticleEmitterCount(component.filedataid)
    if type(count) ~= "number" then return nil end
    return count > 0
end

---@return boolean  true when the DLL can switch a model component's lights
---                 (C_Ensemble.SetLights)
function Ensemble.CanSetLights()
    return C_Ensemble ~= nil and C_Ensemble.SetLights ~= nil
end

---@return boolean  true when the DLL can say how many lights a model file
---                 has (C_Ensemble.GetModelLightCount)
function Ensemble.CanGetModelLights()
    return C_Ensemble ~= nil and C_Ensemble.GetModelLightCount ~= nil
end

---Whether the model of a model component has lights, which is what the
---piece's light switch (SetLights) turns on and off.
---@param component table  model component ({ filedataid, ... })
---@return boolean|nil  true = it has some, false = it has none, nil = not
---                     known: the DLL has not seen a loaded model of that
---                     file yet, or has no C_Ensemble.GetModelLightCount
function Ensemble.ModelHasLights(component)
    if not C_Ensemble or not C_Ensemble.GetModelLightCount then return nil end
    if type(component) ~= "table" or not component.filedataid then return nil end
    local count = C_Ensemble.GetModelLightCount(component.filedataid)
    if type(count) ~= "number" then return nil end
    return count > 0
end

---@return boolean  true when the DLL guards the client's cursor icon code
---                 (C_Ensemble.IsCursorIconGuarded says so). Without the
---                 guard the client can crash when an item whose icon is
---                 not 32 or 64 pixels a side is put on the cursor, so an
---                 addon asks before it moves an item by itself
function Ensemble.IsCursorIconGuarded()
    return C_Ensemble ~= nil and C_Ensemble.IsCursorIconGuarded ~= nil and C_Ensemble.IsCursorIconGuarded() == true
end

---@return boolean  true when the DLL can name a texture component's file
---                 (C_Ensemble.GetTextureFileDataID)
function Ensemble.CanGetTextureFileID()
    return C_Ensemble ~= nil and C_Ensemble.GetTextureFileDataID ~= nil
end

---The texture file a texture component draws on a character, for showing a
---picture of the piece. A body section's component stores a material id, not
---a file; the DLL resolves it for the character's race, sex and class.
---@param component table  texture component ({ filedataid, sectionId, ... })
---@param actor? table  ModelSceneActor to resolve for (preview); nil = live player
---@return number|nil  texture file id; nil when none resolves or the DLL has
---                    no C_Ensemble.GetTextureFileDataID
function Ensemble.GetTextureFileID(component, actor)
    if not C_Ensemble or not C_Ensemble.GetTextureFileDataID then return nil end
    if type(component) ~= "table" or not component.filedataid or not component.sectionId then
        return nil
    end
    if actor then
        return C_Ensemble.GetTextureFileDataID(component.filedataid, component.sectionId, actor)
    end
    return C_Ensemble.GetTextureFileDataID(component.filedataid, component.sectionId)
end

EpsiLib.Classes.Ensemble = Ensemble
