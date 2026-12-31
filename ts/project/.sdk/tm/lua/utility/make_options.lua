-- ProjectName SDK utility: make_options

local vs = require("utility.struct.struct")
local schema = require("schema")
local cleanmod = require("utility.clean")
local sign_digest = require("utility.sign_digest")
local option = require("utility.option")
local helpers = require("core.helpers")
local ascii = require("utility.ascii")
local ring = require("utility.ring")

local OPTION = option.OPTION
local walk = option.walk
local is_map = option.is_map
local kind_of = option.kind_of

-- The auth options a scheme sets, by the key after `auth.` in each option's id.
local SCHEME_AUTH = { "prefix", "name" }

-- A credential is one by its record, wherever the model moves it.
local SECRETS = {}

-- The options whose type the spec cannot default: lists and integers.
local TYPED = {}

for _, entry in ipairs(option.ENTRIES) do
  if entry.active == true and entry.secret == true then
    SECRETS[#SECRETS + 1] = entry
  end
  if entry.active == true and entry.default ~= nil then
    TYPED[#TYPED + 1] = entry
  end
end

local CLEAN = { "active", "keys", "values", "mask", "hint", "min" }

local CLEAN_DEFAULTS = cleanmod.clean_defaults()

-- What registration leaves out: the clean settings, wherever the model
-- places them, and the extend instances, which hold their client once added.
local UNSCANNED = { "clean", OPTION.extend.path }
for _, key in ipairs(CLEAN) do
  UNSCANNED[#UNSCANNED + 1] = OPTION["clean." .. key] ~= nil and OPTION["clean." .. key].path
    or "clean." .. key
end


-- An option's value at its path in a map, by its id.
local function read(node, id)
  local entry = OPTION[id]
  return walk(node, entry ~= nil and entry.path or id)
end


-- Sets a value at a path, making the maps absent on the way. A value on the
-- way that is not a map is left for validation to refuse.
local function place(node, path, value)
  local keys = {}
  for key in string.gmatch(path, "[^.]+") do
    keys[#keys + 1] = key
  end
  for i = 1, #keys - 1 do
    if node[keys[i]] == nil then
      node[keys[i]] = {}
    elseif type(node[keys[i]]) ~= "table" or vs.islist(node[keys[i]]) then
      return
    end
    node = node[keys[i]]
  end
  node[keys[#keys]] = value
end


local function drop(node, path)
  local parent, last = node, nil
  for key in string.gmatch(path, "[^.]+") do
    if last ~= nil then
      parent = type(parent) == "table" and parent[last] or nil
    end
    last = key
  end
  if type(parent) == "table" then
    parent[last] = nil
  end
end


-- A copy of a map less the value at a path, copying only the maps on the way.
local function without(map, path)
  local key, rest = string.match(path, "^([^.]+)%.?(.*)$")
  if type(map) ~= "table" or map[key] == nil then
    return map
  end
  local out = {}
  for k, v in pairs(map) do
    out[k] = v
  end
  if rest == "" then
    out[key] = nil
  else
    out[key] = without(map[key], rest)
  end
  return out
end


-- A value as a caller passes it at a path, in the words every target prints:
-- `{ a: { b: value } }`.
local function passed(path, value)
  local keys = {}
  for key in string.gmatch(path, "[^.]+") do
    keys[#keys + 1] = key
  end
  for i = #keys, 1, -1 do
    value = "{ " .. keys[i] .. ": " .. value .. " }"
  end
  return value
end


-- A lua table cannot tell an empty list from an empty map: an empty one
-- where an option's default is a list is the empty list. A feature's
-- defaults are its config's.
local function empty_lists(opts, cfgfeature)
  for _, entry in ipairs(option.ENTRIES) do
    local val = walk(opts, entry.path)
    if entry.active == true and type(val) == "table" and getmetatable(val) == nil
      and next(val) == nil then
      local dflt = entry.default
      if dflt == nil and entry.feature ~= nil and type(cfgfeature) == "table" then
        local own = cfgfeature[entry.feature]
        dflt = walk(type(own) == "table" and own.options or nil,
          string.sub(entry.path, #(OPTION.feature.path .. "." .. entry.feature .. ".") + 1))
      end
      if vs.islist(dflt) then
        place(opts, entry.path, setmetatable({}, { __jsontype = "array" }))
      end
    end
  end
end


-- The over values on base, which it changes: maps merge at every depth, and
-- anything else, a list among them, replaces what is beneath it.
local function overlay(base, over)
  if not is_map(base) or not is_map(over) then
    if over == nil then
      return base
    end
    return over
  end
  for key, val in pairs(over) do
    base[key] = overlay(base[key], val)
  end
  return base
end


-- See the call site in make_options for why this exists.
local function densify_lists(v, seen)
  if type(v) ~= 'table' then
    return v
  end

  seen = seen or {}
  if seen[v] then
    return v
  end
  seen[v] = true

  local count, max, intonly = 0, 0, true
  for k in pairs(v) do
    count = count + 1
    if math.type(k) == 'integer' and 0 < k then
      if k > max then
        max = k
      end
    else
      intonly = false
    end
  end

  -- A hole is the only case worth rebuilding for: every key an integer, and
  -- a highest key past the number of entries.
  if intonly and 0 < count and max > count then
    local out = {}
    for i = 1, max do
      local e = v[i]
      if e == nil then
        out[i] = false
      else
        out[i] = densify_lists(e, seen)
      end
    end
    return out
  end

  for k, e in pairs(v) do
    v[k] = densify_lists(e, seen)
  end
  return v
end


local function plain(block, name)
  if not is_map(block) then
    return block
  end
  local out = {}
  for k, v in pairs(block) do
    if k ~= "entity" and not (name == "rbac" and k == "rules") then
      out[k] = v
    end
  end
  return out
end


-- Registration skips rbac's rules, keyed by entity and op names, the test
-- feature's entity data, and what UNSCANNED names.
local function settings(opts)
  local out = {}
  for k, v in pairs(opts) do
    out[k] = v
  end
  local feature = opts.feature
  if type(feature) == "table" then
    local blocks = {}
    if vs.islist(feature) then
      for i, block in ipairs(feature) do
        blocks[i] = plain(block, type(block) == "table" and block.name or nil)
      end
    else
      for name, block in pairs(feature) do
        blocks[name] = plain(block, name)
      end
    end
    out.feature = blocks
  end
  for _, path in ipairs(UNSCANNED) do
    out = without(out, path)
  end
  return out
end


local function add_secrets(cleanctx, opts)
  for _, entry in ipairs(SECRETS) do
    cleanmod.clean_add_sensitive(cleanctx, walk(opts, entry.path), true)
  end
end


-- Whether a feature starts: its switch may sit outside the feature map.
local function starts(name, dflt, opts, cfgopts)
  local path = option.feature_path(name, "active")
  local on = walk(opts, path)
  if on == nil then
    on = walk(cfgopts, path)
  end
  if on == nil then
    on = dflt["active"]
  end
  return on == true
end


-- The model's options for a feature sit beneath the caller's.
local function feature_defaults(cfgfeature, feature, opts, cfgopts)
  if feature ~= nil and not is_map(feature) then
    return feature
  end
  local out = {}
  for k, v in pairs(feature or {}) do
    out[k] = v
  end
  for name, fdef in pairs(type(cfgfeature) == "table" and cfgfeature or {}) do
    local dflt = type(fdef) == "table" and fdef["options"] or nil
    local given = out[name]
    if is_map(dflt) and not (given == nil and not starts(name, dflt, opts, cfgopts))
      and not (given ~= nil and not is_map(given)) then
      out[name] = overlay(vs.clone(dflt), given)
    end
  end
  if feature == nil and next(out) == nil then
    return feature
  end
  return out
end


-- [`$NOF`, {min = 1}, ..., `$NIL`]: an absent value passes it and stays absent.
local function optional_entry(spec)
  if not vs.islist(spec) then
    return false
  end
  local count = spec[2]
  return spec[1] == "`$NOF`" and spec[#spec] == "`$NIL`" and 2 < #spec
    and vs.ismap(count) and #vs.keysof(count) == 1 and count.min == 1
end

-- An absent value gives no keys. A map spec left with no named key validates
-- as open, unless its `$CHILD` names every given key anyway.
local function unused_optional(spec, given)
  if given == nil then
    given = {}
  end
  if not (vs.ismap(spec) and vs.ismap(given)) then
    return {}
  end
  local drops, named = {}, false
  for _, key in ipairs(vs.keysof(spec)) do
    if not key:find("$", 1, true) then
      if given[key] == nil and optional_entry(spec[key]) then
        drops[#drops + 1] = key
      else
        named = true
      end
    end
  end
  if named or spec["`$CHILD`"] ~= nil then
    return drops
  end
  return {}
end

-- The spec less the optional entries the options leave out, one per set:
-- validating their alternatives is the bulk of a client's construction.
local given_optspecs = {}

local function given_optspec(optspec, opts)
  local top = unused_optional(optspec, opts)
  local named = unused_optional(optspec["feature"], opts["feature"])
  if #top == 0 and #named == 0 then
    return optspec
  end
  local key = table.concat(top, "\0") .. "\1" .. table.concat(named, "\0")
  local spec = given_optspecs[key]
  if spec == nil then
    spec = vs.clone(optspec)
    for _, name in ipairs(top) do
      spec[name] = nil
    end
    for _, name in ipairs(named) do
      spec["feature"][name] = nil
    end
    given_optspecs[key] = spec
  end
  return spec
end


local function text(v, key)
  local found = type(v) == "table" and v[key] or nil
  return type(found) == "string" and found or ""
end

-- Where a caller sets an option, by its id.
local function option_path(id)
  return OPTION[id] ~= nil and OPTION[id].path or id
end


local function schemes_of(set)
  local out = {}
  local list = type(set) == "table" and set.scheme or nil
  for _, scheme in ipairs(type(list) == "table" and list or {}) do
    if type(scheme) == "table" then
      out[#out + 1] = scheme
    end
  end
  return out
end


-- A scheme has what it sends with: every slot's credential, or for a kind
-- that refreshes its token, the token or what refreshes it.
local function scheme_met(scheme, value)
  local slot = type(scheme.slot) == "table" and scheme.slot or {}
  if scheme.kind == "client" then
    return value(slot.token) or (value(slot.id) and value(slot.secret))
  end
  if scheme.kind == "refresh" then
    return value(slot.token) or value(slot.refresh)
  end
  for _, id in pairs(slot) do
    if not value(id) then
      return false
    end
  end
  return true
end


-- A set by its name, its schemes' names joined by + in any order, else the
-- set a declared scheme, or a kind only one scheme has, is sent alone in.
local function named_set(sets, name, refuse)
  local function key(n)
    local parts = {}
    for part in string.gmatch(n .. "+", "([^+]*)%+") do
      parts[#parts + 1] = part
    end
    table.sort(parts, ascii.less)
    return table.concat(parts, "+")
  end
  for _, set in ipairs(sets) do
    if key(name) == key(text(set, "name")) then
      return set
    end
  end

  local declared, kinded, seen = false, {}, {}
  for _, set in ipairs(sets) do
    for _, s in ipairs(schemes_of(set)) do
      if text(s, "name") == name then
        declared = true
      end
      if text(s, "kind") == name and not seen[text(s, "name")] then
        seen[text(s, "name")] = true
        kinded[#kinded + 1] = text(s, "name")
      end
    end
  end
  local scheme = declared and name or (#kinded == 1 and kinded[1] or nil)
  local function holding(names)
    local wanted, out = {}, {}
    for _, n in ipairs(names) do
      wanted[n] = true
    end
    for _, set in ipairs(sets) do
      for _, s in ipairs(schemes_of(set)) do
        if wanted[text(s, "name")] then
          out[#out + 1] = text(set, "name")
          break
        end
      end
    end
    return out
  end

  if scheme ~= nil then
    for _, set in ipairs(sets) do
      local list = schemes_of(set)
      if #list == 1 and text(list[1], "name") == scheme then
        return set
      end
    end
    local sending = holding({ scheme })
    local quoted = {}
    for i, n in ipairs(sending) do
      quoted[i] = "'" .. n .. "'"
    end
    refuse("scheme_unknown", "no set sends the auth scheme '" .. scheme .. "' alone: name " ..
      (#sending == 1 and "the set " or "one of the sets ") .. table.concat(quoted, ", "))
  end

  if #kinded > 1 then
    refuse("scheme_ambiguous", "the API declares " .. #kinded .. " '" .. name ..
      "' schemes: name one of " .. table.concat(holding(kinded), ", "))
  end

  local names = {}
  for _, set in ipairs(sets) do
    if text(set, "name") ~= "" then
      names[#names + 1] = text(set, "name")
    end
  end
  refuse("scheme_unknown", "no auth scheme is named '" .. name .. "': the API declares " ..
    (#names == 0 and "none" or table.concat(names, ", ")))
end


-- The set the caller names, else the named server's, else the default
-- server's where the caller gave no base; else the first set whose every
-- credential has a value, else the first. With it, how it was chosen.
local function auth_set(config, given, opts, cfgopts, refuse)
  local sets = {}
  for _, set in ipairs(type(config.sets) == "table" and config.sets or {}) do
    if type(set) == "table" then
      sets[#sets + 1] = set
    end
  end
  if read(given, "auth.active") == false or #sets == 0 then
    return nil, nil
  end

  local servers = type(config.servers) == "table" and config.servers or {}
  local named = read(given, "server.name")
  local givenbase = read(given, "base")
  local server = nil
  if type(named) == "string" then
    for _, s in ipairs(servers) do
      if server == nil and text(s, "name") == named then server = s end
    end
  elseif type(givenbase) ~= "string" or givenbase == "" then
    server = servers[1]
  end
  local name = read(given, "auth.scheme")
  name = type(name) == "string" and name or ""
  if name == "" and server ~= nil then
    name = text(server, "set") ~= "" and text(server, "set") or text(server, "scheme")
  end
  if name ~= "" then
    return named_set(sets, name, refuse), "name"
  end

  local function value(id)
    if type(id) ~= "string" then
      return false
    end
    local val = walk(opts, option_path(id))
    if val == nil then
      val = walk(cfgopts, option_path(id))
    end
    return type(val) == "string" and val ~= ""
  end
  for _, set in ipairs(sets) do
    local met = true
    for _, s in ipairs(schemes_of(set)) do
      if not scheme_met(s, value) then
        met = false
      end
    end
    if met then
      return set, "met"
    end
  end
  return sets[1], "first"
end


-- A copy of the config's options with the primary's auth options replaced by
-- the scheme's, each at its option's path.
local function scheme_auth(cfgopts, auth)
  local out = vs.clone(cfgopts)
  for _, key in ipairs(SCHEME_AUTH) do
    local path = OPTION["auth." .. key].path
    if auth[key] ~= nil then
      place(out, path, auth[key])
    else
      drop(out, path)
    end
  end
  return out
end


-- The chosen set's exchange in the feature's options, where the model's hold
-- the primary's. A key bound to an option of its own goes to that option.
local function set_exchange(config, cfgopts, set)
  local scheme = nil
  for _, s in ipairs(schemes_of(set)) do
    if scheme == nil and is_map(s.exchange) then
      scheme = s
    end
  end
  local exchange = scheme ~= nil and scheme.exchange or nil
  local secrets = type(config.feature) == "table" and config.feature.secrets or nil
  local fopts = type(secrets) == "table" and secrets.options or nil
  if exchange == nil or not is_map(fopts) then
    return config, cfgopts
  end
  local block = option.feature_path("secrets", "exchange")
  local own = {}
  local placed = cfgopts
  for key, val in pairs(exchange) do
    local bound = key == "scope" and is_map(scheme.slot) and scheme.slot.scope or nil
    local at = type(bound) == "string" and option_path(bound)
      or option.feature_path("secrets", "exchange." .. key)
    if block .. "." .. key == at then
      own[key] = vs.clone(val)
    else
      if placed == cfgopts then
        placed = vs.clone(cfgopts)
      end
      place(placed, at, vs.clone(val))
    end
  end
  local options = {}
  for k, v in pairs(fopts) do
    options[k] = v
  end
  options.exchange = overlay(vs.clone(is_map(fopts.exchange) and fopts.exchange or {}), own)
  local copy = {}
  for k, v in pairs(secrets) do
    copy[k] = v
  end
  copy.options = options
  local feature = {}
  for k, v in pairs(config.feature) do
    feature[k] = v
  end
  feature.secrets = copy
  local out = {}
  for k, v in pairs(config) do
    out[k] = v
  end
  out.feature = feature
  return out, placed
end

-- A key naming a real utility member REPLACES it; anything else is attached
-- as a custom extra. Shelving everything in `custom` - a table nothing reads
-- - made `utility = { fetcher = ... }`, the documented transport seam, a
-- silent no-op here while ts honoured it.
--
-- Option keys are camelCase, as ts spells them; members here are
-- snake_case. Only a PUBLIC name may replace: public utility names carry no
-- underscore, so an underscore means the caller named something of their
-- own - possibly the internal spelling of a real member. `make_error` must
-- stay an extension, or a non-callable would break the error path on the
-- next request.
local function custom_utility(utility, custom_utils)
  if type(custom_utils) ~= "table" or utility == nil then
    return
  end
  for key, val in pairs(custom_utils) do
    local member = nil
    if type(key) == "string" and not key:find("_") then
      member = key:gsub("(%u)", function(c) return "_" .. ascii.lower(c) end)
    end
    if member ~= nil and member ~= "custom" and utility[member] ~= nil then
      utility[member] = val
    else
      utility.custom[key] = val
    end
  end
end


-- The caller's own variables, else the option's own default; never the base URL's.
---@param given table
---@return any
local function own_variables(given)
  local own = read(given, "server.variable")
  local entry = OPTION["server.variable"]
  if own == nil and entry ~= nil and entry.active == true then
    return entry.default
  end
  return own
end


---@param ctx ProjectNameContext
---@return table
local function make_options_util(ctx)
  local options = ctx.options
  if type(options) ~= "table" then
    options = {}
  end
  options = option.named_options(options)
  local given = options

  local config = ctx.config or {}
  local cfgopts = type(config["options"]) == "table" and config["options"] or {}
  local sdkname = vs.getpath(config, "main.name")
  if type(sdkname) ~= "string" or sdkname == "" then
    sdkname = "SDK"
  end

  -- The struct library's clone has no end for a value that holds itself.
  local circular = ring.ring_at(options)
  if circular ~= nil then
    error(ctx:make_error("options_invalid", sdkname .. ": the " .. circular ..
      " option is a circular reference"), 0)
  end
  local opts = vs.clone(options)
  if type(opts) ~= "table" then
    opts = {}
  end

  -- The registry exists BEFORE validation, so rejecting a mistyped credential
  -- is clean too. A setting of another type than its default's is refused
  -- below, and masks nothing meanwhile.
  local cleanopts = {}
  for key, val in pairs(CLEAN_DEFAULTS) do
    cleanopts[key] = val
  end
  for _, layer in ipairs({ cfgopts, opts }) do
    for _, key in ipairs(CLEAN) do
      local val = read(layer, "clean." .. key)
      if val ~= nil and kind_of(val) == kind_of(CLEAN_DEFAULTS[key]) then
        cleanopts[key] = val
      end
    end
  end
  local cleancfg = cleanmod.make_clean_config(cleanopts)
  local cleanctx = { cleancfg = cleancfg }
  cleanmod.clean_add_sensitive(cleanctx, settings(opts))
  for _, node in ipairs({ cfgopts, opts }) do
    for _, raw in ipairs(cleanmod.clean_values(read(node, "clean.values"))) do
      cleanmod.clean_add(cleanctx, raw)
    end
  end

  -- Feature add-order. The feature option may be given as an ordered LIST of
  -- { name = ..., active = ..., ... } entries (the list position IS the order
  -- in which features are added), or as a { name = {opts} } map. Normalize a
  -- list to a map (so merge/validate/init are unchanged) and remember the
  -- explicit order; a map defaults to test-first so the `test` mock transport
  -- is installed as the base of the transport wrapper chain.
  local fpath = OPTION.feature.path
  local featureorder = {}
  local flist = walk(opts, fpath)
  if vs.islist(flist) then
    local fmap = {}
    for _, entry in ipairs(flist) do
      if type(entry) == "table" and entry.name ~= nil then
        local name = entry.name
        local fopts = {}
        for k, v in pairs(entry) do
          if k ~= "name" then
            fopts[k] = v
          end
        end
        fmap[name] = fopts
        table.insert(featureorder, name)
      end
    end
    place(opts, fpath, fmap)
  end
  empty_lists(opts, config["feature"])
  add_secrets(cleanctx, opts)

  local function refuse(code, why)
    error(cleanmod.clean(cleanctx, ctx:make_error(code, sdkname .. ": " .. why)), 0)
  end

  -- Refused before validation: an option in a former form, at a former path,
  -- or retired, naming what to set now.
  local code, at, why = option.refused_option(opts)
  if code ~= nil then
    refuse(code, "the " .. at .. " option " .. why)
  end

  -- Either switch puts the client in test mode; the mock transport is on
  -- unless the caller switched the feature off itself.
  local testpath = option.feature_path("test", "active")
  if read(opts, "test.active") == true and type(config["feature"]) == "table"
    and config["feature"]["test"] ~= nil and walk(opts, testpath) == nil then
    place(opts, testpath, true)
  end

  -- The chosen set's auth options and exchange sit beneath the caller's, as
  -- the primary's do. A set of several schemes places each where the API
  -- declares it.
  local set, by = auth_set(config, given, opts, cfgopts, refuse)
  if set ~= nil then
    local schemes = schemes_of(set)
    local lone = #schemes == 1 and schemes[1] or nil
    if lone == nil then
      for _, key in ipairs(SCHEME_AUTH) do
        local val = read(given, "auth." .. key)
        if val ~= nil and val ~= false and val ~= "" then
          refuse("set_placement", "the auth set '" .. text(set, "name") ..
            "' places each of its schemes where the API declares it, so it takes no " ..
            OPTION["auth." .. key].path .. " option")
        end
      end
      local secretname = walk(opts, option.feature_path("secrets", "name"))
      if type(config.feature) == "table" and config.feature.secrets ~= nil
        and type(secretname) == "string" and secretname ~= "" then
        refuse("secrets_name", "the auth set '" .. text(set, "name") ..
          "' asks the secrets feature for each of its credentials by its option's id, so it takes no " ..
          option.feature_path("secrets", "name") .. " option")
      end
    end
    if lone == nil or type(lone.auth) == "table" then
      cfgopts = scheme_auth(cfgopts, lone ~= nil and lone.auth or {})
    end
    config, cfgopts = set_exchange(config, cfgopts, set)
  end

  local fdefaults = feature_defaults(config["feature"], walk(opts, fpath), opts, cfgopts)
  if fdefaults ~= nil then
    place(opts, fpath, fdefaults)
  end

  custom_utility(ctx.utility, read(opts, "utility"))

  -- THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
  --
  -- `schema.OPTSPEC` is built from the model: the option records for the
  -- standard options, plus one entry per feature this target carries, taken
  -- from that feature's own `config.options` / `config.optspec`. Editing
  -- this file to add an option would put it back where it was — one of
  -- twenty hand-maintained copies of a schema nothing cross-checked — so add
  -- it to the model instead and every ported target validates it.
  --
  -- NOT MUTATED. It is a module-level table shared by every client this
  -- Lua state constructs; anything defaulted below is applied to the
  -- RESULT, never to the spec.
  local optspec = schema.OPTSPEC

  -- validate is data-oriented and would mangle a function or an instance
  -- table carrying functions, so the transport and the extend instances are
  -- kept by the caller's own reference and put back after.
  local fetchpath = OPTION["system.fetch"].path
  local sys_fetch = walk(opts, fetchpath)
  local extpath = OPTION.extend.path
  local extend = walk(given, extpath)
  if type(extend) ~= "table" then
    extend = nil
  end

  -- The config's options are cloned: the overlay keeps a map it does not
  -- replace, and `config` is a per-Lua-state singleton (see config_shared)
  -- that must not carry one client's options into the next.
  local beneath = vs.clone(cfgopts)
  -- A header of the caller's replaces the default of its name in any case.
  local own = read(opts, "headers")
  for name in pairs(is_map(own) and own or {}) do
    helpers.drop_headers(read(beneath, "headers"), { helpers.fold(name) })
  end
  opts = overlay(beneath, opts)
  for _, entry in ipairs(TYPED) do
    if walk(opts, entry.path) == nil then
      place(opts, entry.path, vs.clone(entry.default))
    end
  end

  -- LUA CANNOT STORE NIL, so `{ a, nil, b }` is a table holding keys 1 and 3
  -- and no 2 -- not a sequence. struct classifies it as a MAP and refuses it
  -- against a `list` spec, so a caller's sparse list became an uncatchable
  -- construction error naming the whole option shape, instead of the feature's
  -- own message about the one entry that is wrong.
  --
  -- Densify first: a table whose keys are ALL positive integers is meant as a
  -- list, so walk 1..max and fill each hole with `false`. The hole stays
  -- PRESENT -- dropping it would silently shorten a provider chain, which is
  -- the failure the secrets suite pins -- and `false` is not a table, so the
  -- feature reading it refuses it by its own rule, with its own message.
  opts = densify_lists(opts)
  add_secrets(cleanctx, opts)

  -- Collected, so the message is struct's own, without the place an error adds.
  local verrs = {}
  local vok, validated = pcall(vs.validate, opts, given_optspec(optspec, opts), { errs = verrs })
  if not vok then
    error(cleanmod.clean(cleanctx, validated), 0)
  end
  if #verrs > 0 then
    -- The message quotes the offending value.
    error(cleanmod.clean(cleanctx, ctx:make_error("options_invalid", table.concat(verrs, " | "))), 0)
  end
  if type(validated) ~= "table" then
    validated = {}
  end
  opts = validated

  if sys_fetch ~= nil then
    place(opts, fetchpath, sys_fetch)
  end
  if extend ~= nil then
    place(opts, extpath, extend)
  end

  local authoff = read(opts, "auth.active") == false

  local testmode = read(opts, "test.active") == true
    or read(opts, "feature.test.active") == true

  if not testmode then
    for _, entry in ipairs(option.ENTRIES) do
      -- A feature's option is required only where that feature is active.
      if entry.required == true and (entry.feature == nil
        or option.feature_option({ options = opts }, entry.feature, "active") == true) then
        local val = walk(opts, entry.path)
        if val == nil or val == "" then
          refuse("option_required", "the " .. entry.path .. " option is required")
        end
      end
    end
  end

  -- A server named by the caller gives the base URL, unless the caller gave
  -- one, and its variables' defaults, beneath the caller's.
  local basepath = OPTION.base.path
  local named = read(given, "server.name")
  local givenbase = read(given, "base")
  local variables = read(opts, "server.variable")
  if type(named) == "string" then
    local found = nil
    local names = {}
    if type(config["servers"]) == "table" then
      for _, s in ipairs(config["servers"]) do
        if type(s) == "table" and type(s.name) == "string" then
          table.insert(names, s.name)
          if found == nil and s.name == named then
            found = s
          end
        end
      end
    end
    if found == nil then
      refuse("server_unknown", "no server is named '" .. named .. "': the API declares " ..
        (#names == 0 and "none" or table.concat(names, ", ")))
    end
    if type(givenbase) ~= "string" or givenbase == "" then
      place(opts, basepath, found.url)
    end
    variables = overlay(vs.clone(type(found.variables) == "table" and found.variables or {}),
      read(given, "server.variable"))
    place(opts, OPTION["server.variable"].path, variables)
  end

  -- A templated base URL takes each {name} from the server variables. An
  -- empty value cannot make a working URL, so it fails construction, except
  -- in test mode, where it becomes test-<name>.
  local base = read(opts, "base")
  if type(base) == "string" and string.find(base, "{", 1, true) then
    local vars = is_map(variables) and variables or {}
    place(opts, basepath, (string.gsub(base, "{([%w_]+)}", function(name)
      local val = vars[name]
      if type(val) ~= "string" then
        val = ""
      end
      if val == "" then
        if testmode then
          return "test-" .. name
        end
        refuse("server_var_required", "the server variable '" .. name .. "' is required: " ..
          "the API base URL is '" .. base .. "' — pass " ..
          passed(OPTION["server.variable"].path, "{ " .. name .. ": '...' }") ..
          " in the SDK options")
      end
      return val
    end)))
  end

  -- An active feature is one this SDK generates, or one an extend instance
  -- carries (station's adopt path): the constructor can add no other.
  local generated = {}
  for fname in pairs(type(config["feature"]) == "table" and config["feature"] or {}) do
    table.insert(generated, tostring(fname))
  end
  table.sort(generated, ascii.less)
  local known = {}
  for _, fname in ipairs(generated) do
    known[fname] = true
  end
  local extended = read(opts, "extend")
  for _, f in ipairs(type(extended) == "table" and extended or {}) do
    if type(f) == "table" and type(f.get_name) == "function" then
      known[f:get_name()] = true
    end
  end
  local fmap = walk(opts, fpath)
  fmap = type(fmap) == "table" and fmap or {}
  local fnames = {}
  for fname in pairs(fmap) do
    table.insert(fnames, tostring(fname))
  end
  table.sort(fnames, ascii.less)
  for _, fname in ipairs(fnames) do
    local fopts = fmap[fname]
    if not known[fname] and type(fopts) == "table" and fopts["active"] == true then
      refuse("feature_unknown", "no feature is named '" .. fname .. "': the SDK generates " ..
        (#generated == 0 and "none" or table.concat(generated, ", ")))
    end
  end

  -- Where the project requires its credential, a client is refused without
  -- the chosen set's, unless auth is off, the client is in test mode, or the
  -- secrets or station feature supplies it later. With none chosen, every set
  -- is named.
  local required = {}
  for _, s in ipairs(type(config.sets) == "table" and config.sets or {}) do
    if type(s) == "table" and type(s.credential) == "table" and #s.credential > 0 then
      required[#required + 1] = s
    end
  end
  local credential = {}
  if set ~= nil then
    for _, id in ipairs(type(set.credential) == "table" and set.credential or {}) do
      credential[#credential + 1] = option_path(id)
    end
  elseif type(config["credential"]) == "table" then
    credential = config["credential"]
  end
  local missing = {}
  for _, path in ipairs(credential) do
    local val = walk(opts, path)
    if type(val) ~= "string" or val == "" then
      table.insert(missing, path)
    end
  end
  if #missing > 0 and not authoff and not testmode
    and not option.secrets_active({ options = opts }) then
    local what
    if by == "first" and #required > 1 then
      local each = {}
      for i, s in ipairs(required) do
        local ids = {}
        for j, id in ipairs(s.credential) do
          ids[j] = "`" .. option_path(id) .. "`"
        end
        each[i] = table.concat(ids, " and ")
      end
      what = "set " .. table.concat(each, ", or ")
    else
      what = "set the " .. table.concat(missing, " and ") .. " option" .. (#missing > 1 and "s" or "")
    end
    refuse("auth_required", "the API requires a credential: " .. what ..
      ", or, for a client that calls only endpoints needing no credential, set " ..
      OPTION["auth.active"].path .. " to false")
  end

  -- Where the project requires its credential, a set that signs is refused
  -- outside test mode without the feature that signs. A signer that would
  -- run is refused where it needs a digest it does not carry.
  if set ~= nil and not authoff then
    place(opts, OPTION["auth.scheme"].path, text(set, "name"))
    local signs = nil
    for _, s in ipairs(schemes_of(set)) do
      if signs == nil and text(s, "kind") == "hmac" then
        signs = s
      end
    end
    if signs ~= nil and not testmode then
      local name = text(signs, "name")
      local on = read(opts, "feature.hmac.active") == true
      if type(set.credential) == "table" and #set.credential > 0 and not on then
        refuse("hmac_inactive", "the auth scheme '" .. name .. "' signs every request, and " ..
          "the hmac feature that signs " ..
          (type(walk(config, "feature.hmac")) == "table"
            and "is not active: set " .. option.feature_path("hmac", "active") .. ", or"
            or "is not in this SDK:") ..
          " choose another scheme with " .. OPTION["auth.scheme"].path)
      end
      local digest = on and sign_digest.uncarried(signs) or nil
      if digest ~= nil then
        refuse("hmac_digest", sign_digest.refusal(sdkname, name, digest):sub(#sdkname + 3))
      end
    end
  end

  -- The names an explicit list order leaves out follow it test-first, then
  -- sorted, so the outcome is deterministic and `test` is the base transport
  -- of a map. A feature this SDK generates is placed too where its switch
  -- sits outside the map.
  do
    local ordered = {}
    for _, n in ipairs(featureorder) do
      ordered[n] = true
    end
    local names = {}
    for k, _ in pairs(fmap) do
      if type(k) == "string" and not ordered[k] then
        table.insert(names, k)
      end
    end
    for _, n in ipairs(generated) do
      if fmap[n] == nil and not ordered[n] and read(opts, "feature." .. n .. ".active") == true then
        table.insert(names, n)
      end
    end
    table.sort(names, ascii.less)
    local rest = {}
    for _, n in ipairs(names) do
      if n == "test" then
        table.insert(rest, 1, n)
      else
        table.insert(rest, n)
      end
    end
    -- Station special case, mirroring test's: its transport wrap must
    -- sit immediately outside the base transport (inside every other
    -- transport wrap), so map-form activation hoists it to just after
    -- test - or first, when no test entry exists. Without this the
    -- sorted default would init station last and wrap OUTSIDE the
    -- recording features, turning its wire-truth events into fiction.
    local si = nil
    for i, n in ipairs(rest) do
      if n == "station" then
        si = i
        break
      end
    end
    if si ~= nil then
      table.remove(rest, si)
      table.insert(rest, rest[1] == "test" and 2 or 1, "station")
    end
    for _, n in ipairs(rest) do
      table.insert(featureorder, n)
    end
  end

  -- Beside the options, not in them: options() hands them to callers.
  ctx.cleancfg = cleancfg

  -- Again over the merged result: the config's own defaults can carry one.
  cleanmod.clean_add_sensitive(cleanctx, settings(opts))

  -- Last, once the options are final: each is read here, once, by its path.
  ctx.optable = option.make_option_table(opts, {
    featureorder = featureorder,
    testmode = testmode,
    set = (set ~= nil and not authoff) and vs.clone(set) or nil,
    allowmethod = option.allow_set(read(opts, "allow.method")),
    allowop = option.allow_set(read(opts, "allow.op")),
    server = { base = type(givenbase) == "string" and givenbase ~= "",
      variable = vs.clone(own_variables(given)) },
  })

  return opts
end

return make_options_util
