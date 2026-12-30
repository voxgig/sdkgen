-- ProjectName SDK utility: make_spec

local vs = require("utility.struct.struct")
local helpers = require("core.helpers")
local graphql = require("utility.graphql")
local Spec = require("core.spec")
local media = require("utility.media")
local optionmod = require("utility.option")
local ascii = require("utility.ascii")
local server_url = require("utility.origin").server_url

local option = optionmod.option
local OPTION = optionmod.OPTION
local DERIVED = optionmod.DERIVED


-- An operation that declares servers goes to the first, unless the caller
-- gave a base; any other goes to the client's base.
---@param ctx ProjectNameContext
---@return any
---@return ProjectNameError?
local function spec_base(ctx)
  local servers = type(ctx.point) == "table" and ctx.point.servers or nil
  local server = type(servers) == "table" and servers[1] or nil
  local derived = option(ctx, DERIVED.server)
  if type(server) ~= "table" or not (type(derived) == "table" and derived.base == false) then
    return option(ctx, OPTION.base), nil
  end
  local filled = server_url(ctx, server)
  if 0 < #filled.missing then
    local entry = OPTION["server.variable"]
    local declared = type(server.template) == "string" and server.template ~= "" and server.template
      or tostring(server.url)
    return nil, ctx:make_error("server_var_required", "The server variable '" .. filled.missing[1] ..
      "' is required: operation \"" .. tostring(ctx.op.name) .. "\" is sent to " .. declared ..
      ", which has no default for it. Pass it in the SDK option " ..
      (entry ~= nil and entry.path or "server.variable") .. ".")
  end
  return filled.url, nil
end


---@param ctx ProjectNameContext
---@return ProjectNameSpec?
---@return ProjectNameError?
local function make_spec_util(ctx)
  if ctx.out["spec"] ~= nil then
    local preset = ctx.out["spec"]
    -- PreSpec short-circuit: a feature (e.g. validate) may place an SDK
    -- error in ctx.out["spec"] to abort the operation before the request is
    -- built. The same seam make_point offers one stage earlier.
    if type(preset) == "table" and preset.is_sdk_error == true then
      return nil, preset
    end
    ctx.spec = preset
    return ctx.spec, nil
  end

  local point = ctx.point
  local utility = ctx.utility

  local base = ""
  local b, berr = spec_base(ctx)
  if berr ~= nil then
    return nil, berr
  end
  if type(b) == "string" then base = b end

  local prefix = ""
  local p = option(ctx, OPTION["path.prefix"])
  if type(p) == "string" then prefix = p end

  local suffix = ""
  local s = option(ctx, OPTION["path.suffix"])
  if type(s) == "string" then suffix = s end

  local parts = {}
  if point ~= nil then
    local pt = vs.getprop(point, "parts")
    if type(pt) == "table" then
      parts = pt
    end
  end

  ctx.spec = Spec.new({
    base = base,
    prefix = prefix,
    parts = parts,
    suffix = suffix,
    step = "start",
  })

  ctx.spec.method = utility.prepare_method(ctx)

  if not optionmod.allows(option(ctx, optionmod.DERIVED.allowmethod), ctx.spec.method) then
    return nil, ctx:make_error("spec_method_allow",
      'Method "' .. tostring(ctx.spec.method or "") ..
      '" not allowed by SDK option ' .. OPTION["allow.method"].path .. ' value: "' ..
      optionmod.listed(option(ctx, OPTION["allow.method"])) .. '"')
  end

  ctx.spec.params = utility.prepare_params(ctx)
  ctx.spec.query = utility.prepare_query(ctx)
  ctx.spec.headers = utility.prepare_headers(ctx)

  -- A call's accept names one declared response type, and wins over the client's.
  local want = ctx.ctrl ~= nil and ctx.ctrl.accept or nil
  if want ~= nil then
    local accept = media.chosen_media(ctx.point, want)
    if accept == nil then
      local declared = table.concat(media.declared_media(ctx.point), ", ")
      return nil, ctx:make_error("spec_accept_undeclared",
        'Accept "' .. tostring(want) .. '" is not a response type operation "' ..
        ctx.op.name .. '" declares (declared: ' .. (declared == "" and "none" or declared) .. ').')
    end
    local headers = type(ctx.spec.headers) == "table" and ctx.spec.headers or {}
    local drop = {}
    for key in pairs(headers) do
      if ascii.lower(tostring(key)) == "accept" then drop[#drop + 1] = key end
    end
    for _, key in ipairs(drop) do headers[key] = nil end
    headers["accept"] = accept
    ctx.spec.headers = headers
  end

  if "graphql" == vs.getprop(ctx.point, "kind") then
    -- GraphQL addresses one endpoint: no path parts, no query string, and
    -- the body carries the operation. prepare_body is skipped deliberately
    -- — it builds only a REST body, whereas every GraphQL op
    -- posts one, including load/list/remove.
    ctx.spec.body = utility.graphql_body(ctx)
    ctx.spec.path = ""
    -- prepare_query already copied the op's match arguments into the query
    -- string. Those same values are bound as operation variables, so
    -- leaving them would send /graphql?id=i1.
    ctx.spec.query = {}
    ctx.spec.headers["content-type"] = graphql.CONTENT_TYPE
  else
    local body, berr = utility.prepare_body(ctx)
    if berr ~= nil then
      return nil, berr
    end
    ctx.spec.body = body
    ctx.spec.path = utility.prepare_path(ctx)
  end

  if ctx.ctrl.explain ~= nil then
    ctx.ctrl.explain["spec"] = ctx.spec
  end

  -- Whatever prepare_auth sets in the query, under whichever name, is a
  -- credential, and so is what the caller sends under a scheme's name.
  local query, names = {}, {}
  for k, v in pairs(ctx.spec.query or {}) do
    query[k] = v
  end
  for _, name in ipairs(helpers.credential_names(ctx, helpers.config_sets(ctx))) do
    names[name] = true
  end

  local spec, err = utility.prepare_auth(ctx)
  if err ~= nil then
    return nil, err
  end

  spec.authquery = {}
  for k, v in pairs(spec.query or {}) do
    if query[k] ~= v or names[helpers.placed("query", k)] then
      table.insert(spec.authquery, k)
    end
  end

  ctx.spec = spec
  return spec, nil
end

return make_spec_util
