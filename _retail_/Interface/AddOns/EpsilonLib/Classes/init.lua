local EpsilonLib, EpsiLib = ...;

EpsiLib.Classes = {}

--- Meta Object Definitions

---@class PhaseClass
---@field data PhaseData
---@field loaded? boolean
---@field ContinueOnPhaseLoad function
---@field GetPhaseBackground function
---@field GetPhaseColor function
---@field GetPhaseDescription function
---@field GetPhaseID function
---@field GetPhaseInfo function
---@field GetPhaseMessage function
---@field GetPhaseName function
---@field GetPhaseTags function
---@field GetPhaseIcon function
---@field Update function
---@field _Clear function
---@field _GetDataByKey function
---@field _Init function
---@field _SetDataByKey function
---@field _SetPhaseID function

---@class PhaseData
---@field id number
---@field name string
---@field icon string
---@field message string
---@field info string
---@field desc string
---@field tags string[]
---@field color string
---@field bg string

---@class SelectedObjectData
---@field [1] guid
---@field [2] entryID
---@field [3] fileName
---@field [4] fileID
---@field [5] x
---@field [6] y
---@field [7] z
---@field [8] orientation
---@field [9] rx
---@field [10] ry
---@field [11] rz
---@field [12] hasTint
---@field [13] red
---@field [14] green
---@field [15] blue
---@field [16] alpha
---@field [17] spell
---@field [18] scale
---@field [19] groupLeaderID
---@field [20] objType
---@field [21] saturation
---@field [22] rGUIDLow
---@field [23] rGUIDHigh
---@field [24] isEditable

---@class GameObjectMeta
---@field Move function
---@field Rotate function
---@field Select function
---@field Goto function
---@field Tint function
---@field Overlay function
---@field Copy function
---@field SpawnDuplicate function
---@field Restore function
---@field Delete function
---@field GetGUID function
---@field GetEntry function
---@field GetName function
---@field GetFileID function
---@field IsWMO function

---@class GameObjectClass: GameObjectMeta
---@field guid number
---@field entry number
---@field name string
---@field fileID number
---@field transform { position: table, rotation: table } WARNING: position & rotation are regenerated Vector3 each time an object is updated; they are NOT stable references. Always use the object or transform table as your base reference instead.
---@field orientation number
---@field HasTint boolean|number 1 = Tint, 2 = Overlay, false = None
---@field color { red: number, green: number, blue: number, alpha: number }
---@field spell number
---@field scale number
---@field groupLeader number
---@field objType number
---@field saturation number
---@field rGUIDLow string
---@field rGUIDHigh string
---@field canEdit boolean
---@field map number
---@field time integer
---@field isDeleted boolean
---@field isRestored boolean

---@class GameObjectGroupClass
---@field isGroup boolean
---@field leaderGUID number
---@field phase number
---@field turn number

---@class EnsembleData
---@class EnsembleSubmeshComponent
---@field id number      mesh array index (bit in p_enabledMeshMask)
---@field active boolean

---@class EnsembleGeosetComponent
---@field id number              full skinSectionId (e.g. 1102)
---@field active boolean
---@field submeshes EnsembleSubmeshComponent[]

---@class EnsembleModelComponent
---@field id number
---@field filedataid number
---@field attachmentId number
---@field geosets EnsembleGeosetComponent[]

---@class EnsembleTextureComponent
---@field id number
---@field filedataid number
---@field sectionId number
---@field geosets EnsembleGeosetComponent[]

---@class EnsembleData
---@field ensembleId number
---@field itemId number
---@field name string
---@field isPublic boolean
---@field ownerGuid number
---@field inventoryType number
---@field modelComponents EnsembleModelComponent[]
---@field textureComponents EnsembleTextureComponent[]
---@field characterGeosets EnsembleGeosetComponent[]
---@field icon number  icon fileID (client-only, not in DLL ensemble)

---@class EnsembleClass
---@field data EnsembleData
---@field AddItem function
---@field RemoveComponent function
---@field ToggleGeoset function
---@field Equip function
---@field ToggleSubmesh function
---@field ToggleCharacterGeoset function
---@field ToggleCharacterSubmesh function
---@field EquipOnActor function
---@field Save function
