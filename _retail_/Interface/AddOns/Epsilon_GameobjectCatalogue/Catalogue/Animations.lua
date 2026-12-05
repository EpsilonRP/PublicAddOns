local ADDON, EditMode = ...
-- Models that draw nothing in Stand (their default animation) but show in another one, such
-- as 10xp_purpleblob01 (Opened) or a destructible wall's damage piece (Custom0). The list is
-- generated offline into AnimationIndex.lua. Catalogue, hotbar, cursor and Nearby previews play
-- the listed animation, and a catalogue spawn through the object service starts the object in
-- it (its animation state, as `.gobject anim` sets it).
local Cat = EditMode.Cat
local Animations = {}
Cat.Animations = Animations

-- Animation to show a model in, or nil when Stand already shows it.
function Animations.For(fileid)
    local index = Cat.AnimationIndex
    local models, anims = index and index.models, index and index.anims
    fileid = tonumber(fileid)
    if type(models) ~= "table" or type(anims) ~= "table" or not fileid then return nil end
    local lo, hi = 1, #models
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local value = models[mid]
        if value == fileid then
            local anim = tonumber(anims[mid])
            return anim and anim > 0 and anim or nil
        elseif value < fileid then lo = mid + 1 else hi = mid - 1 end
    end
    return nil
end

local NAMES = { [1] = "Death", [4] = "Walk", [6] = "Dead", [16] = "AttackUnarmed", [40] = "Fall",
    [51] = "ReadySpellDirected", [107] = "AttackThrown", [124] = "ChannelCastDirected", [127] = "Birth",
    [144] = "InFlight", [145] = "Spawn",
    [146] = "Close", [147] = "Closed", [148] = "Open", [149] = "Opened", [150] = "Destroy",
    [151] = "Destroyed", [152] = "Rebuild", [153] = "Custom0", [154] = "Custom1", [155] = "Custom2",
    [156] = "Custom3", [157] = "Despawn", [158] = "Hold", [159] = "Decay", [191] = "Impact",
    [213] = "CustomSpell01", [214] = "CustomSpell02", [215] = "CustomSpell03", [216] = "CustomSpell04",
    [217] = "CustomSpell05", [224] = "Emerge", [1666] = "LivingWorldTimeOfDayEnter" }

-- Tooltip text for a listed model, or nil.
function Animations.Describe(fileid)
    local anim = Animations.For(fileid)
    if not anim then return nil end
    local name = NAMES[anim]
    return ("Invisible in Stand: previews and spawns use its %s animation (%d)."):format(
        name or "listed", anim)
end

-- Play a loaded preview model's animation. Call it once per load, before framing (the
-- bounds follow the animation). Actors are pooled, so a model without an entry returns
-- an actor that played one to Stand.
function Animations.Apply(actor, fileid)
    if not actor then return nil end
    local native = actor
    if type(actor.GetNativeActor) == "function" then native = actor:GetNativeActor() end
    if not native or type(native.SetAnimation) ~= "function" then return nil end
    local anim = Animations.For(fileid)
    if not anim and not native.egPreviewAnimation then return nil end
    local ok = pcall(native.SetAnimation, native, anim or 0)
    native.egPreviewAnimation = ok and anim or nil
    return ok and anim or nil
end
