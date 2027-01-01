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
local media = require("utility.media")
local transfer = require("utility.transfer")

local RetryFeature = {}
RetryFeature.__index = RetryFeature
setmetatable(RetryFeature, { __index = BaseFeature })


local RETRY_STATUSES = { 408, 425, 429, 500, 502, 503, 504 }


-- The SDK's own refusals: another attempt would be refused the same way.
local REFUSED = {
  binary_link_refused = true, binary_redirect_refused = true, binary_source_refused = true,
  binary_source_spent = true,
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
    -- again has the same effect. A file sent to a link by a POST or a PATCH could
    -- be there twice, and an append to an upload session is sent again from the
    -- offset that the session reads.
    local moved = transfer.transfer_of(ctx, fetchdef)
    local method = ascii.upper(ascii.text(fetchdef["method"]))
    if moved ~= nil and moved.via == "link" and (moved.append or method == "PATCH" or method == "POST") then
      return res, err
    end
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
  return media.retry_after_ms(ascii.text(v), helpers.now_ms())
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
