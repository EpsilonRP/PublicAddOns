local _, E = ...
-- One boundary for abandoning editor input. Server replies retain their owners.
local I = {epoch=0}
E.InteractionLifecycle = I
local handlers, names = {}, {}
local tracked=setmetatable({}, {__mode="k"})
function I.Untrack(operation) tracked[operation]=nil end
function I.Track(operation,generation)
    if I.interrupting and not operation.goesThrough then I.CancelOperation(operation,"Interaction interrupted.");return false end
    tracked[operation]=generation or (E.Session and E.Session.foreground) or 0
    return true
end
function I.Register(name, stop)
    assert(type(name)=="string" and type(stop)=="function")
    assert(not names[name], "Duplicate interaction cleanup: "..name)
    names[name]=true
    handlers[#handlers+1]={name=name,stop=stop}
end
function I.Token() return I.epoch end
function I.Current(token) return token==I.epoch and not I.interrupting end

-- A command already sent may be one step of a transform. Keep that operation's
-- reconciliation intact. A read before a mutation can safely stop its unsent tail.
function I.CancelOperation(operation, reason)
    if not operation or operation.finished then return true end
    if operation.cancelInteraction then return operation.cancelInteraction(reason) end
    if operation.objectService then
        if operation.dispatched or operation.request then return false end
        if E.ObjectEditing then return E.ObjectEditing.Cancel(operation) end
        operation.cancelled=true
        return true
    end
    local command=operation.command or ""
    local read=command:match("^gobject select ") or command:match("^gobject info ")
    local mutated=operation.mutationStarted
    if mutated==nil then mutated=(operation.step or 1)>1 end
    if operation.sentAt and (not read or mutated) then return false end
    local owner=operation.owner or E.Transactions
    if owner and owner.Cancel then return owner:Cancel(operation,reason) end
    operation.cancelled=true
    return true
end
function I.Interrupt(reason, cutoff)
    if I.interrupting then return false end
    I.epoch=I.epoch+1
    I.interrupting=true
    local errors={}
    for _,handler in ipairs(handlers) do
        local ok,why=pcall(handler.stop,reason or "Selection cleared.",cutoff)
        if not ok then errors[#errors+1]=handler.name..": "..tostring(why) end
    end
    I.interrupting=false
    -- Finish every owner's cleanup before surfacing a faulty extension.
    for _,why in ipairs(errors) do
        if geterrorhandler then pcall(geterrorhandler(),why) end
    end
    return #errors==0
end
local function call(owner,method,...)
    if owner and type(owner[method])=="function" then return owner[method](...) end
end
I.Register("held inputs",function()
    if E.ReleaseLiteNudges then E.ReleaseLiteNudges(true) end
    call(E.DockNudge,"Cancel")
    if E.LiteActions then E.LiteActions.queue={} end
end)
I.Register("modal previews",function()
    call(E.Hotbar,"CancelSample")
    call(E.TintEyedropper,"Cancel")
    call(E.LayoutsRuntime,"CancelPivot")
    call(E.PaintBehavior,"Arm",false)
    if E.HideTintPanel then E.HideTintPanel() end
end)
I.Register("selection requests",function(reason)
    call(E.GroupEditing,"Interrupt",reason)
    call(E.MultiSelection,"Interrupt",reason)
    if E.CancelClipboardPaste then E.CancelClipboardPaste(false) end
end)
I.Register("placements",function(reason)
    local catalogue=_G.EpsilonGameobjectCatalogue
    local spawn=catalogue and catalogue.Cat and catalogue.Cat.Spawn
    call(spawn,"InterruptPlacement",reason)
    call(E.SpawnWithGrab,"Interrupt",reason)
end)
I.Register("appearance",function(reason)
    call(E.DockAppearance,"Interrupt",reason)
    local tint=E.CustomizeController
    if tint then
        tint.pendingApply=nil
        if tint.activeApply then I.CancelOperation(tint.activeApply.operation,reason) end
    end
end)
I.Register("queued operations",function(reason,cutoff)
    local operations,errors={},{}
    -- A released edit that goes through (Session:GoesThrough) is not abandoned with the selection.
    for operation,generation in pairs(tracked) do
        if (not cutoff or generation<=cutoff) and not operation.goesThrough then operations[#operations+1]=operation end
    end
    for _,operation in ipairs(operations) do
        local ok,why=pcall(I.CancelOperation,operation,reason)
        if operation.finished then I.Untrack(operation) end
        if not ok then errors[#errors+1]=tostring(why) end
    end
    if #errors>0 then error(table.concat(errors,"; ")) end
end)
I.Register("session",function(reason,cutoff)
    if E.Session and E.Session.Interrupt then E.Session:Interrupt(reason,cutoff) end
end)
