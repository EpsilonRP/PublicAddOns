local _, Catalogue = ...
local Preview = {}
Catalogue.Cat.CompactPreviews = Preview
Preview.SIZE = 54
local MAX_LOADING, TIMEOUT = 2, 40

local function identity(value)
    if not value then return "" end
    return tostring(value.fileid or value.fileID or "")..":"..tostring(value.displayid or "")..":"..tostring(value.entry or "")..":"..tostring(value.recordIndex or "")
end

function Preview.Create(parent, resolver)
    local self={items={}}
    local function release(item)
        item.serial=(item.serial or 0)+1
        item.state=nil;item.profile=nil
        if item.material then item.material:Hide();item.material:SetTexture(nil) end
        if item.floor then item.floor:Hide() end
        local scene=item.scene
        if not scene or item.retiring then return end
        scene:Hide()
        local actor=scene.egActor
        actor:SetOnModelLoadedCallback(nil);actor:SetOnModelReadyCallback(nil);actor:SetOnModelErrorCallback(nil)
        actor:Hide()
        item.retiring=true
        -- Keep the scene parent and geometry fixed until native retirement completes.
        -- A quarantined actor never acknowledges, so it cannot be reused here.
        local ok,result=pcall(actor.ClearModel,actor,function() item.retiring=false end)
        if not ok or result==false then item.blocked=true end
    end
    local function fallback(item)
        -- Keep the framed slot empty while loading or unavailable, without an icon flash.
        item.fallback:Hide()
    end
    function self:Add(button,icon)
        local item={button=button,fallback=icon,key="",serial=0}
        fallback(item)
        self.items[#self.items+1]=item
        return item
    end
    function self:Set(item,value)
        local key=identity(value)
        if item.key~=key then
            release(item);item.key=key;item.model=nil;item.failed=nil
        end
        item.value=value and {fileid=tonumber(value.fileid or value.fileID),displayid=value.displayid,entry=value.entry,recordIndex=value.recordIndex} or nil
        fallback(item)
    end
    function self:Clear()
        self.ensured=nil
        for _,item in ipairs(self.items) do release(item);fallback(item) end
    end
    local function resolve(item,data,presentation)
        local model=item.model
        local generation=data.GetGeneration()
        if not model or model.generation~=generation then
            local index=resolver and resolver(item.value) or item.value.recordIndex
            model=index and {index=index,generation=generation} or nil
            item.model=model
        end
        if not model then return end
        local fileid,displayid=data.Get(model.index)
        if item.value.displayid and displayid~=item.value.displayid then return end
        if fileid~=item.value.fileid then return end
        local mode,texture,materialCategory,profile,blend,shape=presentation.GetPreviewPresentation(model.index)
        if mode=="icon" then return end
        local kind="texture"
        if mode=="model" then
            local m2,wmo=data.IsM2(model.index),data.IsWMO(model.index)
            if m2==wmo then return end
            kind=wmo and "wmo" or "m2"
        end
        -- Every input is re-read each tick; an unchanged result reuses its table and signature
        -- instead of allocating both again. A changed one is a new table, so a load still
        -- holds the result it started with.
        local resolved=item.resolved
        if not resolved or resolved.fileid~=fileid or resolved.kind~=kind or resolved.texture~=texture
            or resolved.materialCategory~=materialCategory or resolved.profile~=profile or resolved.blend~=blend
            or resolved.shape~=shape or resolved.generation~=generation or resolved.index~=model.index then
            resolved={fileid=fileid,kind=kind,texture=texture,materialCategory=materialCategory,profile=profile,blend=blend,shape=shape,generation=generation,index=model.index}
            resolved.signature=table.concat({resolved.fileid,resolved.kind,resolved.generation,resolved.index,resolved.texture or "",resolved.texture and resolved.sub or "",blend or "",shape and tostring(shape) or ""},":")
            item.resolved=resolved
        end
        return resolved
    end
    local function showMaterial(item,model)
        if not item.material then
            item.material=item.button:CreateTexture(nil,"ARTWORK")
        end
        -- Fill the existing icon interior without covering its gold frame; a projector's
        -- shape may crop and narrow that.
        item.material:ClearAllPoints()
        item.material:SetPoint("TOPLEFT",item.button,"TOPLEFT",3,-3)
        item.material:SetPoint("BOTTOMRIGHT",item.button,"BOTTOMRIGHT",-3,3)
        item.material:SetTexture(model.texture)
        item.material:SetTexCoord(0,1,0,1)
        local cell=Catalogue.Cat.Cell
        if model.shape and cell and cell.ApplyProjectorShape then
            local width=item.button.GetWidth and item.button:GetWidth() or 0
            if not (width>6) then width=Preview.SIZE end
            cell.ApplyProjectorShape(item.material,model.shape,item.button,width-6)
        end
        -- Additive decals show their colour on a black floor filling the slot, as in the Catalogue.
        if model.materialCategory=="projector" and model.blend=="DISABLE" then
            if not item.floor then
                item.floor=item.button:CreateTexture(nil,"ARTWORK",nil,-1)
                item.floor:SetColorTexture(0,0,0,1)
                item.floor:SetPoint("TOPLEFT",item.button,"TOPLEFT",3,-3)
                item.floor:SetPoint("BOTTOMRIGHT",item.button,"BOTTOMRIGHT",-3,3)
            end
            item.floor:Show()
        elseif item.floor then item.floor:Hide() end
        item.material:SetBlendMode(model.blend or (model.materialCategory=="plane" and "BLEND" or "DISABLE"))
        item.material:SetVertexColor(1,1,1,1)
        item.material:Show();item.state="ready";fallback(item)
    end
    local function frame(item,model,presentation)
        local ok,profile=pcall(presentation.FramePreview,item.scene.egActor,model.index)
        if ok then item.profile=profile end
        return ok
    end
    local function framingChanged(item,model)
        if item.profile~=model.profile then return true end
        if model.kind=="wmo" then
            local ok,scale=pcall(Catalogue.Cat.WmoScene.GetCameraScale,item.scene)
            return not ok or scale~=item.scene.egWmoCameraScale
        end
        return false
    end
    local function load(item,model,sdk,presentation)
        local ok=pcall(function()
            local scene=item.scene
            if not scene then
                scene=CreateFrame("ModelScene",nil,item.button,"ModelSceneMixinTemplate")
                item.scene=scene
                -- One square projection fits both the 54px hotbar slot and cursor pickup.
                -- Keep the catalogue-sized projection for the framing margin.
                scene:SetSize(80,80);scene:SetScale(.6);scene:SetPoint("CENTER",item.button,"CENTER",0,0)
                scene:EnableMouse(false);scene:EnableMouseWheel(false)
                scene:SetFrameLevel(item.button:GetFrameLevel()+1)
                scene:SetCameraNearClip(.01);scene:SetCameraFarClip(10000)
                scene.egCamera=scene:CreateCameraFromScene(114)
                scene.egActor=sdk.CreateActor(scene,nil,"ModelSceneActorTemplate")
                scene.egActor.egScene=scene
            end
            local actor=scene.egActor
            item.serial=item.serial+1
            local serial=item.serial
            local function current() return item.serial==serial and item.value and not item.retiring end
            local function fail()
                if not current() then return end
                item.failed=item.signature;release(item);fallback(item)
            end
            item.state="loading";item.started=GetTime()
            scene:SetAlpha(.001);scene:Show()
            actor:SetOnModelLoadedCallback(function()
                if not current() then return end
                -- Models hidden in Stand show in their listed animation, as in the catalogue.
                local animations=Catalogue.Cat and Catalogue.Cat.Animations
                if animations and model.kind~="wmo" then pcall(animations.Apply,actor,model.fileid) end
                if not frame(item,model,presentation) then fail() end
            end)
            actor:SetOnModelReadyCallback(function()
                if not current() then return end
                item.state="ready";scene:SetAlpha(1);fallback(item)
            end)
            local proved
            actor:SetOnModelErrorCallback(function(owner,reason)
                if not current() then return end
                -- A WMO root the runtime has not read yet, such as one the object list gives a
                -- friendly name: have it read the file and load once more if it is a root.
                local scenes=Catalogue.Cat.WmoScene
                local status=owner and owner.GetStatus and owner:GetStatus()
                if model.kind=="wmo" and not proved and scenes and scenes.ProveRefusedRoot
                    and not (status and status.retirementBlocked) then
                    proved=scenes.ProveRefusedRoot(model.fileid,reason,function()
                        if current() and not actor:SetModelByFileID(model.fileid,{modelType=model.kind}) then fail() end
                    end,fail)
                    if proved then return end
                end
                fail()
            end)
            actor:SetAlpha(1);actor:SetScale(1);actor:SetUseCenterForOrigin(true,true,true);actor:Show()
            if not actor:SetModelByFileID(model.fileid,{modelType=model.kind}) then fail() end
        end)
        if not ok then
            item.failed=item.signature
            if item.scene and item.scene.egActor then release(item)
            elseif item.scene then item.scene:Hide();item.blocked=true end
            fallback(item)
        end
    end
    function self:Tick()
        if not parent:IsVisible() then return end
        local cat=Catalogue.Cat
        local data,presentation,sdk=cat and cat.Data,cat and cat.Cell,_G.EpsilonLib and _G.EpsilonLib.ModelScene
        if data and data.IsReady and not data.IsReady() and self.ensured~=data then
            for _,item in ipairs(self.items) do
                if item.value then
                    self.ensured=data
                    if data.EnsureBuilt then data.EnsureBuilt() end
                    break
                end
            end
        end
        local available=data and data.IsReady and data.IsReady() and presentation
            and presentation.GetPreviewPresentation and presentation.FramePreview
        local loading,bound=0,false
        for _,item in ipairs(self.items) do
            if item.state=="loading" and GetTime()-item.started>TIMEOUT then
                item.failed=item.signature;release(item);fallback(item)
            end
            if item.state=="loading" or item.retiring then loading=loading+1 end
            if item.value or item.signature then bound=true end
        end
        -- Empty slots with nothing left to release have no work.
        if not bound then return end
        local started=0
        for _,item in ipairs(self.items) do
            local model=available and item.value and item.value.fileid and resolve(item,data,presentation)
            if model and model.kind~="texture" and not (sdk and type(sdk.CreateActor)=="function") then model=nil end
            local signature=model and model.signature or nil
            if item.signature~=signature then
                release(item);item.signature=signature;item.failed=nil;fallback(item)
            end
            if model and model.kind=="texture" then
                if not item.state then showMaterial(item,model) end
            elseif model and item.state=="ready" and framingChanged(item,model) then
                -- Reclassification changes the camera, not the streamed asset.
                if not frame(item,model,presentation) then
                    item.failed=signature;release(item);fallback(item)
                end
            elseif model and not item.state and not item.retiring and not item.blocked and item.failed~=signature
                and loading<MAX_LOADING and started<MAX_LOADING then
                load(item,model,sdk,presentation);started=started+1
                if item.state=="loading" then loading=loading+1 end
            end
        end
    end
    local elapsed=0
    parent:HookScript("OnUpdate",function(_,dt)
        elapsed=elapsed+dt
        if elapsed<.1 then return end
        elapsed=0;self:Tick()
    end)
    parent:HookScript("OnHide",function() self:Clear() end)
    return self
end
