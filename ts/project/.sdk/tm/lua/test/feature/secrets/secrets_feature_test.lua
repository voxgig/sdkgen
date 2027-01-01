-- ProjectName SDK secrets feature test
--
-- Behavioural tests for the secrets feature (vendored @voxgig/sekreto) -
-- the lua port of tm/go/test/feature/secrets/secrets_feature_test.go.
--
-- The contract under test: the credential OPTION keeps its exact old meaning
-- and always wins, because the feature places it FIRST in the provider
-- chain (a store named `options`) - explicit-beats-lookup falls
-- out of sekreto's first-hit rule rather than from special-case logic.
-- With the feature inactive nothing changes at all. With it active and the
-- option unset, the chain (a memory store, a custom provider, a vault)
-- supplies the credential instead.
--
-- This file lives in the test `feature/` container on purpose: `target
-- add` trims it, along with the feature source and the vendored library,
-- for a project whose model does not select `secrets`.
--
-- HOW EVERY CASE IS BUILT, and why:
--
--   * a LIVE client (`sdk.new`), so `system.fetch` really is the transport
--     and the credential is asserted ON THE WIRE - an options-level
--     assertion passes for a port that never consults the value;
--   * the feature handed in through `extend` unless the generated config
--     already installed it, so the suite holds in any generated tree;
--   * a refusal asserted on sekreto's OWN message, never on "some error";
--   * and a CONTROL leg beside every refusal: the same construction with a
--     working provider must reach the same transport EXACTLY ONCE, so a
--     zero on the refused side means REFUSED rather than UNWIRED.
--
-- Lua cannot set an environment variable, so the chain's stores are
-- `memory`, `file` and custom providers rather than `env`. Auth is switched
-- off as in every port, with `auth = { active = false }`.

local sdk = require("project-name-_sdk")
local SecretsFeature = require("feature.secrets_feature")
local sekreto = require("feature.secrets.sekreto")
local base64 = require("utility.clean").base64
local vs = require("utility.struct.struct")
local runner = require("test.runner")
local ascii = require("utility.ascii")


-- Options at this SDK's paths. Where the API's scheme signs, each client is
-- pinned to one placing a key.
local function keyed(opts)
  local placed = runner.at_path(opts or {})
  return runner.keyed(placed) or placed
end

local KEYLESS = runner.keyed({}) == nil


-- The scheme these clients use, and the option it reads its credential from.
local SCHEME = (not KEYLESS) and runner.scheme_of(keyed({})) or nil
local CREDID = runner.slot_ids(SCHEME)[1] or "apikey"
local CREDKEY = ascii.upper((string.gsub(CREDID, "%.", "_")))

-- The credential at its option, for the scheme these clients use.
local function cred(value, second)
  return runner.credential(value, second, SCHEME)
end

local function cred_option(client)
  return runner.walk(client:options(), runner.path_of(CREDID))
end

-- A shallow merge of option tables, the later winning.
local function spread(...)
  local out = {}
  for _, t in ipairs({ ... }) do
    for k, v in pairs(t or {}) do out[k] = v end
  end
  return out
end


-- Options with the feature off, whatever the project's model says.
local function inactive(opts)
  return spread(opts or {}, { feature = { secrets = { active = false } } })
end


-- Where the credential travels, as the scheme places it, and under the
-- DEFAULT client's auth.name, a header's lower-cased. Read from a default
-- client because a test's auth switched off leaves no name to read.
local CREDIN = (function()
  local where = type(SCHEME) == "table" and type(SCHEME.auth) == "table" and SCHEME.auth["in"] or nil
  return type(where) == "string" and where ~= "" and where or "header"
end)()

local CREDNAME = (function()
  local auth = runner.at_home(sdk.test(nil, keyed()):options()).auth
  local name = type(auth) == "table" and auth.name or nil
  if type(name) ~= "string" or name == "" then
    return "authorization"
  end
  return CREDIN == "header" and ascii.lower(name) or name
end)()


local function unescape(text)
  return (string.gsub(text, "%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end


-- The credential a request carries where the scheme places it. A repeat
-- reads as each copy, joined, so a request still holding the refused one fails.
local function placed(url, headers)
  headers = type(headers) == "table" and headers or {}
  local found = {}
  if CREDIN == "query" then
    local at = type(url) == "string" and string.find(url, "?", 1, true) or nil
    for pair in string.gmatch(at ~= nil and string.sub(url, at + 1) .. "&" or "", "([^&]*)&") do
      local key, val = string.match(pair, "^([^=]*)=?(.*)$")
      if unescape(key) == CREDNAME then found[#found + 1] = unescape(val) end
    end
  elseif CREDIN == "cookie" then
    for piece in string.gmatch(tostring(headers.cookie or "") .. ";", "([^;]*);") do
      local key, val = string.match(string.match(piece, "^%s*(.-)%s*$"), "^([^=]*)=?(.*)$")
      if key == CREDNAME then found[#found + 1] = val end
    end
  elseif headers[CREDNAME] ~= nil then
    found[#found + 1] = headers[CREDNAME]
  end
  return #found > 0 and table.concat(found, ", ") or nil
end


local function credential_of(fetchdef)
  return placed(fetchdef.url, fetchdef.headers)
end


-- The form prepare_auth writes, from the DEFAULT client's auth: under Basic
-- the token is the key half of the encoded pair, and a prefix is
-- space-joined. The query and the cookie take the key as it is.
local CREDFORM = (function()
  local auth = CREDIN == "header"
    and runner.at_home(sdk.test(nil, keyed()):options()).auth or nil
  auth = type(auth) == "table" and auth or {}
  local prefix = type(auth.prefix) == "string" and auth.prefix or ""
  return { prefix = prefix, basic = type(SCHEME) == "table" and SCHEME.kind == "basic" }
end)()


-- ---------------------------------------------------------------------
-- The recording transport: system.fetch for a LIVE client, scripting one
-- status per API call (the last repeating) and a token endpoint for the
-- exchange tests.

local function make_wire(script)
  script = script or {}
  local w = {
    calls = {},
    apistatus = script.apistatus or { 200 },
    tokens = script.tokens or { "ACCESS01", "ACCESS02", "ACCESS03" },
    tokenpath = script.path or "auth/token",
    respfield = script.respfield or "access_token",
    tokenfail = script.tokenfail,
    expires = script.expires,
    issued = 0,
    apicalls = 0,
  }

  local function is_token(url)
    local suffix = "/" .. w.tokenpath
    return url:sub(-#suffix) == suffix
  end

  w.fetch = function(url, fetchdef)
    local headers = type(fetchdef) == "table" and fetchdef.headers or {}
    local auth = placed(url, headers)
    local values, lowered, spelled = {}, {}, {}
    for k, v in pairs(headers) do
      values[#values + 1] = tostring(v)
      lowered[ascii.lower(tostring(k))] = v
      spelled[tostring(k)] = tostring(v)
    end
    w.calls[#w.calls + 1] = {
      url = url, auth = auth, has = auth ~= nil, values = table.concat(values, "\n"), headers = lowered,
      spelled = spelled,
      body = fetchdef.body, method = fetchdef.method, redirect = fetchdef.redirect,
      ctype = headers["content-type"], authz = headers["authorization"],
    }

    if is_token(url) then
      local token = w.tokens[math.min(w.issued + 1, #w.tokens)]
      w.issued = w.issued + 1
      if w.tokenfail ~= nil and w.issued >= w.tokenfail then
        return { status = 500, statusText = "ERR", headers = {}, json = function() return {} end }, nil
      end
      local payload = { [w.respfield] = token, expires_in = w.expires }
      return {
        status = 200, statusText = "OK", headers = {},
        json = function() return payload end,
      }, nil
    end

    local status = w.apistatus[math.min(w.apicalls + 1, #w.apistatus)]
    w.apicalls = w.apicalls + 1
    local payload = { ok = status < 400 }
    return {
      status = status, statusText = "X", headers = {},
      json = function() return payload end,
    }, nil
  end

  -- The recorded calls that did NOT go to the token endpoint.
  function w.api()
    local out = {}
    for _, c in ipairs(w.calls) do
      if not is_token(c.url) then out[#out + 1] = c end
    end
    return out
  end

  function w.token()
    local out = {}
    for _, c in ipairs(w.calls) do
      if is_token(c.url) then out[#out + 1] = c end
    end
    return out
  end

  return w
end


-- ---------------------------------------------------------------------
-- Support.

-- The value prepare_auth writes for a token.
local function credential(token, secret)
  local value = token
  if CREDFORM.basic then
    value = base64(token .. ":" .. (secret or ""))
  end
  if CREDFORM.prefix == "" then
    return value
  end
  return CREDFORM.prefix .. " " .. value
end


local function assert_credential(header, token, secret)
  assert.are.equal(credential(token, secret), header,
    "expected the " .. CREDIN .. " " .. CREDNAME .. " to carry " .. token)
end


-- A header name in lower case, and with its first letter upper case.
local function spellings(name)
  local lower = ascii.lower(name)
  return { lower, ascii.upper(lower:sub(1, 1)) .. lower:sub(2) }
end

-- The values a request carries under a header name, however it is spelled.
local function values_of(call, name)
  local out = {}
  for k, v in pairs(call.spelled) do
    if ascii.lower(k) == ascii.lower(name) then out[#out + 1] = v end
  end
  return out
end

-- Where a scheme sends its credential, and under what name.
local function place_of(scheme)
  local auth = type(scheme.auth) == "table" and scheme.auth or {}
  return auth["in"] or "header", auth.name or "Authorization"
end

-- The options that set a value under a scheme's name for every call: a header
-- or a cookie, in each spelling of the header, or a parameter's default.
local function ways(scheme, value)
  local where, name = place_of(scheme)
  if where == "query" then return { { params = { [name] = value } } } end
  if where == "cookie" then name, value = "cookie", "theme=dark; " .. name .. "=" .. value end
  local out = {}
  for i, own in ipairs(spellings(name)) do out[i] = { headers = { [own] = value } } end
  return out
end

local function shown(val)
  return vs.jsonify(val, { indent = 0 })
end

-- Whether a value that went out as a credential is one the cleaned copies mask.
local function registered(client, value)
  local cleaned = shown(client:get_utility().clean(client:get_root_ctx(), { probe = value }))
  return string.find(cleaned, value, 1, true) == nil
end

-- An operation that declares the scheme's name as an argument, which its match
-- gives or not, through the steps it takes to its response.
local function operate(client, scheme, match)
  local where, name = place_of(scheme)
  local utility = client:get_utility()
  local ctx = utility.make_context({
    opname = "load",
    point = { parts = { "thing" }, params = {}, alias = {}, transform = {},
      args = { params = {}, [where] = { { name = name, orig = name, kind = where } } } },
    reqmatch = match or {},
  }, client:get_root_ctx())
  for _, step in ipairs({ utility.make_spec, utility.make_request }) do
    local _, err = step(ctx)
    assert.is_nil(err)
  end
end


local function secrets_feature_of(client)
  for _, f in ipairs(client.features) do
    if f.name == "secrets" then return f end
  end
  return nil
end


-- A live provider, as a caller would hand one in: a table with a callable
-- `lookup` (sekreto's duck-typed shape) and a `describe`.
local function custom_provider(lookup, label)
  return {
    lookup = lookup,
    describe = function() return label or "custom" end,
  }
end

-- Each answers for the credential's record alone, as a set asks the chain
-- for every record it sends.
local function working_provider(value)
  return custom_provider(function(name) return CREDID == name and value or nil end, "working")
end

local function broken_provider(message)
  return custom_provider(function(_name)
    error(sekreto.SekretoError(message), 0)
  end, "broken")
end


-- A LIVE client carrying the secrets feature via the `extend` seam, wired
-- to the recording transport. The feature is adopted via `extend` ONLY
-- when the generated config did not already install it - when this SDK
-- was generated with `secrets` model-active, the ordinary factory path
-- builds the instance, and adding a second via extend would DOUBLE the
-- feature: two transport wraps, two resolutions, and a token refresh the
-- assertions cannot account for.
local function secrets_client(w, sdkopts)
  local function build(extend)
    local opts = {
      base = "http://secrets.test/api",
      system = w and { fetch = w.fetch } or nil,
    }
    for k, v in pairs(sdkopts or {}) do opts[k] = v end
    if extend then
      opts.extend = { SecretsFeature.new() }
    end
    return runner.extended_client(keyed(opts))
  end

  local client = build(false)
  if secrets_feature_of(client) == nil then
    client = build(true)
  end
  return client
end


-- Feature options with a chain: the given providers, or a memory store
-- holding `value` under the default secret name.
local function chain(providers, extra)
  local fopts = { active = true, providers = providers }
  for k, v in pairs(extra or {}) do fopts[k] = v end
  return { secrets = fopts }
end

local function memory(value, name)
  return { kind = "memory", name = name, values = { [CREDKEY] = value } }
end


-- A test that calls an entity's operations, which an SDK with none to call
-- leaves out by its name.
local calling = 0 < #runner.askable() and it or function(name)
  pending(name .. ": " .. runner.UNCALLED)
end


-- Perform real entity operations - which is what runs the request
-- pipeline - until `stop` reports the observable state a test is waiting
-- for. The calls are read off the SDK's config: this file is a TEMPLATE and
-- no project's entity names are known here. Each op's own outcome is
-- irrelevant (no seeded data, a scripted response); an op may fail BEFORE
-- the transport, which is why several may need driving. Returns the last
-- (res, err).
local function drive_entity_op_until(client, what, stop)
  for _, call in ipairs(runner.calls(client)) do
    local res, err = call()
    if stop(res, err) then return res, err end
  end
  error("no entity operation " .. what .. " - nothing to assert on", 0)
end

-- Drive ops until one request reached the recorder.
local function drive_entity_op(client, w)
  local before = #w.api()
  return drive_entity_op_until(client, "reached the transport",
    function() return before < #w.api() end)
end

-- Drive ops until the chain was consulted, and hand back the op's error.
local function drive_refusal(client, asked)
  local _, err = drive_entity_op_until(client, "consulted the chain", asked)
  return err
end


-- ---------------------------------------------------------------------
-- Sets of schemes.

-- The sets of schemes this SDK chooses between.
local SETS = {}
for _, set in ipairs(type(require("config_shared")().sets) == "table" and require("config_shared")().sets or {}) do
  if type(set) == "table" and type(set.scheme) == "table" then SETS[#SETS + 1] = set end
end

-- What a request carries under one scheme of a set, where that scheme places it.
local function carried(call, scheme)
  local where, name = place_of(scheme)
  local found = where == "header" and values_of(call, name) or {}
  if where == "query" then
    local at = type(call.url) == "string" and string.find(call.url, "?", 1, true) or nil
    for pair in string.gmatch(at ~= nil and string.sub(call.url, at + 1) .. "&" or "", "([^&]*)&") do
      local key, val = string.match(pair, "^([^=]*)=?(.*)$")
      if unescape(key) == name then found[#found + 1] = unescape(val) end
    end
  elseif where == "cookie" then
    for piece in string.gmatch(table.concat(values_of(call, "cookie"), ", ") .. ";", "([^;]*);") do
      local key, val = string.match(string.match(piece, "^%s*(.-)%s*$"), "^([^=]*)=?(.*)$")
      if key == name then found[#found + 1] = val end
    end
  end
  return #found > 0 and table.concat(found, ", ") or nil
end

local function formed(scheme, value)
  local auth = type(scheme.auth) == "table" and scheme.auth or {}
  local where = type(auth["in"]) == "string" and auth["in"] or "header"
  local prefix = where == "header" and type(auth.prefix) == "string" and auth.prefix or ""
  return prefix == "" and value or prefix .. " " .. value
end

-- A memory store holding each value under its record's id.
local function store(values)
  local envkey = require("feature.secrets.sekreto.name").envkey
  local held = {}
  for id, value in pairs(values) do held[envkey(id)] = value end
  return { kind = "memory", values = held }
end

-- Options holding each value at its record's option.
local function holding(entries)
  local opts = {}
  for _, entry in ipairs(entries) do runner.place(opts, runner.path_of(entry[1]), entry[2]) end
  return opts
end

-- The path of an exchange's url, which the wire answers as the token endpoint.
local function token_path(exchange)
  if type(exchange) ~= "table" or type(exchange.url) ~= "string" then return "auth/token" end
  return string.match(exchange.url, "^%a[%w+.-]*://[^/?#]*/*([^?#]*)") or ""
end

-- The kinds of scheme that send a key as given, and those that refresh a token.
local RAWKINDS = { apikey = true, bearer = true }
local REFRESHING = { client = true, refresh = true }

-- A set of several schemes that each send a key as given.
local function raw(set)
  if #set.scheme < 2 then return false end
  for _, scheme in ipairs(set.scheme) do
    if not RAWKINDS[scheme.kind] then return false end
  end
  return true
end

local function distinct(set)
  local envkey = require("feature.secrets.sekreto.name").envkey
  local ids, keys, count = runner.set_ids(set), {}, 0
  for _, id in ipairs(ids) do
    if keys[envkey(id)] == nil then count = count + 1 end
    keys[envkey(id)] = true
  end
  return count == #ids
end

-- A field of a form-encoded body.
local function form_field(body, name)
  local function decode(text) return unescape((string.gsub(text, "%+", " "))) end
  for pair in string.gmatch(tostring(body or "") .. "&", "([^&]*)&") do
    local key, val = string.match(pair, "^([^=]*)=?(.*)$")
    if decode(key) == name then return decode(val) end
  end
  return nil
end

-- The first set of one scheme of this kind that passes the test.
local function lone(kind, test)
  for _, set in ipairs(SETS) do
    local scheme = set.scheme[1]
    if #set.scheme == 1 and type(scheme) == "table" and scheme.kind == kind and (test == nil or test(scheme)) then
      return set
    end
  end
  return nil
end

-- A live client of a set, never pinned to another scheme, with the secrets
-- feature's options as given.
local function set_client(w, set, sopts, extra)
  local function build(extend)
    local opts = { base = "http://secrets.test/api", system = { fetch = w.fetch } }
    for k, v in pairs(extra or {}) do opts[k] = v end
    opts.auth = { scheme = set.name }
    local fopts = { active = true }
    for k, v in pairs(sopts or {}) do fopts[k] = v end
    opts.feature = { secrets = fopts }
    if extend then opts.extend = { SecretsFeature.new() } end
    return runner.extended_client(opts)
  end
  local client = build(false)
  if secrets_feature_of(client) == nil then client = build(true) end
  return client
end


-- ---------------------------------------------------------------------

describe("secrets", function()

  -- Read from the config, never from a probe: an SDK whose config declares no
  -- auth places no credential, and these tests assert on the one it places.
  if nil == runner.at_home(require("config_shared")().options or {}).auth then
    pending("this SDK's config declares no auth, so it places no credential")
    return
  end
  if nil == runner.keyed() then
    pending(runner.UNKEYED)
    return
  end

  -- The feature-inactive baseline: bit-identical behaviour.
  describe("inactive", function()

    it("the credential option behaves exactly as before", function()
      local client = sdk.test(nil, keyed(inactive(cred("OPTKEY01"))))
      local fetchdef, err = client:prepare({ path = "/" })
      assert.is_nil(err)
      assert_credential(credential_of(fetchdef), "OPTKEY01")
      assert.is_nil(secrets_feature_of(client),
        "the feature is switched off: it must not be installed")
    end)

    it("no credential option means no credential header", function()
      local client = sdk.test(nil, keyed(inactive()))
      local fetchdef, err = client:prepare({ path = "/" })
      assert.is_nil(err)
      assert.is_nil(credential_of(fetchdef))
    end)

    it("an inactive feature wraps nothing and resolves nothing", function()
      local w = make_wire()
      local client = runner.extended_client({
        auth = { active = false },
        base = "http://secrets.test/api",
        system = { fetch = w.fetch },
        feature = { secrets = { active = false, providers = { memory("CHAIN00") } } },
        extend = { SecretsFeature.new() },
      })
      client:direct({ path = "/probe" })
      assert.are.equal(1, #w.api())
      assert.is_false(w.api()[1].has, "an inactive feature must not resolve a credential")
    end)
  end)


  -- Active: the provider chain, driven through real entity operations.
  describe("chain", function()

    calling("the credential option still wins over the chain", function()
      local w = make_wire()
      local client = secrets_client(w, spread(cred("OPTKEY01"), {
        feature = chain({ memory("CHAIN01") }),
      }))

      drive_entity_op(client, w)
      assert_credential(w.api()[1].auth, "OPTKEY01")

      -- The explicit option is a real store, not a special case: a
      -- directed read names it like any other.
      local sf = secrets_feature_of(client)
      assert.is_not_nil(sf, "the extend seam did not install the feature")
      assert.are.equal("OPTKEY01", sf:sekreto():getfrom("options", CREDID))
    end)

    calling("an omitted credential defers to the chain at the transport seam", function()
      local w = make_wire()
      local client = secrets_client(w, { feature = chain({ memory("CHAIN02") }) })

      -- Before any op, nothing has been resolved.
      assert.is_nil(secrets_feature_of(client):credential())

      drive_entity_op(client, w)

      -- Resolution happens AT THE TRANSPORT - the one seam every wire
      -- path crosses - so the credential is on the wire, not merely
      -- resolved. The feature holds it; the options map is never written.
      assert_credential(w.api()[1].auth, "CHAIN02")
      assert.are.equal("CHAIN02", secrets_feature_of(client):credential())
      local given = cred_option(client)
      assert.is_true(given == nil or given == "",
        "the options map must stay unwritten: " .. tostring(given))
    end)

    calling("a resolved key is placed as prepare_auth places it, the secret kept", function()
      local w = make_wire()
      local client = secrets_client(w, spread(cred(nil, "PASS01"), {
        feature = chain({ memory("CHAIN05") }),
      }))

      drive_entity_op(client, w)
      assert_credential(w.api()[1].auth, "CHAIN05", "PASS01")
    end)

    calling("custom provider objects are accepted verbatim", function()
      local asked = {}
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({
          custom_provider(function(name)
            asked[#asked + 1] = name
            return CREDID == name and "CUSTOM01" or nil
          end),
        }),
      })

      drive_entity_op(client, w)
      assert_credential(w.api()[1].auth, "CUSTOM01")
      assert.are.same(runner.slot_ids(SCHEME), asked)
    end)

    calling("a miss everywhere leaves the header off", function()
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({ { kind = "memory", values = {} } }),
      })

      drive_entity_op(client, w)
      assert.is_false(w.api()[1].has,
        "a chain MISS must fall through to an unauthenticated request, got " ..
        tostring(w.api()[1].auth))
    end)

    calling("a miss falls through to the next provider", function()
      local asked = false
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({
          custom_provider(function(_name) asked = true; return nil end, "empty"),
          memory("CHAIN04"),
        }),
      })

      drive_entity_op(client, w)
      assert.is_true(asked, "the first provider was never consulted")
      assert_credential(w.api()[1].auth, "CHAIN04")
    end)

    calling("a provider ERROR fails the op and nothing reaches the wire", function()
      local asked = false
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({
          custom_provider(function(_name)
            asked = true
            error(sekreto.SekretoError("sekreto: vault unreachable"), 0)
          end, "broken"),
        }),
      })

      local err = drive_refusal(client, function() return asked end)

      -- The entity pipeline turns the refusal into the SDK error carrying
      -- the provider's OWN message - never a silent unauthenticated send.
      assert.is_table(err, "the entity path did not surface the refusal")
      assert.is_truthy(tostring(err):find("sekreto: vault unreachable", 1, true),
        "the refusal must carry the provider's own message, got: " .. tostring(err))
      assert.are.equal(0, #w.api(),
        "a broken vault must never yield a request: " .. #w.api() .. " calls went out")

      -- CONTROL: the same construction with a working provider reaches
      -- the same transport exactly once, so the zero above is REFUSED,
      -- not UNWIRED.
      local control = make_wire()
      local ok_client = secrets_client(control, { feature = chain({ working_provider("CTRL01") }) })
      drive_entity_op(ok_client, control)
      assert.are.equal(1, #control.api(), "the control operation did not reach system.fetch exactly once")
      assert_credential(control.api()[1].auth, "CTRL01")
    end)

    it("an error fails the op even though a later provider has the secret", function()
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({
          broken_provider("sekreto: vault unreachable"),
          memory("CHAIN05"),
        }),
      })

      local res = client:direct({ path = "/probe" })
      assert.is_false(res.ok, "an ERROR must not fall through to the next provider")
      assert.is_truthy(tostring(res.err):find("sekreto: vault unreachable", 1, true),
        "expected the provider's own message, got: " .. tostring(res.err))
      assert.are.equal(0, #w.api())
    end)

    it("a broken store does not poison the client after it recovers", function()
      local broken = true
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({
          custom_provider(function(name)
            if broken then error(sekreto.SekretoError("sekreto: vault unreachable"), 0) end
            return CREDID == name and "RECOVERED01" or nil
          end, "flaky"),
        }),
      })

      local res = client:direct({ path = "/probe" })
      assert.is_false(res.ok)
      assert.are.equal(0, #w.api())

      broken = false
      res = client:direct({ path = "/probe" })
      assert.is_true(res.ok, "the recovered chain must serve the next request: " .. tostring(res.err))
      assert.are.equal(1, #w.api())
      assert_credential(w.api()[1].auth, "RECOVERED01")
    end)

    calling("the file built-in reads a mounted secret directory", function()
      local dir = os.tmpname()
      os.remove(dir)
      local made = os.execute("mkdir -p '" .. dir .. "'")
      assert.is_true(made == true or made == 0, "could not make " .. dir)
      local fh = assert(io.open(dir .. "/" .. CREDKEY, "wb"))
      fh:write("FILEKEY01\n")
      fh:close()

      local w = make_wire()
      local client = secrets_client(w, { feature = chain({ { kind = "file", dir = dir } }) })
      drive_entity_op(client, w)
      assert_credential(w.api()[1].auth, "FILEKEY01")

      os.remove(dir .. "/" .. CREDKEY)
      os.remove(dir)
    end)
  end)


  -- The raw paths run no feature hooks at all; resolution at the transport
  -- is what gives them the same credential - and the same refusal.
  describe("raw paths", function()

    it("direct() carries the chain-resolved credential", function()
      local w = make_wire()
      local client = secrets_client(w, { feature = chain({ memory("RAWKEY01") }) })
      local res = client:direct({ path = "/probe" })
      assert.is_true(res.ok)
      assert.are.equal(1, #w.api())
      assert_credential(w.api()[1].auth, "RAWKEY01")
    end)

    it("graphql() carries the chain-resolved credential", function()
      local w = make_wire()
      local client = secrets_client(w, { feature = chain({ memory("RAWKEY02") }) })
      local res = client:graphql("{ thing }", {})
      assert.is_true(res.ok, tostring(res.err))
      assert.are.equal(1, #w.api())
      assert_credential(w.api()[1].auth, "RAWKEY02")
      assert.are.equal("POST", w.api()[1].method)
    end)

    it("direct() is refused on a provider error, with the provider's message", function()
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({ broken_provider("sekreto: vault unreachable") }),
      })
      local res = client:direct({ path = "/probe" })
      assert.is_false(res.ok)
      assert.is_truthy(tostring(res.err):find("sekreto: vault unreachable", 1, true),
        "got: " .. tostring(res.err))
      assert.are.equal(0, #w.api())

      -- CONTROL, through the same raw path.
      local control = make_wire()
      local ok_client = secrets_client(control, { feature = chain({ working_provider("RAWCTRL01") }) })
      local ok_res = ok_client:direct({ path = "/probe" })
      assert.is_true(ok_res.ok)
      assert.are.equal(1, #control.api())
      assert_credential(control.api()[1].auth, "RAWCTRL01")
    end)

    it("graphql() is refused on a provider error, with the provider's message", function()
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({ broken_provider("sekreto: vault unreachable") }),
      })
      local res = client:graphql("{ thing }", {})
      assert.is_false(res.ok)
      assert.is_truthy(tostring(res.err):find("sekreto: vault unreachable", 1, true),
        "got: " .. tostring(res.err))
      assert.are.equal(0, #w.api())

      local control = make_wire()
      local ok_client = secrets_client(control, { feature = chain({ working_provider("RAWCTRL02") }) })
      local ok_res = ok_client:graphql("{ thing }", {})
      assert.is_true(ok_res.ok)
      assert.are.equal(1, #control.api())
      assert_credential(control.api()[1].auth, "RAWCTRL02")
    end)
  end)


  -- Construction failure is a refusal, never a shortened chain.
  describe("init failure gate", function()

    local NOTAPROVIDER = "not a provider or a provider spec"

    local function refused_with(providers, fragment)
      local w = make_wire()
      local client = secrets_client(w, { feature = chain(providers) })

      local sf = secrets_feature_of(client)
      assert.is_not_nil(sf:init_error(), "construction must record the failure")

      local res = client:direct({ path = "/probe" })
      assert.is_false(res.ok, "a client whose chain could not be built must refuse")
      assert.is_truthy(tostring(res.err):find(fragment, 1, true),
        "expected sekreto's own message (" .. fragment .. "), got: " .. tostring(res.err))
      assert.are.equal(0, #w.api(), "nothing may reach the wire")

      -- An op whose route the call cannot fill fails before the chain is
      -- consulted, so drive until one refuses with sekreto's message.
      local err = drive_refusal(client, function(_, e)
        return nil ~= e and nil ~= tostring(e):find(fragment, 1, true)
      end)
      assert.is_table(err, "the entity path must refuse too")
      assert.is_truthy(tostring(err):find(fragment, 1, true), "got: " .. tostring(err))
      assert.are.equal(0, #w.api())
    end

    calling("a bare kind name in providers is refused, not dropped", function()
      -- CONTROL FIRST, so the zero below is known to be observable.
      local control = make_wire()
      local ok_client = secrets_client(control, { feature = chain({ working_provider("INITKEY01") }) })
      drive_entity_op(ok_client, control)
      assert.are.equal(1, #control.api())
      assert_credential(control.api()[1].auth, "INITKEY01")

      refused_with({ "hashicorp" }, NOTAPROVIDER)
    end)

    calling("a number in providers is refused, not dropped", function()
      refused_with({ 42 }, NOTAPROVIDER)
    end)

    calling("a nil hole in providers does not shorten the chain", function()
      -- `{ spec, nil, spec }` ends ipairs after the first entry: the second
      -- store would silently vanish. The feature walks to the highest key.
      local providers = { memory("HOLE01") }
      providers[3] = memory("HOLE03")
      refused_with(providers, NOTAPROVIDER)
    end)

    calling("a kind this SDK was not generated with is refused with sekreto's message", function()
      -- `nosuchkind` is not built in and no plugin group provides it.
      refused_with({ { kind = "nosuchkind" } }, "unknown provider kind: nosuchkind")
    end)

    it("an invalid secret name is refused, not skipped", function()
      local w = make_wire()
      local client = secrets_client(w, spread(cred("OPTKEY01"), {
        feature = chain({ memory("X") }, { name = "not a name" }),
      }))
      local res = client:direct({ path = "/probe" })
      assert.is_false(res.ok)
      assert.is_truthy(tostring(res.err):find("sekreto: invalid name", 1, true),
        "got: " .. tostring(res.err))
      assert.are.equal(0, #w.api())
    end)
  end)


  -- What lua ships of the plugin tier depends on the groups the model
  -- activated. Either way the boundary is asserted, and either way with
  -- sekreto's own message.
  describe("plugin kinds", function()

    local has_hashicorp = pcall(require, "feature.secrets.sekreto.plugins.hashicorp")

    if has_hashicorp then
      it("the vault group's kinds are in this SDK's provider vocabulary", function()
        local w = make_wire()
        local client = secrets_client(w, { feature = chain({ memory("K") }) })
        local sek = secrets_feature_of(client):sekreto()
        assert.is_true(sek.catalog:has("hashicorp"))
        assert.is_true(sek.catalog:has("boru"))
      end)

      it("the transport helper is built where net.lua looks for it", function()
        local net = require("feature.secrets.sekreto.plugins.net")
        local fh = io.open(net.HELPER, "rb")
        assert.is_not_nil(fh, "make build did not produce " .. net.HELPER)
        fh:close()
      end)

      it("a hashicorp provider reaches the helper and an unreachable vault is an ERROR", function()
        -- Port 9 (discard) is closed on any sane host: the helper answers
        -- "connection refused", httpjson raises sekreto's `cannot reach`,
        -- and the request is refused with zero calls. A helper that was
        -- never built answers "did not answer" instead - a different
        -- message, so the assertion tells the two apart.
        local w = make_wire()
        local client = secrets_client(w, {
          feature = chain({
            { kind = "hashicorp", addr = "http://127.0.0.1:9", token = "t0" },
          }),
        })
        local res = client:direct({ path = "/probe" })
        assert.is_false(res.ok)
        local msg = tostring(res.err)
        assert.is_truthy(msg:find("sekreto: cannot reach ", 1, true)
          and msg:find("127.0.0.1:9", 1, true)
          and msg:find("connection refused", 1, true),
          "expected the transport failure from the helper, got: " .. msg)
        assert.is_falsy(msg:find("did not answer", 1, true),
          "the helper was not run: " .. msg)
        assert.are.equal(0, #w.api())
      end)
    else
      it("a plugin kind that was not generated is refused with sekreto's message", function()
        local w = make_wire()
        local client = secrets_client(w, {
          feature = chain({
            { kind = "hashicorp", addr = "http://127.0.0.1:9", token = "t0" },
          }),
        })
        local res = client:direct({ path = "/probe" })
        assert.is_false(res.ok)
        assert.is_truthy(tostring(res.err):find(
          "hashicorp is a sekreto plugin, not built in", 1, true),
          "got: " .. tostring(res.err))
        assert.are.equal(0, #w.api())
      end)
    end
  end)


  describe("auth switched off", function()

    calling("suppresses the chain credential on the entity path", function()
      local w = make_wire()
      local client = secrets_client(w, { auth = { active = false }, feature = chain({ memory("LEAK01") }) })

      drive_entity_op(client, w)
      assert.is_false(w.api()[1].has,
        "suppressed auth must send no credential, got " .. tostring(w.api()[1].auth))
    end)

    it("suppresses the chain credential on direct()", function()
      local w = make_wire()
      local client = secrets_client(w, { auth = { active = false }, feature = chain({ memory("LEAK02") }) })

      local res = client:direct({ path = "/probe" })
      assert.is_true(res.ok)
      assert.is_false(w.api()[1].has, "got " .. tostring(w.api()[1].auth))
    end)

    it("suppresses an explicit credential too", function()
      local w = make_wire()
      local client = secrets_client(w, spread(cred("OPTKEY01"), {
        auth = { active = false }, feature = chain({ memory("LEAK03") }),
      }))

      local res = client:direct({ path = "/probe" })
      assert.is_true(res.ok)
      assert.is_false(w.api()[1].has, "got " .. tostring(w.api()[1].auth))
    end)

    it("the switch survives option validation", function()
      local client = sdk.test(nil, keyed({ auth = { active = false } }))
      assert.are.equal(false, runner.at_home(client:options()).auth.active)
    end)
  end)


  describe("cache", function()

    it("caches the resolved credential by default", function()
      local asked = 0
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({
          custom_provider(function(name)
            if CREDID ~= name then return nil end
            asked = asked + 1
            return "V" .. asked
          end),
        }),
      })
      client:direct({ path = "/a" })
      client:direct({ path = "/b" })
      assert.are.equal(2, #w.api())
      assert.are.equal(1, asked, "the chain must be asked once while caching")
      assert_credential(w.api()[2].auth, "V1")
    end)

    it("a MISS is re-asked, so a late secret is picked up", function()
      local value = nil
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({
          custom_provider(function(name) return CREDID == name and value or nil end),
        }),
      })
      client:direct({ path = "/a" })
      assert.is_false(w.api()[1].has, "the first resolve missed, so no credential should go out")

      value = "LATEKEY01"
      client:direct({ path = "/b" })
      assert_credential(w.api()[2].auth, "LATEKEY01")
    end)

    it("cache = false asks the chain once per request", function()
      local asked = 0
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({
          custom_provider(function(name)
            if CREDID ~= name then return nil end
            asked = asked + 1
            return "V" .. asked
          end),
        }, { cache = false }),
      })
      client:direct({ path = "/a" })
      client:direct({ path = "/b" })
      assert.are.equal(2, asked)
      assert_credential(w.api()[1].auth, "V1")
      assert_credential(w.api()[2].auth, "V2")
    end)

    it("an uncached miss after a hit RETRACTS the credential", function()
      local value = "REVOCABLE01"
      local w = make_wire()
      local client = secrets_client(w, {
        feature = chain({
          custom_provider(function(name) return CREDID == name and value or nil end),
        }, { cache = false }),
      })
      client:direct({ path = "/a" })
      assert_credential(w.api()[1].auth, "REVOCABLE01")

      value = nil
      client:direct({ path = "/b" })
      assert.is_false(w.api()[2].has,
        "after the chain reports a miss the retracted credential must not go out; the wire saw " ..
        tostring(w.api()[2].auth))
    end)
  end)


  describe("sekreto accessor", function()

    it("is the live instance", function()
      local w = make_wire()
      local client = secrets_client(w, { feature = chain({ memory("LIVEKEY0001") }) })
      local sf = secrets_feature_of(client)
      assert.are.equal(sf:sekreto(), sf:sekreto())
      assert.are.equal("LIVEKEY0001", sf:sekreto():get(CREDID))
      local redacted = sf:sekreto():redact("token LIVEKEY0001 here")
      assert.is_truthy(redacted:find("[redacted]", 1, true),
        "redact did not cover a resolved value: " .. redacted)
    end)
  end)


  describe("exchange", function()

    local function exchange_client(w, extra, sdkextra)
      local fopts = {
        providers = { { kind = "memory", values = { REFRESH_TOKEN = "REFRESH01" } } },
        name = "refresh_token",
        exchange = { active = true, path = "auth/token" },
      }
      for k, v in pairs(extra or {}) do fopts[k] = v end
      local sdkopts = { feature = { secrets = fopts } }
      for k, v in pairs(sdkextra or {}) do sdkopts[k] = v end
      -- `active` is set here so an `exchange` override above can replace
      -- the whole block without dropping it.
      sdkopts.feature.secrets.active = true
      return secrets_client(w, sdkopts)
    end

    it("refreshes an access token with the resolved refresh token", function()
      local w = make_wire()
      local client = exchange_client(w)
      local res = client:direct({ path = "/probe" })
      assert.is_true(res.ok, tostring(res.err))

      assert.are.equal(1, #w.token(), "expected one token refresh")
      local t = w.token()[1]
      assert.are.equal("POST", t.method)
      assert.are.equal("manual", t.redirect, "the exchange must follow no redirect")
      assert.is_truthy(t.body:find('"refresh_token":"REFRESH01"', 1, true),
        "the refresh token must be sent as JSON: " .. tostring(t.body))
      assert_credential(w.api()[1].auth, "ACCESS01")
    end)

    it("a spent token is refreshed and the request retried once", function()
      local w = make_wire({ apistatus = { 401, 200 } })
      local client = exchange_client(w)
      local res = client:direct({ path = "/probe" })
      assert.is_true(res.ok, tostring(res.err))

      assert.are.equal(2, #w.api(), "expected the refused request and one retry")
      assert_credential(w.api()[1].auth, "ACCESS01")
      assert_credential(w.api()[2].auth, "ACCESS02")
      assert.are.equal(2, #w.token())
    end)

    -- An answer the exchange or its retry does not hand on is let go once: a
    -- refusal retried, a refresh refused, a hop followed, an answer beside an
    -- error. One handed on, or read for its token, is not.
    it("an answer the exchange or its retry does not hand on is let go once", function()
      local function held(fetch, exchange)
        local seen = {}
        local function counting(url, fetchdef)
          local res, err = fetch(url, fetchdef)
          if type(res) == "table" then
            local path = url:gsub("^http://secrets%.test/api", ""):gsub("%?.*$", "")
            local entry = { what = res.status .. " " .. path, released = 0 }
            res.cancel = function() entry.released = entry.released + 1 end
            seen[#seen + 1] = entry
          end
          return res, err
        end
        local xopts = { active = true, path = "auth/token" }
        for k, v in pairs(exchange or {}) do xopts[k] = v end
        -- The project may give every client a prefix, which the paths below leave out.
        exchange_client({ fetch = counting }, { exchange = xopts }, { path = { prefix = "" } })
          :direct({ path = "/thing" })
        local out = {}
        for i, entry in ipairs(seen) do out[i] = entry.what .. ": " .. entry.released end
        return out
      end

      local moved = make_wire()
      local beside = make_wire()
      local got = {
        retried = held(make_wire({ apistatus = { 401, 200 } }).fetch),
        refused = held(make_wire({ apistatus = { 401 }, tokenfail = 2 }).fetch),
        moved = held(function(url, fetchdef)
          if url:sub(-#"/auth/token") == "/auth/token" then
            return { status = 307, statusText = "Temporary Redirect",
              headers = { location = "/api/moved/token" } }, nil
          end
          return moved.fetch((url:gsub("/moved/token$", "/auth/token")), fetchdef)
        end, { redirect = "same-origin" }),
        beside = held(function(url, fetchdef)
          local res, err = beside.fetch(url, fetchdef)
          if url:sub(-#"/auth/token") == "/auth/token" then
            return res, "read: connection reset by peer"
          end
          return res, err
        end),
      }
      local shown = {}
      for _, key in ipairs({ "retried", "refused", "moved", "beside" }) do
        shown[#shown + 1] = key .. " = [" .. table.concat(got[key], ", ") .. "]"
      end
      assert.are.same({
        retried = { "200 /auth/token: 0", "401 /thing: 1", "200 /auth/token: 0", "200 /thing: 0" },
        refused = { "200 /auth/token: 0", "401 /thing: 0", "500 /auth/token: 1" },
        moved = { "307 /auth/token: 1", "200 /moved/token: 0", "200 /thing: 0" },
        beside = { "200 /auth/token: 1" },
      }, got, "the answers were let go { " .. table.concat(shown, "; ") .. " } time(s)")
    end)

    -- An exchange answer json() does not read is let go once, its token taken
    -- or not, and a body that is data is let go to no harm.
    it("an exchange answer json() does not read is let go once", function()
      local function answering(body, with_json)
        local w = make_wire()
        local entry = { released = 0 }
        local function fetch(url, fetchdef)
          local res, err = w.fetch(url, fetchdef)
          if url:sub(-#"/auth/token") == "/auth/token" then
            if not with_json then
              res.json = nil
            end
            res.body = body
            res.cancel = function() entry.released = entry.released + 1 end
          end
          return res, err
        end
        exchange_client({ fetch = fetch }):direct({ path = "/thing" })
        return { wire = w, entry = entry }
      end

      local reader = function() return nil end
      local shapes = {
        ["a reader"] = answering(reader),
        data = answering({ access_token = "ACCESS01" }),
        ["read by its json"] = answering(reader, true),
      }
      assert_credential((shapes.data.wire.api()[1] or {}).auth, "ACCESS01")
      local got = {}
      for shape, s in pairs(shapes) do got[shape] = s.entry.released end
      assert.are.same({ ["a reader"] = 1, data = 1, ["read by its json"] = 0 }, got)
    end)

    it("a token refreshed on a refusal is placed as prepare_auth places it, the secret kept", function()
      local w = make_wire({ apistatus = { 401, 200 } })
      local client = exchange_client(w, nil, cred(nil, "PASS01"))
      local res = client:direct({ path = "/probe" })
      assert.is_true(res.ok, tostring(res.err))

      assert.are.equal(2, #w.api(), "expected the refused request and one retry")
      assert_credential(w.api()[1].auth, "ACCESS01", "PASS01")
      assert_credential(w.api()[2].auth, "ACCESS02", "PASS01")
    end)

    -- Whichever scheme the client chose, the re-placed token is what
    -- prepare_auth places with it as the credential.
    it("a token refreshed on a refusal is re-placed as prepare_auth places it for the same options",
      function()
      local function where(s)
        return type(s) == "table" and type(s.auth) == "table" and s.auth["in"] or "header"
      end
      local function placing(kind)
        for _, k in ipairs(runner.PLACING) do
          if k == kind then return true end
        end
        return false
      end
      local schemes = require("config_shared")().schemes or {}
      local auths = { {} }
      for _, s in ipairs(schemes) do
        if type(s.name) == "string" and s.name ~= "" and s ~= SCHEME and placing(s.kind)
          and where(s) == where(schemes[1]) then
          auths[#auths + 1] = { scheme = s.name }
        end
      end
      for _, auth in ipairs(auths) do
        local chosen = SCHEME
        for _, s in ipairs(schemes) do
          if auth.scheme ~= nil and auth.scheme == s.name then chosen = s end
        end
        local sdkopts = spread(runner.credential(nil, "PASS01", chosen), { auth = auth })
        local w = make_wire({ apistatus = { 401, 200 } })
        local res = exchange_client(w, nil, sdkopts):direct({ path = "/probe" })
        assert.is_true(res.ok, tostring(res.err))

        local probe = sdk.test(nil, keyed(spread(sdkopts, runner.credential("ACCESS02", "PASS01", chosen))))
        local fetchdef, err = probe:prepare({ path = "/" })
        assert.is_nil(err)
        assert.are.equal(2, #w.api(), "expected the refused request and one retry")
        assert.are.equal(credential_of(fetchdef), w.api()[2].auth,
          "auth scheme=" .. tostring(auth.scheme) .. ": the re-placed token differs from prepare_auth's")
      end
      print("\nsecrets: re-placed " .. #auths .. " refreshed token(s) in the " .. CREDIN ..
        " as prepareAuth places one")
    end)

    it("a token past its expires_in is renewed before it is sent, and one in its life is not",
      function()
      local w = make_wire({ expires = 3600 })
      local client = exchange_client(w)
      client:direct({ path = "/one" })
      client:direct({ path = "/two" })
      assert.are.equal(1, #w.token(), "a token still in its life was refreshed")

      w = make_wire({ expires = 1 })
      client = exchange_client(w)
      client:direct({ path = "/one" })
      local before = #w.token()
      local ok, socket = pcall(require, "socket")
      if ok and type(socket.sleep) == "function" then
        socket.sleep(1.1)
      else
        local target = os.clock() + 1.1
        while os.clock() < target do end
      end
      client:direct({ path = "/two" })
      local renewed = #w.token() - before
      assert.is_true(renewed > 0, "an expired token went out instead of a new one")
      for _, t in ipairs(w.token()) do
        assert.is_truthy(t.body:find('"refresh_token":"REFRESH01"', 1, true), tostring(t.body))
      end
      assert.are.equal(2, #w.api(), "the renewal waited for a refusal")
      assert_credential(w.api()[2].auth, "ACCESS0" .. #w.token())
      print("\nsecrets: refresh grant renewed " .. renewed .. " token(s) on expiry")
    end)

    -- An endpoint that takes each refresh token once, and answers with the next.
    local function rotating()
      local w = make_wire({ apistatus = { 401, 200, 401, 200, 401, 200 } })
      local out = { sent = {}, takes = "REFRESH01" }
      function out.fetch(url, fetchdef)
        local res, err = w.fetch(url, fetchdef)
        if url:sub(-#"/auth/token") ~= "/auth/token" then
          return res, err
        end
        local token = require("dkjson").decode(fetchdef.body).refresh_token
        out.sent[#out.sent + 1] = token
        if token ~= out.takes then
          return { status = 401, statusText = "ERR", headers = {}, json = function() return {} end }, nil
        end
        out.takes = "ROTATED0" .. #out.sent
        local body = spread(res.json(), { refresh_token = out.takes })
        return spread(res, { json = function() return body end }), nil
      end
      return out
    end

    it("a new refresh token an answer gives is the one sent next, until the store changes its own",
      function()
      local seen = { held = 0, uncached = 0, changed = 0, kept = 0 }
      local stored = "REFRESH01"
      local store = custom_provider(function(name)
        return name == "refresh_token" and stored or nil
      end, "changing")

      for _, cache in ipairs({ true, false }) do
        stored = "REFRESH01"
        local w = rotating()
        local client = exchange_client(w, { providers = { store }, cache = cache })
        for _, path in ipairs({ "/one", "/two" }) do
          local res = client:direct({ path = path })
          assert.is_true(res.ok, path .. ", cache " .. tostring(cache) .. ": sent " ..
            table.concat(w.sent, " "))
        end
        assert.are.same({ "REFRESH01", "ROTATED01", "ROTATED02" }, w.sent, "cache " .. tostring(cache))
        local leg = cache and "held" or "uncached"
        seen[leg] = seen[leg] + 2

        local rootctx = secrets_feature_of(client)._rootctx
        local said = rootctx.utility.clean(rootctx, "sent ROTATED01, then ROTATED02")
        assert.is_nil(said:find("ROTATED0", 1, true),
          "the clean registry lacks a new refresh token: " .. said)

        if not cache then
          stored, w.takes = "REFRESH02", "REFRESH02"
          local res = client:direct({ path = "/three" })
          assert.is_true(res.ok, "a changed store: sent " .. table.concat(w.sent, " "))
          assert.are.equal("REFRESH02", w.sent[4])
          seen.changed = seen.changed + 1
        end
      end

      -- What each kind of request sends next, by what the answer holds.
      for _, kind in ipairs({
        { "refresh", { refresh = "NEXT01" }, "NEXT01" },
        { "refreshToken", { refreshToken = "NEXT01", refresh_token = "OTHER01" }, "NEXT01" },
        { "refreshToken", { refresh_token = "NEXT01" }, "NEXT01" },
        { "refresh_token", { refresh_token = "" }, "REFRESH01" },
        { "api_key", { api_key = "OTHER01", refresh_token = "OTHER01" }, "REFRESH01" },
      }) do
        local request, answer, next = table.unpack(kind)
        local w = make_wire({ apistatus = { 401, 200 } })
        local fetch = w.fetch
        w.fetch = function(url, fetchdef)
          local res, err = fetch(url, fetchdef)
          local body = spread(res.json(), answer)
          return spread(res, { json = function() return body end }), err
        end
        exchange_client(w, { exchange = { active = true, request = request } }):direct({ path = "/thing" })
        local sent = {}
        for i, t in ipairs(w.token()) do sent[i] = require("dkjson").decode(t.body) end
        assert.are.same({ { [request] = "REFRESH01" }, { [request] = next } }, sent,
          request .. " answered " .. shown(answer))
        seen.kept = seen.kept + (next == "REFRESH01" and 1 or 0)
      end

      print("\nsecrets: rotated refresh tokens: sent next " .. seen.held .. " of 2, with cache off " ..
        seen.uncached .. " of 2, a changed store's " .. seen.changed .. " of 1, another kind's kept " ..
        seen.kept .. " of 2")
    end)

    it("exchange.url is the token endpoint and path is not read, and construction refuses a url that is not absolute http(s)",
      function()
      local url = "https://auth.example.com/auth/token"
      local w = make_wire()
      local client = exchange_client(w, { exchange = { active = true, url = url, path = "not/here" } })
      local res = client:direct({ path = "/thing" })
      assert.is_true(res.ok, tostring(res.err))

      assert.are.equal(1, #w.token())
      assert.are.equal(url, w.token()[1].url)
      assert.are.equal(1, #w.api())
      assert.are.equal(1, w.api()[1].url:find("http://secrets.test/api/", 1, true), w.api()[1].url)
      assert_credential(w.api()[1].auth, "ACCESS01")

      local refused = 0
      for _, bad in ipairs({ "auth/token", "/auth/token", "ftp://auth.example.com/token", "https://",
        "auth.example.com/token", "http://?x" }) do
        local ok, err = pcall(exchange_client, make_wire(), { exchange = { active = true, url = bad } })
        local message = ok and "" or tostring(err)
        assert.is_truthy(message:find("feature.secrets", 1, true) and message:find("url:" .. bad, 1, true),
          "exchange.url " .. bad .. " was not refused at construction: " .. message)
        refused = refused + 1
      end

      print("\nsecrets: exchange.url refreshed " .. #w.token() ..
        " token(s) at its endpoint, and construction refused " .. refused .. " url(s)")
    end)

    -- A body that is read once goes out again only from a fresh copy; the calls
    -- after it carry the renewed token either way.
    it("a refused stream goes out again from a fresh copy, or not at all", function()
      local function stream()
        local left = { "FILE" }
        return function() return table.remove(left) end
      end

      local function sent(given)
        local w, bodies = make_wire({ apistatus = { 401, 200 } }), {}
        local client = exchange_client({ fetch = function(url, fetchdef)
          if url:sub(-#"/auth/token") ~= "/auth/token" then
            local body = fetchdef.body
            bodies[#bodies + 1] = type(body) == "function" and (body() or "") or body or "none"
          end
          return w.fetch(url, fetchdef)
        end })
        local utility = client:get_utility()
        local ctx = utility.make_context({ opname = "direct" }, client:get_root_ctx())
        local fetchdef = client:prepare({ path = "/thing" })
        fetchdef.method = "PUT"
        for k, v in pairs(given) do fetchdef[k] = v end
        local res, err = utility.fetcher(ctx, fetchdef.url, fetchdef)
        return client, w, bodies, res, err
      end

      local _, w, bodies, res, err = sent({ body = stream(), reopen = stream })
      assert.is_nil(err)
      assert.are.same({ 200, { "FILE", "FILE" }, 2 }, { res.status, bodies, #w.token() })
      assert_credential(w.api()[2].auth, "ACCESS02")

      local client
      client, w, bodies, res, err = sent({ body = stream() })
      assert.are.same({ "binary_source_spent", { "FILE" }, 2 }, { err and err.code, bodies, #w.token() })
      assert.is_truthy(tostring(err.msg):find("(status 401)", 1, true), tostring(err.msg))
      client:direct({ path = "/thing" })
      assert.are.equal(2, #w.token())
      assert_credential(w.api()[2].auth, "ACCESS02")

      _, w, bodies, res = sent({})
      assert.are.same({ 200, { "none", "none" } }, { res.status, bodies })
    end)

    it("a second refusal surfaces rather than spinning", function()
      local w = make_wire({ apistatus = { 401 } })
      local client = exchange_client(w)
      local res = client:direct({ path = "/probe" })
      assert.is_false(res.ok)
      assert.are.equal(401, res.status)
      assert.are.equal(2, #w.api(), "retries = 1 means exactly one retry")
    end)

    it("retries = 0 never refreshes", function()
      local w = make_wire({ apistatus = { 401 } })
      local client = exchange_client(w, { exchange = { active = true, retries = 0 } })
      local res = client:direct({ path = "/probe" })
      assert.is_false(res.ok)
      assert.are.equal(1, #w.api())
      assert.are.equal(1, #w.token(), "the initial refresh only")
    end)

    it("an explicit refresh option wins over the chain", function()
      local w = make_wire()
      -- Pinned, since a scheme holding `refresh` is exchanged where its definition says.
      local client = exchange_client(w, { exchange = { active = true, url = "http://secrets.test/api/auth/token" } },
        { refresh = "EXPLICIT01" })
      client:direct({ path = "/probe" })
      assert.is_truthy(w.token()[1].body:find('"refresh_token":"EXPLICIT01"', 1, true),
        tostring(w.token()[1].body))
    end)

    it("an explicit credential is used before anything is refreshed", function()
      local w = make_wire()
      local client = exchange_client(w, nil, cred("HELD01"))
      client:direct({ path = "/probe" })
      assert.are.equal(0, #w.token(), "a held access token must be spent first")
      assert_credential(w.api()[1].auth, "HELD01")
    end)

    it("no refresh token anywhere is a refusal with the feature's message", function()
      local w = make_wire()
      local client = exchange_client(w, {
        providers = { { kind = "memory", values = {} } },
      })
      local res = client:direct({ path = "/probe" })
      assert.is_false(res.ok)
      assert.is_truthy(tostring(res.err):find("secrets: no refresh token", 1, true),
        tostring(res.err))
      assert.are.equal(0, #w.api())
    end)

    -- The API and another origin, served by a second interpreter (Lua has no
    -- threads), which prints each request it gets until it is told to stop.
    local origins_server = [[
      local socket = require("socket")
      local api = assert(socket.bind("127.0.0.1", 0))
      local other = assert(socket.bind("127.0.0.1", 0))
      if LOCATION == "OTHER" then
        LOCATION = "http://127.0.0.1:" .. select(2, other:getsockname()) .. "/api/auth/token"
      elseif LOCATION == "ORIGIN" then
        LOCATION = "http://127.0.0.1:" .. select(2, api:getsockname()) .. "/api/moved/token"
      end
      io.stdout:write(select(2, api:getsockname()), "\t", LOCATION, "\n")
      io.stdout:flush()
      while true do
        local srv = socket.select({ api, other }, nil, 20)[1]
        if not srv then break end
        local sock = srv:accept()
        sock:settimeout(20)
        local method, path = string.match(sock:receive("*l") or "", "^(%S+) (%S+)")
        if path == "/stop" then break end
        local length = 0
        while true do
          local name, value = string.match(sock:receive("*l") or "", "^([^:]+):%s*(.*)$")
          if not name then break end
          if string.lower(name) == "content-length" then length = tonumber(value) or 0 end
        end
        local body = length > 0 and (sock:receive(length) or "") or ""
        local where = srv == api and "origin" or "other"
        io.stdout:write(where, "\t", method or "", "\t", path or "", "\t", body, "\n")
        io.stdout:flush()
        local status, moved, answer = 200, "", '{"access_token":"ELSEWHERE01"}'
        if where == "origin" and path == "/api/auth/token" then
          status, moved, answer = STATUS, "Location: " .. LOCATION .. "\r\n", ""
        elseif where == "origin" then
          answer = '{"access_token":"MOVED01"}'
        end
        sock:send("HTTP/1.1 " .. status .. " X\r\n" .. moved .. "Content-Type: application/json\r\n" ..
          "Content-Length: " .. #answer .. "\r\nConnection: close\r\n\r\n" .. answer)
        sock:close()
      end
    ]]

    -- One exchange against the two listeners, the origin answering it with
    -- `status` and `location`: the result, the base, the location as served
    -- and every request the listeners got.
    local function against_origins(status, location, xextra)
      local first = 0
      while arg and arg[first - 1] ~= nil do first = first - 1 end
      local lua = arg and first < 0 and arg[first] or "lua"

      local script = os.tmpname()
      local f = assert(io.open(script, "w"))
      f:write(string.format("package.path = %q\npackage.cpath = %q\nSTATUS = %d\nLOCATION = %q\n",
        package.path, package.cpath, status, location), origins_server)
      f:close()
      local child = assert(io.popen(string.format("%q %q", lua, script)))
      local port, served = string.match(assert(child:read("*l")), "^(%d+)\t(.*)$")
      local base = "http://127.0.0.1:" .. port .. "/api"

      -- Pinned, since a scheme holding `refresh` is exchanged where its definition says.
      local exchange = { active = true, url = base .. "/auth/token" }
      for k, v in pairs(xextra or {}) do exchange[k] = v end
      local client = secrets_client(nil, {
        base = base,
        refresh = "REFRESH01",
        feature = { secrets = { active = true, name = "refresh_token", exchange = exchange } },
      })
      local res = client:direct({ path = "/thing" })

      local stop = require("socket").connect("127.0.0.1", tonumber(port))
      if stop then
        stop:send("GET /stop HTTP/1.0\r\n\r\n")
        stop:close()
      end
      local seen = {}
      for line in child:lines() do
        local where, method, path, body = string.match(line, "^(%S+)\t(%S*)\t(%S*)\t(.*)$")
        seen[#seen + 1] = { where = where, method = method, path = path, body = body }
      end
      child:close()
      os.remove(script)
      return res, base, served, seen
    end

    -- Real listeners and the feature's own transport: a stub follows nothing.
    local has_socket = pcall(require, "socket.http")
    ;(has_socket and it or pending)("a redirect answering the exchange is a failure, and nothing follows it",
      function()
      local refused, leaked, failures = 0, 0, {}
      for _, case in ipairs({ { 307, "OTHER" }, { 308, "OTHER" }, { 302, "OTHER" },
        { 307, "/api/moved/token" } }) do
        local res, base, location, seen = against_origins(case[1], case[2])
        local followed = {}
        for _, r in ipairs(seen) do
          if r.where == "other" or r.path ~= "/api/auth/token" then
            followed[#followed + 1] = r.where .. " " .. r.method .. " " .. r.path .. " " .. r.body
          end
        end

        local label = case[1] .. " to " .. location
        local message = tostring(res and res.err)
        local want = "token exchange failed: " .. case[1] .. " from " .. base .. "/auth/token"
        if message:find(want, 1, true) then
          refused = refused + 1
        else
          failures[#failures + 1] = label .. ": not a failed exchange: " .. message
        end
        leaked = leaked + #followed
        if #followed > 0 then
          failures[#failures + 1] = label .. ": followed by " .. table.concat(followed, "; ")
        end
      end

      print("\nsecrets: exchange refused " .. refused .. " redirect(s), " .. leaked .. " followed")

      assert.are.same({}, failures)
      assert.are.equal(4, refused)
    end)

    ;(has_socket and it or pending)(
      "with the option, a redirect on the exchange's own origin is followed, and no other",
      function()
      local sent = ' {"refresh_token":"REFRESH01"}'
      local followed, refused, elsewhere, looped, wrong = 0, 0, 0, 0, {}
      -- Each case: the status, the Location, and the target the exchange is
      -- asked again at, or false where the redirect is refused. A Location of
      -- a query alone keeps the path that answered.
      for _, case in ipairs({ { 307, "/api/moved/token", "/api/moved/token" },
        { 308, "ORIGIN", "/api/moved/token" }, { 307, "?step=2", "/api/auth/token?step=2" },
        { 307, "OTHER", false }, { 302, "/api/moved/token", false },
        { 307, "/api/auth/token", false } }) do
        local res, base, location, seen = against_origins(case[1], case[2],
          { redirect = "same-origin" })
        local mine, exchanged = {}, 0
        for _, r in ipairs(seen) do
          if r.where == "other" then
            elsewhere = elsewhere + 1
          elseif r.path == "/api/auth/token" then
            exchanged = exchanged + 1
          else
            mine[#mine + 1] = r.method .. " " .. r.path .. " " .. r.body
          end
        end

        local message = tostring(res and res.err)
        local want = "token exchange failed: " .. case[1] .. " from " .. base .. "/auth/token"
        if case[3] and res and res.ok == true and #mine == 2
          and mine[1] == "POST " .. case[3] .. sent then
          followed = followed + 1
        elseif not case[3] and #mine == 0 and message:find(want, 1, true) then
          refused = refused + 1
        else
          wrong[#wrong + 1] = case[1] .. " to " .. location .. ": " .. message .. " " ..
            table.concat(mine, "; ")
        end
        if case[2] == "/api/auth/token" then looped = exchanged end
      end

      print("\nsecrets: exchange opt-in followed " .. followed .. " redirect(s) on its own origin, " ..
        "refused " .. refused .. ", " .. elsewhere .. " elsewhere")

      assert.are.equal(0, elsewhere, "the exchange reached another origin")
      assert.are.same({}, wrong)
      assert.are.equal(3, followed)
      assert.are.equal(3, refused)
      -- A redirect to itself stops at the hop limit.
      assert.are.equal(6, looped)
    end)

    -- The client-credentials grant: a form body, the client's own Basic
    -- credentials, and the token renewed on a refusal or once its life is
    -- spent.
    it("the client credentials grant", function()
      local CLIENTID = "CLIENT01"
      -- Each half is form-encoded before the pair is joined: the colon, the
      -- slash and the space must not reach the Basic value as they are.
      local CLIENTSECRET = "S3CR:ET/01 x"
      local PAIR = "CLIENT01:S3CR%3AET%2F01+x"
      local GRANT = "grant_type=client_credentials"
      local seen = { refreshed = 0, refusal = 0, expiry = 0, getonly = 0 }

      -- A store of its own, so the options the caller set do not carry the pair.
      local store = custom_provider(function(name)
        if name == "client.id" then return CLIENTID end
        if name == "client.secret" then return CLIENTSECRET end
        return nil
      end, "client")

      local function grant_client(w, xextra, providers, sdkextra)
        local exchange = { active = true, grant = "client_credentials" }
        for k, v in pairs(xextra or {}) do exchange[k] = v end
        local sdkopts = {
          feature = { secrets = { active = true, providers = providers or { store }, exchange = exchange } },
        }
        for k, v in pairs(sdkextra or {}) do sdkopts[k] = v end
        return secrets_client(w, sdkopts)
      end

      -- Every refresh was the grant: this form body, and the client's own
      -- Basic credentials.
      local function granted(w, body, basic, what)
        for _, t in ipairs(w.token()) do
          assert.are.equal("application/x-www-form-urlencoded", t.ctype, what .. ": form-encoded")
          assert.are.equal("Basic " .. base64(basic), t.authz, what .. ": the client's Basic credentials")
          assert.are.equal(body, t.body, what .. ": the form body")
          assert.are.equal("manual", t.redirect, what .. ": no redirect followed")
        end
        seen.refreshed = seen.refreshed + #w.token()
      end

      -- A value as a form body carries it.
      local function form(s)
        return (string.gsub(string.gsub(s, "[^%w%*%-%._ ]", function(c)
          return string.format("%%%02X", string.byte(c))
        end), " ", "+"))
      end

      local w = make_wire()
      local res = grant_client(w, nil, nil, { client = { scope = "payments:read accounts" } })
        :direct({ path = "/probe" })
      assert.is_true(res.ok, tostring(res.err))
      assert.are.equal(1, #w.token())
      granted(w, GRANT .. "&scope=payments%3Aread+accounts", PAIR, "with a scope")
      assert_credential(w.api()[1].auth, "ACCESS01")

      w = make_wire({ expires = 3600 })
      local client = grant_client(w)
      client:direct({ path = "/probe" })
      client:direct({ path = "/next" })
      assert.are.equal(1, #w.token(), "a token still in its life is not refreshed")
      granted(w, GRANT, PAIR, "without a scope")
      assert_credential(w.api()[2].auth, "ACCESS01")

      -- The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
      local function explicit() return { id = "EXPLICITID01", secret = "EXPLICITSECRET01" } end
      local met = runner.set_of(runner.at_path({ client = explicit(), base = "http://secrets.test/api" }))
      local exchange
      for _, s in ipairs(met and type(met.scheme) == "table" and met.scheme or {}) do
        if type(s) == "table" and s.exchange ~= nil then exchange = s.exchange break end
      end
      local xurl = exchange and exchange.url
      local xpath = type(xurl) == "string"
        and string.gsub(string.match(xurl, "^%a[%w+.-]*://[^/?#]*(/[^?#]*)") or "", "^/+", "") or ""
      w = make_wire(xpath ~= "" and { path = xpath } or nil)
      client = grant_client(w, nil, nil, { client = explicit() })
      res = client:direct({ path = "/probe" })
      assert.is_true(res.ok, tostring(res.err))
      assert.are.equal(1, #w.token(), "explicit options: one refresh")
      if xurl ~= nil then
        assert.are.equal(xurl, w.token()[1].url, "explicit options: the declared exchange")
      end
      local scope = (exchange and exchange.scope ~= nil) and "&scope=" .. form(exchange.scope) or ""
      granted(w, GRANT .. scope, "EXPLICITID01:EXPLICITSECRET01", "explicit options")
      assert.are.equal("EXPLICITID01",
        secrets_feature_of(client):sekreto():getfrom("options", "client.id"))

      w = make_wire({ apistatus = { 401, 200 } })
      res = grant_client(w):direct({ path = "/probe" })
      assert.is_true(res.ok, tostring(res.err))
      assert.are.equal(2, #w.token(), "a refusal refreshes the token")
      assert.are.equal(2, #w.api(), "the request is retried")
      assert_credential(w.api()[2].auth, "ACCESS02")
      granted(w, GRANT, PAIR, "on a refusal")
      seen.refusal = #w.token() - 1

      w = make_wire({ expires = 1 })
      client = grant_client(w)
      client:direct({ path = "/probe" })
      local ok, socket = pcall(require, "socket")
      if ok and type(socket.sleep) == "function" then
        socket.sleep(1.1)
      else
        local target = os.clock() + 1.1
        while os.clock() < target do end
      end
      client:direct({ path = "/probe" })
      assert.are.equal(2, #w.token(), "an expired token is renewed before it is sent")
      assert.are.equal(2, #w.api(), "the renewal waits for no refusal")
      assert_credential(w.api()[2].auth, "ACCESS02")
      granted(w, GRANT, PAIR, "on expiry")
      seen.expiry = #w.token() - 1

      w = make_wire()
      res = grant_client(w, nil, { { kind = "memory", values = {} } }):direct({ path = "/probe" })
      assert.is_false(res.ok)
      assert.is_truthy(tostring(res.err):find("no client credentials: the provider chain has no " ..
        "'client.id', and " .. require("utility.option").feature_path("secrets", "exchange.clientid") ..
        " is unset", 1, true), tostring(res.err))
      assert.are.equal(0, #w.calls)

      -- No system.fetch: a supplied one is the caller's, and is not guarded.
      -- Nothing listens on port 9, so a refresh the guard let through fails
      -- there. Lua cannot set its own environment, so the test answers for
      -- os.getenv.
      local getenv = os.getenv
      os.getenv = function(name)
        if name == "VOXGIG_GETONLY_GUARD" then
          return "TRUE"
        end
        return getenv(name)
      end
      local passed, guarded = pcall(function()
        return grant_client(nil, nil, nil, { base = "http://127.0.0.1:9/api" }):direct({ path = "/probe" })
      end)
      os.getenv = getenv
      if not passed then
        error(guarded, 0)
      end
      assert.is_false(guarded.ok)
      assert.is_truthy(tostring(guarded.err):find("[GET-ONLY GUARD] blocked POST /api/auth/token", 1, true),
        tostring(guarded.err))
      seen.getonly = 1

      -- Refreshed, refused, and the second refresh fails: the refusal is the
      -- answer. Then the first refresh fails.
      w = make_wire({ apistatus = { 401 }, tokenfail = 2 })
      client = grant_client(w)
      local failed = client:direct({ path = "/probe" })
      assert.are.equal(2, #w.token())
      assert.is_false(failed.ok)
      local broken = grant_client(make_wire({ tokenfail = 1 })):direct({ path = "/probe" })
      assert.is_truthy(tostring(broken.err):find("token exchange failed: 500", 1, true), tostring(broken.err))

      local basic = base64(PAIR)
      local rootctx = secrets_feature_of(client)._rootctx
      local cleaned = rootctx.utility.clean(rootctx,
        "id " .. CLIENTID .. ", secret " .. CLIENTSECRET .. ", basic " .. basic)
      local options = require("dkjson").encode(client:options(), {
        exception = function() return "null" end,
      })
      local surfaces = { options, tostring(failed.err), tostring(broken.err), tostring(cleaned) }
      local leaks = 0
      for _, text in ipairs(surfaces) do
        for _, held in ipairs({ CLIENTID, CLIENTSECRET, basic }) do
          if text:find(held, 1, true) then
            leaks = leaks + 1
            break
          end
        end
      end
      assert.are.equal(0, leaks, "a client credential was carried out: " .. table.concat(surfaces, " | "))

      print("\nsecrets: client credentials grant refreshed " .. seen.refreshed .. " token(s), renewed " ..
        seen.refusal .. " on a refusal and " .. seen.expiry .. " on expiry, refused " ..
        seen.getonly .. " under GET-only, " .. leaks .. " leak(s)")
    end)

    it("test mode refreshes nothing", function()
      -- A LIVE construction (so the feature is installed through extend),
      -- switched to test mode before the first request: the wrapper runs
      -- before the mode block in the base fetcher, so the refresh is what
      -- test mode sees - and it must answer the deterministic fake token
      -- without touching the token endpoint.
      local w = make_wire()
      local client = exchange_client(w)
      local sf = secrets_feature_of(client)
      client.mode = "test"

      local res = client:direct({ path = "/probe" })
      assert.is_false(res.ok, "test mode must block the request itself")
      assert.are.equal("test-access_token", sf:credential())
      assert.are.equal(0, #w.token(), "test mode must not reach the token endpoint")
    end)
  end)

  -- With the feature active the auth step leaves no mark, since the
  -- credential is placed later, at the transport: a refusal reads as the
  -- server sent it.
  describe("refusal reads bare", function()

    calling("with the feature active a refusal reads bare", function()
      local seen = { resolved = 0, refreshed = 0, none = 0 }

      local function refused(w, feature)
        local client = secrets_client(w, { feature = feature })
        local before = #w.api()
        local _, err = drive_entity_op_until(client, "reached the transport",
          function() return before < #w.api() end)
        assert.is_table(err, "a 401 did not fail the operation")
        local msg = tostring(err.msg)
        assert.is_truthy(msg:match("request: 401: [^:]*$"), "expected a bare message, got: " .. msg)
      end

      local w = make_wire({ apistatus = { 401 } })
      refused(w, chain({ memory("BAREKEY01") }))
      assert_credential(w.api()[1].auth, "BAREKEY01")
      seen.resolved = seen.resolved + 1

      w = make_wire({ apistatus = { 401, 401 } })
      refused(w, chain({ { kind = "memory", values = { REFRESH_TOKEN = "BAREREFRESH01" } } },
        { name = "refresh_token", exchange = { active = true } }))
      assert.are.equal(2, #w.api(), "the refusal was not retried with a refreshed token")
      assert_credential(w.api()[2].auth, "ACCESS02")
      seen.refreshed = seen.refreshed + 1

      w = make_wire({ apistatus = { 401 } })
      refused(w, chain({ custom_provider(function() return nil end, "empty") }))
      assert.is_false(w.api()[1].has, "nothing resolved, yet a credential went out")
      seen.none = seen.none + 1

      print("\nsecrets: 401 bare with a resolved credential: " .. seen.resolved ..
        ", after a refresh: " .. seen.refreshed .. ", with none: " .. seen.none)
    end)
  end)

  describe("beside what the caller set", function()

    local STATES = { "option", "empty", "key", "token" }
    -- The scheme these clients send.
    local OWNED = { auth = { ["in"] = CREDIN, name = CREDNAME } }
    local WAYS = ways(OWNED, "OWN01")

    -- A refused client: the key as its option with the feature off, or the
    -- feature on with a chain that resolves nothing, the key, or a refresh token
    -- that gets one.
    local function chained(state, extra)
      local feature = chain({ { kind = "memory", values = {} } })
      if state == "option" then
        feature = { secrets = { active = false } }
        extra = spread(cred("HELDKEY01", "PASS01"), extra)
      elseif state == "key" then
        feature = chain({ memory("HELDKEY01") })
      elseif state == "token" then
        feature = chain({ { kind = "memory", values = { REFRESH_TOKEN = "REFRESH01" } } },
          { name = "refresh_token", exchange = { active = true } })
      end
      local w = make_wire({ apistatus = { 401 } })
      return w, secrets_client(w, spread({ feature = feature }, extra))
    end


    it("what a call passes itself goes out as passed, and a refusal of it refreshes no token", function()
      local own, kept = 0, 0
      for _, state in ipairs(STATES) do
        for _, way in ipairs(WAYS) do
          local label = state .. ", " .. shown(way)
          local w, client = chained(state)
          local calls = { { ctrl = way }, way }
          if CREDIN == "query" then
            calls = { { query = { [CREDNAME] = "OWN01" } }, { path = "/thing?" .. CREDNAME .. "=OWN01" } }
          end
          for _, call in ipairs(calls) do
            client:direct(spread({ path = "/thing" }, call))
          end
          -- A query argument is not the call's own.
          if CREDIN ~= "query" then
            operate(client, OWNED, { [CREDNAME] = "OWN01" })
          end
          assert.are.equal(0, #w.token(), label .. ": the tokens refreshed")
          assert.are.equal(CREDIN == "query" and 2 or 3, #w.api(), label .. ": the requests sent")
          for _, call in ipairs(w.api()) do
            own = own + 1
            assert.are.equal("OWN01", carried(call, OWNED), label)
            kept = kept + 1
          end
        end
      end
      print("\nsecrets: the call's own " .. CREDIN .. " kept on " .. kept .. " of " .. own .. " request(s)")
    end)


    it("what the client sets gives way to a credential the client holds and to nothing else", function()
      local sent, replaced, given = 0, 0, {}
      for i, way in ipairs(WAYS) do given[i] = { way } end
      -- A query argument does as the client's own parameter.
      if CREDIN == "query" then given[#given + 1] = { {}, { [CREDNAME] = "OWN01" } } end
      for _, off in ipairs({ false, true }) do
        for _, state in ipairs(STATES) do
          for _, case in ipairs(given) do
            local way, match = case[1], case[2]
            local label = (off and "auth off, " or "") .. state .. ", " .. shown({ way, match })
            local w, client = chained(state, spread(way, off and { auth = { active = false } } or nil))
            operate(client, OWNED, match)
            local held = not off and state ~= "empty"
            local refused = held and state == "token"
            assert.are.equal(refused and 2 or 0, #w.token(), label .. ": the tokens refreshed")
            assert.are.equal(refused and 2 or 1, #w.api(), label .. ": the requests sent")
            local pass = state == "option" and "PASS01" or ""
            for i, call in ipairs(w.api()) do
              local value = held and credential(refused and "ACCESS0" .. i or "HELDKEY01", pass) or "OWN01"
              assert.are.equal(value, carried(call, OWNED), label)
              if held then replaced = replaced + 1 else sent = sent + 1 end
            end
            if match ~= nil then assert.are.equal(not held, registered(client, "OWN01"), label) end
          end
        end
      end
      print("\nsecrets: the client's " .. CREDIN .. " sent on " .. sent .. " request(s), replaced on " .. replaced)
    end)


    -- A project may start cache for every client, which would answer the repeat.
    it("what the client sets goes out where an uncached chain stops answering", function()
      for _, way in ipairs(WAYS) do
        local value = "REVOCABLE01"
        local w = make_wire()
        local client = secrets_client(w, spread(way, {
          feature = spread({ cache = { active = false } },
            chain({ custom_provider(function(id) return id == CREDID and value or nil end, "revocable") },
              { cache = false })),
        }))
        operate(client, OWNED)
        value = nil
        operate(client, OWNED)
        operate(client, OWNED)
        local seen = {}
        for i, call in ipairs(w.api()) do seen[i] = carried(call, OWNED) end
        assert.are.same({ credential("REVOCABLE01"), "OWN01", "OWN01" }, seen, shown(way))
        assert.is_true(registered(client, "OWN01"), shown(way))
      end
    end)
  end)

  describe("sets", function()

    local seen = {
      records = 0, several = 0, basic = 0, signing = 0, first = 0, refresh = 0, credname = 0,
      given = 0, scope = 0, again = 0, beside = 0, gave = 0, alone = 0,
    }

    teardown(function()
      print("\nsecrets: sets asked the chain for " .. seen.records .. " record(s) of " .. seen.several ..
        " set(s) of several schemes, " .. seen.basic .. " Basic set(s) and " .. seen.signing ..
        " signing set(s), and spent the caller's token first in " .. seen.first .. " client set(s)")
      print("secrets: refresh sets asked the chain for the refresh token by its own id in " ..
        seen.refresh .. " set(s), and by the credential's name where that held none in " .. seen.credname)
      print("secrets: " .. seen.given .. " value(s) given in code reached their own scheme, " ..
        seen.scope .. " token request(s) carried their scheme's scope, and " .. seen.again ..
        " set(s) resolved in part were asked again")
      print("secrets: the caller's credential went out beside " .. seen.beside ..
        " set(s) resolved in part, gave way to " .. seen.gave .. " other set(s), and went out for " ..
        seen.alone .. " that resolved none")
    end)


    it("each record of a set of several schemes is asked of the chain by its own id", function()
      -- Records that meet as environment names are one key in a memory store.
      local set = nil
      for _, s in ipairs(SETS) do
        if set == nil and raw(s) and distinct(s) then set = s end
      end
      if set == nil then
        pending("no set of this SDK sends several schemes that each place a key")
        return
      end
      local ids = runner.set_ids(set)
      local values = {}
      for i, id in ipairs(ids) do values[id] = "CHAINED0" .. (i - 1) end
      local w = make_wire()
      local res = set_client(w, set, { providers = { store(values) } }):direct({ path = "/thing" })
      assert.is_true(res.ok, tostring(res.err))
      for _, scheme in ipairs(set.scheme) do
        local id = runner.slot_ids(scheme)[1]
        assert.are.equal(formed(scheme, values[id]), carried(w.api()[1], scheme), scheme.name)
      end
      seen.records = seen.records + #ids
      seen.several = seen.several + 1
    end)


    it("feature.secrets.name is refused where the chosen set asks for several records", function()
      local set = nil
      for _, s in ipairs(SETS) do
        if set == nil and #s.scheme > 1 then set = s end
      end
      if set == nil then
        pending("every set of this SDK holds one scheme")
        return
      end
      local ok, err = pcall(sdk.test, nil, runner.at_path({
        auth = { scheme = set.name },
        feature = { secrets = { active = true, providers = { store({}) }, name = "zzname" } },
      }))
      assert.is_false(ok, "feature.secrets.name was not refused")
      local msg = type(err) == "table" and tostring(err.msg) or tostring(err)
      assert.are.equal("secrets_name", type(err) == "table" and err.code or nil, msg)
      assert.is_truthy(msg:find("'" .. set.name .. "'", 1, true), msg)
    end)


    it("a Basic set asks the chain for its user and its password by their ids", function()
      local set = lone("basic")
      if set == nil then
        pending("no set of this SDK sends HTTP Basic alone")
        return
      end
      local scheme = set.scheme[1]
      local ids = runner.slot_ids(scheme)
      local w = make_wire()
      local res = set_client(w, set, { providers = { store({ [ids[1]] = "CHAINUSER01", [ids[2]] = "CHAINPASS01" }) } })
        :direct({ path = "/thing" })
      assert.is_true(res.ok, tostring(res.err))
      assert.are.equal(formed(scheme, base64("CHAINUSER01:CHAINPASS01")), carried(w.api()[1], scheme))
      seen.records = seen.records + 2
      seen.basic = seen.basic + 1
    end)


    it("the signer asks the chain for its key by each record's id", function()
      local set = lone("hmac")
      local features = require("config_shared")().feature
      if set == nil or type(features) ~= "table" or features.hmac == nil then
        pending("no set of this SDK signs alone with the hmac feature generated")
        return
      end
      local scheme = set.scheme[1]
      local ids = runner.slot_ids(scheme)
      local header = ascii.lower(type(scheme.hmac) == "table" and type(scheme.hmac.header) == "string"
        and scheme.hmac.header or "authorization")
      local signed = {}
      local function signed_by(opts)
        local sent = {}
        local fetch = function(_url, fetchdef)
          local headers = {}
          for k, v in pairs(type(fetchdef.headers) == "table" and fetchdef.headers or {}) do
            headers[ascii.lower(k)] = v
          end
          sent[#sent + 1] = headers
          return { status = 200, statusText = "OK", headers = { ["content-type"] = "application/json" },
            json = function() return {} end, body = "{}" }, nil
        end
        local function build(extend)
          local o = {}
          for k, v in pairs(opts) do o[k] = v end
          local feature = { hmac = { active = true } }
          for k, v in pairs(opts.feature or {}) do feature[k] = v end
          if features.test ~= nil then feature.test = { active = false } end
          o.test = { active = true }
          o.base = "http://sign.test"
          o.path = { prefix = "", suffix = "" }
          o.auth = { scheme = set.name }
          o.system = { fetch = fetch, now = 1664932648, nonce = "n0" }
          o.feature = feature
          if extend then o.extend = { SecretsFeature.new() } end
          return runner.extended_client(o)
        end
        local client = build(false)
        if opts.feature ~= nil and secrets_feature_of(client) == nil then client = build(true) end
        client:direct({ method = "GET", path = "/thing" })
        for _, headers in ipairs(sent) do signed[#signed + 1] = headers end
        return sent[1] ~= nil and sent[1][header] or nil
      end

      local given = signed_by(holding({ { ids[1], "SIGNID01" }, { ids[2], "SIGNSECRET01" } }))
      local chained = signed_by({ feature = { secrets = { active = true,
        providers = { store({ [ids[1]] = "SIGNID01", [ids[2]] = "SIGNSECRET01" }) } } } })
      -- With the exchange on, the set has no scheme to place a refreshed token:
      -- it refreshes none, and its request goes out signed as before.
      local xopts = holding({ { ids[1], "SIGNID01" }, { ids[2], "SIGNSECRET01" } })
      xopts.refresh = "REFRESH01"
      xopts.feature = { secrets = { active = true, exchange = { active = true } } }
      local exchanged = signed_by(xopts)
      assert.is_true(type(given) == "string" and given ~= "", "the signer signed nothing with its key given")
      assert.are.equal(given, chained)
      assert.are.equal(given, exchanged, "with the exchange on, the signing set did not sign as without it")
      local beside = 0
      for _, headers in ipairs(signed) do
        for name, value in pairs(headers) do
          local text = tostring(value)
          if name ~= header and (name == "authorization" or text:find("SIGNID01", 1, true) or
            text:find("SIGNSECRET01", 1, true) or text:find("ACCESS", 1, true)) then
            beside = beside + 1
          end
        end
      end
      assert.are.equal(3, #signed, "one signed request of each client")
      assert.are.equal(0, beside, "a header beside the signature carries a credential")
      print("\nsecrets: signed " .. #signed .. " request(s) in " .. header .. ", " .. beside ..
        " credential header(s) beside it")
      seen.records = seen.records + 2
      seen.signing = seen.signing + 1
    end)


    -- As the auth step has it for the options' own credentials: what the caller
    -- sets stands in for the scheme it names, and under the first set's name
    -- gives way to another set the chain resolves.
    it("what a caller sets beside a set the chain resolves", function()
      -- Where a scheme sends, and under what name, whatever a header's case.
      local function named(scheme)
        local where, name = place_of(scheme)
        return where .. ":" .. (where == "header" and ascii.lower(name) or name)
      end
      local first, taken = {}, {}
      for _, scheme in ipairs(SETS[1] ~= nil and SETS[1].scheme or {}) do
        if scheme.kind ~= "hmac" then
          first[#first + 1] = scheme
          taken[named(scheme)] = true
        end
      end
      local several, others = {}, {}
      for i, set in ipairs(SETS) do
        local keys, shares = distinct(set), false
        for _, scheme in ipairs(set.scheme) do
          if not RAWKINDS[scheme.kind] then keys = false end
          if taken[named(scheme)] then shares = true end
        end
        if keys and #set.scheme > 1 then several[#several + 1] = set end
        if keys and #first > 0 and i > 1 and not shares then others[#others + 1] = set end
      end
      if #several + #others == 0 then
        pending("no set of this SDK leaves a name for the caller to set")
        return
      end

      local function send(set, scheme, way, ids)
        local values = {}
        for _, id in ipairs(ids) do values[id] = "CHAINED01" end
        local w = make_wire()
        operate(set_client(w, set, { providers = { store(values) } }, way), scheme)
        assert.are.equal(1, #w.api(), set.name .. ": one request")
        return w.api()[1]
      end

      for _, set in ipairs(several) do
        for _, scheme in ipairs(set.scheme) do
          local rest, ids = {}, {}
          for _, other in ipairs(set.scheme) do
            if other ~= scheme then
              rest[#rest + 1] = other
              for _, id in ipairs(runner.slot_ids(other)) do ids[#ids + 1] = id end
            end
          end
          for _, way in ipairs(ways(scheme, "CALLER01")) do
            local label = set.name .. " with " .. shown(way)
            local call = send(set, scheme, way, ids)
            assert.are.equal("CALLER01", carried(call, scheme), label)
            for _, other in ipairs(rest) do
              assert.are.equal(formed(other, "CHAINED01"), carried(call, other), label .. ": " .. other.name)
            end
            seen.beside = seen.beside + 1
          end
        end
      end
      for _, set in ipairs(others) do
        for _, scheme in ipairs(first) do
          for _, way in ipairs(ways(scheme, "CALLER01")) do
            local label = set.name .. " with " .. shown(way)
            assert.is_nil(carried(send(set, scheme, way, runner.set_ids(set)), scheme), label .. " gives way")
            seen.gave = seen.gave + 1
            assert.are.equal("CALLER01", carried(send(set, scheme, way, {}), scheme),
              label .. " goes out where the set resolves nothing")
            seen.alone = seen.alone + 1
          end
        end
      end
    end)


    it("a client scheme spends the caller's token first, then refreshes with its declared exchange", function()
      local set = lone("client", function(scheme) return type(scheme.exchange) == "table" end)
      if set == nil then
        pending("no set of this SDK sends a client credentials scheme with a declared exchange")
        return
      end
      local scheme = set.scheme[1]
      local exchange = scheme.exchange
      local slot = scheme.slot
      local w = make_wire({ apistatus = { 401, 200 }, path = token_path(exchange) })
      local client = set_client(w, set, { providers = {}, exchange = { active = true } },
        spread({ base = "http://grant.test/api" },
          holding({ { slot.token, "CALLER01" }, { slot.id, "CLIENT01" }, { slot.secret, "SECRET01" } })))

      local res = client:direct({ path = "/thing" })

      assert.is_true(res.ok, tostring(res.err))
      local api = w.api()
      assert.are.equal(2, #api, "expected the refused request and its retry")
      assert.are.equal(formed(scheme, "CALLER01"), carried(api[1], scheme))
      assert.are.equal(formed(scheme, "ACCESS01"), carried(api[2], scheme))
      local refreshed = w.token()
      assert.are.equal(1, #refreshed, "expected one refresh, on the refusal")
      if type(exchange.url) == "string" then assert.are.equal(exchange.url, refreshed[1].url) end
      assert.is_truthy(tostring(refreshed[1].body):find("^grant_type=client_credentials"), tostring(refreshed[1].body))
      assert.are.equal("Basic " .. base64("CLIENT01:SECRET01"), refreshed[1].authz)
      seen.first = seen.first + 1
    end)


    it("a refresh scheme asks the chain for its refresh token by that record's id", function()
      local set = lone("refresh", function(scheme)
        return type(scheme.exchange) == "table" and type(scheme.slot) == "table" and type(scheme.slot.refresh) == "string"
      end)
      if set == nil then
        pending("no set of this SDK sends a refresh scheme with a declared exchange")
        return
      end
      local scheme = set.scheme[1]
      local exchange = scheme.exchange
      local slot = scheme.slot
      local field = type(exchange.request) == "string" and exchange.request or "refresh_token"
      local function refreshed_with(values)
        local w = make_wire({ apistatus = { 401, 200 }, path = token_path(exchange) })
        local res = set_client(w, set, { providers = { store(values) }, exchange = { active = true } },
          spread({ base = "http://grant.test/api" }, holding({ { slot.token, "CALLER01" } })))
          :direct({ path = "/thing" })
        assert.is_true(res.ok, tostring(res.err))
        local refreshed = w.token()
        assert.are.equal(1, #refreshed, "expected one refresh, on the refusal")
        local body = require("dkjson").decode(tostring(refreshed[1].body))
        return type(body) == "table" and body[field] or nil, w
      end

      local got, w = refreshed_with({ [slot.refresh] = "CHAINREFRESH01", [slot.token] = "WRONGREFRESH01" })
      assert.are.equal("CHAINREFRESH01", got)
      local api = w.api()
      assert.are.equal(2, #api, "expected the refused request and its retry")
      assert.are.equal(formed(scheme, "CALLER01"), carried(api[1], scheme))
      assert.are.equal(formed(scheme, "ACCESS01"), carried(api[2], scheme))
      seen.refresh = seen.refresh + 1

      -- Where the chain holds it under the credential's name alone, as 5.1.0
      -- asked for it, the exchange still finds it.
      assert.are.equal("OLDREFRESH01", (refreshed_with({ [slot.token] = "OLDREFRESH01" })))
      seen.credname = seen.credname + 1
    end)


    it("each value given in code reaches its own scheme where two records meet as environment names", function()
      local set = nil
      for _, s in ipairs(SETS) do
        if set == nil and raw(s) and not distinct(s) then set = s end
      end
      if set == nil then
        pending("no set of this SDK sends two keys whose records meet as environment names")
        return
      end
      local ids = runner.set_ids(set)
      local entries, given = {}, {}
      for i, id in ipairs(ids) do
        entries[#entries + 1] = { id, "GIVEN0" .. (i - 1) }
        given[id] = "GIVEN0" .. (i - 1)
      end
      local w = make_wire()
      local res = set_client(w, set, { providers = {} }, holding(entries)):direct({ path = "/thing" })
      assert.is_true(res.ok, tostring(res.err))
      for _, scheme in ipairs(set.scheme) do
        assert.are.equal(formed(scheme, given[runner.slot_ids(scheme)[1]]), carried(w.api()[1], scheme), scheme.name)
      end
      seen.given = seen.given + #ids
    end)


    it("each client scheme asks for its token with the scope its own exchange declares", function()
      local sets = {}
      for _, s in ipairs(SETS) do
        local scheme = s.scheme[1]
        if #s.scheme == 1 and scheme.kind == "client" and type(scheme.exchange) == "table"
          and type(scheme.exchange.scope) == "string" and scheme.exchange.scope ~= "" then
          sets[#sets + 1] = s
        end
      end
      if #sets == 0 then
        pending("no set of this SDK sends a client scheme whose exchange declares a scope")
        return
      end
      for _, set in ipairs(sets) do
        local scheme = set.scheme[1]
        local slot = scheme.slot
        local w = make_wire({ path = token_path(scheme.exchange) })
        local res = set_client(w, set, { providers = {}, exchange = { active = true } },
          spread({ base = "http://grant.test/api" },
            holding({ { slot.id, "CLIENT01" }, { slot.secret, "SECRET01" } }))):direct({ path = "/thing" })

        assert.is_true(res.ok, set.name .. ": " .. tostring(res.err))
        local refreshed = w.token()
        assert.are.equal(1, #refreshed, set.name .. ": expected one refresh")
        assert.are.equal(scheme.exchange.scope, form_field(refreshed[1].body, "scope"),
          set.name .. ": " .. tostring(refreshed[1].body))
        seen.scope = seen.scope + 1
      end
    end)


    it("a set the chain resolves in part is asked again on the next request", function()
      local sets = {}
      for _, s in ipairs(SETS) do
        local refreshes, keys = false, false
        for _, scheme in ipairs(s.scheme) do
          if REFRESHING[scheme.kind] and type(scheme.exchange) == "table" then refreshes = true end
          if RAWKINDS[scheme.kind] then keys = true end
        end
        if #s.scheme == 2 and refreshes and keys then sets[#sets + 1] = s end
      end
      if #sets == 0 then
        pending("no set of this SDK sends a key beside a scheme that refreshes its token")
        return
      end
      for _, set in ipairs(sets) do
        local refresher, key = nil, nil
        for _, scheme in ipairs(set.scheme) do
          if REFRESHING[scheme.kind] then refresher = scheme elseif RAWKINDS[scheme.kind] then key = scheme end
        end
        local keyid = runner.slot_ids(key)[1]
        local given = refresher.kind == "client"
          and { { refresher.slot.id, "CLIENT01" }, { refresher.slot.secret, "SECRET01" } }
          or { { refresher.slot.refresh, "REFRESH01" } }
        -- Lua cannot set an environment variable, so the key reaches the
        -- chain through a provider of the test's own between the requests.
        local late = nil
        local w = make_wire({ path = token_path(refresher.exchange) })
        local client = set_client(w, set, {
          providers = { custom_provider(function(name) return name == keyid and late or nil end, "late") },
          exchange = { active = true },
        }, spread({ base = "http://grant.test/api" }, holding(given)))

        local first = client:direct({ path = "/one" })
        late = "LATEKEY01"
        local second = client:direct({ path = "/two" })

        assert.is_true(first.ok, set.name .. ": " .. tostring(first.err))
        assert.is_true(second.ok, set.name .. ": " .. tostring(second.err))
        local api = w.api()
        assert.are.equal(2, #api, set.name .. ": expected two requests")
        assert.is_nil(carried(api[1], key), set.name)
        assert.are.equal(formed(key, "LATEKEY01"), carried(api[2], key), set.name .. ": the second request")
        assert.are.equal(formed(refresher, "ACCESS01"), carried(api[2], refresher), set.name)
        seen.again = seen.again + 1
      end
    end)
  end)
end)


-- Off by the config where it declares no auth, else by `auth.active`:
-- either way the feature places no credential, refreshes no token and retries
-- nothing.
describe("secrets with auth off", function()

  it("places no credential and refreshes no token", function()
    local declared = nil ~= runner.at_home(require("config_shared")().options or {}).auth
    local by = declared and "option" or "config"
    local secrets = { "OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01" }
    local function carries(call)
      if call.has then return true end
      for _, secret in ipairs(secrets) do
        if (call.url .. "\n" .. call.values):find(secret, 1, true) then return true end
      end
      return false
    end
    local sent, refreshed, unnamed = {}, 0, 0

    -- An unnamed exchange names its secret as with auth on, by the scheme's
    -- credential option, or not at all where the API declares no scheme.
    local refresh = { kind = "memory", values = { REFRESH_TOKEN = "OFFREFRESH01" } }
    local scenarios = {
      { "a key the chain resolves", {}, chain({ memory("OFFKEY01") }), { 200 } },
      { "an explicit credential", runner.credential("OFFKEY02"), { secrets = { active = true } }, { 200 } },
      { "a refusal", {},
        chain({ refresh }, { name = "refresh_token", exchange = { active = true } }), { 401 } },
      { "an unnamed refresh exchange", { refresh = "OFFREFRESH01" },
        chain({ refresh }, { exchange = { active = true } }), { 401 } },
      { "an unnamed client credentials exchange", { client = { id = "OFFKEY01", secret = "OFFKEY02" } },
        chain({ refresh }, { exchange = { active = true, grant = "client_credentials" } }), { 401 } },
    }

    for _, scenario in ipairs(scenarios) do
      local what, sdkopts, feature, statuses = table.unpack(scenario)
      local w = make_wire({ apistatus = statuses })
      local opts = { feature = feature }
      for k, v in pairs(sdkopts) do opts[k] = v end
      if declared then
        opts.auth = { active = false }
      end
      local client = secrets_client(w, opts)

      client:direct({ path = "/probe" })

      assert.are.equal(1, #w.api(), what .. ": a request was retried with auth off")
      assert.are.equal(0, #w.token(), what .. ": a token was refreshed with auth off")
      assert.is_false(carries(w.api()[1]), what .. ": a credential was sent with auth off")
      assert.is_nil(secrets_feature_of(client):credential(),
        what .. ": the feature resolved a credential with auth off")

      for _, call in ipairs(w.api()) do sent[#sent + 1] = call end
      refreshed = refreshed + #w.token()
      if what:find("an unnamed", 1, true) == 1 then unnamed = unnamed + 1 end
    end

    local carried = 0
    for _, call in ipairs(sent) do
      if carries(call) then carried = carried + 1 end
    end
    print("\nsecrets: auth off by " .. by .. ": " .. #sent .. " request(s), " ..
      carried .. " credential(s), " .. refreshed .. " token(s)")
    print("secrets: auth off with an unnamed exchange: " .. unnamed .. " client(s) built")
  end)
end)
