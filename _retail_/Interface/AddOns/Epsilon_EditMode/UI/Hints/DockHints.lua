local _, EditMode = ...
-- The key and mouse hints for the current state. HintStyles.lua draws them.
local Hints = {}
EditMode.DockHints = Hints
local function key(value) return {key=value} end
local function word(value) return {word=value} end
local left, right, wheel = {mouse="left"}, {mouse="right"}, {mouse="wheel"}
local plus = word("+")

function Hints.Items(state,rowLimit)
    local items = {}
    local count = math.max(state.target and 1 or 0, state.multiCount or 0)
    local context = count>1 and (count.." SELECTED") or count==1 and "SELECTED" or "NOTHING SELECTED"
    local function add(parts,label,binding) items[#items+1]={parts=parts,label=label,binding=binding} end
    local function bound(value,id,label,tail,hold)
        if not value or value=="" then return end
        local parts=hold and {word("Hold"),key(value)} or {key(value)}
        for _,pt in ipairs(tail or {}) do parts[#parts+1]=pt end
        add(parts,label,id)
    end
    local function binding(id,label,tail,hold) bound(EditMode.DockState.Key(id),id,label,tail,hold) end
    local function modifier(id,label,tail,hold)
        bound(EditMode.FormatBindingKey(EditMode.GetModifierBinding(id)),id,label,tail,hold)
    end
    local function snap()
        modifier("tempSnap",state.snap and state.snap.enabled and "Snap off" or "Snap on",nil,true)
    end
    -- The runtime turns T off for a saved group, and V outside the Move tool, so neither is offered there.
    local group=state.target and state.target.isGroup
    local function vertex()
        local ready=not group or ((EPSILON_EDIT_MODE_GROUPVERTEXGEN or 0)>0 and EPSILON_EDIT_MODE_GROUPVERTEXGEN==state.target.generation)
        if ready and EPSILON_EDIT_MODE_VSNAP==1 then binding("vertexSnap","Vertex snap",nil,true) end
    end
    if state.placing or state.carrying then
        context=state.placing and "PLACING" or "CARRYING"
        add({left},"Place");modifier("duplicate","Place a copy",{plus,left})
        add({wheel},"Turn");modifier("grabScale","Scale",{plus,wheel})
        if state.world then binding("targetAlign","Copy alignment",{word("then"),left}) end
        if EPSILON_EDIT_MODE_GRABVSNAP==1 and not group then vertex() end
        -- Narrow layouts keep the placement gestures and reserve the last row for Cancel.
        if not rowLimit or #items<rowLimit-1 then snap() end
        -- Delete removes the carried object. A placement has no object yet: Cancel drops it.
        if state.carrying and (not rowLimit or #items<rowLimit-1) then binding("delete","Delete") end
        add({right,word("or"),key("Esc")},"Cancel")
    elseif state.tool=="cleanup" then
        context="CLEAN UP"
        add({left},"Delete an object");binding("undo","Undo");add({key("Esc")},"Done")
    elseif state.tool=="grab" then
        context="GRAB"
        add({left},"Pick up an object");add({key("Esc")},"Stop grabbing")
    elseif state.world and EPSILON_EDIT_MODE_DRAGGING==1 then
        context="DRAGGING"
        if state.tool=="move" then modifier("grabScale","Scale",{plus,wheel});vertex() end
        snap()
    elseif count>0 then
        if state.world then
            if count==1 and not group then
                binding("targetAlign",state.tool=="move" and "Snap to its grid" or state.tool=="scale" and "Copy scale"
                    or "Copy rotation",{word("then"),left})
            end
            if state.tool=="move" then vertex()
            elseif count==1 and EPSILON_EDIT_MODE_VPIVOT==1 and not group then
                binding("vertexSnap","Pivot on a corner",{plus,left})
            end
            if state.tool=="move" or state.tool=="rotate" then
                modifier("duplicate","Copy",{word("+ drag")})
            end
        else
            binding("move","Move");binding("rotate","Rotate");binding("scale","Scale")
        end
        binding("delete","Delete");snap();add({key("Esc")},"Cancel")
    else
        if state.world then
            add({left},"Select")
            -- Additive click selection is a fixed native Shift gesture, independent
            -- of the configurable duplicate/repeat-placement modifier.
            add({key("Shift"),plus,left},"Add or remove")
            binding("boxSelect","Box select",{word("+ drag")},true)
            binding("origins",EPSILON_EDIT_MODE_ORIGINSELECT==1 and "Hide origin markers" or "Show origin markers")
        else
            binding("select","Nearest");binding("group","Nearest group")
            if #items==0 then add({word("Find")},"Select a nearby object") end
        end
        if EditMode.Clipboard and EditMode.Clipboard.source then binding("paste","Paste") end
    end
    return items,context
end
