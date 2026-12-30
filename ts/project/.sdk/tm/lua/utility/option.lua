-- ProjectName SDK utility: option

local vs = require("utility.struct.struct")
local schema = require("schema")
local ascii = require("utility.ascii")
local plainmod = require("utility.plain")

local OPTION = schema.OPTION

-- The options whose names the caller chooses.
local NAMED = { "headers", "params", "server.variable" }

-- The struct port's spelling of a JSON null, which a lua table cannot hold as nil.
local NULLMARK = "__NULL__"


local function walk(node, path)
  for key in string.gmatch(path, "[^.]+") do
    if type(node) ~= "table" then
      return nil
    end
    node = node[key]
  end
  return node
end


local function split(path)
  local keys = {}
  for key in string.gmatch(path, "[^.]+") do
    keys[#keys + 1] = key
  end
  return keys
end


-- A map as a caller writes one: not a list, and not an instance of a class.
local function is_map(val)
  if type(val) ~= "table" then
    return false
  end
  local mt = getmetatable(val)
  if mt ~= nil and not (type(mt) == "table" and mt.__jsontype == "object") then
    return false
  end
  return vs.ismap(val)
end


-- Each option in slot order, then what make_options derives, in the slots after.
local ENTRIES = {}
for _, entry in pairs(OPTION) do
  ENTRIES[#ENTRIES + 1] = entry
end
table.sort(ENTRIES, function(a, b) return a.slot < b.slot end)
local SIZE = #ENTRIES


-- The value at an option's path, else the default make_options fills there.
local function given(options, entry)
  if entry == nil or entry.path == nil then
    return nil
  end
  local val = walk(options, entry.path)
  if val == nil and entry.active == true then
    return vs.clone(entry.default)
  end
  return val
end


-- The names an allow option lists, upper-cased, as a set.
local function allow_set(list)
  local set = {}
  if type(list) == "table" then
    for _, name in ipairs(list) do
      if type(name) == "string" then
        local upper = ascii.upper((name:gsub("^%s+", ""):gsub("%s+$", "")))
        if upper ~= "" then
          set[upper] = true
        end
      end
    end
  end
  return set
end


local function allows(set, item)
  return type(item) == "string" and type(set) == "table" and set[ascii.upper(item)] == true
end


-- An option's value as ts writes it into a message: a list joined by commas.
local function listed(val)
  if type(val) ~= "table" then
    return ascii.text(val == nil and "" or val)
  end
  local parts = {}
  for _, v in ipairs(val) do
    parts[#parts + 1] = ascii.text(v)
  end
  return table.concat(parts, ",")
end


local DERIVED = {
  featureorder = { slot = SIZE },
  testmode = { slot = SIZE + 1 },
  set = { slot = SIZE + 2 },
  allowmethod = { slot = SIZE + 3,
    derive = function(options) return allow_set(given(options, OPTION["allow.method"])) end },
  allowop = { slot = SIZE + 4,
    derive = function(options) return allow_set(given(options, OPTION["allow.op"])) end },
  -- A base the caller gave wins over a point's servers; its variables fill theirs.
  server = { slot = SIZE + 5,
    derive = function(options) return { base = true, variable = given(options, OPTION["server.variable"]) } end },
}

-- The slot carrying a kind's credential: Basic's `user`, a signing key's `id`.
local CREDENTIAL_SLOT = {
  apikey = "key", bearer = "token", basic = "user", hmac = "id", client = "token", refresh = "token",
}

-- Each feature's options by the key its source reads, and those keys in slot order.
local FEATURE = {}
local FEATURE_KEYS = {}
for _, entry in ipairs(ENTRIES) do
  if entry.feature ~= nil and entry.key ~= nil then
    if FEATURE[entry.feature] == nil then
      FEATURE[entry.feature] = {}
      FEATURE_KEYS[entry.feature] = {}
    end
    FEATURE[entry.feature][entry.key] = entry
    table.insert(FEATURE_KEYS[entry.feature], entry.key)
  end
end

-- The active options by the path a caller sets them at.
local AT = {}
for _, entry in ipairs(ENTRIES) do
  if entry.active == true then
    AT[entry.path] = entry
  end
end


-- A context built by hand has no table: its options map is read as
-- make_options would read it, else its client's table, else its client's options.
local function untabled(ctx, entry)
  local client = type(ctx) == "table" and ctx.client or nil
  local options = type(ctx) == "table" and ctx.options or nil
  if options == nil and type(client) == "table" then
    local root = type(client.get_root_ctx) == "function" and client:get_root_ctx() or nil
    if type(root) == "table" and type(root.optable) == "table" then
      return root.optable[entry.slot]
    end
    if type(client.options) == "function" then
      options = client:options()
    end
  end
  if entry.derive ~= nil then
    return entry.derive(options)
  end
  if entry.active == false then
    return entry.default
  end
  return given(options, entry)
end


-- An option's value, from the table the client's context carries.
local function option(ctx, entry)
  if entry == nil then
    return nil
  end
  local tbl = type(ctx) == "table" and ctx.optable or nil
  if type(tbl) ~= "table" then
    return untabled(ctx, entry)
  end
  return tbl[entry.slot]
end


local function config_option(ctx, entry)
  local config = type(ctx) == "table" and ctx.config or nil
  return walk(type(config) == "table" and config.options or nil, entry.path)
end


-- The option a caller sets at a path, as the config's `needs` names it.
local function option_at(ctx, path)
  return option(ctx, path ~= nil and AT[path] or nil)
end


-- A feature's option by the key its source reads. The feature need not be in
-- this SDK: one supplied by `extend` has only its place in the feature map.
local function feature_option(ctx, name, key)
  local entry = FEATURE[name] ~= nil and FEATURE[name][key] or nil
  if entry ~= nil then
    return option(ctx, entry)
  end
  local fopts = walk(option(ctx, OPTION.feature), name)
  if type(fopts) ~= "table" then
    return nil
  end
  return fopts[key]
end


local function feature_path(name, key)
  local entry = FEATURE[name] ~= nil and FEATURE[name][key] or nil
  if entry ~= nil then
    return entry.path
  end
  return OPTION.feature.path .. "." .. name .. "." .. key
end


-- A copy of a map with another value at a path it holds one at.
local function replaced(map, path, val)
  local key, rest = string.match(path, "^([^.]+)%.?(.*)$")
  if rest ~= "" then
    val = replaced(map[key], rest, val)
  end
  return plainmod.copied(map, { [key] = val }, false)
end


-- A caller's options, with those names from any form that holds them, and the
-- records that seed the mock as JSON has them. The caller's own maps stay.
---@param options table
---@return table
local function named_options(options)
  local out = options
  for _, id in ipairs(NAMED) do
    local path = OPTION[id] ~= nil and OPTION[id].path or id
    local names = plainmod.name_map(walk(out, path))
    for name, val in pairs(names or {}) do
      names[name] = plainmod.sent_form(val)
    end
    out = names ~= nil and replaced(out, path, names) or out
  end

  local seeds = feature_path("test", "entity")
  local held = walk(out, seeds)
  if type(held) == "table" then
    out = replaced(out, seeds, plainmod.answered(plainmod.plain(held)))
  end
  local list = walk(out, OPTION.feature.path)
  for i, block in ipairs(vs.islist(list) and list or {}) do
    if type(block) == "table" and block.name == "test" and type(block.entity) == "table" then
      local seeded = replaced(block, "entity", plainmod.answered(plainmod.plain(block.entity)))
      list = plainmod.copied(list, { [i] = seeded }, false)
      out = replaced(out, OPTION.feature.path, list)
    end
  end
  return out
end


-- One predicate for the constructor's credential check and the mark a call carries.
local function secrets_active(ctx)
  return feature_option(ctx, "secrets", "active") == true
    or feature_option(ctx, "station", "active") == true
end


-- A copy of a map without the value at a path, and without a map that held only it.
local function without(map, keys, i)
  i = i or 1
  local key = keys[i]
  if not is_map(map) or map[key] == nil then
    return map
  end
  local out = {}
  for k, v in pairs(map) do
    out[k] = v
  end
  local inner = nil
  if i < #keys then
    inner = without(map[key], keys, i + 1)
  end
  if inner == nil or (is_map(inner) and next(inner) == nil) then
    out[key] = nil
  else
    out[key] = inner
  end
  return out
end


-- A copy of a map with a value at a path, making the maps on the way.
local function within(map, keys, val, i)
  i = i or 1
  local out = {}
  if is_map(map) then
    for k, v in pairs(map) do
      out[k] = v
    end
  end
  local key = keys[i]
  if i == #keys then
    out[key] = val
  else
    out[key] = within(out[key], keys, val, i + 1)
  end
  return out
end


-- A feature's options by the keys its source reads, a dotted key as a map
-- member, wherever the records place them.
local function feature_options(ctx, name)
  local set = walk(option(ctx, OPTION.feature), name)
  local out = is_map(set) and set or {}
  local own = FEATURE[name]
  if own ~= nil then
    local prefix = OPTION.feature.path .. "." .. name .. "."
    -- Every path a key replaces goes before any key is placed: a key may be another's path.
    for _, key in ipairs(FEATURE_KEYS[name]) do
      local path = own[key].path
      if string.sub(path, 1, #prefix) == prefix and path ~= prefix .. key then
        out = without(out, split(string.sub(path, #prefix + 1)))
      end
    end
    for _, key in ipairs(FEATURE_KEYS[name]) do
      local val = option(ctx, own[key])
      if val ~= nil then
        out = within(out, split(key), val)
      end
    end
  end
  if out == set then
    local copy = {}
    for k, v in pairs(out) do
      copy[k] = v
    end
    out = copy
  end
  return out
end


-- Each option read once at its path, or its default where it is off, then the derived values.
local function make_option_table(opts, derived)
  local tbl = {}
  for _, entry in ipairs(ENTRIES) do
    if entry.active == true then
      tbl[entry.slot] = walk(opts, entry.path)
    else
      tbl[entry.slot] = vs.clone(entry.default)
    end
  end
  for name, entry in pairs(DERIVED) do
    tbl[entry.slot] = derived[name]
  end
  return tbl
end


-- A value's kind as the table's former forms name it.
local function kind_of(val)
  if val == NULLMARK then
    return "null"
  end
  local t = type(val)
  if t == "table" then
    if vs.islist(val) then
      return "list"
    end
    return is_map(val) and "map" or "other"
  end
  if t == "string" or t == "number" or t == "boolean" then
    return t
  end
  return "other"
end


-- A value of the kind an option's former form took. A map where the options
-- now sit beneath the same path is the former form only with a key of its own.
local function former(val, at, from)
  -- A lua table cannot hold nil, so the null a caller writes is false.
  local kind = (from == "null" and val == false) and "null" or kind_of(val)
  if kind ~= from then
    return false
  end
  if from ~= "map" then
    return true
  end
  local keys = {}
  local prefix = at .. "."
  for _, entry in ipairs(ENTRIES) do
    if entry.active == true and string.sub(entry.path, 1, #prefix) == prefix then
      keys[string.match(string.sub(entry.path, #prefix + 1), "^[^.]+")] = true
    end
  end
  if next(keys) == nil then
    return true
  end
  for key in pairs(val) do
    if not keys[key] then
      return true
    end
  end
  return false
end


-- Where an option set at a former path is set now: each option that names it.
local function moved_to(at)
  local paths = {}
  for _, entry in ipairs(ENTRIES) do
    if entry.active == true then
      for _, was in ipairs(entry.was or {}) do
        if was == at then
          paths[#paths + 1] = entry.path
          break
        end
      end
    end
  end
  table.sort(paths, ascii.less)
  return table.concat(paths, " or ")
end


local function depth(path)
  local _, dots = string.gsub(path, "%.", "")
  return dots + 1
end


-- The refusal for the deepest path a caller set in a former form or path, at
-- all where retired, or as a credential no scheme reads, the first by id of
-- paths as deep: its code, the path, and the words that follow it. A path an
-- active option took over is refused as moved.
local function refused_option(opts)
  local refused = nil
  local function deeper(at)
    return refused == nil or depth(refused.at) < depth(at)
  end
  for _, entry in ipairs(ENTRIES) do
    local earlier = entry.earlier
    if type(earlier) == "table" and deeper(earlier.at)
      and former(walk(opts, earlier.at), earlier.at, earlier.from) then
      refused = { code = earlier.code, at = earlier.at, text = earlier.text }
    end
    for _, at in ipairs(entry.active == true and entry.was or {}) do
      if deeper(at) and walk(opts, at) ~= nil then
        refused = { code = "option_moved", at = at, text = "has moved: set " .. moved_to(at) .. " instead" }
      end
    end
    if entry.retired ~= nil and deeper(entry.path) and walk(opts, entry.path) ~= nil then
      refused = { code = "option_retired", at = entry.path, text = "is retired: " .. tostring(entry.retired) }
    end
    if entry.unused ~= nil then
      local paths = { entry.path }
      for _, at in ipairs(entry.was or {}) do paths[#paths + 1] = at end
      for _, at in ipairs(paths) do
        if deeper(at) and walk(opts, at) ~= nil and moved_to(at) == "" then
          refused = { code = "option_unused", at = at, text = "is not used: " .. tostring(entry.unused) }
        end
      end
    end
  end
  if refused == nil then
    return nil
  end
  return refused.code, refused.at, refused.text
end


-- The client's set whether or not auth is off: the API's first where it is.
local function declared_set(ctx)
  local set = option(ctx, DERIVED.set)
  if type(set) == "table" then
    return set
  end
  local config = type(ctx) == "table" and ctx.config or nil
  local sets = type(config) == "table" and config.sets or nil
  if type(sets) ~= "table" or type(sets[1]) ~= "table" then
    return nil
  end
  return sets[1]
end


-- The set of schemes the client authenticates with: none where auth is off,
-- the API's first for a context built by hand.
local function auth_set(ctx)
  if option(ctx, OPTION["auth.active"]) == false then
    return nil
  end
  return declared_set(ctx)
end


-- The id of the option a slot of a scheme reads; the credential's slot by default.
local function slot_id(scheme, slot)
  if type(scheme) ~= "table" or type(scheme.slot) ~= "table" then
    return nil
  end
  local id = scheme.slot[slot or CREDENTIAL_SLOT[scheme.kind]]
  return type(id) == "string" and id or nil
end


-- A credential's value: what the secrets feature resolved, else the option's.
local function held_option(ctx, id)
  if id == nil then
    return nil
  end
  local client = type(ctx) == "table" and ctx.client or nil
  local features = type(client) == "table" and client.features or nil
  for _, f in ipairs(type(features) == "table" and features or {}) do
    if type(f) == "table" and f.name == "secrets" and type(f.credential) == "function" then
      local held = f:credential(id)
      if type(held) == "string" and held ~= "" then
        return held
      end
      break
    end
  end
  return option(ctx, OPTION[id])
end


-- Unused here, kept for a project's own code: the declared set's first scheme
-- whether or not auth is off.
local function declared_scheme(ctx)
  local set = declared_set(ctx)
  local first = type(set) == "table" and type(set.scheme) == "table" and set.scheme[1] or nil
  if type(first) ~= "table" then
    return nil
  end
  local config = type(ctx) == "table" and ctx.config or nil
  local schemes = type(config) == "table" and config.schemes or nil
  for _, scheme in ipairs(type(schemes) == "table" and schemes or {}) do
    if type(scheme) == "table" and scheme.name == first.name then
      return scheme
    end
  end
  return first
end


local function auth_scheme(ctx)
  if option(ctx, OPTION["auth.active"]) == false then
    return nil
  end
  return declared_scheme(ctx)
end


local function slot_option(ctx, scheme, slot)
  local id = slot_id(scheme, slot)
  if id == nil then
    return nil
  end
  return option(ctx, OPTION[id])
end


return {
  OPTION = OPTION,
  ENTRIES = ENTRIES,
  DERIVED = DERIVED,
  allow_set = allow_set,
  allows = allows,
  auth_scheme = auth_scheme,
  auth_set = auth_set,
  config_option = config_option,
  declared_scheme = declared_scheme,
  declared_set = declared_set,
  feature_option = feature_option,
  feature_options = feature_options,
  feature_path = feature_path,
  held_option = held_option,
  is_map = is_map,
  kind_of = kind_of,
  listed = listed,
  make_option_table = make_option_table,
  named_options = named_options,
  option = option,
  option_at = option_at,
  refused_option = refused_option,
  secrets_active = secrets_active,
  slot_id = slot_id,
  slot_option = slot_option,
  walk = walk,
}
