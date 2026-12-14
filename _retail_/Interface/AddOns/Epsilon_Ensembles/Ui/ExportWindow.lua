-- ===========================================================================
--  Ui/ExportWindow.lua — import / export popups
--
--  SpellCreator-style: no custom window. A Blizzard StaticPopup carries a
--  shared inserted frame with an InputScrollFrameTemplate edit box. Export
--  focuses + highlights the payload so CTRL+C copies directly; Import reads
--  the pasted payload and rebuilds the ensemble on the server scratch.
-- ===========================================================================

local _, EpsilonEnsembles = ...

local Ensemble = EpsilonLib.Classes.Ensemble
local Api      = EpsilonEnsembles.Api.EnsembleApi
local Data     = EpsilonEnsembles.Core.Data

-- Geosets arrive ASYNC after AddItem; poll the scratch until they are served.
local GEOSET_POLL_INTERVAL = 0.25
local GEOSET_POLL_TIMEOUT  = 5

local function isOn(flag) return flag and true or false end

-- True when a piece's particle effects can be switched (C_Ensemble.SetParticles).
-- An older EpsilonLib has neither this check nor the method it guards.
local function particleSwitchAvailable()
    return Ensemble.CanSetParticles ~= nil and Ensemble.CanSetParticles()
end

-- True when a piece's lights can be switched (C_Ensemble.SetLights), the same way.
local function lightSwitchAvailable()
    return Ensemble.CanSetLights ~= nil and Ensemble.CanSetLights()
end

-- ===========================================================================
--  Shared inserted frame (reparented into whichever popup is shown)
-- ===========================================================================

local menuFrame = CreateFrame("Frame")
menuFrame:SetSize(350, 120)
menuFrame.ScrollFrame = CreateFrame("ScrollFrame", nil, menuFrame, "InputScrollFrameTemplate")
menuFrame.ScrollFrame.CharCount:Hide()
menuFrame.ScrollFrame:SetSize(350, 100)
menuFrame.ScrollFrame:SetPoint("CENTER")
menuFrame.ScrollFrame.EditBox:SetWidth(menuFrame.ScrollFrame:GetWidth() - 18)

-- Template default (GameFontHighlightSmall) renders washed out on the
-- Epsilon client; use the proven GossipEditor font instead.
menuFrame.ScrollFrame.EditBox:SetFontObject(SystemFont_Med2)
menuFrame.ScrollFrame.EditBox:SetTextColor(1, 1, 1)

-- ESC in the edit box: EditBox -> ScrollFrame -> menuFrame -> popup.
menuFrame.ScrollFrame.EditBox:SetScript("OnEscapePressed", function(self)
    self:GetParent():GetParent():GetParent():Hide()
end)
menuFrame:Hide()

StaticPopupDialogs["EPSILONENSEMBLES_EXPORT_MENU"] = {
    text = "Ensemble Export: %s",
    subText = "CTRL+C to Copy",
    closeButton = true,
    enterClicksFirstButton = true,
    button1 = DONE,
    hideOnEscape = true,
    whileDead = true,
}

StaticPopupDialogs["EPSILONENSEMBLES_IMPORT_MENU"] = {
    text = "Ensemble Import",
    subText = "CTRL+V to Paste",
    closeButton = true,
    button1 = "Import",
    OnButton1 = function(self)
        EpsilonEnsembles.Ui.ImportExport.RunImport(self.insertedFrame.ScrollFrame.EditBox:GetText())
    end,
    hideOnEscape = true,
    whileDead = true,
}

-- ===========================================================================
--  Public surface: EpsilonEnsembles.Ui.ImportExport
-- ===========================================================================

local ImportExport = {}

function ImportExport.ShowExport(name, payload)
    local dialog = StaticPopup_Show("EPSILONENSEMBLES_EXPORT_MENU", name, nil, nil, menuFrame)
    if not dialog then return end
    local editBox = dialog.insertedFrame.ScrollFrame.EditBox
    editBox:SetText(payload)
    editBox:SetFocus()
    editBox:HighlightText()
end

function ImportExport.ShowImport()
    local dialog = StaticPopup_Show("EPSILONENSEMBLES_IMPORT_MENU", nil, nil, nil, menuFrame)
    if not dialog then return end
    local editBox = dialog.insertedFrame.ScrollFrame.EditBox
    editBox:SetText("")
    editBox:SetFocus()
end

--- Import a payload string back into the editor (moved from the old import
--- window mixin). Rebuilds the server scratch ensemble, puts its textures
--- back into the exported order (the layering), restores the exported
--- geoset/submesh toggle states (model components + character geosets) and
--- each model piece's particle and light switches, then opens the create
--- window on the fresh state.
function ImportExport.RunImport(payload)
    local data, err = Api.Import(payload)
    if not data then
        print("|cffff0000Import failed:|r " .. tostring(err))
        return
    end

    -- Create-new semantics: reset ids so save creates a fresh ensemble.
    data.ensembleId = 0
    data.itemId = 0

    -- Wipe the server scratch ensemble, then re-add the imported components
    -- one by one so the scratch matches the payload.
    Ensemble.NewEnsemble()
    local ens = Ensemble:FromData(data)

    -- Model components: group by display id; each component keeps its own
    -- attachmentId and takes the display's next model slot (shoulder pairs
    -- restore as 5/6). A display can leave slot 0 empty and keep its model
    -- in slot 1 (the Oribos collars), so an empty slot is skipped
    -- (Api.AddModelPiece). The scratch was just wiped, so it starts with no
    -- pieces; ens.data still holds the payload until the first AddItem.
    local groups = {}
    local groupOrder = {}
    for _, comp in ipairs(data.modelComponents or {}) do
        local g = groups[comp.id]
        if not g then
            g = {}
            groups[comp.id] = g
            groupOrder[#groupOrder + 1] = comp.id
        end
        g[#g + 1] = comp
    end
    local pieces = 0
    for _, id in ipairs(groupOrder) do
        local nextSlot = 0
        for _, comp in ipairs(groups[id]) do
            local used
            used, pieces = Api.AddModelPiece(ens, id, comp.attachmentId, nextSlot, pieces)
            nextSlot = (used or nextSlot) + 1
        end
    end
    -- Pieces past the limit are not added; finishImport tells the player.
    -- The first AddItem has put the scratch's state into ens.
    local wantedPieces = #(data.modelComponents or {})
    local pieceLimit = pieces < wantedPieces and Api.GetReachedPieceLimit(ens)

    -- Texture-only components: display ids that never appeared as model
    -- components (model AddItem already re-adds shared textures). No
    -- attachPoint — the server derives the body sections itself.
    local seenTextureId = {}
    for _, comp in ipairs(data.textureComponents or {}) do
        if not groups[comp.id] and not seenTextureId[comp.id] then
            seenTextureId[comp.id] = true
            ens:AddItem(comp.id)
        end
    end

    -- Texture order. The loops above list the textures of the looks with
    -- models first, whatever order the payload holds them in, and that
    -- order is the paint order: which item is worn over which. So the
    -- rebuilt textures are put back into the payload's order, with one call
    -- and only when they are in another one. This is the stored order; how
    -- the editor lists the groups is its own matter. The textures are all
    -- there once AddItem has returned, so this is done here, once, before
    -- the wait for the geosets below; it moves no model component, which
    -- is what the geoset, submesh and particle restore address. Needs
    -- C_Ensemble.SetTextureOrder (an older EpsilonLib has neither the check
    -- nor the method); without it the order stays as the loops left it.
    if Ensemble.CanSetTextureOrder ~= nil and Ensemble.CanSetTextureOrder() then
        local rebuilt = Ensemble.Query(0)
        local order = rebuilt and Data.TextureOrderLikeSaved(rebuilt.data.textureComponents, data.textureComponents)
        if order then
            ens:SetTextureOrder(order)
        end
    end

    -- Geoset / submesh restore. AddItem resets geosets to the M2 defaults
    -- and the fresh lists arrive ASYNC, so poll the scratch until they are
    -- served, then re-apply every state that differs from the payload:
    --   * model components — matched onto the fresh scratch array by
    --     filedataid and addressed by componentIndex, so every component
    --     restores individually (shoulder pairs included); texture
    --     components are not addressable;
    --   * characterGeosets — overrides on the player's base skin; ids absent
    --     from the live catalog (different race/skin) are skipped.
    -- A model component's geosets list can also hold its particle and light
    -- switches (Data.PARTICLES_GEOSET_ID, Data.LIGHTS_GEOSET_ID). They are no
    -- geosets: they are never counted or matched as one below, and their
    -- states are put back on their own.
    local expectedFdids = {} -- payload components with geosets gate the poll
    do
        local seen = {}
        for _, comp in ipairs(data.modelComponents or {}) do
            if not seen[comp.filedataid] then
                seen[comp.filedataid] = true
                -- A piece that carries switches alone has no geoset
                -- states to wait for.
                if Data.CountComponentGeosets(comp) > 0 then
                    expectedFdids[#expectedFdids + 1] = comp.filedataid
                end
            end
        end
    end

    local function firstByFiledataid(modelComponents)
        local byFdid = {}
        for _, comp in ipairs(modelComponents or {}) do
            if not byFdid[comp.filedataid] then byFdid[comp.filedataid] = comp end
        end
        return byFdid
    end

    local function geosetsServed(state)
        local byFdid = firstByFiledataid(state.modelComponents)
        for _, fdid in ipairs(expectedFdids) do
            local comp = byFdid[fdid]
            -- Served means its geosets are there; a list that holds
            -- switches alone is still waiting for them.
            if not comp or Data.CountComponentGeosets(comp) == 0 then
                return false
            end
        end
        return true
    end

    local function restoreComponentGeosets(state)
        -- Payload components are matched onto the fresh scratch array by
        -- filedataid (AddItem dedups by filedataid, so duplicates restore
        -- once). Toggles address the fresh component by its 1-based array
        -- index; the Ensemble wrapper converts to the API's 0-based index.
        local freshIndexByFdid = {}
        for i, comp in ipairs(state.modelComponents or {}) do
            if not freshIndexByFdid[comp.filedataid] then
                freshIndexByFdid[comp.filedataid] = i
            end
        end
        local handled = {} -- one restore per filedataid
        for _, imported in ipairs(data.modelComponents or {}) do
            if not handled[imported.filedataid] then
                handled[imported.filedataid] = true
                local freshIndex = freshIndexByFdid[imported.filedataid]
                local fresh = freshIndex and state.modelComponents[freshIndex]
                if fresh and fresh.geosets and imported.geosets then
                    -- Geosets pair off in list order, the switches left
                    -- out on both sides (they can sit anywhere in an
                    -- imported list). gi is the geoset's own position in
                    -- the fresh list, which is what the toggles take.
                    for _, pair in ipairs(Data.PairComponentGeosets(fresh, imported)) do
                        local gi, freshGeo, importedGeo = pair.index, pair.geoset, pair.saved
                        if isOn(freshGeo.active) ~= isOn(importedGeo.active) then
                            ens:ToggleGeoset(freshIndex, gi)
                        end
                        local importedSubs = importedGeo.submeshes
                        for si, freshSub in ipairs(freshGeo.submeshes or {}) do
                            local importedSub = importedSubs and importedSubs[si]
                            if importedSub and isOn(freshSub.active) ~= isOn(importedSub.active) then
                                ens:ToggleSubmesh(freshIndex, gi, si)
                            end
                        end
                    end
                end
                -- The particle switch, like the geosets: set only where the
                -- fresh piece differs from the payload. A fresh piece has
                -- its effects on, so this is a call for a piece imported
                -- with them off and none otherwise. It does not need the
                -- piece's geosets to have arrived.
                if fresh and particleSwitchAvailable() then
                    local wanted = Data.ComponentParticlesEnabled(imported)
                    if wanted ~= Data.ComponentParticlesEnabled(fresh) then
                        ens:SetParticles(freshIndex, wanted)
                    end
                end
                -- The light switch, the same way.
                if fresh and lightSwitchAvailable() then
                    local wanted = Data.ComponentLightsEnabled(imported)
                    if wanted ~= Data.ComponentLightsEnabled(fresh) then
                        ens:SetLights(freshIndex, wanted)
                    end
                end
            end
        end
    end

    local function restoreCharacterGeosets()
        local catalog = Ensemble.GetCharacterGeosets(EpsilonEnsembles:GetPreviewActor())
        if not catalog or #catalog == 0 then return end
        local catById = {}
        for _, geo in ipairs(catalog) do catById[geo.id] = geo end
        for _, override in ipairs(data.characterGeosets or {}) do
            local cat = catById[override.id]
            if cat then
                if isOn(cat.active) ~= isOn(override.active) then
                    ens:ToggleCharacterGeoset(override.id, EpsilonEnsembles:GetPreviewActor())
                end
                local catSubById = {}
                for _, sub in ipairs(cat.submeshes or {}) do catSubById[sub.id] = sub end
                for _, overrideSub in ipairs(override.submeshes or {}) do
                    local catSub = catSubById[overrideSub.id]
                    if catSub and isOn(catSub.active) ~= isOn(overrideSub.active) then
                        ens:ToggleCharacterSubmesh(override.id, overrideSub.id, EpsilonEnsembles:GetPreviewActor())
                    end
                end
            end
        end
    end

    local function finishImport(state)
        restoreComponentGeosets(state)
        restoreCharacterGeosets()

        -- Pull the fresh scratch state and open the editor on it, the way
        -- New Ensemble does (InitCreateWindow re-equips the preview on a
        -- fresh dressing room).
        local fresh = Ensemble.Query(0) or ens
        EpsilonEnsembles:OpenImportedEnsemble(fresh)

        -- The status line fades after a few seconds, so chat has it as well.
        if pieceLimit then
            local leftOut = ("%d of %d pieces were left out."):format(wantedPieces - pieces, wantedPieces)
            EpsilonEnsembles:ShowEditorStatus("Ensemble full: " .. leftOut)
            print(("|cffff8800EpsilonEnsembles:|r An ensemble holds %d model pieces, so %s"):format(pieceLimit, leftOut))
        end
    end

    local deadline = GetTime() + GEOSET_POLL_TIMEOUT
    local function pollGeosets()
        local queried = Ensemble.Query(0)
        local state = queried and queried.data or ens.data
        if geosetsServed(state) then
            finishImport(state)
        elseif GetTime() >= deadline then
            print("|cffff8800EpsilonEnsembles:|r geosets not ready, restored toggles may be incomplete")
            finishImport(state)
        else
            C_Timer.After(GEOSET_POLL_INTERVAL, pollGeosets)
        end
    end
    pollGeosets()
end

EpsilonEnsembles.Ui = EpsilonEnsembles.Ui or {}
EpsilonEnsembles.Ui.ImportExport = ImportExport
