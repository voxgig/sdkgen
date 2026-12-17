-- ProjectName SDK origin test
--
-- The API's origins are the client's base, the servers a point declares, for
-- that point, and the origins a link declares, for that link. A request to any
-- other origin is built bare and sent bare. Two listeners record every request
-- they are sent; 127.0.0.1 and localhost differ as hosts, so as origins.

local sdk = require("project-name-_sdk")
local json = require("dkjson")
local vs = require("utility.struct.struct")
local fetchermod = require("utility.fetcher")
local originmod = require("utility.origin")
local optionmod = require("utility.option")
local binary = require("utility.binary")
local runner = require("test.runner")

local KEY = "APIKEY-canary-k4f8w2"
local BEARER = "BEARER-canary-b7d2x5"
local REFRESH = "REFRESH-canary-r3n6y8"
local BOUGHT = "BOUGHT-canary-t9q1z4"
local OPT = "OPTION-canary-o5h3j7"
local COOKIE = "COOKIE-canary-c2m8l6"
local HSECRET = "HMAC-secret-s6v4p9"
local STATED = "STATED-canary-l1k5m3"

local CREDENTIAL_NAMES = { "authorization", "cookie", "x-api-key", "x-hmac" }
local CHANGED = "a request to another origin had its headers changed after it was built: "
local UNREAD = "a request to another origin carries headers that cannot be read"

local HMAC_SCHEME = {
  name = "hmac", kind = "hmac", credential = { "apikey", "secret" },
  hmac = {
    header = "x-hmac",
    value = { 'Hmac id="', "id", '", nonce="', "nonce", '", timestamp="', "timestamp",
      '", response="', "signature", '"' },
    sign = { "", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n", "bodyhash", "" },
    digest = "sha256", decode = "utf8", output = "hex",
    body = { digest = "sha256", output = "hex" },
    nonce = { bytes = 32, output = "hex" },
    time = "unix", path = "path",
  },
}

local CONFIG = require("config_shared")()

local CASES = 0

-- Without luasocket there are no listeners and no URL reading, so the tests are pending.
local has_socket = pcall(require, "socket.http")

-- A skipped case says why, so a run that skips everything cannot pass unseen.
local function skipped(why)
  if why == nil then
    CASES = CASES + 1
    return false
  end
  print("SKIP origin: " .. why)
  return true
end

local function without(name)
  return type(vs.getpath(CONFIG, "feature." .. name)) ~= "table" and
    ("this SDK was generated without the " .. name .. " feature") or nil
end


-- Both listeners in a second interpreter, Lua having no threads. Each request
-- is printed as a line of JSON before it is answered.
local SERVER = [[
  local socket = require("socket")
  local json = require("dkjson")
  local api = assert(socket.bind("127.0.0.1", 0))
  local other = assert(socket.bind("127.0.0.1", 0))
  local oport = select(2, other:getsockname())
  local declared = "http://127.0.0.1:" .. oport
  local otherhost = "http://localhost:" .. oport
  io.stdout:write(select(2, api:getsockname()), " ", oport, "\n")
  io.stdout:flush()

  local function body_of(sock, headers)
    if string.find(string.lower(headers["transfer-encoding"] or ""), "chunked", 1, true) then
      local parts = {}
      while true do
        local size = tonumber(string.match(sock:receive("*l") or "", "^%s*(%x+)") or "0", 16)
        if size == 0 then
          repeat local line = sock:receive("*l") until line == nil or line == ""
          return table.concat(parts)
        end
        parts[#parts + 1] = sock:receive(size) or ""
        sock:receive("*l")
      end
    end
    local length = tonumber(headers["content-length"] or "0") or 0
    return length > 0 and (sock:receive(length) or "") or ""
  end

  local function route(where, full, headers)
    local path = string.match(full, "^[^?]*")
    local typed = { ["content-type"] = "application/json" }
    if where == "api" then
      if path == "/token" then
        return 200, typed, json.encode({ access_token = BOUGHT })
      elseif path == "/guarded" then
        local held = string.find(full, BOUGHT, 1, true) ~= nil
        for _, v in pairs(headers) do
          held = held or string.find(v, BOUGHT, 1, true) ~= nil
        end
        return held and 200 or 403, typed, held and '{"ok":true}' or "{}"
      elseif path == "/up" then
        return 307, { location = declared .. "/landed" }, ""
      elseif path == "/up-other" then
        return 307, { location = otherhost .. "/landed" }, ""
      end
      return 200, typed, '{"ok":true}'
    end
    if path == "/denied" then
      return 403, typed, "{}"
    elseif path == "/unauthorized" then
      return 401, typed, "{}"
    elseif path == "/hop" then
      return 302, { location = otherhost .. "/landed" }, ""
    elseif path == "/hop-same" then
      return 302, { location = "/landed" }, ""
    end
    return 200, { ["content-type"] = "application/json", ["x-cost"] = "5" },
      '{"id":"landed","title":"Landed"}'
  end

  while true do
    local ready = socket.select({ api, other }, nil, 120)
    local srv = ready and ready[1]
    if not srv then break end
    local sock = srv:accept()
    if sock then
      sock:settimeout(20)
      local where = srv == api and "api" or "other"
      local method, full = string.match(sock:receive("*l") or "", "^(%S+) (%S+)")
      local headers = {}
      while true do
        local line = sock:receive("*l")
        if line == nil or line == "" then break end
        local name, value = string.match(line, "^([^:]+):%s*(.-)%s*$")
        if name then
          name = string.lower(name)
          headers[name] = headers[name] ~= nil and headers[name] .. ", " .. value or value
        end
      end
      if string.lower(headers["expect"] or "") == "100-continue" then
        sock:send("HTTP/1.1 100 Continue\r\n\r\n")
      end
      local body = body_of(sock, headers)
      io.stdout:write(json.encode({ where = where, origin = "http://" .. (headers.host or ""),
        method = method or "", url = full or "", headers = headers, body = body }), "\n")
      io.stdout:flush()
      if full == "/stop" then
        sock:close()
        break
      end
      local status, out, text = route(where, full or "", headers)
      if method == "HEAD" then text = "" end
      out["content-length"] = tostring(#text)
      out["connection"] = "close"
      local answer = { "HTTP/1.1 " .. status .. " X\r\n" }
      for k, v in pairs(out) do
        answer[#answer + 1] = k .. ": " .. v .. "\r\n"
      end
      sock:send(table.concat(answer) .. "\r\n" .. text)
      sock:close()
    end
  end
]]

local LISTENING = nil
local ARRIVALS = {}
local SIGNATURES = {}

local function listeners()
  if LISTENING ~= nil then
    return LISTENING
  end
  local first = 0
  while arg and arg[first - 1] ~= nil do first = first - 1 end
  local lua = arg and first < 0 and arg[first] or "lua"
  local script = os.tmpname()
  local f = assert(io.open(script, "w"))
  f:write(string.format("package.path = %q\npackage.cpath = %q\nlocal BOUGHT = %q\n",
    package.path, package.cpath, BOUGHT), SERVER)
  f:close()
  local child = assert(io.popen(string.format("%q %q", lua, script)))
  local aport, oport = string.match(assert(child:read("*l")), "^(%d+) (%d+)$")
  LISTENING = {
    child = child, script = script, aport = tonumber(aport),
    api = "http://127.0.0.1:" .. aport,
    declared = "http://127.0.0.1:" .. oport,
    otherhost = "http://localhost:" .. oport,
  }
  return LISTENING
end

-- A request of the test's own, outside the SDK, to the API's listener.
local function knock(path)
  local sock = assert(require("socket").connect("127.0.0.1", listeners().aport))
  sock:settimeout(20)
  sock:send("GET " .. path .. " HTTP/1.0\r\nHost: test\r\n\r\n")
  sock:receive("*a")
  sock:close()
end

-- Every request the listeners have printed, up to a request of the test's own.
local function sync()
  knock("/sync")
  while true do
    local line = assert(listeners().child:read("*l"), "the listeners stopped")
    local arrival = json.decode(line)
    if arrival.url == "/sync" then
      return
    end
    if arrival.where == "api" and arrival.headers["x-hmac"] ~= nil then
      SIGNATURES[#SIGNATURES + 1] = arrival.headers["x-hmac"]
    end
    ARRIVALS[#ARRIVALS + 1] = arrival
  end
end

local function clear()
  sync()
  ARRIVALS = {}
end

local function at(where)
  sync()
  local out = {}
  for _, a in ipairs(ARRIVALS) do
    if a.where == where then
      out[#out + 1] = a
    end
  end
  return out
end

local function path_of(arrival)
  return string.match(arrival.url, "^[^?]*")
end

local function tokens()
  local n = 0
  for _, a in ipairs(at("api")) do
    if path_of(a) == "/token" then
      n = n + 1
    end
  end
  return n
end

local function bases()
  return listeners()
end

-- Every canary a request to another origin must not carry, wherever it hides.
local function leaked(arrival)
  local lines = { arrival.url, arrival.body }
  for k, v in pairs(arrival.headers) do
    lines[#lines + 1] = k .. ": " .. v
  end
  local text = table.concat(lines, "\n")
  local canaries = { KEY, BEARER, REFRESH, BOUGHT, OPT, COOKIE, HSECRET, table.unpack(SIGNATURES) }
  local found = {}
  for _, c in ipairs(canaries) do
    if string.find(text, c, 1, true) then
      found[#found + 1] = c
    end
  end
  for _, name in ipairs(CREDENTIAL_NAMES) do
    if arrival.headers[name] ~= nil then
      found[#found + 1] = name
    end
  end
  return found
end


-- A client as its constructor leaves it, signing with an hmac scheme of the
-- test's own, its features' wrappers made again over the base transport, or
-- over send where one is given. Features are named in the order they wrap.
local function stack(features, opts)
  opts = opts or {}
  local fmap = {}
  for _, entry in ipairs(features or {}) do
    local why = without(entry[1])
    if why ~= nil then
      return nil, why
    end
    local fopts = { active = true }
    for k, v in pairs(entry[2] or {}) do
      fopts[k] = v
    end
    fmap[entry[1]] = fopts
  end
  local options = {
    base = bases().api, apikey = KEY, secret = HSECRET,
    headers = { ["x-opt"] = OPT, cookie = "sid=" .. COOKIE },
    auth = { prefix = "Bearer" }, feature = fmap,
  }
  for k, v in pairs(opts.over or {}) do
    options[k] = v
  end
  local client = sdk.new(runner.at_path(options))
  local utility = client:get_utility()
  utility.fetcher = opts.send or fetchermod.fetcher
  local root = client:get_root_ctx()
  local optable = {}
  for k, v in pairs(root.optable) do
    optable[k] = v
  end
  optable[optionmod.DERIVED.scheme.slot] = HMAC_SCHEME
  local rootctx = utility.make_context({ client = client, utility = utility, optable = optable }, root)
  for _, entry in ipairs(features or {}) do
    for _, made in ipairs(client.features) do
      if made.name == entry[1] then
        made:init(rootctx, fmap[entry[1]])
      end
    end
  end
  if opts.wrap ~= nil then
    utility.fetcher = opts.wrap(utility.fetcher)
  end
  return { client = client, utility = utility, rootctx = rootctx }
end

local function ctx(s, point)
  return s.utility.make_context({ point = point }, s.rootctx)
end

local function feature(s, name)
  for _, made in ipairs(s.client.features) do
    if made.name == name then
      return made
    end
  end
  return nil
end

local function signed_count(s)
  return (s.client._hmac or {}).signed
end

-- What the pipeline gives an API request before the transport.
local function api_headers()
  return { authorization = "Bearer " .. BEARER, ["x-api-key"] = KEY, ["x-opt"] = OPT,
    cookie = "sid=" .. COOKIE }
end

local function stated_headers()
  return { ["content-type"] = "application/octet-stream", range = "bytes=0-9" }
end

local function declaring(server)
  return { servers = { { url = server .. "/api/2.0" } } }
end

local function bare(s, path, spec, point)
  return fetchermod.bare_request(ctx(s, point), bases().declared .. path, spec)
end

local function fetch(s, path, point)
  return s.utility.fetcher(ctx(s, point), bases().api .. path,
    { method = "GET", headers = api_headers() })
end

local function refused(label, err, msg, ...)
  assert.is_true(type(err) == "table" and err.is_sdk_error == true, label .. ": not refused")
  assert.are.equal("binary_link_refused", err.code, label .. ": " .. tostring(err.msg))
  assert.are.equal(msg, err.msg, label)
  for _, value in ipairs({ ... }) do
    assert.is_nil(string.find(err.msg, value, 1, true), label)
  end
end

local function with(headers, over)
  local out = {}
  for k, v in pairs(headers or {}) do
    out[k] = v
  end
  for k, v in pairs(over) do
    out[k] = v
  end
  return out
end

-- A test-only wrapper that hands the transport other headers.
local function headed(change)
  return function(inner)
    return function(fctx, url, fetchdef)
      local def = {}
      for k, v in pairs(fetchdef) do
        def[k] = v
      end
      def.headers = change(fetchdef.headers)
      return inner(fctx, url, def)
    end
  end
end

-- What luasocket reads from a carrier: whatever pairs yields.
local function yielding(entries)
  return setmetatable({}, { __pairs = function() return next, entries, nil end })
end


local WRAPPERS = {
  { "adds", function(h) return with(h, { ["x-added"] = "added-value" }) end, "x-added" },
  { "adds, spelled otherwise", function(h) return with(h, { ["X-Added"] = "added-value" }) end, "x-added" },
  { "adds, under a number", function(h) return with(h, { [7] = "added-value" }) end, "7" },
  { "changes", function(h) return with(h, { range = "bytes=0-99999" }) end, "range" },
  { "changes, spelled otherwise", function(h) return with(h, { Range = "bytes=0-99999" }) end, "range" },
  { "changes, as a number", function(h) return with(h, { range = 99999 }) end, "range" },
  { "removes", function(h)
    local out = with(h, {})
    out["content-type"] = nil
    return out
  end, "content-type" },
}

local CARRIERS = {
  { "a table that yields pairs", function(h)
    return yielding(with(h, { authorization = "Bearer " .. BEARER }))
  end },
  { "a table whose pairs adds", function(h)
    local entries = with(h, { authorization = "Bearer " .. BEARER })
    return setmetatable(with(h, {}), { __pairs = function() return next, entries, nil end })
  end },
}

local UNREADABLE = {
  { "a string", function() return "authorization: Bearer " .. BEARER end },
  { "a table value", function(h) return with(h, { authorization = { "Bearer " .. BEARER } }) end },
  { "a boolean value", function(h) return with(h, { authorization = true }) end },
  { "a name that is not a name", function(h) return with(h, { [true] = "Bearer " .. BEARER }) end },
  { "pairs that fails", function()
    return setmetatable({}, { __pairs = function() error("Bearer " .. BEARER) end })
  end },
}

local STREAMS = {
  { "a string source", function()
    return require("ltn12").source.string("STREAMED-BYTES")
  end },
  { "a file read as it is sent", function()
    local path = os.tmpname()
    local f = assert(io.open(path, "wb"))
    f:write("STREAMED-BYTES")
    f:close()
    local source = require("ltn12").source.file(assert(io.open(path, "rb")))
    os.remove(path)
    return source
  end },
  { "a body read as it is sent", function(c)
    return binary.plan({ "STREAMED-", "BYTES" }):open(c)
  end },
}

local FEATURES = {
  { "cache" },
  { "cost", { header = "x-cost" } },
  { "hmac" },
  { "netsim" },
  { "proxy", { url = "http://proxy.example.test:3128" } },
  { "ratelimit", { rate = 100 } },
  { "retry" },
  { "secrets", { exchange = { active = true, statuses = { 401, 403 } } } },
  { "timeout", { ms = 5000 } },
}


local function signed()
  if runner.at_home(CONFIG.options or {}).auth == nil then
    return nil, "this SDK's config declares no auth, so its secrets feature buys no token"
  end
  return stack({
    { "hmac" },
    { "secrets", { exchange = { active = true, url = bases().api .. "/token",
      statuses = { 403 }, refresh = REFRESH } } },
  })
end


local check = has_socket and it or pending

describe("origin", function()

  before_each(function()
    if has_socket then
      clear()
    end
  end)

  check("names the base's origin, and no other", function()
    local s = stack({}, { over = { base = "https://api.example.test/v1" } })
    local c = ctx(s)
    skipped(nil)
    for _, url in ipairs({ "https://api.example.test/v2/x", "https://API.example.test",
      "https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d",
      "https://user:pw@api.example.test/x" }) do
      assert.is_true(originmod.api_origin(c, url), url)
    end
    for _, url in ipairs({ "http://api.example.test/v1/x", "https://api.example.test:8443/v1/x",
      "https://upload.example.test/v1/x", "https://example.test/v1",
      "https://api.example.test.evil.test/v1", "https://user:pw@api.example.test.evil.test/",
      "https://api.example.test\\@evil.test/", "//api.example.test/x", "/v1/x", "v1/x", "",
      "not a url", "file:///etc/passwd", "http://[::1", "https://api.example.test:99999/x",
      "https://api.example.test:x/", false, 42 }) do
      assert.is_false(originmod.api_origin(c, url), tostring(url))
    end
    assert.is_false(originmod.api_origin(c, nil))
  end)

  check("names a server the point declares, for that point", function()
    local s = stack({}, { over = { base = "https://api.example.test" } })
    skipped(nil)
    local point = { servers = { { url = "https://upload.example.test/api/2.0" },
      { url = "https://{region}.example.test" } } }
    assert.is_true(originmod.api_origin(ctx(s, point), "https://upload.example.test/x"))
    assert.is_false(originmod.api_origin(ctx(s, {}), "https://upload.example.test/x"))
    assert.is_false(originmod.api_origin(ctx(s), "https://upload.example.test/x"))
    assert.is_false(originmod.api_origin(ctx(s, point), "http://upload.example.test/x"))
    assert.is_false(originmod.api_origin(ctx(s, point), "https://{region}.example.test/x"))
  end)

  check("names an origin the link declares, for that link", function()
    local s = stack({}, { over = { base = "https://api.example.test" } })
    skipped(nil)
    local c = ctx(s)
    local link = { origins = { "https://files.example.test" } }
    assert.is_true(originmod.api_origin(c, "https://files.example.test/f/1", link))
    assert.is_false(originmod.api_origin(c, "https://files.example.test/f/1"))
    assert.is_false(originmod.api_origin(c, "https://files.example.test/f/1", { origins = {} }))
    assert.is_false(originmod.api_origin(c, "https://files.example.test:444/f/1", link))
  end)

  check("names nothing without a base", function()
    local s = stack({}, { over = { base = "" } })
    skipped(nil)
    assert.is_false(originmod.api_origin(ctx(s), bases().api .. "/x"))
    assert.is_false(originmod.api_origin(ctx(s, { servers = { { url = "/relative" } } }),
      bases().api .. "/x"))
  end)

  check("signs and buys for the API itself", function()
    local s, why = signed()
    if skipped(why) then return end
    local res, err = s.utility.fetcher(ctx(s), bases().api .. "/guarded",
      { method = "GET", headers = api_headers() })
    assert.is_nil(err)
    assert.are.equal(200, res.status)
    assert.are.equal(1, tokens())
    local guarded = {}
    for _, a in ipairs(at("api")) do
      if path_of(a) == "/guarded" then
        guarded[#guarded + 1] = a
      end
    end
    assert.are.equal(2, #guarded)
    local values = { guarded[2].url }
    for _, v in pairs(guarded[2].headers) do
      values[#values + 1] = v
    end
    assert.is_truthy(string.find(table.concat(values, " "), BOUGHT, 1, true))
    for _, a in ipairs(guarded) do
      assert.is_true((a.headers["x-hmac"] or "") ~= "", "the API was not sent a signature")
      assert.are.equal(OPT, a.headers["x-opt"])
    end
  end)

  check("sends another origin nothing of the client's", function()
    local s, why = signed()
    if skipped(why) then return end
    fetch(s, "/guarded")
    assert.are.equal(1, tokens())
    local count = signed_count(s)
    clear()

    for _, call in ipairs({ { "GET", "/denied", 403 }, { "PUT", "/denied", 403 },
      { "GET", "/unauthorized", 401 }, { "HEAD", "/landed", 200 } }) do
      local spec = { method = call[1], headers = stated_headers() }
      if call[1] == "PUT" then
        spec.body = "BYTES"
      end
      local res, err = bare(s, call[2], spec)
      assert.is_nil(err, call[1] .. " " .. call[2])
      assert.are.equal(call[3], res.status, call[1] .. " " .. call[2])
    end
    assert.are.equal(0, tokens(), "a refusal from another origin bought a token")
    assert.are.equal(count, signed_count(s), "a request to another origin was signed")
    assert.are.equal(0, #at("api"))
    local other = at("other")
    assert.are.equal(4, #other)
    for _, a in ipairs(other) do
      assert.are.same({}, leaked(a), a.method .. " " .. a.url)
      assert.are.equal("bytes=0-9", a.headers["range"])
      assert.are.equal("application/octet-stream", a.headers["content-type"])
      assert.are_not.equal("PROJECTUSERAGENT", a.headers["user-agent"])
    end
  end)

  check("sends a credential the link states, and masks it from then on", function()
    local s, why = stack({ { "hmac" } })
    if skipped(why) then return end
    local c = ctx(s)
    assert.is_false(s.utility.clean_secret(c, "x-note", "Token " .. STATED))
    local res, err = fetchermod.bare_request(c, bases().declared .. "/landed", { method = "GET",
      headers = { authorization = "Token " .. STATED, ["x-amz-meta-note"] = "kept" } })
    assert.is_nil(err)
    assert.are.equal(200, res.status)
    local other = at("other")
    assert.are.equal(1, #other)
    assert.are.equal("Token " .. STATED, other[1].headers["authorization"])
    assert.are.equal("kept", other[1].headers["x-amz-meta-note"])
    assert.is_nil(other[1].headers["x-hmac"])
    assert.is_true(s.utility.clean_secret(c, "x-note", "Token " .. STATED))
    local cleaned = json.encode(s.utility.clean(c, { note = "the token is " .. STATED }))
    assert.is_nil(string.find(cleaned, STATED, 1, true))
  end)

  check("follows another origin's redirects bare, and drops the stated credential leaving it", function()
    local s, why = stack({ { "hmac" } })
    if skipped(why) then return end
    local count = signed_count(s)
    for _, path in ipairs({ "/hop-same", "/hop" }) do
      local res, err = bare(s, path, { method = "GET",
        headers = { authorization = "Token " .. STATED } })
      assert.is_nil(err, path)
      assert.are.equal(200, res.status, path)
    end
    assert.are.equal(count, signed_count(s))
    local seen = {}
    for _, a in ipairs(at("other")) do
      seen[#seen + 1] = a.origin .. a.url .. " " .. (a.headers["authorization"] or "-")
      assert.is_nil(a.headers["x-hmac"], a.url)
    end
    assert.are.same({
      bases().declared .. "/hop-same Token " .. STATED,
      bases().declared .. "/landed Token " .. STATED,
      bases().declared .. "/hop Token " .. STATED,
      bases().otherhost .. "/landed -",
    }, seen)
  end)

  for _, under in ipairs({ { "alone", {} }, { "under hmac", { { "hmac" } } } }) do
    for _, wrapper in ipairs(WRAPPERS) do
      check("refuses a bare request a wrapper " .. wrapper[1] .. ", " .. under[1], function()
        local s, why = stack(under[2], { wrap = headed(wrapper[2]) })
        if skipped(why) then return end
        for _, method in ipairs({ "GET", "HEAD", "PUT" }) do
          local spec = { method = method, headers = stated_headers() }
          if method == "PUT" then
            spec.body = "BYTES"
          end
          local _, err = bare(s, "/landed", spec)
          refused(wrapper[1] .. " " .. method, err, CHANGED .. wrapper[3], "added-value", "99999")
        end
        assert.are.equal(0, #at("other"), wrapper[1] .. ": a refused request was sent")
        local res, err = fetch(s, "/ok")
        assert.is_nil(err, wrapper[1] .. ": the wrapper broke an API request")
        assert.are.equal(200, res.status, wrapper[1] .. ": the wrapper broke an API request")
        assert.are.equal(1, #at("api"))
      end)
    end
  end

  for _, carrier in ipairs(CARRIERS) do
    check("refuses a credential added in " .. carrier[1], function()
      local s, why = stack({}, { wrap = headed(carrier[2]) })
      if skipped(why) then return end
      local _, err = bare(s, "/landed", { method = "GET", headers = stated_headers() })
      refused(carrier[1], err, CHANGED .. "authorization", BEARER)
      assert.are.equal(0, #at("other"), "a refused request was sent")
    end)
  end

  check("sends the record, not a name only an index answers", function()
    local s, why = stack({}, { wrap = headed(function(h)
      return setmetatable(with(h, {}), { __index = { authorization = "Bearer " .. BEARER } })
    end) })
    if skipped(why) then return end
    local res, err = bare(s, "/landed", { method = "GET", headers = stated_headers() })
    assert.is_nil(err)
    assert.are.equal(200, res.status)
    local other = at("other")
    assert.are.equal(1, #other)
    assert.are.same({}, leaked(other[1]))
  end)

  for _, unreadable in ipairs(UNREADABLE) do
    check("refuses headers that cannot be read: " .. unreadable[1], function()
      local s, why = stack({}, { wrap = headed(unreadable[2]) })
      if skipped(why) then return end
      local _, err = bare(s, "/landed", { method = "GET", headers = stated_headers() })
      refused(unreadable[1], err, UNREAD, BEARER)
      assert.are.equal(0, #at("other"), "a refused request was sent")
    end)
  end

  for _, stream in ipairs(STREAMS) do
    check("sends a stream body bare: " .. stream[1], function()
      local s, why = stack({})
      if skipped(why) then return end
      local c = ctx(s)
      local res, err = fetchermod.bare_request(c, bases().declared .. "/landed", { method = "PUT",
        headers = { ["content-type"] = "application/octet-stream" }, body = stream[2](c) })
      assert.is_nil(err)
      assert.are.equal(200, res.status)
      local other = at("other")
      assert.are.equal(1, #other)
      assert.are.equal("STREAMED-BYTES", other[1].body)
    end)
  end

  for _, entry in ipairs(FEATURES) do
    check("passes a bare request through " .. entry[1], function()
      local sent = {}
      local recorder = function(_fctx, _url, fetchdef)
        sent[#sent + 1] = fetchdef
        return { status = 403, statusText = "Forbidden", headers = { ["content-type"] = "application/json" },
          json = function() return {} end, body = "{}" }, nil
      end
      local fopts = entry[2]
      if entry[1] == "secrets" then
        fopts = { exchange = with(entry[2].exchange, { url = bases().api .. "/token" }) }
      end
      local s, why = stack({ { entry[1], fopts } }, { send = recorder })
      if skipped(why) then return end
      local res, err = bare(s, "/denied", { method = "GET", headers = stated_headers() })
      assert.is_nil(err)
      assert.are.equal(403, res.status)
      assert.are.equal(1, #sent, entry[1] .. ": sent " .. #sent .. " times")
      assert.are.same(stated_headers(), sent[1].headers)
      assert.is_true(originmod.is_bare(sent[1]))
      assert.are.equal("omit", sent[1].credentials)
      assert.are.equal(0, tokens())
    end)
  end

  check("keeps the credential on a redirect to a server the point declares", function()
    local s = stack({})
    skipped(nil)
    local res, err = fetch(s, "/up", declaring(bases().declared))
    assert.is_nil(err)
    assert.are.equal(200, res.status)
    local landed = at("other")
    assert.are.equal(1, #landed)
    assert.are.equal(bases().declared, landed[1].origin)
    for name, value in pairs(api_headers()) do
      assert.are.equal(value, landed[1].headers[name], name)
    end
  end)

  for _, case in ipairs({
    { "another host than the declared server", "/up-other", "declared" },
    { "a point that declares none", "/up", {} },
    { "no point", "/up", nil },
  }) do
    check("drops the credential on a redirect to " .. case[1], function()
      local s = stack({})
      skipped(nil)
      local point = case[3] == "declared" and declaring(bases().declared) or case[3]
      local res, err = fetch(s, case[2], point)
      assert.is_nil(err)
      assert.are.equal(200, res.status)
      local landed = at("other")
      assert.are.equal(1, #landed)
      for _, name in ipairs({ "authorization", "x-api-key", "cookie" }) do
        assert.is_nil(landed[1].headers[name], case[2] .. ": " .. name)
      end
      assert.are.equal(OPT, landed[1].headers["x-opt"])
    end)
  end

  -- A declared server named by another host than the base's.
  for _, case in ipairs({ { "to the declared host", "/up-other", true }, { "to the base host", "/up", false } }) do
    check("judges a redirect by its host: " .. case[1], function()
      local s = stack({})
      skipped(nil)
      local res, err = fetch(s, case[2], declaring(bases().otherhost))
      assert.is_nil(err)
      assert.are.equal(200, res.status)
      local landed = at("other")
      assert.are.equal(1, #landed)
      for _, name in ipairs({ "authorization", "x-api-key", "cookie" }) do
        assert.are.equal(case[3], landed[1].headers[name] ~= nil, case[2] .. ": " .. name)
      end
    end)
  end

  check("signs no hop once the chain has left its first origin", function()
    local s, why = stack({ { "hmac" } })
    if skipped(why) then return end
    local res, err = fetch(s, "/up", declaring(bases().declared))
    assert.is_nil(err)
    assert.are.equal(200, res.status)
    assert.are.equal(1, signed_count(s))
    local api, other = at("api"), at("other")
    assert.is_true((api[1].headers["x-hmac"] or "") ~= "")
    assert.are.equal(api[1].headers["x-hmac"], other[1].headers["x-hmac"])
  end)

  teardown(function()
    if LISTENING ~= nil then
      pcall(knock, "/stop")
      for _ in LISTENING.child:lines() do end
      LISTENING.child:close()
      os.remove(LISTENING.script)
      LISTENING = nil
    end
    print("\norigin: ran " .. CASES .. " case(s)")
  end)
end)
