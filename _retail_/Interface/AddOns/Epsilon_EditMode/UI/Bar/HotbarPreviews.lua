local _, E = ...
-- The independent catalogue owns the renderer shared with cursor pickups.
local Preview = {}
E.HotbarPreviews = Preview
function Preview.Create(parent)
    return E.Cat.CompactPreviews.Create(parent, E.Hotbar.Resolve)
end
