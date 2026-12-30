-- ProjectName SDK debug feature
--
-- Request/response capture for debugging: a bounded ring buffer (`max`) of
-- per-operation traces on `client._debug.entries`, cleaned whole, with
-- header names in `redact` masked on top. With `trace` on, each entry also
-- holds the context, the spec and the fetch definition, by step.

local BaseFeature = require("feature.base_feature")
local helpers = require("core.helpers")
local ascii = require("utility.ascii")

local DebugFeature = {}
DebugFeature.__index = DebugFeature
setmetatable(DebugFeature, { __index = BaseFeature })


function DebugFeature.new()
  local self = setmetatable(BaseFeature.new(), DebugFeature)
  self.version = "0.0.1"
  self.name = "debug"
  self.active = true
  self.client = nil
  self.options = nil
  -- Weak keys: an abandoned context must not leak its open entry.
  self.entries = setmetatable({}, { __mode = "k" })
  return self
end


function DebugFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options or {}

  if options["active"] == true then
    self.active = true
  else
    self.active = false
  end

  self.entries = setmetatable({}, { __mode = "k" })

  if not self.active then
    return
  end

  local client = self.client
  if client._debug == nil then
    client._debug = { entries = {} }
  end
end


-- A trace opens the entry with the call, so a call that stops before its
-- request is recorded too.
function DebugFeature:PrePoint(ctx)
  if not self.active or self.options["trace"] ~= true then
    return
  end
  self:_open(ctx).trace.context = self:_context(ctx)
end


function DebugFeature:PreRequest(ctx)
  if not self.active then
    return
  end
  local spec = ctx.spec
  local entry = self:_open(ctx)
  if spec ~= nil then
    entry.method = spec.method
    entry.url = (spec.url ~= nil and spec.url ~= "") and spec.url or spec.path
  end
  entry.headers = self:_redact(ctx, spec ~= nil and spec.headers or nil)

  -- Copied now: a later hook adds to the live spec.
  if entry.trace ~= nil and spec ~= nil then
    entry.trace.spec = {
      method = spec.method,
      url = (spec.url ~= nil and spec.url ~= "") and spec.url or nil,
      path = spec.path,
      params = self:_copy(spec.params),
      query = self:_copy(spec.query),
      headers = entry.headers,
      body = spec.body,
    }
  end
end


function DebugFeature:PreResponse(ctx)
  if not self.active then
    return
  end
  local entry = self.entries[ctx]
  if entry == nil then
    return
  end
  local response = ctx.response
  if response ~= nil then
    entry.status = response.status
    if entry.url == nil or entry.url == "" then
      if ctx.spec ~= nil then
        entry.url = ctx.spec.url
      end
    end
  end

  -- The body is serialised here, where clean cannot mask a field by its
  -- name, so only its size is kept; trace.spec.body holds the payload.
  local fetchdef = ctx.out ~= nil and ctx.out["fetchdef"] or nil
  if entry.trace ~= nil and type(fetchdef) == "table" then
    local body = fetchdef["body"]
    entry.trace.fetchdef = {
      url = fetchdef["url"],
      method = fetchdef["method"],
      headers = self:_redact(ctx, fetchdef["headers"]),
      bodySize = type(body) == "string" and #body or nil,
    }
  end
end


function DebugFeature:PreDone(ctx)
  if not self.active then
    return
  end
  self:_finish(ctx, true)
end


function DebugFeature:PreUnexpected(ctx)
  if not self.active then
    return
  end
  local entry = self.entries[ctx]
  if entry ~= nil and ctx.ctrl ~= nil and ctx.ctrl.err ~= nil then
    local e = ctx.ctrl.err
    if type(e) == "table" and e.msg ~= nil then
      entry.error = e.msg
    else
      entry.error = tostring(e)
    end
  end
  self:_finish(ctx, false)
end


function DebugFeature:_open(ctx)
  local entry = self.entries[ctx]
  if entry ~= nil then
    return entry
  end
  entry = {
    op = ((ctx.op ~= nil and ctx.op.entity) or "_") .. "." ..
      ((ctx.op ~= nil and ctx.op.name) or "_"),
    correlationId = ctx.id,
    start = self:_now(),
  }
  if self.options["trace"] == true then
    entry.trace = {}
  end
  self.entries[ctx] = entry
  return entry
end


-- Names, never values: bounded whatever the call carries.
function DebugFeature:_context(ctx)
  local function keys(val)
    local names = {}
    if type(val) == "table" then
      for k, _ in pairs(val) do
        names[#names + 1] = tostring(k)
      end
    end
    table.sort(names, ascii.less)
    return names
  end
  return {
    op = ctx.op ~= nil and ctx.op.name or nil,
    entity = ctx.op ~= nil and ctx.op.entity or nil,
    match = keys(ctx.match),
    data = keys(ctx.data),
    reqmatch = keys(ctx.reqmatch),
    reqdata = keys(ctx.reqdata),
  }
end


function DebugFeature:_copy(val)
  local out = {}
  if type(val) == "table" then
    for k, v in pairs(val) do
      out[k] = v
    end
  end
  return out
end


function DebugFeature:_finish(ctx, ok)
  local entry = self.entries[ctx]
  if entry == nil then
    return
  end
  self.entries[ctx] = nil
  entry.ok = ok and (ctx.result == nil or ctx.result.ok ~= false)
  entry.durationMs = math.max(0, self:_now() - entry.start)
  if entry.status == nil and ctx.result ~= nil then
    entry.status = ctx.result.status
  end

  -- The whole entry leaves through the buffer and the callback: the url
  -- and the error message can carry a query credential the header mask
  -- above never saw.
  entry = ctx.utility.clean(ctx, entry)

  local client = self.client
  local buf = client._debug.entries
  table.insert(buf, entry)
  local max = self.options["max"] == nil and 100 or self.options["max"]
  while #buf > 0 and #buf > max do
    table.remove(buf, 1)
  end

  local on_entry = self.options["onEntry"]
  if type(on_entry) == "function" then
    pcall(on_entry, entry)
  end
end


-- The core clean rules apply (clean.keys, every registered value); the
-- feature's own `redact` list ADDS header names on top of them.
function DebugFeature:_redact(ctx, headers)
  if headers == nil then
    return {}
  end
  local patterns = {}
  for _, p in ipairs(self.options["redact"] or {}) do
    patterns[#patterns + 1] = ascii.lower(tostring(p))
  end
  local out = {}
  for k, v in pairs(headers) do
    local masked = false
    if type(k) == "string" then
      local lower = ascii.lower(k)
      for _, p in ipairs(patterns) do
        if p == lower then
          masked = true
          break
        end
      end
    end
    if masked then
      out[k] = "[redacted]"
    else
      out[k] = v
    end
  end
  return ctx.utility.clean(ctx, out)
end


function DebugFeature:_now()
  local now = self.options["now"]
  if type(now) == "function" then
    return now()
  end
  return helpers.now_ms()
end


return DebugFeature
