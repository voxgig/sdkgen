-- ProjectName SDK construction test
--
-- A client built with no credential, outside test mode, as this SDK's config
-- describes it: created, with its one request carrying none, unless the
-- project requires the credential, when construction is refused.

local sdk = require("project-name-_sdk")
local vs = require("utility.struct.struct")
local runner = require("test.runner")
local config = require("config_shared")()

-- The config's options where the generator sets them.
local CONFIGURED = runner.at_home(type(config.options) == "table" and config.options or {})


-- A base of its own, so the client takes the first scheme, not a server's.
local KEYLESS_BASE = "https://keyless.example.test"


describe("construction", function()

  it("keyless", function()
    local options = CONFIGURED
    local schemes = type(config.schemes) == "table" and config.schemes or {}
    local scheme = type(schemes[1]) == "table" and schemes[1] or {}
    local credential = type(scheme.credential) == "table" and scheme.credential
      or (type(config.credential) == "table" and config.credential or {})
    local auth = type(scheme.auth) == "table" and scheme.auth
      or (type(options.auth) == "table" and options.auth or {})
    if scheme.kind == "hmac" then
      pending("keyless: skipped, the first scheme signs, which the hmac feature does")
      return
    end
    for _, name in ipairs({ "apikey", "secret" }) do
      if type(options[name]) == "string" and options[name] ~= "" then
        pending("keyless: skipped, this SDK's config sets a credential")
        return
      end
    end

    local sent = {}
    local opts = {
      base = KEYLESS_BASE,
      utility = {
        fetcher = function(_ctx, fullurl, fetchdef)
          local headers = {}
          for k, v in pairs((fetchdef or {}).headers or {}) do
            headers[string.lower(tostring(k))] = tostring(v)
          end
          table.insert(sent, { url = tostring(fullurl), headers = headers })
          return { status = 200, statusText = "OK", headers = {},
            json = function() return {} end, body = "{}" }, nil
        end,
      },
    }

    if #credential > 0 then
      local made, err = pcall(sdk.new, runner.at_path(opts))
      assert.is_false(made, "a client built without its credential was created")
      local msg = type(err) == "table" and tostring(err.msg) or tostring(err)
      assert.are.equal("auth_required", type(err) == "table" and err.code or nil, msg)
      for _, name in ipairs(credential) do
        assert.is_truthy(string.find(msg, name, 1, true), name .. ": " .. msg)
      end
      assert.is_truthy(string.find(msg, runner.path_of("auth") .. " = false", 1, true), msg)
      assert.are.equal(0, #sent, "a refused client sent a request")
      print("keyless: refused without " .. table.concat(credential, ", "))
      return
    end

    local res = sdk.new(runner.at_path(opts)):direct({ path = "/keyless", method = "GET" })
    assert.is_true(res.ok == true, "the request failed: " .. tostring(res.err))
    assert.are.equal(1, #sent, "one request")

    local req = sent[1]
    local parts = { req.url }
    for k, v in pairs(req.headers) do
      table.insert(parts, k .. "=" .. v)
    end
    local seen = table.concat(parts, " ")
    local name = type(auth.name) == "string" and auth.name or ""
    local where = type(auth["in"]) == "string" and auth["in"] ~= "" and auth["in"] or "header"
    for _, header in ipairs({ "authorization", "cookie", where == "header" and string.lower(name) or "" }) do
      if header ~= "" then
        assert.is_nil(req.headers[header], header .. " was sent: " .. seen)
      end
    end
    for _, value in pairs(req.headers) do
      local lower = string.lower(value)
      assert.is_falsy(lower:find("^basic%f[^%w_]") or lower:find("^bearer%f[^%w_]"),
        "a credential header was sent: " .. seen)
    end
    if where == "query" and name ~= "" then
      local query = string.match(req.url, "%?([^#]*)") or ""
      for pair in string.gmatch(query, "[^&]+") do
        local key = string.match(pair, "^([^=]*)"):gsub("%%(%x%x)", function(hex)
          return string.char(tonumber(hex, 16))
        end)
        assert.are_not.equal(name, key, "the credential parameter was sent: " .. seen)
      end
    end
    print("keyless: sent 1 request, no credential")
  end)


  -- The keyless client's request answered 401, through the steps an operation
  -- takes from its point to its response: the error names the options the
  -- scheme takes that the client has not set, and only those. With auth
  -- switched off it says that, and with a credential it reads as it always has.
  it("keyless 401", function()
    local options = CONFIGURED
    local schemes = type(config.schemes) == "table" and config.schemes or {}
    local scheme = type(schemes[1]) == "table" and schemes[1] or {}
    local credential = type(scheme.credential) == "table" and scheme.credential
      or (type(config.credential) == "table" and config.credential or {})
    local needs = type(scheme.needs) == "table" and scheme.needs
      or (type(config.needs) == "table" and config.needs or {})
    if scheme.kind == "hmac" then
      pending("keyless: skipped, the first scheme signs, which the hmac feature does")
      return
    end
    for _, name in ipairs({ "apikey", "secret" }) do
      if type(options[name]) == "string" and options[name] ~= "" then
        pending("keyless: skipped, this SDK's config sets a credential")
        return
      end
    end

    -- What the transport was given last, by lower-cased name.
    local given = {}
    local fetcher = function(_ctx, _fullurl, fetchdef)
      given = {}
      for k, v in pairs((fetchdef or {}).headers or {}) do
        given[string.lower(tostring(k))] = tostring(v)
      end
      return { status = 401, statusText = "Unauthorized", headers = { ["content-type"] = "application/json" },
        json = function() return {} end, body = "{}" }, nil
    end
    local point = { parts = {}, args = { params = {} }, params = {}, alias = {}, transform = {} }

    local function answer(set)
      local opts = { base = KEYLESS_BASE, utility = { fetcher = fetcher } }
      for key, val in pairs(set) do
        opts[key] = val
      end
      local client = sdk.new(runner.at_path(opts))
      local utility = client:get_utility()
      local ctx = utility.make_context({ opname = "list", point = point }, client:get_root_ctx())
      for _, step in ipairs({ utility.make_spec, utility.make_request, utility.make_response }) do
        local _, err = step(ctx)
        if err ~= nil then
          error(err)
        end
      end
      local err = ctx.result ~= nil and ctx.result.err or nil
      local msg = type(err) == "table" and tostring(err.msg) or tostring(err)
      assert.are.equal("request_status", type(err) == "table" and err.code or nil, msg)
      assert.are.equal(401, ctx.result.status)
      return msg
    end

    local bare = "request: 401: Unauthorized"
    local named = table.concat(needs, " and ")
    local function unset(names)
      return ": the " .. table.concat(names, " and ") .. (1 < #names and " options are" or " option is") .. " not set"
    end
    if #credential == 0 then
      assert.are.equal(#needs == 0 and bare or bare .. unset(needs), answer({}))
      print("keyless: 401 names " .. (#needs == 0 and "no option" or named))
      if 1 < #needs then
        local set, only = {}, {}
        for i = 2, #needs do
          set[#set + 1] = needs[i]
          only[runner.home_of(needs[i])] = "k1"
        end
        assert.are.equal(bare .. unset({ needs[1] }), answer(only))
        print("keyless: 401 with " .. table.concat(set, " and ") .. " set names " .. needs[1])
      end
    end
    if #needs > 0 then
      assert.are.equal(bare .. ": auth is switched off for this client",
        answer({ auth = false }))
      print("keyless: 401 with auth off says so")
    end
    local keys = {}
    for _, name in ipairs(#needs > 0 and needs or { runner.path_of("apikey") }) do
      keys[runner.home_of(name)] = "k1"
    end
    local keyed = answer(keys)
    assert.are.equal(bare, keyed)
    print("keyless: 401 with a credential reads " .. keyed)
    if #credential > 0 then
      return
    end

    -- The caller's own header under the scheme's name, its first letter upper
    -- case: where it went out, the refusal names no option.
    local auth = type(scheme.auth) == "table" and scheme.auth
      or (type(options.auth) == "table" and options.auth or {})
    -- The config omits the name where it is the default.
    local lower = type(auth.name) == "string" and string.lower(auth.name) or (#needs > 0 and "authorization" or "")
    local where = type(auth["in"]) == "string" and auth["in"] ~= "" and auth["in"] or "header"
    if where ~= "header" or lower == "" then
      print("keyless: 401 with the caller's own header: none, the scheme places no header")
      return
    end
    local own = string.upper(lower:sub(1, 1)) .. lower:sub(2)
    local sent, read, removed = 0, 0, 0
    for _, off in ipairs({ false, true }) do
      local set = { headers = { [own] = "OWN01" } }
      if off then
        set.auth = false
      end
      local said = answer(set)
      if given[lower] == "OWN01" then
        sent = sent + 1
        assert.are.equal(bare, said, own .. " went out, yet the refusal reads: " .. said)
        read = read + 1
      else
        removed = removed + 1
        assert.is_true(#needs == 0 or said:find(bare .. ": ", 1, true) == 1, said)
      end
    end
    print("keyless: 401 with the caller's own header: sent " .. sent .. ", bare " .. read ..
      (removed > 0 and ", removed " .. removed or ""))
  end)


  -- A required option is unset when it is nil or empty, as in ts: false is
  -- a value.
  it("a required option given false is set", function()
    local entry = require("utility.option").OPTION["clean.active"]
    local was = entry.required
    entry.required = true
    local ok, err = pcall(sdk.new, runner.at_path({ base = KEYLESS_BASE, auth = false,
      clean = { active = false } }))
    entry.required = was
    assert.is_true(ok, "construction refused: " ..
      tostring(type(err) == "table" and (err.code or err.message) or err))
  end)

  it("refuses an unfillable server variable", function()
    local templated = "https://{region}.api.example.test"
    local ok, err = pcall(sdk.new, runner.at_path({ base = templated, auth = false }))
    assert.is_false(ok)
    assert.are.equal("server_var_required", type(err) == "table" and err.code or tostring(err))
    assert.is_truthy(string.find(err.msg, "the server variable 'region' is required", 1, true))
    assert.is_truthy(string.find(err.msg, templated, 1, true))
    local client = sdk.test(nil, runner.at_path({ base = templated }))
    assert.are.equal("https://test-region.api.example.test",
      vs.getpath(client:options_map(), runner.path_of("base")))
  end)

  it("refuses an invalid option", function()
    local ok, err = pcall(sdk.new, runner.at_path({ auth = false, base = { zz = "ZZVALUE1" } }))
    assert.is_false(ok)
    assert.are.equal("options_invalid", type(err) == "table" and err.code or tostring(err))
    assert.is_truthy(string.find(err.msg, runner.path_of("base"), 1, true))
    assert.is_truthy(string.find(err.msg, "ZZVALUE1", 1, true))
    ok, err = pcall(sdk.new, runner.at_path({ apikey = "ZZSECRET1", base = { zz = "ZZSECRET1" } }))
    assert.is_false(ok)
    assert.are.equal("options_invalid", type(err) == "table" and err.code or tostring(err))
    assert.is_nil(string.find(tostring(err) .. err.msg .. err:to_json(), "ZZSECRET1", 1, true))
  end)

  -- The client reads its options once, from a map of its own that
  -- options_map and client.options copy on each read. Its options and its
  -- root context's take no new map, and a write into either, at any depth,
  -- changes no request.
  it("a write into the options changes no request", function()
    local sent = {}
    local fetcher = function(_ctx, fullurl, fetchdef)
      local probes = {}
      for k in pairs((fetchdef or {}).headers or {}) do
        local name = string.lower(tostring(k))
        if name:sub(1, 8) == "x-probe-" then
          probes[#probes + 1] = name
        end
      end
      table.sort(probes)
      local url = tostring(fullurl)
      sent[#sent + 1] = (url:sub(1, #KEYLESS_BASE) == KEYLESS_BASE and "base" or url) ..
        " " .. table.concat(probes, ",")
      return { status = 200, statusText = "OK", headers = {},
        json = function() return {} end, body = "{}" }, nil
    end
    local client = sdk.new(runner.at_path({ base = KEYLESS_BASE, auth = false,
      headers = { ["x-probe-a"] = "1" }, utility = { fetcher = fetcher } }))
    local function call()
      local res = client:direct({ path = "/probe", method = "GET" })
      assert.is_true(res.ok == true, "the request failed: " .. tostring(res.err))
    end

    call()
    vs.getpath(client.options, runner.path_of("headers"))["x-probe-b"] = "2"
    call()
    assert.is_nil((vs.getpath(client.options, runner.path_of("headers")) or {})["x-probe-b"],
      "a write stayed in the client options")
    local written = "https://written.example.test"
    vs.setpath(client.options, runner.path_of("base"), written)
    call()
    local root = client:get_root_ctx()
    vs.getpath(root.options, runner.path_of("headers"))["x-probe-d"] = "4"
    vs.setpath(root.options, runner.path_of("base"), written)
    call()
    local other = runner.at_path({ base = written, headers = { ["x-probe-c"] = "3" } })
    for _, holder in ipairs({ client, root }) do
      local ok, err = pcall(function() holder.options = other end)
      assert.is_false(ok, "the options took a new map")
      assert.is_truthy(string.find(tostring(err), "fixed at construction", 1, true), tostring(err))
    end
    call()
    assert.are.same({ "base x-probe-a", "base x-probe-a", "base x-probe-a", "base x-probe-a",
      "base x-probe-a" }, sent)
    local held = vs.getpath(client:options_map(), runner.path_of("headers")) or {}
    local probes = {}
    for k in pairs(held) do
      if tostring(k):sub(1, 8) == "x-probe-" then
        probes[#probes + 1] = tostring(k)
      end
    end
    assert.are.same({ "x-probe-a" }, probes)
    assert.are.equal(KEYLESS_BASE, vs.getpath(client:options_map(), runner.path_of("base")))
  end)
end)
