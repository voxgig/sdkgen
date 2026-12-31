-- ProjectName SDK helpers

local vs = require("utility.struct.struct")
local optionmod = require("utility.option")
local ascii = require("utility.ascii")
local sha = require("utility.sha")
local plainmod = require("utility.plain")

local helpers = {}

local gettime


-- Milliseconds since the epoch. Lua's own clock counts whole seconds, so this
-- is luasocket's where it is installed.
function helpers.now_ms()
  if gettime == nil then
    local ok, socket = pcall(require, "socket")
    gettime = ok and type(socket) == "table" and socket.gettime or os.time
  end
  return math.floor(gettime() * 1000)
end


local draws = 0

-- Bytes of the system's random source. Where it has none to read, a digest of
-- what no other process shares: math.random repeats in a program that seeds
-- it, and in every run of Lua 5.3.
---@param count integer
---@return string
function helpers.random_bytes(count)
  local file = io.open("/dev/urandom", "rb")
  local out = file and file:read(count) or ""
  if file then
    file:close()
  end
  while #out < count do
    draws = draws + 1
    local found, socket = pcall(require, "socket")
    out = out .. sha.sha256(table.concat({ draws, os.time(), os.clock(),
      found and type(socket) == "table" and socket.gettime and socket.gettime() or "",
      tostring({}), tostring(helpers), os.getenv("COMPUTERNAME") or "" }, " "))
  end
  return out:sub(1, count)
end


-- Random bytes as hex digits, never all zeros.
---@param count integer
---@return string
function helpers.random_hex(count)
  while true do
    local hex = helpers.random_bytes(count):gsub(".", function(c)
      return string.format("%02x", c:byte())
    end)
    if hex:find("[^0]") then
      return hex
    end
  end
end


function helpers.to_map(v)
  if type(v) == "table" then
    return v
  end
  return nil
end


-- A copy of a body's values, each table marked as a list or an object where it
-- was. A table with another metatable is handed on as it is.
---@param val any
---@return any
function helpers.copy_value(val)
  local meta = getmetatable(val)
  if type(val) ~= "table" or (meta ~= nil and (type(meta) ~= "table" or meta.__jsontype == nil)) then
    return val
  end
  local out = {}
  for k, v in pairs(val) do
    out[k] = helpers.copy_value(v)
  end
  return setmetatable(out, meta)
end


-- The path of a transform that is one plain path: it reads a value and shapes
-- none, so its reader takes the value as it stands.
---@param form any
---@return string?
function helpers.form_path(form)
  local path = type(form) == "string" and string.match(form, "^`([^`$]+)`$") or nil
  if path == nil or string.find("." .. path .. ".", "..", 1, true) then
    return nil
  end
  return path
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


-- The value a map holds, or nil for a null.
local function held_value(map, key)
  local val = vs.getprop(map, key)
  if plainmod.given(val) then
    return val
  end
  return nil
end


-- The name a call gives an argument: the model's, unless only the other is given.
---@param ctx ProjectNameContext
---@param name string
---@param other string
---@return string
function helpers.given_name(ctx, name, other)
  local function gives(key)
    for _, held in ipairs({ ctx.reqmatch or {}, ctx.reqdata or {}, ctx.match or {}, ctx.data or {} }) do
      if held_value(held, key) ~= nil then
        return true
      end
    end
    return false
  end
  return other ~= "" and not gives(name) and gives(other) and other or name
end


-- The value the call or its entity gives a point's parameter, under its name
-- or the point's alias for it, else the client's default for a declared one.
---@param ctx ProjectNameContext
---@param point table?
---@param key string
---@return any
function helpers.param_value(ctx, point, key)
  local akey = helpers.param_alias(point, key)

  local val = held_value(ctx.reqmatch, key)

  if val == nil then
    val = held_value(ctx.match, key)
  end

  if val == nil and akey ~= "" then
    val = held_value(ctx.reqmatch, akey)
  end

  if val == nil then
    val = held_value(ctx.reqdata, key)
  end

  if val == nil then
    val = held_value(ctx.data, key)
  end

  if val == nil and akey ~= "" then
    val = held_value(ctx.reqdata, akey)
    if val == nil then
      val = held_value(ctx.data, akey)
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

  return plainmod.plain(val)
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
    table.sort(list, ascii.less)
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


-- The names of the {name} placeholders in a text, in order.
---@param text any
---@return string[]
function helpers.path_names(text)
  local names = {}
  for name in (type(text) == "string" and text or ""):gmatch("{([^{}/]+)}") do
    names[#names + 1] = name
  end
  return names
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

  for _, name in ipairs(helpers.path_names(path)) do
    if out[name] == nil then
      local val = direct_default(ctx, name)
      if val ~= nil then
        out[name] = val
      end
    end
  end

  return out
end


---@param point table?
---@param kind string
---@return table[]
function helpers.declared_args(point, kind)
  local defs = point ~= nil and vs.getpath(point, "args." .. kind) or nil
  return type(defs) == "table" and defs or {}
end


-- The query parameter of a name: the one sent under it, else the one the model calls so.
---@param point table?
---@param name string
---@return table?
function helpers.query_arg(point, name)
  for _, field in ipairs({ "orig", "name" }) do
    for _, arg in ipairs(helpers.declared_args(point, "query")) do
      if name == vs.getprop(arg, field) then
        return arg
      end
    end
  end
  return nil
end


-- Whether a binary handle, or an upload session, makes the call.
---@param ctx ProjectNameContext
---@return boolean
function helpers.through_handle(ctx)
  return type(ctx.ctrl) == "table" and ctx.ctrl.transfer ~= nil
end


-- What the entity's match holds for an argument of a call through a handle, by
-- its name or the name it is sent by, unless that is another argument's name.
---@param ctx ProjectNameContext
---@param point table?
---@param arg table
---@return any
local function held_arg(ctx, point, arg)
  if not helpers.through_handle(ctx) then
    return nil
  end
  local held = held_value(ctx.match, vs.getprop(arg, "name"))
  local orig = vs.getprop(arg, "orig")
  if held ~= nil or type(orig) ~= "string" then
    return plainmod.plain(held)
  end
  for _, kind in ipairs({ "params", "query", "header", "cookie" }) do
    for _, one in ipairs(helpers.declared_args(point, kind)) do
      if orig == vs.getprop(one, "name") then
        return nil
      end
    end
  end
  return plainmod.plain(held_value(ctx.match, orig))
end


-- That or, for a query argument, what the client's params option gives.
---@param ctx ProjectNameContext
---@param point table?
---@param kind string
---@param arg table
---@return any
function helpers.handle_arg(ctx, point, kind, arg)
  local held = held_arg(ctx, point, arg)
  if held == nil and kind == "query" and helpers.through_handle(ctx) then
    return helpers.param_default(ctx, vs.getprop(arg, "name"), vs.getprop(arg, "orig"))
  end
  return held
end


-- The arguments a point declares in one location, query or header, each with
-- the name it travels under, the value this call passes in its match or else
-- its data, and whether the entity's match holds that. It gives one only to a
-- call through a binary handle, which takes none of its own; no stored data
-- gives one.
---@param ctx ProjectNameContext
---@param kind string
---@return { name: string, wire: string, val: any, held: boolean }[]
function helpers.call_args(ctx, kind)
  local out = {}
  for _, ad in ipairs(helpers.declared_args(ctx.point, kind)) do
    local name = vs.getprop(ad, "name")
    if type(name) == "string" and name ~= "" then
      local wire = vs.getprop(ad, "orig")
      if type(wire) ~= "string" or wire == "" then
        wire = name
      end
      local val = held_value(ctx.reqmatch or {}, name)
      if val == nil then
        val = held_value(ctx.reqdata or {}, name)
      end
      val = plainmod.plain(val)
      local own = val ~= nil
      if not own then
        val = held_arg(ctx, ctx.point, ad)
      end
      out[#out + 1] = { name = name, wire = wire, val = val, held = not own and val ~= nil }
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


-- The form style of a cookie parameter: a list repeats the name, a map sends
-- its own keys, and every value is percent-encoded.
---@param wire string
---@param val any
---@return string
function helpers.cookie_pair(wire, val)
  local function esc(v)
    return vs.escurl(plainmod.wire_text(v))
  end
  val = plainmod.sent_form(val)
  if type(val) ~= "table" then
    return wire .. "=" .. esc(val)
  end
  local pairs_ = {}
  local entries, listed = plainmod.entries(val)
  for i, entry in ipairs(entries) do
    pairs_[i] = (listed and wire or vs.escurl(entry[1])) .. "=" .. esc(entry[2])
  end
  return table.concat(pairs_, "; ")
end


-- The cookies these headers send, however the header is spelled, less the named ones.
---@param headers any
---@param names string[]
---@return string[]
function helpers.sent_cookies(headers, names)
  local out, less = {}, {}
  for _, name in ipairs(names) do
    less[name] = true
  end
  for _, key in ipairs(type(headers) == "table" and vs.keysof(headers) or {}) do
    if helpers.fold(key) == "cookie" and type(headers[key]) == "string" then
      for _, cookie in ipairs(helpers.cookie_keep(headers[key], less)) do
        out[#out + 1] = cookie
      end
    end
  end
  return out
end


---@param headers table
---@param cookies string[]
function helpers.set_cookies(headers, cookies)
  helpers.drop_headers(headers, { "cookie" })
  if #cookies > 0 then
    headers["cookie"] = table.concat(cookies, "; ")
  end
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
    for key, val in pairs(plainmod.name_map(ctrl.headers) or {}) do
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


-- A name after the place it is sent in. A header's has no case; a cookie's
-- and a query parameter's have one.
---@param where string
---@param name any
---@return string
function helpers.placed(where, name)
  return where .. ":" .. (where == "header" and helpers.fold(name) or tostring(name))
end


---@param pair string
---@return string, string
local function parted(pair)
  local name, value = pair:match("^%s*([^=]-)%s*=%s*(.-)%s*$")
  return name or pair:match("^%s*(.-)%s*$"), value or ""
end


---@param text string
---@return string
local function unescaped(text)
  return (string.gsub(text, "%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end


---@param path any
---@return { [1]: string, [2]: string }[]
local function path_query(path)
  local _, query = helpers.part_url(type(path) == "string" and path or "")
  local out = {}
  for pair in string.gmatch(string.sub(query, 2), "[^&]+") do
    local name, value = parted(pair)
    out[#out + 1] = { unescaped(name), value }
  end
  return out
end


---@return table<string, boolean>
local function names_in(headers, query, path)
  local out = {}
  for name, val in pairs(type(headers) == "table" and headers or {}) do
    if val ~= false then
      out[helpers.placed("header", name)] = true
    end
  end
  for _, cookie in ipairs(helpers.sent_cookies(headers, {})) do
    out[helpers.placed("cookie", (parted(cookie)))] = true
  end
  for name in pairs(type(query) == "table" and query or {}) do
    out[helpers.placed("query", name)] = true
  end
  for _, pair in ipairs(path_query(path)) do
    out[helpers.placed("query", pair[1])] = true
  end
  return out
end


-- The arguments a call gives in its headers or cookies. One that the entity's
-- match holds gives way to the call's own headers.
---@param ctx ProjectNameContext
---@param kind string
---@return { name: string, wire: string, val: any, held: boolean }[]
function helpers.carried_args(ctx, kind)
  local call = type(ctx.ctrl) == "table" and ctx.ctrl.headers or nil
  local own, out = {}, {}
  for name in pairs(type(call) == "table" and call or {}) do
    own[helpers.placed("header", name)] = true
  end
  for _, cookie in ipairs(helpers.sent_cookies(call, {})) do
    own[helpers.placed("cookie", (parted(cookie)))] = true
  end
  for _, arg in ipairs(helpers.call_args(ctx, kind)) do
    if arg.val ~= nil and not (arg.held and own[helpers.placed(kind, arg.wire)]) then
      out[#out + 1] = arg
    end
  end
  return out
end


-- The names a call passes itself, as a set: in its headers, in the header and
-- cookie arguments its operation declares, and in the query of a direct call or
-- of the path. A query argument gives way to the client's credential: the types
-- name it, so a call may pass a placeholder there.
---@param ctx ProjectNameContext
---@return table<string, boolean>
function helpers.own_names(ctx)
  local direct = type(ctx.out) == "table" and ctx.out.direct or {}
  local path = direct.path ~= nil and direct.path or vs.getprop(ctx.point, "orig")
  local own = names_in(type(ctx.ctrl) == "table" and ctx.ctrl.headers or nil, direct.query, path)
  for _, where in ipairs({ "header", "cookie" }) do
    for _, arg in ipairs(helpers.carried_args(ctx, where)) do
      if where == "cookie" then
        for _, cookie in ipairs(helpers.cookie_keep(helpers.cookie_pair(arg.wire, arg.val), {})) do
          own[helpers.placed(where, (parted(cookie)))] = true
        end
      else
        own[helpers.placed(where, arg.wire)] = true
      end
    end
  end
  return own
end


---@param ctx ProjectNameContext
---@return table<string, boolean>
function helpers.sent_names(ctx)
  return names_in(ctx.spec.headers, ctx.spec.query, ctx.spec.path)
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


---@param ctx ProjectNameContext
---@param schemes table[]
---@param lone boolean
---@return string[]
function helpers.scheme_names(ctx, schemes, lone)
  local asked = lone and optionmod.option(ctx, optionmod.OPTION["auth.name"]) or nil
  local out = {}
  local function add(where, name)
    if type(name) == "string" and name ~= "" then
      out[#out + 1] = helpers.placed(where, name)
    end
  end
  for _, scheme in ipairs(schemes) do
    local auth = type(scheme.auth) == "table" and scheme.auth or {}
    if scheme.kind == "hmac" then
      add("header", type(scheme.hmac) == "table" and scheme.hmac.header or nil)
    else
      add(auth["in"] or "header", auth.name)
      add(auth["in"] or "header", asked)
    end
  end
  return out
end


-- The names these sets and the client's own send a credential under.
---@param ctx ProjectNameContext
---@param sets table[]
---@return string[]
function helpers.credential_names(ctx, sets)
  local schemes = helpers.set_schemes(optionmod.declared_set(ctx))
  local out = helpers.scheme_names(ctx, schemes, #schemes == 1)
  for _, set in ipairs(sets) do
    for _, name in ipairs(helpers.scheme_names(ctx, helpers.set_schemes(set), false)) do
      out[#out + 1] = name
    end
  end
  return out
end


-- Beside a credential of the client's, what the caller set under a scheme's
-- name stays only where the call passes it or its scheme lacks a credential.
-- Takes the rest out of the headers, and returns the query parameters that go.
---@param ctx ProjectNameContext
---@param headers any
---@param own table<string, boolean>
---@param lacking table[]
---@return string[]
function helpers.drop_caller(ctx, headers, own, lacking)
  local lone = #helpers.set_schemes(optionmod.declared_set(ctx)) == 1
  local kept = {}
  for _, name in ipairs(helpers.scheme_names(ctx, lacking, lone)) do
    kept[name] = true
  end
  local out = { header = {}, cookie = {}, query = {} }
  for _, name in ipairs(helpers.credential_names(ctx, { helpers.config_sets(ctx)[1] })) do
    local where, bare = string.match(name, "^(%a+):(.*)$")
    if not own[name] and not kept[name] then
      table.insert(out[where], bare)
    end
  end
  helpers.drop_headers(headers, out.header)
  local cookies = helpers.sent_cookies(headers, out.cookie)
  if #cookies < #helpers.sent_cookies(headers, {}) then
    helpers.set_cookies(headers, cookies)
  end
  return out.query
end


---@param ctx ProjectNameContext
---@return fun(where: string, name: any, val: any)
local function named_adder(ctx)
  local named = {}
  for _, name in ipairs(helpers.credential_names(ctx, helpers.config_sets(ctx))) do
    named[name] = true
  end
  return function(where, name, val)
    if val ~= nil and val ~= false and named[helpers.placed(where, name)] then
      ctx.utility.clean_add(ctx, plainmod.wire_text(val))
    end
  end
end

-- A value the caller sends under a scheme's name is a credential: a redirect
-- to another origin and a cleaned copy drop only what the registry knows. A
-- parameter the call does not pass itself may yet give way to what the secrets
-- feature resolves, so that feature registers those it leaves.
---@param ctx ProjectNameContext
---@param own table<string, boolean>
function helpers.register_caller(ctx, own)
  local add = named_adder(ctx)
  local spec = ctx.spec
  for name, val in pairs(type(spec.headers) == "table" and spec.headers or {}) do
    add("header", name, val)
  end
  for _, cookie in ipairs(helpers.sent_cookies(spec.headers, {})) do
    local name, value = parted(cookie)
    add("cookie", name, value)
    add("cookie", name, unescaped(value))
  end
  local resolves = optionmod.feature_option(ctx, "secrets", "active") == true
  for name, val in pairs(type(spec.query) == "table" and spec.query or {}) do
    if not resolves or own[helpers.placed("query", name)] then
      add("query", name, val)
    end
  end
  helpers.register_query(ctx, spec.path, spec.params)
end

-- Registers what the query of a URL or a path carries under a scheme's name.
---@param ctx ProjectNameContext
---@param url string
---@param params? table
function helpers.register_query(ctx, url, params)
  local add = named_adder(ctx)
  for _, pair in ipairs(path_query(url)) do
    local name, value = pair[1], pair[2]
    local param = string.match(value, "^{(.*)}$")
    if param ~= nil then
      add("query", name, vs.getprop(params, param))
    else
      add("query", name, value)
      add("query", name, unescaped(value))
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
  local want = ascii.upper(item)
  for name in string.gmatch(names, "[^,]+") do
    if ascii.upper((name:gsub("^%s+", ""):gsub("%s+$", ""))) == want then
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
