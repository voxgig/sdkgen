-- ProjectName SDK helpers

local vs = require("utility.struct.struct")
local optionmod = require("utility.option")

local helpers = {}


function helpers.to_map(v)
  if type(v) == "table" then
    return v
  end
  return nil
end


function helpers.to_int(v)
  if type(v) == "number" then
    return math.floor(v)
  end
  return -1
end


function helpers.get_ctx_prop(m, key)
  if m == nil then
    return nil
  end
  return m[key]
end


-- The name a point gives a parameter in the call, if it renames it.
---@param point table?
---@param key string
---@return string
function helpers.param_alias(point, key)
  local alias = point ~= nil and helpers.to_map(vs.getprop(point, "alias")) or nil
  local ak = alias ~= nil and vs.getprop(alias, key) or nil
  return type(ak) == "string" and ak or ""
end


-- The value the call or its entity gives a point's parameter, under its name
-- or the point's alias for it, else the client's default for a declared one.
---@param ctx ProjectNameContext
---@param point table?
---@param key string
---@return any
function helpers.param_value(ctx, point, key)
  local akey = helpers.param_alias(point, key)

  local val = vs.getprop(ctx.reqmatch, key)

  if val == nil then
    val = vs.getprop(ctx.match, key)
  end

  if val == nil and akey ~= "" then
    val = vs.getprop(ctx.reqmatch, akey)
  end

  if val == nil then
    val = vs.getprop(ctx.reqdata, key)
  end

  if val == nil then
    val = vs.getprop(ctx.data, key)
  end

  if val == nil and akey ~= "" then
    val = vs.getprop(ctx.reqdata, akey)
    if val == nil then
      val = vs.getprop(ctx.data, akey)
    end
  end

  if val == nil and point ~= nil then
    local pl = vs.getpath(point, "args.params")
    if type(pl) == "table" then
      for _, pd in ipairs(pl) do
        if vs.getprop(pd, "name") == key then
          val = helpers.param_default(ctx, key, vs.getprop(pd, "orig"))
          break
        end
      end
    end
  end

  return val
end


-- The client's params option for a parameter, under the model's name for it,
-- else the API's.
---@param ctx ProjectNameContext
---@param name string
---@param orig string?
---@return any
function helpers.param_default(ctx, name, orig)
  local params = optionmod.option(ctx, optionmod.OPTION.params)

  local val = vs.getprop(params, name)

  if val == nil and type(orig) == "string" and orig ~= "" then
    val = vs.getprop(params, orig)
  end

  return val
end


-- A model-names table beside the config it came from.
local model_names_memo = nil


local function tables_in(val)
  return type(val) == "table" and val or {}
end


-- The model's names for each name the API gives a path parameter, sorted,
-- from every point the config declares. Derived once per config.
local function model_names(config)
  if config ~= nil and model_names_memo ~= nil and rawequal(model_names_memo.config, config) then
    return model_names_memo.names
  end

  local found = {}
  for _, entity in pairs(tables_in(vs.getprop(config, "entity"))) do
    for _, op in pairs(tables_in(vs.getprop(entity, "op"))) do
      for _, point in ipairs(tables_in(vs.getprop(op, "points"))) do
        for _, pd in ipairs(tables_in(vs.getpath(point, "args.params"))) do
          local name = vs.getprop(pd, "name")
          local orig = vs.getprop(pd, "orig")
          if type(name) == "string" and name ~= "" and type(orig) == "string" and orig ~= "" then
            found[orig] = found[orig] or {}
            found[orig][name] = true
          end
        end
      end
    end
  end

  local names = {}
  for orig, named in pairs(found) do
    local list = {}
    for name in pairs(named) do
      list[#list + 1] = name
    end
    table.sort(list)
    names[orig] = list
  end

  if config ~= nil then
    model_names_memo = { config = config, names = names }
  end
  return names
end


-- The client's params option for a placeholder of a direct call's path, which
-- has no point to name its parameter: under the first model name the API's
-- name stands for, in sorted order, that the option holds, else the API's.
local function direct_default(ctx, name)
  for _, model in ipairs(model_names(ctx.config)[name] or {}) do
    local val = helpers.param_default(ctx, model)
    if val ~= nil then
      return val
    end
  end
  return helpers.param_default(ctx, name)
end


-- A direct call's path parameters: the call's own, and the client's params
-- option for each other placeholder its path names.
---@param ctx ProjectNameContext
---@param path string
---@param params table?
---@return table<string, any>
function helpers.direct_params(ctx, path, params)
  local out = {}
  for key, val in pairs(params or {}) do
    out[key] = val
  end

  for name in string.gmatch(type(path) == "string" and path or "", "{([^{}/]+)}") do
    if out[name] == nil then
      local val = direct_default(ctx, name)
      if val ~= nil then
        out[name] = val
      end
    end
  end

  return out
end


-- The arguments a point declares in one location, query or header, each as
-- { name, wire, val }: the name it travels under and the value this call
-- passes in its match or else its data. Unlike a path parameter, the entity's
-- stored match and data never supply one.
---@param ctx ProjectNameContext
---@param kind string
---@return { [1]: string, [2]: string, [3]: any }[]
function helpers.call_args(ctx, kind)
  local out = {}
  local defs = ctx.point ~= nil and vs.getpath(ctx.point, "args." .. kind) or nil
  if type(defs) ~= "table" then
    return out
  end
  for _, ad in ipairs(defs) do
    local name = vs.getprop(ad, "name")
    if type(name) == "string" and name ~= "" then
      local wire = vs.getprop(ad, "orig")
      if type(wire) ~= "string" or wire == "" then
        wire = name
      end
      local val = vs.getprop(ctx.reqmatch or {}, name)
      if val == nil then
        val = vs.getprop(ctx.reqdata or {}, name)
      end
      out[#out + 1] = { name = name, wire = wire, val = val }
    end
  end
  return out
end


-- A URL's or a path's route, its query with the ?, and its fragment with the #.
---@param url string
---@return string, string, string
function helpers.part_url(url)
  local route, query, fragment = string.match(url, "^([^?#]*)(%??[^#]*)(.*)$")
  return route, query, fragment
end


-- The caller's cookie pieces with the named cookies removed: a cookie is one
-- ;-delimited piece, whatever its value holds.
---@param header string
---@param names string[]
---@return string[]
function helpers.cookie_keep(header, names)
  local kept = {}
  for piece in string.gmatch(header .. ";", "([^;]*);") do
    local cookie = piece:match("^%s*(.-)%s*$")
    local name = cookie:match("^([^=]*)"):match("^%s*(.-)%s*$")
    if cookie ~= "" and not names[name] then
      kept[#kept + 1] = cookie
    end
  end
  return kept
end


-- ASCII rules, as a field name is ASCII: lower-casing in the string library
-- follows the C locale.
---@param name any
---@return string
function helpers.fold(name)
  return (string.gsub(tostring(name), "[A-Z]", function(c) return string.char(c:byte() + 32) end))
end


---@param headers any
---@param names string[] in lower case
function helpers.drop_headers(headers, names)
  if type(headers) ~= "table" then
    return
  end
  local drop = {}
  for _, name in ipairs(names) do
    drop[name] = true
  end
  for key in pairs(headers) do
    if drop[helpers.fold(key)] then
      headers[key] = nil
    end
  end
end

-- The control of a direct call, with the headers it passes beside it over the control's own.
---@param fetchargs table|nil
---@return table
function helpers.direct_ctrl(fetchargs)
  local ctrl = {}
  for key, val in pairs(helpers.to_map(vs.getprop(fetchargs, "ctrl")) or {}) do
    ctrl[key] = val
  end
  local own = vs.getprop(fetchargs, "headers")
  if type(own) == "table" then
    local headers, names = {}, {}
    for key, val in pairs(helpers.to_map(ctrl.headers) or {}) do
      headers[key] = val
    end
    for key in pairs(own) do
      names[#names + 1] = helpers.fold(key)
    end
    helpers.drop_headers(headers, names)
    for key, val in pairs(own) do
      headers[key] = val
    end
    ctrl.headers = headers
  end
  return ctrl
end


-- The lower-case names of the headers a call passes itself, as a set.
---@param ctx ProjectNameContext
---@return table<string, boolean>
function helpers.own_headers(ctx)
  local own = {}
  for _, arg in ipairs(helpers.call_args(ctx, "header")) do
    if arg.val ~= nil then
      own[helpers.fold(arg.wire)] = true
    end
  end
  local call = type(ctx.ctrl) == "table" and ctx.ctrl.headers or nil
  for name, val in pairs(type(call) == "table" and call or {}) do
    if val ~= false then
      own[helpers.fold(name)] = true
    end
  end
  return own
end


---@param set any
---@return table[]
function helpers.set_schemes(set)
  local out = {}
  local list = type(set) == "table" and set.scheme or nil
  for _, scheme in ipairs(type(list) == "table" and list or {}) do
    if type(scheme) == "table" then
      out[#out + 1] = scheme
    end
  end
  return out
end


---@param ctx ProjectNameContext
---@return table[]
function helpers.config_sets(ctx)
  local sets = type(ctx.config) == "table" and ctx.config.sets or nil
  return type(sets) == "table" and sets or {}
end


-- The lower-case names of the headers the schemes send a credential in.
---@param ctx ProjectNameContext
---@param schemes table[]
---@param lone boolean
---@return string[]
function helpers.scheme_headers(ctx, schemes, lone)
  local asked = lone and optionmod.option(ctx, optionmod.OPTION["auth.name"]) or nil
  local out = {}
  local function add(name)
    if type(name) == "string" and name ~= "" then
      out[#out + 1] = helpers.fold(name)
    end
  end
  for _, scheme in ipairs(schemes) do
    local auth = type(scheme.auth) == "table" and scheme.auth or {}
    if scheme.kind == "hmac" then
      add(type(scheme.hmac) == "table" and scheme.hmac.header or nil)
    elseif (auth["in"] or "header") == "header" then
      add(auth.name)
      add(asked)
    end
  end
  return out
end


-- Beside a credential of the client's, a caller's header under a scheme's name
-- stays only where the call passes it or its scheme lacks a credential.
---@param ctx ProjectNameContext
---@param headers any
---@param own table<string, boolean>
---@param lacking table[]
function helpers.drop_caller_headers(ctx, headers, own, lacking)
  local schemes = helpers.set_schemes(optionmod.declared_set(ctx))
  local lone = #schemes == 1
  local kept = {}
  for _, name in ipairs(helpers.scheme_headers(ctx, lacking, lone)) do
    kept[name] = true
  end
  local names = {}
  for _, each in ipairs({
    helpers.scheme_headers(ctx, helpers.set_schemes(helpers.config_sets(ctx)[1]), false),
    helpers.scheme_headers(ctx, schemes, lone),
  }) do
    for _, name in ipairs(each) do
      if not own[name] and not kept[name] then
        names[#names + 1] = name
      end
    end
  end
  helpers.drop_headers(headers, names)
end


-- A redirect to another origin drops only the headers the registry knows.
---@param ctx ProjectNameContext
function helpers.register_headers(ctx)
  local schemes = helpers.set_schemes(optionmod.declared_set(ctx))
  local named = {}
  for _, name in ipairs(helpers.scheme_headers(ctx, schemes, #schemes == 1)) do
    named[name] = true
  end
  for _, set in ipairs(helpers.config_sets(ctx)) do
    for _, name in ipairs(helpers.scheme_headers(ctx, helpers.set_schemes(set), false)) do
      named[name] = true
    end
  end
  local headers = type(ctx.spec) == "table" and ctx.spec.headers or nil
  for name, val in pairs(type(headers) == "table" and headers or {}) do
    if val ~= false and named[helpers.fold(name)] then
      ctx.utility.clean_add(ctx, vs.stringify(val))
    end
  end
end


-- Whether a comma-separated allow option names the item: whole names, any case.
---@param names any
---@param item any
---@return boolean
function helpers.allowed(names, item)
  if type(item) ~= "string" or item == "" or type(names) ~= "string" then
    return false
  end
  local want = string.upper(item)
  for name in string.gmatch(names, "[^,]+") do
    if string.upper((name:gsub("^%s+", ""):gsub("%s+$", ""))) == want then
      return true
    end
  end
  return false
end


-- The secrets and station features supply the credential at the transport,
-- after the construction check and the auth step. Given an options map, it is
-- read as make_options reads it.
function helpers.secrets_active(options)
  return optionmod.secrets_active({ options = options })
end


return helpers
