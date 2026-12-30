-- ProjectName SDK retry feature
--
-- Automatic retry of transient failures with exponential backoff and
-- jitter. Wraps the active transport so a single operation call may make
-- several HTTP attempts. A failure is retryable when the transport returns
-- an error (or no response at all), or responds with a status in
-- `statuses` (default: 408, 425, 429, 500, 502, 503, 504). An HTTP 429/503
-- with a `Retry-After` header (seconds) overrides the computed backoff.
-- The wait (`sleep`) is injectable so tests stay deterministic.

local BaseFeature = require("feature.base_feature")
local helpers = require("core.helpers")
local Control = require("core.control")
local ascii = require("utility.ascii")

local RetryFeature = {}
RetryFeature.__index = RetryFeature
setmetatable(RetryFeature, { __index = BaseFeature })


local RETRY_STATUSES = { 408, 425, 429, 500, 502, 503, 504 }


-- The SDK's own refusals: another attempt would be refused the same way.
local REFUSED = {
  binary_redirect_refused = true, binary_source_refused = true, binary_source_spent = true,
  fetch_getonly_block = true, fetch_invalid = true, fetch_mode_block = true,
  fetch_test_block = true, fetch_tls = true, hmac_body = true, hmac_credential = true,
  hmac_digest = true, hmac_secret = true, request_aborted = true, request_body_encode = true,
}


-- Case-insensitive header lookup on a plain header table.
local function header_get(headers, name)
  if type(headers) ~= "table" then
    return nil
  end
  local lower = ascii.lower(name)
  for k, v in pairs(headers) do
    if type(k) == "string" and ascii.lower(k) == lower then
      return v
    end
  end
  return nil
end


function RetryFeature.new()
  local self = setmetatable(BaseFeature.new(), RetryFeature)
  self.version = "0.0.1"
  self.name = "retry"
  self.active = true
  self.client = nil
  self.options = nil
  return self
end


function RetryFeature:init(ctx, options)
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

  local retry_self = self
  local utility = ctx.utility
  local inner = utility.fetcher

  utility.fetcher = function(fctx, fullurl, fetchdef)
    return retry_self:_with_retry(fctx, fullurl, fetchdef, inner)
  end
end


function RetryFeature:_with_retry(ctx, fullurl, fetchdef, inner)
  local opts = self.options
  local max = opts["retries"] == nil and 2 or math.floor(tonumber(opts["retries"]) or 0)
  local min_delay = opts["minDelay"] == nil and 50 or opts["minDelay"]
  local max_delay = opts["maxDelay"] == nil and 2000 or opts["maxDelay"]
  local factor = opts["factor"] == nil and 2 or opts["factor"]

  local attempt = 0

  while true do
    local res, err = inner(ctx, fullurl, fetchdef)

    local signal = type(fetchdef) == "table" and fetchdef["signal"] or nil
    if Control.cancelled(signal) or not self:_retryable(res, err) or attempt >= max then
      -- Out of attempts (or nothing to retry): surface the last
      -- response/error pair unchanged to preserve pipeline semantics.
      return res, err
    end

    -- A stream is sent again only from its reopen, and only where sending
    -- again has the same effect.
    local transfer = require("utility.transfer")
    if transfer.is_stream_body(fetchdef["body"]) then
      if not transfer.idempotent(ctx, fetchdef) then
        return res, err
      end
      if type(fetchdef["reopen"]) ~= "function" then
        transfer.cancel_body(res)
        return nil, self:_spent(ctx, res, err)
      end
      local copy = {}
      for k, v in pairs(fetchdef) do
        copy[k] = v
      end
      copy["body"] = fetchdef["reopen"]()
      fetchdef = copy
    end

    local wait = self:_backoff(res, attempt, min_delay, max_delay, factor)
    self:_track(ctx, attempt + 1, res, err, wait)
    transfer.cancel_body(res)
    if self:_sleep(wait, fetchdef) then
      return nil, self:_aborted(ctx)
    end
    attempt = attempt + 1
  end
end


function RetryFeature:_spent(ctx, res, err)
  local why = err ~= nil and tostring(type(err) == "table" and (err.msg or err.message) or err)
    or ("status " .. tostring(res and res["status"]))
  local spent = ctx:make_error("binary_source_spent", "The request failed (" .. why ..
    ") and is not retried: its body is a stream, which cannot be sent again.")
  spent.cause = err or res
  return spent
end


function RetryFeature:_retryable(res, err)
  -- Transport-level error (the Lua analog of a thrown fetch error).
  if err ~= nil then
    return type(err) ~= "table" or REFUSED[err.code] ~= true
  end
  if res == nil then
    return true
  end
  local status = res["status"]
  if type(status) ~= "number" then
    return false
  end
  local statuses = self.options["statuses"]
  if statuses == nil then
    statuses = RETRY_STATUSES
  end
  for _, s in ipairs(statuses) do
    if s == status then
      return true
    end
  end
  return false
end


function RetryFeature:_backoff(res, attempt, min_delay, max_delay, factor)
  -- A server-provided Retry-After wins over the computed backoff.
  local ra = self:_retry_after(res)
  if ra ~= nil then
    return math.min(max_delay, ra)
  end
  local base = min_delay * (factor ^ attempt)
  local jitter = 0
  if self.options["jitter"] ~= false then
    jitter = math.floor(math.random() * min_delay)
  end
  return math.min(max_delay, base + jitter)
end


function RetryFeature:_retry_after(res)
  if res == nil then
    return nil
  end
  local v = header_get(res["headers"], "retry-after")
  if v == nil then
    return nil
  end
  return RetryFeature.retry_after_ms(ascii.text(v), helpers.now_ms())
end


local MONTHS = "JanFebMarAprMayJunJulAugSepOctNovDec"
local DAYS = " Mon Tue Wed Thu Fri Sat Sun "


-- Days from 1970-01-01 to a proleptic Gregorian date.
local function days_from_civil(y, m, d)
  if m <= 2 then
    y = y - 1
  end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local mp = (m + 9) % 12
  local doy = math.floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end


-- RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else nil.
function RetryFeature.retry_after_ms(value, now)
  local s = value:gsub("^[ \t]+", ""):gsub("[ \t]+$", "")
  if s:match("^%d+$") then
    return tonumber(s) * 1000
  end
  local wd, day, mon, year, hour, min, sec =
    s:match("^(%a%a%a), (%d%d) (%a%a%a) (%d%d%d%d) (%d%d):(%d%d):(%d%d) GMT$")
  if wd == nil or not DAYS:find(" " .. wd .. " ", 1, true) then
    return nil
  end
  local mi = MONTHS:find(mon, 1, true)
  day, year, hour, min, sec = tonumber(day), tonumber(year), tonumber(hour), tonumber(min), tonumber(sec)
  if mi == nil or (mi - 1) % 3 ~= 0 or day < 1 or day > 31 or hour > 23 or min > 59 or sec > 60 then
    return nil
  end
  local at = (((days_from_civil(year, (mi - 1) / 3 + 1, day) * 24 + hour) * 60 + min) * 60 + sec) * 1000
  return math.max(0, at - now)
end


function RetryFeature:_sleep(ms, fetchdef)
  return self:_wait(ms, self.options["sleep"], fetchdef)
end


function RetryFeature:_track(ctx, attempt, res, err, wait)
  local client = self.client
  if client._retry == nil then
    client._retry = { attempts = 0, retries = {} }
  end
  client._retry.attempts = client._retry.attempts + 1
  local errmsg = nil
  if err ~= nil then
    if type(err) == "table" and err.msg ~= nil then
      errmsg = err.msg
    else
      errmsg = tostring(err)
    end
    errmsg = ctx.utility.clean(ctx, errmsg)
  end
  local retries = client._retry.retries
  table.insert(retries, {
    attempt = attempt,
    status = res ~= nil and res["status"] or nil,
    error = errmsg,
    wait = wait,
  })
  local max = self.options["max"] == nil and 1000 or self.options["max"]
  while #retries > 0 and #retries > max do
    table.remove(retries, 1)
  end
end


return RetryFeature
