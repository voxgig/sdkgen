-- ProjectName SDK utility: make_fetch_def

local media = require("utility.media")
local binary = require("utility.binary")
local helpers = require("core.helpers")
local ascii = require("utility.ascii")
local plainmod = require("utility.plain")


-- A body streamed from its sources, as the transport contract's request
-- reader: an ltn12 source, which luasocket reads as it sends. Sized where
-- every part is, and opened again for another attempt only where every
-- source can be read again.
local function plan_body(ctx, plan, fetchdef)
  fetchdef["body"] = plan:open(ctx)
  local headers = {}
  for name, value in pairs(fetchdef["headers"] or {}) do
    if type(name) ~= "string" or ascii.lower(name) ~= "content-length" then
      headers[name] = value
    end
  end
  local size = plan:size()
  if size ~= nil then
    headers["content-length"] = tostring(size)
  end
  fetchdef["headers"] = headers
  if plan:replayable() then
    fetchdef["reopen"] = function() return plan:open(ctx) end
  end
end

-- A server may refuse a content type without a body. None does for a GET or a
-- HEAD, which keep the client's, and a call that passes a type itself keeps it.
local function drop_unused_type(ctx, spec)
  local bare = not plainmod.given(spec.body) and "GET" ~= spec.method and "HEAD" ~= spec.method
  if bare and not helpers.own_names(ctx)[helpers.placed("header", "content-type")] then
    helpers.drop_headers(spec.headers, { "content-type" })
  end
end

---@param ctx ProjectNameContext
---@return table?
---@return ProjectNameError?
local function make_fetch_def_util(ctx)
  local spec = ctx.spec
  if spec == nil then
    return nil, ctx:make_error("fetchdef_no_spec",
      "Expected context spec property to be defined.")
  end

  local Result = require("core.result")
  if ctx.result == nil then
    ctx.result = Result.new({})
  end

  spec.step = "prepare"

  local url, err = ctx.utility.make_url(ctx)
  if err ~= nil then
    return nil, err
  end

  spec.url = url
  drop_unused_type(ctx, spec)

  local fetchdef = {
    url = url,
    method = spec.method,
    headers = spec.headers,
  }

  if type(ctx.transfer) == "table" then
    fetchdef["transfer"] = ctx.transfer
  end
  -- The core read, without the binary feature, asks for the bytes as stored.
  local transfer = ctx.transfer
  if type(transfer) == "table" and transfer.direction == "read"
      and type(transfer.receive) ~= "function" then
    local headers = {}
    for k, v in pairs(fetchdef.headers or {}) do
      if ascii.lower(tostring(k)) ~= "accept-encoding" then
        headers[k] = v
      end
    end
    headers["accept-encoding"] = "identity"
    fetchdef.headers = headers
  end
  if ctx.ctrl ~= nil and type(ctx.ctrl.signal) == "function" then
    fetchdef["signal"] = ctx.ctrl.signal
  end

  if binary.is_plan(spec.body) then
    if spec.body:spent() then
      return nil, ctx:make_error("binary_source_spent", "A stream source is read once, and this " ..
        "one has been: build a new one to send it again.")
    end
    plan_body(ctx, spec.body, fetchdef)
  elseif plainmod.given(spec.body) then
    local body, refused = media.request_body(ctx.point, spec.body)
    if refused ~= nil then
      -- The error holds a copy of the body, which one that holds itself would never end.
      spec.body = plainmod.plain(spec.body)
      return nil, ctx:make_error("request_body_encode", refused)
    end
    fetchdef["body"] = body
  end

  return fetchdef, nil
end

return make_fetch_def_util
