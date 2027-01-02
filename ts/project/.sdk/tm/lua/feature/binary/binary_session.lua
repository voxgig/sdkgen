-- ProjectName SDK binary feature: upload sessions
--
-- send() reads the offset and appends from it in chunks, whichever way the
-- session is reached: its dialect's plugin says what goes on the wire. A
-- refusal is raised, which the entity answers as `nil, err`.

local media = require("utility.media")
local binary = require("utility.binary")
local xfer = require("utility.transfer")
local sha = require("utility.sha")
local Control = require("core.control")
local helpers = require("core.helpers")
local optionmod = require("utility.option")
local originmod = require("utility.origin")
local plainmod = require("utility.plain")
local ascii = require("utility.ascii")
local vs = require("utility.struct.struct")

local PLUGIN = { tus = "session-tus", ietf = "session-rufh", graph = "session-graph",
  google = "session-google" }

-- An upload in parts is reached by its entity's operations alone, and never at a link.
local PARTS = "parts"
local PARTS_PLUGIN = "session-parts"

local CHUNK = 8388608

local ATTEMPTS = 5

local TOKEN = "session"

-- The least a server may hold an append to while more than that is left.
local APPEND_FLOOR = 1024

local DIGEST = "^" .. string.rep("[%w%+/]", 43) .. "=$"

-- The refusals that say how long to wait before another request.
local WAITED = { [429] = true, [503] = true }

-- Begins the codes of the SDK's own refusals, which another request would meet again.
local REFUSALS = { binary = true, cost = true, fetch = true, hmac = true, spec = true, url = true }

-- Begins the path of a value that stands in a header of the answer.
local HEADER = "header:"


local function raise(err)
  error(err, 0)
end


-- A whole number within 2^53 - 1, as an integer; nil for anything else.
local function whole(n, min)
  return xfer.numeric_option(n, nil, min or 0)
end


-- `sent` says that the file's last bytes went to the session before.
local function gone(ctx, status, sent)
  local err = ctx:make_error("binary_session_expired", "The upload session is gone (HTTP " ..
    string.format("%d", status) .. "): it expired or was abandoned; open a new one." ..
    (sent and " The last bytes of the file had been sent to it, so the file may have arrived." or ""))
  err.status = status
  return err
end


local function conflict(ctx, why)
  local err = ctx:make_error("binary_session_conflict", "The session " .. why .. ".")
  err.status = 409
  return err
end


local function unfit(ctx)
  return conflict(ctx, "answered no offset that can be read, or an offset or a length that does " ..
    "not fit a safe integer")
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


local function is_refusal(err)
  return REFUSALS[string.match(tostring(code_of(err)), "^([a-z]+)_") or ""] == true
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


-- A new map of what one holds, with what another holds over it.
local function over(held, given)
  local out = {}
  for _, map in ipairs({ held or {}, given or {} }) do
    for name, value in pairs(type(map) == "table" and map or {}) do
      out[name] = value
    end
  end
  return out
end


-- The caller's control for one run of an operation, less its progress,
-- which only send() reports to.
local function with(ctrl, transfer)
  local out = over(ctrl, { transfer = transfer })
  out.progress = nil
  return out
end


local function header_map(headers)
  local out = {}
  for key, value in pairs(type(headers) == "table" and headers or {}) do
    out[ascii.lower(tostring(key))] = ascii.text(value)
  end
  return out
end


local function member(at, name)
  if type(at) ~= "table" then
    return nil
  end
  if vs.islist(at) then
    return string.find(name, "^%d+$") and at[math.tointeger(tonumber(name)) + 1] or nil
  end
  return at[name]
end


-- The value at a path of an answer: in its record, or among its headers.
local function value_at(path, record, headers)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  if string.sub(path, 1, #HEADER) == HEADER then
    local value = media.header_value(headers, ascii.lower(string.sub(path, #HEADER + 1)))
    return value ~= "" and value or nil
  end
  local at = record
  for name in string.gmatch(path, "[^.]+") do
    at = member(at, name)
  end
  return at
end


local function key_header(ctx)
  local name = optionmod.feature_option(ctx, "idempotency", "header")
  return type(name) == "string" and name ~= "" and name or "Idempotency-Key"
end


-- What the caller's control says to a call that the SDK makes for another one:
-- all but what is that one's own, such as its idempotency key.
local function inner_ctrl(ctx, ctrl)
  local passed = over(ctrl)
  passed.accept, passed.explain, passed.progress, passed[Control.HEARD] = nil, nil, nil, nil
  if passed.headers ~= nil then
    passed.headers = plainmod.name_map(passed.headers) or {}
    helpers.drop_headers(passed.headers, { ascii.lower(key_header(ctx)) })
  end
  return passed
end


-- An instance with an entity's record and match, which a call changes in its place.
local function copy_of(entity)
  local made = entity:make()
  made._data = vs.clone(entity._data)
  made._match = vs.clone(entity._match)
  return made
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
  if offset == self.at then
    self.run = self.base.copy()
    self.run_at = offset
    return true
  end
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
  -- Each of `taps` takes every byte once and in order, however often it is read.
  return setmetatable({ source = source, failed = false, at = 0, taps = {}, tapped = 0 }, Cursor)
end

function Cursor:replayable()
  return self.source:replayable() == true
end

-- The bytes of one append, which are kept until those of another are asked for.
function Cursor:hold(ctx, start, length)
  local held = self.held
  if held ~= nil and start == held.at and length == #held.bytes then
    if self.prefix ~= nil then
      self.prefix:feed(start, held.bytes)
    end
    return held.bytes
  end
  self.held = nil
  local chunks = {}
  for chunk in self:read(ctx, start, length) do
    chunks[#chunks + 1] = chunk
  end
  local bytes = table.concat(chunks)
  self.held = { at = start, bytes = bytes }
  return bytes
end

-- Whether an append from this offset can be made again.
function Cursor:again(at)
  local held = self.held
  return self:replayable() or (held ~= nil and (at == held.at or at == held.at + #held.bytes))
end

-- The digest of the bytes before an offset, for as long as one can be kept.
function Cursor:settled(ctx, at)
  if self.prefix == nil or not self.prefix:settle(ctx, self, at) then
    self.prefix = nil
    return nil
  end
  return self.prefix:digest()
end

function Cursor:_feed(at, chunk)
  if self.prefix ~= nil then
    self.prefix:feed(at, chunk)
  end
  local finish = at + #chunk
  if at <= self.tapped and self.tapped < finish then
    local fresh = string.sub(chunk, self.tapped - at + 1)
    for _, tap in ipairs(self.taps) do
      tap.update(fresh)
    end
    self.tapped = finish
  end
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
          cursor:_feed(start + length - left, part)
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
        cursor:_feed(cursor.at, chunk)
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

function Cursor:slice(start, length)
  return setmetatable({ kind = "bytes", name = self.source.name, type = self.source.type,
    _cursor = self, _start = start, _length = length }, SliceSource)
end


-- How the loop reaches a session: `ctx`, `call`, the call that the loop runs for
-- as its messages name it, `signals`, whether the dialect says when an upload is
-- complete, and `offset` and `append`. What a way need not say stands here.
local Way = {
  -- Each append but the last is a multiple of this, and none is over `most`.
  grain = 1,
  -- False where the dialect has no empty append.
  empty = true,
}
Way.__index = Way

-- The size of each append but the last, where the way has a say in it.
function Way:cut(_size, _chunk) return nil end

-- Told of each offset that the loop goes on from.
function Way:keep(_state) end

function Way.extend()
  local class = setmetatable({}, Way)
  class.__index = class
  return class
end


local function complete_of(dialect, answer)
  if type(dialect.complete_of) ~= "function" then
    return nil
  end
  return dialect.complete_of(answer)
end


-- A session reached by its entity's own operations, each request one run of the
-- pipeline; the dialect's plugin says what goes on the wire.
local EntityWay = Way.extend()

function EntityWay.new(feature, entity, def, dialect, ctrl)
  return setmetatable({ feature = feature, entity = entity, def = def, dialect = dialect,
    ctrl = ctrl, ctx = entity._entctx, call = "send()",
    signals = type(dialect.complete_of) == "function" }, EntityWay)
end

function EntityWay:offset()
  local entity, dialect = self.entity, self.dialect
  local transfer = self:_transfer("offset", dialect.offset_headers())
  local _, err = entity[self.def.offset](entity, {}, with(self.ctrl, transfer))
  if err ~= nil then
    raise(err)
  end
  local answer = transfer.session.answer or {}
  local record = entity:data_get() or {}
  local told, toolong = dialect.offset_of(answer)
  local stated, sizelong = dialect.size_of(answer)
  if toolong or sizelong then
    raise(unfit(self.ctx))
  end
  return {
    offset = told or whole(record.offset) or 0,
    size = stated or whole(record.size),
    limit = type(dialect.limit_of) == "function" and dialect.limit_of(answer) or nil,
    complete = complete_of(dialect, answer),
  }
end

-- What an append's answer says of the session: its refusal as `err`, `unfit` for
-- an offset past a safe integer, and as `after` the time that a refusal asks to
-- wait.
function EntityWay:append(cursor, offset, length, final)
  local entity, dialect = self.entity, self.dialect
  local transfer = self:_transfer("append", dialect.append_headers(offset, length, final))
  transfer.total = length
  local ok, out, err = pcall(entity[self.def.append], entity,
    { [media.RAW_BODY] = cursor:slice(offset, length) }, with(self.ctrl, transfer))
  if not ok then
    err = out
  end
  local answer = transfer.session.answer or {}
  local told, toolong = dialect.offset_of(answer)
  return { offset = told, unfit = toolong, complete = complete_of(dialect, answer), err = err,
    after = answer["retry-after"] }
end

function EntityWay:_transfer(phase, headers)
  local transfer = self.feature:_transfer({ slot = "", direction = "write" }, nil, nil)
  transfer.session = { dialect = self.dialect.dialect, phase = phase, headers = headers }
  return transfer
end


-- An upload session's driver: send(), token() and resume() of a session
-- entity. What the SDK knows of one session is kept for as long as its entity
-- instance lives, in a table of weak keys: where the create said it is, and how
-- far it has gone.
local Sessions = {}
Sessions.__index = Sessions

function Sessions.new(feature)
  return setmetatable({ feature = feature, _state = setmetatable({}, { __mode = "k" }) }, Sessions)
end


function Sessions:state(entity)
  return self._state[entity] or self:_keep(entity, {})
end


function Sessions:_keep(entity, state)
  self._state[entity] = state
  return state
end


-- An upload in parts counts for itself, and its plugin says of which record.
function Sessions:_state_of(entity, def, what)
  local state = self:state(entity)
  if def.dialect ~= PARTS then
    return state
  end
  return self:_keep(entity, self:_spoken(entity, def, what).counted(entity, state))
end


function Sessions:_spoken(entity, def, what)
  local name = def.dialect == PARTS and PARTS_PLUGIN or PLUGIN[def.dialect]
  local dialect = name ~= nil and self.feature.plugins[name] or nil
  if dialect == nil then
    raise(entity._entctx:make_error("binary_feature_inactive", what .. " needs the binary " ..
      "feature's " .. (name or "session") .. " plugin, which this SDK does not have active."))
  end
  return dialect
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


-- A call that is one of a loop's says what it was answered, and a create of a
-- session entity where the session is.
function Sessions:done(ctx)
  local entity, result = ctx.entity, ctx.result
  local heard = type(ctx.ctrl) == "table" and ctx.ctrl.heard or nil
  if heard ~= nil then
    heard.sent = ctx.out["fetchdef"] ~= nil
    heard.status = result ~= nil and result.status or nil
    heard.record = result ~= nil and result.resdata or nil
    heard.headers = header_map(ctx.response ~= nil and ctx.response.headers or nil)
  end
  if type(entity) ~= "table" or type(entity._binary_session) ~= "function" or result == nil
      or result.ok ~= true then
    return
  end
  local entities = type(ctx.config) == "table" and ctx.config.entity or {}
  if ((entities[entity:get_name()] or {}).session or {}).dialect == PARTS then
    local parts = self.feature.plugins[PARTS_PLUGIN]
    if parts ~= nil then
      self:_keep(entity, parts.found(ctx, self:state(entity)))
    end
    return
  end
  local url = ctx.spec ~= nil and ctx.spec.url or nil
  local from = type(url) == "string" and xfer.parse_url(url) or nil
  if type(ctx.op) ~= "table" or ctx.op.name ~= "create" or from == nil then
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
  local state = self:_state_of(entity, def, "token()")
  if def.dialect == PARTS then
    local own = self:_spoken(entity, def, "token()").token(entity, state)
    capability(entity._entctx, { match = { key = own.key } })
    return over(own.token, { ["binary$"] = TOKEN, entity = entity:get_name(), dialect = def.dialect })
  end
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
  if token.slot ~= nil then
    invalid("is a binary slot's: give it to the slot's put() as its resume option")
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
  if def.dialect == PARTS then
    local made = self:_spoken(entity, def, "resume()").resume(entity, token, invalid)
    capability(ctx, { match = { key = made.key } })
    self:_keep(made.next, made.state)
    return made.next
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
  fresh:match_set(over(match))
  fresh:data_set(over(match))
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
  local dialect = self:_spoken(entity, def, "send()")
  if feature:_off("write") then
    raise(feature:_denied(ctx, "write"))
  end

  local state = self:_state_of(entity, def, "send()")
  origins(ctx, state)

  local src = binary.as_source(source)
  if src == nil or type(src.open_at) ~= "function" then
    raise(ctx:make_error("binary_source_refused", "send() takes bytes, a string or a source " ..
      "built by client.binary."))
  end
  if state.answer ~= nil then
    Cursor.new(src):release()
    return state.answer
  end
  local transfer = feature:_transfer({ slot = "", direction = "write" }, nil, ctrl)
  local way
  if def.dialect == PARTS then
    way = dialect.way({ feature = feature, entity = entity, state = state, source = src,
      transfer = transfer, ctrl = ctrl })
  else
    way = EntityWay.new(feature, entity, def, dialect, ctrl)
  end
  self:drive(way, state, src, transfer, opts, ctrl)
  transfer.tick(true)
  return state.answer or entity
end


-- Sends a source to a session, however it is reached, and lets the source go.
function Sessions:drive(way, state, source, transfer, opts, ctrl)
  local cursor = Cursor.new(source)
  local ok, err = pcall(self._send, self, way, state, cursor, transfer, opts, ctrl)
  cursor:release()
  if not ok then
    raise(err)
  end
end


-- The transfer is the whole upload's: what it has moved is what was acknowledged.
function Sessions:_send(way, state, cursor, transfer, opts, ctrl)
  local ctx, signals = way.ctx, way.signals
  if state.refused ~= nil then
    raise(conflict(ctx, "ended with HTTP " .. string.format("%d", state.refused) ..
      " and takes no more bytes: open a new one"))
  end
  local options = type(self.feature.options.session) == "table" and self.feature.options.session or {}
  opts = type(opts) == "table" and opts or {}
  local signal = type(ctrl) == "table" and ctrl.signal or nil
  local attempts = xfer.numeric_option(options.attempts, ATTEMPTS, 1)
  local chunk = xfer.numeric_option(opts.chunk, xfer.numeric_option(options.chunk, CHUNK, 1), 1)

  -- Whether the session may hold the file's last bytes: they were sent to it.
  local tail = whole(state.size, 1) ~= nil and state.size == state.offset
  local function read()
    local ok, out = pcall(way.offset, way)
    if not ok then
      local status = status_of(out)
      raise((status == 404 or status == 410) and gone(ctx, status, tail) or out)
    end
    return out
  end

  local first = read()
  local known = {}
  for _, n in ipairs({ opts.size or false, cursor.source:size() or false, state.size or false,
    first.size or false }) do
    if whole(n) ~= nil then
      known[#known + 1] = whole(n)
    end
  end
  if #known == 0 then
    raise(ctx:make_error("binary_source_refused", way.call .. " needs the size of what it sends: " ..
      "give a source that knows it, or the size option."))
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
  chunk = math.min(chunk, way.most or chunk)
  chunk = way:cut(size, chunk) or math.max(way.grain, chunk - chunk % way.grain)
  state.size = size

  self:_verify(ctx, state, cursor, first.offset)
  cursor:check_empty(ctx)
  way:keep(state)

  local offset = first.offset
  local acked = offset
  local sent = offset
  local attempt = 1
  local failures = 0
  local rewinds = 0
  local complete = false
  local refusal = nil
  local function counted()
    transfer.count, transfer.total, transfer.attempt = offset, size, attempt
    return transfer
  end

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
    local digest = cursor:settled(ctx, at)
    offset = at
    state.offset, state.sha256 = at, digest
    way:keep(state)
  end
  local function reread()
    local again = read()
    settle(stated(again.offset))
    judge(again.complete)
    tail = offset == size or (again.own == true and tail)
  end
  judge(first.complete)

  while not complete do
    local length = math.min(chunk, size - offset)
    if length == 0 and not way.empty then
      raise(refusal or conflict(ctx, "holds the whole file and has not completed it"))
    end
    local finish = offset + length
    local final = finish == size
    local before = tail
    tail = tail or final
    sent = math.max(sent, finish)
    local said = way:append(cursor, offset, length, final)
    local err, confirms = said.err, said.complete
    if err ~= nil then
      if code_of(err) == "request_aborted" or Control.cancelled(signal) then
        raise(err)
      end
      local status = status_of(err)
      -- The upload is whole, and what it was for refused it: no append changes that.
      if 400 <= status and confirms == true then
        state.refused = status
        raise(err)
      end
      if status == 404 or status == 410 then
        raise(gone(ctx, status, before))
      end
      if not cursor:again(offset) then
        cursor.failed = true
        raise(code_of(err) == "binary_source_spent" and err or spent(ctx))
      end
      failures = failures + 1
      attempt = attempt + 1
      if attempts <= failures then
        raise(err)
      end
      refusal = 400 <= status and err or nil
      self:_wait(ctx, status, said.after, signal)
      reread()
      goto continue
    end

    local moved, toolong = said.offset, said.unfit
    -- An answer that says only whether the upload is complete took the whole append.
    if moved == nil and not toolong and not final and confirms ~= nil then
      moved = finish
    end
    if moved == nil and not toolong then
      if not (signals and final) then
        raise(conflict(ctx, "answered an append without the offset it reached"))
      end
      if confirms ~= true then
        reread()
        if not complete then
          raise(conflict(ctx, "did not confirm the upload complete"))
        end
        break
      end
      moved = size
    end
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
    elseif offset <= was then
      failures = failures + 1
      attempt = attempt + 1
      if attempts <= failures then
        raise(conflict(ctx, "took no bytes of an append, more often than the attempts " ..
          "option allows"))
      end
      goto continue
    else
      failures = 0
    end
    counted().tick()
    ::continue::
  end
  counted()
end


-- The time that a refusal names passes before the session is asked again, by a
-- request that fails at once where the call was given up on.
function Sessions:_wait(ctx, status, after, signal)
  local ms = WAITED[status] and media.retry_after_ms(after or "", helpers.now_ms()) or nil
  if ms ~= nil then
    pcall(self.feature._pause, self.feature, ctx, ms, signal)
  end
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
  local digest = cursor:settled(ctx, offset)
  state.offset, state.sha256 = offset, digest
end


-- The record a session transfer's answer leaves for the driver.
local function answer(transfer, headers)
  if type(transfer) == "table" and type(transfer.session) == "table" then
    transfer.session.answer = header_map(headers)
  end
end


-- The plugin that speaks a dialect, nil for one that this SDK does not know.
local function session_plugin(dialect)
  return dialect ~= nil and PLUGIN[dialect] or nil
end


return {
  ATTEMPTS = ATTEMPTS,
  DIGEST = DIGEST,
  HEADER = HEADER,
  PARTS = PARTS,
  Sessions = Sessions,
  TOKEN = TOKEN,
  Way = Way,
  answer = answer,
  code_of = code_of,
  conflict = conflict,
  copy_of = copy_of,
  header_map = header_map,
  inner_ctrl = inner_ctrl,
  is_refusal = is_refusal,
  key_header = key_header,
  over = over,
  session_plugin = session_plugin,
  status_of = status_of,
  unfit = unfit,
  value_at = value_at,
  whole = whole,
}
