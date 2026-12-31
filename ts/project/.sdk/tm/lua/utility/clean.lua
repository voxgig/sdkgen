-- ProjectName SDK utility: clean
--
-- Everything that leaves the pipeline passes through clean; inside it data
-- stays raw, so a hook can still read the header it must add to. The lua
-- port of tm/ts/src/utility/CleanUtility.ts.

local json = require("dkjson")
local media = require("utility.media")
local binary = require("utility.binary")
local ascii = require("utility.ascii")
local ring = require("utility.ring")
local vs = require("utility.struct.struct")

local MAXDEPTH = 32
local CIRCULAR = "[circular]"

-- The key of what stands in for a body of bytes; its value is the kind.
local BINARY = "binary$"

-- The schema's own default, for a context that reaches clean before any
-- options exist (the raw template tree has no generated schema to read).
local DEFAULT_KEYS = {
  "key", "secret", "token", "refresh", "password", "passwd", "authorization", "cookie",
  "credential", "signature",
}

local B64_ALPHABET =
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"


local function base64(text)
  local out = {}
  local size = #text
  local index = 1

  while index <= size do
    local rest = size - index + 1
    local a = string.byte(text, index)
    local b = string.byte(text, index + 1) or 0
    local c = string.byte(text, index + 2) or 0
    local word = (a << 16) | (b << 8) | c

    local chunk = {}
    for shift = 18, 0, -6 do
      local at = (word >> shift) & 0x3f
      chunk[#chunk + 1] = string.sub(B64_ALPHABET, at + 1, at + 1)
    end

    if rest == 1 then
      chunk[3] = "="
      chunk[4] = "="
    elseif rest == 2 then
      chunk[4] = "="
    end

    out[#out + 1] = table.concat(chunk)
    index = index + 3
  end

  return table.concat(out)
end


-- encodeURIComponent: everything but the RFC 3986 unreserved set and !*'().
local function percent_encode(text)
  return (string.gsub(text, "[^%w%-_%.~!%*'%(%)]", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end


local function json_escape(text)
  local ok, encoded = pcall(json.encode, text)
  if ok and type(encoded) == "string" and #encoded >= 2 then
    return string.sub(encoded, 2, -2)
  end
  return text
end


local function normkey(key)
  return (string.gsub(ascii.lower(tostring(key)), "[-_]", ""))
end


local function clean_values(values)
  local out = {}
  if type(values) == "table" then
    for _, v in ipairs(values) do
      if type(v) == "string" then
        out[#out + 1] = v
      end
    end
  end
  return out
end


-- The names a list of keys gives, each as a key is compared.
local function clean_keys(keys)
  local out = {}
  for _, key in ipairs(clean_values(keys)) do
    local k = normkey(key)
    if k ~= "" then
      out[#out + 1] = k
    end
  end
  return out
end


local function count(val, dflt)
  if type(val) ~= "number" or val ~= math.floor(val) or val < 0 or val == math.huge then
    return dflt
  end
  return math.tointeger(val) or dflt
end


-- Each clean setting's default: the table's where the spec holds a type, else the spec's.
local function clean_defaults()
  local ok, schema = pcall(require, "schema")
  if not (ok and type(schema) == "table" and type(schema.OPTION) == "table") then
    return { keys = DEFAULT_KEYS }
  end
  local out = {}
  for _, key in ipairs({ "active", "keys", "values", "mask", "hint", "min" }) do
    local entry = schema.OPTION["clean." .. key]
    if entry ~= nil and entry.default ~= nil then
      out[key] = entry.default
    else
      local node = schema.OPTSPEC
      for part in string.gmatch(entry ~= nil and entry.path or "clean." .. key, "[^.]+") do
        node = type(node) == "table" and node[part] or nil
      end
      out[key] = node
    end
  end
  return out
end


---@param cleanopts table?
---@return table
local function make_clean_config(cleanopts)
  local opts = type(cleanopts) == "table" and cleanopts or {}
  return {
    active = opts.active ~= false,
    keys = clean_keys(opts.keys),
    values = {},
    mask = type(opts.mask) == "string" and opts.mask or "[redacted]",
    hint = count(opts.hint, 0),
    min = math.max(1, count(opts.min, 4)),
  }
end


-- A context without a registry (make_error accepts a bare one) still masks
-- by the defaults.
local function clean_config(ctx)
  if type(ctx) == "table" and type(ctx.cleancfg) == "table"
    and type(ctx.cleancfg.values) == "table"
  then
    return ctx.cleancfg
  end
  return make_clean_config(clean_defaults())
end


local function contains(list, value)
  for _, v in ipairs(list) do
    if v == value then
      return true
    end
  end
  return false
end


-- The encoded forms a value travels in.
local function forms(value)
  local out = { value }
  for _, form in ipairs({ base64(value), percent_encode(value), json_escape(value) }) do
    if form ~= "" and not contains(out, form) then
      out[#out + 1] = form
    end
  end
  return out
end


---@param ctx ProjectNameContext?
---@param value any
local function clean_add_util(ctx, value)
  local cfg = clean_config(ctx)
  if type(value) ~= "string" or #value < cfg.min then
    return
  end
  local changed = false
  for _, form in ipairs(forms(value)) do
    if #form >= cfg.min and not contains(cfg.values, form) then
      cfg.values[#cfg.values + 1] = form
      changed = true
    end
  end
  if changed then
    table.sort(cfg.values, function(a, b) return #a > #b end)
  end
end


local function mask_value(cfg, value)
  if 0 < cfg.hint and #value > 2 * cfg.hint then
    return cfg.mask .. string.sub(value, -cfg.hint)
  end
  return cfg.mask
end


local function replace_all(text, needle, repl)
  local out = {}
  local start = 1
  while true do
    local i, j = string.find(text, needle, start, true)
    if i == nil then
      break
    end
    out[#out + 1] = string.sub(text, start, i - 1)
    out[#out + 1] = repl
    start = j + 1
  end
  out[#out + 1] = string.sub(text, start)
  return table.concat(out)
end


local function clean_string(cfg, text)
  local out = text
  for _, value in ipairs(cfg.values) do
    if string.find(out, value, 1, true) ~= nil then
      out = replace_all(out, value, mask_value(cfg, value))
    end
  end
  return out
end


local function sensitive_key(cfg, key)
  if key == nil or type(key) == "number" then
    return false
  end
  local nk = normkey(key)
  for _, k in ipairs(cfg.keys) do
    if string.find(nk, k, 1, true) ~= nil then
      return true
    end
  end
  return false
end


-- Table keys in a stable order: pairs has none, and the collision counter
-- below must not depend on it.
local function sorted_keys(tbl)
  local keys = {}
  for k in pairs(tbl) do
    keys[#keys + 1] = k
  end
  table.sort(keys, function(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then
      return ascii.less(ta, tb)
    end
    if ta == "number" or ta == "string" then
      return ascii.less(a, b)
    end
    return ascii.less(tostring(a), tostring(b))
  end)
  return keys
end


-- A registered value used as a property name is masked like any other
-- string; names that mask alike take a counter, so none is lost.
local function clean_name(cfg, out, key)
  if type(key) ~= "string" then
    return key
  end
  local name = clean_string(cfg, key)
  if name == key or out[name] == nil then
    return name
  end
  local i = 1
  while out[name .. "#" .. i] ~= nil do
    i = i + 1
  end
  return name .. "#" .. i
end


-- The request body of a point the model marks binary, and a response body
-- that is bytes, each with its type. A response read as text does not say
-- how many bytes it was, so it is not sized. A string shorter than the
-- registry accepts is not told from ordinary text.
local function binary_bodies(ctx, cfg)
  local bodies = {}
  if type(ctx) ~= "table" then
    return bodies
  end

  local function add(ctype, sized, ...)
    local live = {}
    for i = 1, select("#", ...) do
      local v = (select(i, ...))
      if v ~= nil and (type(v) ~= "string" or cfg.min <= #v) then
        live[#live + 1] = v
      end
    end
    if 0 < #live then
      bodies[#bodies + 1] = { live = live, type = ctype, sized = sized }
    end
  end

  local body = type(ctx.point) == "table" and ctx.point.body or nil
  local spec_body = type(ctx.spec) == "table" and ctx.spec.body or nil
  if type(body) == "table" and body.kind == "raw" and body.binary == true then
    local raw = type(ctx.sources) == "table" and ctx.sources[media.RAW_BODY] or nil
    if raw == nil and type(ctx.reqdata) == "table" then
      raw = ctx.reqdata[media.RAW_BODY]
    end
    add(type(body.media) == "string" and body.media or nil, true, spec_body,
      type(raw) == "string" and raw or nil, binary.in_memory(raw) and raw.data or nil)
  end

  -- An encoded multipart body, and a form body that carries a file: a string
  -- either way, told from text by the point's kind alone.
  local files = false
  if type(body) == "table" and type(body.fields) == "table" then
    for _, field in ipairs(body.fields) do
      files = files or (type(field) == "table" and field.binary == true)
    end
  end
  if type(body) == "table" and (body.kind == "multipart" or (body.kind == "form" and files)) then
    local ctype = media.header_value(type(ctx.spec) == "table" and ctx.spec.headers or nil,
      "content-type")
    add(ctype ~= "" and ctype or nil, true, spec_body)
  end

  local response = ctx.response
  if type(response) == "table" then
    local ctype = media.header_value(response.headers, "content-type")
    if media.is_binary_response(ctx.point, ctype) then
      local text = type(ctx.result) == "table" and ctx.result.text or nil
      add(ctype ~= "" and ctype or nil, false, response.body, text)
    end
  end

  return bodies
end


-- Bytes are described, never copied (ADR-006): the kind, and the size and
-- media type where they are known. A string is the only carrier here, and
-- it is bytes only as a live body.
local function describe_binary(val, bins)
  for _, bin in ipairs(bins) do
    if contains(bin.live, val) then
      return { [BINARY] = "bytes", size = bin.sized and #val or nil, type = bin.type }
    end
  end
  return nil
end


-- What a copy does not enter: the tables it is within, and each it cut short, as
-- the ways through many that all hold one another are countless.
---@return { held: table<table, boolean>, cuts: integer }
local function new_seen()
  return { held = {}, cuts = 0 }
end


-- A masked plain-data copy: an object's own record (to_record) honoured,
-- functions dropped, cycles cut, and nothing shared with the live value,
-- whose spec must stay raw.
local function snapshot(cfg, bin, val, key, depth, seen)
  local t = type(val)

  if val == nil then
    return nil
  end

  if t == "string" then
    if sensitive_key(cfg, key) then
      return mask_value(cfg, val)
    end
    return describe_binary(val, bin) or clean_string(cfg, val)
  end

  if t == "function" or t == "thread" or t == "userdata" then
    return nil
  end

  if t ~= "table" then
    if sensitive_key(cfg, key) then
      return cfg.mask
    end
    return val
  end

  if seen.held[val] then
    seen.cuts = seen.cuts + 1
    return CIRCULAR
  end
  if MAXDEPTH <= depth or ring.is_loop(val) then
    return CIRCULAR
  end

  if sensitive_key(cfg, key) then
    return cfg.mask
  end

  local cuts = seen.cuts
  seen.held[val] = true

  local mt = getmetatable(val)
  if mt ~= nil and type(mt.to_record) == "function" then
    local record = mt.to_record(val)
    if type(record) == "table" and record ~= val then
      local out = snapshot(cfg, bin, record, key, depth + 1, seen)
      seen.held[val] = cuts ~= seen.cuts or nil
      return out
    end
  end

  local out = {}
  for _, k in ipairs(sorted_keys(val)) do
    local cv = snapshot(cfg, bin, val[k], k, depth + 1, seen)
    if cv ~= nil then
      out[clean_name(cfg, out, k)] = cv
    end
  end

  seen.held[val] = cuts ~= seen.cuts or nil
  return out
end


-- An SDK error is cleaned in place, since it is about to be returned.
---@param ctx ProjectNameContext?
---@param val any
---@return any
local function clean_util(ctx, val)
  local cfg = clean_config(ctx)

  if cfg.active == false then
    return val
  end

  if type(val) == "string" then
    return clean_string(cfg, val)
  end

  local bin = binary_bodies(ctx, cfg)

  if type(val) == "table" and val.is_sdk_error == true then
    for _, k in ipairs(sorted_keys(val)) do
      local v = val[k]
      if type(v) == "string" then
        if k ~= "msg" and sensitive_key(cfg, k) then
          v = mask_value(cfg, v)
        else
          v = clean_string(cfg, v)
        end
      elseif type(v) == "table" then
        v = snapshot(cfg, bin, v, k, 1, new_seen())
      end
      local name = clean_name(cfg, {}, k)
      if name ~= k then
        val[k] = nil
        name = clean_name(cfg, val, k)
      end
      val[name] = v
    end
    return val
  end

  return snapshot(cfg, bin, val, nil, 0, new_seen())
end


---@param ctx ProjectNameContext?
---@param key any
---@return boolean
local function clean_key_util(ctx, key)
  return sensitive_key(clean_config(ctx), key)
end


-- Every scalar under a sensitive name, at any depth and of any shape: a
-- credential mistyped as a table or a number is still a credential, and
-- the validation error that rejects it quotes it.
---@param ctx ProjectNameContext?
---@param val any
---@param under string?
---@param depth integer?
---@param seen table?
---@param parent any
local function clean_add_sensitive_util(ctx, val, under, depth, seen, parent)
  depth = depth or 0
  seen = seen or {}
  local t = type(val)
  if val == nil or MAXDEPTH <= depth then
    return
  end
  if t == "string" or t == "number" then
    if under then
      clean_add_util(ctx, vs.stringify(val))
      clean_add_util(ctx, ascii.text(val))
    end
    return
  end
  if t ~= "table" or seen[val] then
    return
  end
  seen[val] = true
  -- The keys under `feature` name features, not fields: `secrets` is no secret.
  local named = not (depth == 1 and parent == "feature")
  for k, v in pairs(val) do
    clean_add_sensitive_util(ctx, v, under or (named and clean_key_util(ctx, k)), depth + 1, seen, k)
  end
end


-- Whether a named value is a secret: by its name, or by a registered value
-- it holds. Answered with clean off too: a redirect asks, not a diagnostic.
---@param ctx ProjectNameContext?
---@param key any
---@param value any
---@return boolean
local function clean_secret_util(ctx, key, value)
  local cfg = clean_config(ctx)
  if sensitive_key(cfg, key) then
    return true
  end
  if type(value) == "string" then
    for _, v in ipairs(cfg.values) do
      if string.find(value, v, 1, true) ~= nil then
        return true
      end
    end
  end
  return false
end


return {
  base64 = base64,
  clean = clean_util,
  clean_add = clean_add_util,
  clean_add_sensitive = clean_add_sensitive_util,
  clean_defaults = clean_defaults,
  clean_key = clean_key_util,
  clean_secret = clean_secret_util,
  clean_values = clean_values,
  make_clean_config = make_clean_config,
}
