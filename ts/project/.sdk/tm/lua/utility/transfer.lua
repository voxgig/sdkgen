-- ProjectName SDK utility: transfer

local vs = require("utility.struct.struct")
local Control = require("core.control")
local media = require("utility.media")
local optionmod = require("utility.option")
local ascii = require("utility.ascii")

local M = {}

-- A file transfer is bounded by connect and idle time, never by a deadline on
-- the whole exchange.
M.CONNECT = 10000
M.IDLE = 30000

local LOOPBACK = { ["127.0.0.1"] = true, ["[::1]"] = true, ["::1"] = true, localhost = true }

-- The shortest text in a URL's query that is taken for a secret by its length.
local SECRET_LENGTH = 16
local STATED_LENGTH = 8

local MEDIA_TYPE = { application = true, audio = true, font = true, image = true, message = true,
  model = true, multipart = true, text = true, video = true }

local IDEMPOTENT = { GET = true, HEAD = true, OPTIONS = true, PUT = true, DELETE = true, TRACE = true }

-- The limits a fetch definition is sent under, by identity.
local LIMITS = setmetatable({}, { __mode = "k" })


-- The transfer record a request carries: the fetch definition's mark, else
-- the call's own. A call by a link also sends the request that asks for the
-- link, which carries none: its record is the leg's, while one is on its way.
---@param ctx ProjectNameContext?
---@param fetchdef table?
---@return table?
function M.transfer_of(ctx, fetchdef)
  if type(fetchdef) == "table" and type(fetchdef["transfer"]) == "table" then
    return fetchdef["transfer"]
  end
  local own = M.call_transfer(ctx)
  if own ~= nil and own.via == "link" and not own.leg then
    return nil
  end
  return own
end


---@param ctx ProjectNameContext?
---@return table?
function M.call_transfer(ctx)
  if type(ctx) ~= "table" then
    return nil
  end
  if type(ctx.transfer) == "table" then
    return ctx.transfer
  end
  if type(ctx.ctrl) == "table" and type(ctx.ctrl.transfer) == "table" then
    return ctx.ctrl.transfer
  end
  return nil
end


local function binary_options(ctx)
  return optionmod.feature_options(type(ctx) == "table" and ctx or {}, "binary")
end


-- A numeric option: a whole number within 2^53 - 1, at least `min`;
-- anything else, a string included, takes the default and never "no limit".
---@param value any
---@param fallback any
---@param min integer?
---@return any
function M.numeric_option(value, fallback, min)
  local n = math.type(value) == "float" and math.tointeger(value) or value
  if math.type(n) ~= "integer" or n < (min or 0) or n > media.MAX_SAFE then
    return fallback
  end
  return n
end


-- Zero switches a limit off.
---@param ctx ProjectNameContext
---@return integer connect
---@return integer idle
function M.limits(ctx)
  local opts = binary_options(ctx)
  return M.numeric_option(opts.connect, M.CONNECT), M.numeric_option(opts.idle, M.IDLE)
end


-- `bytes <first>-<last>/<total or *>`, digits only and within 2^53 - 1,
-- first <= last < total; nil for anything else.
---@param header string?
---@return table?
function M.content_range(header)
  local text = string.match(tostring(header or ""), "^%s*(.-)%s*$")
  local first, last, total = string.match(text, "^bytes (%d+)%-(%d+)/(%d+)$")
  if first == nil then
    first, last = string.match(text, "^bytes (%d+)%-(%d+)/%*$")
  end
  if first == nil or not media.safe_digits(first) or not media.safe_digits(last)
      or (total ~= nil and not media.safe_digits(total)) then
    return nil
  end
  first, last = math.tointeger(tonumber(first)), math.tointeger(tonumber(last))
  total = total ~= nil and math.tointeger(tonumber(total)) or nil
  if last < first or (total ~= nil and total <= last) then
    return nil
  end
  return { first = first, last = last, total = total }
end


-- A 206's range is the one asked for: `{ start, length }` from its start to
-- its end, or the file's end; `{ last }` the file's last bytes, all of them.
---@param asked table?
---@param answered table?
---@return boolean
function M.range_answered(asked, answered)
  if type(asked) ~= "table" or type(answered) ~= "table" then
    return false
  end
  local total = answered.total
  if asked.last ~= nil then
    return total ~= nil and answered.last == total - 1
      and answered.first == math.max(0, total - asked.last)
  end
  local finish = asked.start + asked.length - 1
  if total ~= nil then
    finish = math.min(finish, total - 1)
  end
  return answered.first == asked.start and answered.last == finish
end


local function code_of(err)
  return type(err) == "table" and type(err.code) == "string" and err.code or ""
end


-- A failure while a body was read, as the SDK's own: one it already coded
-- stands; anything else is a truncated transfer, the cause kept unseen.
---@param ctx ProjectNameContext
---@param err any
---@param count integer
---@param total integer?
---@return ProjectNameError
function M.body_failure(ctx, err, count, total)
  local code = code_of(err)
  if string.match(code, "^binary_") or code == "timeout" or code == "request_aborted" then
    return err
  end
  local failed = ctx:make_error("binary_truncated", "The transfer stopped after " ..
    string.format("%d", count) .. (total ~= nil and " of " .. string.format("%d", total) or "") ..
    " bytes.")
  if type(failed.cause) == "function" then
    failed:cause(err)
  end
  return failed
end


---@param mtype string?
---@return string
function M.essence(mtype)
  local e = string.match(tostring(mtype or ""), "^[^;]*") or ""
  return ascii.lower((string.gsub(e, "^%s*(.-)%s*$", "%1")))
end


-- The codings an answer lists, "" where it lists none but identity.
---@param headers table?
---@return string
function M.content_coding(headers)
  local out = {}
  for item in string.gmatch(media.header_value(headers, "content-encoding"), "[^,]+") do
    local c = ascii.lower((string.gsub(item, "^%s*(.-)%s*$", "%1")))
    if c ~= "" and c ~= "identity" then
      out[#out + 1] = c
    end
  end
  return table.concat(out, ", ")
end


-- A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
---@param point table?
---@param answered string
---@return boolean
function M.declared_type(point, answered)
  if answered == "" then
    return false
  end
  local res = vs.getprop(point, "response")
  local declared = { M.essence(vs.getprop(res, "media")) }
  local alts = vs.getprop(res, "alternatives")
  for _, alt in ipairs(type(alts) == "table" and alts or {}) do
    declared[#declared + 1] = M.essence(vs.getprop(alt, "media"))
  end
  for _, m in ipairs(declared) do
    if m ~= "" and (m == answered or m == "*/*"
        or (m:sub(-2) == "/*" and answered:sub(1, #m - 1) == m:sub(1, -2))) then
      return true
    end
  end
  return false
end


-- What a file answer must be before a byte of it is taken: uncoded where
-- `identity` holds, and of a type the operation, or its link, declares. A link
-- that takes any type takes a file whose server states none. Its essence, else
-- nil and the error.
---@param ctx ProjectNameContext
---@param headers table?
---@param identity boolean
---@param linked string?
---@return string?
---@return ProjectNameError?
function M.answered_file(ctx, headers, identity, linked)
  local coding = M.content_coding(headers)
  if coding ~= "" and identity then
    return nil, ctx:make_error("binary_type_unexpected", "The server answered a file compressed " ..
      "(content-encoding " .. coding .. "), which a file transfer never decodes.")
  end
  local mtype = M.essence(media.header_value(headers, "content-type"))
  local point = linked ~= nil and { response = { media = linked } } or ctx.point
  if linked ~= "*/*" and not M.declared_type(point, mtype) then
    return nil, ctx:make_error("binary_type_unexpected", "The server answered " ..
      (mtype == "" and "no media type" or mtype) .. " where the " ..
      (linked ~= nil and "link" or "operation") .. " declares " ..
      M.essence(vs.getpath(point, "response.media")) .. ".")
  end
  return mtype, nil
end


-- A body's count against its declared length: past it as it arrives, short
-- of it at the end.
---@param ctx ProjectNameContext
---@param count integer
---@param length integer?
---@param ended boolean
---@return ProjectNameError?
function M.length_failure(ctx, count, length, ended)
  if length == nil then
    return nil
  end
  if length < count then
    return ctx:make_error("binary_truncated", "The server sent more than the " ..
      string.format("%d", length) .. " bytes it declared.")
  end
  if ended and count ~= length then
    return ctx:make_error("binary_truncated", "The server sent " .. string.format("%d", count) ..
      " of the " .. string.format("%d", length) .. " bytes it declared.")
  end
  return nil
end


---@param ctx ProjectNameContext
---@return string[]
function M.hosts(ctx)
  local out = {}
  local hosts = binary_options(ctx).hosts
  if type(hosts) == "table" then
    for _, h in ipairs(hosts) do
      if type(h) == "string" and h ~= "" then
        out[#out + 1] = ascii.lower((string.gsub(h, "^%s*(.-)%s*$", "%1")))
      end
    end
  end
  return out
end


---@param transfer table?
---@param fetchdef table?
---@return boolean
function M.is_upload(transfer, fetchdef)
  if type(transfer) == "table" and transfer.direction == "write" then
    return true
  end
  return type(fetchdef) == "table" and fetchdef["body"] ~= nil
end


-- The bytes a transfer moved, for a record of it; never the bytes themselves.
---@param ctx ProjectNameContext
---@return table?
function M.moved(ctx)
  local transfer = M.call_transfer(ctx)
  if transfer == nil then
    return nil
  end
  local moved = { slot = tostring(transfer.slot or ""), direction = tostring(transfer.direction or ""),
    via = transfer.via == "link" and "link" or nil }
  -- A stream handed to the caller is read after the record: it has no count.
  if transfer.streamed == true then
    moved.streamed = true
    return moved
  end
  local bytes = transfer.count
  if type(bytes) ~= "number" then
    local body = transfer.direction == "read" and transfer.bytes or (ctx.spec and ctx.spec.body)
    bytes = type(body) == "string" and #body or 0
  end
  moved.bytes = bytes
  return moved
end


-- A URL's parts: scheme, host (with any port), host name, port, path, query.
---@param u string
---@return table?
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
  host = ascii.lower((string.gsub(host, "^[^@]*@", "")))
  local name, port = string.match(host, "^(%[[^%]]*%])(.*)$")
  if name == nil then
    name, port = string.match(host, "^([^:]*)(.*)$")
  end
  port = string.match(port or "", "^:(%d+)$")
  scheme = ascii.lower(scheme)
  return { scheme = scheme, host = host, hostname = name, path = path ~= "" and path or "/",
    query = query, port = tonumber(port) or (scheme == "https" and 443 or 80) }
end


local function url_origin(u)
  return u.scheme .. "://" .. u.hostname .. ":" .. tostring(u.port)
end

M.url_origin = url_origin


-- A reference resolved against the URL it was given by. Dot segments are
-- kept as given: they never change the origin.
---@param base string
---@param ref string
---@return string?
function M.resolve_url(base, ref)
  ref = string.gsub(tostring(ref), "%s", "")
  if string.match(ref, "^[%a][%w+.-]*:") then
    return ref
  end
  local scheme, auth, path = string.match(tostring(base), "^([%a][%w+.-]*)://([^/?#]*)([^?#]*)")
  if scheme == nil then
    return nil
  end
  if string.sub(ref, 1, 2) == "//" then
    return scheme .. ":" .. ref
  end
  if string.sub(ref, 1, 1) == "/" then
    return scheme .. "://" .. auth .. ref
  end
  if ref == "" or string.sub(ref, 1, 1) == "?" or string.sub(ref, 1, 1) == "#" then
    return scheme .. "://" .. auth .. path .. ref
  end
  return scheme .. "://" .. auth .. (string.match(path, "^(.*/)") or "/") .. ref
end


local function unescape(s)
  s = string.gsub(s, "+", " ")
  return (string.gsub(s, "%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end


-- By its name, or as text too long for a word. A signed URL states plain values
-- too, such as `host` and `3600`, which a mask would hide wherever they occur.
local function secret_value(ctx, name, value, length)
  local secret = ctx.utility.clean_secret
  return type(secret) == "function" and secret(ctx, name, "") == true
    or ((length or SECRET_LENGTH) <= (utf8.len(value) or #value) and not string.find(value, "[ \t-\r]")
      and not MEDIA_TYPE[string.match(value, "^(%l+)/")])
end


-- What a capability URL holds that is a secret: the whole of it, its query, and
-- each value there that may be one.
---@param ctx ProjectNameContext
---@param u string
---@return string[]
function M.capability_forms(ctx, u)
  local parsed = M.parse_url(u)
  if parsed == nil then
    return { u }
  end
  local at = (string.match(u, "^[^:]*://([^/?#]*)") or parsed.host) .. parsed.path
  if parsed.query == nil or parsed.query == "" then
    return { u, at }
  end
  local forms = { u, at .. "?" .. parsed.query, parsed.query }
  for pair in string.gmatch(parsed.query, "[^&]+") do
    local name, value = string.match(pair, "^([^=]*)=(.*)$")
    value = value ~= nil and unescape(value) or ""
    if value ~= "" and secret_value(ctx, unescape(name), value) then
      forms[#forms + 1] = value
    end
  end
  return forms
end


-- A capability URL on another origin is a secret of this call from the moment
-- it is seen.
---@param ctx ProjectNameContext
---@param u string
function M.register_capability(ctx, u)
  local add = type(ctx) == "table" and type(ctx.utility) == "table" and ctx.utility.clean_add_call or nil
  if type(add) ~= "function" then
    return
  end
  for _, form in ipairs(M.capability_forms(ctx, tostring(u))) do
    add(ctx, form)
  end
end


-- What a link states as a header or a form field is a secret of its call too,
-- but for a media type, a short word, or a number whose name does not say so.
---@param ctx ProjectNameContext
---@param stated table?
function M.register_stated(ctx, stated)
  local add = type(ctx) == "table" and type(ctx.utility) == "table" and ctx.utility.clean_add_call or nil
  if type(add) ~= "function" then
    return
  end
  for name, given in pairs(type(stated) == "table" and stated or {}) do
    local value = ascii.text(given)
    local held = {}
    for part in string.gmatch(value, "[^ \t-\r]+") do
      local number = string.match(part, "^%d+$") or string.match(part, "^%d+%.%d+$")
      if secret_value(ctx, name, part, number and math.huge or STATED_LENGTH) then
        held[#held + 1] = part
      end
    end
    if 0 < #held then
      add(ctx, value)
      for _, part in ipairs(held) do
        add(ctx, part)
      end
    end
  end
end


-- A Location an answer gives on another origin than the request's names a
-- resource there, such as an upload session: a capability from the moment
-- the answer arrives.
---@param ctx ProjectNameContext
---@param requested string
---@param response table?
function M.register_location(ctx, requested, response)
  local location = media.header_value(type(response) == "table" and response.headers or nil, "location")
  if location == "" then
    return
  end
  local to = M.resolve_url(requested, location)
  local from, there = M.parse_url(requested), to ~= nil and M.parse_url(to) or nil
  if from ~= nil and there ~= nil and url_origin(from) ~= url_origin(there) then
    M.register_capability(ctx, to)
  end
end


-- An answer the SDK does not hand on, its body unread.
---@param res table?
function M.cancel_body(res)
  if type(res) == "table" and type(res.cancel) == "function" then
    pcall(res.cancel)
  end
end


---@param ctx ProjectNameContext
---@param u table
---@return boolean
function M.host_listed(ctx, u)
  for _, h in ipairs(M.hosts(ctx)) do
    if h == u.hostname or h == u.host then
      return true
    end
  end
  return false
end


-- Why a file transfer may not go from one URL to another by its scheme, each
-- given as parse_url reads it.
---@param from table?
---@param to table?
---@return string?
local function scheme_refusal(from, to)
  if to == nil or (to.scheme ~= "http" and to.scheme ~= "https") then
    return "it leaves http and https"
  end
  if from ~= nil and from.scheme == "https" and to.scheme == "http" then
    return "it leaves https for http"
  end
  return nil
end


-- Why a file transfer may not reach a URL on another origin.
---@param ctx ProjectNameContext
---@param from table?
---@param to table
---@return string?
local function host_refusal(ctx, from, to)
  local listed = M.host_listed(ctx, to)
  if not listed and 0 < #M.hosts(ctx) then
    return "its host is not one the binary feature's hosts option names"
  end
  if to.scheme == "http" and not listed
      and not (from ~= nil and LOOPBACK[from.hostname] and LOOPBACK[to.hostname]) then
    return "another origin is reached only over https"
  end
  return nil
end


-- Why a file transfer may not take a redirect hop, or nil.
---@param ctx ProjectNameContext
---@param transfer table?
---@param fetchdef table
---@param fromurl string
---@param tourl string
---@return string?
function M.hop_refusal(ctx, transfer, fetchdef, fromurl, tourl)
  local from, to = M.parse_url(fromurl), M.parse_url(tourl)
  local scheme = scheme_refusal(from, to)
  if scheme ~= nil or url_origin(from) == url_origin(to) then
    return scheme
  end
  if M.is_upload(transfer, fetchdef) and not M.host_listed(ctx, to) then
    return "an upload never follows a redirect to another origin"
  end
  return host_refusal(ctx, from, to)
end


-- Why a file transfer may not go to the URL a link states, or nil. `fromurl` is
-- the request that answered the link, where its URL can be read. An upload may
-- go to another origin: the API's own answer names it.
---@param ctx ProjectNameContext
---@param fromurl string?
---@param tourl string
---@return string?
function M.link_refusal(ctx, fromurl, tourl)
  local from, to = fromurl ~= nil and M.parse_url(fromurl) or nil, M.parse_url(tourl)
  local scheme = scheme_refusal(from, to)
  if scheme ~= nil then
    return scheme
  end
  if string.find(string.match(tourl, "^[^:]*://([^/?#]*)@") or "", "[^:]") then
    return "it holds a user name or a password"
  end
  if from ~= nil and url_origin(from) == url_origin(to) then
    return nil
  end
  return host_refusal(ctx, from, to)
end


-- Matches compare by the text of each value: a number may since read as text.
local function equal(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then
    return type(a) ~= "table" and type(b) ~= "table" and ascii.text(a) == ascii.text(b)
  end
  for k, v in pairs(a) do
    if not equal(v, b[k]) then
      return false
    end
  end
  for k in pairs(b) do
    if a[k] == nil then
      return false
    end
  end
  return true
end


-- Whether a token's match is the call's. The token that an error carries is a
-- cleaned copy, its match too.
---@param ctx ProjectNameContext
---@param held any
---@param match table?
---@return boolean
function M.same_match(ctx, held, match)
  held, match = held or {}, match or {}
  return equal(held, match) or equal(held, ctx.utility.clean(ctx, match))
end


---@param ctx ProjectNameContext
---@param status integer
---@param why string
---@return ProjectNameError
function M.redirect_refused(ctx, status, why)
  return ctx:make_error("binary_redirect_refused", "The file transfer was answered by a redirect (" ..
    tostring(status) .. ") that it does not follow: " .. why .. ".")
end


-- A method whose request may be sent again with the same effect, or one the
-- idempotency feature keyed.
---@param ctx ProjectNameContext
---@param fetchdef table
---@return boolean
function M.idempotent(ctx, fetchdef)
  local method = ascii.upper(tostring(fetchdef["method"] or "GET"))
  if IDEMPOTENT[method] then
    return true
  end
  local name = optionmod.feature_option(ctx, "idempotency", "header")
  name = ascii.lower(type(name) == "string" and name ~= "" and name or "idempotency-key")
  for k in pairs(fetchdef["headers"] or {}) do
    if type(k) == "string" and ascii.lower(k) == name then
      return true
    end
  end
  return false
end


---@param body any
---@return boolean
function M.is_stream_body(body)
  return media.chunk_reader(body) ~= nil
end


-- The body for another attempt: a stream only from its reopen, never a stream
-- read twice and never one buffered to make it re-sendable. Answers
-- (body, spent).
---@param fetchdef table
---@return any body
---@return boolean spent
function M.resend_body(fetchdef)
  if not M.is_stream_body(fetchdef["body"]) then
    return fetchdef["body"], false
  end
  if type(fetchdef["reopen"]) == "function" then
    return fetchdef["reopen"](), false
  end
  return nil, true
end


-- A request that failed and cannot go again, with its failure as the cause.
---@param ctx ProjectNameContext
---@param res table?
---@param err any
---@param again string
---@return ProjectNameError
function M.body_spent(ctx, res, err, again)
  local why = err ~= nil and tostring(type(err) == "table" and (err.msg or err.message) or err)
    or ("status " .. tostring(res and res["status"]))
  local spent = ctx:make_error("binary_source_spent", "The request failed (" .. why ..
    ") and is not " .. again .. ": its body is a stream, which cannot be sent again.")
  if type(spent.cause) == "function" then spent:cause(err or res) else spent.cause = err or res end
  return spent
end


-- A request that states no bytes is whole with its headers, so what its body
-- gives is read before they go.
---@param fetchdef table
---@return any
function M.check_empty(fetchdef)
  local body = fetchdef["body"]
  if type(body) ~= "function" or media.header_value(fetchdef["headers"], "content-length") ~= "0" then
    return nil
  end
  local _, err = body()
  return err
end


---@param ctx ProjectNameContext
---@param kind string
---@param ms integer
---@return ProjectNameError
function M.timeout_error(ctx, kind, ms)
  local err = ctx:make_error("timeout", "File transfer " .. (kind == "connect"
    and "did not start within its connect timeout" or "moved no byte within its idle timeout") ..
    " of " .. tostring(ms) .. "ms")
  err.timeout = { kind = kind, ms = ms }
  return err
end


-- The limits the transport applies to a fetch definition, or nil.
---@param fetchdef table
---@return table?
function M.limits_of(fetchdef)
  return LIMITS[fetchdef]
end


-- A copy of a fetch definition keeps the limits it is sent under.
---@param from table
---@param to table
---@return table
function M.carry_limits(from, to)
  LIMITS[to] = LIMITS[from]
  return to
end


-- A socket that answers as `sock` does, to set methods of its own on.
---@param sock table
---@return table
function M.over(sock)
  return setmetatable({}, { __index = function(_, k)
    local v = sock[k]
    if type(v) == "function" then
      return function(_, ...) return v(sock, ...) end
    end
    return v
  end })
end


-- A wait lasts this much longer than what is left of a deadline, so that the
-- clock has passed it by then: luasocket waits whole milliseconds, and the
-- clock of Windows moves 16 ms at once.
local STEP = 0.016


-- A socket that waits for a deadline, an instant of socket.gettime(), and no
-- longer. luasocket bounds one call and not a request, so each call is given
-- what is left; `create` is handed that too, for a wait of its own.
---@param create fun(left?: fun(): number, string): any, any
---@param until_at number
---@return fun(): any, any
function M.held_create(create, until_at)
  local gettime = require("socket").gettime
  local function left()
    return math.max(until_at - gettime(), 0) + STEP, "t"
  end
  return function()
    local sock, err = create(left)
    if sock == nil then
      return nil, err
    end
    local held = M.over(sock)
    held.settimeout = function() return 1 end
    for _, name in ipairs({ "connect", "send", "receive" }) do
      held[name] = function(_, ...)
        if until_at < gettime() then
          return nil, "timeout"
        end
        sock:settimeout(left())
        return sock[name](sock, ...)
      end
    end
    return held
  end
end


-- A source whose every chunk moves the transfer on that it is sent for.
---@param source function
---@param limits table?
---@return function
function M.moving(source, limits)
  if limits == nil then
    return source
  end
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


-- A socket under a transfer's limits: the connect limit until the first byte
-- moves either way (a request body chunk pulled or a response byte read),
-- then the idle limit on every read and write. luasocket bounds each socket
-- call, so the limits are socket timeouts; the phase a timeout falls in is
-- kept on the limits for the error. A connection and its handshake, which
-- `create` is given the time for, have the connect limit between them.
---@param create fun(left?: fun(): number, string): any, any
---@param limits table
---@return fun(): any, any
function M.timed_create(create, limits)
  local seconds = function(ms) return ms > 0 and ms / 1000 or nil end
  local gettime = require("socket").gettime
  return function()
    local until_at = limits.connect > 0 and gettime() + limits.connect / 1000 or nil
    local left = until_at and function()
      return math.max(until_at - gettime(), 0) + STEP, "t"
    end or nil
    local sock, err = create(left)
    if sock == nil then
      return nil, err
    end
    local proxy = M.over(sock)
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
      if left then
        sock:settimeout(left())
      end
      local ok, made, why = pcall(sock.connect, sock, host, port)
      if ok and made then
        sock:settimeout(nil, "t")
        sock:settimeout(seconds(limits.connect))
      elseif until_at ~= nil and until_at <= gettime() then
        limits.expired = limits.expired or "connect"
      end
      if not ok then
        error(made, 0)
      end
      return made, why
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
---@param ctx ProjectNameContext
---@param fetchdef table
---@param send fun(def: table): table?, any
---@return table?
---@return any
function M.timed_transfer(ctx, fetchdef, send)
  local connect, idle = M.limits(ctx)
  if LIMITS[fetchdef] ~= nil or (connect <= 0 and idle <= 0) then
    return send(fetchdef)
  end
  local limits = { connect = connect, idle = idle, phase = "connect" }
  local def = {}
  for k, v in pairs(fetchdef) do
    def[k] = v
  end
  if type(fetchdef["body"]) == "function" then
    def["body"] = M.moving(fetchdef["body"], limits)
  end
  if type(fetchdef["reopen"]) == "function" then
    def["reopen"] = function() return M.moving(fetchdef["reopen"](), limits) end
  end
  -- A retry beneath ends with the limit.
  local signal = fetchdef["signal"]
  def["signal"] = function()
    return limits.expired ~= nil or Control.cancelled(signal)
  end
  LIMITS[def] = limits

  local res, err = send(def)
  if limits.expired ~= nil then
    M.cancel_body(res)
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


local BODY_FAULTS = { "cut", "stall", "corrupt" }


-- A body faulted as `apply` says, as a reader: each chunk split at the
-- marks, so a cut or a stall falls on its byte.
local function faulty_body(ctx, raw, apply, sleep)
  local cut = apply.cut ~= nil and M.numeric_option(apply.cut.after, 0) or nil
  local stall = apply.stall ~= nil and M.numeric_option(apply.stall.after, 0) or nil
  local corrupt = apply.corrupt ~= nil and M.numeric_option(apply.corrupt.at, 0) or nil
  local marks = {}
  if cut ~= nil then marks[#marks + 1] = cut end
  if stall ~= nil then marks[#marks + 1] = stall end
  local stalled = false
  local at = 0
  local held = ""
  local ended = false
  local function cutting()
    return ctx:make_error("netsim_cut", "Simulated connection cut after " ..
      string.format("%d", cut) .. " bytes")
  end
  local function source()
    if type(raw) == "string" then
      local whole = raw
      raw = nil
      return whole
    end
    if type(raw) ~= "function" then
      return nil
    end
    local chunk, err = raw()
    if chunk == nil and err ~= nil then
      error(err, 0)
    end
    return chunk
  end

  return function()
    while held == "" do
      if ended then
        return nil
      end
      local chunk = source()
      if chunk == nil then
        ended = true
        if cut ~= nil and cut <= at then
          error(cutting(), 0)
        end
        return nil
      end
      held = chunk
    end
    local mark = nil
    for _, m in ipairs(marks) do
      if at < m and m < at + #held and (mark == nil or m < mark) then
        mark = m
      end
    end
    local piece = mark == nil and held or string.sub(held, 1, mark - at)
    held = mark == nil and "" or string.sub(held, mark - at + 1)
    if corrupt ~= nil and at <= corrupt and corrupt < at + #piece then
      local i = corrupt - at + 1
      piece = string.sub(piece, 1, i - 1) .. string.char(string.byte(piece, i) ~ 0xff) ..
        string.sub(piece, i + 1)
    end
    if cut ~= nil and cut <= at then
      ended = true
      held = ""
      error(cutting(), 0)
    end
    if stall ~= nil and not stalled and stall <= at then
      stalled = true
      sleep(M.numeric_option(apply.stall.ms, 0))
    end
    at = at + #piece
    return piece
  end
end


-- Faults inside an answer's body, for a simulated network: the body fails
-- after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
-- applies to the next `times` answers (default 1) to a file transfer that
-- have a 2xx status and a body; any other answer passes untouched and
-- leaves the count as it was.
---@param spec table?
---@param sleep fun(ms: integer)
---@return fun(ctx: ProjectNameContext, res: table?, fetchdef: table?): table?
function M.body_faults(spec, sleep)
  spec = type(spec) == "table" and spec or nil
  local left = {}
  for _, kind in ipairs(BODY_FAULTS) do
    local fault = spec ~= nil and spec[kind] or nil
    left[kind] = type(fault) == "table" and M.numeric_option(fault.times, 1) or 0
  end

  return function(ctx, res, fetchdef)
    if spec == nil or type(res) ~= "table" or M.transfer_of(ctx, fetchdef) == nil then
      return res
    end
    local raw = res.stream
    if raw == nil then
      raw = res.body
    end
    local status = res.status
    if not (type(raw) == "string" or type(raw) == "function") or type(status) ~= "number"
        or status < 200 or 300 <= status then
      return res
    end
    local apply = nil
    for _, kind in ipairs(BODY_FAULTS) do
      if 0 < left[kind] then
        left[kind] = left[kind] - 1
        apply = apply or {}
        apply[kind] = spec[kind]
      end
    end
    if apply == nil then
      return res
    end
    local out = {}
    for k, v in pairs(res) do
      out[k] = v
    end
    out.body = nil
    out.stream = faulty_body(ctx, raw, apply, sleep)
    return out
  end
end


return M
