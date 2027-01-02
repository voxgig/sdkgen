-- ProjectName SDK timeout feature
--
-- Per-request timeout: a deadline of `ms` milliseconds (default 30000; <= 0
-- disables) on each attempt, its answer's body included. A Lua transport is
-- synchronous, so the fetch definition carries the limit as `timeout`, in
-- milliseconds, and as `deadline`, an instant of socket.gettime() that the
-- SDK's own transport holds every wait to. A `system.fetch` runs to its end:
-- an attempt that the injectable `now` clock finds past the deadline is a
-- `timeout` error, and its response is let go. The definition's signal is done
-- past the deadline, which a retry beneath ends at.

local BaseFeature = require("feature.base_feature")
local Control = require("core.control")

local TimeoutFeature = {}
TimeoutFeature.__index = TimeoutFeature
setmetatable(TimeoutFeature, { __index = BaseFeature })


function TimeoutFeature.new()
  local self = setmetatable(BaseFeature.new(), TimeoutFeature)
  self.version = "0.0.1"
  self.name = "timeout"
  self.active = true
  self.client = nil
  self.options = nil
  self._gettime = nil
  return self
end


function TimeoutFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options or {}

  if options["active"] == true then
    self.active = true
  else
    self.active = false
  end

  if not self.active then
    return
  end

  local ok, socket = pcall(require, "socket")
  self._gettime = ok and type(socket) == "table" and socket.gettime or nil

  local timeout_self = self
  local utility = ctx.utility
  local inner = utility.fetcher

  utility.fetcher = function(fctx, fullurl, fetchdef)
    return timeout_self:_with_timeout(fctx, fullurl, fetchdef, inner)
  end
end


function TimeoutFeature:_with_timeout(ctx, fullurl, fetchdef, inner)
  -- A file transfer is bounded by its connect and idle limits instead.
  local transfer = require("utility.transfer")
  if transfer.transfer_of(ctx, fetchdef) ~= nil then
    return transfer.timed_transfer(ctx, fetchdef, function(def) return inner(ctx, fullurl, def) end)
  end

  local ms = self.options["ms"] == nil and 30000 or self.options["ms"]
  if ms <= 0 then
    return inner(ctx, fullurl, fetchdef)
  end

  local def = { timeout = ms }
  for k, v in pairs(fetchdef) do
    def[k] = v
  end
  local gettime = self._gettime
  local until_at = gettime ~= nil and gettime() + ms / 1000 or nil
  def["deadline"] = until_at
  local signal = fetchdef["signal"]
  def["signal"] = function()
    return until_at ~= nil and until_at <= gettime() or Control.cancelled(signal)
  end

  local start = self:_now()
  local res, err = inner(ctx, fullurl, def)
  local lapsed = err ~= nil and until_at ~= nil and until_at <= gettime()
  local stop, ahead = self:_now()

  if lapsed or stop - start - ahead > ms then
    transfer.cancel_body(res)
    self:_track(ctx, ms)
    return nil, ctx:make_error("timeout",
      "Request exceeded timeout of " .. ms .. "ms")
  end

  return res, err
end


-- The time in milliseconds, and how far a difference of two can be ahead of
-- the time between them: os.time(), for want of luasocket, counts seconds.
function TimeoutFeature:_now()
  local now = self.options["now"]
  if type(now) == "function" then
    return (now()), 0
  end
  if self._gettime ~= nil then
    return self._gettime() * 1000, 0
  end
  return os.time() * 1000, 1000
end


function TimeoutFeature:_track(ctx, ms)
  local client = self.client
  if client._timeout == nil then
    client._timeout = { count = 0, ms = ms }
  end
  client._timeout.count = client._timeout.count + 1
end


return TimeoutFeature
