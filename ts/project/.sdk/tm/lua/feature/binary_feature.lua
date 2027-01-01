-- ProjectName SDK binary feature
--
-- Moves an entity's bytes through its binary handle: ranges, conditional
-- requests, verified downloads into memory or a plugin's sink, uploads from
-- any source, progress and cancellation. Each call is one run of the
-- entity's own operation. The plugins (stream, fs, digest, resume and the
-- session dialects) are read from the generated config_plugins table, never
-- required here, so a trimmed one leaves nothing behind. An upload session's
-- driver is the feature's own (binary_session). Refusals are raised (`error(err, 0)`); the handle
-- answers them as `nil, err`.

local vs = require("utility.struct.struct")
local media = require("utility.media")
local binary = require("utility.binary")
local xfer = require("utility.transfer")
local optionmod = require("utility.option")
local Control = require("core.control")
local helpers = require("core.helpers")
local BaseFeature = require("feature.base_feature")
local session = require("feature.binary.binary_session")
local ascii = require("utility.ascii")

local BinaryFeature = {}
BinaryFeature.__index = BinaryFeature
setmetatable(BinaryFeature, { __index = BaseFeature })


local PROGRESS_INTERVAL = 0.1

local ATTEMPTS = 5

-- How often a wait looks at the call's signal, in seconds.
local POLL = 0.05

local DIGESTS = { "sha-512", "sha-256" }

local cancel_body = xfer.cancel_body

local function raise(err)
  error(err, 0)
end

local reported

local MAX_BUFFER = 16777216
local MAX_BYTES = 1073741824


local function now()
  local ok, socket = pcall(require, "socket")
  if ok and type(socket.gettime) == "function" then
    return socket.gettime()
  end
  return os.time()
end


-- Only an absent config_plugins (the raw tm/ tree) means no plugins: one
-- that fails to load is raised, not read as an empty set.
local function feature_plugins(name)
  local ok, accessor = pcall(require, "config_plugins")
  if not ok then
    if type(accessor) == "string"
      and accessor:find("^module '[^']*config_plugins' not found") ~= nil
    then
      return {}
    end
    error(accessor, 0)
  end
  if type(accessor) == "function" then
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
  -- By entity and slot, its token's holder and what of it is that slot's own.
  -- Each slot that keeps the same upload session shares one holder: what ends
  -- the session empties it.
  self._tokens = setmetatable({}, { __mode = "k" })
  -- Each holder by its session's URL: it goes when no slot has it any more.
  self._open = setmetatable({}, { __mode = "v" })
  self._sessions = session.Sessions.new(self)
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


-- An upload session entity's driver: send(), token() and resume().
function BinaryFeature:session(entity, def)
  return self._sessions:driver(entity, def)
end


function BinaryFeature:plugin_names()
  local out = {}
  for name in pairs(self.plugins) do
    out[#out + 1] = name
  end
  table.sort(out, ascii.less)
  return out
end


local SOURCES = { stream = "stream", path = "fs", link = "indirect", abort = "indirect" }

-- What an active plugin adds to the client's `binary`.
function BinaryFeature:source(kind)
  local plugin = self.plugins[SOURCES[kind]]
  return plugin ~= nil and plugin[kind == "abort" and "abort" or "source"] or nil
end


-- How an upload session at a link is spoken, where this SDK has its dialect.
function BinaryFeature:_spoken(dialect)
  local plugin = self.plugins[session.session_plugin(dialect)]
  return plugin ~= nil and plugin.link or nil
end


function BinaryFeature:info(entity, slot)
  local slots = self._info[entity]
  local info = slots ~= nil and slots[slot] or nil
  return info ~= nil and vs.clone(info) or nil
end


local function copied(map)
  local out = {}
  for k, v in pairs(type(map) == "table" and map or {}) do
    out[k] = v
  end
  return out
end


function BinaryFeature:token(entity, slot)
  local found = (self._tokens[entity] or {})[slot]
  if found == nil or found.kept.token == nil then
    return nil
  end
  local token = copied(found.kept.token)
  for name, value in pairs(found.own) do
    token[name] = value
  end
  return vs.clone(token)
end


-- The slot's last kept partial, a convenience: the call that kept it also has
-- it on its error.
function BinaryFeature:_keep_token(entity, slot, token, kept, own)
  kept = kept or {}
  kept.token = vs.clone(token)
  local slots = self._tokens[entity] or {}
  slots[slot] = { kept = kept, own = own or {} }
  self._tokens[entity] = slots
end


-- An upload session's token, which its URL alone finds again. One that is
-- `begun`, so of bytes that this call has not sent, gives way to any that is
-- there, which may hold their digest.
function BinaryFeature:_keep_session(entity, slot, token, begun)
  local kept = self._open[token.url] or {}
  self._open[token.url] = kept
  self:_keep_token(entity, slot, begun and kept.token or token, kept,
    { entity = token.entity, slot = slot, match = token.match, completes = token.completes })
end


function BinaryFeature:_drop_session(url)
  local kept = self._open[url]
  if kept ~= nil then
    kept.token = nil
  end
  self._open[url] = nil
end


-- A call forgets the slot's token only when it is that call's own partial.
function BinaryFeature:_drop_token(entity, slot, part)
  local slots = self._tokens[entity] or {}
  local token = slots[slot] ~= nil and slots[slot].kept.token or nil
  if token ~= nil and token.part == part then
    slots[slot] = nil
  end
end


function BinaryFeature:_off(name)
  return self.options[name] == false
end


local function range_header(range)
  if range.last ~= nil then
    return "bytes=-" .. string.format("%d", range.last)
  end
  return "bytes=" .. string.format("%d", range.start) .. "-" ..
    string.format("%d", range.start + range.length - 1)
end


local function whole(n, min)
  return xfer.numeric_option(n, nil, min) ~= nil
end


-- Whole numbers, and an end within 2^53 - 1.
local function valid_range(range)
  if type(range) ~= "table" then
    return false
  end
  return (whole(range.last, 1) and range.start == nil and range.length == nil)
    or (whole(range.start, 0) and whole(range.length, 1) and range.last == nil
      and range.start <= media.MAX_SAFE - range.length + 1)
end


local RESERVED = { con = true, prn = true, aux = true, nul = true }

-- Code points a saved name never holds: controls (C0, C1), the line and
-- paragraph separators, and the format characters (Unicode's Cf, the
-- bidirectional and zero-width ones among them).
local FORMAT = {
  { 0x00AD, 0x00AD }, { 0x0600, 0x0605 }, { 0x061C, 0x061C }, { 0x06DD, 0x06DD },
  { 0x070F, 0x070F }, { 0x0890, 0x0891 }, { 0x08E2, 0x08E2 }, { 0x180E, 0x180E },
  { 0x200B, 0x200F }, { 0x2028, 0x202E }, { 0x2060, 0x2064 }, { 0x2066, 0x206F },
  { 0xFEFF, 0xFEFF }, { 0xFFF9, 0xFFFB }, { 0x110BD, 0x110BD }, { 0x110CD, 0x110CD },
  { 0x13430, 0x1343F }, { 0x1BCA0, 0x1BCA3 }, { 0x1D173, 0x1D17A }, { 0xE0001, 0xE0001 },
  { 0xE0020, 0xE007F },
}

local function unsafe(cp)
  if cp <= 0x1F or (0x7F <= cp and cp <= 0x9F) then
    return true
  end
  for _, r in ipairs(FORMAT) do
    if r[1] <= cp and cp <= r[2] then
      return true
    end
  end
  return false
end

-- Unicode white space, which alone is no name.
local SPACE = { [0x09] = true, [0x0A] = true, [0x0B] = true, [0x0C] = true, [0x0D] = true,
  [0x20] = true, [0x85] = true, [0xA0] = true, [0x1680] = true, [0x2028] = true,
  [0x2029] = true, [0x202F] = true, [0x205F] = true, [0x3000] = true }
for cp = 0x2000, 0x200A do SPACE[cp] = true end


-- The name a server gives a file, made safe to join to a directory: its base
-- name, without control, format or reserved characters, never a dotfile, `.`
-- or `..`. A name that is not UTF-8 is no name.
function BinaryFeature.safe_name(name)
  if type(name) ~= "string" or utf8.len(name) == nil then
    return nil
  end
  local base = string.match(name, "([^/\\]*)$") or ""
  local kept = {}
  local bare = false
  for _, cp in utf8.codes(base) do
    if not unsafe(cp) and not string.find(':*?"<>|', utf8.char(cp), 1, true) then
      kept[#kept + 1] = utf8.char(cp)
      bare = bare or not (SPACE[cp] or cp == 0x2E)
    end
  end
  if not bare then
    return nil
  end
  base = table.concat(kept)
  base = string.gsub(base, "^%.+", "")
  base = string.gsub(base, "[%. ]+$", "")
  if base == "" then
    return nil
  end
  local stem = ascii.lower(string.match(base, "^[^%.]*"))
  if RESERVED[stem] or string.match(stem, "^com%d$") or string.match(stem, "^lpt%d$") then
    base = "_" .. base
  end
  return binary.cut_utf8(base, 255)
end


-- The parameters after a Content-Disposition type, by lowercased name: each
-- value a token or a quoted string, so a quoted value never holds a parameter.
-- The first of a repeated name counts.
function BinaryFeature.disposition_params(header)
  local params = {}
  local at = string.find(header, ";", 1, true)
  while at ~= nil do
    local eq = string.find(header, "=", at + 1, true)
    local semi = string.find(header, ";", at + 1, true)
    if eq == nil then
      break
    end
    if semi ~= nil and semi < eq then
      at = semi
    else
      local name = ascii.lower((string.gsub(string.sub(header, at + 1, eq - 1), "^%s*(.-)%s*$", "%1")))
      local i = eq + 1
      while string.sub(header, i, i) == " " or string.sub(header, i, i) == "\t" do
        i = i + 1
      end
      local value
      if string.sub(header, i, i) == '"' then
        local out = {}
        i = i + 1
        while i <= #header and string.sub(header, i, i) ~= '"' do
          if string.sub(header, i, i) == "\\" and i < #header then
            i = i + 1
          end
          out[#out + 1] = string.sub(header, i, i)
          i = i + 1
        end
        value = table.concat(out)
        at = string.find(header, ";", i, true)
      else
        at = string.find(header, ";", i, true)
        value = string.gsub(string.sub(header, i, at ~= nil and at - 1 or #header), "^%s*(.-)%s*$", "%1")
      end
      if params[name] == nil then
        params[name] = value
      end
    end
  end
  return params
end


-- RFC 6266: an extended `filename*` wins over a plain `filename`; one that
-- does not decode, as an escape or as UTF-8, is no name.
function BinaryFeature.disposition_name(header)
  if type(header) ~= "string" or header == "" then
    return nil
  end
  local params = BinaryFeature.disposition_params(header)
  local ext = string.match(params["filename*"] or "", "^[Uu][Tt][Ff]%-8'[^']*'(.*)$")
  if ext ~= nil and string.find(ext, "%%%X") == nil and string.find(ext, "%%%x%X") == nil
      and string.find(ext, "%%.?$") == nil then
    local raw = string.gsub(ext, "%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    if utf8.len(raw) ~= nil then
      return BinaryFeature.safe_name(raw)
    end
  end
  return BinaryFeature.safe_name(params.filename)
end


local DIGEST_VALUE = "^:[%w%+/]*=?=?:$"

-- An offered value is `:<base64>:`, padded, nothing else.
local function base64_value(value)
  if string.match(value, DIGEST_VALUE) == nil then
    return false
  end
  local body = string.sub(value, 2, -2)
  local pad = string.match(body, "=*$")
  return #body % 4 == 0 and #body > 0 and string.find(string.sub(body, 1, #body - #pad), "=") == nil
end


-- Digest fields: the strongest SHA-2 digest offered, if any. An offered
-- SHA-2 value that is not `:<base64>:` fails closed, answered as invalid,
-- never as no digest. The last of a repeated key counts.
function BinaryFeature.offered_digest(header)
  if type(header) ~= "string" or header == "" then
    return nil
  end
  local found = {}
  for item in string.gmatch(header, "[^,]+") do
    local alg, value = string.match(item, "^%s*([%w%-]+)%s*=%s*(.-)%s*$")
    if alg ~= nil then
      found[ascii.lower(alg)] = value
    end
  end
  for _, alg in ipairs(DIGESTS) do
    if found[alg] ~= nil and not base64_value(found[alg]) then
      return { algorithm = alg, value = "", invalid = true }
    end
  end
  for _, alg in ipairs(DIGESTS) do
    if found[alg] ~= nil then
      return { algorithm = alg, value = string.sub(found[alg], 2, -2) }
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


-- A plain operation that moves bytes is held to the switches too; a transfer
-- of this feature's also gets its headers. By a link, those of the file are the
-- leg's, and this request is only the one that asks for it.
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
      if type(key) == "string" and ascii.lower(key) == name then
        drop[#drop + 1] = key
      end
    end
    for _, key in ipairs(drop) do
      headers[key] = nil
    end
    headers[name] = ascii.text(value)
  end

  local own = type(transfer.session) == "table" and transfer.session.headers or nil
  for name, value in pairs(type(own) == "table" and own or {}) do
    set(name, value)
  end

  if transfer.via == "link" then
    transfer.before(ctx)
  elseif transfer.direction == "read" then
    for name, value in pairs(self:_file_headers(transfer)) do
      set(name, value)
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


-- An upload whose body went from memory counts its bytes as sent once the
-- answer arrives, before anything records the count.
local function sent(transfer)
  if transfer.attempt == 0 then
    transfer.attempt = 1
    transfer.count = transfer.total or 0
  end
end


-- What a request for a file asks of it: a part, unchanged, uncoded.
function BinaryFeature:_file_headers(transfer)
  return {
    range = transfer.range ~= nil and range_header(transfer.range) or nil,
    ["accept-encoding"] = not self:_off("identity") and "identity" or nil,
    ["if-range"] = transfer.ifRange,
  }
end


function BinaryFeature:PreDone(ctx)
  local transfer = ctx.transfer
  session.answer(transfer, ctx.result ~= nil and ctx.result.headers or nil)
  self._sessions:done(ctx)
  if type(transfer) ~= "table" or not self._mine[transfer] or transfer.direction ~= "write"
      or transfer.via == "link" then
    return
  end
  sent(transfer)
  self:_stored(transfer, ctx.result)
end


-- What an upload's answer says of the stored version.
function BinaryFeature:_stored(transfer, answer)
  local info = { status = answer ~= nil and answer.status or nil, size = transfer.count }
  local etag = media.header_value(answer ~= nil and answer.headers or nil, "etag")
  if etag ~= "" then
    info.etag = etag
  end
  transfer.status = info.status
  transfer.info = info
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
  if call.direction == "read" then
    transfer.ready = function(ctx, method, ask)
      return self:_ready(ctx, transfer, method, ask)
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
        total = transfer.total, attempt = transfer.attempt, part = transfer.part,
        restarted = (transfer.restarted == nil and 1 < transfer.attempt) or transfer.restarted == true,
      })
    end
  end
  self._mine[transfer] = true
  return transfer
end


local function with(ctrl, transfer)
  local out = copied(ctrl)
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
  self:_record(call, transfer)
  transfer.tick(true)
end


function BinaryFeature:_record(call, transfer)
  if transfer.info ~= nil then
    local slots = self._info[call.entity] or {}
    slots[call.slot] = transfer.info
    self._info[call.entity] = slots
  end
end


-- The API answers for a file that is still to be made with status 202 and a time
-- to wait. A GET is then sent again, after `idle` at the latest, and in one call
-- fewer times than `attempts`.
function BinaryFeature:_ready(ctx, transfer, method, ask)
  local attempts = xfer.numeric_option(self.options.attempts, ATTEMPTS, 1)
  while true do
    local response, err = ask()
    local wait = nil
    if err == nil and type(response) == "table" and response.status == 202
        and ascii.upper(tostring(method)) == "GET" then
      wait = media.retry_after_ms(media.header_value(response.headers, "retry-after"), helpers.now_ms())
    end
    local waits = 1 + (transfer.waits or 0)
    if wait == nil or attempts <= waits then
      return response, err
    end
    transfer.waits = waits
    cancel_body(response)
    local ok, aborted = pcall(self._pause, self, ctx, wait, ctx.ctrl.signal)
    if not ok then
      return nil, aborted
    end
  end
end


-- Waits as long as an answer asks, after `idle` at the latest.
function BinaryFeature:_pause(ctx, wait, signal)
  local _, idle = xfer.limits(ctx)
  local ends = now() + (0 < idle and math.min(wait, idle) or wait) / 1000
  local ok, socket = pcall(require, "socket")
  local left = ends - now()
  while 0 < left and not Control.cancelled(signal) do
    -- Without luasocket the wait spins on the clock.
    if ok and type(socket.sleep) == "function" then
      socket.sleep(math.min(left, POLL))
    end
    left = ends - now()
  end
  if Control.cancelled(signal) then
    raise(self:_aborted(ctx))
  end
end


-- A stream()'s chunks: a coded error raised while the caller reads gets the
-- SDK's prefix, once, as one raised in the operation does. No hook runs.
reported = function(ctx, chunks)
  local op = type(ctx.op) == "table" and ctx.op.name or nil
  if op == nil or op == "" then
    op = "unknown operation"
  end
  local prefix = "ProjectNameSDK: " .. op .. ": "
  return function()
    local ok, chunk = pcall(chunks)
    if not ok then
      if type(chunk) == "table" and type(chunk.msg) == "string"
          and string.sub(chunk.msg, 1, #prefix) ~= prefix then
        chunk.msg = prefix .. chunk.msg
      end
      error(chunk, 0)
    end
    return chunk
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


-- What the resume plugin's loop needs of this module.
local RESUME_ENV = {
  body_chunks = body_chunks,
  cancel_body = cancel_body,
  offered_digest = function(header) return BinaryFeature.offered_digest(header) end,
  header_value = media.header_value,
}

-- A resume's own transfer fields, out of reach of a caller's options.
local RESUMING = {}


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
  transfer.keepPartial = type(opts) == "table" and opts.keepPartial == true
  local resuming = type(opts) == "table" and opts[RESUMING] or nil
  if resuming ~= nil then
    transfer.ifRange = resuming.ifRange
    transfer.resumeFrom = resuming.resumeFrom
  end
  if self.plugins.resume ~= nil then
    transfer.record = self:_record_of(call)
  end
  if mode == "defer" then
    transfer.streamed = true
  end
  local signal = type(ctrl) == "table" and type(ctrl.signal) == "function" and ctrl.signal or nil
  transfer.receive = function(ctx, response)
    return self:_receive(ctx, response, transfer, sink, mode, signal)
  end

  if call.filed ~= nil then
    self.plugins.indirect.read(self, call, opts, ctrl, transfer)
  else
    self:_run(call, call.select, ctrl, transfer)
  end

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

  if mode == "defer" or sink == nil then
    transfer.chunks = reported(ctx, self:_verified(ctx, response, transfer, expect, signal))
    transfer.release = function() cancel_body(response) end
    return
  end

  local sok, out = pcall(sink, ctx, transfer)
  if not sok then
    cancel_body(response)
    raise(out)
  end

  -- A sink that can be kept is resumed through, where the plugin is.
  local resume = self.plugins.resume
  if resume ~= nil and type(out.keep) == "function" then
    return resume.receive(self, RESUME_ENV, ctx, response, transfer, expect, out)
  end
  local chunks = self:_verified(ctx, response, transfer, expect, signal)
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

  -- Only a 200, or a 206 to a range, carries the file; any other answer is
  -- its status's error, before a sink exists.
  if status ~= 200 and status ~= 206 then
    raise(ctx:make_error("request_status", "request: " .. tostring(status) .. ": " ..
      tostring(response.statusText or response.status_text or "")))
  end

  local mtype, refusal = xfer.answered_file(ctx, headers, not self:_off("identity"), transfer.media)
  if refusal ~= nil then
    raise(refusal)
  end
  local encoded = xfer.content_coding(headers) ~= ""
  info.type = mtype

  local etag = hv("etag")
  if etag ~= "" then
    info.etag = etag
  end
  local name = BinaryFeature.disposition_name(hv("content-disposition"))
  if name ~= nil then
    info.name = name
  end

  local declared, unfit = nil, false
  if not encoded then
    declared, unfit = media.header_integer(headers, "content-length")
  end
  if unfit then
    raise(ctx:make_error("binary_too_large", "response: body declares a length that does not " ..
      "fit a safe integer"))
  end
  local length = declared
  local range = transfer.range

  if status == 206 then
    local answered = xfer.content_range(hv("content-range"))
    if not xfer.range_answered(range, answered) then
      raise(transfer.resumeFrom ~= nil and ctx:make_error("binary_resume_invalid", "The resume " ..
        "token does not fit this download: the server answered a range other than the rest of " ..
        "the file.") or ctx:make_error("binary_truncated", range == nil and
        "The server answered part of a file where the whole was asked for." or
        "The server answered a range other than the one asked for (" ..
        string.sub(range_header(range), 7) .. ")."))
    end
    length = answered.last - answered.first + 1
    info.range = { start = answered.first, ["end"] = answered.last, total = answered.total }
    if answered.total ~= nil then
      info.size = answered.total
    end
  elseif range ~= nil and not transfer.acceptWhole then
    raise(ctx:make_error("binary_range_ignored", "The server answered the whole file where a " ..
      "range was asked for; pass acceptWhole: true to take it."))
  elseif declared ~= nil then
    info.size = declared
  end

  transfer.total = length

  local memory = mode == "memory"
  local buffer = optionmod.OPTION["limit.buffer"]
  local max = xfer.numeric_option(optionmod.option(ctx, buffer), MAX_BUFFER)
  if memory and length ~= nil and length > max then
    raise(ctx:make_error("binary_too_large", "response: body of " .. string.format("%d", length) ..
      " bytes exceeds " .. buffer.path .. " (" .. string.format("%d", max) .. " bytes)"))
  end

  -- Of the whole file: what its link states, and a Repr-Digest.
  local named = (status == 200 and transfer.digest or nil)
    or BinaryFeature.offered_digest(hv("content-digest"))
    or (status == 200 and BinaryFeature.offered_digest(hv("repr-digest")) or nil)
  -- Both digest fields cover the coded bytes (RFC 9530), and a coded answer
  -- reaches the SDK decoded: neither can be compared.
  local digest = not encoded and named or nil
  if digest ~= nil and digest.invalid then
    raise(ctx:make_error("binary_digest_mismatch", "The server's " .. digest.algorithm ..
      " digest is not a base64 value."))
  end
  local require_digest = self.options.requireDigest == true
  -- A resume's partial answer: the plugin asks for a digest of the whole file.
  local resuming = status == 206 and transfer.resumeFrom ~= nil
  if digest == nil and require_digest and not resuming then
    local requirepath = optionmod.feature_path("binary", "requireDigest")
    raise(ctx:make_error("binary_digest_required", encoded and "The server answered a coded " ..
      "file, whose digest cannot be verified, and this SDK requires one (option " ..
      requirepath .. ")." or "The server offered no SHA-256 or SHA-512 digest, and this SDK " ..
      "requires one (option " .. requirepath .. ")."))
  end
  if encoded and named ~= nil and not named.invalid then
    info.digest = { algorithm = named.algorithm, verified = false, reason = "coded" }
  end
  if digest ~= nil then
    if self.plugins.digest == nil and require_digest then
      raise(ctx:make_error("binary_feature_inactive", "A digest cannot be verified without the " ..
        "binary feature's digest plugin, which this SDK does not have active."))
    end
    info.digest = { algorithm = digest.algorithm, verified = false }
  end

  local maxbytes = xfer.numeric_option(self.options.maxBytes, MAX_BYTES)
  return {
    length = length,
    cap = memory and max or (length == nil and maxbytes or nil),
    capname = memory and buffer.path or optionmod.feature_path("binary", "maxBytes"),
    digest = self.plugins.digest ~= nil and digest or nil,
    coded = encoded,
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
  local function fail(err)
    done = true
    cancel_body(response)
    raise(err)
  end

  return function()
    if done then
      return nil
    end
    if signal ~= nil and signal() then
      fail(ctx:make_error("request_aborted", "request aborted"))
    end
    local ok, chunk, failed = pcall(next_chunk)
    if not ok then
      failed, chunk = chunk, nil
    end
    if chunk ~= nil then
      transfer.count = transfer.count + #chunk
      local more = xfer.length_failure(ctx, transfer.count, expect.length, false)
      if more ~= nil then
        fail(more)
      end
      if expect.cap ~= nil and expect.cap < transfer.count then
        fail(ctx:make_error("binary_too_large", "response: body is longer than " ..
          expect.capname .. " (" .. string.format("%d", expect.cap) .. " bytes)"))
      end
      if hasher ~= nil then
        hasher.update(chunk)
      end
      transfer.tick()
      return chunk
    end

    if failed ~= nil then
      fail(signal ~= nil and signal() and ctx:make_error("request_aborted", "request aborted")
        or xfer.body_failure(ctx, failed, transfer.count, expect.length))
    end
    done = true
    local short = xfer.length_failure(ctx, transfer.count, expect.length, true)
    if short ~= nil then
      raise(short)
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


-- Where a slot's bytes move, as its link states it; none of them moves.
function BinaryFeature:link(call, opts, ctrl)
  self:_allowed(call)
  local transfer = self:_transfer(call, opts, ctrl)
  self.plugins.indirect.show(self, call, opts, ctrl, transfer)
  return transfer.stated, nil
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
  local resume = self:_resume_from(call, opts)
  local file = plugin.target(call.entity._entctx, path, opts)
  local kept = resume ~= nil and plugin.resumePart(call.entity._entctx, file, resume.token) or nil
  local ok, err = pcall(self._read, self, call, resume ~= nil and resume.opts or opts, ctrl,
    function(ctx) return plugin.sink(ctx, file, opts, kept) end, "sink")
  if kept ~= nil then
    pcall(kept.close)
  end
  if not ok then
    raise(err)
  end
  return call.entity, nil
end


-- The entity and record a call is for, as a resume token names them.
function BinaryFeature:_record_of(call)
  local entity = call.entity
  return {
    entity = type(entity.get_name) == "function" and entity:get_name() or nil,
    match = type(entity.match_get) == "function" and entity:match_get() or {},
    -- Of a link the caller gave: nothing else could find its file again.
    url = entity._url,
  }
end


-- A save asked to continue a kept partial: its token checked against this
-- call, and the request it makes, from the offset, only if unchanged.
function BinaryFeature:_resume_from(call, opts)
  if type(opts) ~= "table" or opts.resume == nil then
    return nil
  end
  local plugin = self:_plugin(call, "resume", "save() with a resume token")
  local record = self:_record_of(call)
  local token = plugin.check(call.entity._entctx, opts.resume, {
    entity = record.entity, match = record.match, slot = call.slot, url = record.url,
  })
  local own = copied(opts)
  own.range = { start = token.offset, length = token.size - token.offset }
  own.acceptWhole = true
  own[RESUMING] = { ifRange = token.etag, resumeFrom = token }
  return { token = token, opts = own }
end


function BinaryFeature:saveInto(call, dir, opts, ctrl)
  local plugin = self:_plugin(call, "fs", "saveInto()")
  self:_allowed(call)
  if type(opts) == "table" and opts.resume ~= nil then
    raise(call.entity._entctx:make_error("binary_resume_invalid", "saveInto() takes no resume " ..
      "token: resume with save() and the path the partial belongs to."))
  end
  local into = plugin.directory(call.entity._entctx, dir)
  self:_read(call, opts, ctrl, function(ctx, transfer)
    local given = transfer.info.name
    local name = given or BinaryFeature.safe_name(type(opts) == "table" and opts.name or nil)
    if name == nil then
      raise(ctx:make_error("binary_path_refused", "The server gave no usable file name, and " ..
        "saveInto() was given none in its name option."))
    end
    -- overwrite is the caller's say over the caller's own name only.
    local own = opts
    if given ~= nil then
      own = copied(opts)
      own.overwrite = false
    end
    local ok, file = pcall(plugin.target, ctx, plugin.inside(ctx, into, name), own)
    if not ok then
      if given ~= nil and type(file) == "table" and file.code == "binary_exists" then
        raise(ctx:make_error("binary_exists", 'The server named the file "' .. name .. '", and a ' ..
          "file of that name exists: a name the server gives never replaces a file."))
      end
      raise(file)
    end
    return plugin.sink(ctx, file, own)
  end, "sink")
  return call.entity, nil
end


function BinaryFeature:put(call, source, opts, ctrl)
  self:_allowed(call)
  local transfer = self:_transfer(call, opts, ctrl)
  if call.filed ~= nil then
    self.plugins.indirect.write(self, call, source, opts, ctrl, transfer)
    self:_finish(call, transfer)
    return call.entity, nil
  end
  if binary.is_source(source) then
    transfer.total = source:size()
  elseif type(source) == "string" then
    transfer.total = #source
  end

  if type(opts) == "table" and opts.digest ~= nil then
    transfer.repr_digest = self:_upload_digest(call, source, opts.digest)
  end

  local data = copied(call.select)
  data[media.RAW_BODY] = source
  self:_run(call, data, ctrl, transfer)

  sent(transfer)
  self:_finish(call, transfer)
  return call.entity, nil
end


function BinaryFeature:_upload_digest(call, source, algorithm)
  local plugin = self:_plugin(call, "digest", "put() with a digest")
  local ctx = call.entity._entctx
  if algorithm ~= "sha-256" and algorithm ~= "sha-512" then
    raise(ctx:make_error("binary_source_refused", "A digest is sha-256 or sha-512."))
  end
  local src = binary.as_source(source)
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
