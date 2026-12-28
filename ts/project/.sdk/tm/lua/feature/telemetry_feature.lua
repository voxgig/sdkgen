-- ProjectName SDK telemetry feature
--
-- Distributed-tracing telemetry. Opens a span per operation (PrePoint),
-- propagates trace context to the server as W3C `traceparent` plus
-- `X-Trace-Id` / `X-Span-Id` headers (PreRequest), and closes the span on
-- completion (PreDone) or failure (PreUnexpected) — exactly once per
-- operation. Finished spans are kept on `client._telemetry.spans`; an
-- `exporter` callback, when provided, is invoked with each finished span.
-- Trace/span id generation (`idgen`) and the clock (`now`) are injectable
-- for deterministic tests.
--
-- Note: `end` is a Lua keyword, so the span close time is stored under the
-- string key `span["end"]`.

local BaseFeature = require("feature.base_feature")
local helpers = require("core.helpers")

local TelemetryFeature = {}
TelemetryFeature.__index = TelemetryFeature
setmetatable(TelemetryFeature, { __index = BaseFeature })


function TelemetryFeature.new()
  local self = setmetatable(BaseFeature.new(), TelemetryFeature)
  self.version = "0.0.1"
  self.name = "telemetry"
  self.active = true
  self.client = nil
  self.options = nil
  -- Weak keys: an abandoned context must not leak its open span.
  self.spans = setmetatable({}, { __mode = "k" })
  return self
end


function TelemetryFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options or {}

  if options["active"] == true then
    self.active = true
  else
    self.active = false
  end

  self.spans = setmetatable({}, { __mode = "k" })

  if not self.active then
    return
  end

  local client = self.client
  if client._telemetry == nil then
    client._telemetry = { spans = {}, active = 0 }
  end
end


function TelemetryFeature:PrePoint(ctx)
  if not self.active then
    return
  end
  local span = {
    traceId = self:_id("trace"),
    spanId = self:_id("span"),
    correlationId = ctx.id,
    name = ((ctx.op ~= nil and ctx.op.entity) or "_") .. "." ..
      ((ctx.op ~= nil and ctx.op.name) or "_"),
    start = self:_now(),
  }
  self.spans[ctx] = span
  local client = self.client
  client._telemetry.active = client._telemetry.active + 1
end


function TelemetryFeature:PreRequest(ctx)
  if not self.active then
    return
  end
  local span = self.spans[ctx]
  local spec = ctx.spec
  if span == nil or spec == nil then
    return
  end
  if spec.headers == nil then
    spec.headers = {}
  end
  local h = self.options["headers"] or {}
  local names = { h["trace"] or "X-Trace-Id", h["span"] or "X-Span-Id", h["parent"] or "traceparent" }
  spec.headers[names[1]] = span.traceId
  spec.headers[names[2]] = span.spanId
  spec.headers[names[3]] = "00-" .. span.traceId .. "-" .. span.spanId .. "-01"
  ctx.out["percall"] = ctx.out["percall"] or {}
  for _, name in ipairs(names) do
    table.insert(ctx.out["percall"], name)
  end
end


function TelemetryFeature:PreDone(ctx)
  if not self.active then
    return
  end
  local ok = ctx.result ~= nil and ctx.result.ok ~= false and ctx.result.err == nil
  self:_close(ctx, ok)
end


function TelemetryFeature:PreUnexpected(ctx)
  if not self.active then
    return
  end
  self:_close(ctx, false)
end


function TelemetryFeature:_close(ctx, ok)
  -- Close once per operation; a PreDone followed by a pipeline error
  -- (non-2xx) fires PreUnexpected too, which then finds no open span.
  local span = self.spans[ctx]
  if span == nil then
    return
  end
  self.spans[ctx] = nil
  span["end"] = self:_now()
  span.durationMs = math.max(0, span["end"] - span.start)
  span.ok = ok

  local out = ctx.utility.clean(ctx, span)

  local client = self.client
  client._telemetry.active = client._telemetry.active - 1
  local spans = client._telemetry.spans
  table.insert(spans, out)
  local max = self.options["max"] == nil and 1000 or self.options["max"]
  while #spans > 0 and #spans > max do
    table.remove(spans, 1)
  end

  local exporter = self.options["exporter"]
  if type(exporter) == "function" then
    pcall(exporter, out)
  end
end


-- W3C trace context: lowercase hex from the platform's random source, never all
-- zeros. Where /dev/urandom cannot be read, math.random stands in.
local function random_hex(nbytes)
  while true do
    local f = io.open("/dev/urandom", "rb")
    local buf = f and f:read(nbytes) or ""
    if f then f:close() end
    local hex = {}
    for i = 1, nbytes do
      local b = buf:byte(i) or math.random(0, 255)
      hex[i] = string.format("%02x", b)
    end
    local out = table.concat(hex)
    if out:find("[^0]") then return out end
  end
end

function TelemetryFeature:_id(kind)
  local idgen = self.options["idgen"]
  if type(idgen) == "function" then
    return idgen(kind)
  end
  return random_hex(kind == "trace" and 16 or 8)
end


function TelemetryFeature:_now()
  local now = self.options["now"]
  if type(now) == "function" then
    return now()
  end
  return helpers.now_ms()
end


return TelemetryFeature
