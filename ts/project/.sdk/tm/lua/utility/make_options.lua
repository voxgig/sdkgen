-- ProjectName SDK utility: make_options

local vs = require("utility.struct.struct")
local schema = require("schema")
local cleanmod = require("utility.clean")
local sign_digest = require("utility.sign_digest")
local option = require("utility.option")

local OPTION = option.OPTION
local walk = option.walk

local CLEAN = { "active", "keys", "values", "mask", "hint", "min" }

-- The auth options a scheme sets, by the key after `auth.` in each option's id.
local SCHEME_AUTH = { "prefix", "basic", "in", "name" }

-- A credential is one by its record, wherever the model moves it.
local SECRET_OPTIONS = {}
for _, entry in ipairs(option.ENTRIES) do
  if entry.active == true and entry.secret == true then
    SECRET_OPTIONS[#SECRET_OPTIONS + 1] = entry
  end
end

-- What the key-name pass leaves out: the clean settings, wherever the model
-- places them, and the extend instances, which hold their client once added.
local UNSCANNED = { "clean", OPTION.extend.path }
for _, key in ipairs(CLEAN) do
  UNSCANNED[#UNSCANNED + 1] = OPTION["clean." .. key].path
end


-- An option's value at its path in a map, by its id.
local function read(node, id)
  local entry = OPTION[id]
  return walk(node, entry ~= nil and entry.path or id)
end


-- Sets a value at a path, making the maps on the way.
local function place(node, path, value)
  local keys = {}
  for key in string.gmatch(path, "[^.]+") do
    keys[#keys + 1] = key
  end
  for i = 1, #keys - 1 do
    if type(node[keys[i]]) ~= "table" then
      node[keys[i]] = {}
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


-- A value as a caller passes it at a path: `{ a = { b = value } }`.
local function passed(path, value)
  local keys = {}
  for key in string.gmatch(path, "[^.]+") do
    keys[#keys + 1] = key
  end
  for i = #keys, 1, -1 do
    value = "{ " .. keys[i] .. " = " .. value .. " }"
  end
  return value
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

local function plain(settings, name)
  if type(settings) ~= "table" then
    return settings
  end
  local out = {}
  for k, v in pairs(settings) do
    if k ~= "entity" and not (name == "rbac" and k == "rules") then
      out[k] = v
    end
  end
  return out
end

-- The options to scan for secrets by key name. The feature map is keyed by
-- feature names, not field names, so it is scanned as a list: `secrets`
-- must not make every setting of that feature a secret. Entity blocks hold
-- entity settings and seeded records, never a credential, so none is
-- scanned, and nor are rbac's rules, keyed by entity and operation names.
-- The raw scan still sees the feature list form, whose entries each carry
-- `name`.
local function settings(opts)
  local out = {}
  for k, v in pairs(opts) do
    if k ~= "entity" then
      if k == "feature" and type(v) == "table" then
        local list = {}
        for fname, fopts in pairs(v) do
          local name = type(fname) == "string" and fname or
            (type(fopts) == "table" and fopts.name or nil)
          list[#list + 1] = plain(fopts, name)
        end
        v = list
      elseif k == "test" then
        v = plain(v, nil)
      end
      out[k] = v
    end
  end
  for _, path in ipairs(UNSCANNED) do
    out = without(out, path)
  end
  return out
end

local function add_secrets(cleanctx, opts)
  for _, entry in ipairs(SECRET_OPTIONS) do
    cleanmod.clean_add_sensitive(cleanctx, walk(opts, entry.path), true)
  end
end

-- The clean settings a map holds, by key, each read at its option's path.
local function clean_layer(node)
  local out = {}
  for _, key in ipairs(CLEAN) do
    local val = read(node, "clean." .. key)
    if val ~= nil then
      out[key] = val
    end
  end
  return out
end

local function copy_data(v)
  if type(v) ~= 'table' then
    return v
  end
  local out = {}
  for k, e in pairs(v) do
    out[k] = copy_data(e)
  end
  return setmetatable(out, getmetatable(v))
end

-- struct's lua getprop scans every key of the parent to classify it, so
-- validating a map of n entities costs n^2. Each entity entry validates on its
-- own, and the config's entries are fixed for this Lua state: validate them
-- once, and per client only the entries the caller passes.
local entity_defaults_src = nil
local entity_defaults = nil

local function validate_entities(entities, spec)
  local out = vs.validate({ entity = densify_lists(entities) }, { entity = spec })
  if type(out) == 'table' and type(out.entity) == 'table' then
    return out.entity
  end
  return {}
end

local function validated_entity_defaults(cfgentity, spec)
  if entity_defaults_src ~= cfgentity then
    entity_defaults = validate_entities(vs.clone(cfgentity), spec)
    entity_defaults_src = cfgentity
  end
  return entity_defaults
end

-- The model's options for a feature sit beneath the caller's, key by key: a
-- key the caller sets replaces the default whole, so a list is never merged.
local function feature_defaults(cfgfeature, feature)
  if feature ~= nil and type(feature) ~= "table" then
    return nil
  end
  local out = {}
  for k, v in pairs(feature or {}) do
    out[k] = v
  end
  local changed = false
  for name, fdef in pairs(type(cfgfeature) == "table" and cfgfeature or {}) do
    local dflt = type(fdef) == "table" and fdef["options"] or nil
    local given = out[name]
    if type(dflt) == "table" and (given ~= nil or dflt["active"] == true)
      and (given == nil or type(given) == "table") then
      local merged = vs.clone(dflt)
      for k, v in pairs(given or {}) do
        merged[k] = v
      end
      out[name] = merged
      changed = true
    end
  end
  if not changed then
    return nil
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

local function given_optspec(optspec, merged)
  local top = unused_optional(optspec, merged)
  local named = unused_optional(optspec["feature"], merged["feature"])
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

local function where(auth)
  local at = text(auth, "in")
  return at == "" and "header" or at
end

-- The caller's scheme, else the named server's, else the default server's
-- where the caller gave no base, else the primary.
local function auth_scheme(config, given, suppressed, refuse)
  local schemes = type(config.schemes) == "table" and config.schemes or {}
  if suppressed or #schemes == 0 then
    return nil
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
  if name == "" and server ~= nil then name = text(server, "scheme") end
  if name == "" then
    return schemes[1]
  end

  -- A declared name, else a kind exactly one scheme has.
  local found, kinded = nil, {}
  for _, s in ipairs(schemes) do
    if found == nil and text(s, "name") == name then found = s end
    if text(s, "kind") == name then table.insert(kinded, s) end
  end
  if found == nil and #kinded == 1 then found = kinded[1] end
  if found == nil then
    local names = {}
    for _, s in ipairs(#kinded > 1 and kinded or schemes) do
      if text(s, "name") ~= "" then table.insert(names, text(s, "name")) end
    end
    if #kinded > 1 then
      refuse("scheme_ambiguous", "the API declares " .. #kinded .. " '" .. name ..
        "' schemes: name one of " .. table.concat(names, ", "))
    end
    refuse("scheme_unknown", "no auth scheme is named '" .. name .. "': the API declares " ..
      (#names == 0 and "none" or table.concat(names, ", ")))
  end

  -- prepare_auth places a credential where the primary scheme does, and nowhere else.
  local own = where(found.auth)
  local primary = read(config.options, "auth.in")
  primary = (type(primary) == "string" and primary ~= "") and primary or "header"
  if text(found, "kind") ~= "hmac" and own ~= primary then
    refuse("scheme_placement", "the auth scheme '" .. name .. "' sends its credential in the " ..
      own .. ", and this client places one in the " .. primary)
  end
  return found
end

-- A copy of the config's options with the primary's auth options replaced by
-- the scheme's, each at its option's path.
local function scheme_auth(cfgopts, auth)
  local out = vs.clone(cfgopts)
  place(out, OPTION.auth.path, {})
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
      member = key:gsub("(%u)", function(c) return "_" .. c:lower() end)
    end
    if member ~= nil and member ~= "custom" and utility[member] ~= nil then
      utility[member] = val
    else
      utility.custom[key] = val
    end
  end
end


---@param ctx ProjectNameContext
---@return table
local function make_options_util(ctx)
  local options = ctx.options
  if type(options) ~= "table" then
    options = {}
  end

  -- A table stores no nil, so `auth = false` is how a caller sends no
  -- credential: held out of validate, then dropped, as prepare_auth reads it.
  local authpath = OPTION.auth.path
  local auth_suppressed = walk(options, authpath) == false

  local opts = vs.clone(options)
  if type(opts) ~= "table" then
    opts = {}
  end
  if auth_suppressed then
    drop(opts, authpath)
  end

  local config = ctx.config or {}
  local cfgopts = type(config["options"]) == "table" and config["options"] or {}
  local sdkname = vs.getpath(config, "main.name")
  if type(sdkname) ~= "string" or sdkname == "" then
    sdkname = "SDK"
  end
  local given = options

  -- The secret registry exists BEFORE validation, fed from the raw input, so
  -- the constructor's own rejection of a mistyped credential is clean too.
  -- An absent setting is left out, or merge would erase the defaults.
  local cleancfg = cleanmod.make_clean_config(vs.merge({
    {}, clean_layer(schema.OPTSPEC), vs.clone(clean_layer(cfgopts)), clean_layer(opts),
  }))
  local cleanctx = { cleancfg = cleancfg }
  cleanmod.clean_add_sensitive(cleanctx, settings(opts))
  for _, node in ipairs({ cfgopts, opts }) do
    for _, raw in ipairs(cleanmod.splitvalues(read(node, "clean.values"))) do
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
  add_secrets(cleanctx, opts)

  local function refuse(code, why)
    error(cleanmod.clean(cleanctx, ctx:make_error(code, sdkname .. ": " .. why)), 0)
  end

  -- Refused before validation: a moved or retired option, naming where it is set now.
  local refused, at, moved = option.refused_option(opts)
  if refused ~= nil then
    if moved then
      refuse("option_moved", "the " .. at .. " option has moved: set " .. refused.path .. " instead")
    end
    refuse("option_retired", "the " .. at .. " option is retired" ..
      (refused.retired == "" and "" or ": " .. tostring(refused.retired)))
  end

  local fdefaults = feature_defaults(config["feature"], walk(opts, fpath))
  if fdefaults ~= nil then
    place(opts, fpath, fdefaults)
  end

  -- The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  local scheme = auth_scheme(config, given, auth_suppressed, refuse)
  if scheme ~= nil and type(scheme.auth) == "table" then
    cfgopts = scheme_auth(cfgopts, scheme.auth)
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

  -- merge/validate are data-oriented and would mangle a function or an
  -- instance table carrying functions, so the transport and the extend
  -- instances are kept by the caller's own reference and put back after.
  local fetchpath = OPTION["system.fetch"].path
  local sys_fetch = walk(opts, fetchpath)
  local extpath = OPTION.extend.path
  local extend = walk(given, extpath)
  if type(extend) ~= "table" then
    extend = nil
  end

  -- Clone the config side before merging: `config` is a per-Lua-state
  -- singleton (see config_shared), and merge would otherwise use its nested
  -- tables as merge TARGETS — one instance's options (server, headers, ...)
  -- would contaminate every instance constructed after it.
  local entpath = OPTION.entity.path
  local cfgentity = walk(cfgopts, entpath)
  local userentity = walk(opts, entpath)
  local split = type(cfgentity) == 'table' and vs.ismap(cfgentity)
    and (userentity == nil or vs.ismap(userentity))

  if split then
    cfgopts = without(cfgopts, entpath)
    drop(opts, entpath)
  end

  local merged = vs.merge({ {}, vs.clone(cfgopts), opts })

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
  merged = densify_lists(merged)
  add_secrets(cleanctx, merged)

  -- Collected, so the message is struct's own, without the place an error adds.
  local verrs = {}
  local vok, validated = pcall(vs.validate, merged, given_optspec(optspec, merged), { errs = verrs })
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

  if split then
    local entspec = walk(optspec, entpath)
    local entity = copy_data(validated_entity_defaults(cfgentity, entspec))
    if userentity ~= nil then
      local picked = {}
      for name, _ in pairs(userentity) do
        picked[name] = cfgentity[name]
      end
      local own = vs.merge({ {}, vs.clone(picked), userentity })
      for name, e in pairs(validate_entities(own, entspec)) do
        entity[name] = e
      end
    end
    place(opts, entpath, entity)
  end

  if sys_fetch ~= nil then
    place(opts, fetchpath, sys_fetch)
  end
  if extend ~= nil then
    place(opts, extpath, extend)
  end

  -- Restore the suppression the optspec default would otherwise erase.
  if auth_suppressed then
    drop(opts, authpath)
  end

  local testmode = read(opts, "test.active") == true
    or read(opts, "feature.test.active") == true

  if not testmode then
    for _, entry in ipairs(option.ENTRIES) do
      if entry.required == true then
        local val = walk(opts, entry.path)
        if val == nil or val == "" then
          refuse("option_required", "the " .. entry.path .. " option is required")
        end
      end
    end
  end

  -- A server named by the caller gives the base URL, unless the caller gave
  -- one, and its own variables' defaults.
  local basepath = OPTION.base.path
  local named = read(given, "server.name")
  local givenbase = read(given, "base")
  local server = read(opts, "server.name")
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
    server = found.variables
  end

  -- Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
  -- Every placeholder must resolve to a non-empty value: from the server
  -- variables. A placeholder that resolves to "" is a construction ERROR in
  -- live mode — the URL cannot work — but in test mode substitutes the
  -- deterministic value "test-<name>" so offline tests need no configuration.
  local base = read(opts, "base")
  if type(base) == "string" and string.find(base, "{", 1, true) then
    server = type(server) == "table" and server or {}
    place(opts, basepath, (string.gsub(base, "{([%w_]+)}", function(name)
      local val = server[name]
      if type(val) ~= "string" then
        val = ""
      end
      if val == "" then
        if testmode then
          return "test-" .. name
        end
        error(cleanmod.clean(cleanctx, ctx:make_error("server_var_required",
          sdkname .. ": the server variable '" .. name .. "' is required: " ..
          "the API base URL is '" .. base .. "' — pass " ..
          passed(OPTION["server.name"].path, "{ " .. name .. " = \"...\" }") ..
          " in the SDK options")), 0)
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
  table.sort(generated)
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
  table.sort(fnames)
  for _, fname in ipairs(fnames) do
    local fopts = fmap[fname]
    if not known[fname] and type(fopts) == "table" and fopts["active"] == true then
      refuse("feature_unknown", "no feature is named '" .. fname .. "': the SDK generates " ..
        (#generated == 0 and "none" or table.concat(generated, ", ")))
    end
  end

  -- Refused without the credential the scheme needs, unless auth is off, the
  -- client is in test mode, or the secrets feature supplies it later.
  local missing = {}
  local credential = scheme ~= nil and type(scheme.credential) == "table"
    and scheme.credential or config["credential"]
  if type(credential) == "table" then
    for _, path in ipairs(credential) do
      local val = walk(opts, path)
      if type(val) ~= "string" or val == "" then
        table.insert(missing, path)
      end
    end
  end
  if #missing > 0 and not auth_suppressed and not testmode
    and not option.secrets_active({ options = opts }) then
    refuse("auth_required", "the API requires a credential: set the " ..
      table.concat(missing, " and ") .. " option" .. (#missing > 1 and "s" or "") ..
      ", or, for a client that calls only endpoints needing no credential, pass " ..
      authpath .. " = false")
  end

  -- A signing scheme is refused outside test mode without the feature that
  -- signs, and where it needs a digest the signer does not carry.
  if scheme ~= nil and not auth_suppressed then
    local name = text(scheme, "name")
    place(opts, OPTION["auth.scheme"].path, name)
    if text(scheme, "kind") == "hmac" and not testmode then
      if read(opts, "feature.hmac.active") ~= true then
        refuse("hmac_inactive", "the auth scheme '" .. name .. "' signs every request, and " ..
          "the hmac feature that signs " ..
          (type(walk(config, "feature.hmac")) == "table"
            and "is not active: set " .. option.feature_path("hmac", "active") .. ", or"
            or "is not in this SDK:") ..
          " choose another scheme with " .. OPTION["auth.scheme"].path)
      end
      local digest = sign_digest.uncarried(scheme)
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
    table.sort(names)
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

  -- Beside the options, not in them: options_map hands them to callers.
  ctx.cleancfg = cleancfg

  -- Again over the merged result: the config's own defaults can carry one.
  cleanmod.clean_add_sensitive(cleanctx, settings(opts))

  -- Last, once the options are final: each is read here, once, by its path.
  ctx.optable = option.make_option_table(opts, {
    featureorder = featureorder,
    testmode = testmode,
    scheme = (scheme ~= nil and not auth_suppressed) and vs.clone(scheme) or nil,
    allowmethod = option.allow_set(read(opts, "allow.method")),
    allowop = option.allow_set(read(opts, "allow.op")),
  })

  return opts
end

return make_options_util
