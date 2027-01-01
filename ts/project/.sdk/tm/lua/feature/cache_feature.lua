-- ProjectName SDK cache feature
--
-- Response caching for safe (read) requests, per client: see the features
-- reference for the key, the write invalidation and the Cache-Control
-- rules.

-- Lua has no HMAC: SipHash-2-4 under a random per-client key separates
-- header sets within one store without holding a header value. It is not a
-- cryptographic commitment.

local json = require("dkjson")
local vs = require("utility.struct.struct")
local BaseFeature = require("feature.base_feature")
local helpers = require("core.helpers")
local media = require("utility.media")
local ascii = require("utility.ascii")
local plainmod = require("utility.plain")
local transfer = require("utility.transfer")
local bare_of = require("utility.origin").bare_of

local CacheFeature = {}
CacheFeature.__index = CacheFeature
setmetatable(CacheFeature, { __index = BaseFeature })

local UNSTORED = { ["no-store"] = true, ["private"] = true, ["no-cache"] = true }


-- A chunk reader, not text, for a replay of a response that offered none.
local function no_text_body()
  local chunk = "not-used"
  return function()
    local out = chunk
    chunk = nil
    return out
  end
end


local function rotl(x, b)
  return (x << b) | (x >> (64 - b))
end


local function sipround(v0, v1, v2, v3)
  v0 = v0 + v1; v1 = rotl(v1, 13); v1 = v1 ~ v0; v0 = rotl(v0, 32)
  v2 = v2 + v3; v3 = rotl(v3, 16); v3 = v3 ~ v2
  v0 = v0 + v3; v3 = rotl(v3, 21); v3 = v3 ~ v0
  v2 = v2 + v1; v1 = rotl(v1, 17); v1 = v1 ~ v2; v2 = rotl(v2, 32)
  return v0, v1, v2, v3
end


local function siphash24(key, data)
  local k0, k1 = string.unpack("<i8<i8", key)
  local v0 = 0x736f6d6570736575 ~ k0
  local v1 = 0x646f72616e646f6d ~ k1
  local v2 = 0x6c7967656e657261 ~ k0
  local v3 = 0x7465646279746573 ~ k1
  local len = #data
  local full = len - (len % 8)
  for i = 1, full, 8 do
    local m = string.unpack("<i8", data, i)
    v3 = v3 ~ m
    v0, v1, v2, v3 = sipround(v0, v1, v2, v3)
    v0, v1, v2, v3 = sipround(v0, v1, v2, v3)
    v0 = v0 ~ m
  end
  local b = len << 56
  for i = 0, (len % 8) - 1 do
    b = b | (string.byte(data, full + i + 1) << (8 * i))
  end
  v3 = v3 ~ b
  v0, v1, v2, v3 = sipround(v0, v1, v2, v3)
  v0, v1, v2, v3 = sipround(v0, v1, v2, v3)
  v0 = v0 ~ b
  v2 = v2 ~ 0xff
  for _ = 1, 4 do
    v0, v1, v2, v3 = sipround(v0, v1, v2, v3)
  end
  return v0 ~ v1 ~ v2 ~ v3
end


CacheFeature._siphash24 = siphash24


local function header_text(v)
  if v == nil then
    return nil
  end
  return ascii.text(v)
end


-- The configured ttl capped by the response's Cache-Control; zero when the
-- response may not be stored.
local function cache_lifetime(headers, ttl)
  local control = ""
  for k, v in pairs(type(headers) == "table" and headers or {}) do
    if type(k) == "string" and ascii.lower(k) == "cache-control" then
      control = ascii.lower(header_text(v) or "")
    end
  end
  local life = ttl
  for part in string.gmatch(control .. ",", "([^,]*),") do
    local directive = string.match(part, "^%s*(.-)%s*$")
    if UNSTORED[directive] then
      return 0
    end
    local secs = string.match(directive, '^max%-age%s*=%s*"?(%d+)"?$')
    if secs ~= nil then
      life = math.min(life, tonumber(secs) * 1000)
    end
  end
  return life
end


local function url_scope(url)
  local base = string.match(url, "^[^?#]*")
  return (string.gsub(base, "/+$", ""))
end


local function url_parent(scope)
  local root = 0
  local scheme = string.find(scope, "://", 1, true)
  if scheme ~= nil then
    root = string.find(scope, "/", scheme + 3, true)
    if root == nil then
      return scope
    end
    root = root - 1
  end
  local cut = 0
  for i = #scope, 1, -1 do
    if string.sub(scope, i, i) == "/" then
      cut = i - 1
      break
    end
  end
  return string.sub(scope, 1, math.max(cut, root))
end


local function scope_under(scope, prefix)
  return scope == prefix or string.sub(scope, 1, #prefix + 1) == prefix .. "/"
end


-- Whether two bodies are the same in kind and in value. What the reader never
-- makes is not the same.
local function same_value(a, b)
  if type(a) ~= type(b) or math.type(a) ~= math.type(b) then
    return false
  end
  if type(a) ~= "table" then
    return a == b
  end
  local ma, mb = getmetatable(a), getmetatable(b)
  if type(ma) ~= "table" or type(mb) ~= "table" or ma.__jsontype == nil or ma.__jsontype ~= mb.__jsontype then
    return false
  end
  for k, v in pairs(a) do
    if not same_value(v, b[k]) then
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


-- A body of one answer's own.
local function snapshot_body(snapshot)
  if snapshot.valued then
    return helpers.copy_value(snapshot.data)
  end
  local ok, data = pcall(media.read_json, snapshot.text)
  if ok then
    return data
  end
  return nil
end


local function snapshot_size(snapshot)
  local size = #(snapshot.text or "")
  if snapshot.valued then
    size = size + #vs.jsonify(snapshot.data, { indent = 0 })
  end
  return size
end


function CacheFeature.new()
  local self = setmetatable(BaseFeature.new(), CacheFeature)
  self.version = "0.0.1"
  self.name = "cache"
  self.active = true
  self.client = nil
  self.options = nil
  self.store = {}
  self.order = {}
  self.size = 0
  return self
end


function CacheFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options or {}

  if options["active"] == true then
    self.active = true
  else
    self.active = false
  end

  if not self.active then
    return
  end

  self.store = {}
  self.order = {}
  self.size = 0
  self.secret = helpers.random_bytes(16)

  local cache_self = self
  local utility = ctx.utility
  local inner = utility.fetcher

  -- A request to another origin is not the API's to keep.
  utility.fetcher = function(fctx, fullurl, fetchdef)
    if bare_of(fctx, fullurl, fetchdef) ~= nil then
      return inner(fctx, fullurl, fetchdef)
    end
    return cache_self:_through(fctx, fullurl, fetchdef, inner)
  end
end


function CacheFeature:_through(ctx, fullurl, fetchdef, inner)
  local method = "GET"
  if fetchdef ~= nil and type(fetchdef["method"]) == "string" then
    method = ascii.upper(fetchdef["method"])
  end

  local methods = self.options["methods"] or { "GET" }
  local cacheable_method = false
  for _, m in ipairs(methods) do
    if m == method then
      cacheable_method = true
      break
    end
  end
  if not cacheable_method then
    if method == "GET" or method == "HEAD" then
      return inner(ctx, fullurl, fetchdef)
    end
    local out = table.pack(pcall(inner, ctx, fullurl, fetchdef))
    self:_invalidate(fullurl)
    if not out[1] then
      error(out[2], 0)
    end
    return table.unpack(out, 2, out.n)
  end

  -- A link to a file is good for a while, and may be good once: a stored one
  -- would answer the call that asks for a fresh one.
  if type(ctx.point) == "table" and ctx.point.links ~= nil then
    self:_track("bypass")
    return inner(ctx, fullurl, fetchdef)
  end

  local headers = fetchdef ~= nil and fetchdef["headers"] or nil
  local key = method .. " " .. fullurl .. " " .. self:_digest(ctx, headers)
  local now = self:_now()
  local hit = self.store[key]

  if hit ~= nil and hit.expiry > now then
    self:_track("hit")
    return self:_replay(hit.snapshot, snapshot_body(hit.snapshot)), nil
  end
  self:_drop(key)

  local res, err = inner(ctx, fullurl, fetchdef)

  local ttl = 0
  if err == nil and self:_cacheable(res) then
    ttl = cache_lifetime(res["headers"], self.options["ttl"] == nil and 5000 or self.options["ttl"])
  end
  if ttl <= 0 then
    self:_track("bypass")
    return res, err
  end

  local given = nil
  local told = media.gives_text(res)
  if type(res["json"]) == "function" and media.has_body(res) then
    local ok, value = pcall(res["json"])
    if not ok then
      -- Not stored: the operation meets the failure.
      self:_track("bypass")
      local failing = {}
      for k, v in pairs(res) do
        failing[k] = v
      end
      failing.json = function() error(value, 0) end
      return failing, nil
    end
    given = value
  else
    transfer.cancel_body(res)
  end

  local snapshot, data = self:_snapshot(res, given, told)
  local size = snapshot_size(snapshot)
  if size > self:_size_max() then
    self:_track("bypass")
  else
    self:_put(key, { expiry = now + ttl, scope = url_scope(fullurl), size = size, snapshot = snapshot })
    self:_track("miss")
  end
  return self:_replay(snapshot, data), nil
end


-- A header that a feature writes anew for each call is no part of the request.
function CacheFeature:_digest(ctx, headers)
  local percall = {}
  for _, name in ipairs(ctx.out["percall"] or {}) do
    percall[name] = true
  end
  local pairs_ = {}
  if type(headers) == "table" then
    for k, v in pairs(headers) do
      if type(k) == "string" and not percall[k] then
        table.insert(pairs_, { ascii.lower(k), plainmod.header_text(k, v) })
      end
    end
  end
  table.sort(pairs_, function(a, b)
    if a[1] ~= b[1] then
      return ascii.less(a[1], b[1])
    end
    return ascii.less(a[2], b[2])
  end)
  local parts = {}
  for _, p in ipairs(pairs_) do
    table.insert(parts, p[1] .. ":" .. p[2] .. "\n")
  end
  return string.format("%016x", siphash24(self.secret, table.concat(parts)))
end


function CacheFeature:_invalidate(url)
  local path = url_scope(url)
  local collection = url_parent(path)
  local dropped = {}
  for key, entry in pairs(self.store) do
    if scope_under(entry.scope, path) or entry.scope == collection then
      table.insert(dropped, key)
    end
  end
  for _, key in ipairs(dropped) do
    self:_drop(key)
  end
end


-- The oldest entries go first.
function CacheFeature:_put(key, entry)
  self:_drop(key)
  local max = self.options["max"] == nil and 256 or self.options["max"]
  while #self.order > 0 and (#self.order >= max or self.size + entry.size > self:_size_max()) do
    self:_drop(self.order[1])
  end
  table.insert(self.order, key)
  self.store[key] = entry
  self.size = self.size + entry.size
end


function CacheFeature:_drop(key)
  local entry = self.store[key]
  if entry == nil then
    return
  end
  self.store[key] = nil
  self.size = self.size - entry.size
  for i = #self.order, 1, -1 do
    if self.order[i] == key then
      table.remove(self.order, i)
    end
  end
end


-- No text where the store may hold no entry.
function CacheFeature:_size_max()
  if self.options["max"] ~= nil and self.options["max"] < 1 then return -1 end
  local size = self.options["size"]
  local max = type(size) == "table" and size["max"] or nil
  return max == nil and 33554432 or max
end


-- A body the transport could not read as JSON passes through, for the operation
-- to report. One longer than the bound passes by, unread.
-- An answer that says when to ask again is none for the request that does.
function CacheFeature:_cacheable(res)
  if res == nil or res["unreadable"] == true then
    return false
  end
  local status, text = res["status"], res["body"]
  if type(text) == "string" and #text > self:_size_max()
      or status == 202 and media.header_value(res["headers"], "retry-after") ~= "" then
    return false
  end
  return type(status) == "number" and status >= 200 and status < 300 and self:_json(res)
end


-- A body that declares another type than JSON passes by, unread.
function CacheFeature:_json(res)
  local ctype = ""
  if type(res["headers"]) == "table" then
    for k, v in pairs(res["headers"]) do
      if type(k) == "string" and ascii.lower(k) == "content-type" then
        ctype = tostring(v)
      end
    end
  end
  return ctype == "" or media.is_json_media(ctype)
end


-- What the store keeps of a response, and the body of this answer. It keeps the
-- text where reading it gives what the answer's json gave, else a copy of those
-- values.
function CacheFeature:_snapshot(res, given, told)
  local headers = {}
  if type(res["headers"]) == "table" then
    for k, v in pairs(res["headers"]) do
      if type(k) == "string" then
        headers[ascii.lower(k)] = v
      end
    end
  end
  local snapshot = {
    status = res["status"],
    statusText = res["statusText"],
    headers = headers,
    text = type(res["body"]) == "string" and res["body"] or nil,
    url = res["url"],
    empty = not media.has_body(res),
    valued = false,
  }
  if told then
    return snapshot, given
  end
  if snapshot.text ~= nil then
    local data = snapshot_body(snapshot)
    if same_value(data, given) then
      return snapshot, data
    end
  end
  snapshot.valued = true
  snapshot.data = helpers.copy_value(given)
  return snapshot, snapshot_body(snapshot)
end


function CacheFeature:_replay(snapshot, data)
  -- Fresh header copy per replay so pipeline consumers cannot mutate the
  -- cached snapshot.
  local headers = {}
  for k, v in pairs(snapshot.headers or {}) do
    headers[k] = v
  end
  return {
    status = snapshot.status,
    statusText = snapshot.statusText,
    -- Where the answer came from, which the cost feature checks before it reads a price.
    url = type(snapshot.url) == "string" and snapshot.url or nil,
    body = snapshot.empty and json.null or snapshot.text or no_text_body(),
    json = function() return data end,
    headers = headers,
  }
end


function CacheFeature:_now()
  local now = self.options["now"]
  if type(now) == "function" then
    return now()
  end
  return helpers.now_ms()
end


function CacheFeature:_track(kind)
  local client = self.client
  if client._cache == nil then
    client._cache = { hit = 0, miss = 0, bypass = 0 }
  end
  client._cache[kind] = client._cache[kind] + 1
end


return CacheFeature
