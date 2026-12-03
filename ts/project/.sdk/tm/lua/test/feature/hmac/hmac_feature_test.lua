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


-- The vendor's published example request, and the same request as a POST.
local APIKEY = "api_0c169931aa624727a6d7202ab1e9d320"
local SECRET = "6bf6b48e1794489598bbef89aab69948"
local NONCE = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67"
local NOW = 1664932648
local BASE = "https://api.payconex.net"
local PATH = "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1"
local GET_HEADER = 'Hmac id="' .. APIKEY .. '", nonce="' .. NONCE ..
  '", timestamp="1664932648", ' ..
  'response="9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a"'
local POSTED_BODY = '{"url":"https://example.test/hook","events":["payment.created"]}'
local POSTED_HEADER = 'Hmac id="' .. APIKEY .. '", nonce="' .. NONCE ..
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
      headers[string.lower(k)] = v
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
  return sdk.new({
    test = { active = not over.live },
    apikey = over.apikey == nil and APIKEY or over.apikey,
    secret = over.secret == nil and SECRET or over.secret,
    base = BASE,
    prefix = "",
    suffix = "",
    allow = { op = "direct,graphql" },
    auth = { scheme = scheme().name },
    system = system,
    feature = over.feature or { hmac = { active = true } },
  })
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

local function retry()
  return { active = true, minDelay = 1, maxDelay = 1, jitter = false }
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

  -- A body is a string here, so the one this signer cannot hash without
  -- buffering is a multipart one.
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
    local c = client({ apikey = "", secret = "" }, w)
    assert.is_true(direct(c, "GET").ok)
    assert.is_nil(w.header(1, header()))
    local signed, refused = counts(c)
    assert.are.equal(0, signed)
    assert.are.equal(0, refused)
  end)

  it("refuses a live client without the feature at construction", function()
    if skipped(no_scheme()) then return end
    local ok, err = pcall(client, { live = true, feature = {} }, make_wire())
    assert.is_false(ok)
    local msg = type(err) == "table" and tostring(err.msg) or tostring(err)
    assert.is_truthy(string.find(msg, "signs every request", 1, true), msg)
  end)

  it("lets nothing reach a diagnostic", function()
    if skipped(no_scheme()) then return end
    local canary = { "CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4" }
    local w = make_wire({ 200, 401, 200, 401 })
    local c = client({ apikey = canary[1], secret = canary[2] }, w)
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
