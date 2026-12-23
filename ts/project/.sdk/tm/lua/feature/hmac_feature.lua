-- ProjectName SDK hmac feature
--
-- Each attempt that reaches the base transport is signed afresh, with a new
-- nonce and timestamp, so a retry is never a replay; a response that never
-- reaches the transport is never signed.

local vs = require("utility.struct.struct")
local json = require("dkjson")
local BaseFeature = require("feature.base_feature")
local crypto = require("feature.hmac.crypto")
local cleanmod = require("utility.clean")
local media = require("utility.media")
local transfer = require("utility.transfer")
local optionmod = require("utility.option")

local option = optionmod.option
local OPTION = optionmod.OPTION
local DERIVED = optionmod.DERIVED


local HmacFeature = {}
HmacFeature.__index = HmacFeature
setmetatable(HmacFeature, { __index = BaseFeature })


local function filled(value)
  return type(value) == "string" and value ~= ""
end


-- The chosen scheme's format; nil where the client authenticates some other way.
local function signing_format(ctx)
  local scheme = optionmod.auth_scheme(ctx)
  if type(scheme) ~= "table" or scheme.kind ~= "hmac" then
    return nil
  end
  local format = scheme.hmac
  return type(format) == "table" and format or nil
end


-- Where a caller sets the option a slot of the scheme reads.
local function slot_path(scheme, slot)
  local id = optionmod.slot_id(scheme, slot) or slot
  local entry = OPTION[id]
  return entry ~= nil and entry.path or id
end


local function has(parts, name)
  for _, part in ipairs(parts or {}) do
    if part == name then
      return true
    end
  end
  return false
end


local function fill(parts, values)
  local out = {}
  for i, part in ipairs(parts or {}) do
    out[#out + 1] = (i % 2 == 1) and part or (values[part] or "")
  end
  return table.concat(out)
end


local function encode(bytes, output)
  if output == "hex" then
    return crypto.hex(bytes)
  end
  local b64 = cleanmod.base64(bytes)
  if output == "base64url" then
    return (b64:gsub("%+", "-"):gsub("/", "_"):gsub("=+$", ""))
  end
  return b64
end


local function key_bytes(secret, decode)
  if decode == "hex" then
    if #secret == 0 or #secret % 2 ~= 0 or secret:find("[^0-9a-fA-F]") then
      return nil
    end
    return (secret:gsub("..", function(h) return string.char(tonumber(h, 16)) end))
  end
  if decode == "base64" then
    return crypto.unbase64(secret)
  end
  return secret
end


local function stamp(seconds, time)
  if time == "unixms" then
    return string.format("%d", math.floor(seconds * 1000))
  end
  if time == "iso" then
    local whole = math.floor(seconds)
    return os.date("!%Y-%m-%dT%H:%M:%S", whole) ..
      string.format(".%03dZ", math.floor((seconds - whole) * 1000))
  end
  return string.format("%d", math.floor(seconds))
end


local function now()
  local ok, socket = pcall(require, "socket")
  if ok and type(socket) == "table" and type(socket.gettime) == "function" then
    return socket.gettime()
  end
  return os.time()
end


local function random_bytes(count)
  local file = io.open("/dev/urandom", "rb")
  if file ~= nil then
    local bytes = file:read(count)
    file:close()
    if bytes ~= nil and #bytes == count then
      return bytes
    end
  end
  local out = {}
  for i = 1, count do
    out[i] = string.char(math.random(0, 255))
  end
  return table.concat(out)
end


-- Without a scheme and host, as in a test, the URL is a path alone.
local function split_url(url)
  local host, rest = string.match(url, "^%a[%w+.-]*://([^/?#]*)(.*)$")
  if host == nil then
    host, rest = "", url
  end
  rest = string.gsub(rest, "#.*$", "")
  local path, query = string.match(rest, "^([^?]*)%??(.*)$")
  if path == "" then
    path = "/"
  end
  return host, path, query
end


-- The bytes the transport sends, or the kind of a body it would have to buffer.
local function body_bytes(ctx, fetchdef)
  local ctype = media.header_value(fetchdef.headers, "content-type")
  if vs.getpath(ctx, "point.body.kind") == "multipart" or
    string.find(string.lower(ctype), "^multipart/") ~= nil then
    return nil, "multipart"
  end
  local body = fetchdef.body
  if transfer.is_stream_body(body) then
    return nil, "stream"
  end
  if body == nil then
    return ""
  end
  if type(body) == "table" then
    return json.encode(body)
  end
  return tostring(body)
end


-- A copy, so the signature never lands in the spec a later attempt starts from.
local function with_header(fetchdef, name, value)
  local out = {}
  for k, v in pairs(fetchdef) do
    out[k] = v
  end
  local headers = {}
  for k, v in pairs(type(fetchdef.headers) == "table" and fetchdef.headers or {}) do
    if string.lower(tostring(k)) ~= name then
      headers[k] = v
    end
  end
  headers[name] = value
  out.headers = headers
  return out
end


function HmacFeature.new()
  local self = setmetatable(BaseFeature.new(), HmacFeature)
  self.version = "0.0.1"
  self.name = "hmac"
  self.active = true
  self.client = nil
  self.options = {}
  self._format = nil
  return self
end


function HmacFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options or {}
  self.active = (self.options["active"] == true)

  if not self.active then
    return
  end

  local client = self.client
  if type(client) == "table" and client._hmac == nil then
    client._hmac = { signed = 0, refused = 0 }
  end

  self._format = signing_format(ctx)
  if self._format == nil then
    return
  end

  -- The signature's header is masked by its name, as a credential header is.
  local header = string.lower(tostring(self._format.header or ""))
  local cfg = ctx.cleancfg
  if type(cfg) == "table" and type(cfg.keys) == "table" and
    not cleanmod.clean_key(ctx, header) then
    table.insert(cfg.keys, (string.gsub(header, "[-_]", "")))
  end

  local hmac_self = self
  local utility = ctx.utility
  local inner = utility.fetcher
  utility.fetcher = function(fctx, fullurl, fetchdef)
    local signed, err = hmac_self:_sign(fctx, fullurl, fetchdef)
    if err ~= nil then
      return nil, err
    end
    return inner(fctx, fullurl, signed)
  end

  -- The base transport asks it to sign each redirect hop it follows itself.
  if type(client) == "table" then
    client._signer = function(sctx, url, fetchdef)
      return hmac_self:_sign(sctx, url, fetchdef)
    end
  end
end


-- The credential the secrets feature resolved, when it is in this client.
function HmacFeature:_held()
  local client = self.client
  for _, f in ipairs(type(client) == "table" and client.features or {}) do
    if f.name == "secrets" and type(f.credential) == "function" then
      return f:credential()
    end
  end
  return nil
end


function HmacFeature:_sign(ctx, url, fetchdef)
  local format = self._format
  local testmode = option(ctx, DERIVED.testmode) == true
  local scheme = optionmod.auth_scheme(ctx)
  local secret = optionmod.slot_option(ctx, scheme, "secret")

  local held = self:_held()
  local id = filled(held) and held or optionmod.slot_option(ctx, scheme, "id")
  if not filled(id) or not filled(secret) then
    if testmode then
      return fetchdef
    end
    return nil, self:_refuse(ctx, "hmac_credential",
      "the hmac scheme signs with the " .. slot_path(scheme, "id") .. " and " ..
      slot_path(scheme, "secret") .. " options, and " ..
      slot_path(scheme, filled(id) and "secret" or "id") .. " is not set")
  end

  local key = key_bytes(secret, format.decode)
  if key == nil then
    return nil, self:_refuse(ctx, "hmac_secret", "the " .. slot_path(scheme, "secret") ..
      " option is not " .. tostring(format.decode))
  end

  local hashed = has(format.sign, "bodyhash") or has(format.value, "bodyhash")
  local body, unhashable = "", nil
  if hashed then
    body, unhashable = body_bytes(ctx, fetchdef)
  end
  if unhashable ~= nil then
    return nil, self:_refuse(ctx, "hmac_body",
      "the hmac scheme hashes the body it signs, and a " .. unhashable ..
      " body cannot be hashed without buffering it")
  end

  local seam = testmode and
    { now = option(ctx, OPTION["system.now"]), nonce = option(ctx, OPTION["system.nonce"]) } or {}
  local host, path, query = split_url(url)
  local nonce = format.nonce or {}
  local values = {
    method = string.upper(tostring(fetchdef.method or "GET")),
    path = path .. ((format.path == "path+query" and query ~= "") and ("?" .. query) or ""),
    query = query,
    host = host,
    contenttype = media.header_value(fetchdef.headers, "content-type"),
    nonce = type(seam.nonce) == "string" and seam.nonce or
      encode(random_bytes(math.floor(tonumber(nonce.bytes) or 16)), nonce.output),
    timestamp = stamp(type(seam.now) == "number" and seam.now or now(), format.time),
    bodyhash = hashed and encode(crypto.sha256(body), vs.getpath(format, "body.output")) or "",
    id = tostring(id),
  }
  values.signature = encode(crypto.hmac(key, fill(format.sign, values)), format.output)

  self:_track("signed")
  return with_header(fetchdef, string.lower(tostring(format.header)), fill(format.value, values))
end


function HmacFeature:_refuse(ctx, code, why)
  self:_track("refused")
  return ctx:make_error(code, why)
end


function HmacFeature:_track(outcome)
  local client = self.client
  if type(client) == "table" and type(client._hmac) == "table" then
    client._hmac[outcome] = client._hmac[outcome] + 1
  end
end


-- HMAC-SHA256 of data under key, as raw bytes.
function HmacFeature.hmac(key, data)
  return crypto.hmac(key, data)
end


return HmacFeature
