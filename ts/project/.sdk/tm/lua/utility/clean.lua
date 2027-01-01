-- ProjectName SDK utility: clean
--
-- Everything that leaves the pipeline passes through clean; inside it data
-- stays raw, so a hook can still read the header it must add to. The lua
-- port of tm/ts/src/utility/CleanUtility.ts.

local json = require("dkjson")
local media = require("utility.media")
local binary = require("utility.binary")
local ascii = require("utility.ascii")
local transfer = require("utility.transfer")
local vs = require("utility.struct.struct")

local MAXDEPTH = 32
local CIRCULAR = "[circular]"

-- The key of what stands in for a body of bytes; its value is the kind.
local BINARY = "binary$"

-- An escape that can hide what a JSON string says from a search of the text.
local ESCAPED = '\\["/u\\]'

-- Where a URL begins in a text in small letters: as it stands,
-- percent-encoded or in base64.
local URL_START = {
  "https?://", "https?%%3a%%2f%%2f", "[as][hf]r[0u][cu][hf]m6ly", "[as][hf]r[0u][cu]dovl",
}

-- The search of a text for held links stays linear while no link holds more
-- URLs than this.
local MOST_URLS = 8

-- How many JSON strings deep a text is searched: each doubles the backslashes
-- of what it holds.
local MAXNEST = 8

local BACKSLASH, COLON, QUOTE = string.byte('\\:"', 1, 3)

-- What a JSON string escapes, and by its letter what an escape says.
local ESCAPES = {
  ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}
local SAID = { ["/"] = "/" }
for char, escape in pairs(ESCAPES) do
  SAID[string.sub(escape, 2)] = char
end
for b = 0, 31 do
  local char = string.char(b)
  ESCAPES[char] = ESCAPES[char] or string.format("\\u%04x", b)
end

-- The schema's own default, for a context that reaches clean before any
-- options exist (the raw template tree has no generated schema to read).
local DEFAULT_KEYS = {
  "key", "secret", "token", "refresh", "password", "passwd", "authorization", "cookie",
  "credential", "signature",
}

local B64 = {}
for char in string.gmatch("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", ".") do
  B64[#B64 + 1] = char
end


local function base64(text)
  local out = {}
  for index = 1, #text, 3 do
    local a, b, c = string.byte(text, index, index + 2)
    local word = a << 16 | (b or 0) << 8 | (c or 0)
    out[#out + 1] = B64[(word >> 18) + 1] .. B64[(word >> 12 & 63) + 1] ..
      (b and B64[(word >> 6 & 63) + 1] or "=") .. (c and B64[(word & 63) + 1] or "=")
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


-- Longest first, so a prefix of one value cannot break another.
local function longest_first(values)
  table.sort(values, function(a, b) return #a > #b end)
  return values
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


local function register(values, min, value)
  if type(value) ~= "string" or #value < min then
    return
  end
  local held = #values
  for _, form in ipairs(forms(value)) do
    if #form >= min and not contains(values, form) then
      values[#values + 1] = form
    end
  end
  if held < #values then
    longest_first(values)
  end
end


---@param ctx ProjectNameContext?
---@param value any
local function clean_add_util(ctx, value)
  local cfg = clean_config(ctx)
  register(cfg.values, cfg.min, value)
end


-- For a value that is a secret of this call alone, which ends with it: a
-- client that kept each would hold and search more with every download.
---@param ctx ProjectNameContext?
---@param value any
local function clean_add_call_util(ctx, value)
  local cfg = clean_config(ctx)
  local out = type(ctx) == "table" and ctx.out or nil
  if type(out) ~= "table" then
    register(cfg.values, cfg.min, value)
    return
  end
  out.clean = out.clean or {}
  register(out.clean, cfg.min, value)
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


-- A JSON string as JSON.stringify writes it: the json library escapes more.
local function quote(text)
  text = string.gsub(text, '[\0-\31"\\]', ESCAPES)
  -- Half of a surrogate pair has no text of its own.
  text = string.gsub(text, "\237([\160-\191])([\128-\191])", function(a, b)
    return string.format("\\u%04x", 0xD000 | (string.byte(a) & 63) << 6 | string.byte(b) & 63)
  end)
  return '"' .. text .. '"'
end


-- Both halves of a surrogate pair, each written as a character of its own.
local function joined(pair)
  local _, a, b, _, c, d = string.byte(pair, 1, 6)
  return utf8.char(0x10000 + ((a & 15) << 16 | (b & 63) << 10 | (c & 15) << 6 | d & 63))
end


-- What a JSON string says; nil where the text is no whole one. By hand, as
-- the json library takes escapes that JSON has not.
local function unquote(token)
  local inside = string.match(token, '^"(.*)"$')
  if inside == nil or not string.find(inside, "\\", 1, true) then
    return inside
  end
  local whole = not string.find(inside, "[\0-\31]")
  local said = string.gsub(inside, "\\(.?)(%x?%x?%x?%x?)", function(letter, hex)
    if letter == "u" and #hex == 4 then
      return utf8.char(tonumber(hex, 16))
    end
    whole = whole and SAID[letter] ~= nil
    return whole and SAID[letter] .. hex or nil
  end)
  if string.find(said, "\237", 1, true) then
    said = string.gsub(said, "\237[\160-\175][\128-\191]\237[\176-\191][\128-\191]", joined)
  end
  return whole and said or nil
end


-- As unquote, for a string that may run past the end of its text.
local function unquote_cut(token)
  local said = unquote(token) or unquote(token .. '"')
  if said ~= nil then
    return said
  end
  local kept, cut = string.gsub(token, "\\$", "")
  if cut == 0 then
    kept = string.gsub(token, "\\[uU]%x?%x?%x?$", "")
  end
  return unquote(kept .. '"')
end


-- What stands between a string's quotes, the last of which a cut text lacks.
local function between(token)
  return string.sub(token, 2, 1 < #token and string.byte(token, -1) == QUOTE and -2 or -1)
end


-- A place in a text is where something begins, or the one past its end.
local function past_space(text, at)
  return string.find(text, "[^\0-\32]", at) or #text + 1
end


-- Where the value of a JSON field begins, for a name that ends at a place;
-- nil where no value follows it.
local function field_value(text, at)
  local colon = past_space(text, at)
  return string.byte(text, colon) == COLON and past_space(text, colon + 1) or nil
end


-- Past the JSON string that begins at a place.
local function string_end(text, at)
  at = string.find(text, '["\\]', at + 1)
  while at ~= nil and string.byte(text, at) == BACKSLASH do
    at = string.find(text, '["\\]', at + 2)
  end
  return (at or #text) + 1
end


-- Past the JSON value that begins at a place, a list or a map whole.
local function value_end(text, at)
  local depth = 0
  at = string.find(text, '[\0-\32",%[%]{}]', at)
  while at ~= nil do
    local char = string.sub(text, at, at)
    if char == '"' then
      at = string_end(text, at)
    elseif char == "{" or char == "[" then
      depth, at = depth + 1, at + 1
    elseif depth == 0 then
      return at
    else
      depth, at = depth - 1, at + 1
    end
    if depth == 0 then
      return at
    end
    at = string.find(text, '["%[%]{}]', at)
  end
  return #text + 1
end


-- What a text states, as JSON does, for each field of these names, however it
-- spells them.
local function field_texts(text, names)
  local out = {}
  local at = string.find(text, '"', 1, true)
  while at ~= nil do
    local ends = string_end(text, at)
    local from = field_value(text, ends)
    if from ~= nil and string.byte(text, from) == QUOTE and names[unquote(string.sub(text, at, ends - 1))] then
      out[#out + 1] = unquote_cut(string.sub(text, from, string_end(text, from) - 1))
    end
    at = string.find(text, '"', math.max(at + 1, ends - 1), true)
  end
  return out
end


-- How much of its start a text shares with what begins at a place of another.
-- In steps that grow and then narrow: a step for each byte is slow here.
local function shared(text, other, at)
  local most = math.min(#text, #other - at + 1)
  local same, step, grows = 0, 16, true
  while same < most and 0 < step do
    if string.sub(text, same + 1, same + step) == string.sub(other, at + same, at + same + step - 1) then
      same = same + step
    else
      grows = false
    end
    step = grows and step * 2 or step // 2
  end
  return math.min(same, most)
end


-- Whether a text comes no later than what begins at a place of another, by its
-- bytes: `<=` follows the locale.
local function sorted(text, other, at)
  local same = shared(text, other, at)
  return same == #text or (string.byte(text, same + 1) < (string.byte(other, at + same) or -1))
end


local function sort_links(urls)
  table.sort(urls, function(a, b) return a ~= b and sorted(a, b, 1) end)
  local inner = {}
  for i, url in ipairs(urls) do
    local at = i - 1
    while 0 < at and string.sub(url, 1, #urls[at]) ~= urls[at] do
      at = inner[at]
    end
    inner[i] = at
  end
  return { urls = urls, inner = inner }
end


-- The longest URL held that begins at a place of a text. Each one that does
-- begins the last of them sorted before the text from there as well.
local function link_at(links, text, start)
  local urls = links.urls
  local at, past = 0, #urls + 1
  while at + 1 < past do
    local mid = (at + past) // 2
    if sorted(urls[mid], text, start) then
      at = mid
    else
      past = mid
    end
  end
  local same = 0 < at and shared(urls[at], text, start) or 0
  while 0 < at and same < #urls[at] do
    at = links.inner[at]
  end
  return urls[at]
end


-- Whether a text is searched for this form of a link: it begins as a URL does,
-- and holds no more than MOST_URLS.
local function searched(form)
  local lower, begins, count = ascii.lower(form), false, 0
  for _, start in ipairs(URL_START) do
    begins = begins or string.find(string.sub(lower, 1, 14), start) == 1
    count = count + select(2, string.gsub(lower, start, ""))
  end
  return begins and count <= MOST_URLS
end


-- The model says where a link may stand: its name need not tell a capability.
-- None is registered, for a list holds many, and an entity keeps its own. The
-- URLs come sorted, each with the place of the longest other that it begins
-- with; the forms that name no host are told by standing alone.
local function call_links(ctx, min)
  local entity = type(ctx) == "table" and ctx.entity or nil
  if type(entity) ~= "table" or type(entity.get_name) ~= "function" then
    return nil
  end
  local paths = vs.getprop(vs.getprop(vs.getprop(ctx.config, "entity"), entity:get_name()), "links")
  if type(paths) ~= "table" then
    return nil
  end

  local met, urls, alone = {}, {}, {}
  local function add(link)
    if type(link) ~= "string" or #link < min or met[link] or not string.find(link, "[/?]") then
      return
    end
    met[link] = true
    for _, form in ipairs(forms(link)) do
      if not searched(form) then
        alone[form] = true
      elseif not urls[form] then
        urls[form] = true
        urls[#urls + 1] = form
      end
    end
  end

  local fields = {}
  for _, path in ipairs(paths) do
    local header = string.match(path, "^header:(.*)$")
    if header ~= nil then
      add(media.header_value(type(ctx.response) == "table" and ctx.response.headers or nil, ascii.lower(header)))
    else
      local names = {}
      for name in string.gmatch(path, "[^.]+") do
        names[#names + 1] = name
      end
      fields[#fields + 1] = names
    end
  end

  -- Each value is read once: a record may hold itself.
  local nodes = {}
  local function reach(node)
    if type(node) == "table" and type(node.get_name) == "function" then
      node = node._data
    end
    if type(node) == "table" and not nodes[node] then
      nodes[node] = true
      nodes[#nodes + 1] = node
    end
  end
  local result = type(ctx.result) == "table" and ctx.result or {}
  reach(entity)
  reach(ctx.reqdata)
  reach(result.body)
  reach(result.resdata)
  for _, node in ipairs(nodes) do
    for _, names in ipairs(fields) do
      local at = node
      for _, name in ipairs(names) do
        at = type(at) == "table" and at[name] or nil
      end
      add(at)
    end
    for _, sub in pairs(node) do
      reach(sub)
    end
  end

  -- An answer already read has its text on the response before a result is made.
  local body, text = result.body, result.text
  local response = type(ctx.response) == "table" and ctx.response or {}
  local ctype = media.header_value(response.headers, "content-type")
  if text == nil and not media.is_binary_response(ctx.point, ctype) then
    text = response.body
  end
  -- An event stream, or an answer that did not parse, has its fields there alone.
  if type(text) == "string"
    and (body == nil or (type(body) == "table" and body[media.RAW_BODY] ~= nil)) then
    local last = {}
    for _, names in ipairs(fields) do
      last[names[#names]] = true
    end
    for _, link in ipairs(field_texts(text, last)) do
      add(link)
    end
  end

  if #urls == 0 and next(alone) == nil then
    return nil
  end
  local links = sort_links(urls)
  links.alone = alone
  return links
end


-- The client's registry, and what this call alone masks beside it.
local function call_config(ctx)
  local cfg = clean_config(ctx)
  local own = type(ctx) == "table" and type(ctx.out) == "table" and ctx.out.clean or nil
  local links = call_links(ctx, cfg.min)
  if own == nil and links == nil then
    return cfg
  end
  local out = {}
  for k, v in pairs(cfg) do
    out[k] = v
  end
  out.values = table.move(cfg.values, 1, #cfg.values, 1, {})
  if own ~= nil then
    table.move(own, 1, #own, #out.values + 1, out.values)
  end
  longest_first(out.values)
  out.links = links
  return out
end


local function link_spans(cfg, text, spans)
  local lower = ascii.lower(text)
  for _, start in ipairs(URL_START) do
    local at, last = string.find(lower, start)
    while at ~= nil do
      local link = link_at(cfg.links, text, at)
      if link ~= nil then
        spans[#spans + 1] = { from = at, to = at + #link, clear = mask_value(cfg, link) }
      end
      at, last = string.find(lower, start, last + 1)
    end
  end
end


local clean_string


-- JSON inside a text: what stands under a sensitive name, and each string that
-- holds JSON or a link in turn. A text need not begin where a string does, so
-- each quote may open one: every second quote belongs to the same reading,
-- which masks a value within another once.
local function field_spans(cfg, text, nest)
  local spans, named = {}, {}
  local alone = cfg.links ~= nil and cfg.links.alone or nil
  local masked, reading = { 1, 1 }, 1
  local at = string.find(text, '"', 1, true)
  while at ~= nil do
    local ends = string_end(text, at)
    local token = string.sub(text, at, ends - 1)
    local from = field_value(text, ends)
    if from ~= nil and masked[reading] <= from then
      if named[token] == nil then
        named[token] = sensitive_key(cfg, unquote(token))
      end
      if named[token] then
        local to = value_end(text, from)
        masked[reading] = to
        local value = string.sub(text, from, to - 1)
        if value ~= "" and value ~= "null" then
          local held = unquote(value)
          spans[#spans + 1] = { from = from, to = to, clear = quote(held and mask_value(cfg, held) or cfg.mask) }
        end
      end
    end
    local held = string.find(token, ESCAPED) and unquote_cut(token) or nil
    local clear = held and (nest < MAXNEST and clean_string(cfg, held, nest + 1) or cfg.mask)
    if held ~= clear then
      spans[#spans + 1] = { from = at, to = ends, clear = quote(clear) }
    end
    local link = alone ~= nil and between(token) or nil
    if link ~= nil and alone[link] then
      spans[#spans + 1] = { from = at + 1, to = at + 1 + #link, clear = mask_value(cfg, link) }
    end
    reading = 3 - reading
    at = string.find(text, '"', math.max(at + 1, ends - 1), true)
  end
  return spans
end


-- The secrets of a text are masked at once: a mask could hide a name or a link
-- from the next search. A registered value that holds a field, as a key file
-- does, is masked whole.
local function mask_spans(cfg, text, spans)
  if #spans == 0 then
    return text
  end

  for _, value in ipairs(cfg.values) do
    local from, last = string.find(text, value, 1, true)
    while from ~= nil do
      spans[#spans + 1] = { from = from, to = last + 1, clear = mask_value(cfg, value) }
      from, last = string.find(text, value, last + 1, true)
    end
  end

  -- Of two that stand in one place, the first found is written.
  for i, span in ipairs(spans) do
    span.found = i
  end
  table.sort(spans, function(a, b)
    if a.from ~= b.from then
      return a.from < b.from
    end
    return b.to < a.to or (a.to == b.to and a.found < b.found)
  end)

  local out = {}
  local last = { from = 1, to = 1, clear = "" }
  for _, span in ipairs(spans) do
    if last.to <= span.from then
      out[#out + 1] = last.clear
      out[#out + 1] = string.sub(text, last.to, span.from - 1)
      last = span
    elseif last.to < span.to then
      last = { from = last.from, to = span.to, clear = cfg.mask }
    end
  end
  out[#out + 1] = last.clear
  out[#out + 1] = string.sub(text, last.to)
  return table.concat(out)
end


function clean_string(cfg, text, nest)
  if cfg.links ~= nil and cfg.links.alone[text] then
    return mask_value(cfg, text)
  end
  local spans = string.find(text, '"', 1, true) and field_spans(cfg, text, nest or 0) or {}
  if cfg.links ~= nil then
    link_spans(cfg, text, spans)
  end
  local out = mask_spans(cfg, text, spans)
  for _, value in ipairs(cfg.values) do
    if string.find(out, value, 1, true) ~= nil then
      out = replace_all(out, value, mask_value(cfg, value))
    end
  end
  return out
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


-- What a link states for itself is a secret of its call once the link is taken,
-- so the text of the answer that holds the link is not shown before.
local function untaken_link(ctx)
  local taking = (transfer.call_transfer(ctx) or {}).answered ~= nil
  return taking and type(ctx.result) == "table" and ctx.result.body == nil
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
    if untaken_link(ctx) or media.is_binary_response(ctx.point, ctype) then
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

  if MAXDEPTH <= depth or seen[val] then
    return CIRCULAR
  end

  if sensitive_key(cfg, key) then
    return cfg.mask
  end

  seen[val] = true

  local mt = getmetatable(val)
  if mt ~= nil and type(mt.to_record) == "function" then
    local record = mt.to_record(val)
    if type(record) == "table" and record ~= val then
      local out = snapshot(cfg, bin, record, key, depth + 1, seen)
      seen[val] = nil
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

  seen[val] = nil
  return out
end


-- An SDK error is cleaned in place, since it is about to be returned.
---@param ctx ProjectNameContext?
---@param val any
---@return any
local function clean_util(ctx, val)
  if clean_config(ctx).active == false then
    return val
  end

  local cfg = call_config(ctx)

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
        v = snapshot(cfg, bin, v, k, 1, {})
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

  return snapshot(cfg, bin, val, nil, 0, {})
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


-- Whether a named value is a secret: by its name, or since clean would mask
-- what it holds. Answered with clean off too: a redirect asks, not a diagnostic.
---@param ctx ProjectNameContext?
---@param key any
---@param value any
---@return boolean
local function clean_secret_util(ctx, key, value)
  local cfg = call_config(ctx)
  return sensitive_key(cfg, key) or (type(value) == "string" and value ~= clean_string(cfg, value))
end


return {
  base64 = base64,
  clean = clean_util,
  clean_add = clean_add_util,
  clean_add_call = clean_add_call_util,
  clean_add_sensitive = clean_add_sensitive_util,
  clean_defaults = clean_defaults,
  clean_key = clean_key_util,
  clean_secret = clean_secret_util,
  clean_values = clean_values,
  make_clean_config = make_clean_config,
}
