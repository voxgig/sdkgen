-- ProjectName SDK control

local Control = {}
Control.__index = Control

-- A control's own member, a table that takes what its call was answered: a key
-- that no caller writes.
Control.HEARD = setmetatable({}, { __name = "heard" })


function Control.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Control)
  self.throw_err = opts.throw_err
  self.err = nil
  self.explain = opts.explain
  -- Per-call feature inputs (audit actor, paging cursor/page).
  self.actor = opts.actor
  self.paging = opts.paging
  -- Set by an entity's binary handle: the slot and the direction its bytes move.
  self.transfer = opts.transfer
  -- Called as a binary transfer moves, at most every 100 ms and once at the end.
  self.progress = opts.progress
  -- Cancels the request: a function of no arguments, true once cancelled.
  self.signal = opts.signal
  -- One of the point's declared response types, sent as Accept.
  self.accept = opts.accept
  -- Headers for this call alone, over the client's; a false value removes one.
  self.headers = opts.headers
  return self
end


-- What a call failed with, for its features and for what started it.
function Control.failed(ctrl, err)
  ctrl.err = err
  if ctrl.heard ~= nil then
    ctrl.heard.err = err
  end
end


function Control.cancelled(signal)
  return type(signal) == "function" and signal() == true
end


return Control
