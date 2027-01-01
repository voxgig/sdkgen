-- ProjectName SDK utility: binary sources

local vs = require("utility.struct.struct")
local media = require("utility.media")
local ascii = require("utility.ascii")

local M = {}

local MAXDEPTH = 32
local NULLMARK = "__NULL__"


-- What every source answers: its size when known, whether it can be read
-- again for another attempt, and a fresh reader of its content. A string is
-- the only carrier of bytes here, so a source is a table whose metatable
-- marks it one, which tells file content from any other string. Lua's reader
-- idiom is an ltn12 source: a function answering the next chunk, nil at the
-- end, or nil and an error. A source serialised anywhere is described, never
-- copied, and never names a path.
local SourceBase = { binary_source = true }
SourceBase.__index = SourceBase
M.SourceBase = SourceBase


-- A source class: its instances share these methods, and the marker.
---@param kind string
---@return table
function M.source_class(kind)
  local class = setmetatable({ binary_source = true, kind = kind }, { __index = SourceBase })
  class.__index = class
  class.to_record = function(self) return self:describe() end
  class.__tojson = function(self) return require("dkjson").encode(self:describe()) end
  class.__tostring = function(self) return "BinarySource " .. kind end
  return class
end


function SourceBase:size() return nil end
function SourceBase:replayable() return false end

-- A source that is not replayable and has been read.
function SourceBase:spent() return false end

function SourceBase:describe()
  return { ["binary$"] = self.kind, size = self:size(), type = self.type }
end

function SourceBase:named(opts)
  opts = type(opts) == "table" and opts or {}
  if type(opts.name) == "string" then
    self.name = opts.name
  end
  if type(opts.type) == "string" and opts.type ~= "" then
    self.type = opts.type
  end
  return self
end


-- File content a caller hands the SDK, held as given: nothing here reads a
-- path.
local BinarySource = M.source_class("bytes")
M.BinarySource = BinarySource

function BinarySource:size() return #self.data end
function BinarySource:replayable() return true end

function BinarySource:open(ctx)
  return self:open_at(ctx, 0)
end

-- From an offset, at most `length` bytes where given.
function BinarySource:open_at(_ctx, offset, length)
  local data = string.sub(self.data, offset + 1, length ~= nil and offset + length or -1)
  return function()
    local out = data
    data = nil
    return out
  end
end


---@param value any
---@return boolean
function M.is_source(value)
  local mt = getmetatable(value)
  return type(mt) == "table" and mt.binary_source == true
end


-- A source read from memory: core sends its bytes as they are.
---@param value any
---@return boolean
function M.in_memory(value)
  return getmetatable(value) == BinarySource
end


local function bytes(data, opts)
  local self = setmetatable({ kind = "bytes" }, BinarySource)
  self.data = data == nil and "" or tostring(data)
  return self:named(opts)
end


-- The one source core builds: `client.binary.bytes(data, { name =, type = })`.
M.binary = { bytes = bytes }


-- What a write was handed, as a source; nil for what is none, such as a bare
-- stream.
---@param value any
---@return table?
function M.as_source(value)
  if M.is_source(value) then
    return value
  end
  return type(value) == "string" and bytes(value) or nil
end


-- A caller's bare stream can be read once: read into memory, within maxBuffer, so
-- that a retry sends the same bytes. The caller's signal ends it between reads, as
-- nothing interrupts one.
---@param ctx ProjectNameContext
---@param stream any
---@return string?
---@return any
function M.stream_bytes(ctx, stream)
  local optionmod = require("utility.option")
  local cancelled = require("core.control").cancelled
  local buffer = optionmod.OPTION["limit.buffer"]
  local max = optionmod.option(ctx, buffer)
  max = type(max) == "number" and max or 16777216
  local read, signal = media.chunk_reader(stream), type(ctx.ctrl) == "table" and ctx.ctrl.signal or nil
  local parts, size, refused = {}, 0, nil
  while refused == nil do
    local chunk, err = read()
    if cancelled(signal) then
      refused = ctx:make_error("request_aborted", "request aborted")
    elseif chunk == nil and err == nil then
      return table.concat(parts), nil
    elseif chunk == nil then
      refused = err
    else
      size = size + #chunk
      parts[#parts + 1] = chunk
      refused = max < size and ctx:make_error("binary_too_large", "A stream given as the body is read into " ..
        "memory before it is sent, and this one is longer than " .. buffer.path .. " (" ..
        string.format("%d", max) .. " bytes): send it as client.binary.stream(...), which " ..
        "the binary feature streams.") or nil
    end
  end
  if io.type(stream) == "file" then
    stream:close()
  end
  return nil, refused
end


-- The source constructors, the file at a link, and the end of an upload session.
-- Those beyond bytes belong to a plugin of the binary feature, reached through the
-- client while it is active.
---@param client table
---@return table
function M.make_binary(client)
  local function make(plugin, kind, ...)
    local feature = rawget(client, "_binary")
    local source = feature ~= nil and feature:source(kind) or nil
    if type(source) ~= "function" then
      error(client:get_root_ctx():make_error("binary_feature_inactive", "client.binary." .. kind ..
        "() needs the binary feature's " .. plugin .. ", which this SDK does not have active."), 0)
    end
    return source(client:get_root_ctx(), ...)
  end
  return {
    bytes = bytes,
    stream = function(...) return make("stream plugin", "stream", ...) end,
    path = function(...) return make("fs plugin", "path", ...) end,
    -- A file at a URL the caller holds, moved as a slot handle moves an entity's.
    -- The options are method, headers, type, digest, expires, and session, the
    -- kind of upload session that the URL opens.
    link = function(...) return make("indirect plugin", "link", ...) end,
    -- Ends the upload session that a slot's token names, with what it holds.
    -- True, or nil and the refusal, as an operation answers one.
    abort = function(...)
      local ok, err = pcall(make, "indirect plugin", "abort", ...)
      if not ok then
        return nil, err
      end
      return true, nil
    end,
  }
end


-- A body that streams from its sources, read part by part per attempt: only
-- a source of the binary feature's plugins makes one. Parts are literal
-- bytes and sources, in wire order.
local BodyPlan = {}
BodyPlan.__index = BodyPlan
M.BodyPlan = BodyPlan

---@param parts table
---@param mtype string?
---@return table
function M.plan(parts, mtype)
  -- `failure`: what a source raised while the transport read it, which the
  -- transport reports as its own failure.
  return setmetatable({ parts = parts, type = mtype }, BodyPlan)
end

-- Text cut to at most `max` bytes of UTF-8, before a lead byte: never inside
-- a character.
---@param text string
---@param max integer
---@return string
function M.cut_utf8(text, max)
  if #text <= max then
    return text
  end
  local at = max
  while 0 < at and (string.byte(text, at + 1) & 0xC0) == 0x80 do
    at = at - 1
  end
  return string.sub(text, 1, at)
end

---@param value any
---@return boolean
function M.is_plan(value)
  return getmetatable(value) == BodyPlan
end

function BodyPlan:size()
  local size = 0
  for _, part in ipairs(self.parts) do
    local n = type(part) == "string" and #part or part:size()
    if n == nil then
      return nil
    end
    size = size + n
  end
  return size
end

function BodyPlan:replayable()
  for _, part in ipairs(self.parts) do
    if type(part) ~= "string" and not part:replayable() then
      return false
    end
  end
  return true
end

function BodyPlan:spent()
  for _, part in ipairs(self.parts) do
    if type(part) ~= "string" and part:spent() then
      return true
    end
  end
  return false
end

-- One attempt's body, as an ltn12 source. The bytes of its sources are counted
-- into the transfer, not those of a form around them. A source's failure is kept,
-- and the transport told only that the body failed.
function BodyPlan:open(ctx)
  local plan = self
  local at = 1
  local reader = nil
  local transfer = ctx.transfer
  if type(transfer) == "table" then
    transfer.attempt = (transfer.attempt or 0) + 1
    transfer.count = 0
  end
  local function counted(chunk)
    if type(transfer) == "table" then
      transfer.count = transfer.count + #chunk
      if type(transfer.tick) == "function" then
        transfer.tick()
      end
    end
    return chunk
  end
  local function next_chunk()
    while true do
      if reader ~= nil then
        local chunk = reader()
        if chunk ~= nil and chunk ~= "" then
          return counted(chunk)
        end
        if chunk == nil then
          reader = nil
        end
      else
        local part = plan.parts[at]
        if part == nil then
          return nil
        end
        at = at + 1
        if type(part) == "string" then
          if part ~= "" then
            return part
          end
        else
          reader = part:open(ctx)
        end
      end
    end
  end
  return function()
    local ok, chunk = pcall(next_chunk)
    if not ok then
      plan.failure = chunk
      return nil, "the request body failed"
    end
    return chunk
  end
end

-- A request that declares no bytes is whole with its headers, so what its
-- sources give is seen before they go.
function BodyPlan:check_empty(body)
  if self:size() ~= 0 then
    return nil
  end
  body()
  return self.failure
end

-- Every source of the plan let go: a caller's stream not read to its end is
-- closed, whatever ended the request.
function BodyPlan:release()
  for _, part in ipairs(self.parts) do
    if type(part) == "table" and type(part.release) == "function" then
      pcall(part.release, part)
    end
  end
end

function BodyPlan:describe()
  return { ["binary$"] = "stream", size = self:size(), type = self.type }
end

BodyPlan.to_record = BodyPlan.describe
BodyPlan.__tojson = function(self) return require("dkjson").encode(self:describe()) end


-- A body streamed from its sources, as the transport contract's request
-- reader: an ltn12 source, which luasocket reads as it sends. Sized where
-- every part is, and opened again for another attempt only where every
-- source can be read again.
---@param ctx ProjectNameContext
---@param plan table
---@param fetchdef table
function M.plan_body(ctx, plan, fetchdef)
  fetchdef["body"] = plan:open(ctx)
  local headers = {}
  for name, value in pairs(fetchdef["headers"] or {}) do
    if type(name) ~= "string" or ascii.lower(name) ~= "content-length" then
      headers[name] = value
    end
  end
  local size = plan:size()
  if size ~= nil then
    headers["content-length"] = tostring(size)
  end
  fetchdef["headers"] = headers
  if plan:replayable() then
    fetchdef["reopen"] = function() return plan:open(ctx) end
  end
end


local function sorted_keys(tbl)
  local keys = {}
  for k in pairs(tbl) do
    keys[#keys + 1] = k
  end
  table.sort(keys, function(a, b)
    if type(a) == type(b) then
      return ascii.less(a, b)
    end
    return type(a) == "number"
  end)
  return keys
end


-- The path of the first source in a value, or nil.
local function source_at(value, path, depth, seen)
  if type(value) ~= "table" or MAXDEPTH <= depth or seen[value] or
    require("utility.plain").settled(value) then
    return nil
  end
  if M.is_source(value) then
    return path
  end
  seen[value] = true
  for _, key in ipairs(sorted_keys(value)) do
    local kp = type(key) == "number" and tostring(key - 1) or tostring(key)
    local found = source_at(value[key], path == "" and kp or path .. "." .. kp, depth + 1, seen)
    if found ~= nil then
      return found
    end
  end
  return nil
end


---@param value any
---@return string?
function M.source_in(value)
  return source_at(value, "", 0, {})
end


-- The data keys whose values are file content: a multipart or form body's
-- binary fields, and the whole of a raw body.
---@param point table?
---@return string[]
function M.binary_names(point)
  local body = vs.getprop(point, "body")
  local kind = vs.getprop(body, "kind")
  if kind == "raw" then
    return { media.RAW_BODY }
  end
  local names = {}
  if kind == "multipart" or kind == "form" then
    local fields = vs.getprop(body, "fields")
    for _, field in ipairs(type(fields) == "table" and fields or {}) do
      if type(field) == "table" and field.binary == true and type(field.name) == "string" then
        names[#names + 1] = field.name
      end
    end
  end
  return names
end


-- Moves the values of binary fields out of the request data, before a hook,
-- a transform, validation or clean reads it. A source anywhere else is
-- refused: answers the error, else nil.
---@param ctx ProjectNameContext
---@return ProjectNameError?
function M.lift_sources(ctx)
  if ctx.sources ~= nil then
    return nil
  end

  local lifted = {}
  local reqdata = ctx.reqdata
  if type(reqdata) == "table" then
    local copy = nil
    for _, name in ipairs(M.binary_names(ctx.point)) do
      if reqdata[name] ~= nil then
        if copy == nil then
          copy = {}
          for k, v in pairs(reqdata) do
            copy[k] = v
          end
        end
        lifted[name] = copy[name]
        copy[name] = nil
      end
    end
    reqdata = copy or reqdata
  end

  local stray = source_at(reqdata, "", 0, {}) or source_at(ctx.reqmatch, "", 0, {})
  if stray ~= nil then
    return ctx:make_error("binary_source_refused", 'A binary source was passed in "' ..
      stray .. '", which is not a field the operation declares binary.')
  end

  ctx.reqdata = reqdata
  ctx.sources = lifted
  return nil
end


-- A response the model declares to be bytes is read only through the
-- entity's binary handle, never into its data.
---@param ctx ProjectNameContext
---@return ProjectNameError?
function M.bytes_refused(ctx)
  local response = vs.getprop(ctx.point, "response")
  if vs.getprop(response, "kind") ~= "raw" or vs.getprop(response, "binary") ~= true
      or (ctx.ctrl ~= nil and ctx.ctrl.transfer ~= nil) then
    return nil
  end
  local action = vs.getprop(vs.getprop(ctx.point, "select"), "$action")
  local call = action == nil and "binary()" or "binary('" .. tostring(action) .. "')"
  local op = ctx.op or {}
  return ctx:make_error("binary_sink_required", 'Operation "' .. tostring(op.name) ..
    '" on entity "' .. tostring(op.entity) .. '" answers bytes, which never enter the ' ..
    "entity's data: read them with entity:" .. call .. ":bytes().")
end


local function absent(value)
  return value == NULLMARK or not require("utility.plain").given(value)
end


-- A plain value as the text of a form pair or a multipart part.
---@param value any
---@return string
function M.item_text(value)
  if type(value) == "table" then
    return (require("utility.plain").json_body(value)) or ""
  end
  return ascii.text(value)
end


-- A plain value as the pairs that brackets send: a map's under each name, a list's
-- under [] where every item is plain, else under its position. A null sends
-- nothing, and a list or a map that `whole` names stays one value.
---@param name string
---@param value any
---@param whole (fun(val: table): boolean)?
---@return table[]
function M.deep_pairs(name, value, whole)
  local function holds(val)
    return type(val) == "table" and not absent(val) and not M.is_source(val) and not (whole ~= nil and whole(val))
  end
  if not holds(value) then
    return absent(value) and {} or { { name, value } }
  end
  local entries, listed = require("utility.plain").entries(value)
  local nested = not listed
  for _, entry in ipairs(entries) do
    nested = nested or holds(entry[2])
  end
  local out = {}
  for _, entry in ipairs(entries) do
    for _, pair in ipairs(M.deep_pairs(name .. "[" .. (nested and entry[1] or "") .. "]", entry[2], whole)) do
      out[#out + 1] = pair
    end
  end
  return out
end


-- The values a form or multipart body carries, in wire order: the fields the
-- model declares, in its order, then any other key of the data, in code point
-- order. An array repeats its field per item, or is one value joined by the
-- field's `join`; an absent or null value sends nothing.
---@param body any
---@param data any
---@param lifted table
---@return table[]
function M.body_items(body, data, lifted)
  local fields = {}
  local declared = {}
  local fdefs = vs.getprop(body, "fields")
  for _, field in ipairs(type(fdefs) == "table" and fdefs or {}) do
    if type(field) == "table" and type(field.name) == "string" then
      fields[#fields + 1] = field
      declared[field.name] = field
    end
  end
  local plain = type(data) == "table" and not M.is_source(data) and data or {}
  lifted = lifted or {}

  local names = {}
  for _, field in ipairs(fields) do
    if plain[field.name] ~= nil or lifted[field.name] ~= nil then
      names[#names + 1] = field.name
    end
  end
  local rest = {}
  for key in pairs(plain) do
    if type(key) == "string" and declared[key] == nil then
      rest[#rest + 1] = key
    end
  end
  table.sort(rest, ascii.less)
  for _, key in ipairs(rest) do
    names[#names + 1] = key
  end

  local items = {}
  for _, name in ipairs(names) do
    local field = declared[name] or { name = name }
    local value = lifted[name]
    if value == nil then
      value = plain[name]
    end
    local file = field.binary == true
    if field.style == "deepObject" then
      for _, pair in ipairs(M.deep_pairs(name, require("utility.plain").plain(value))) do
        items[#items + 1] = { name = pair[1], field = field, binary = file, value = pair[2] }
      end
    elseif not absent(value) then
      if type(value) == "table" and not M.is_source(value) and vs.islist(value) then
        local present = {}
        for _, item in ipairs(value) do
          if not absent(item) then
            present[#present + 1] = item
          end
        end
        if not file and type(field.join) == "string" then
          local texts = {}
          for i, item in ipairs(present) do
            texts[i] = M.item_text(item)
          end
          items[#items + 1] = { name = name, field = field, binary = file,
            value = table.concat(texts, field.join) }
        else
          for _, item in ipairs(present) do
            items[#items + 1] = { name = name, field = field, binary = file, value = item }
          end
        end
      else
        items[#items + 1] = { name = name, field = field, binary = file, value = value }
      end
    end
  end
  return items
end


return M
