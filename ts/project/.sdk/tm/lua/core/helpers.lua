-- ProjectName SDK helpers

local vs = require("utility.struct.struct")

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
  local params = vs.getprop(ctx.options, "params")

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


-- The custom action a call names: `$action` in its own request argument,
-- never in a response.
---@param ctx ProjectNameContext
---@return string?
function helpers.op_action(ctx)
  local op = ctx ~= nil and helpers.to_map(ctx.op) or nil
  local req
  if op ~= nil and op.input == "data" then
    req = helpers.to_map(ctx.reqdata)
  elseif ctx ~= nil then
    req = helpers.to_map(ctx.reqmatch)
  end
  local action = req ~= nil and req["$action"] or nil
  if type(action) == "string" and action ~= "" then
    return action
  end
  return nil
end


-- The keys an operation is looked up and filed by, most specific first:
-- `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
---@param ctx ProjectNameContext
---@return string[]
function helpers.op_keys(ctx)
  local op = ctx ~= nil and helpers.to_map(ctx.op) or {}
  local name = (type(op.name) == "string" and op.name ~= "") and op.name or "_"
  local entity = (type(op.entity) == "string" and op.entity ~= "") and op.entity or nil
  if entity == nil and ctx ~= nil and ctx.entity ~= nil then
    if type(ctx.entity.get_name) == "function" then
      entity = ctx.entity:get_name()
    elseif type(ctx.entity.name) == "string" then
      entity = ctx.entity.name
    end
    if entity == "" then
      entity = nil
    end
  end
  local base = (entity or "_") .. "." .. name
  local action = helpers.op_action(ctx)
  if action == nil then
    return { base, name, "*" }
  end
  return { base .. ":" .. action, base, name, "*" }
end


-- The key a call is filed under where a consumer reads it: the first key,
-- with the caller's action cleaned as a record's `action` field, so a
-- sensitive key name masks it as well as a registered value.
---@param ctx ProjectNameContext
---@return string
function helpers.op_file_key(ctx)
  local keys = helpers.op_keys(ctx)
  local action = helpers.op_action(ctx)
  if action == nil then
    return keys[1]
  end
  local out = ctx.utility.clean(ctx, { action = action })
  local cleaned = type(out) == "table" and out.action or nil
  return keys[2] .. ":" .. (type(cleaned) == "string" and cleaned or action)
end


return helpers
