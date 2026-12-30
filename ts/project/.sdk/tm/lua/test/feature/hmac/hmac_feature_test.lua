-- ProjectName SDK hmac feature test
--
-- The lua port of tm/ts/test/feature/hmac/Hmac.test.ts. The client is in
-- test mode unless a case says otherwise, and its system.fetch records what
-- it is sent.
--
-- This file lives in the test feature/ container on purpose: `target add`
-- trims it, with the feature source, for a project whose model does not
-- select `hmac`.

local sdk = require("project-name-_sdk")
local vs = require("utility.struct.struct")
local json = require("dkjson")
local HmacFeature = require("feature.hmac_feature")
local crypto = require("feature.hmac.crypto")
local sign_digest = require("utility.sign_digest")
local base64 = require("utility.clean").base64
local runner = require("test.runner")
local ascii = require("utility.ascii")


-- The vendor's published example request, and the same request as a POST.
local ID = "api_0c169931aa624727a6d7202ab1e9d320"
local SECRET = "6bf6b48e1794489598bbef89aab69948"
local NONCE = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67"
local NOW = 1664932648
local BASE = "https://api.payconex.net"
local PATH = "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1"
local GET_HEADER = 'Hmac id="' .. ID .. '", nonce="' .. NONCE ..
  '", timestamp="1664932648", ' ..
  'response="9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a"'
local POSTED_BODY = '{"url":"https://example.test/hook","events":["payment.created"]}'
local POSTED_HEADER = 'Hmac id="' .. ID .. '", nonce="' .. NONCE ..
  '", timestamp="1664932648", ' ..
  'response="71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882"'

-- The vendor's format as the generator compiles it.
local VENDOR_FORMAT = {
  header = "authorization",
  value = { 'Hmac id="', "id", '", nonce="', "nonce", '", timestamp="',
    "timestamp", '", response="', "signature", '"' },
  sign = { "", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n",
    "bodyhash", "" },
  digest = "sha256", decode = "utf8", output = "hex",
  body = { digest = "sha256", output = "hex" },
  nonce = { bytes = 32, output = "hex" }, time = "unix", path = "path",
}

local CONFIG = require("config_shared")()

local function scheme()
  for _, s in ipairs(type(CONFIG.schemes) == "table" and CONFIG.schemes or {}) do
    if s.kind == "hmac" then
      return s
    end
  end
  return nil
end

local CASES = 0

-- Whether the project requires the credential of the set the scheme is sent alone in.
local function required()
  local s = scheme()
  for _, set in ipairs(type(CONFIG.sets) == "table" and CONFIG.sets or {}) do
    if s ~= nil and type(set.scheme) == "table" and #set.scheme == 1 and set.scheme[1].name == s.name then
      return type(set.credential) == "table" and #set.credential > 0
    end
  end
  return false
end

local function no_scheme()
  return scheme() == nil and "this SDK's API declares no hmac scheme" or nil
end

-- Equal as data: a table's keys in any order, a list's items in its own.
local function same(a, b)
  if type(a) == "table" and type(b) == "table" then
    for k, v in pairs(a) do
      if not same(v, b[k]) then return false end
    end
    for k, _ in pairs(b) do
      if a[k] == nil then return false end
    end
    return true
  end
  return a == b
end

local function no_vendor()
  return no_scheme() or
    (not same(VENDOR_FORMAT, scheme().hmac) and
      "this SDK's hmac scheme does not sign as the vendor example does" or nil)
end

local function without(name)
  return type(vs.getpath(CONFIG, "feature." .. name)) ~= "table" and
    ("this SDK was generated without the " .. name .. " feature") or nil
end

local function header()
  return scheme().hmac.header
end

-- A skipped case says why, so a run that skips everything cannot pass unseen.
local function skipped(why)
  if why == nil then
    CASES = CASES + 1
    return false
  end
  print("SKIP hmac: " .. why)
  return true
end


-- The recording transport.
local function make_wire(statuses)
  local w = { sent = {}, statuses = statuses or { 200 } }
  w.fetch = function(_url, fetchdef)
    local headers = {}
    for k, v in pairs(type(fetchdef.headers) == "table" and fetchdef.headers or {}) do
      headers[ascii.lower(k)] = v
    end
    w.sent[#w.sent + 1] = { headers = headers, body = fetchdef.body }
    local status = w.statuses[math.min(#w.sent, #w.statuses)]
    return {
      status = status,
      statusText = "OK",
      headers = { ["content-type"] = "application/json" },
      json = function() return { id = "i1" } end,
    }, nil
  end
  w.header = function(i, name)
    local call = w.sent[i]
    return call ~= nil and call.headers[name] or nil
  end
  return w
end

-- Test mode answers from the mock unless the test feature is switched off,
-- as these clients' own transport must answer.
local function unmocked(feature)
  if type(CONFIG.feature) ~= "table" or CONFIG.feature.test == nil then
    return feature
  end
  local out = {}
  if vs.islist(feature) then
    for i, f in ipairs(feature) do out[i] = f end
    out[#out + 1] = { name = "test", active = false }
    return out
  end
  out.test = { active = false }
  for k, v in pairs(feature) do out[k] = v end
  return out
end

-- A client of the hmac scheme whose transport records what it is sent and
-- answers with the statuses given.
local function client(over, w)
  over = over or {}
  local system = { fetch = w.fetch }
  local seam = over.seam
  if seam == nil then
    seam = { now = NOW, nonce = NONCE }
  end
  for k, v in pairs(seam) do system[k] = v end
  local opts = runner.credential(over.id == nil and ID or over.id,
    over.secret == nil and SECRET or over.secret, scheme())
  opts.test = { active = not over.live }
  opts.base = BASE
  opts.path = { prefix = "", suffix = "" }
  opts.auth = { scheme = scheme().name }
  opts.system = system
  opts.feature = unmocked(over.feature or { hmac = { active = true } })
  return sdk.new(runner.at_path(opts))
end

local function direct(c, method, body, headers)
  return c:direct({ method = method, path = PATH, body = body, headers = headers })
end

local function counts(c)
  local t = c._hmac or {}
  return t.signed or -1, t.refused or -1
end

local function errtext(res)
  local err = res.err
  return type(err) == "table" and tostring(err.msg) or tostring(err)
end

-- The client signing with the format given in place of its API's.
local function signing_as(c, format)
  for _, f in ipairs(c.features) do
    if f.name == "hmac" then
      f._format = format
    end
  end
  return c
end

local function with(base, over)
  local out = {}
  for k, v in pairs(base) do out[k] = v end
  for k, v in pairs(over) do out[k] = v end
  return out
end

-- The client marking each request a transfer, whose redirects the SDK
-- follows itself rather than its transport.
local function sending_as_transfer(c)
  local fetcher = c._utility.fetcher
  c._utility.fetcher = function(ctx, url, fetchdef)
    return fetcher(ctx, url, with(fetchdef, { transfer = { slot = "", direction = "read" } }))
  end
  return c
end

local function signed_parts(value)
  return string.match(value, 'nonce="([^"]*)", timestamp="([^"]*)", response="([^"]*)"')
end

-- What the signer signed for a request the server received, in the vendor's format.
local function verify(req, secret)
  local nonce, timestamp, response = signed_parts(req.headers.authorization)
  local data = req.method .. " " .. req.path .. "\n" .. nonce .. "\n" .. timestamp .. "\n\n" ..
    crypto.hex(crypto.sha256(req.body or ""))
  assert.are.equal(crypto.hex(HmacFeature.hmac(secret or SECRET, data)), response)
  return nonce
end

-- Local servers: as many as the listeners asked for (one unless told
-- otherwise), answering the requests given between them. A URL among the
-- redirects route returns for their base URLs answers 307 to its location
-- (by default /first to /second), anything else 200. Lua has no threads, so
-- the servers are a second interpreter, printing each request it reads as a
-- line of JSON. It reads the redirects when the first request arrives, by
-- which time the route has written them.
local SERVER = [[
  local socket = require("socket")
  local json = require("dkjson")
  local servers, bases, redirects = {}, {}, nil
  for i = 1, tonumber(arg[2]) do
    local server = assert(socket.bind("127.0.0.1", 0))
    server:settimeout(20)
    servers[i] = server
    bases[server] = "http://127.0.0.1:" .. select(2, server:getsockname())
    io.stdout:write(i > 1 and " " or "", bases[server])
  end
  io.stdout:write("\n")
  io.stdout:flush()
  for _ = 1, tonumber(arg[1]) do
    local ready = socket.select(servers, nil, 20)
    local server = ready and ready[1]
    local sock = server and server:accept()
    if not sock then break end
    sock:settimeout(20)
    local method, path = string.match(sock:receive("*l") or "", "^(%S+) (%S+)")
    local url = bases[server] .. path
    local headers = {}
    while true do
      local line = sock:receive("*l")
      if line == nil or line == "" then break end
      local name, value = string.match(line, "^([^:]+):%s*(.-)%s*$")
      if name then headers[string.lower(name)] = value end
    end
    local length = tonumber(headers["content-length"] or "0")
    local body = length > 0 and sock:receive(length) or ""
    io.stdout:write(json.encode({ method = method, path = path, url = url, headers = headers,
      body = body }), "\n")
    io.stdout:flush()
    if redirects == nil then
      local f = assert(io.open(ROUTES))
      redirects = json.decode(f:read("*a"))
      f:close()
    end
    local reply = '{"id":"i1"}'
    sock:send(redirects[url] ~= nil and
      ("HTTP/1.1 307 X\r\nLocation: " .. redirects[url] ..
        "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") or
      ("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " .. #reply ..
        "\r\nConnection: close\r\n\r\n" .. reply))
    sock:close()
  end
]]

-- Runs the servers for the requests given; run is handed their base URLs.
-- Each request the servers read is returned, in the order they read them.
local function serving(requests, run, listeners, route)
  local first = 0
  while arg and arg[first - 1] ~= nil do first = first - 1 end
  local lua = arg and first < 0 and arg[first] or "lua"
  local script, routes = os.tmpname(), os.tmpname()
  local f = assert(io.open(script, "w"))
  f:write(string.format("package.path = %q\npackage.cpath = %q\nlocal ROUTES = %q\n",
    package.path, package.cpath, routes), SERVER)
  f:close()
  local child = assert(io.popen(string.format("%q %q %d %d", lua, script, requests, listeners or 1)))
  local bases = {}
  for base in string.gmatch(assert(child:read("*l")), "%S+") do
    bases[#bases + 1] = base
  end
  local ok, err = pcall(function()
    route = route or function(base) return { [base .. "/first"] = "/second" } end
    local r = assert(io.open(routes, "w"))
    r:write(json.encode(route((table.unpack or unpack)(bases))))
    r:close()
    run((table.unpack or unpack)(bases))
  end)
  local seen = {}
  for line in child:lines() do
    seen[#seen + 1] = json.decode(line)
  end
  child:close()
  os.remove(script)
  os.remove(routes)
  assert(ok, err)
  return seen
end

-- Without luasocket there is no server, so the tests that serve are pending.
local has_socket = pcall(require, "socket.http")

local function live_client(base)
  local opts = runner.credential(ID, SECRET, scheme())
  opts.test = { active = false }
  opts.base = base
  opts.path = { prefix = "", suffix = "" }
  opts.auth = { scheme = scheme().name }
  opts.feature = { hmac = { active = true } }
  return sdk.new(runner.at_path(opts))
end

local function retry()
  return { active = true, delay = { min = 1, max = 1 }, jitter = false }
end

local function named(name, opts)
  opts.name = name
  return opts
end


describe("hmac", function()

  it("signs a GET as the vendor's example does", function()
    if skipped(no_vendor()) then return end
    local w = make_wire()
    local c = client({}, w)
    assert.is_true(direct(c, "GET").ok)
    assert.are.equal(GET_HEADER, w.header(1, "authorization"))
    local signed, refused = counts(c)
    assert.are.equal(1, signed)
    assert.are.equal(0, refused)
  end)

  it("hashes the body it sends", function()
    if skipped(no_vendor()) then return end
    local w = make_wire()
    local c = client({}, w)
    assert.is_true(direct(c, "POST", POSTED_BODY).ok)
    assert.are.equal(POSTED_BODY, w.sent[1].body)
    assert.are.equal(POSTED_HEADER, w.header(1, "authorization"))

    for _, body in ipairs({ 42, 2.5, true, false }) do
      local w = make_wire()
      assert.is_true(direct(client({}, w), "POST", body).ok)
      assert.are.equal(tostring(body), w.sent[1].body)
      verify({ method = "POST", path = PATH, headers = w.sent[1].headers, body = w.sent[1].body })
    end
  end)

  -- luasocket adds no Content-Type of its own, so an untyped body is signed,
  -- and sent, with none.
  ;(has_socket and it or pending)("signs an untyped body with the type it is sent with", function()
    if skipped(no_scheme()) then return end
    local seen = serving(1, function(base)
      local c = signing_as(live_client(base), with(VENDOR_FORMAT, {
        sign = { "", "method", " ", "path", "\n", "contenttype", "\n", "nonce", "\n", "timestamp", "" } }))
      -- The request reaches the signer untyped, whatever this SDK's default headers say.
      local signing = c._utility.fetcher
      c._utility.fetcher = function(ctx, url, fetchdef)
        local headers = {}
        for k, v in pairs(fetchdef.headers or {}) do
          if ascii.lower(k) ~= "content-type" then headers[k] = v end
        end
        return signing(ctx, url, with(fetchdef, { headers = headers }))
      end
      local res = c:direct({ method = "POST", path = "/typed", body = POSTED_BODY })
      assert.is_true(res.ok, errtext(res))
    end)
    assert.are.equal(1, #seen)
    local ctype = seen[1].headers["content-type"] or ""
    assert.are.equal("", ctype)
    local nonce, timestamp, response = signed_parts(seen[1].headers.authorization)
    assert.are.equal(crypto.hex(HmacFeature.hmac(SECRET,
      "POST /typed\n" .. ctype .. "\n" .. nonce .. "\n" .. timestamp)), response)
  end)

  it("computes RFC 4231 case 2", function()
    skipped(nil)
    assert.are.equal("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
      crypto.hex(HmacFeature.hmac("Jefe", "what do ya want for nothing?")))
  end)

  -- SHA-512 is not carried: the client refuses a scheme that needs it instead.
  it("names a digest it does not carry", function()
    skipped(nil)
    local s = { name = "hmac", hmac = { digest = "sha256", body = { digest = "sha512" } } }
    assert.are.equal("sha512", sign_digest.uncarried(s))
    local why = sign_digest.refusal("SDK", "hmac", "sha512")
    assert.is_truthy(string.find(why, "'hmac' signs with sha512", 1, true))
    s.hmac.body.digest = "sha256"
    assert.is_nil(sign_digest.uncarried(s))
  end)

  it("signs a hex key as the bytes it spells", function()
    if skipped(no_scheme()) then return end
    local headers = {}
    for _, case in ipairs({ { "Jefe", "utf8" }, { "4a656665", "hex" } }) do
      local w = make_wire()
      local c = signing_as(client({ secret = case[1] }, w), with(VENDOR_FORMAT, { decode = case[2] }))
      local res = direct(c, "GET")
      assert.is_true(res.ok, errtext(res))
      local signed, refused = counts(c)
      assert.are.equal(1, signed, case[2])
      assert.are.equal(0, refused, case[2])
      verify({ method = "GET", path = PATH, headers = w.sent[1].headers, body = w.sent[1].body }, "Jefe")
      headers[#headers + 1] = w.header(1, "authorization")
    end
    assert.are.equal(headers[1], headers[2])
  end)

  it("signs each retry afresh, whatever the order", function()
    if skipped(no_scheme() or without("retry")) then return end
    local orders = {
      { named("hmac", { active = true }), named("retry", retry()) },
      { named("retry", retry()), named("hmac", { active = true }) },
      { hmac = { active = true }, retry = retry() },
    }
    for _, feature in ipairs(orders) do
      local w = make_wire({ 503, 200 })
      local c = client({ feature = feature, seam = { now = NOW } }, w)
      assert.is_true(direct(c, "GET").ok)
      assert.are.equal(2, #w.sent)
      assert.are_not.equal(w.header(1, header()), w.header(2, header()))
      local signed = counts(c)
      assert.are.equal(2, signed)
    end
  end)

  ;(has_socket and it or pending)("signs a redirect on the same origin afresh for its own path", function()
    if skipped(no_scheme()) then return end
    local c
    local seen = serving(2, function(base)
      c = signing_as(live_client(base), VENDOR_FORMAT)
      local res = c:direct({ method = "GET", path = "/first" })
      assert.is_true(res.ok, errtext(res))
    end)
    assert.are.equal(2, #seen)
    assert.are.equal("/first", seen[1].path)
    assert.are.equal("/second", seen[2].path)
    assert.are_not.equal(verify(seen[1]), verify(seen[2]))
    local signed, refused = counts(c)
    assert.are.equal(2, signed)
    assert.are.equal(0, refused)
  end)

  ;(has_socket and it or pending)("never signs a redirect chain again once it has left its first origin", function()
    if skipped(no_scheme()) then return end
    local route = function(home, away)
      return { [home .. "/first"] = away .. "/second", [away .. "/second"] = "/third",
        [away .. "/third"] = home .. "/fourth" }
    end
    for _, transfer in ipairs({ false, true }) do
      local c, home, away
      local seen = serving(4, function(h, a)
        home, away = h, a
        c = signing_as(live_client(home), VENDOR_FORMAT)
        if transfer then sending_as_transfer(c) end
        local res = c:direct({ method = "GET", path = "/first" })
        assert.is_true(res.ok, errtext(res))
      end, 2, route)
      local urls = {}
      for i, req in ipairs(seen) do urls[i] = req.url end
      assert.are.same({ home .. "/first", away .. "/second", away .. "/third", home .. "/fourth" }, urls)
      verify(seen[1])
      for i = 2, #seen do
        assert.is_nil(seen[i].headers[VENDOR_FORMAT.header], "signed: " .. seen[i].url)
      end
      local signed, refused = counts(c)
      assert.are.equal(1, signed)
      assert.are.equal(0, refused)
    end
  end)

  it("never signs a response the cache answers", function()
    if skipped(no_scheme() or without("cache")) then return end
    local w = make_wire()
    local c = client({ feature = { cache = { active = true, ttl = 10000 },
      hmac = { active = true } } }, w)
    direct(c, "GET")
    direct(c, "GET")
    assert.are.equal(1, #w.sent)
    local signed = counts(c)
    assert.are.equal(1, signed)
  end)

  -- A body the transport reads while sending is refused as a multipart one is.
  it("refuses a multipart body it would have to hash", function()
    if skipped(no_scheme()) then return end
    local h = scheme().hmac
    local parts = json.encode(h.sign) .. json.encode(h.value)
    if not string.find(parts, '"bodyhash"', 1, true) then
      print("SKIP hmac: this SDK's hmac scheme does not hash the body")
      return
    end
    local w = make_wire()
    local c = client({}, w)
    local res = direct(c, "POST", "--x--", { ["content-type"] = "multipart/form-data; boundary=x" })
    assert.is_false(res.ok)
    assert.is_truthy(string.find(errtext(res), "a multipart body", 1, true))
    assert.are.equal(0, #w.sent)
    local signed, refused = counts(c)
    assert.are.equal(0, signed)
    assert.are.equal(1, refused)

    local binary = require("utility.binary")
    local plan = binary.plan({ binary.binary.bytes("\1\2\3") })
    local sw = make_wire()
    local sc = client({}, sw)
    local streamed = direct(sc, "POST", plan)
    assert.is_false(streamed.ok)
    assert.is_truthy(string.find(errtext(streamed), "a stream body", 1, true))
    assert.are.equal(0, #sw.sent)
    signed, refused = counts(sc)
    assert.are.equal(0, signed)
    assert.are.equal(1, refused)
  end)

  it("reads the clock and nonce seams in test mode only", function()
    if skipped(no_scheme()) then return end
    local w1, w2, w3 = make_wire(), make_wire(), make_wire()
    direct(client({}, w1), "GET")
    direct(client({}, w2), "GET")
    assert.are.equal(w1.header(1, header()), w2.header(1, header()))
    direct(client({ live = true }, w3), "GET")
    local live = w3.header(1, header())
    assert.is_not_nil(live)
    assert.are_not.equal(w1.header(1, header()), live)
    assert.is_nil(string.find(live, NONCE, 1, true))
  end)

  it("sends a test client's request unsigned without a credential", function()
    if skipped(no_scheme()) then return end
    local w = make_wire()
    local c = client({ id = "", secret = "" }, w)
    assert.is_true(direct(c, "GET").ok)
    assert.is_nil(w.header(1, header()))
    local signed, refused = counts(c)
    assert.are.equal(0, signed)
    assert.are.equal(0, refused)
  end)

  -- Switched off by name: an empty table keeps a model default that turns it on.
  -- Where the project requires the credential the client is refused; else it
  -- sends the request unsigned, and the refusal names the feature.
  it("a live client of the scheme without the feature is refused only where its credential is required", function()
    if skipped(no_scheme()) then return end
    local w = make_wire({ 401 })
    if required() then
      local ok, err = pcall(client, { live = true, feature = { hmac = { active = false } } }, w)
      assert.is_false(ok)
      local msg = type(err) == "table" and tostring(err.msg) or tostring(err)
      assert.is_truthy(string.find(msg, "signs every request", 1, true), msg)
      return
    end
    local c = client({ live = true, feature = { hmac = { active = false } } }, w)
    local utility = c:get_utility()
    local point = { parts = {}, args = { params = {} }, params = {}, alias = {}, transform = {} }
    local ctx = utility.make_context({ opname = "list", point = point }, c:get_root_ctx())
    for _, step in ipairs({ utility.make_spec, utility.make_request, utility.make_response }) do
      local _, err = step(ctx)
      if err ~= nil then error(err) end
    end
    assert.are.equal(1, #w.sent)
    assert.is_nil(w.header(1, header()))
    assert.are.equal(401, ctx.result.status)
    local err = ctx.result.err
    local msg = type(err) == "table" and tostring(err.msg) or tostring(err)
    assert.is_truthy(string.find(msg, ": the hmac feature is not active$"), msg)
    print("hmac: a client without the feature constructed and its 401 named the feature")
  end)

  it("lets nothing reach a diagnostic", function()
    if skipped(no_scheme()) then return end
    local canary = { "CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4" }
    local w = make_wire({ 200, 401, 200, 401 })
    local c = client({ id = canary[1], secret = canary[2] }, w)
    local results = {}
    for _, body in ipairs({ "", POSTED_BODY, "", POSTED_BODY }) do
      results[#results + 1] = direct(c, body == "" and "GET" or "POST", body ~= "" and body or nil)
    end
    assert.are.equal(4, #w.sent)
    local swept = json.encode(results, { exception = function() return "null" end })
    for _, value in ipairs(canary) do
      assert.is_nil(string.find(swept, value, 1, true), value)
      assert.is_nil(string.find(swept, base64(value), 1, true), base64(value))
    end
    for i = 1, #w.sent do
      local sig = w.header(i, header())
      assert.is_not_nil(sig, "every call signed")
      assert.is_nil(string.find(swept, sig, 1, true), "a signature was emitted")
    end
  end)

  teardown(function()
    print("\nhmac: ran " .. CASES .. " case(s)")
  end)
end)
