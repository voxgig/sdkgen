-- ProjectName SDK construction test
--
-- make_options over a config that declares a credential and its servers: a
-- client without the credential is refused unless exempt, a server is chosen
-- by name, and an option set as an earlier release set it is refused, naming
-- what to set now. Then a client built with no credential, outside test
-- mode, as this SDK's config describes it: created, with its one request
-- carrying none, unless the project requires the credential, when
-- construction is refused.

local sdk = require("project-name-_sdk")
local vs = require("utility.struct.struct")
local runner = require("test.runner")
local schema = require("schema")
local OPTION_EXTEND_RETIRED = schema.OPTION.extend.retired
local optionmod = require("utility.option")
local sha = require("utility.sha")
local config = require("config_shared")()
local BaseFeature = require("feature.base_feature")

local SCHEMES = type(config.schemes) == "table" and config.schemes or {}

-- The options the first scheme binds, a key or user first, and where this
-- SDK sets them: what a project requiring its credential lists.
local BOUND = runner.slot_ids(SCHEMES[1])
local BOUNDPATHS = {}
for i, id in ipairs(BOUND) do BOUNDPATHS[i] = runner.path_of(id) end

-- The config's options where the generator sets them.
local CONFIGURED = runner.at_home(type(config.options) == "table" and config.options or {})

-- Whether the config itself sets a credential the first scheme reads.
local KEYED = false
for _, id in ipairs(BOUND) do
  local val = runner.walk(CONFIGURED, id)
  if type(val) == "string" and val ~= "" then KEYED = true end
end

local AUTHOFF = "set " .. runner.path_of("auth.active") .. " to false"

-- A base of its own, so the client takes the first set, not a server's.
local KEYLESS_BASE = "https://keyless.example.test"

local function listed(node, key)
  return type(node) == "table" and type(node[key]) == "table" and node[key] or nil
end

-- The sets of schemes a client of this SDK chooses between, and the first.
local SETS = {}
for _, set in ipairs(listed(config, "sets") or {}) do
  if type(set) == "table" then SETS[#SETS + 1] = set end
end
local FIRST = SETS[1]

local function id_path(id)
  local entry = optionmod.OPTION[id]
  return type(entry) == "table" and entry.path or id
end

local function paths(ids)
  local out = {}
  for i, id in ipairs(ids or {}) do out[i] = id_path(id) end
  return out
end

local function schemes_of(set)
  local out = {}
  for _, scheme in ipairs(listed(set, "scheme") or {}) do
    if type(scheme) == "table" then out[#out + 1] = scheme end
  end
  return out
end

local function signing(schemes)
  for _, scheme in ipairs(schemes) do
    if scheme.kind == "hmac" then return true end
  end
  return false
end

-- What the first set is refused without, the options that set it, and whether
-- it signs, by path.
local PRIMARY = type(SCHEMES[1]) == "table" and SCHEMES[1] or nil
local FIRST_REQUIRED = FIRST ~= nil and paths(listed(FIRST, "credential"))
  or listed(PRIMARY, "credential") or listed(config, "credential") or {}
local FIRST_NEEDS = FIRST ~= nil and paths(listed(FIRST, "option"))
  or listed(PRIMARY, "needs") or listed(config, "needs") or {}
local FIRST_SIGNS = signing(FIRST ~= nil and schemes_of(FIRST) or { PRIMARY })

-- The active feature that resolves the credential, in these options.
local function resolver(options)
  for _, name in ipairs({ "secrets", "station" }) do
    if true == vs.getpath(options, runner.path_of("feature." .. name .. ".active")) then return name end
  end
  return nil
end

-- Why a config that starts such a feature leaves the keyless tests nothing to prove.
local function resolved()
  local name = resolver(sdk.new(runner.at_path({ base = KEYLESS_BASE, auth = { active = false } })):options())
  return name ~= nil and "keyless: skipped, the " .. name .. " feature resolves the credential" or nil
end


-- The options of each map, a later one's winning.
local function with(...)
  local out = {}
  for _, opts in ipairs({ ... }) do
    for k, v in pairs(opts) do out[k] = v end
  end
  return out
end

-- Auth switched off, as a caller switches it.
local function off()
  return { auth = { active = false } }
end

-- Options holding a value at each of these paths.
local function holding(paths, value)
  local opts = {}
  for _, path in ipairs(paths) do runner.place(opts, path, value) end
  return opts
end

local function message(err)
  return type(err) == "table" and tostring(err.msg) or tostring(err)
end

-- A header name in lower case, and with its first letter upper case.
local function spellings(name)
  local lower = string.lower(name)
  return { lower, string.upper(lower:sub(1, 1)) .. lower:sub(2) }
end

-- A request's headers as spelled.
local function spelled(fetchdef)
  local out = {}
  for k, v in pairs((fetchdef or {}).headers or {}) do out[tostring(k)] = tostring(v) end
  return out
end

-- The values a request carries under a header name, however it is spelled.
local function values_of(headers, name)
  local out = {}
  for k, v in pairs(headers) do
    if string.lower(k) == string.lower(name) then out[#out + 1] = v end
  end
  return out
end


-- The first of the servers the tests declare, by the name this SDK's own has
-- where it requires one.
local NAMED = schema.OPTION["server.name"].example or "production"

local CONFIG = {
  main = { name = "Probe" },
  feature = { secrets = {}, test = {} },
  options = runner.at_path({
    base = "https://{region}.api.example.test",
    server = { variable = { region = "eu" } },
  }),
  servers = {
    { name = NAMED, url = "https://{region}.api.example.test", variables = { region = "eu" } },
    { name = "sandbox", url = "https://sandbox.example.test" },
  },
  credential = BOUNDPATHS,
}

-- The same with station generated beside secrets.
local STATIONED = with(CONFIG, { feature = { secrets = {}, station = {}, test = {} } })

-- What station's adopt path passes where the SDK does not generate station.
local function station()
  local f = BaseFeature.new()
  f.name = "station"
  return f
end

-- The options make_options makes of these under a config, each at its path.
local function made(options, cfg)
  local client = sdk.test(nil, nil)
  local utility = client:get_utility()
  local ctx = utility.make_context({ options = options, config = cfg or CONFIG }, nil)
  ctx.client = client
  ctx.utility = utility
  return utility.make_options(ctx), ctx
end

-- Set where the test writes them, as the generator places them, unless given as
-- they stand. A base or a scheme filled in here would replace the config's.
local function construct(options, cfg, given)
  local opts, ctx = made(given and options
    or runner.filled(runner.as_given(options), runner.path_of("base"), runner.path_of("auth.scheme")), cfg)
  return runner.at_home(opts), ctx
end

-- The error construction fails with, and its message.
local function refusal(options, cfg, given)
  local ok, err = pcall(construct, options, cfg, given)
  if ok then return nil, "" end
  return err, message(err)
end

local function refused(options, code, label, words, cfg, given)
  local err, msg = refusal(options, cfg, given)
  assert.is_not_nil(err, label .. ": construction succeeded")
  assert.are.equal(code, type(err) == "table" and err.code or nil, label .. ": " .. msg)
  for _, word in ipairs(words or {}) do
    assert.is_truthy(string.find(msg, word, 1, true), label .. ": " .. word .. " is not in: " .. msg)
  end
end


describe("construction", function()

  it("auth required", function()
    if #BOUND == 0 then
      pending("auth required: skipped, this SDK binds no credential")
      return
    end
    local named = table.concat(BOUNDPATHS, " and ") .. (#BOUND > 1 and " options" or " option")
    refused({}, "auth_required", "no credential", { "set the " .. named, AUTHOFF })
    if #BOUND > 1 then
      refused(holding({ BOUND[1] }, "k1"), "auth_required", "the first alone",
        { "set the " .. BOUNDPATHS[2] .. " option," })
      local empty = holding({ BOUND[1] }, "k1")
      runner.place(empty, BOUND[2], "")
      refused(empty, "auth_required", "an empty second", { "set the " .. BOUNDPATHS[2] .. " option," })
    end
    refused({ feature = { secrets = { active = false } } }, "auth_required", "secrets off")
    refused({ feature = { station = { active = false } } }, "auth_required", "station off")

    for _, case in ipairs({
      { holding(BOUND, "k1"), "the credential" },
      { off(), "auth switched off" },
      { { test = { active = true } }, "the test option" },
      { { feature = { test = { active = true } } }, "the test feature" },
      { { feature = { secrets = { active = true } } }, "the secrets feature" },
    }) do
      local ok, err = pcall(construct, case[1])
      assert.is_true(ok, "exempt: " .. case[2] .. ": " .. (ok and "" or message(err)))
    end
    refused({ clean = { values = { "credential" } } }, "auth_required", "a refusal, cleaned",
      { "requires a [redacted]" })
  end)


  -- Station places the credential at the transport, as secrets does: generated,
  -- or carried by an extend instance, which is how station adopts a client.
  it("an active station exempts it", function()
    if #BOUND == 0 then
      pending("station: skipped, this SDK binds no credential")
      return
    end
    local ok, err = pcall(construct, { feature = { station = { active = true } } }, STATIONED)
    assert.is_true(ok, "exempt: a generated station: " .. (ok and "" or message(err)))
    refused({ feature = { station = { active = false } } }, "auth_required", "a generated station off", nil,
      STATIONED)
    refused({ feature = { station = { active = true } } }, "feature_unknown", "station neither generated nor carried",
      { "no feature is named 'station'" })
    if OPTION_EXTEND_RETIRED == nil then
      ok, err = pcall(construct, { feature = { station = { active = true } }, extend = { station() } })
      assert.is_true(ok, "exempt: a carried station: " .. (ok and "" or message(err)))
    end
    assert.are.equal("station", resolver(runner.at_path({ feature = { station = { active = true } } })))
    assert.is_nil(resolver(runner.at_path({ feature = { station = { active = false } } })))
  end)


  it("server", function()
    for _, case in ipairs({
      { { server = { name = "sandbox" } }, "https://sandbox.example.test", "a name" },
      { { server = { name = NAMED } }, "https://eu.api.example.test", "a templated name" },
      { { server = { name = "sandbox" }, base = "http://localhost:9000" }, "http://localhost:9000",
        "base wins" },
      { {}, "https://eu.api.example.test", "no server" },
      { { server = { variable = { region = "us" } } }, "https://us.api.example.test", "its variables" },
    }) do
      assert.are.equal(case[2], construct(with(case[1], off())).base, "server: " .. case[3])
    end

    refused(with(off(), { server = { name = "prod" } }), "server_unknown", "an unknown server",
      { "'prod'", NAMED .. ", sandbox" })
    refused(with(off(), { server = { name = "prod" }, test = { active = true } }), "server_unknown",
      "an unknown server in test mode")
    refused(with(off(), { server = { name = 5 } }), "options_invalid", "a server name of another type",
      { runner.path_of("server.name") })

    -- A variable no one fills is refused, naming where to set it; test mode fills it.
    local edge = with(CONFIG, { servers = {
      { name = "edge", url = "https://{zone}.edge.example.test", variables = { zone = "" } },
    } })
    assert.are.equal("https://test-zone.edge.example.test",
      construct(with(off(), { server = { name = "edge" }, test = { active = true } }), edge).base)
    refused(with(off(), { server = { name = "edge" } }), "server_var_required",
      "a variable no one fills", {
        "Probe: the server variable 'zone' is required: the API base URL is " ..
          "'https://{zone}.edge.example.test' \u{2014} pass ",
        "{ zone: '...' } } } in the SDK options",
      }, edge)
  end)


  -- An option set where, or as, an earlier release set it is refused before
  -- validation, naming what to set now: each the option table records.
  it("an earlier option is refused", function()
    local entries = {}
    for id, entry in pairs(schema.OPTION) do
      local own = { id = id }
      for k, v in pairs(entry) do own[k] = v end
      entries[#entries + 1] = own
    end
    table.sort(entries, function(a, b) return a.id < b.id end)
    -- The paths are this SDK's own, so the options go as given.
    local function says(options, code, at, text, label)
      refused(options, code, label, { "Probe: the " .. at .. " option " .. text }, nil, true)
    end

    -- Where an option was set: each option now set from there, by path.
    local moved, wases = {}, {}
    for _, entry in ipairs(entries) do
      if entry.active == true then
        for _, was in ipairs(type(entry.was) == "table" and entry.was or {}) do
          if moved[was] == nil then
            moved[was] = {}
            wases[#wases + 1] = was
          end
          table.insert(moved[was], entry.path)
        end
      end
    end
    table.sort(wases)
    local shared = nil
    for _, was in ipairs(wases) do
      table.sort(moved[was])
      says(holding({ was }, "x1"), "option_moved", was,
        "has moved: set " .. table.concat(moved[was], " or ") .. " instead", "moved: " .. was)
      if shared == nil and #moved[was] > 1 then shared = was end
    end
    print("moved: " .. (shared ~= nil and shared .. " names " .. table.concat(moved[shared], " and ")
      or "no earlier path names two options"))

    for _, entry in ipairs(entries) do
      if entry.retired ~= nil then
        says(holding({ entry.path }, "x1"), "option_retired", entry.path,
          "is retired: " .. tostring(entry.retired), "retired: " .. entry.path)
      end
    end

    -- A credential no scheme reads, at its path or a former path no active
    -- option lists, with the reason of the first such option by id.
    local unused, unread = {}, {}
    for _, entry in ipairs(entries) do
      if entry.unused ~= nil then
        local paths = { entry.path }
        for _, was in ipairs(type(entry.was) == "table" and entry.was or {}) do paths[#paths + 1] = was end
        for _, at in ipairs(paths) do
          if moved[at] == nil and unused[at] == nil then
            unused[at] = tostring(entry.unused)
            unread[#unread + 1] = at
          end
        end
      end
    end
    table.sort(unread)
    for _, at in ipairs(unread) do
      says(holding({ at }, "x1"), "option_unused", at, "is not used: " .. unused[at], "unused: " .. at)
    end
    print("unused: " .. (#unread > 0 and table.concat(unread, ", ") or "no option goes unread"))

    -- A value of the kind each option took before: a lua table holds no nil,
    -- so the null a caller writes is false.
    local former = {
      null = false, string = "one,2", number = 20, boolean = true,
      list = setmetatable({ "one" }, { __jsontype = "array" }), map = { zz = "x1" },
    }
    for _, entry in ipairs(entries) do
      local earlier = entry.earlier
      if type(earlier) == "table" then
        says(holding({ earlier.at }, former[earlier.from]), earlier.code, earlier.at, earlier.text,
          "earlier: " .. earlier.at .. " as a " .. earlier.from)
      end
    end
  end)


  -- Either switch puts the client in test mode, the mock transport included
  -- unless the caller switched it off.
  it("test.active", function()
    local opts, ctx = construct(with(off(), { test = { active = true } }))
    assert.is_true(optionmod.option(ctx, optionmod.DERIVED.testmode) == true, "test mode")
    assert.is_true(runner.walk(opts, "feature.test.active") == true, "the test feature is not on")
    opts = construct(with(off(), { test = { active = true }, feature = { test = { active = false } } }))
    assert.is_true(runner.walk(opts, "feature.test.active") == false,
      "the test feature the caller switched off is on")

    if type(config.feature) ~= "table" or config.feature.test == nil then
      return
    end
    local client = sdk.new(runner.at_path(with(off(), { test = { active = true } })))
    local carried = false
    for _, f in ipairs(client.features or {}) do
      if f:get_name() == "test" then carried = true end
    end
    assert.is_true(carried, "the client carries no test feature")
  end)


  -- A list replaces its default whole: a merge by index would keep the
  -- default's tail.
  it("a list replaces its default", function()
    assert.are.same({ "get" }, construct(with(off(), { allow = { method = { "get" } } })).allow.method)
    assert.are.same({ "k" }, construct(with(off(), { clean = { keys = { "k" } } })).clean.keys)
    local cfg = with(CONFIG, { options = with(CONFIG.options,
      runner.as_given({ allow = { method = { "GET", "POST", "PUT" } } })) })
    assert.are.same({ "DELETE" },
      construct(with(off(), { allow = { method = { "DELETE" } } }), cfg).allow.method)
    assert.are.same({ "GET", "POST", "PUT" }, construct(off(), cfg).allow.method)
  end)


  -- Each map an option with a default sits in: an empty one is filled, and a
  -- value of another kind is refused, never replaced by the defaults. So is one
  -- in place of the feature map that test mode switches the mock on in.
  it("refuses a value given where an option takes a map", function()
    local typed, seen, maps = {}, {}, {}
    for _, entry in ipairs(optionmod.ENTRIES) do
      if entry.active == true and entry.default ~= nil then
        typed[#typed + 1] = entry
        local keys = {}
        for key in string.gmatch(entry.path, "[^.]+") do keys[#keys + 1] = key end
        for i = 1, #keys - 1 do
          local path = table.concat(keys, ".", 1, i)
          if not seen[path] then
            seen[path] = true
            maps[#maps + 1] = path
          end
        end
      end
    end
    table.sort(maps)
    assert.is_true(#maps > 0, "this SDK's table has no option with a default inside a map")

    for _, path in ipairs(maps) do
      local given = {}
      runner.place(given, path, {})
      runner.place(given, runner.path_of("auth.active"), false)
      local out = made(given)
      for _, entry in ipairs(typed) do
        if string.sub(entry.path, 1, #path + 1) == path .. "." then
          assert.are.same(entry.default, runner.walk(out, entry.path), entry.path)
        end
      end
    end

    local cases = {}
    for _, path in ipairs(maps) do
      for _, value in ipairs({ 123, "x" }) do
        local opts = {}
        runner.place(opts, path, value)
        cases[#cases + 1] = { path .. " as " .. tostring(value), opts }
      end
    end
    for _, path in ipairs({ optionmod.OPTION.feature.path, runner.path_of("feature.test") }) do
      local opts = {}
      runner.place(opts, path, 5)
      runner.place(opts, optionmod.OPTION["test.active"].path, true)
      cases[#cases + 1] = { path .. " as 5 in test mode", opts }
    end
    for _, case in ipairs(cases) do
      local ok, err = pcall(made, case[2])
      assert.is_false(ok, case[1] .. ": construction succeeded")
      assert.are.equal("options_invalid", type(err) == "table" and err.code or nil,
        case[1] .. ": " .. message(err))
    end
    print("construction: refused " .. #cases .. " value(s) given where a map is expected")
  end)


  -- Each scheme a set sends alone, placing a credential, sends it through the
  -- options its slots bind, wherever this SDK sets them, and none with auth off.
  it("binding", function()
    local function seen(options)
      local req = nil
      local opts = with({
        base = "https://binding.example.test",
        utility = {
          fetcher = function(_ctx, fullurl, fetchdef)
            local headers = {}
            for k, v in pairs((fetchdef or {}).headers or {}) do
              headers[string.lower(tostring(k))] = tostring(v)
            end
            req = { url = tostring(fullurl), headers = headers }
            return { status = 200, statusText = "OK", headers = {},
              json = function() return {} end, body = "{}" }, nil
          end,
        },
      }, options)
      local res = sdk.new(runner.at_path(opts)):direct({ path = "/binding", method = "GET" })
      if type(res) ~= "table" or res.ok ~= true or req == nil then
        return "no request"
      end
      local parts = { req.url }
      local names = {}
      for name in pairs(req.headers) do names[#names + 1] = name end
      table.sort(names)
      for _, name in ipairs(names) do parts[#parts + 1] = name .. "=" .. req.headers[name] end
      return table.concat(parts, " ")
    end

    local kinds = {}
    for _, set in ipairs(SETS) do
      local alone = schemes_of(set)
      local scheme = #alone == 1 and alone[1] or {}
      local slot = type(scheme.slot) == "table" and scheme.slot or {}
      local user = slot.key or slot.token or slot.user
      if (scheme.kind == "apikey" or scheme.kind == "bearer" or scheme.kind == "basic") and user ~= nil then
        local options = (scheme.name or "") == "" and {} or { auth = { scheme = scheme.name } }
        runner.place(options, user, "BIND01")
        if slot.pass ~= nil then runner.place(options, slot.pass, "PASS01") end
        local value = scheme.kind == "basic" and sha.base64("BIND01:PASS01") or "BIND01"
        local text = seen(options)
        assert.is_truthy(string.find(text, value, 1, true),
          "the " .. scheme.name .. " scheme sends no credential: " .. text)
        local offopts = with(options, { auth = with(options.auth or {}, { active = false }) })
        local offtext = seen(offopts)
        assert.is_falsy(string.find(offtext, "BIND01", 1, true) or string.find(offtext, value, 1, true),
          "the " .. scheme.name .. " scheme sends a credential with auth off: " .. offtext)
        kinds[#kinds + 1] = scheme.kind
      end
    end
    if #kinds == 0 then
      pending("binding: skipped, this SDK declares no scheme placing a credential that a set sends alone")
      return
    end
    print("binding: sent through " .. table.concat(kinds, ", "))
  end)


  it("keyless", function()
    local credential = FIRST_REQUIRED
    local placing = {}
    for _, scheme in ipairs(FIRST ~= nil and schemes_of(FIRST)
      or { { auth = type(CONFIGURED.auth) == "table" and CONFIGURED.auth or {} } }) do
      if scheme.kind ~= "hmac" then placing[#placing + 1] = scheme end
    end
    if FIRST_SIGNS then
      pending("keyless: skipped, the first scheme signs, which the hmac feature does")
      return
    end
    local why = resolved()
    if why ~= nil then
      pending(why)
      return
    end
    if KEYED then
      pending("keyless: skipped, this SDK's config sets a credential")
      return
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
      local msg = message(err)
      assert.are.equal("auth_required", type(err) == "table" and err.code or nil, msg)
      for _, name in ipairs(credential) do
        assert.is_truthy(string.find(msg, name, 1, true), name .. ": " .. msg)
      end
      assert.is_truthy(string.find(msg, AUTHOFF, 1, true), msg)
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
    for _, scheme in ipairs(placing) do
      local auth = type(scheme.auth) == "table" and scheme.auth or {}
      local name = type(auth.name) == "string" and auth.name or ""
      local where = type(auth["in"]) == "string" and auth["in"] ~= "" and auth["in"] or "header"
      for _, header in ipairs({ "authorization", "cookie", where == "header" and string.lower(name) or "" }) do
        if header ~= "" then
          assert.is_nil(req.headers[header], header .. " was sent: " .. seen)
        end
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
    end
    for _, value in pairs(req.headers) do
      local lower = string.lower(value)
      assert.is_falsy(lower:find("^basic%f[^%w_]") or lower:find("^bearer%f[^%w_]"),
        "a credential header was sent: " .. seen)
    end
    print("keyless: sent 1 request, no credential")
  end)


  -- The keyless client's request answered 401, through the steps an operation
  -- takes from its point to its response: the error names the options the
  -- scheme takes that the client has not set, and only those. With auth
  -- switched off it says that, and with a credential it reads as it always has.
  it("keyless 401", function()
    local credential = FIRST_REQUIRED
    local needs = FIRST_NEEDS
    if FIRST_SIGNS then
      pending("keyless: skipped, the first scheme signs, which the hmac feature does")
      return
    end
    local why = resolved()
    if why ~= nil then
      pending(why)
      return
    end
    if KEYED then
      pending("keyless: skipped, this SDK's config sets a credential")
      return
    end

    -- The headers the transport was given last, as spelled.
    local given = {}
    local fetcher = function(_ctx, _fullurl, fetchdef)
      given = spelled(fetchdef)
      return { status = 401, statusText = "Unauthorized", headers = { ["content-type"] = "application/json" },
        json = function() return {} end, body = "{}" }, nil
    end
    local point = { parts = {}, args = { params = {} }, params = {}, alias = {}, transform = {} }

    local function answer(set)
      local client = sdk.new(runner.at_path(with({ base = KEYLESS_BASE, utility = { fetcher = fetcher } }, set)))
      local utility = client:get_utility()
      local ctx = utility.make_context({ opname = "list", point = point }, client:get_root_ctx())
      for _, step in ipairs({ utility.make_spec, utility.make_request, utility.make_response }) do
        local _, err = step(ctx)
        if err ~= nil then
          error(err)
        end
      end
      local err = ctx.result ~= nil and ctx.result.err or nil
      local msg = message(err)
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
        local set = {}
        for i = 2, #needs do set[#set + 1] = needs[i] end
        assert.are.equal(bare .. unset({ needs[1] }), answer(holding(set, "k1")))
        print("keyless: 401 with " .. table.concat(set, " and ") .. " set names " .. needs[1])
      end
    end
    if #needs > 0 then
      assert.are.equal(bare .. ": auth is switched off for this client", answer(off()))
      print("keyless: 401 with auth off says so")
    end
    local keys = #needs > 0 and holding(needs, "k1") or runner.credential("k1")
    local keyed = answer(keys)
    assert.are.equal(bare, keyed)
    print("keyless: 401 with a credential reads " .. keyed)
    -- Station places the credential after the auth step, which leaves no mark.
    if OPTION_EXTEND_RETIRED == nil and (type(config.feature) ~= "table" or config.feature.station == nil) then
      assert.are.equal(bare, answer({ feature = { station = { active = true } }, extend = { station() } }))
      print("keyless: 401 with station active reads bare")
    end
    if #credential > 0 then
      return
    end

    -- The caller's own header under the scheme's name, in lower case and with
    -- its first letter upper case: it goes out where the client places no
    -- credential and gives way to the one it places, one header either way, and
    -- the refusal names no option. A set of several schemes has no one name.
    local first = FIRST ~= nil and schemes_of(FIRST) or {}
    local lone = FIRST == nil or #first == 1
    local auth = (first[1] ~= nil and type(first[1].auth) == "table" and first[1].auth)
      or (type(CONFIGURED.auth) == "table" and CONFIGURED.auth or {})
    -- The config omits the name where it is the default.
    local lower = type(auth.name) == "string" and string.lower(auth.name) or (#needs > 0 and "authorization" or "")
    local where = type(auth["in"]) == "string" and auth["in"] ~= "" and auth["in"] or "header"
    if not lone or where ~= "header" or lower == "" then
      print("keyless: 401 with the caller's own header: none, the scheme places no header")
      return
    end
    local sent, replaced, read = 0, 0, 0
    for _, own in ipairs(spellings(lower)) do
      for _, case in ipairs({ { "no credential", {} }, { "auth off", off() }, { "a credential", keys } }) do
        local label = own .. " with " .. case[1]
        local said = answer(with({ headers = { [own] = "OWN01" } }, case[2]))
        local values = values_of(given, lower)
        assert.are.equal(1, #values, label .. ": the headers sent under one name")
        if case[1] == "a credential" then
          assert.are_not.equal("OWN01", values[1], label .. ": the caller's went out")
          replaced = replaced + 1
        else
          assert.are.equal("OWN01", values[1], label)
          sent = sent + 1
        end
        assert.are.equal(bare, said, label)
        read = read + 1
      end
    end
    print("keyless: 401 with the caller's own header: sent " .. sent .. ", replaced " .. replaced ..
      ", bare " .. read)
  end)


  -- A client outside test mode has to set a required option, and one of a
  -- feature's only where it turns the feature on, however it does.
  it("a required option", function()
    local required, names, seen = {}, {}, { test = true }
    for _, entry in ipairs(optionmod.ENTRIES) do
      if entry.required == true then
        required[#required + 1] = entry
        if entry.feature ~= nil and not seen[entry.feature] then
          seen[entry.feature] = true
          names[#names + 1] = entry.feature
        end
      end
    end
    if #required == 0 then
      print("required: skipped, this SDK requires no option")
      return
    end
    local make_config = require("config")
    local function at(name) return runner.path_of("feature." .. name .. ".active") end
    local function given(on, testmode)
      local opts = runner.as_given(with(off(), { base = "https://required.example.test" }))
      for _, name in ipairs(on) do runner.place(opts, at(name), true) end
      if testmode then runner.place(opts, optionmod.OPTION["test.active"].path, true) end
      return opts
    end
    -- The config as a model that turns the feature on leaves it.
    local function switched(name)
      local cfg = make_config()
      local inside = runner.path_of("feature") .. "." .. name .. "."
      local path = at(name)
      runner.place(cfg, string.sub(path, 1, #inside) == inside
        and "feature." .. name .. ".options." .. string.sub(path, #inside + 1) or "options." .. path, true)
      return cfg
    end

    -- A test client is refused for none, and shows which start with no value.
    local held, starts = made(given(names, true), make_config()), made(given({}, true), make_config())
    local unset, own = {}, {}
    for _, entry in ipairs(required) do
      local val = runner.walk(held, entry.path)
      if val == nil or val == "" then unset[#unset + 1] = entry end
    end
    for _, name in ipairs(names) do
      if runner.walk(starts, at(name)) == true then own[#own + 1] = name end
    end

    local count = { refused = 0, created = 0 }
    local function judge(options, cfg, on)
      local want = nil
      for _, entry in ipairs(unset) do
        local needed = entry.feature == nil
        for _, name in ipairs(on) do needed = needed or name == entry.feature end
        if want == nil and needed then want = entry end
      end
      local ok, err = pcall(made, options, cfg)
      if want == nil then
        assert.is_true(ok, "a client that needs no required option: " .. message(err))
        count.created = count.created + 1
        return
      end
      assert.is_false(ok, "a client without " .. want.path .. " was created")
      assert.are.equal("option_required", type(err) == "table" and err.code or nil, message(err))
      local says = ": the " .. want.path .. " option is required"
      assert.are.equal(says, string.sub(err.msg, -#says), err.msg)
      count.refused = count.refused + 1
    end

    judge(given({}), make_config(), own)
    for _, name in ipairs(names) do
      local others = {}
      for _, each in ipairs(own) do
        if each ~= name then others[#others + 1] = each end
      end
      local on = { name, table.unpack(others) }
      local function without()
        local opts = given({})
        runner.place(opts, at(name), false)
        return opts
      end
      judge(given({ name }), make_config(), on)
      judge(given({}), switched(name), on)
      judge(without(), make_config(), others)
      judge(without(), switched(name), others)
      if at(name) == runner.path_of("feature") .. "." .. name .. ".active" then
        local opts = given({})
        runner.place(opts, runner.path_of("feature"), { { name = name, active = true } }, true)
        judge(opts, make_config(), on)
      end
    end
    print("required: refused " .. count.refused .. " client(s), created " .. count.created
      .. " with its feature off")
  end)

  -- A required option is unset when it is nil or empty, as in ts: false is
  -- a value.
  it("a required option given false is set", function()
    local entry = optionmod.OPTION["clean.active"]
    local was = entry.required
    entry.required = true
    local ok, err = pcall(sdk.new, runner.at_path(with(off(), { base = KEYLESS_BASE,
      clean = { active = false } })))
    entry.required = was
    assert.is_true(ok, "construction refused: " ..
      tostring(type(err) == "table" and (err.code or err.message) or err))
  end)

  -- A variable no server of any model declares, so none fills it.
  it("refuses an unfillable server variable", function()
    local templated = "https://{zzregion}.api.example.test"
    local ok, err = pcall(sdk.new, runner.at_path(with(off(), { base = templated })))
    assert.is_false(ok)
    assert.are.equal("server_var_required", type(err) == "table" and err.code or tostring(err))
    assert.is_truthy(string.find(err.msg, "the server variable 'zzregion' is required", 1, true))
    assert.is_truthy(string.find(err.msg, templated, 1, true))
    -- The URL it quotes can carry userinfo, so the refusal is cleaned.
    ok, err = pcall(sdk.new, runner.at_path(with(off(), {
      base = "https://probe:ZZPASS7@{zzregion}.api.example.test", clean = { values = { "ZZPASS7" } } })))
    assert.is_false(ok)
    assert.are.equal("server_var_required", type(err) == "table" and err.code or tostring(err))
    assert.is_nil(string.find(tostring(err) .. err.msg .. err:to_json(), "ZZPASS7", 1, true))
    local client = sdk.test(nil, runner.at_path({ base = templated }))
    assert.are.equal("https://test-zzregion.api.example.test",
      vs.getpath(client:options(), runner.path_of("base")))
  end)

  it("refuses an invalid option", function()
    local ok, err = pcall(sdk.new, runner.at_path(with(off(), { base = { zz = "ZZVALUE1" } })))
    assert.is_false(ok)
    assert.are.equal("options_invalid", type(err) == "table" and err.code or tostring(err))
    assert.is_truthy(string.find(err.msg, runner.path_of("base"), 1, true))
    assert.is_truthy(string.find(err.msg, "ZZVALUE1", 1, true))
    -- The credential where this SDK binds one, else a value registered as secret.
    local given = #BOUND > 0 and holding({ BOUND[1] }, "ZZSECRET1")
      or { clean = { values = { "ZZSECRET1" } } }
    ok, err = pcall(sdk.new, runner.at_path(with(off(), given, { base = { zz = "ZZSECRET1" } })))
    assert.is_false(ok)
    assert.are.equal("options_invalid", type(err) == "table" and err.code or tostring(err))
    assert.is_nil(string.find(tostring(err) .. err.msg .. err:to_json(), "ZZSECRET1", 1, true))
  end)

  -- The client reads its options once, from a map of its own that options()
  -- copies on each call. Its options and its root context's take no new map,
  -- and a write into either, at any depth, changes no request.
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
    local client = sdk.new(runner.at_path(with(off(), { base = KEYLESS_BASE,
      headers = { ["x-probe-a"] = "1" }, utility = { fetcher = fetcher } })))
    local function call()
      local res = client:direct({ path = "/probe", method = "GET" })
      assert.is_true(res.ok == true, "the request failed: " .. tostring(res.err))
    end

    call()
    vs.getpath(client:options(), runner.path_of("headers"))["x-probe-b"] = "2"
    call()
    assert.is_nil((vs.getpath(client:options(), runner.path_of("headers")) or {})["x-probe-b"],
      "a write stayed in the client options")
    local written = "https://written.example.test"
    vs.setpath(client:options(), runner.path_of("base"), written)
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
    local held = vs.getpath(client:options(), runner.path_of("headers")) or {}
    local probes = {}
    for k in pairs(held) do
      if tostring(k):sub(1, 8) == "x-probe-" then
        probes[#probes + 1] = tostring(k)
      end
    end
    assert.are.same({ "x-probe-a" }, probes)
    assert.are.equal(KEYLESS_BASE, vs.getpath(client:options(), runner.path_of("base")))
  end)


  -- The options a client of this SDK's own config makes, where the generator
  -- sets each. A base of its own leaves the set to the caller and the values.
  local function chose(options)
    return (construct(with({ base = KEYLESS_BASE }, options), config))
  end

  local function chosen_set(options)
    local opts = chose(options)
    return type(opts.auth) == "table" and opts.auth.scheme or nil
  end

  local function refused_by(options, code, label, words)
    refused(with({ base = KEYLESS_BASE }, options), code, label, words, config)
  end

  local function has_feature(name)
    return type(config.feature) == "table" and config.feature[name] ~= nil
  end

  -- A value for each option a set's schemes read, and the signer on where the
  -- set signs and this SDK carries it.
  local function keys_of(set)
    local keys = holding(paths(runner.set_ids(set)), "v1")
    if signing(schemes_of(set)) and has_feature("hmac") then
      runner.place(keys, runner.path_of("feature.hmac.active"), true)
    end
    return keys
  end

  -- The options with the secrets and station features off, where this SDK carries
  -- them: a model that switches one on exempts every client from the refusal.
  local function quietly(options)
    for _, name in ipairs({ "secrets", "station" }) do
      if has_feature(name) then
        runner.place(options, runner.path_of("feature." .. name .. ".active"), false)
      end
    end
    return options
  end

  -- Whether a client of a set can be built outside test mode.
  local function buildable(set)
    return not signing(schemes_of(set)) or has_feature("hmac") or #(listed(set, "credential") or {}) == 0
  end

  -- The message a request answered 401 fails with, for a client of these
  -- options, and the headers it carried as spelled.
  local function answer_401(options)
    local given = {}
    local fetcher = function(_ctx, _fullurl, fetchdef)
      given = spelled(fetchdef)
      return { status = 401, statusText = "Unauthorized", headers = { ["content-type"] = "application/json" },
        json = function() return {} end, body = "{}" }, nil
    end
    local client = sdk.new(runner.at_path(with({ base = KEYLESS_BASE, utility = { fetcher = fetcher } }, options)))
    local utility = client:get_utility()
    local point = { parts = {}, args = { params = {} }, params = {}, alias = {}, transform = {} }
    local ctx = utility.make_context({ opname = "list", point = point }, client:get_root_ctx())
    for _, step in ipairs({ utility.make_spec, utility.make_request, utility.make_response }) do
      local _, err = step(ctx)
      if err ~= nil then
        error(err)
      end
    end
    assert.are.equal(401, ctx.result ~= nil and ctx.result.status or nil)
    return message(ctx.result.err), given
  end


  -- A set is named by its schemes' declared names joined by +, in any order; a
  -- set of one scheme by that name, or by a kind no other scheme has. A name no
  -- set sends alone, an unknown name and a shared kind are refused, listing the sets.
  it("auth.scheme names a set", function()
    local named = {}
    for _, set in ipairs(SETS) do
      if (set.name or "") ~= "" and buildable(set) then named[#named + 1] = set end
    end
    if #named == 0 then
      pending("sets: this SDK declares no named set")
      return
    end
    local schemes, seen = {}, {}
    for _, set in ipairs(SETS) do
      for _, scheme in ipairs(schemes_of(set)) do
        if not seen[scheme.name or ""] then
          seen[scheme.name or ""] = true
          schemes[#schemes + 1] = scheme
        end
      end
    end
    local function count(kind)
      local n = 0
      for _, scheme in ipairs(schemes) do
        if scheme.kind == kind then n = n + 1 end
      end
      return n
    end
    local function declared(name)
      for _, scheme in ipairs(schemes) do
        if scheme.name == name then return true end
      end
      return false
    end
    local bykind = 0
    for _, set in ipairs(named) do
      local names = {}
      for _, scheme in ipairs(schemes_of(set)) do names[#names + 1] = scheme.name end
      local reversed = {}
      for i = #names, 1, -1 do reversed[#reversed + 1] = names[i] end
      for _, name in ipairs({ set.name, table.concat(reversed, "+") }) do
        assert.are.equal(set.name, chosen_set(with(keys_of(set), { auth = { scheme = name } })),
          "sets: '" .. name .. "' names the set")
      end
      local kind = schemes_of(set)[1].kind
      if #names == 1 and count(kind) == 1 and not declared(kind) then
        assert.are.equal(set.name, chosen_set(with(keys_of(set), { auth = { scheme = kind } })),
          "sets: the kind '" .. kind .. "' names the set")
        bykind = bykind + 1
      end
    end
    local setnames = {}
    for _, set in ipairs(SETS) do setnames[#setnames + 1] = set.name end
    refused_by({ auth = { scheme = "zznoset" } }, "scheme_unknown", "sets: an unknown name",
      { "'zznoset'", table.concat(setnames, ", ") })
    local alone = {}
    for _, set in ipairs(SETS) do
      local list = schemes_of(set)
      if #list == 1 then alone[list[1].name] = true end
    end
    local inner = nil
    for _, scheme in ipairs(schemes) do
      if inner == nil and not alone[scheme.name] then inner = scheme end
    end
    if inner ~= nil then
      local holder = nil
      for _, set in ipairs(SETS) do
        for _, scheme in ipairs(schemes_of(set)) do
          if holder == nil and scheme.name == inner.name then holder = set end
        end
      end
      refused_by({ auth = { scheme = inner.name } }, "scheme_unknown", "sets: a scheme no set sends alone",
        { "'" .. inner.name .. "'", holder.name })
    end
    local shared = nil
    for _, scheme in ipairs(schemes) do
      if shared == nil and count(scheme.kind) > 1 and not declared(scheme.kind) then shared = scheme.kind end
    end
    if shared ~= nil then
      refused_by({ auth = { scheme = shared } }, "scheme_ambiguous", "sets: a shared kind", { "'" .. shared .. "'" })
    end
    print("sets: named " .. #named .. " set(s), " .. bykind .. " by kind, refused " ..
      (1 + (inner ~= nil and 1 or 0) + (shared ~= nil and 1 or 0)) .. " name(s)")
  end)


  -- With none named, the server in use names the set; else the first set whose
  -- every option has a value; else the first, sent with what it has.
  it("with no set named, the first whose every option has a value", function()
    local usable = {}
    for _, set in ipairs(SETS) do
      if buildable(set) then usable[#usable + 1] = set end
    end
    if #SETS < 2 or #usable < 2 then
      pending("sets: this SDK declares one set")
      return
    end
    local met = 0
    for _, set in ipairs(usable) do
      local given = {}
      for _, id in ipairs(runner.set_ids(set)) do given[id] = true end
      local expected = nil
      for _, other in ipairs(SETS) do
        local all = true
        for _, id in ipairs(runner.set_ids(other)) do
          if not given[id] then all = false end
        end
        if expected == nil and all then expected = other end
      end
      assert.are.equal(expected.name, chosen_set(keys_of(set)), "sets: the options of '" .. set.name .. "' choose a set")
      if expected == set then met = met + 1 end
    end
    assert.are.equal(FIRST.name, chosen_set({ test = { active = true } }), "sets: with no values, the first")
    local byserver = 0
    for _, server in ipairs(listed(config, "servers") or {}) do
      if type(server) == "table" and server.set ~= nil then
        local set = nil
        for _, other in ipairs(SETS) do
          if set == nil and other.name == server.set then set = other end
        end
        if set ~= nil and buildable(set) then
          assert.are.equal(set.name, chosen_set(with(keys_of(set), { server = { name = server.name } })),
            "sets: the server '" .. tostring(server.name) .. "' names its set")
          byserver = byserver + 1
        end
      end
    end
    print("sets: chose " .. met .. " of " .. #usable .. " set(s) by their values, " .. byserver .. " by the server")
  end)


  -- Where the project requires its credential, a client no set of which it can
  -- send is refused, naming every set that needs one, sets by or and options by
  -- and; a set the caller names is refused without its own options, by path.
  it("refuses a client that can send no set, naming each", function()
    local required = {}
    for _, set in ipairs(SETS) do
      if #(listed(set, "credential") or {}) > 0 then required[#required + 1] = set end
    end
    if #required == 0 or FIRST == nil or #(listed(FIRST, "credential") or {}) == 0 then
      pending("sets: this SDK's project requires no credential of its first set")
      return
    end
    local words
    if #required > 1 then
      local each = {}
      for i, set in ipairs(required) do
        local ids = {}
        for j, path in ipairs(paths(set.credential)) do ids[j] = "`" .. path .. "`" end
        each[i] = table.concat(ids, " and ")
      end
      words = "set " .. table.concat(each, ", or ")
    else
      words = "set the " .. table.concat(paths(FIRST.credential), " and ") .. " option"
    end
    refused_by(quietly({}), "auth_required", "sets: no set can be sent", { words, AUTHOFF })
    local named = 0
    for _, set in ipairs(required) do
      if (set.name or "") ~= "" and buildable(set) then
        refused_by(with(quietly({}), { auth = { scheme = set.name } }), "auth_required",
          "sets: '" .. set.name .. "' named without its options",
          { "set the " .. table.concat(paths(set.credential), " and ") .. " option" })
        local ok, err = pcall(chose, with(quietly(keys_of(set)), { auth = { scheme = set.name } }))
        assert.is_true(ok, "sets: '" .. set.name .. "' named with its options: " .. (ok and "" or message(err)))
        named = named + 1
      end
    end
    print("sets: refused naming " .. #required .. " set(s), and " .. named .. " named set(s) without their own options")
  end)


  -- auth.name and auth.prefix place the credential of a set of one scheme; a
  -- set of several places each where the API declares it, and refuses either.
  it("a set of several schemes takes no auth.name or auth.prefix", function()
    local several = {}
    for _, set in ipairs(SETS) do
      if #schemes_of(set) > 1 and buildable(set) then several[#several + 1] = set end
    end
    if #several == 0 then
      pending("sets: every set of this SDK holds one scheme")
      return
    end
    for _, set in ipairs(several) do
      for _, key in ipairs({ "name", "prefix" }) do
        refused_by(with(keys_of(set), { auth = { scheme = set.name, [key] = "zz" } }), "set_placement",
          "sets: auth." .. key .. " for '" .. set.name .. "'", { "'" .. set.name .. "'", runner.path_of("auth." .. key) })
      end
    end
    print("sets: refused auth.name and auth.prefix for " .. #several .. " set(s) of several schemes")
  end)


  -- What one request of a client of these options carried.
  local function sent_with(options)
    local seen = {}
    local fetcher = function(_ctx, fullurl, fetchdef)
      local headers = {}
      for k, v in pairs((fetchdef or {}).headers or {}) do
        headers[string.lower(tostring(k))] = tostring(v)
      end
      seen[#seen + 1] = { url = tostring(fullurl), headers = headers }
      return { status = 200, statusText = "OK", headers = {},
        json = function() return {} end, body = "{}" }, nil
    end
    local client = sdk.new(runner.at_path(with(options, { base = KEYLESS_BASE, utility = { fetcher = fetcher } })))
    local res = client:direct({ path = "/probe", method = "GET" })
    assert.is_true(type(res) == "table" and res.ok == true,
      "the request failed: " .. (type(res) == "table" and message(res.err) or tostring(res)))
    return seen[1] or { url = "", headers = {} }
  end

  -- What one request carries under a scheme, where that scheme places it.
  local function carried(wire, scheme)
    local auth = type(scheme.auth) == "table" and scheme.auth or {}
    local where = auth["in"] or "header"
    local name = tostring(auth.name or "Authorization")
    local function decoded(text)
      return (string.gsub(text, "%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
    end
    local found = {}
    if where == "query" then
      for pair in string.gmatch(string.match(wire.url, "%?(.*)$") or "", "[^&]+") do
        local key, val = string.match(pair, "^([^=]*)=?(.*)$")
        if name == decoded(key) then found[#found + 1] = decoded(val) end
      end
    elseif where == "cookie" then
      for piece in string.gmatch(wire.headers.cookie or "", "[^;]+") do
        local key, val = string.match(string.match(piece, "^%s*(.-)%s*$"), "^([^=]*)=?(.*)$")
        if name == key then found[#found + 1] = val end
      end
    elseif wire.headers[string.lower(name)] ~= nil then
      found[#found + 1] = wire.headers[string.lower(name)]
    end
    if #found == 0 then return nil end
    return table.concat(found, ", ")
  end

  local function formed(scheme, value)
    local auth = type(scheme.auth) == "table" and scheme.auth or {}
    local prefix = ""
    if (auth["in"] or "header") == "header" and type(auth.prefix) == "string" then prefix = auth.prefix end
    if prefix == "" then return value end
    return prefix .. " " .. value
  end

  -- With no feature placing it, each scheme of a set of several sends its own
  -- options where the API declares it, whether the set is named or chosen by
  -- its values.
  it("a set of several schemes places each credential where its scheme declares it", function()
    local placing = { apikey = true, bearer = true, basic = true }
    local several = {}
    for _, set in ipairs(SETS) do
      local schemes = schemes_of(set)
      local each = #schemes > 1
      for _, scheme in ipairs(schemes) do
        if not placing[scheme.kind or ""] then each = false end
      end
      if each then several[#several + 1] = set end
    end
    if #several == 0 then
      pending("sets: this SDK declares no set of several schemes that each place a credential")
      return
    end
    local count = 0
    for _, set in ipairs(several) do
      local schemes = schemes_of(set)
      local own = {}
      local keys = {}
      for i, scheme in ipairs(schemes) do
        own[i] = { "ZZSET" .. i .. "A", "ZZSET" .. i .. "B" }
        keys = with(keys, runner.credential(own[i][1], scheme.kind == "basic" and own[i][2] or nil, scheme))
      end
      local ways = { with(keys, { auth = { scheme = set.name } }) }
      if set.name == chosen_set(keys) then ways[#ways + 1] = keys end
      for _, options in ipairs(ways) do
        local wire = sent_with(quietly(options))
        for i, scheme in ipairs(schemes) do
          local value = scheme.kind == "basic" and sha.base64(own[i][1] .. ":" .. own[i][2]) or own[i][1]
          assert.are.equal(formed(scheme, value), carried(wire, scheme),
            set.name .. ": " .. tostring(scheme.name) .. ": " .. vs.jsonify(wire))
          count = count + 1
        end
      end
    end
    print("sets: placed " .. count .. " credential(s) of " .. #several ..
      " set(s) of several schemes, each where its scheme declares it")
  end)


  -- A client of these options, and the headers of its one request as spelled.
  local function headers_of(options, args)
    local seen = {}
    local fetcher = function(_ctx, _fullurl, fetchdef)
      seen[#seen + 1] = spelled(fetchdef)
      return { status = 200, statusText = "OK", headers = {},
        json = function() return {} end, body = "{}" }, nil
    end
    local client = sdk.new(runner.at_path(with(options, { base = KEYLESS_BASE, utility = { fetcher = fetcher } })))
    local res = client:direct(with({ path = "/probe", method = "GET" }, args or {}))
    assert.is_true(type(res) == "table" and res.ok == true,
      "the request failed: " .. (type(res) == "table" and message(res.err) or tostring(res)))
    assert.are.equal(1, #seen, "one request")
    return client, seen[1]
  end

  -- The header a scheme declares for its credential, else none.
  local function declared_header(scheme)
    local auth = type(scheme.auth) == "table" and scheme.auth or {}
    if scheme.kind == "hmac" or (auth["in"] or "header") ~= "header" then return "" end
    return auth.name or "Authorization"
  end

  local function headers_in(schemes)
    local out = {}
    for _, scheme in ipairs(schemes) do
      if declared_header(scheme) ~= "" then out[#out + 1] = declared_header(scheme) end
    end
    return out
  end

  local function carrying(headers, value)
    local out = {}
    for k, v in pairs(headers) do
      if string.find(v, value, 1, true) then out[k] = v end
    end
    return out
  end


  -- auth.name moves the credential of a set of one scheme. The caller's header
  -- under either name goes out where the client places none, and is a value to
  -- clean; both names give way to a credential the client places.
  it("a caller's header beside a renamed credential", function()
    local first = FIRST ~= nil and schemes_of(FIRST) or {}
    local declared = #first == 1 and declared_header(first[1]) or ""
    if declared == "" or KEYED then
      pending("renamed: skipped, the first set of this SDK places no one header a client could rename")
      return
    end
    local why = resolved()
    if why ~= nil then
      pending(why)
      return
    end
    local renamed = "X-App-Id"
    local without = { { auth = { name = renamed, active = false } } }
    if #FIRST_REQUIRED == 0 then without[2] = { auth = { name = renamed } } end
    local names = spellings(declared)
    for _, name in ipairs(spellings(renamed)) do names[#names + 1] = name end
    local sent, replaced = 0, 0
    for _, own in ipairs(names) do
      local headers = { [own] = "RENAMED01" }
      for _, options in ipairs(without) do
        local client, given = headers_of(with(options, { headers = headers }))
        assert.are.same(headers, carrying(given, "RENAMED01"), "renamed: " .. own .. " goes out as set")
        local cleaned = vs.jsonify(client:get_utility().clean(client:get_root_ctx(), { probe = "RENAMED01" }))
        assert.is_nil(string.find(cleaned, "RENAMED01", 1, true), "renamed: the value of " .. own .. " is one to clean")
        sent = sent + 1
      end
      local _, given = headers_of(with(holding(FIRST_NEEDS, "KEYED01"),
        { headers = headers, auth = { name = renamed } }))
      assert.are.same({}, carrying(given, "RENAMED01"), "renamed: " .. own .. " gives way to the credential")
      assert.are.equal(1, #values_of(given, renamed), "renamed: one credential goes out beside no " .. own)
      replaced = replaced + 1
    end
    print("renamed: the caller's header went out " .. sent .. " time(s) and gave way " .. replaced .. " time(s)")
  end)


  it("a client's header replaces the default of the same name", function()
    local names = {}
    for name in pairs(type(CONFIGURED.headers) == "table" and CONFIGURED.headers or {}) do
      names[#names + 1] = name
    end
    if #names == 0 then
      pending("this SDK sends no header by default")
      return
    end
    for _, name in ipairs(names) do
      for _, own in ipairs(spellings(name)) do
        local _, given = headers_of(with(off(), { headers = { [own] = "CLIENT01" } }))
        assert.are.same({ "CLIENT01" }, values_of(given, name), "the client's " .. own)
      end
    end
  end)


  -- And the credential the client would send there.
  it("a direct call's headers replace the client's of the same name", function()
    local first = FIRST ~= nil and schemes_of(FIRST) or {}
    local declared = headers_in({ first[1] })[1]
    local cases = { { "x-probe-a", off() } }
    if declared ~= nil then cases[2] = { declared, off() } end
    if declared ~= nil and #first == 1 then cases[3] = { declared, holding(FIRST_NEEDS, "KEYED01") } end
    for _, case in ipairs(cases) do
      local name = case[1]
      local lower, upper = table.unpack(spellings(name))
      for _, pair in ipairs({ { lower, upper }, { upper, lower } }) do
        local _, given = headers_of(with(case[2], { headers = { [pair[1]] = "CLIENT01" } }),
          { headers = { [pair[2]] = "CALL01" } })
        assert.are.same({ "CALL01" }, values_of(given, name),
          "the call's " .. pair[2] .. " beside the client's " .. pair[1])
      end
    end
  end)


  -- In a set of several, the caller's header stands in for the scheme it names
  -- and goes out beside the credentials of the others. Under the first set's
  -- name it gives way to another set, and goes out where that one sends nothing.
  it("a caller's header beside a set of schemes", function()
    local placing = { apikey = true, bearer = true, basic = true }
    local first = headers_in(FIRST ~= nil and schemes_of(FIRST) or {})
    local named = {}
    for _, name in ipairs(first) do named[string.lower(name)] = true end
    local several, others = {}, {}
    for _, set in ipairs(SETS) do
      local schemes = schemes_of(set)
      local raw, shares = #(listed(set, "credential") or {}) == 0, false
      for _, scheme in ipairs(schemes) do
        if not placing[scheme.kind or ""] then raw = false end
        if named[string.lower(declared_header(scheme))] then shares = true end
      end
      if raw and #schemes > 1 then several[#several + 1] = set end
      if raw and #first > 0 and set ~= FIRST and not shares then others[#others + 1] = set end
    end
    if #several + #others == 0 then
      pending("sets: skipped, no set of this SDK leaves a header for the caller to set")
      return
    end
    local why = resolved()
    if why ~= nil then
      pending(why)
      return
    end
    local function send(set, own, keys)
      return answer_401(with(keys, { auth = { scheme = set.name }, headers = { [own] = "CALLER01" } }))
    end

    local beside, dropped, kept = 0, 0, 0
    for _, set in ipairs(several) do
      for _, scheme in ipairs(schemes_of(set)) do
        local rest, keys = {}, {}
        for _, other in ipairs(schemes_of(set)) do
          if other ~= scheme then
            rest[#rest + 1] = other
            keys = with(keys, runner.credential("SETKEY01", nil, other))
          end
        end
        local name = declared_header(scheme)
        for _, own in ipairs(name ~= "" and spellings(name) or {}) do
          local label = "sets: '" .. set.name .. "' with " .. own
          local said, given = send(set, own, keys)
          assert.are.same({ "CALLER01" }, values_of(given, own), label)
          for _, theirs in ipairs(headers_in(rest)) do
            assert.are.equal(1, #values_of(given, theirs), label .. " sends its " .. theirs)
          end
          assert.are.equal("request: 401: Unauthorized", said, label)
          beside = beside + 1
        end
      end
    end
    for _, set in ipairs(others) do
      for _, name in ipairs(first) do
        for _, own in ipairs(spellings(name)) do
          local _, given = send(set, own, keys_of(set))
          assert.are.same({}, values_of(given, own), "sets: " .. own .. " beside '" .. set.name .. "'")
          dropped = dropped + 1
          _, given = send(set, own, {})
          assert.are.same({ "CALLER01" }, values_of(given, own),
            "sets: " .. own .. " where '" .. set.name .. "' sends nothing")
          kept = kept + 1
        end
      end
    end
    print("sets: the caller's header went out beside " .. beside .. " credential(s), gave way to " .. dropped ..
      " other set(s), and went out for " .. kept .. " that sent none")
  end)


  -- A set whose scheme needs a feature that is off, the signer or the secrets
  -- feature that buys a token the caller does not hold, constructs where the
  -- project does not require its credential, and a 401 to it names the feature.
  -- The caller's own header under the scheme's name goes out in its place.
  it("a 401 names the feature a set needs that is off", function()
    local needing = {}
    for _, set in ipairs(SETS) do
      local needs = false
      for _, scheme in ipairs(schemes_of(set)) do
        if scheme.feature ~= nil then needs = true end
      end
      if needs and (set.name or "") ~= "" then needing[#needing + 1] = set end
    end
    if #needing == 0 then
      pending("features: no set of this SDK needs a feature")
      return
    end
    local named, refusals, stood = 0, 0, 0
    for _, set in ipairs(needing) do
      local signs = signing(schemes_of(set))
      local keys = signs and holding(paths(runner.set_ids(set)), "v1") or {}
      local off = {}
      for _, scheme in ipairs(schemes_of(set)) do
        if scheme.feature ~= nil and has_feature(scheme.feature) then
          runner.place(off, runner.path_of("feature." .. scheme.feature .. ".active"), false)
        end
      end
      local options = with(keys, off, { auth = { scheme = set.name } })
      if #(listed(set, "credential") or {}) > 0 then
        refused_by(options, signs and "hmac_inactive" or "auth_required",
          "features: '" .. set.name .. "' with its feature off")
        refusals = refusals + 1
      else
        local said = answer_401(options)
        for _, scheme in ipairs(schemes_of(set)) do
          if scheme.feature ~= nil then
            assert.is_truthy(string.find(said, "the " .. scheme.feature .. " feature is not active", 1, true),
              "features: a 401 to '" .. set.name .. "' names the " .. scheme.feature .. " feature: " .. said)
          end
        end
        named = named + 1
        local schemes = schemes_of(set)
        local header = declared_header(schemes[1])
        if signs then header = type(schemes[1].hmac) == "table" and schemes[1].hmac.header or "" end
        for _, own in ipairs(#schemes == 1 and header ~= "" and spellings(header) or {}) do
          local bare, given = answer_401(with(options, { headers = { [own] = "CALLER01" } }))
          assert.are.equal("request: 401: Unauthorized", bare, "features: a 401 to the caller's " .. own)
          assert.are.same({ "CALLER01" }, values_of(given, own), "features: the caller's " .. own)
          stood = stood + 1
        end
      end
    end
    print("features: " .. named .. " set(s) constructed with a feature off and a 401 named it, " ..
      refusals .. " refused, the caller's header sent for one on " .. stood .. " request(s)")
  end)
end)
