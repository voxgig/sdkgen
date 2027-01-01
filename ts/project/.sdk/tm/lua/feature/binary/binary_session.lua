-- ProjectName SDK binary feature: upload sessions
--
-- send() loops over the entity's own operations, each one run of the
-- pipeline; the dialect's plugin says what goes on the wire. A refusal is
-- raised (`error(err, 0)`); the entity answers it as `nil, err`.

local media = require("utility.media")
local binary = require("utility.binary")
local xfer = require("utility.transfer")
local sha = require("utility.sha")
local Control = require("core.control")
local originmod = require("utility.origin")
local ascii = require("utility.ascii")

local PLUGIN = { tus = "session-tus", ietf = "session-rufh" }

local CHUNK = 8388608

local ATTEMPTS = 5

local PROGRESS_INTERVAL = 0.1

local TOKEN = "session"

-- The least a server may hold an append to while more than that is left.
local APPEND_FLOOR = 1024

local DIGEST = "^" .. string.rep("[%w%+/]", 43) .. "=$"


local function raise(err)
  error(err, 0)
end


-- A whole number within 2^53 - 1, as an integer; nil for anything else.
local function whole(n)
  return xfer.numeric_option(n, nil, 0)
end


local function gone(ctx, status)
  local err = ctx:make_error("binary_session_expired", "The upload session is gone (HTTP " ..
    string.format("%d", status) .. "): it expired or was abandoned; open a new one.")
  err.status = status
  return err
end


local function conflict(ctx, why)
  local err = ctx:make_error("binary_session_conflict", "The session " .. why .. ".")
  err.status = 409
  return err
end


local function unfit(ctx)
  return conflict(ctx, "answered an offset or a length that does not fit a safe integer")
end


local function spent(ctx)
  return ctx:make_error("binary_source_spent", "A stream source is read once: an append that " ..
    "failed after its bytes left cannot be sent again. Send a source that can be read again " ..
    "(bytes or a file) to resume.")
end


local function status_of(err)
  return type(err) == "table" and math.tointeger(tonumber(err.status)) or -1
end


local function code_of(err)
  return type(err) == "table" and err.code or nil
end


-- The URL is on an origin the entity's operations go to: the client's base, or
-- a server one of them declares.
local function own_origin(ctx, entity, url)
  local entities = type(ctx.config) == "table" and ctx.config.entity or {}
  local origins = {}
  for _, op in pairs((entities[entity] or {}).op or {}) do
    for _, point in ipairs(op.points or {}) do
      for _, server in ipairs(point.servers or {}) do
        origins[#origins + 1] = originmod.server_url(ctx, server).url
      end
    end
  end
  return originmod.api_origin(ctx, url, { origins = origins })
end


-- The API's own origin, or a host the hosts option names.
local function reachable(ctx, own, u)
  if own then
    return true
  end
  for _, h in ipairs(xfer.hosts(ctx)) do
    if h == u.hostname or h == u.host then
      return true
    end
  end
  return false
end


-- The caller's control for one run of an operation, less its progress,
-- which only send() reports to.
local function with(ctrl, transfer)
  local out = {}
  for k, v in pairs(type(ctrl) == "table" and ctrl or {}) do
    out[k] = v
  end
  out.progress = nil
  out.transfer = transfer
  return out
end


local function copy(map)
  local out = {}
  for k, v in pairs(map) do
    out[k] = v
  end
  return out
end


-- A running SHA-256 of a source's bytes from its start: `base` holds the
-- bytes the server has acknowledged, `run` those read in order beyond them.
local Prefix = {}
Prefix.__index = Prefix

function Prefix.new()
  local base = sha.new_hash("sha-256")
  return setmetatable({ base = base, run = base.copy(), at = 0, run_at = 0 }, Prefix)
end

function Prefix:feed(at, chunk)
  if at <= self.run_at and self.run_at < at + #chunk then
    self.run.update(string.sub(chunk, self.run_at - at + 1))
    self.run_at = at + #chunk
  end
end

-- The digest moves to a stated offset; false when the bytes up to it cannot
-- be read again.
function Prefix:settle(ctx, cursor, offset)
  if offset ~= self.run_at then
    if not cursor:replayable() then
      return false
    end
    local from = offset < self.at and 0 or self.at
    self.run = from == 0 and sha.new_hash("sha-256") or self.base.copy()
    self.run_at = from
    if from < offset then
      local reader = cursor.source:open_at(ctx, from, offset - from)
      while self.run_at < offset do
        local chunk = reader()
        if chunk == nil then
          break
        end
        local part = string.sub(chunk, 1, offset - self.run_at)
        self.run.update(part)
        self.run_at = self.run_at + #part
      end
    end
    if offset ~= self.run_at then
      return false
    end
  end
  self.base = self.run.copy()
  self.at = offset
  return true
end

function Prefix:digest()
  return sha.base64(self.base.copy().raw())
end


-- The bytes of a source from an offset, one attempt each. A source that can
-- be read again opens there afresh; a stream is read once, by every slice in
-- turn, and is spent the moment a slice it fed fails.
local Cursor = {}
Cursor.__index = Cursor

function Cursor.new(source)
  return setmetatable({ source = source, failed = false, at = 0 }, Cursor)
end

function Cursor:replayable()
  return self.source:replayable() == true
end

-- No append reads a source that declares no bytes: what it gives is seen here.
function Cursor:check_empty(ctx)
  if self.source:size() ~= 0 then
    return
  end
  local reader = self.source:open_at(ctx, 0)
  while reader() ~= nil do end
  if not self:replayable() then
    self.reader = reader
  end
end

-- An ltn12 source of `length` bytes from `start`. A read of nothing answers
-- nothing, before any check.
function Cursor:read(ctx, start, length)
  local cursor = self
  local left = length
  local reader = nil
  local function ended()
    raise(ctx:make_error("binary_source_refused", "The source ended " ..
      string.format("%d", left) .. " bytes before the size the session was given."))
  end
  if self:replayable() then
    return function()
      while 0 < left do
        if reader == nil then
          reader = cursor.source:open_at(ctx, start, length)
        end
        local chunk = reader()
        if chunk == nil then
          ended()
        end
        if chunk ~= "" then
          local part = #chunk > left and string.sub(chunk, 1, left) or chunk
          if cursor.prefix ~= nil then
            cursor.prefix:feed(start + length - left, part)
          end
          left = left - #part
          return part
        end
      end
      return nil
    end
  end
  return function()
    while 0 < left do
      if cursor.reader == nil then
        cursor.reader = cursor.source:open_at(ctx, start)
        cursor.at = start
      end
      if cursor.failed or start + length - left ~= cursor.at then
        raise(spent(ctx))
      end
      local chunk = cursor.pending
      cursor.pending = nil
      if chunk == nil then
        chunk = cursor.reader()
        if chunk == nil then
          ended()
        end
      end
      if #chunk > left then
        cursor.pending = string.sub(chunk, left + 1)
        chunk = string.sub(chunk, 1, left)
      end
      if chunk ~= "" then
        left = left - #chunk
        if cursor.prefix ~= nil then
          cursor.prefix:feed(cursor.at, chunk)
        end
        cursor.at = cursor.at + #chunk
        return chunk
      end
    end
    return nil
  end
end

-- The caller's source is let go: a file handle it gave as a stream closed.
function Cursor:release()
  self.reader = nil
  self.failed = true
  if type(self.source.release) == "function" then
    pcall(self.source.release, self.source)
  end
end


-- One append's share of a source. It has no release of its own, so the end
-- of one append's body never lets the caller's stream go.
local SliceSource = binary.source_class("bytes")

function SliceSource:size() return self._length end

function SliceSource:replayable() return self._cursor:replayable() end

function SliceSource:open(ctx)
  return self._cursor:read(ctx, self._start, self._length)
end

local function slice(cursor, start, length)
  return setmetatable({ kind = "bytes", type = cursor.source.type, _cursor = cursor,
    _start = start, _length = length }, SliceSource)
end


-- An upload session's driver: send(), token() and resume() of a session
-- entity, over the entity's own operations. What the SDK knows of one
-- session is kept for as long as its entity instance lives, in a table of
-- weak keys: where the create said it is, and how far it has gone.
local Sessions = {}
Sessions.__index = Sessions

function Sessions.new(feature, now)
  return setmetatable({ feature = feature, now = now, _state = setmetatable({}, { __mode = "k" }) },
    Sessions)
end


function Sessions:state(entity)
  local state = self._state[entity]
  if state == nil then
    state = {}
    self._state[entity] = state
  end
  return state
end


-- Built per call and kept nowhere, so it never holds the entity alive.
function Sessions:driver(entity, def)
  return {
    send = function(source, opts, ctrl) return self:send(entity, def, source, opts, ctrl) end,
    token = function() return self:token(entity, def) end,
    resume = function(token) return self:resume(entity, def, token) end,
  }
end


local function capability(ctx, token)
  local add = type(ctx.utility) == "table" and ctx.utility.clean_add or nil
  if type(add) ~= "function" then
    return
  end
  if token.url ~= nil then
    for _, form in ipairs(xfer.capability_forms(ctx, token.url)) do
      add(ctx, form)
    end
  end
  for _, value in pairs(type(token.match) == "table" and token.match or {}) do
    if type(value) == "string" then
      add(ctx, value)
    end
  end
end


-- A create of a session entity says where the session is.
function Sessions:done(ctx)
  local entity = ctx.entity
  local result = ctx.result
  if type(ctx.op) ~= "table" or ctx.op.name ~= "create" or type(entity) ~= "table"
      or type(entity._binary_session) ~= "function" or result == nil or result.ok ~= true then
    return
  end
  local url = ctx.spec ~= nil and ctx.spec.url or nil
  local from = type(url) == "string" and xfer.parse_url(url) or nil
  if from == nil then
    return
  end
  local state = self:state(entity)
  state.origin = xfer.url_origin(from)
  local location = media.header_value(result.headers, "location")
  if location ~= "" then
    state.location = xfer.resolve_url(url, location)
    local at = state.location ~= nil and xfer.parse_url(state.location) or nil
    -- The session keeps this URL, so its mask outlives the call that met it.
    if at ~= nil and xfer.url_origin(at) ~= state.origin then
      capability(ctx, { url = state.location })
    end
  end
end


local function scalar(value)
  local t = type(value)
  return t == "string" or t == "number" or t == "boolean"
end


function Sessions:token(entity, def)
  local state = self:state(entity)
  local record = entity:data_get() or {}
  local match = {}
  if record.id ~= nil then
    match.id = record.id
  end
  -- resume() takes no list and no map in a token's match.
  for k, v in pairs(entity:match_get() or {}) do
    if scalar(v) then
      match[k] = v
    end
  end
  local token = {
    ["binary$"] = TOKEN,
    entity = entity:get_name(),
    dialect = def.dialect,
    match = match,
    offset = whole(state.offset) or 0,
    size = whole(state.size) or whole(record.size),
    url = state.location,
    refused = state.refused,
  }
  if state.sha256 ~= nil and whole(state.offset) ~= nil then
    token.sha256 = state.sha256
  end
  capability(entity._entctx, token)
  return token
end


function Sessions:resume(entity, def, token)
  local ctx = entity._entctx
  local function invalid(why)
    raise(ctx:make_error("binary_resume_invalid", "The resume token " .. why .. "."))
  end
  if type(token) ~= "table" or token["binary$"] ~= TOKEN then
    invalid("is not an upload session's")
  end
  if entity:get_name() ~= token.entity or def.dialect ~= token.dialect then
    invalid("is for another entity or dialect")
  end
  local match = token.match
  if type(match) ~= "table" or binary.is_source(match) then
    invalid("names no record")
  end
  for k, v in pairs(match) do
    if type(k) ~= "string" or not scalar(v) then
      invalid("names no record")
    end
  end
  local offset, size = whole(token.offset), whole(token.size)
  if offset == nil or (token.size ~= nil and size == nil) then
    invalid("holds no whole offset and size")
  end
  if size ~= nil and size < offset then
    invalid("holds an offset past its size")
  end
  if token.sha256 ~= nil and not (type(token.sha256) == "string"
      and string.match(token.sha256, DIGEST) ~= nil) then
    invalid("holds a digest that is not a SHA-256 value")
  end
  if token.refused ~= nil then
    invalid("is of an upload that was refused: open a new one")
  end
  local url, origin = nil, nil
  if token.url ~= nil then
    local u = type(token.url) == "string" and xfer.parse_url(token.url) or nil
    if u == nil or (u.scheme ~= "http" and u.scheme ~= "https") or u.hostname == ""
        or string.match(token.url, "^[%a][%w+.-]*://") == nil then
      invalid("holds a session URL that is not http or https")
    end
    if string.find(string.match(token.url, "^[^:]*://([^/?#]*)") or "", "@", 1, true) then
      invalid("holds a session URL with credentials in it")
    end
    if not reachable(ctx, own_origin(ctx, entity:get_name(), token.url), u) then
      invalid("holds a session URL on an origin this client does not reach")
    end
    url, origin = token.url, xfer.url_origin(u)
  end
  capability(ctx, { url = url, match = match })

  local fresh = entity:make()
  fresh:match_set(copy(match))
  fresh:data_set(copy(match))
  local state = self:state(fresh)
  state.offset = offset
  state.size = size
  state.sha256 = token.sha256
  state.location = url
  state.origin = origin
  state.resumed = true
  return fresh
end


-- A session URL is a capability and no request follows it. One on another
-- origin refuses the session unless the hosts option names its host.
local function origins(ctx, state)
  if state.location == nil then
    return
  end
  local u = xfer.parse_url(state.location)
  if u == nil or not reachable(ctx, xfer.url_origin(u) == state.origin, u) then
    raise(ctx:make_error("binary_redirect_refused", "The upload session is on another origin, " ..
      "which no append reaches unless the binary feature's hosts option names it."))
  end
end


function Sessions:send(entity, def, source, opts, ctrl)
  local ctx = entity._entctx
  local feature = self.feature
  local name = PLUGIN[def.dialect]
  local dialect = name ~= nil and feature.plugins[name] or nil
  if dialect == nil then
    raise(ctx:make_error("binary_feature_inactive", "send() needs the binary feature's " ..
      (name or "session") .. " plugin, which this SDK does not have active."))
  end
  if feature:_off("write") then
    raise(feature:_denied(ctx, "write"))
  end

  local state = self:state(entity)
  origins(ctx, state)

  local src = binary.is_source(source) and source
    or (type(source) == "string" and binary.binary.bytes(source) or nil)
  if src == nil or type(src.open_at) ~= "function" then
    raise(ctx:make_error("binary_source_refused", "send() takes bytes, a string or a source " ..
      "built by client.binary."))
  end
  local cursor = Cursor.new(src)
  local ok, out = pcall(self._send, self, entity, def, dialect, state, cursor, opts, ctrl)
  cursor:release()
  if not ok then
    raise(out)
  end
  return out
end


function Sessions:_send(entity, def, dialect, state, cursor, opts, ctrl)
  local ctx = entity._entctx
  if state.refused ~= nil then
    raise(conflict(ctx, "ended with HTTP " .. string.format("%d", state.refused) ..
      " and takes no more bytes: open a new one"))
  end
  local options = type(self.feature.options.session) == "table" and self.feature.options.session or {}
  opts = type(opts) == "table" and opts or {}
  ctrl = type(ctrl) == "table" and ctrl or {}
  local attempts = xfer.numeric_option(options.attempts, ATTEMPTS, 1)
  local chunk = xfer.numeric_option(opts.chunk, xfer.numeric_option(options.chunk, CHUNK, 1), 1)
  local signals = type(dialect.complete_of) == "function"
  local signal = ctrl.signal

  local progress = ctrl.progress
  local last = 0
  local attempt = 1
  -- A report to the caller never changes the upload it reports on.
  local function report(offset, size, final)
    local t = self.now()
    if type(progress) == "function" and (final or PROGRESS_INTERVAL <= t - last) then
      last = t
      pcall(progress, { slot = "", direction = "write", count = offset, total = size,
        attempt = attempt, restarted = 1 < attempt })
    end
  end

  local first = self:_offset(entity, def, dialect, ctrl)
  local known = {}
  for _, n in ipairs({ opts.size or false, cursor.source:size() or false, state.size or false,
    first.size or false }) do
    if whole(n) ~= nil then
      known[#known + 1] = whole(n)
    end
  end
  if #known == 0 then
    raise(ctx:make_error("binary_source_refused", "send() needs the size of what it sends: give " ..
      "a source that knows it, or the size option."))
  end
  local size = known[1]
  for _, n in ipairs(known) do
    if n ~= size then
      raise(state.resumed == true and
        ctx:make_error("binary_resume_invalid", "The source is not the file the session holds: " ..
          "their sizes differ.") or
        ctx:make_error("binary_source_refused", "The source's size, the size option and the " ..
          "session's size do not agree."))
    end
  end
  if size < first.offset then
    raise(conflict(ctx, "answered an offset past the size of the upload"))
  end
  if first.limit ~= nil then
    if first.limit < APPEND_FLOOR and first.limit < size - first.offset then
      raise(conflict(ctx, "limits an append to " .. string.format("%d", first.limit) ..
        " bytes, below the least this SDK sends (" .. APPEND_FLOOR .. ")"))
    end
    chunk = math.min(chunk, first.limit)
  end
  state.size = size

  self:_verify(ctx, state, cursor, first.offset)
  cursor:check_empty(ctx)

  local offset = first.offset
  local acked = offset
  local sent = offset
  local failures = 0
  local rewinds = 0
  local complete = false

  -- An offset the server states: whole, within what was sent and the size;
  -- one behind what it acknowledged is a rewind, which no later success
  -- forgives.
  local function stated(told, toolong)
    if toolong then
      raise(unfit(ctx))
    end
    if whole(told) == nil or size < told or math.max(sent, acked) < told then
      raise(conflict(ctx, "answered an offset past the bytes sent or the size of the upload"))
    end
    if told < acked then
      rewinds = rewinds + 1
      if attempts <= rewinds then
        raise(conflict(ctx, "moved its offset back behind bytes it had acknowledged, more " ..
          "often than the attempts option allows"))
      end
    end
    acked = math.max(acked, told)
    return told
  end
  -- The server's word completes an upload at its last byte, and refuses one before it.
  local function judge(said)
    if said == true and offset < size then
      raise(conflict(ctx, "marked the upload complete before its last byte"))
    end
    complete = offset == size and (not signals or said == true)
  end
  local function settle(at)
    offset = at
    state.offset = at
    local prefix = cursor.prefix
    state.sha256 = (prefix ~= nil and prefix:settle(ctx, cursor, at)) and prefix:digest() or nil
    if state.sha256 == nil then
      cursor.prefix = nil
    end
  end
  local function reread()
    local read = self:_offset(entity, def, dialect, ctrl)
    settle(stated(read.offset))
    judge(read.complete)
  end
  judge(first.complete)

  while not complete do
    local length = math.min(chunk, size - offset)
    local finish = offset + length
    local final = finish == size
    sent = math.max(sent, finish)
    local transfer = self:_transfer(dialect, "append", dialect.append_headers(offset, length, final))
    local ok, err = pcall(self._append, self, entity, def, transfer, cursor, offset, length, ctrl)
    local answer = transfer.session.answer or {}
    if not ok then
      if code_of(err) == "request_aborted" or Control.cancelled(signal) then
        raise(err)
      end
      local status = status_of(err)
      -- The upload is whole, and what it was for refused it: no append changes that.
      if 400 <= status and signals and dialect.complete_of(answer) == true then
        state.refused = status
        raise(err)
      end
      if status == 404 or status == 410 then
        raise(gone(ctx, status))
      end
      if not cursor:replayable() then
        cursor.failed = true
        raise(code_of(err) == "binary_source_spent" and err or spent(ctx))
      end
      failures = failures + 1
      attempt = attempt + 1
      if attempts <= failures then
        raise(err)
      end
      reread()
    else
      local moved, toolong = dialect.offset_of(answer)
      local confirms = nil
      if signals then
        confirms = dialect.complete_of(answer)
      end
      -- An answer that says only whether the upload is complete took the whole append.
      if moved == nil and not toolong and not final and confirms ~= nil then
        moved = finish
      end
      local judged = true
      if moved == nil and not toolong then
        if not (signals and final) then
          raise(conflict(ctx, "answered an append without the offset it reached"))
        end
        if confirms ~= true then
          reread()
          if not complete then
            raise(conflict(ctx, "did not confirm the upload complete"))
          end
          judged = false
        else
          moved = size
        end
      end
      if judged then
        local was = offset
        settle(stated(moved, toolong))
        if confirms == true then
          judge(true)
        end
        if final and offset == size then
          if not signals or confirms ~= false then
            complete = true
          else
            reread()
            if not complete then
              raise(conflict(ctx, "did not confirm the upload complete"))
            end
          end
          report(offset, size, false)
        elseif offset <= was then
          failures = failures + 1
          attempt = attempt + 1
          if attempts <= failures then
            raise(conflict(ctx, "took no bytes of an append, more often than the attempts " ..
              "option allows"))
          end
        else
          failures = 0
          report(offset, size, false)
        end
      end
    end
  end

  report(offset, size, true)
  return entity
end


-- A source that can be read from its start must begin with the bytes the
-- session already holds, as far as a digest of them was kept. Lua's SHA-256
-- is the SDK's own source, so a digest is always kept where the source can
-- be read again.
function Sessions:_verify(ctx, state, cursor, offset)
  cursor.prefix = Prefix.new()
  if state.sha256 ~= nil and whole(state.offset) ~= nil and cursor:replayable() then
    if not cursor.prefix:settle(ctx, cursor, state.offset) or state.sha256 ~= cursor.prefix:digest() then
      raise(ctx:make_error("binary_resume_invalid", "The source is not the file the session " ..
        "holds: its first " .. string.format("%d", state.offset) .. " bytes differ."))
    end
  end
  state.offset = offset
  state.sha256 = cursor.prefix:settle(ctx, cursor, offset) and cursor.prefix:digest() or nil
  if state.sha256 == nil then
    cursor.prefix = nil
  end
end


function Sessions:_transfer(dialect, phase, headers)
  local transfer = self.feature:_transfer({ slot = "", direction = "write" }, nil, nil)
  transfer.session = { dialect = dialect.dialect, phase = phase, headers = headers }
  return transfer
end


function Sessions:_offset(entity, def, dialect, ctrl)
  local ctx = entity._entctx
  local transfer = self:_transfer(dialect, "offset", dialect.offset_headers())
  local _, err = entity[def.offset](entity, {}, with(ctrl, transfer))
  if err ~= nil then
    local status = status_of(err)
    raise((status == 404 or status == 410) and gone(ctx, status) or err)
  end
  local answer = transfer.session.answer or {}
  local record = entity:data_get() or {}
  local told, toolong = dialect.offset_of(answer)
  local stated, sizelong = dialect.size_of(answer)
  if toolong or sizelong then
    raise(unfit(ctx))
  end
  return {
    offset = told or whole(record.offset) or 0,
    size = stated or whole(record.size),
    limit = type(dialect.limit_of) == "function" and dialect.limit_of(answer) or nil,
    complete = type(dialect.complete_of) == "function" and dialect.complete_of(answer) or nil,
  }
end


function Sessions:_append(entity, def, transfer, cursor, offset, length, ctrl)
  transfer.total = length
  local _, err = entity[def.append](entity, { [media.RAW_BODY] = slice(cursor, offset, length) },
    with(ctrl, transfer))
  if err ~= nil then
    raise(err)
  end
end


-- The record a session transfer's answer leaves for the driver.
local function answer(transfer, headers)
  if type(transfer) ~= "table" or type(transfer.session) ~= "table" then
    return
  end
  local out = {}
  for k, v in pairs(type(headers) == "table" and headers or {}) do
    out[ascii.lower(tostring(k))] = ascii.text(v)
  end
  transfer.session.answer = out
end


return {
  Sessions = Sessions,
  answer = answer,
}
