-- ProjectName SDK binary feature
--
-- Moves an entity's bytes through its binary handle: ranges, conditional
-- requests, verified downloads into memory or a plugin's sink, uploads from
-- any source, progress and cancellation. Each call is one run of the
-- entity's own operation. The plugins (stream, fs, digest) are read from the
-- generated config_plugins table, never required here, so a trimmed one
-- leaves nothing behind. Refusals are raised (`error(err, 0)`); the handle
-- answers them as `nil, err`.

local vs = require("utility.struct.struct")
local media = require("utility.media")
local binary = require("utility.binary_source")
local BaseFeature = require("feature.base_feature")

local BinaryFeature = {}
BinaryFeature.__index = BinaryFeature
setmetatable(BinaryFeature, { __index = BaseFeature })


local PROGRESS_INTERVAL = 0.1

local DIGESTS = { "sha-512", "sha-256" }


local function now()
  local ok, socket = pcall(require, "socket")
  if ok and type(socket.gettime) == "function" then
    return socket.gettime()
  end
  return os.time()
end


local function feature_plugins(name)
  local ok, accessor = pcall(require, "config_plugins")
  if ok and type(accessor) == "function" then
    return accessor(name) or {}
  end
  return {}
end


function BinaryFeature.new()
  local self = setmetatable(BaseFeature.new(), BinaryFeature)
  self.version = "0.1.0"
  self.name = "binary"
  self.active = false
  self.options = {}
  self.plugins = {}
  -- The transfers this feature made, and the last transfer's info per
  -- entity and slot; weak keys, so neither keeps one alive.
  self._mine = setmetatable({}, { __mode = "k" })
  self._info = setmetatable({}, { __mode = "k" })
  return self
end


function BinaryFeature:init(ctx, options)
  self.options = type(options) == "table" and options or {}
  self.active = self.options["active"] == true
  self.plugins = {}
  for _, plugin in ipairs(feature_plugins(self.name)) do
    if type(plugin) == "table" and type(plugin.name) == "string" then
      self.plugins[plugin.name] = plugin
    end
  end
  if self.active and type(ctx.client) == "table" then
    rawset(ctx.client, "_binary", self)
  end
end


function BinaryFeature:plugin_names()
  local out = {}
  for name in pairs(self.plugins) do
    out[#out + 1] = name
  end
  table.sort(out)
  return out
end


-- A source constructor of an active plugin, for the client's `binary`.
function BinaryFeature:source(kind)
  local plugin = kind == "stream" and self.plugins.stream or kind == "path" and self.plugins.fs or nil
  return plugin ~= nil and plugin.source or nil
end


function BinaryFeature:info(entity, slot)
  local slots = self._info[entity]
  local info = slots ~= nil and slots[slot] or nil
  return info ~= nil and vs.clone(info) or nil
end


function BinaryFeature:_off(name)
  return self.options[name] == false
end


local function essence(mtype)
  local e = string.match(tostring(mtype or ""), "^[^;]*") or ""
  return string.lower((string.gsub(e, "^%s*(.-)%s*$", "%1")))
end


local function range_header(range)
  if range.last ~= nil then
    return "bytes=-" .. string.format("%d", range.last)
  end
  return "bytes=" .. string.format("%d", range.start) .. "-" ..
    string.format("%d", range.start + range.length - 1)
end


local function whole(n, min)
  return type(n) == "number" and n == math.floor(n) and min <= n
end


local function valid_range(range)
  if type(range) ~= "table" then
    return false
  end
  return (whole(range.last, 1) and range.start == nil and range.length == nil)
    or (whole(range.start, 0) and whole(range.length, 1) and range.last == nil)
end


-- A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
local function declared_type(point, answered)
  if answered == "" then
    return false
  end
  local res = vs.getprop(point, "response")
  local declared = { essence(vs.getprop(res, "media")) }
  local alts = vs.getprop(res, "alternatives")
  for _, alt in ipairs(type(alts) == "table" and alts or {}) do
    declared[#declared + 1] = essence(vs.getprop(alt, "media"))
  end
  for _, m in ipairs(declared) do
    if m ~= "" and (m == answered or m == "*/*"
        or (m:sub(-2) == "/*" and answered:sub(1, #m - 1) == m:sub(1, -2))) then
      return true
    end
  end
  return false
end


local RESERVED = { con = true, prn = true, aux = true, nul = true }

-- The name a server gives a file, made safe to join to a directory: its base
-- name, without control or reserved characters, never `.` or `..`.
function BinaryFeature.safe_name(name)
  if type(name) ~= "string" then
    return nil
  end
  local base = string.match(name, "([^/\\]*)$") or ""
  base = string.gsub(base, '[%c\127:%*%?"<>|]', "")
  base = string.gsub(base, "[%. ]+$", "")
  local bare = string.gsub(string.gsub(base, "%.", ""), "^%s*(.-)%s*$", "%1")
  if bare == "" then
    return nil
  end
  local stem = string.lower(string.match(base, "^[^%.]*"))
  if RESERVED[stem] or string.match(stem, "^com%d$") or string.match(stem, "^lpt%d$") then
    base = "_" .. base
  end
  while 255 < #base do
    local cut = utf8.offset(base, -1) or #base
    base = string.sub(base, 1, cut - 1)
  end
  return base
end


-- RFC 6266: an extended `filename*` wins over a plain `filename`.
function BinaryFeature.disposition_name(header)
  if type(header) ~= "string" or header == "" then
    return nil
  end
  local ext = string.match(header, "[Ff][Ii][Ll][Ee][Nn][Aa][Mm][Ee]%*%s*=%s*[^']*'[^']*'([^;]*)")
  if ext ~= nil then
    local raw = string.gsub(string.gsub(ext, "^%s*(.-)%s*$", "%1"), "%%(%x%x)",
      function(h) return string.char(tonumber(h, 16)) end)
    if utf8.len(raw) ~= nil then
      return BinaryFeature.safe_name(raw)
    end
  end
  local quoted = string.match(header, '[Ff][Ii][Ll][Ee][Nn][Aa][Mm][Ee]%s*=%s*"(.-[^\\])"')
    or string.match(header, '[Ff][Ii][Ll][Ee][Nn][Aa][Mm][Ee]%s*=%s*"()"') and ""
  if quoted ~= nil then
    return BinaryFeature.safe_name((string.gsub(quoted, "\\(.)", "%1")))
  end
  local plain = string.match(header, "[Ff][Ii][Ll][Ee][Nn][Aa][Mm][Ee]%s*=%s*([^;]*)")
  if plain ~= nil then
    return BinaryFeature.safe_name((string.gsub(plain, "^%s*(.-)%s*$", "%1")))
  end
  return nil
end


-- Digest fields: the strongest SHA-2 digest offered, if any.
function BinaryFeature.offered_digest(header)
  if type(header) ~= "string" or header == "" then
    return nil
  end
  local found = {}
  for item in string.gmatch(header, "[^,]+") do
    local alg, value = string.match(item, "^%s*([%w%-]+)%s*=%s*:([%w%+/=]*):%s*$")
    if alg ~= nil then
      found[string.lower(alg)] = value
    end
  end
  for _, alg in ipairs(DIGESTS) do
    if found[alg] ~= nil then
      return { algorithm = alg, value = found[alg] }
    end
  end
  return nil
end


-- What moves bytes, of a plain operation's point: a read, an upload, or nil.
local function moves(ctx)
  local point = ctx.point
  local res = vs.getprop(point, "response")
  if vs.getprop(res, "kind") == "raw" and vs.getprop(res, "binary") == true
      and ctx.transfer ~= nil then
    return "read"
  end
  local body = vs.getprop(point, "body")
  if vs.getprop(body, "kind") == "raw" and vs.getprop(body, "binary") == true then
    return "write"
  end
  if type(ctx.sources) == "table" and next(ctx.sources) ~= nil then
    return "write"
  end
  return nil
end


function BinaryFeature:_denied(ctx, way)
  return ctx:make_error("binary_denied", "This SDK's binary feature is set not to " ..
    (way == "read" and "download" or "upload") .. " bytes (option " .. way .. ": false).")
end


-- A plain operation that moves bytes is held to the switches too; a
-- transfer of this feature's also gets its headers.
function BinaryFeature:PreRequest(ctx)
  local transfer = ctx.transfer
  local way = moves(ctx)
  if way ~= nil and self:_off(way) then
    ctx.out["request"] = self:_denied(ctx, way)
    return
  end
  if type(transfer) ~= "table" or not self._mine[transfer] or ctx.spec == nil then
    return
  end

  ctx.spec.headers = ctx.spec.headers or {}
  local headers = ctx.spec.headers
  local function set(name, value)
    local drop = {}
    for key in pairs(headers) do
      if type(key) == "string" and string.lower(key) == name then
        drop[#drop + 1] = key
      end
    end
    for _, key in ipairs(drop) do
      headers[key] = nil
    end
    headers[name] = tostring(value)
  end

  if transfer.direction == "read" then
    if transfer.range ~= nil then
      set("range", range_header(transfer.range))
    end
    if not self:_off("identity") then
      set("accept-encoding", "identity")
    end
  elseif transfer.repr_digest ~= nil then
    set("repr-digest", transfer.repr_digest)
  end
  if transfer.ifMatch ~= nil then
    set("if-match", transfer.ifMatch)
  end
  if transfer.ifNoneMatch ~= nil then
    set("if-none-match", transfer.ifNoneMatch)
  end
end


-- What an upload's answer says of the stored version.
function BinaryFeature:PreDone(ctx)
  local transfer = ctx.transfer
  if type(transfer) ~= "table" or not self._mine[transfer] or transfer.direction ~= "write" then
    return
  end
  local result = ctx.result or {}
  local info = { status = result.status, size = transfer.count }
  local etag = media.header_value(result.headers, "etag")
  if etag ~= "" then
    info.etag = etag
  end
  transfer.status = info.status
  transfer.info = info
end


local function raise(err)
  error(err, 0)
end


function BinaryFeature:_allowed(call)
  if self:_off(call.direction) then
    raise(self:_denied(call.entity._entctx, call.direction))
  end
end


function BinaryFeature:_plugin(call, name, what)
  local plugin = self.plugins[name]
  if plugin == nil then
    raise(call.entity._entctx:make_error("binary_feature_inactive", what .. " needs the binary " ..
      "feature's " .. name .. " plugin, which this SDK does not have active."))
  end
  return plugin
end


function BinaryFeature:_transfer(call, opts, ctrl)
  local transfer = {
    slot = call.slot,
    direction = call.direction,
    count = 0,
    attempt = 0,
  }
  for _, key in ipairs({ "ifMatch", "ifNoneMatch" }) do
    if type(opts) == "table" and type(opts[key]) == "string" then
      transfer[key] = opts[key]
    end
  end
  local last = 0
  local progress = type(ctrl) == "table" and ctrl.progress or nil
  transfer.tick = function(final)
    local t = now()
    if type(progress) == "function" and (final == true or PROGRESS_INTERVAL <= t - last) then
      last = t
      -- A callback that errors is the caller's own; cancelling is the signal's job.
      pcall(progress, {
        slot = transfer.slot, direction = transfer.direction, count = transfer.count,
        total = transfer.total, attempt = transfer.attempt, restarted = 1 < transfer.attempt,
      })
    end
  end
  self._mine[transfer] = true
  return transfer
end


local function with(ctrl, transfer)
  local out = {}
  for k, v in pairs(type(ctrl) == "table" and ctrl or {}) do
    out[k] = v
  end
  out.transfer = transfer
  return out
end


function BinaryFeature:_run(call, data, ctrl, transfer)
  local _, err = call.entity[call.op](call.entity, data, with(ctrl, transfer))
  if err ~= nil then
    raise(err)
  end
end


function BinaryFeature:_finish(call, transfer)
  transfer.tick(true)
  self:_record(call, transfer)
end


function BinaryFeature:_record(call, transfer)
  if transfer.info ~= nil then
    local slots = self._info[call.entity] or {}
    slots[call.slot] = transfer.info
    self._info[call.entity] = slots
  end
end


local function cancel_body(response)
  if type(response) == "table" and type(response.cancel) == "function" then
    pcall(response.cancel)
  end
end


-- Every chunk of a response body: from its reader where it has one, else
-- the whole body as one chunk.
local function body_chunks(response)
  if type(response.stream) == "function" then
    return response.stream
  end
  local body = response.body
  return function()
    local out = body
    body = nil
    return type(out) == "string" and out or nil
  end
end


function BinaryFeature:_read(call, opts, ctrl, sink, mode)
  self:_allowed(call)
  local range = type(opts) == "table" and opts.range or nil
  if range ~= nil and not valid_range(range) then
    raise(call.entity._entctx:make_error("binary_range_invalid", "A range is { start, length } " ..
      "or { last }, in whole bytes, with length and last at least 1."))
  end
  local transfer = self:_transfer(call, opts, ctrl)
  if range ~= nil then
    transfer.range = { start = range.start, length = range.length, last = range.last }
  end
  transfer.acceptWhole = type(opts) == "table" and opts.acceptWhole == true
  local signal = type(ctrl) == "table" and type(ctrl.signal) == "function" and ctrl.signal or nil
  transfer.receive = function(ctx, response)
    return self:_receive(ctx, response, transfer, sink, mode, signal)
  end

  self:_run(call, call.select, ctrl, transfer)

  if mode ~= "defer" then
    self:_finish(call, transfer)
  end
  return transfer
end


function BinaryFeature:_receive(ctx, response, transfer, sink, mode, signal)
  local ok, expect = pcall(self._expect, self, ctx, response, transfer, mode)
  if not ok then
    cancel_body(response)
    raise(expect)
  end

  local chunks = self:_verified(ctx, response, transfer, expect, signal)
  if mode == "defer" or sink == nil then
    transfer.chunks = chunks
    return
  end

  local sok, out = pcall(sink, ctx, transfer)
  if not sok then
    cancel_body(response)
    raise(out)
  end
  local cok, err = pcall(function()
    while true do
      local chunk = chunks()
      if chunk == nil then
        break
      end
      out.write(chunk)
    end
    out.commit()
  end)
  if not cok then
    pcall(out.abort)
    cancel_body(response)
    raise(err)
  end
end


-- The checks an answer must pass before a byte of it is taken, and what its
-- body must then add up to.
function BinaryFeature:_expect(ctx, response, transfer, mode)
  local headers = response.headers
  local function hv(name) return media.header_value(headers, name) end
  local status = response.status
  local info = { status = status }
  transfer.status = status
  transfer.info = info

  local encoding = essence(hv("content-encoding"))
  local encoded = encoding ~= "" and encoding ~= "identity"
  if encoded and not self:_off("identity") then
    raise(ctx:make_error("binary_type_unexpected", "The server answered a file compressed " ..
      "(content-encoding " .. encoding .. "), which a file transfer never decodes."))
  end

  local mtype = essence(hv("content-type"))
  if not declared_type(ctx.point, mtype) then
    raise(ctx:make_error("binary_type_unexpected", "The server answered " ..
      (mtype == "" and "no media type" or mtype) .. " where the operation declares " ..
      essence(vs.getpath(ctx.point, "response.media")) .. "."))
  end
  info.type = mtype

  local etag = hv("etag")
  if etag ~= "" then
    info.etag = etag
  end
  local name = BinaryFeature.disposition_name(hv("content-disposition"))
  if name ~= nil then
    info.name = name
  end

  local cl = string.match(hv("content-length"), "^%s*(%d+)%s*$")
  local declared = (cl ~= nil and not encoded) and tonumber(cl) or nil
  local length = declared
  local range = transfer.range

  if status == 206 then
    local first, lastbyte, total = string.match(hv("content-range"),
      "^%s*[Bb][Yy][Tt][Ee][Ss]%s+(%d+)%-(%d+)/(%S+)%s*$")
    first, lastbyte = tonumber(first), tonumber(lastbyte)
    total = tonumber(total)
    local asked = false
    if range ~= nil and first ~= nil and lastbyte ~= nil then
      if range.last ~= nil then
        if total ~= nil then
          asked = lastbyte == total - 1 and lastbyte - first + 1 == math.min(range.last, total)
        else
          asked = lastbyte - first + 1 <= range.last
        end
      else
        local want = range.start + range.length - 1
        asked = first == range.start and first <= lastbyte and (lastbyte == want
          or (total ~= nil and lastbyte == total - 1 and lastbyte < want))
      end
    end
    if not asked then
      raise(ctx:make_error("binary_truncated", range == nil and
        "The server answered part of a file where the whole was asked for." or
        "The server answered a range other than the one asked for (" ..
        string.sub(range_header(range), 7) .. ")."))
    end
    length = lastbyte - first + 1
    info.range = { start = first, ["end"] = lastbyte, total = total }
    if total ~= nil then
      info.size = total
    end
  elseif range ~= nil and not transfer.acceptWhole then
    raise(ctx:make_error("binary_range_ignored", "The server answered the whole file where a " ..
      "range was asked for; pass acceptWhole: true to take it."))
  elseif declared ~= nil then
    info.size = declared
  end

  transfer.total = length

  local memory = mode == "memory"
  local max = vs.getprop(ctx.options, "maxBuffer")
  max = type(max) == "number" and max or 16777216
  if memory and length ~= nil and length > max then
    raise(ctx:make_error("binary_too_large", "response: body of " .. string.format("%d", length) ..
      " bytes exceeds maxBuffer (" .. string.format("%d", max) .. " bytes)"))
  end

  local offered = status ~= 206 and hv("repr-digest") or nil
  local digest = BinaryFeature.offered_digest(hv("content-digest"))
    or (offered ~= nil and BinaryFeature.offered_digest(offered) or nil)
  local require_digest = self.options.requireDigest == true
  if digest == nil and require_digest then
    raise(ctx:make_error("binary_digest_required", "The server offered no SHA-256 or SHA-512 " ..
      "digest, and this SDK requires one (option requireDigest)."))
  end
  if digest ~= nil then
    if self.plugins.digest == nil and require_digest then
      raise(ctx:make_error("binary_feature_inactive", "A digest cannot be verified without the " ..
        "binary feature's digest plugin, which this SDK does not have active."))
    end
    info.digest = { algorithm = digest.algorithm, verified = false }
  end

  local maxbytes = type(self.options.maxBytes) == "number" and self.options.maxBytes or 1073741824
  return {
    length = length,
    cap = memory and max or (length == nil and maxbytes or nil),
    capname = memory and "maxBuffer" or "maxBytes",
    digest = self.plugins.digest ~= nil and digest or nil,
  }
end


-- The body's chunks, counted and hashed as they pass: a reader whose last
-- read fails when the count or the digest is not what the answer declared.
function BinaryFeature:_verified(ctx, response, transfer, expect, signal)
  local hasher = expect.digest ~= nil and self.plugins.digest.hasher(expect.digest.algorithm) or nil
  transfer.attempt = transfer.attempt + 1
  transfer.count = 0
  local next_chunk = body_chunks(response)
  local done = false

  return function()
    if done then
      return nil
    end
    if signal ~= nil and signal() then
      done = true
      cancel_body(response)
      raise(ctx:make_error("request_aborted", "request aborted"))
    end
    local chunk, failed = next_chunk()
    if chunk ~= nil then
      transfer.count = transfer.count + #chunk
      if expect.length ~= nil and expect.length < transfer.count then
        done = true
        raise(ctx:make_error("binary_truncated", "The server sent more than the " ..
          string.format("%d", expect.length) .. " bytes it declared."))
      end
      if expect.cap ~= nil and expect.cap < transfer.count then
        done = true
        raise(ctx:make_error("binary_too_large", "response: body is longer than " ..
          expect.capname .. " (" .. string.format("%d", expect.cap) .. " bytes)"))
      end
      if hasher ~= nil then
        hasher.update(chunk)
      end
      transfer.tick()
      return chunk
    end

    done = true
    if failed ~= nil and expect.length == nil then
      raise(failed)
    end
    if expect.length ~= nil and transfer.count ~= expect.length then
      raise(ctx:make_error("binary_truncated", "The server sent " ..
        string.format("%d", transfer.count) .. " of the " .. string.format("%d", expect.length) ..
        " bytes it declared."))
    end
    if hasher ~= nil then
      if hasher.digest() ~= expect.digest.value then
        raise(ctx:make_error("binary_digest_mismatch", "The file does not match its " ..
          expect.digest.algorithm .. " digest."))
      end
      transfer.info.digest.verified = true
    end
    return nil
  end
end


function BinaryFeature:bytes(call, opts, ctrl)
  local transfer = self:_read(call, opts, ctrl, function(_ctx, into)
    local chunks = {}
    return {
      write = function(chunk) chunks[#chunks + 1] = chunk end,
      commit = function() into.bytes = table.concat(chunks) end,
      abort = function() chunks = {} end,
    }
  end, "memory")
  return transfer.bytes or "", nil
end


function BinaryFeature:stream(call, opts, ctrl)
  local plugin = self:_plugin(call, "stream", "stream()")
  local transfer = self:_read(call, opts, ctrl, nil, "defer")
  self:_record(call, transfer)
  return plugin.readable(transfer.chunks, transfer), nil
end


function BinaryFeature:pipe(call, sink, opts, ctrl)
  local plugin = self:_plugin(call, "stream", "pipe()")
  local target = plugin.sink(call.entity._entctx, sink)
  self:_read(call, opts, ctrl, function() return target end, "sink")
  return call.entity, nil
end


function BinaryFeature:save(call, path, opts, ctrl)
  local plugin = self:_plugin(call, "fs", "save()")
  self:_allowed(call)
  local file = plugin.target(call.entity._entctx, path, opts)
  self:_read(call, opts, ctrl, function(ctx) return plugin.sink(ctx, file, opts) end, "sink")
  return call.entity, nil
end


function BinaryFeature:saveInto(call, dir, opts, ctrl)
  local plugin = self:_plugin(call, "fs", "saveInto()")
  self:_allowed(call)
  local into = plugin.directory(call.entity._entctx, dir)
  self:_read(call, opts, ctrl, function(ctx, transfer)
    local name = transfer.info.name or BinaryFeature.safe_name(type(opts) == "table" and opts.name or nil)
    if name == nil then
      raise(ctx:make_error("binary_path_refused", "The server gave no usable file name, and " ..
        "saveInto() was given none in its name option."))
    end
    local file = plugin.target(ctx, plugin.inside(ctx, into, name), opts)
    return plugin.sink(ctx, file, opts)
  end, "sink")
  return call.entity, nil
end


function BinaryFeature:put(call, source, opts, ctrl)
  self:_allowed(call)
  local transfer = self:_transfer(call, opts, ctrl)
  if binary.is_source(source) then
    transfer.total = source:size()
  elseif type(source) == "string" then
    transfer.total = #source
  end

  if type(opts) == "table" and opts.digest ~= nil then
    transfer.repr_digest = self:_upload_digest(call, source, opts.digest)
  end

  local data = {}
  for k, v in pairs(call.select) do
    data[k] = v
  end
  data[media.RAW_BODY] = source
  self:_run(call, data, ctrl, transfer)

  if transfer.attempt == 0 then
    transfer.attempt = 1
    transfer.count = transfer.total or 0
  end
  self:_finish(call, transfer)
  return call.entity, nil
end


function BinaryFeature:_upload_digest(call, source, algorithm)
  local plugin = self:_plugin(call, "digest", "put() with a digest")
  local ctx = call.entity._entctx
  if algorithm ~= "sha-256" and algorithm ~= "sha-512" then
    raise(ctx:make_error("binary_source_refused", "A digest is sha-256 or sha-512."))
  end
  local src = binary.is_source(source) and source
    or (type(source) == "string" and binary.binary.bytes(source) or nil)
  if src == nil or not src:replayable() then
    raise(ctx:make_error("binary_source_refused", "A digest is sent only for a source that can " ..
      "be read twice: bytes or a file."))
  end
  local hasher = plugin.hasher(algorithm)
  local reader = src:open(ctx)
  while true do
    local chunk = reader()
    if chunk == nil then
      break
    end
    hasher.update(chunk)
  end
  return algorithm .. "=:" .. hasher.digest() .. ":"
end


return BinaryFeature
