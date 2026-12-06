local _, E = ...
local Runtime={}
E.LayoutsRuntime=Runtime
local P="EPSILON_EDIT_MODE_"
local COMBAT="Edit Mode is unavailable in combat."
-- A numeric value enables the native pivot bridge, including the default Origin.
-- Preserve a pivot already published by the runtime when this module is loaded. The removed
-- Custom pivot (4), or any other unknown value, starts again at Origin.
local function knownPivot(mode) return mode==0 or mode==1 or mode==2 or mode==3 end
_G[P.."LITEPIVOTPOINT"]=tonumber(_G[P.."LITEPIVOTPOINT"]) or 0
if not knownPivot(_G[P.."LITEPIVOTPOINT"]) then _G[P.."LITEPIVOTPOINT"]=0 end
function Runtime.Has(flag)
    return math.floor((tonumber(_G[P.."LAYOUTCAPS"]) or 0)/flag)%2==1
end
function Runtime.Behavior()
    if _G[P.."CLICKNONE"]==1 then return "none" end
    if _G[P.."PAINTPICK"]==1 then return "paint" end
    if _G[P.."DELETEMODE"]==1 then return "cleanup" end
    if _G[P.."GRABMODE"]==1 then return "grab" end
    return "select"
end
function Runtime.InactiveHoverEnabled()
    local p=E.db and E.LayoutFrames.Preferences()
    return p and p.inactiveHover==true or false
end
function Runtime.SetInactiveHover(value)
    local p=E.db and E.LayoutFrames.Preferences()
    if not p then return false end
    p.inactiveHover=not not value
    if E.BarUI then E.BarUI.Refresh() end
    return true
end
function Runtime.SuppressInactiveHover()
    -- Reuse the native world-pointer gate only while idle with clicks disabled.
    -- Placement and carry retain their own input ownership.
    -- A waiting Select (the Gizmo Dial) takes the next world click whatever the behavior is.
    return E.db and E.LayoutFrames.Active() and E.IsEditMode()
        and not (E.SelectPick and E.SelectPick.Armed())
        and Runtime.Behavior()=="none" and not Runtime.InactiveHoverEnabled()
        and _G[P.."CARRYACTIVE"]~=1 and _G[P.."PREVIEWACTIVE"]~=1 or false
end
-- The bar's X. Like the dial and the Toggle Edit Mode key, it never queues a change for after
-- combat, and in combat the layout stays as it is.
function Runtime.LeaveEditMode()
    if InCombatLockdown() then E.Feedback.Info(COMBAT);return false end
    E.SetMenuOpen(false)
    return true
end
function Runtime.ReadyToChange()
    if InCombatLockdown() then return false,COMBAT end
    local s=E.DockState.Snapshot()
    if s.busy or s.carrying or s.placing or _G[P.."DRAGGING"]==1 then return false,"Finish the current edit first." end
    return true
end
function Runtime.SetBehavior(value,toggle)
    if InCombatLockdown() then E.Feedback.Info(COMBAT);return false end
    local previous=Runtime.Behavior()
    if toggle~=false and previous==value then value="none" end
    if value~="none" and value~="select" and value~="grab" and value~="cleanup" and value~="paint" then return false end
    if value=="paint" then
        if not E.PaintBehavior then return false end
        local available,reason=E.PaintBehavior.Available()
        if not available then E.Feedback.Info(reason);return false end
    end
    if previous==value then return true end
    if value=="grab" and E.SelectionClipboard and E.SelectionClipboard.IsAssembly() then
        return E.SelectionClipboard.Grab()
    end
    -- Choosing another click mode replaces a tool still waiting for a release.
    if value~="select" and E.Tools then E.Tools.CancelDeferred() end
    -- Validate first, then revoke the old owners before arming any new clicks.
    E.DropSelection("Click behavior changed.")
    _G[P.."GRABMODE"]=value=="grab" and 1 or 0
    _G[P.."DELETEMODE"]=value=="cleanup" and 1 or 0
    _G[P.."TINTMODE"]=0
    if E.PaintBehavior then E.PaintBehavior.Arm(value=="paint") end
    _G[P.."CLICKNONE"]=value=="none" and 1 or 0
    for _,item in ipairs({{"Grab",value=="grab"},{"Delete",value=="cleanup"},{"Tint",false}}) do
        local button=_G["EpsilonEditMode"..item[1].."Button"]
        if button then button:SetChecked(item[2]) end
    end
    if E.RefreshToolVisuals then E.RefreshToolVisuals() end
    if E.UpdateInstructions then E.UpdateInstructions() end
    if E.BarUI then E.BarUI.Refresh() end
    return true
end
function Runtime.SetTool(tool)
    if InCombatLockdown() then E.Feedback.Info(COMBAT);return false end
    -- A held switch waits for its release (ToolUI), and the click mode stays until then with it.
    if not E.Tools.Held() and not Runtime.SetBehavior("select",false) then return false end
    return E.DockState.Run(tool)
end
function Runtime.HasPivotSelection()
    -- The foreground remains valid for a multiselect or a saved group. Do not
    -- require its asynchronous spawn read to finish before enabling the menu.
    if E.IsReleasingSelection and E.IsReleasingSelection() then return false end
    local session=E.Session
    local target=session and session.targets[session.foreground]
    return target~=nil and not target.interrupted and not target.rejected and target.guid~=nil
        and (not E.ContextMatches or E.ContextMatches(target.context))
        and (not target.world or target.world==session.world) or false
end
local PIVOT_NAMES={[0]="Origin","Box center","Mesh bottom","Vertex"}
-- The bar, hints and dial ask several times a frame while Edit Mode is open, and every caller
-- reads the fields at once, so one table is filled in again instead of a new one each time.
local pivotState={}
function Runtime.PivotState()
    local mode=tonumber(_G[P.."LITEPIVOTPOINT"]) or 0
    -- A runtime still holding the removed Custom pivot is put back on Origin.
    if not knownPivot(mode) then mode=0;_G[P.."LITEPIVOTPOINT"]=0 end
    local state=pivotState
    state.mode,state.name=mode,PIVOT_NAMES[mode] or "Origin"
    state.picking=(tonumber(_G[P.."LITEPIVOTARMED"]) or 0)>0
    return state
end
function Runtime.SetPivot(mode)
    if type(mode)~="number" or not knownPivot(mode) then return false end
    if not Runtime.ReadyToChange() then return false end
    if mode>=3 then return Runtime.ArmPivot(mode) end
    Runtime.CancelPivot();_G[P.."LITEPIVOTPOINT"]=mode
    return true
end
function Runtime.CancelPivot()
    _G[P.."LITEPIVOTPICKKIND"]=0
    _G[P.."LITEPIVOTPICKSEQ"]=(tonumber(_G[P.."LITEPIVOTPICKSEQ"]) or 0)+1
    Runtime.pivotPicking=false
end
function Runtime.ArmPivot(kind)
    if kind~=3 or not Runtime.HasPivotSelection() or not Runtime.ReadyToChange() then return false end
    _G[P.."LITEPIVOTPICKKIND"]=kind
    _G[P.."LITEPIVOTPICKSEQ"]=(tonumber(_G[P.."LITEPIVOTPICKSEQ"]) or 0)+1
    Runtime.pivotPicking=true
    return true
end
function Runtime.Selection(op,guid)
    if type(_G.EpsilonEditMode_Selection)~="function" then return false,E.RuntimeMissingText() end
    if not E.Session or type(guid)~="table" or #guid~=4 then return false,"The object is still loading." end
    local ready,reason=Runtime.ReadyToChange();if not ready then return false,reason end
    local ok,result,why=pcall(_G.EpsilonEditMode_Selection,op,E.Session.world,tonumber(_G[P.."MULTIREVISION"]) or 0,unpack(guid))
    return ok and result==1,ok and why or "That object is gone or too far away."
end
-- Several objects join or leave the selection in one roster change, when the runtime takes a
-- packed list of incarnations.
function Runtime.SelectionMany(op,guids)
    if not Runtime.Has(32768) or type(_G.EpsilonEditMode_Selection)~="function" then return false,"Selection controls need a newer version of Edit Mode." end
    if not E.Session or type(guids)~="table" or #guids==0 then return false,"The object is still loading." end
    local W=E.ObjectServiceWire
    local packed={}
    for i,guid in ipairs(guids) do
        if type(guid)~="table" or #guid~=4 then return false,"The object is still loading." end
        packed[i]=W.U64(guid[1],guid[2])..W.U64(guid[3],guid[4])
    end
    local ready,reason=Runtime.ReadyToChange();if not ready then return false,reason end
    local ok,result,why=pcall(_G.EpsilonEditMode_Selection,op,E.Session.world,tonumber(_G[P.."MULTIREVISION"]) or 0,table.concat(packed))
    return ok and result==1,ok and why or "That object is gone or too far away."
end
-- Box and lasso are drawn only while their key is held, so SELECTSHAPE stays unset and a plain
-- left drag stays a click. The runtime still counts quick taps of those keys in CATALOGUETAPSEQ
-- (a historical name); a tap changes nothing and is only acknowledged.
local shapeTapSeen
local function AcknowledgeShapeTap()
    local seq=tonumber(_G[P.."CATALOGUETAPSEQ"])
    if seq and seq~=shapeTapSeen then shapeTapSeen=seq;_G[P.."CATALOGUETAPACK"]=seq end
end
function Runtime.Pump()
    local active=E.LayoutFrames.Active() and E.IsEditMode()
    AcknowledgeShapeTap()
    if not active then
        if E.PaintBehavior then E.PaintBehavior.Arm(false) end
        _G[P.."CLICKNONE"]=0
        return
    end
    if E.PaintBehavior then E.PaintBehavior.Pump() end
end
