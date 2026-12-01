-- ProjectName SDK utility: transfer

local vs = require("utility.struct.struct")

local M = {}

-- A file transfer is bounded by connect and idle time, never by a deadline on
-- the whole exchange.
M.CONNECT = 10000
M.IDLE = 30000

local LOOPBACK = { ["127.0.0.1"] = true, ["[::1]"] = true, ["::1"] = true, localhost = true }
local IDEMPOTENT = { GET = true, HEAD = true, OPTIONS = true, PUT = true, DELETE = true, TRACE = true }

-- The limits a fetch definition is sent under, by identity.
local LIMITS = setmetatable({}, { __mode = "k" })


-- The transfer record a request carries: the fetch definition's mark, else
-- the call's own.
function M.transfer_of(ctx, fetchdef)
  if type(fetchdef) == "table" and type(fetchdef["transfer"]) == "table" then
    return fetchdef["transfer"]
  end
  if type(ctx) == "table" then
    if type(ctx.transfer) == "table" then
      return ctx.transfer
    end
    if type(ctx.ctrl) == "table" and type(ctx.ctrl.transfer) == "table" then
      return ctx.ctrl.transfer
    end
  end
  return nil
end


local function binary_options(ctx)
  local opts = type(ctx) == "table" and ctx.options or nil
  local b = type(opts) == "table" and vs.getpath(opts, "feature.binary") or nil
  return type(b) == "table" and b or {}
end


local function limit(value, fallback)
  if type(value) ~= "number" or value < 0 then
    return fallback
  end
  return value
end


-- Zero switches a limit off.
function M.limits(ctx)
  local opts = binary_options(ctx)
  return limit(opts.connect, M.CONNECT), limit(opts.idle, M.IDLE)
end


function M.hosts(ctx)
  local out = {}
  local hosts = binary_options(ctx).hosts
  if type(hosts) == "table" then
    for _, h in ipairs(hosts) do
      if type(h) == "string" and h ~= "" then
        out[#out + 1] = string.lower((string.gsub(h, "^%s*(.-)%s*$", "%1")))
      end
    end
  end
  return out
end


function M.is_upload(transfer, fetchdef)
  if type(transfer) == "table" and transfer.direction == "write" then
    return true
  end
  return type(fetchdef) == "table" and fetchdef["body"] ~= nil
end


-- The bytes a transfer moved, for a record of it; never the bytes themselves.
function M.moved(ctx)
  local transfer = M.transfer_of(ctx)
  if type(transfer) ~= "table" then
    return nil
  end
  local bytes = transfer.count
  if type(bytes) ~= "number" then
    local body = transfer.direction == "read" and transfer.bytes or (ctx.spec and ctx.spec.body)
    bytes = type(body) == "string" and #body or 0
  end
  return { slot = tostring(transfer.slot or ""), direction = tostring(transfer.direction or ""),
    bytes = bytes }
end


-- A URL's parts: scheme, host (with any port), host name, port, path, query.
function M.parse_url(u)
  local scheme, rest = string.match(tostring(u), "^([%a][%w+.-]*):(.*)$")
  if scheme == nil then
    return nil
  end
  local host, path, query = "", rest, nil
  local auth, after = string.match(rest, "^//([^/?#]*)(.*)$")
  if auth ~= nil then
    host, path = auth, after
  end
  path = string.gsub(path, "#.*$", "")
  local p, q = string.match(path, "^([^?]*)%?(.*)$")
  if p ~= nil then
    path, query = p, q
  end
  host = string.lower((string.gsub(host, "^[^@]*@", "")))
  local name, port = string.match(host, "^(%[[^%]]*%])(.*)$")
  if name == nil then
    name, port = string.match(host, "^([^:]*)(.*)$")
  end
  port = string.match(port or "", "^:(%d+)$")
  scheme = string.lower(scheme)
  return { scheme = scheme, host = host, hostname = name, path = path ~= "" and path or "/",
    query = query, port = tonumber(port) or (scheme == "https" and 443 or 80) }
end


local function url_origin(u)
  return u.scheme .. "://" .. u.hostname .. ":" .. tostring(u.port)
end


local function unescape(s)
  s = string.gsub(s, "+", " ")
  return (string.gsub(s, "%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end


-- A capability URL on another origin is a secret from the moment it is
-- seen: the whole of it, and what its query carries.
function M.register_capability(ctx, u)
  local add = type(ctx) == "table" and type(ctx.utility) == "table" and ctx.utility.clean_add or nil
  local parsed = M.parse_url(u)
  if type(add) ~= "function" or parsed == nil then
    return
  end
  add(ctx, tostring(u))
  local query = (parsed.query ~= nil and parsed.query ~= "") and ("?" .. parsed.query) or ""
  local rawhost = string.match(tostring(u), "^[^:]*://([^/?#]*)") or parsed.host
  add(ctx, rawhost .. parsed.path .. query)
  if query ~= "" then
    add(ctx, parsed.query)
    for pair in string.gmatch(parsed.query, "[^&]+") do
      local value = string.match(pair, "^[^=]*=(.*)$")
      if value ~= nil and value ~= "" then
        add(ctx, unescape(value))
      end
    end
  end
end


-- Why a file transfer may not take a redirect hop, or nil.
function M.hop_refusal(ctx, transfer, fetchdef, fromurl, tourl)
  local from, to = M.parse_url(fromurl), M.parse_url(tourl)
  if to == nil or (to.scheme ~= "http" and to.scheme ~= "https") then
    return "it leaves http and https"
  end
  if from.scheme == "https" and to.scheme == "http" then
    return "it leaves https for http"
  end
  if url_origin(from) == url_origin(to) then
    return nil
  end
  local hosts = M.hosts(ctx)
  local listed = false
  for _, h in ipairs(hosts) do
    if h == to.hostname or h == to.host then
      listed = true
    end
  end
  if M.is_upload(transfer, fetchdef) and not listed then
    return "an upload never follows a redirect to another origin"
  end
  if #hosts > 0 and not listed then
    return "its host is not one the binary feature's hosts option names"
  end
  if to.scheme == "http" and not listed and not (LOOPBACK[from.hostname] and LOOPBACK[to.hostname]) then
    return "another origin is reached only over https"
  end
  return nil
end


function M.redirect_refused(ctx, status, why)
  return ctx:make_error("binary_redirect_refused", "The file transfer was answered by a redirect (" ..
    tostring(status) .. ") that it does not follow: " .. why .. ".")
end


-- A method whose request may be sent again with the same effect, or one the
-- idempotency feature keyed.
function M.idempotent(ctx, fetchdef)
  local method = string.upper(tostring(fetchdef["method"] or "GET"))
  if IDEMPOTENT[method] then
    return true
  end
  local name = type(ctx.options) == "table" and vs.getpath(ctx.options, "feature.idempotency.header")
  name = string.lower(type(name) == "string" and name or "idempotency-key")
  for k in pairs(fetchdef["headers"] or {}) do
    if type(k) == "string" and string.lower(k) == name then
      return true
    end
  end
  return false
end


function M.is_stream_body(body)
  return type(body) == "function"
end


-- The body for another attempt: a stream only from its reopen, never a stream
-- read twice and never one buffered to make it re-sendable. Answers
-- (body, spent).
function M.resend_body(fetchdef)
  if not M.is_stream_body(fetchdef["body"]) then
    return fetchdef["body"], false
  end
  if type(fetchdef["reopen"]) == "function" then
    return fetchdef["reopen"](), false
  end
  return nil, true
end


function M.timeout_error(ctx, kind, ms)
  local err = ctx:make_error("timeout", "File transfer " .. (kind == "connect"
    and "did not start within its connect timeout" or "moved no byte within its idle timeout") ..
    " of " .. tostring(ms) .. "ms")
  err.timeout = { kind = kind, ms = ms }
  return err
end


-- The limits the transport applies to a fetch definition, or nil.
function M.limits_of(fetchdef)
  return LIMITS[fetchdef]
end


-- A socket under a transfer's limits: the connect limit until the first byte
-- moves either way (a request body chunk pulled or a response byte read),
-- then the idle limit on every read and write. luasocket bounds each socket
-- call, so the limits are socket timeouts; the phase a timeout falls in is
-- kept on the limits for the error.
function M.timed_create(create, limits)
  local seconds = function(ms) return ms > 0 and ms / 1000 or nil end
  return function()
    local sock, err = create()
    if sock == nil then
      return nil, err
    end
    local proxy = setmetatable({}, { __index = function(_, k)
      local v = sock[k]
      if type(v) == "function" then
        return function(_, ...) return v(sock, ...) end
      end
      return v
    end })
    limits.moved = function()
      if limits.phase == "connect" then
        limits.phase = "idle"
        sock:settimeout(seconds(limits.idle))
      end
    end
    -- A caller polling with timeouts of its own counts idle time itself.
    proxy.settimeout = function(_, t)
      if limits.phase ~= "connect" then
        limits.polled = true
        return sock:settimeout(t)
      end
      return 1
    end
    proxy.connect = function(_, host, port)
      sock:settimeout(seconds(limits.connect))
      return sock:connect(host, port)
    end
    proxy.receive = function(_, ...)
      local data, rerr, partial = sock:receive(...)
      if data ~= nil or (partial ~= nil and partial ~= "") then
        limits.moved()
      elseif rerr == "timeout" and not limits.polled then
        limits.expired = limits.expired or limits.phase
      end
      return data, rerr, partial
    end
    proxy.send = function(_, ...)
      local n, serr, last = sock:send(...)
      if serr == "timeout" and not limits.polled then
        limits.expired = limits.expired or limits.phase
      end
      return n, serr, last
    end
    return proxy
  end
end


-- Runs one exchange of a file transfer under its connect and idle limits.
-- The default transport reads the limits from the fetch definition and puts
-- them on its socket; a supplied system.fetch cannot be interrupted, so its
-- exchange runs unbounded and only its body source is ticked.
function M.timed_transfer(ctx, fetchdef, send)
  local connect, idle = M.limits(ctx)
  if LIMITS[fetchdef] ~= nil or (connect <= 0 and idle <= 0) then
    return send(fetchdef)
  end
  local limits = { connect = connect, idle = idle, phase = "connect" }
  local tick = function(source)
    return function(...)
      local chunk, err = source(...)
      if limits.moved then
        limits.moved()
      else
        limits.phase = "idle"
      end
      return chunk, err
    end
  end
  local def = {}
  for k, v in pairs(fetchdef) do
    def[k] = v
  end
  if type(fetchdef["body"]) == "function" then
    def["body"] = tick(fetchdef["body"])
  end
  if type(fetchdef["reopen"]) == "function" then
    def["reopen"] = function() return tick(fetchdef["reopen"]()) end
  end
  LIMITS[def] = limits

  local res, err = send(def)
  if limits.expired ~= nil then
    if type(res) == "table" and type(res.cancel) == "function" then
      res.cancel()
    end
    return nil, M.timeout_error(ctx, limits.expired, limits.expired == "connect" and connect or idle)
  end
  if err ~= nil or type(res) ~= "table" or type(res.stream) ~= "function" then
    return res, err
  end
  local stream = res.stream
  local stalled = M.timeout_error(ctx, "idle", idle)
  res.stream = function()
    local chunk, serr = stream()
    if chunk == nil and serr == "timeout" then
      return nil, stalled
    end
    return chunk, serr
  end
  return res, err
end


return M
