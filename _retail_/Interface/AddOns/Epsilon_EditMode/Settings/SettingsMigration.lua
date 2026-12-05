local _, EditMode = ...

function EditMode.MigrateLayoutsSettings(db)
    if type(db) ~= "table" then return end
    local freshSnap = type(db.liteSnap) ~= "table"
    db.layouts = type(db.layouts) == "table" and db.layouts or {}
    local p = db.layouts
    -- The Dock 1 presentation was removed: the layouts are the only one.
    p.presentation = nil
    if p.barMode ~= "top" and p.barMode ~= "bottom" then p.barMode = "floating" end
    if p.hintStyle ~= "edge" and p.hintStyle ~= "compact" and p.hintStyle ~= "off" then p.hintStyle = "corner" end
    if p.hintSide ~= "top" then p.hintSide = "bottom" end
    if type(p.locked) ~= "boolean" then p.locked = true end
    if type(p.hotbarShown) ~= "boolean" then p.hotbarShown = true end
    if type(p.inactiveHover) ~= "boolean" then p.inactiveHover = false end
    if type(p.nudgeHints) ~= "boolean" then p.nudgeHints = true end
    p.positions = type(p.positions) == "table" and p.positions or {}
    -- Corner hints moved before they had a grow point saved their bottom-left corner and grew up
    -- from it. They keep that spot and keep growing from their bottom left, as they did then.
    local corner = p.positions.cornerHints
    if type(corner) == "table" and corner.point == nil and tonumber(corner.x) and tonumber(corner.y) then
        corner.point = "BOTTOMLEFT"
    end
    p.hotbar =type(p.hotbar) == "table" and p.hotbar or {}
    p.palettes = type(p.palettes) == "table" and p.palettes or {}
    p.paint = type(p.paint) == "table" and p.paint or {}
    p.schemaVersion = 1
    if freshSnap then
        local old=type(db.snap)=="table" and db.snap
        if old and next(old) then
            local step=(tonumber(old.grid) or 1)*(tonumber(old.mult) or 1)
            db.liteSnap={snapType=1,enabled=old.on==1,mode=old.move==2 and 2 or 3,
                step={step,step,step},rotationStep=tonumber(old.rot) or 15}
        -- Nothing saved: a Fixed grid. Its steps come out Static, 1 yard, as in a new profile.
        else db.liteSnap={snapType=1} end
    elseif next(db.liteSnap)==nil then db.liteSnap.snapType=1 end
    return p
end

function EditMode.MigrateLayoutsBindings(db)
    if type(db) ~= "table" or (tonumber(db.layoutsBindingSchema) or 0) >= 2 then return end
    local catalogueUpgrade = tonumber(db.layoutsBindingSchema) == 1
    db.bindings = type(db.bindings) == "table" and db.bindings or {}
    local bindings = db.bindings
    -- Preserve explicit unbinding of the former combined catalogue/lasso action.
    if bindings.catalogue == "" and bindings.lasso == nil then bindings.lasso = "" end
    local changes = {move={"1","SHIFT-1"},rotate={"2","SHIFT-2"},scale={"3","SHIFT-3"},
        grab={"SHIFT-1","2"},cleanup={"SHIFT-3","3"},selectToggle={nil,"1"},paint={nil,"4"},
        catalogue={"C","K"},lasso={nil,"C"},nearby={nil,"N"}}
    for n=1,10 do changes["hotbar"..n]={nil,"CTRL-"..(n%10)} end
    if catalogueUpgrade then changes = {catalogue={"C","K"},lasso={nil,"C"}} end
    local migrating,occupied = {},{}
    for id,keys in pairs(changes) do migrating[id]=bindings[id]==nil or bindings[id]==keys[1] end
    local definitions={}
    for _,d in ipairs(EditMode.bindingDefinitions or {}) do definitions[d.id]=d end
    local function keysFor(id,key)
        if key==nil or key=="" then return {} end
        if EditMode.BindingKeys and definitions[id] then return EditMode.BindingKeys(definitions[id],key) end
        return {key}
    end
    for id,key in pairs(bindings) do
        if not migrating[id] then for _,chord in ipairs(keysFor(id,key)) do occupied[chord]=true end end
    end
    for id,keys in pairs(changes) do
        if migrating[id] then
            local conflict=false
            for _,chord in ipairs(keysFor(id,keys[2])) do if occupied[chord] then conflict=true end end
            -- New defaults must not displace a custom action.
            bindings[id]=conflict and "" or keys[2]
        end
    end
    db.layoutsBindingSchema = 2
end

function EditMode.MigrateDockSettings(db)
    if type(db) ~= "table" then return end
    db.dock1 = type(db.dock1) == "table" and db.dock1 or {}
    local settings = db.dock1
    -- The editor's shared preferences keep this table's name.
    settings.schemaVersion = 5
    EditMode.MigrateLayoutsSettings(db)
    return settings
end
