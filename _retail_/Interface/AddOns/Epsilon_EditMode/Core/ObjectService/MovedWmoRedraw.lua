-- A realm that moves objects in place leaves the client drawing a moved object where it was, until
-- the runtime rebuilds its placement. The runtime rebuilds WMOs only while
-- EpsilonEditMode_RedrawMovedWmos is on, and each launch starts with it off, so a WMO moved by a
-- typed value, a nudge, an Undo or another player stayed where it was drawn. Turn it on once per UI
-- load, as soon as the runtime offers it. It runs under DirectX 12 too, where the rest of Edit Mode
-- sleeps (Dormancy.lua): another player's moves are drawn right whether or not Edit Mode can start.
if C_Timer and C_Timer.NewTicker then
    local ticker
    ticker = C_Timer.NewTicker(1, function()
        if type(EpsilonEditMode_RedrawMovedWmos) ~= "function" then return end
        ticker:Cancel()
        pcall(EpsilonEditMode_RedrawMovedWmos, 1)
    end)
end
