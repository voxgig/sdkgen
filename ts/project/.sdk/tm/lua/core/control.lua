-- ProjectName SDK control

local Control = {}
Control.__index = Control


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
  self.signal = opts.signal
  return self
end


return Control
