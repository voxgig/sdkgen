-- ProjectName SDK metrics feature
--
-- Statistics capture. Records per-operation counters and latency for
-- every call: totals plus a breakdown keyed by `<entity>.<op>`, or
-- `<entity>.<op>:<action>` for a custom action. Timing
-- starts at endpoint resolution (PrePoint) and stops when the call
-- completes (PreDone) or fails unexpectedly (PreUnexpected). Each
-- operation is recorded exactly once: the start marker is consumed on the
-- first close, making a following duplicate hook a no-op. Aggregates live
-- on `client._metrics`. The clock is injectable (`now`) for deterministic
-- tests.

local BaseFeature = require("feature.base_feature")
local helpers = require("core.helpers")
local op_key = require("utility.op_key")

local MetricsFeature = {}
MetricsFeature.__index = MetricsFeature
setmetatable(MetricsFeature, { __index = BaseFeature })


function MetricsFeature.new()
  local self = setmetatable(BaseFeature.new(), MetricsFeature)
  self.version = "0.0.1"
  self.name = "metrics"
  self.active = true
  self.client = nil
  self.options = nil
  -- Weak keys: an abandoned context must not leak its start marker.
  self.starts = setmetatable({}, { __mode = "k" })
  return self
end


function MetricsFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options or {}

  if options["active"] == true then
    self.active = true
  else
    self.active = false
  end

  self.starts = setmetatable({}, { __mode = "k" })

  if not self.active then
    return
  end

  local client = self.client
  if client._metrics == nil then
    client._metrics = {
      total = { count = 0, ok = 0, err = 0, totalMs = 0, maxMs = 0 },
      ops = {},
    }
  end
end


function MetricsFeature:PrePoint(ctx)
  if not self.active then
    return
  end
  self.starts[ctx] = self:_now()
end


function MetricsFeature:PreDone(ctx)
  if not self.active then
    return
  end
  -- Classify by the actual result: a 4xx/5xx that flows through still
  -- reaches PreDone before the pipeline surfaces the error.
  local ok = ctx.result ~= nil and ctx.result.ok ~= false and ctx.result.err == nil
  self:_record(ctx, ok)
end


function MetricsFeature:PreUnexpected(ctx)
  if not self.active then
    return
  end
  self:_record(ctx, false)
end


function MetricsFeature:_record(ctx, ok)
  -- Record once per operation. When a non-2xx result reaches PreDone the
  -- pipeline then errors, firing PreUnexpected too; the missing start
  -- marker makes the second call a no-op.
  local start = self.starts[ctx]
  if start == nil then
    return
  end
  self.starts[ctx] = nil
  local dur = math.max(0, self:_now() - start)

  local client = self.client
  local m = client._metrics
  local key = op_key.op_file_key(ctx)

  local op = m.ops[key]
  if op == nil then
    op = { count = 0, ok = 0, err = 0, totalMs = 0, maxMs = 0 }
    m.ops[key] = op
  end

  self:_bump(m.total, ok, dur)
  self:_bump(op, ok, dur)

  -- Bytes a file transfer moved, beside the counts; never the bytes.
  local moved = require("utility.transfer").moved(ctx)
  if moved ~= nil and moved.bytes ~= nil then
    local way = moved.direction == "read" and "read" or "written"
    for _, bucket in ipairs({ m.total, op }) do
      bucket.bytes = bucket.bytes or { read = 0, written = 0 }
      bucket.bytes[way] = bucket.bytes[way] + moved.bytes
    end
  end
  if moved ~= nil and moved.via == "link" then
    for _, bucket in ipairs({ m.total, op }) do
      bucket.via = { link = (bucket.via ~= nil and bucket.via.link or 0) + 1 }
    end
  end

  local sink = self.options["sink"]
  if type(sink) == "function" then
    pcall(sink, self:_counters(ctx, m))
  end
end


-- Each bucket is cleaned on its own, so a sensitive word in an operation name
-- cannot mask the counters filed under it.
function MetricsFeature:_counters(ctx, m)
  local clean = ctx.utility.clean
  local ops = {}
  for name, bucket in pairs(m.ops) do
    ops[name] = clean(ctx, bucket)
  end
  return { total = clean(ctx, m.total), ops = ops }
end


function MetricsFeature:_bump(bucket, ok, dur)
  bucket.count = bucket.count + 1
  if ok then
    bucket.ok = bucket.ok + 1
  else
    bucket.err = bucket.err + 1
  end
  bucket.totalMs = bucket.totalMs + dur
  if dur > bucket.maxMs then
    bucket.maxMs = dur
  end
end


function MetricsFeature:_now()
  local now = self.options["now"]
  if type(now) == "function" then
    return now()
  end
  return helpers.now_ms()
end


return MetricsFeature
