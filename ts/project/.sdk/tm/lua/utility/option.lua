-- ProjectName SDK utility: option

local vs = require("utility.struct.struct")
local schema = require("schema")

local OPTION = schema.OPTION


local function walk(node, path)
  for key in string.gmatch(path, "[^.]+") do
    if type(node) ~= "table" then
      return nil
    end
    node = node[key]
  end
  return node
end


-- The names a comma-separated allow option lists, upper-cased, as a set.
local function allow_set(names)
  local set = {}
  if type(names) == "string" then
    for name in string.gmatch(names, "[^,]+") do
      local upper = string.upper((name:gsub("^%s+", ""):gsub("%s+$", "")))
      if upper ~= "" then
        set[upper] = true
      end
    end
  end
  return set
end


local function allows(set, item)
  return type(item) == "string" and type(set) == "table" and set[string.upper(item)] == true
end


-- Each option in slot order, then what make_options derives, in the slots after.
local ENTRIES = {}
for _, entry in pairs(OPTION) do
  ENTRIES[#ENTRIES + 1] = entry
end
table.sort(ENTRIES, function(a, b) return a.slot < b.slot end)
local SIZE = #ENTRIES

local DERIVED = {
  featureorder = { slot = SIZE },
  testmode = { slot = SIZE + 1 },
  scheme = { slot = SIZE + 2 },
  allowmethod = { slot = SIZE + 3,
    derive = function(options) return allow_set(walk(options, OPTION["allow.method"].path)) end },
  allowop = { slot = SIZE + 4,
    derive = function(options) return allow_set(walk(options, OPTION["allow.op"].path)) end },
}

-- Each feature's options by the key its source reads.
local FEATURE = {}
for _, entry in ipairs(ENTRIES) do
  if entry.feature ~= nil and entry.key ~= nil then
    FEATURE[entry.feature] = FEATURE[entry.feature] or {}
    FEATURE[entry.feature][entry.key] = entry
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
    if type(client.options_map) == "function" then
      options = client:options_map()
    end
  end
  if entry.derive ~= nil then
    return entry.derive(options)
  end
  if entry.active == false then
    return entry.default
  end
  if entry.path == nil then
    return nil
  end
  return walk(options, entry.path)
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
  return option(ctx, AT[path])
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


-- One predicate for the constructor's credential check and the mark a call
-- carries. Given a context holding only an options map, it reads that map as
-- make_options does.
local function secrets_active(ctx)
  return feature_option(ctx, "secrets", "active") == true
end


-- A feature's options in the shape its own model declares, wherever a project sets them.
local function feature_options(ctx, name)
  local given = walk(option(ctx, OPTION.feature), name)
  local out = {}
  if type(given) == "table" then
    for k, v in pairs(given) do
      out[k] = v
    end
  end
  local own = FEATURE[name]
  if own ~= nil then
    local prefix = OPTION.feature.path .. "." .. name .. "."
    -- Every moved key goes before any is restored, since options may swap paths.
    for key, entry in pairs(own) do
      local path = entry.path
      if string.sub(path, 1, #prefix) == prefix and path ~= prefix .. key then
        out[string.match(string.sub(path, #prefix + 1), "^[^.]+")] = nil
      end
    end
    for _, entry in pairs(own) do
      local val = option(ctx, entry)
      if val ~= nil then
        out[entry.key] = val
      end
    end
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


-- Where a caller set a moved or retired option: the first, by id. Returns
-- the entry, the path it was set at, and whether it moved.
local function refused_option(opts)
  for _, entry in ipairs(ENTRIES) do
    for _, at in ipairs(entry.was or {}) do
      if walk(opts, at) ~= nil then
        return entry, at, true
      end
    end
    if entry.retired ~= nil and walk(opts, entry.path) ~= nil then
      return entry, entry.path, false
    end
  end
  return nil
end


return {
  OPTION = OPTION,
  ENTRIES = ENTRIES,
  DERIVED = DERIVED,
  allow_set = allow_set,
  allows = allows,
  config_option = config_option,
  feature_option = feature_option,
  feature_options = feature_options,
  feature_path = feature_path,
  make_option_table = make_option_table,
  option = option,
  option_at = option_at,
  refused_option = refused_option,
  secrets_active = secrets_active,
  walk = walk,
}
