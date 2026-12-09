-- ProjectName SDK utility: make_options

local vs = require("utility.struct.struct")
local schema = require("schema")
local cleanmod = require("utility.clean")
local sign_digest = require("utility.sign_digest")
local helpers = require("core.helpers")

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

-- The options to scan for secrets. The feature map is keyed by feature
-- names, not field names, so it is scanned as a list: `secrets` must not
-- make every setting of that feature a secret. Entity blocks hold entity
-- settings and seeded records, never a credential, so none is scanned, and
-- nor are rbac's rules, keyed by entity and operation names. The raw scan
-- still sees the feature list form, whose entries each carry `name`.
local function secret_scan(opts, omit)
  local out = {}
  for k, v in pairs(opts) do
    if not omit[k] and k ~= "entity" then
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
  local drop, named = {}, false
  for _, key in ipairs(vs.keysof(spec)) do
    if not key:find("$", 1, true) then
      if given[key] == nil and optional_entry(spec[key]) then
        drop[#drop + 1] = key
      else
        named = true
      end
    end
  end
  if named or spec["`$CHILD`"] ~= nil then
    return drop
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

local function place(auth)
  local where = text(auth, "in")
  return where == "" and "header" or where
end

-- The caller's scheme, else the named server's, else the default server's
-- where the caller gave no base, else the primary.
local function auth_scheme(config, given, suppressed, refuse)
  local schemes = type(config.schemes) == "table" and config.schemes or {}
  if suppressed or #schemes == 0 then
    return nil
  end

  local servers = type(config.servers) == "table" and config.servers or {}
  local server = nil
  if type(given.server) == "string" then
    for _, s in ipairs(servers) do
      if server == nil and text(s, "name") == given.server then server = s end
    end
  elseif text(given, "base") == "" then
    server = servers[1]
  end
  local name = text(given.auth, "scheme")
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
  local own = place(found.auth)
  local primary = place(vs.getpath(config, "options.auth"))
  if text(found, "kind") ~= "hmac" and own ~= primary then
    refuse("scheme_placement", "the auth scheme '" .. name .. "' sends its credential in the " ..
      own .. ", and this client places one in the " .. primary)
  end
  return found
end

---@param ctx ProjectNameContext
---@return table
local function make_options_util(ctx)
  local options = ctx.options or {}

  -- Merge utility overrides from options onto the utility object.
  --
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
  local custom_utils = vs.getprop(options, "utility")
  if type(custom_utils) == "table" then
    local utility = ctx.utility
    if utility ~= nil then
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
  end

  local opts = vs.clone(options)
  if type(opts) ~= "table" then
    opts = {}
  end

  -- A table stores no nil, so `auth = false` is how a caller sends no
  -- credential: held out of validate, then dropped, as prepare_auth reads it.
  local auth_suppressed = type(options) == "table" and options["auth"] == false
  if auth_suppressed then
    opts["auth"] = nil
  end

  local config = ctx.config or {}
  local cfgopts = {}
  local co = config["options"]
  if type(co) == "table" then
    cfgopts = co
  end

  -- The secret registry exists BEFORE validation, fed from the raw input, so
  -- the constructor's own rejection of a mistyped credential is clean too.
  local specclean = type(schema.OPTSPEC) == "table" and schema.OPTSPEC.clean or nil
  local cfgclean = type(cfgopts.clean) == "table" and cfgopts.clean or {}
  local rawclean = type(opts.clean) == "table" and opts.clean or {}
  local cleancfg = cleanmod.make_clean_config(vs.merge({
    {},
    type(specclean) == "table" and vs.clone(specclean) or {},
    vs.clone(cfgclean),
    vs.clone(rawclean),
  }))
  local cleanctx = { cleancfg = cleancfg }
  cleanmod.clean_add_sensitive(cleanctx, secret_scan(opts, { clean = true, extend = true }))
  for _, block in ipairs({ cfgclean, rawclean }) do
    for _, raw in ipairs(cleanmod.splitvalues(block.values)) do
      cleanmod.clean_add(cleanctx, raw)
    end
  end

  -- Feature add-order. options.feature may be given as an ordered LIST of
  -- { name = ..., active = ..., ... } entries (the list position IS the order
  -- in which features are added), or as a { name = {opts} } map. Normalize a
  -- list to a map (so merge/validate/init are unchanged) and remember the
  -- explicit order; a map defaults to test-first so the `test` mock transport
  -- is installed as the base of the transport wrapper chain.
  local featureorder = {}
  if vs.islist(opts.feature) then
    local fmap = {}
    for _, entry in ipairs(opts.feature) do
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
    opts.feature = fmap
  end

  local fdefaults = feature_defaults(config["feature"], opts.feature)
  if fdefaults ~= nil then
    opts.feature = fdefaults
  end

  -- THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
  --
  -- `schema.OPTSPEC` is built from the model: `main.kit.optspec` for
  -- the standard options, plus one entry per feature this target
  -- carries, taken from that feature's own `config.options` /
  -- `config.optspec`. Editing this file to add an option would put it
  -- back where it was — one of twenty hand-maintained copies of a
  -- schema nothing cross-checked — so add it to the model instead and
  -- every ported target validates it.
  --
  -- NOT MUTATED. It is a module-level table shared by every client this
  -- Lua state constructs; anything defaulted below is applied to the
  -- RESULT, never to the spec.
  local optspec = schema.OPTSPEC

  local sdkname = vs.getpath(config, "main.name")
  if type(sdkname) ~= "string" or sdkname == "" then
    sdkname = "SDK"
  end
  local function refuse(code, why)
    error(cleanmod.clean(cleanctx, ctx:make_error(code, sdkname .. ": " .. why)), 0)
  end

  -- The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  local scheme = auth_scheme(config, type(options) == "table" and options or {},
    auth_suppressed, refuse)
  if scheme ~= nil and type(scheme.auth) == "table" then
    local schemed = {}
    for k, v in pairs(cfgopts) do schemed[k] = v end
    schemed.auth = vs.clone(scheme.auth)
    cfgopts = schemed
  end

  -- Preserve system.fetch before merge/validate.
  local sys_fetch = vs.getpath(opts, "system.fetch")

  -- Preserve extend feature INSTANCES before merge/validate, by ORIGINAL
  -- reference (the ts makeOptions keeps the caller's instances too):
  -- merge/validate are data-oriented and would mangle instance tables
  -- carrying functions -- the same reason system.fetch is preserved.
  local extend = nil
  if type(options) == "table" and type(options["extend"]) == "table" then
    extend = options["extend"]
  end

  -- Clone the config side before merging: `config` is a per-Lua-state
  -- singleton (see config_shared), and merge would otherwise use its nested
  -- tables as merge TARGETS — one instance's options (server, headers, ...)
  -- would contaminate every instance constructed after it.
  local cfgentity = cfgopts["entity"]
  local userentity = opts["entity"]
  local split = type(cfgentity) == 'table' and vs.ismap(cfgentity)
    and (userentity == nil or vs.ismap(userentity))

  if split then
    local rest = {}
    for k, v in pairs(cfgopts) do
      if k ~= "entity" then
        rest[k] = v
      end
    end
    cfgopts = rest
    opts["entity"] = nil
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

  local vok, validated = pcall(vs.validate, merged, given_optspec(optspec, merged))
  if not vok then
    error(cleanmod.clean(cleanctx, validated), 0)
  end
  if type(validated) ~= "table" then
    validated = {}
  end
  opts = validated

  if split then
    local entity = copy_data(validated_entity_defaults(cfgentity, optspec["entity"]))
    if userentity ~= nil then
      local picked = {}
      for name, _ in pairs(userentity) do
        picked[name] = cfgentity[name]
      end
      local own = vs.merge({ {}, vs.clone(picked), userentity })
      for name, e in pairs(validate_entities(own, optspec["entity"])) do
        entity[name] = e
      end
    end
    opts["entity"] = entity
  end

  if auth_suppressed then
    opts["auth"] = nil
  end

  local testmode = vs.getpath(opts, "test.active") == true
    or vs.getpath(opts, "feature.test.active") == true

  -- A server named by the caller gives the base URL, unless the caller gave
  -- one, and its own variables' defaults.
  local server = opts.server
  local wanted = type(options) == "table" and options["server"] or nil
  if type(wanted) == "string" then
    local named = nil
    local names = {}
    if type(config["servers"]) == "table" then
      for _, s in ipairs(config["servers"]) do
        if type(s) == "table" and type(s.name) == "string" then
          table.insert(names, s.name)
          if named == nil and s.name == wanted then
            named = s
          end
        end
      end
    end
    if named == nil then
      error(cleanmod.clean(cleanctx, ctx:make_error("server_unknown",
        sdkname .. ": no server is named '" .. wanted .. "': the API declares " ..
        (#names == 0 and "none" or table.concat(names, ", ")))), 0)
    end
    local givenbase = options["base"]
    if type(givenbase) ~= "string" or givenbase == "" then
      opts.base = named.url
    end
    server = named.variables
  end

  -- Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
  -- Every placeholder must resolve to a non-empty value: from the server
  -- variables. A placeholder that resolves to "" is a construction ERROR in
  -- live mode — the URL cannot work — but in test mode substitutes the
  -- deterministic value "test-<name>" so offline tests need no configuration.
  local base = opts.base
  if type(base) == "string" and string.find(base, "{", 1, true) then
    server = type(server) == "table" and server or {}
    opts.base = string.gsub(base, "{([%w_]+)}", function(name)
      local val = server[name]
      if type(val) ~= "string" then
        val = ""
      end
      if val == "" then
        if testmode then
          return "test-" .. name
        end
        error(sdkname .. ": the server variable '" .. name .. "' is required: " ..
          "the API base URL is '" .. base .. "' — pass " ..
          "{ server = { " .. name .. " = \"...\" } } in the SDK options", 0)
      end
      return val
    end)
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
  for _, f in ipairs(extend or {}) do
    if type(f) == "table" and type(f.get_name) == "function" then
      known[f:get_name()] = true
    end
  end
  local fmap = type(opts["feature"]) == "table" and opts["feature"] or {}
  local fnames = {}
  for fname in pairs(fmap) do
    table.insert(fnames, tostring(fname))
  end
  table.sort(fnames)
  for _, fname in ipairs(fnames) do
    local fopts = fmap[fname]
    if not known[fname] and type(fopts) == "table" and fopts["active"] == true then
      error(cleanmod.clean(cleanctx, ctx:make_error("feature_unknown",
        sdkname .. ": no feature is named '" .. fname .. "': the SDK generates " ..
        (#generated == 0 and "none" or table.concat(generated, ", ")))), 0)
    end
  end

  -- Refused without the credential the scheme needs, unless auth is off, the
  -- client is in test mode, or the secrets feature supplies it later.
  local missing = {}
  local credential = scheme ~= nil and type(scheme.credential) == "table"
    and scheme.credential or config["credential"]
  if type(credential) == "table" then
    for _, name in ipairs(credential) do
      local val = opts[name]
      if type(val) ~= "string" or val == "" then
        table.insert(missing, name)
      end
    end
  end
  if #missing > 0 and not auth_suppressed and not testmode and not helpers.secrets_active(opts) then
    error(cleanmod.clean(cleanctx, ctx:make_error("auth_required",
      sdkname .. ": the API requires a credential: set the " .. table.concat(missing, " and ") ..
      " option" .. (#missing > 1 and "s" or "") .. ", or, for a client that calls only " ..
      "endpoints needing no credential, pass auth = false")), 0)
  end

  -- A signing scheme is refused outside test mode without the feature that
  -- signs, and where it needs a digest the signer does not carry.
  if scheme ~= nil then
    local name = text(scheme, "name")
    if type(opts.auth) == "table" then opts.auth.scheme = name end
    if text(scheme, "kind") == "hmac" and not testmode then
      if vs.getpath(opts, "feature.hmac.active") ~= true then
        refuse("hmac_inactive", "the auth scheme '" .. name .. "' signs every request, and " ..
          "the hmac feature that signs " ..
          (type(vs.getpath(config, "feature.hmac")) == "table"
            and "is not active: set feature.hmac.active, or" or "is not in this SDK:") ..
          " choose another scheme with auth.scheme")
      end
      local digest = sign_digest.uncarried(scheme)
      if digest ~= nil then
        error(cleanmod.clean(cleanctx, ctx:make_error("hmac_digest",
          sign_digest.refusal(sdkname, name, digest))), 0)
      end
    end
  end

  -- Restore system.fetch.
  if sys_fetch ~= nil then
    if type(opts["system"]) == "table" then
      opts["system"]["fetch"] = sys_fetch
    else
      opts["system"] = { fetch = sys_fetch }
    end
  end

  -- Restore extend feature instances.
  if extend ~= nil then
    opts["extend"] = extend
  end

  -- Resolve the feature add-order: an explicit list order (above) wins, and
  -- the names it leaves out follow it test-first, then sorted, so the outcome
  -- is deterministic and `test` is the base transport of a map.
  do
    local fmap = opts.feature
    local given = {}
    for _, n in ipairs(featureorder) do
      given[n] = true
    end
    local names = {}
    if type(fmap) == "table" then
      for k, _ in pairs(fmap) do
        if type(k) == "string" and not given[k] then
          table.insert(names, k)
        end
      end
    end
    table.sort(names)
    local has_test = false
    for _, n in ipairs(names) do
      if n == "test" then
        has_test = true
      end
    end
    local rest = names
    if has_test then
      rest = { "test" }
      for _, n in ipairs(names) do
        if n ~= "test" then
          table.insert(rest, n)
        end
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
      local ti = 0
      for i, n in ipairs(rest) do
        if n == "test" then
          ti = i
          break
        end
      end
      table.insert(rest, ti + 1, "station")
    end
    for _, n in ipairs(rest) do
      table.insert(featureorder, n)
    end
  end

  -- Again over the merged result: the config's own defaults can carry one.
  cleanmod.clean_add_sensitive(cleanctx,
    secret_scan(opts, { clean = true, extend = true, __derived__ = true }))

  opts["__derived__"] = { featureorder = featureorder, testmode = testmode,
    scheme = scheme ~= nil and vs.clone(scheme) or nil }

  -- Beside the options, not in them: options_map hands them to callers.
  ctx.cleancfg = cleancfg

  return opts
end

return make_options_util
