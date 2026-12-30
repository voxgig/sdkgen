-- ProjectName SDK ratelimit feature
--
-- Client-side rate limiting via a token bucket. Each request consumes a
-- token; when the bucket is empty the request waits until the bucket
-- refills at `rate` tokens per second (with capacity `burst`, defaulting
-- to `rate`). This keeps the client under a server's published quota
-- rather than discovering it via 429s. The clock (`now`) and the wait
-- (`sleep`) are injectable so the accounting can be tested
-- deterministically without wall-clock timing.

local BaseFeature = require("feature.base_feature")
local bare_of = require("utility.origin").bare_of
local helpers = require("core.helpers")

local RatelimitFeature = {}
RatelimitFeature.__index = RatelimitFeature
setmetatable(RatelimitFeature, { __index = BaseFeature })


function RatelimitFeature.new()
  local self = setmetatable(BaseFeature.new(), RatelimitFeature)
  self.version = "0.0.1"
  self.name = "ratelimit"
  self.active = true
  self.client = nil
  self.options = nil
  self.tokens = 0
  self.last = 0
  return self
end


function RatelimitFeature:init(ctx, options)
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

  local rate = self.options["rate"] or 5
  local burst = self.options["burst"] == nil and rate or self.options["burst"]
  self.tokens = burst
  self.last = self:_now()

  local limit_self = self
  local utility = ctx.utility
  local inner = utility.fetcher

  -- A request to another origin is not the API's to pace.
  utility.fetcher = function(fctx, fullurl, fetchdef)
    if bare_of(fctx, fullurl, fetchdef) == nil and limit_self:_acquire(fctx, fetchdef) then
      return nil, limit_self:_aborted(fctx)
    end
    return inner(fctx, fullurl, fetchdef)
  end
end


function RatelimitFeature:_acquire(ctx, fetchdef)
  local rate = self.options["rate"] or 5
  local burst = self.options["burst"] == nil and rate or self.options["burst"]

  -- Refill, then reserve this call's token before any wait: a negative
  -- count is the calls already queued, so overlapping calls pace in turn.
  local now = self:_now()
  local elapsed = now - self.last
  self.last = now
  self.tokens = math.min(burst, self.tokens + (elapsed / 1000) * rate) - 1

  if self.tokens >= 0 then
    return false
  end

  local wait_ms = math.ceil((-self.tokens / rate) * 1000)
  self:_track(ctx, wait_ms)
  return self:_sleep(wait_ms, fetchdef)
end


function RatelimitFeature:_now()
  local now = self.options["now"]
  if type(now) == "function" then
    return now()
  end
  return helpers.now_ms()
end


function RatelimitFeature:_sleep(ms, fetchdef)
  return self:_wait(ms, self.options["sleep"], fetchdef)
end


function RatelimitFeature:_track(ctx, wait_ms)
  local client = self.client
  if client._ratelimit == nil then
    client._ratelimit = { throttled = 0, waitMs = 0 }
  end
  client._ratelimit.throttled = client._ratelimit.throttled + 1
  client._ratelimit.waitMs = client._ratelimit.waitMs + wait_ms
end


return RatelimitFeature
