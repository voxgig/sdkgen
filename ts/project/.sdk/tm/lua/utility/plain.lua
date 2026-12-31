-- ProjectName SDK utility: plain

local json = require("dkjson")
local vs = require("utility.struct.struct")
local ascii = require("utility.ascii")
local binary = require("utility.binary")

local M = {}

local LIST = { __jsontype = "array" }

-- What the struct library writes as null, since a table holds no nil.
local NULL = 0 / 0
local NULL_META = getmetatable(json.null)

-- Stands where a value holds itself, so that no later walk runs on and on. The
-- struct library's copy of one keeps its metatable.
local LOOP_META = { __tostring = function() return "a circular reference" end }
local LOOP = setmetatable({}, LOOP_META)

-- An object can give a new one of its kind without end.
local DEEPEST = 10000


-- A null as dkjson has it or, as C libraries do, a light userdata of no address.
---@param val any
---@return boolean
function M.is_null(val)
  if type(val) == "userdata" then
    return getmetatable(val) == nil and not string.find(tostring(val), "[1-9a-f]", 11)
  end
  return type(val) == "table" and rawequal(getmetatable(val), NULL_META)
end


---@param val any
---@return boolean
function M.given(val)
  return val ~= nil and not M.is_null(val)
end


---@param val any
---@return boolean
local function is_loop(val)
  return type(val) == "table" and rawequal(getmetatable(val), LOOP_META)
end


-- Whether JSON has a value as it is, a few levels of maps and lists included.
-- Most of a body is that, so a walk need not remember one.
---@param val any
---@param levels integer?
---@return boolean
function M.settled(val, levels)
  local kind = type(val)
  if kind ~= "table" then
    return kind == "string" or kind == "number" or kind == "boolean" or kind == "nil"
  end
  levels = levels or 4
  local meta = getmetatable(val)
  local marked = type(meta) == "table" and meta.__tojson == nil and meta.__jsontype or nil
  if levels == 0 or (meta ~= nil and marked == nil) then
    return false
  end
  local named, count, largest = false, 0, 0
  for key, item in next, val do
    if type(key) == "string" then
      named = true
    elseif math.type(key) == "integer" and 0 < key then
      count = count + 1
      largest = math.max(largest, key)
    else
      return false
    end
    kind = type(item)
    if kind ~= "string" and kind ~= "number" and kind ~= "boolean" and not M.settled(item, levels - 1) then
      return false
    end
  end
  return count == largest and not (named and (0 < count or marked == "array")) and
    not (0 < count and marked == "object")
end


-- The text an object gives itself, or nil. One that holds an address, which
-- Windows writes without the 0x, says nothing, and so does the {} of an empty
-- collection. A locked metatable does not say whether it gives one.
---@param val any
---@return string?
local function own_text(val)
  local meta = getmetatable(val)
  if meta == nil or (type(meta) == "table" and meta.__tostring == nil) or io.type(val) ~= nil then
    return nil
  end
  local ok, text = pcall(tostring, val)
  local says = ok and string.find(text, "[0-9A-Za-z\128-\255]") and not string.find(text, "0x%x%x%x%x%x%x")
    and not string.find(text, "0000%x%x%x%x%x%x%x%x%x%x%x%x")
  return says and text or nil
end


---@param text any
---@return boolean
local function is_iso(text)
  local time = type(text) == "string" and string.match(text, "^%d%d%d%d%-%d%d%-%d%d(.*)$") or nil
  return time == "" or
    (time ~= nil and string.find(time, "^T%d%d:%d%d:%d%d[.%d]*[Z+-]?[%d:]*$") ~= nil)
end


-- A date object's ISO 8601 text, or nil: the text it gives itself, or what
-- LuaDate's `fmt` makes, with a fraction only where there is one.
---@param val table
---@return string?
local function date_text(val)
  local text = own_text(val)
  if text == nil or is_iso(text) or type(rawget(val, "daynum")) ~= "number" then
    return is_iso(text) and text or nil
  end
  local ok, made = pcall(function() return val:fmt("%Y-%m-%dT%H:%M:%\f") end)
  made = string.gsub(string.gsub(tostring(ok and made), "(%.%d-)0+$", "%1"), "%.$", "")
  return is_iso(made) and made or nil
end


-- Names with their values, where a name given twice has the list of its values.
---@param entries table[]
---@return table
local function gathered(entries)
  local out, lists = {}, {}
  for _, entry in ipairs(entries) do
    local name, val = entry[1], entry[2]
    if out[name] ~= nil then
      lists[name] = lists[name] or { out[name] }
      table.insert(lists[name], val)
    end
    out[name] = lists[name] or val
  end
  return out
end


-- What `pairs` gives of an object that has its own.
---@param val table
---@return table
local function read_pairs(val)
  local entries = {}
  for key, item in pairs(val) do
    entries[#entries + 1] = { key, item }
  end
  return gathered(entries)
end


-- One step from an object towards JSON's values, or nil where its fields are its
-- form: an entity of the SDK is its data, unmasked. A text of its own is no form
-- of one with fields, since most class libraries give each object a text.
---@param val table
---@return any
local function step(val)
  local meta = getmetatable(val)
  if meta == nil or (type(meta) == "table" and meta.__jsontype ~= nil and meta.__tojson == nil) then
    return nil
  end
  if type(meta) ~= "table" then
    local text = own_text(val)
    return setmetatable(read_pairs(val), text and { __tostring = function() return text end })
  end
  if type(rawget(val, "_data")) == "table" and type(meta.data_get) == "function" then
    return val._data
  end
  if meta.__tojson ~= nil then
    local ok, text = pcall(json.encode, val)
    local form = nil
    if ok and type(text) == "string" then
      form = json.decode(text, 1, json.null)
    end
    if form ~= nil then
      return form
    end
  end
  local date = date_text(val)
  if date ~= nil or meta.__pairs ~= nil then
    return date or read_pairs(val)
  end
  return next(val) == nil and own_text(val) or nil
end


-- How a table reads by its keys. Numbers that count up from 1 are a "list",
-- beside the `n` of table.pack too, with its size and whether they are all it
-- holds. Names, or other numbers, are a "map". Else the text says what it is.
---@param val table
---@return string
---@return integer
---@return boolean
local function shape_of(val)
  local names, count, largest, others = 0, 0, 0, 0
  for key in pairs(val) do
    local kind = type(key)
    if kind == "string" then
      names = names + 1
    elseif math.type(key) == "integer" and 0 < key then
      count = count + 1
      largest = math.max(largest, key)
    elseif kind == "number" or kind == "boolean" then
      others = others + 1
    else
      return "a name of type " .. kind, 0, false
    end
  end

  local meta = getmetatable(val)
  local marked = type(meta) == "table" and meta.__jsontype or nil
  local counted = 0 < count and others == 0 and marked ~= "object"
  local whole = counted and count == largest
  local size = names == 1 and rawget(val, "n") or nil
  local packed = counted and math.type(size) == "integer" and largest <= size
  if marked == "array" or packed or (whole and names == 0) then
    return "list", largest, count == largest and names + others == 0
  end
  return whole and "a table of names and numbers" or "map", 0, false
end


-- A copy with these forms in place of the items they come from. As a map it has
-- text for each name, where one given as text wins.
---@param val table
---@param forms table
---@param as_map boolean
---@return table
function M.copied(val, forms, as_map)
  local out = {}
  for key, item in pairs(val) do
    if forms[key] ~= nil then
      item = forms[key]
    end
    if type(key) == "string" or not as_map then
      out[key] = item
    elseif rawget(val, ascii.text(key)) == nil then
      out[ascii.text(key)] = item
    end
  end
  local meta = getmetatable(val)
  return type(meta) == "table" and setmetatable(out, meta) or out
end


local plain_in


-- A list of this size, or the same one where nothing in it changes.
---@param val table
---@param size integer
---@param exact boolean
---@param walk table
---@return table
local function plain_list(val, size, exact, walk)
  local out = exact and val or setmetatable({}, LIST)
  for at = 1, size do
    local item = val[at]
    local form = item
    local kind = type(item)
    if kind == "table" or kind == "userdata" then
      form = plain_in(item, walk)
    elseif kind == "nil" then
      form = json.null
    end
    walk.odd = walk.odd or kind == "nil" or kind == "thread" or kind == "function"
    if rawequal(out, val) and not rawequal(form, item) then
      out = M.copied(val, {}, false)
    end
    if not rawequal(out, val) then
      out[at] = form
    end
  end
  return out
end


-- A table by its keys, or the same one where nothing in it changes. A map is read
-- in the order of its names, so that a refusal names the same value each time.
---@param val table
---@param walk table
---@return table
local function by_keys(val, walk)
  local shape, size, exact = shape_of(val)
  if shape == "list" then
    return plain_list(val, size, exact, walk)
  end
  walk.odd = walk.odd or shape ~= "map"
  local keys, forms, changed = {}, {}, false
  for key, item in pairs(val) do
    if not M.settled(item) then
      keys[#keys + 1] = key
    end
    changed = changed or (shape == "map" and type(key) ~= "string")
  end
  table.sort(keys, function(a, b) return ascii.less(ascii.text(a), ascii.text(b)) end)
  for _, key in ipairs(keys) do
    local item = val[key]
    if type(item) == "table" or type(item) == "userdata" then
      local form = plain_in(item, walk)
      if not rawequal(form, item) then
        forms[key] = form
        changed = true
      end
    end
    walk.odd = walk.odd or type(item) == "thread"
  end
  return changed and M.copied(val, forms, shape == "map") or val
end


-- `walk.met` holds each table met with its form: the mark until that is known,
-- and from then on where the form holds a mark, so what a walk gives never
-- outgrows what it was given. `walk.odd` says that the struct library would not
-- write the value as it is.
---@param val any
---@param walk table
---@return any
plain_in = function(val, walk)
  if M.settled(val) then
    return val
  end
  if type(val) == "userdata" then
    local text = own_text(val)
    walk.odd = walk.odd or text == nil
    return text or val
  end
  if M.is_null(val) or binary.is_source(val) then
    walk.odd = true
    return val
  end
  local form = (is_loop(val) or DEEPEST < walk.depth) and LOOP or walk.met[val]
  if rawequal(form, LOOP) then
    walk.loops = walk.loops + 1
    walk.odd = true
    return walk.mark
  end
  if form ~= nil then
    return form
  end
  walk.met[val] = LOOP
  local before = walk.loops
  form = step(val)
  if form == nil then
    form = by_keys(val, walk)
  elseif type(form) == "table" then
    walk.depth = walk.depth + 1
    form = plain_in(form, walk)
    walk.depth = walk.depth - 1
  end
  if before == walk.loops then
    walk.met[val] = form
  end
  return form
end


-- One reading of a value, with what stands where it holds itself.
---@param mark any
---@return table
local function new_walk(mark)
  return { met = {}, loops = 0, depth = 0, mark = mark or LOOP }
end


-- What a program passes, as the values JSON has, or the same table where nothing
-- in it changes. A value JSON has no form for stays, and so does what a file slot
-- takes.
---@param val any
---@return any
function M.plain(val)
  if type(val) ~= "table" and type(val) ~= "userdata" then
    return val
  end
  return plain_in(val, new_walk())
end


-- A value as a path or a header sends it: an object with a text of its own is
-- that text, where a query and a body send its fields.
---@param val any
---@return any
function M.sent_form(val)
  local form = M.plain(val)
  local whole = type(form) ~= "table" or M.is_null(form) or vs.islist(form)
  return not whole and own_text(form) or form
end


-- A call's match or data, or nil for a value that holds no names. An object that
-- is a text is read by its fields.
---@param val any
---@return table?
function M.record(val)
  if type(val) ~= "table" or M.is_null(val) then
    return nil
  end
  local form = M.plain(val)
  return type(form) == "table" and not M.is_null(form) and form or by_keys(val, new_walk())
end


-- A call's match without its nulls, which ask for nothing.
---@param val any
---@return table?
function M.match(val)
  local form = M.record(val)
  local out = form
  for name, item in pairs(form or {}) do
    if M.is_null(item) then
      out = rawequal(out, form) and M.copied(form, {}, false) or out
      out[name] = nil
    end
  end
  return out
end


-- A record as an answer has it once it is read, where a null is nil.
---@param val any
---@return any
function M.answered(val)
  if M.is_null(val) then
    return nil
  end
  if type(val) ~= "table" or binary.is_source(val) then
    return val
  end
  local out = M.copied(val, {}, false)
  for name, item in pairs(val) do
    out[name] = M.answered(item)
  end
  return out
end


-- Names with their values, from a table of names or a list of pairs. Nil for
-- anything else.
---@param val any
---@return table<string, any>?
function M.name_map(val)
  local form = M.record(val)
  if form == nil or binary.is_source(form) then
    return nil
  end
  if shape_of(form) == "list" then
    local entries = {}
    for at, pair in ipairs(form) do
      if type(pair) ~= "table" or 2 ~= #pair or type(pair[1]) == "table" then
        return nil
      end
      entries[at] = { ascii.text(pair[1]), pair[2] }
    end
    form = gathered(entries)
  end
  return setmetatable(M.copied(form, {}, true), nil)
end


-- A plain table's entries, a list's in turn and a map's in the order of its
-- names, and whether it is a list. A map's functions are left out, as its JSON
-- leaves them out.
---@param val table
---@return table[]
---@return boolean
function M.entries(val)
  if vs.islist(val) then
    return vs.items(val), true
  end
  local out = {}
  for _, entry in ipairs(vs.items(M.copied(val, {}, true))) do
    if type(entry[2]) ~= "function" then
      out[#out + 1] = entry
    end
  end
  return out, false
end


-- The simple style of a path or a header: a list's items, or a map's names and
-- values in turn, without what holds nothing.
---@param val any
---@return any[]
function M.simple_items(val)
  local form = M.sent_form(val)
  if type(form) ~= "table" or M.is_null(form) then
    return M.given(form) and { form } or {}
  end
  local out = {}
  local entries, listed = M.entries(form)
  for _, entry in ipairs(entries) do
    if M.given(entry[2]) then
      if not listed then
        out[#out + 1] = entry[1]
      end
      out[#out + 1] = entry[2]
    end
  end
  return out
end


-- Whether a list holds no list or map, but for objects with a text of their own.
---@param val any
---@return boolean
function M.is_flat(val)
  if type(val) ~= "table" or own_text(val) ~= nil or shape_of(val) ~= "list" then
    return false
  end
  for _, item in ipairs(val) do
    if type(item) == "table" and not M.is_null(item) and own_text(item) == nil then
      return false
    end
  end
  return true
end


-- A value's text in a URL, a header or a cookie: that of a list or a map is JSON.
---@param val any
---@return string
function M.wire_text(val)
  if not M.given(val) then
    return ""
  end
  if type(val) == "table" and own_text(val) == nil then
    return (M.json_body(val)) or ""
  end
  return ascii.text(val)
end


---@param name any
---@param val any
---@return string
function M.header_text(name, val)
  local texts = {}
  for at, item in ipairs(M.simple_items(val)) do
    texts[at] = M.wire_text(item)
  end
  return table.concat(texts, ascii.lower(tostring(name)) == "cookie" and "; " or ",")
end


-- The names and values of a call's own headers, each value as the text that goes
-- out. A null is a false, which drops the client's header. A value with no text
-- stays, for the call to refuse.
---@param val any
---@return table<string, any>?
function M.header_map(val)
  local map = M.name_map(val)
  for name, item in pairs(map or {}) do
    if M.textless(item, name) == nil then
      map[name] = item ~= false and M.given(item) and M.header_text(name, item)
    end
  end
  return map
end


---@param val any
---@return string
local function type_name(val)
  local meta = getmetatable(val)
  if binary.is_source(val) then
    return "BinarySource"
  end
  if type(val) == "userdata" and type(meta) == "table" and type(meta.__name) == "string" then
    return meta.__name
  end
  return type(val) == "table" and shape_of(val) == "list" and "a list" or type(val)
end


---@param path string
---@param text string
---@return string
local function with_query(path, text)
  text = string.gsub(text, "^[?&]", "")
  if text == "" then
    return path
  end
  local route, query, fragment = require("core.helpers").part_url(path)
  local joint = query == "" and "?" or string.find(query, "[?&]$") and "" or "&"
  return route .. query .. joint .. text .. fragment
end


-- A raw request's arguments as the pipeline reads them: its headers, query and
-- params as maps, and its method and path as text. A query given as text joins
-- the path. The second answer refuses an argument that is none of these.
---@param given any
---@return table
---@return string?
function M.direct_args(given)
  local args = {}
  if M.given(given) then
    if type(given) ~= "table" or binary.is_source(given) or shape_of(given) == "list" then
      return args, "raw request: takes a map of arguments, got " .. type_name(given)
    end
    for _, name in ipairs({ "path", "method", "headers", "query", "params", "body", "ctrl" }) do
      if M.given(given[name]) then
        args[name] = given[name]
      end
    end
  end

  args.path = M.wire_text(M.plain(args.path))
  args.method = M.wire_text(M.plain(args.method))
  args.method = args.method ~= "" and args.method or "GET"
  args.query = M.plain(args.query)
  if type(args.query) == "string" then
    args.path = with_query(args.path, args.query)
    args.query = nil
  end
  for _, name in ipairs({ "headers", "query", "params" }) do
    local map = M.name_map(args[name])
    if args[name] ~= nil and map == nil then
      return {}, 'raw request: "' .. name .. '" takes names with their values, got ' .. type_name(args[name])
    end
    args[name] = map
  end
  return args, nil
end


-- A whole body that is text: a string, or an object that is one, which a date is
-- not. Nil for any other.
---@param body any
---@return string?
function M.body_text(body)
  if type(body) == "string" then
    return body
  end
  local form = nil
  if type(body) == "table" or type(body) == "userdata" then
    form = own_text(body)
  end
  return form ~= nil and not is_iso(form) and (type(body) == "userdata" or form == step(body)) and form or nil
end


-- A whole body of a type JSON does not know: the transport that sends it decides.
---@param body any
---@return boolean
function M.unknown_body(body)
  return type(body) == "thread" or
    (type(body) == "userdata" and not M.is_null(body) and own_text(body) == nil)
end


-- What a refusal calls a value JSON has no form for, or nil.
---@param val any
---@return string?
local function formless(val)
  if is_loop(val) then
    return tostring(val)
  end
  local kind = type(val)
  if kind == "table" and not binary.is_source(val) then
    local shape = shape_of(val)
    return shape ~= "list" and shape ~= "map" and shape or nil
  end
  return kind ~= "string" and kind ~= "number" and kind ~= "boolean" and type_name(val) or nil
end


-- A copy the struct library writes right, up to the first value without a form,
-- which is refused.
---@param val any
---@param walk table
---@param path string[]
---@return any
local function writable(val, walk, path)
  if walk.refused ~= nil or M.is_null(val) then
    return NULL
  end
  if M.settled(val) then
    return val
  end
  local kind = formless(val)
  if kind ~= nil then
    walk.refused = { place = { table.unpack(path) }, kind = kind }
    return NULL
  end

  local entries, listed = M.entries(val)
  local out = listed and setmetatable({}, LIST) or {}
  for at, entry in ipairs(entries) do
    path[#path + 1] = entry[1]
    out[listed and at or entry[1]] = writable(entry[2], walk, path)
    path[#path] = nil
  end
  return out
end


-- A value's JSON text. The second answer is where the first value is that JSON has
-- no form for, and what it is.
---@param body any
---@param path string[]
---@return string?
---@return { place: string[], kind: string? }?
local function written(body, path)
  local walk = new_walk()
  local val = body
  if type(body) == "table" or type(body) == "userdata" then
    val = plain_in(body, walk)
  end
  if walk.odd or (type(val) ~= "table" and formless(val) ~= nil) then
    val = writable(val, walk, path)
    if walk.refused ~= nil then
      return nil, walk.refused
    end
  end
  local text = vs.jsonify(val, { indent = 0 })
  if text == "__JSONIFY_FAILED__" then
    return nil, { place = {} }
  end
  return text, nil
end


-- A body's JSON text. The second answer names the first value JSON has no form for.
---@param body any
---@param path string[]?
---@return string?
---@return string?
function M.json_body(body, path)
  local text, found = written(body, path or {})
  if found == nil then
    return text, nil
  end
  return nil, "request body: the value" ..
    (0 < #found.place and ' of "' .. table.concat(found.place, ".") .. '"' or "") ..
    " has no JSON form" .. (found.kind ~= nil and " (" .. found.kind .. ")" or "")
end


-- Where the first value in an argument that has no text is, and what a refusal
-- calls it: an item goes out by its own, and what is deeper as JSON. A query sends
-- the fields of an object that has a text of its own, and in a deepObject's map
-- an item of a flat list by its own as well.
---@param val any
---@param name string
---@param query boolean?
---@param deep boolean?
---@return string?
---@return string?
function M.textless(val, name, query, deep)
  val = M.plain(val)
  local kind = formless(val)
  if kind ~= nil then
    return name, kind
  end
  if M.settled(val) or M.is_null(val) or (not query and own_text(val) ~= nil) then
    return nil
  end
  local entries, listed = M.entries(val)
  for _, entry in ipairs(entries) do
    local flat = deep and not listed and M.is_flat(entry[2])
    for _, held in ipairs(flat and M.entries(entry[2]) or { { nil, entry[2] } }) do
      if formless(held[2]) ~= nil or own_text(held[2]) == nil then
        local _, found = written(held[2], { name, entry[1], held[1] })
        if found ~= nil then
          return table.concat(found.place, "."), found.kind or type(held[2])
        end
      end
    end
  end
  return nil
end


-- A raw body as luasocket can send it: an open file is read to its end. The second
-- answer refuses one JSON has no form for.
---@param body any
---@return any
---@return string?
function M.sent_body(body)
  if body == nil or type(body) == "string" or type(body) == "function" then
    return body, nil
  end
  local text = io.type(body) == "file" and body:read("a") or nil
  if text ~= nil then
    return text, nil
  end
  return M.json_body(body)
end


-- Names the first field of a form that holds a value without a text, or nil. In
-- place of a file, a stream is the encoder's to refuse.
---@param data any
---@param files boolean?
---@return string?
function M.form_refusal(data, files)
  local chunks = require("utility.media").chunk_reader
  for _, name in ipairs(vs.ismap(data) and vs.keysof(data) or {}) do
    local val = data[name]
    local listed = vs.islist(val) and formless(val) == nil
    for at, item in ipairs(listed and val or { val }) do
      if not M.settled(item) and not binary.is_source(item) and not (files and chunks(item) ~= nil) then
        local _, refused = M.json_body(item, { name, listed and tostring(at - 1) or nil })
        if refused ~= nil then
          return refused
        end
      end
    end
  end
  return nil
end


return M
