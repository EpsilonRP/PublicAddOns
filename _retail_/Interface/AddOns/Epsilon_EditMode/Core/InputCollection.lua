local _, EditMode = ...
local Collection = {}
EditMode.InputCollection = Collection
Collection.QUIET_DELAY = .5
Collection.REPEAT_INTERVAL = .1
function Collection.New()
    return setmetatable({}, {__index=Collection})
end
function Collection:Touch(now, held)
    self.updated, self.held, self.pending = now, held, true
end
function Collection:Ready(now)
    return self.pending and not self.held and now - self.updated >= self.QUIET_DELAY
end
function Collection:Clear()
    self.updated, self.held, self.pending = nil, nil, nil
end
