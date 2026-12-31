-- ProjectName SDK origin test: the API's credential goes to its own origins,
-- and a request to any other is built bare and sent bare. Two listeners
-- record every request they are sent; 127.0.0.1 and localhost differ as
-- hosts, so as origins.

local sdk = require("project-name-_sdk")
local json = require("dkjson")
local fetchermod = require("utility.fetcher")
local originmod = require("utility.origin")
local optionmod = require("utility.option")
local ascii = require("utility.ascii")
local binary = require("utility.binary")
local runner = require("test.runner")

local KEY = "APIKEY-canary-k4f8w2"
local BEARER = "BEARER-canary-b7d2x5"
local REFRESH = "REFRESH-canary-r3n6y8"
local REFRESHED = "REFRESHED-canary-t9q1z4"
local OPT = "OPTION-canary-o5h3j7"
local COOKIE = "COOKIE-canary-c2m8l6"
local HSECRET = "HMAC-secret-s6v4p9"
local STATED = "STATED-canary-l1k5m3"
local CAPSIG = "CAPSIG-p9o8i7u6y5"
local CAPKEY = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request"
local CAPTOKEN = "captok-7"

-- As a store signs a download, plain values beside the secret ones.
local SIGNED_LINK = "/file?X-Amz-Algorithm=HMAC-SHA256" ..
  "&X-Amz-Credential=CAPKEY-q1w2e3%2F20261230%2Feu-west-1%2Fs3%2Frequest&X-Amz-Expires=3600" ..
  "&X-Amz-SignedHeaders=host&X-Amz-Security-Token=" .. CAPTOKEN .. "&X-Amz-Signature=" .. CAPSIG ..
  "&response-content-type=application%2Foctet-stream" ..
  "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"

local CREDENTIAL_NAMES = { "authorization", "cookie", "x-api-key", "x-hmac" }

local CONFIG = require("config_shared")()

-- A format that signs into a header of its own.
local HMAC_SCHEME = {
  name = "hmac", kind = "hmac",
  slot = { id = "key.id", secret = "key.secret" },
  credential = { "key.id", "key.secret" },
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

-- The scheme a refreshed token goes to, beside the one that signs.
local BEARER_TOKEN = {
  name = "bearer", kind = "bearer",
  slot = { token = "token" },
  credential = { "token" },
  auth = { ["in"] = "header", name = "Authorization", prefix = "Bearer" },
}

local FILES_SERVER = {
  url = "https://eu.files.example.test/v1",
  template = "https://{region}.files.example.test/{version}",
  variables = { region = "eu", version = "v1" },
}


-- Both listeners in a second interpreter, Lua having no threads. Each request
-- is printed as a line of JSON before it is answered. The test's own requests
-- go below /~test/, where no API has a route: reset and move set the API's
-- state, unrecorded.
local SERVER = [==[
local socket = require("socket")
local json = require("dkjson")
local api = assert(socket.bind("127.0.0.1", 0))
local other = assert(socket.bind("127.0.0.1", 0))
local aport = select(2, api:getsockname())
local oport = select(2, other:getsockname())
local BASE = "http://127.0.0.1:" .. aport
local DECLARED = "http://127.0.0.1:" .. oport
local OTHERHOST = "http://localhost:" .. oport
local state = { guarded = 0, move = "" }
io.stdout:write(aport, " ", oport, "\n")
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

local function holds(full, headers, value)
  if string.find(full, value, 1, true) then return true end
  for _, v in pairs(headers) do
    if string.find(v, value, 1, true) then return true end
  end
  return false
end

local function route(where, full, headers)
  local path = string.match(full, "^[^?]*")
  local typed = { ["content-type"] = "application/json" }
  if where == "api" then
    if path == "/token" then
      return 200, typed, json.encode({ access_token = REFRESHED })
    elseif path == "/guarded" then
      -- The token a client holds before its first call there is spent.
      state.guarded = state.guarded + 1
      if 1 < state.guarded and holds(full, headers, REFRESHED) then
        return 200, typed, '{"ok":true}'
      end
      return 403, typed, "{}"
    elseif path == "/up" then
      return 307, { location = DECLARED .. "/landed" }, ""
    elseif path == "/up-other" then
      return 307, { location = OTHERHOST .. "/landed" }, ""
    elseif path == "/away-back" then
      return 307, { location = OTHERHOST .. "/back" }, ""
    elseif path == "/signed" then
      return 302, { location = OTHERHOST .. SIGNED_LINK }, ""
    elseif path == "/created" then
      typed.location = OTHERHOST .. SIGNED_LINK
      return 201, typed, '{"id":"c1"}'
    elseif path == "/home" or path == "/ok" or state.move == "" then
      return 200, typed, '{"ok":true}'
    end
    return 307, { location = state.move }, ""
  end
  if path == "/denied" then
    return 403, typed, "{}"
  elseif path == "/unauthorized" then
    return 401, typed, "{}"
  elseif path == "/hop" then
    return 302, { location = OTHERHOST .. "/landed" }, ""
  elseif path == "/hop-same" then
    return 302, { location = "/landed" }, ""
  elseif path == "/back" then
    return 307, { location = BASE .. "/home" }, ""
  end
  return 200, { ["content-type"] = "application/json", ["x-cost"] = "5" },
    '{"id":"landed","title":"Landed"}'
end

local function control(full)
  if full == "/~test/reset" then
    state.guarded = 0
    state.move = ""
    return true
  end
  local to = string.match(full, "^/~test/move%?to=(.*)$")
  if to ~= nil then
    state.move = to
    return true
  end
  return false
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
    method, full = method or "", full or ""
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
    local status, out, text = 200, { ["content-type"] = "application/json" }, "{}"
    local stop = false
    if where ~= "api" or not control(full) then
      io.stdout:write(json.encode({ where = where, origin = "http://" .. (headers.host or ""),
        method = method, url = full, headers = headers, body = body }), "\n")
      io.stdout:flush()
      stop = full == "/~test/stop"
      if full ~= "/~test/sync" and not stop then
        status, out, text = route(where, full, headers)
      end
    end
    if method == "HEAD" then text = "" end
    out["content-length"] = tostring(#text)
    out["connection"] = "close"
    local answer = { "HTTP/1.1 " .. status .. " X\r\n" }
    for k, v in pairs(out) do
      answer[#answer + 1] = k .. ": " .. v .. "\r\n"
    end
    sock:send(table.concat(answer) .. "\r\n" .. text)
    sock:close()
    if stop then break end
  end
end
]==]

local LISTENING = nil
local ARRIVALS = {}
local SIGNATURES = {}

local function listeners()
  if LISTENING ~= nil then
    return LISTENING
  end
  local first = 0
  while arg ~= nil and arg[first - 1] ~= nil do first = first - 1 end
  local lua = arg ~= nil and first < 0 and arg[first] or "lua"
  local script = os.tmpname()
  local f = assert(io.open(script, "w"))
  f:write(string.format("package.path = %q\npackage.cpath = %q\nlocal REFRESHED = %q\nlocal SIGNED_LINK = %q\n",
    package.path, package.cpath, REFRESHED, SIGNED_LINK), SERVER)
  f:close()
  local child = assert(io.popen(string.format("%q %q", lua, script)))
  local aport, oport = string.match(assert(child:read("*l"), "the listeners did not start"),
    "^(%d+) (%d+)$")
  LISTENING = {
    child = child, script = script, aport = tonumber(aport),
    api = "http://127.0.0.1:" .. aport,
    declared = "http://127.0.0.1:" .. oport,
    otherhost = "http://localhost:" .. oport,
  }
  return LISTENING
end

local function bases()
  return listeners()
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
  knock("/~test/sync")
  while true do
    local line = assert(listeners().child:read("*l"), "the listeners stopped")
    local arrival = json.decode(line)
    if arrival.url == "/~test/sync" then
      return
    end
    if arrival.where == "api" and arrival.headers["x-hmac"] ~= nil then
      SIGNATURES[#SIGNATURES + 1] = arrival.headers["x-hmac"]
    end
    ARRIVALS[#ARRIVALS + 1] = arrival
  end
end

local function reset()
  sync()
  ARRIVALS = {}
end

local function all()
  sync()
  local out = {}
  for i, a in ipairs(ARRIVALS) do
    out[i] = a
  end
  return out
end

local function at(where)
  local out = {}
  for _, a in ipairs(all()) do
    if a.where == where then
      out[#out + 1] = a
    end
  end
  return out
end

local function path_of(arrival)
  return string.match(arrival.url, "^[^?]*")
end

local function refreshed()
  local n = 0
  for _, a in ipairs(at("api")) do
    if path_of(a) == "/token" then
      n = n + 1
    end
  end
  return n
end

-- Where the API sends any request no route of its own answers.
local function move(url)
  knock("/~test/move?to=" .. url)
end

-- Wherever the config places the credential: a header, the query or the cookie.
local function holds(arrival, value)
  if string.find(arrival.url, value, 1, true) then
    return true
  end
  for _, v in pairs(arrival.headers) do
    if string.find(v, value, 1, true) then
      return true
    end
  end
  return false
end

-- Every canary a request to another origin must not carry, wherever it hides.
local function leaked(arrival)
  local lines = { arrival.url, arrival.body }
  for k, v in pairs(arrival.headers) do
    lines[#lines + 1] = k .. ": " .. v
  end
  local text = table.concat(lines, "\n")
  local canaries = { KEY, BEARER, REFRESH, REFRESHED, OPT, COOKIE, HSECRET }
  for _, s in ipairs(SIGNATURES) do
    canaries[#canaries + 1] = s
  end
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

local function copy(node)
  local out = {}
  for k, v in pairs(node or {}) do
    out[k] = v
  end
  return out
end

local function with(node, over)
  local out = copy(node)
  for k, v in pairs(over) do
    out[k] = v
  end
  return out
end

local function set_of(...)
  local schemes, names = { ... }, {}
  for i, s in ipairs(schemes) do
    names[i] = s.name
  end
  return { name = table.concat(names, "+"), scheme = schemes, option = {}, credential = {} }
end

-- A skipped case says why.
local function skipped(why)
  if why == nil then
    return false
  end
  pending("origin: " .. why)
  return true
end

local function without(name)
  return type(type(CONFIG.feature) == "table" and CONFIG.feature[name] or nil) ~= "table" and
    ("this SDK was generated without the " .. name .. " feature") or nil
end


-- A client as the generated constructor leaves it, with the context its
-- features were given.
local Stack = {}
Stack.__index = Stack

function Stack:ctx(point)
  return self.utility.make_context({ point = point }, self.rootctx)
end

function Stack:feature(name)
  for _, made in ipairs(self.client.features) do
    if made.name == name then
      return made
    end
  end
  error("no " .. name .. " feature")
end

function Stack:signed()
  return (self.client._hmac or {}).signed or 0
end

function Stack:attempts()
  return ((self.client._cost or {}).total or {}).attempts or 0
end

function Stack:cost_source()
  local last = (self.client._cost or {}).last
  return type(last) == "table" and last.source or nil
end


-- A client as the generated constructor leaves it: the options table, the
-- clean registry, the check of a bare request in front of the transport,
-- and the features' wrappers over it, in the order given.
local function stack(features, opts)
  opts = opts or {}
  -- The constructor is given each feature on; its options go to the init
  -- below, as a project's model would give them.
  local fmap = {}
  for _, entry in ipairs(features or {}) do
    local why = without(entry[1])
    if why ~= nil then
      return nil, why
    end
    fmap[entry[1]] = { active = true }
  end
  -- Auth is off where no feature supplies the credential, which this SDK may
  -- require, and on in the table the features read.
  local options = with({
    base = bases().api,
    headers = { ["x-opt"] = OPT, cookie = "origin-probe=" .. COOKIE },
    feature = fmap,
    auth = { active = fmap.secrets ~= nil },
  }, opts.options or {})
  local client = sdk.new(runner.at_path(runner.signed(options)))
  local utility = client:get_utility()
  utility.fetcher = originmod.bare_guard(opts.base or fetchermod.fetcher)

  local root = client:get_root_ctx()
  local optable = copy(root.optable)
  optable[optionmod.DERIVED.set.slot] = opts.set or set_of(HMAC_SCHEME)
  optable[optionmod.DERIVED.testmode.slot] = opts.testmode == true
  optable[optionmod.OPTION["auth.active"].slot] = true
  optable[optionmod.DERIVED.server.slot] = { base = true, variable = runner.walk(options, "server.variable") }
  optable[optionmod.OPTION["key.id"].slot] = KEY
  optable[optionmod.OPTION["key.secret"].slot] = HSECRET

  local rootctx = utility.make_context({ client = client, utility = utility, optable = optable }, root)
  for _, value in ipairs({ KEY, HSECRET, "origin-probe=" .. COOKIE }) do
    utility.clean_add(rootctx, value)
  end
  local made = setmetatable({ client = client, utility = utility, rootctx = rootctx }, Stack)
  for _, entry in ipairs(features or {}) do
    made:feature(entry[1]):init(rootctx, with({ active = true }, entry[2] or {}))
  end
  if opts.wrap ~= nil then
    utility.fetcher = opts.wrap(utility.fetcher)
  end
  return made
end

-- What the pipeline gives an API request before the transport.
local function api_headers()
  return { authorization = "Bearer " .. BEARER, ["x-api-key"] = KEY, ["x-opt"] = OPT,
    cookie = "origin-probe=" .. COOKIE }
end

local function stated_headers()
  return { ["content-type"] = "application/octet-stream", range = "bytes=0-9" }
end

local function response(status, headers)
  return { status = status, statusText = "X", headers = headers or {},
    json = function() return {} end, body = "{}" }
end

-- An answer that prices itself, from no origin.
local function answer()
  return response(200, { ["content-type"] = "application/json", ["x-cost"] = "5" })
end

local function signed_stack(statuses)
  if runner.at_home(CONFIG.options or {}).auth == nil then
    return nil, "this SDK's config declares no auth, so its secrets feature refreshes no token"
  end
  return stack({
    { "hmac" },
    { "secrets", { exchange = { active = true, url = bases().api .. "/token",
      statuses = statuses or { 403 }, refresh = REFRESH } } },
  }, { set = set_of(HMAC_SCHEME, BEARER_TOKEN) })
end

local function message(err)
  if type(err) == "table" then
    return tostring(err.msg)
  end
  return tostring(err)
end

local function ok(label, res, err, status)
  assert.is_nil(err, label .. ": " .. message(err))
  assert.are.equal(status or 200, type(res) == "table" and res.status or nil, label)
end

local function refused(label, err, word, ...)
  assert.is_true(type(err) == "table" and err.is_sdk_error == true, label .. ": not refused")
  assert.are.equal("binary_link_refused", err.code, label .. ": " .. message(err))
  assert.is_truthy(string.find(err.msg, word, 1, true), label .. ": " .. err.msg)
  for _, value in ipairs({ ... }) do
    assert.is_nil(string.find(err.msg, value, 1, true), label .. ": the refusal names a value")
  end
end

local function bare(s, path, spec, point)
  return fetchermod.bare_request(s:ctx(point), bases().declared .. path, spec)
end

local function fetch(s, path, point)
  return s.utility.fetcher(s:ctx(point), bases().api .. path,
    { method = "GET", headers = api_headers() })
end

-- The chain refreshes the scheme's first token as it resolves, at the first call.
local function resolved(s)
  ok("resolve", fetch(s, "/ok"))
  reset()
end

-- A test-only wrapper that hands the transport other headers.
local function headed(change)
  return function(inner)
    return function(fctx, url, fetchdef)
      return inner(fctx, url, with(fetchdef, { headers = change(fetchdef.headers) }))
    end
  end
end

-- What luasocket reads from a carrier: whatever pairs yields.
local function yielding(entries)
  return setmetatable({}, { __pairs = function() return next, entries, nil end })
end

local function without_key(node, name)
  local out = copy(node)
  out[name] = nil
  return out
end

local WRAPPERS = {
  { "adds", function(h) return with(h, { ["x-added"] = "added-value" }) end, "x-added" },
  { "adds, spelled otherwise", function(h) return with(h, { ["X-Added"] = "added-value" }) end, "x-added" },
  { "adds, under a number", function(h) return with(h, { [7] = "added-value" }) end, "7" },
  { "changes", function(h) return with(h, { range = "bytes=0-99999" }) end, "range" },
  { "changes, spelled otherwise", function(h) return with(h, { Range = "bytes=0-99999" }) end, "range" },
  { "changes, as a number", function(h) return with(h, { range = 99999 }) end, "range" },
  { "removes", function(h) return without_key(h, "content-type") end, "content-type" },
}

-- luasocket sends the string and number values of whatever its headers
-- yield in pairs.
local CARRIERS = {
  { "a table that yields pairs", function(h)
    return yielding(with(h, { authorization = "Bearer " .. BEARER }))
  end },
  { "a table whose pairs adds", function(h)
    local entries = with(h, { authorization = "Bearer " .. BEARER })
    return setmetatable(copy(h), { __pairs = function() return next, entries, nil end })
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

local function declaring(server)
  return { servers = { { url = server .. "/api/2.0" } } }
end

local function server_url_is(s, server, url, ...)
  assert.are.same({ url = url, missing = { ... } }, originmod.server_url(s:ctx(), server),
    json.encode(server))
end

local function variables(variable, over)
  return with({ server = { variable = variable } }, over or {})
end


-- The server variables the API's own base names and leaves empty, each at test
-- mode's value: a client that gives no base is refused where one is missing.
local function own_variables(more)
  local own = CONFIG.options or {}
  local base = runner.walk(own, runner.path_of("base"))
  local held = runner.walk(own, runner.path_of("server.variable")) or {}
  local out = {}
  for name in string.gmatch(type(base) == "string" and base or "", "{([A-Za-z0-9_]+)}") do
    if held[name] == nil or held[name] == "" then
      out[name] = "test-" .. name
    end
  end
  return with(out, more or {})
end

-- Options that give no base.
local function baseless(variable)
  local own = own_variables(variable)
  return next(own) == nil and {} or variables(own)
end


-- The first entity, by name, whose load the config declares at one point with
-- no path parameter, and that point; nil where none. A plain load takes no
-- action and gives no bytes.
local function load_point(client)
  local entities = client:get_root_ctx().config.entity or {}
  local names = {}
  for name in pairs(entities) do
    names[#names + 1] = name
  end
  table.sort(names, ascii.less)
  for _, name in ipairs(names) do
    local points = runner.walk(entities, name .. ".op.load.points")
    if type(points) == "table" and #points == 1 and (points[1].select or {})["$action"] == nil
      and not (points[1].response or {}).binary then
      local params = 0
      for _, part in ipairs(points[1].parts or {}) do
        if type(part) == "string" and string.sub(part, 1, 1) == "{" then
          params = params + 1
        end
      end
      if params == 0 then
        return name, points[1]
      end
    end
  end
  return nil
end

-- A client of these options, its auth off unless they say otherwise, whose
-- entity's load declares these servers, and the load itself, which answers the
-- error it raised, if any.
local function entity(options, servers)
  local client = sdk.new(runner.at_path(with({ auth = { active = false } }, options)))
  local name, point = load_point(client)
  if name == nil then
    return nil, nil, "this SDK has no entity whose load takes no path parameter"
  end
  if servers ~= nil then
    -- The client reads the config its root context holds: a copy along the path.
    local rootctx = client:get_root_ctx()
    local config = copy(rootctx.config)
    local entities = copy(config.entity)
    local made = copy(entities[name])
    local ops = copy(made.op)
    local load = copy(ops.load)
    load.points = { with(point, { servers = servers }) }
    ops.load = load
    made.op = ops
    entities[name] = made
    config.entity = entities
    rootctx.config = config
  end
  local function run()
    for key, make in pairs(getmetatable(client)) do
      if type(key) == "string" and string.match(key, "^[A-Z]") and type(make) == "function" then
        local found, made = pcall(make, client, nil)
        if found and type(made) == "table" and type(made.get_name) == "function"
            and made:get_name() == name then
          local _, err = made:load({}, nil)
          return err
        end
      end
    end
    return "no accessor for " .. name
  end
  return client, run
end

-- The options of a client holding a credential its scheme sends as given,
-- where this SDK declares one; else its auth is off.
local function credentialed(over)
  local options = { headers = { ["x-opt"] = OPT, cookie = "origin-probe=" .. COOKIE }, auth = { active = false } }
  local keyed = false
  if type(CONFIG.sets) == "table" and #CONFIG.sets > 0 then
    local opts = runner.keyed(runner.credential(BEARER), runner.RAW)
    if opts ~= nil then
      options = with(with(options, { auth = { active = true } }), opts)
      keyed = true
    end
  end
  return with(options, over or {}), keyed
end

-- Whether this SDK's credential is itself a header named Cookie, which the API
-- is then sent in place of the options'.
local function replaced()
  local scheme = runner.scheme_of(runner.keyed(runner.credential(BEARER), runner.RAW))
  local auth = (scheme or {}).auth or {}
  return auth["in"] ~= "query" and auth["in"] ~= "cookie" and ascii.lower(auth.name or "") == "cookie"
end

-- The caller's own cookie, beside which the SDK may place its credential's.
local function cookie_held(arrival)
  local own = "; origin-probe=" .. COOKIE .. ";"
  return replaced()
    or string.find("; " .. (arrival.headers["cookie"] or "") .. ";", own, 1, true) ~= nil
end

-- Where the SDK places its credential in a header, a redirect carries it.
local function header_held(arrival)
  for _, v in pairs(arrival.headers) do
    if string.find(v, BEARER, 1, true) then
      return true
    end
  end
  return false
end

local function sent()
  local out = {}
  for _, a in ipairs(at("other")) do
    out[#out + 1] = a.method .. " " .. a.origin .. a.url
  end
  return out
end

-- Whether a redirect to another origin is followed: only a GET or a HEAD is,
-- without a body.
local function hops(arrival)
  return arrival.body == "" and (arrival.method == "GET" or arrival.method == "HEAD")
end

-- The method a load goes out by, and the path it adds to its server's own:
-- none for a GraphQL one. Third, why where this SDK has no such load.
local function own_route()
  local _, control, why = entity({ base = bases().api .. "/control" })
  if why ~= nil then
    return nil, nil, why
  end
  local err = control()
  assert.is_nil(err, message(err))
  local arrival = at("api")[1]
  local route = string.match(arrival.url, "^/control(.*)$")
  assert.is_not_nil(route, "sent to " .. arrival.url)
  reset()
  return arrival.method, route
end

local function required(err, name)
  assert.is_true(type(err) == "table" and err.is_sdk_error == true, "not refused for " .. name)
  assert.are.equal("server_var_required", err.code, message(err))
  assert.is_truthy(string.find(err.msg, "'" .. name .. "'", 1, true), err.msg)
  assert.is_truthy(string.find(err.msg, optionmod.OPTION["server.variable"].path, 1, true), err.msg)
end


describe("origin", function()

  before_each(function()
    knock("/~test/reset")
    reset()
  end)

  teardown(function()
    if LISTENING ~= nil then
      pcall(knock, "/~test/stop")
      for _ in LISTENING.child:lines() do end
      LISTENING.child:close()
      os.remove(LISTENING.script)
      LISTENING = nil
    end
  end)


  describe("api_origin", function()

    it("names the base's origin, and no other", function()
      local c = stack({}, { options = { base = "https://api.example.test/v1" } }):ctx()
      for _, url in ipairs({ "https://api.example.test/v2/x", "https://API.example.test",
        "https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d",
        "https://user:pw@api.example.test/x" }) do
        assert.is_true(originmod.api_origin(c, url), url)
      end
      for _, url in ipairs({ "http://api.example.test/v1/x", "https://api.example.test:8443/v1/x",
        "https://upload.example.test/v1/x", "https://example.test/v1",
        "https://api.example.test.evil.test/v1", "https://user:pw@api.example.test.evil.test/",
        "//api.example.test/x", "/v1/x", "v1/x", "",
        "not a url", "file:///etc/passwd", "http://[::1", "https://api.example.test:99999/x",
        "https://api.example.test:x/", false, 42 }) do
        assert.is_false(originmod.api_origin(c, url), tostring(url))
      end
      assert.is_false(originmod.api_origin(c, nil))
      -- luasocket, which sends the request, reads the host after the @.
      assert.is_false(originmod.api_origin(c, "https://api.example.test\\@evil.test/"))
    end)

    it("names a server the point declares, for that point", function()
      local s = stack({}, { options = { base = "https://api.example.test" } })
      local point = { servers = { { url = "https://upload.example.test/api/2.0" },
        { url = "https://{region}.example.test" } } }
      assert.is_true(originmod.api_origin(s:ctx(point), "https://upload.example.test/x"))
      assert.is_false(originmod.api_origin(s:ctx({}), "https://upload.example.test/x"),
        "another point's server is the API's")
      assert.is_false(originmod.api_origin(s:ctx(), "https://upload.example.test/x"),
        "another point's server is the API's")
      assert.is_false(originmod.api_origin(s:ctx(point), "http://upload.example.test/x"))
      assert.is_false(originmod.api_origin(s:ctx(point), "https://{region}.example.test/x"),
        "a server still naming a variable names an origin")
    end)

    it("names an origin the link declares, for that link", function()
      local c = stack({}, { options = { base = "https://api.example.test" } }):ctx()
      local link = { origins = { "https://files.example.test" } }
      assert.is_true(originmod.api_origin(c, "https://files.example.test/f/1", link))
      assert.is_false(originmod.api_origin(c, "https://files.example.test/f/1"))
      assert.is_false(originmod.api_origin(c, "https://files.example.test/f/1", { origins = {} }))
      assert.is_false(originmod.api_origin(c, "https://files.example.test:444/f/1", link))
    end)

    it("names nothing without a base", function()
      local s = stack({}, { options = { base = "" } })
      assert.is_false(originmod.api_origin(s:ctx(), bases().api .. "/x"), "an empty base names an origin")
      assert.is_false(originmod.api_origin(s:ctx({ servers = { { url = "/relative" } } }),
        bases().api .. "/x"), "a relative server names an origin")
    end)

    it("names the URL direct() was given, without a base", function()
      local c = stack({}, { options = { base = "" } }):ctx()
      c.out.direct = { path = bases().otherhost .. "/direct", query = {} }
      assert.is_true(originmod.api_origin(c, bases().otherhost .. "/elsewhere"),
        "without a base, the URL direct() was given is not the API's")
      assert.is_false(originmod.api_origin(c, bases().api .. "/elsewhere"))
      local based = stack({}, { options = { base = bases().api } }):ctx()
      based.out.direct = { path = bases().otherhost .. "/direct", query = {} }
      assert.is_false(originmod.api_origin(based, bases().otherhost .. "/elsewhere"),
        "with a base, the URL direct() was given is the API's")
    end)

    it("holds the tls trust there, and where a request that is not bare began", function()
      local s = stack({}, { options = { base = "https://api.example.test" } })
      local api, files, moved = "https://api.example.test/x", "https://files.example.test/f",
        "https://eu.example.test/x"
      local bare = originmod.mark_bare(files, { headers = {} })
      local declared = { servers = { { url = "https://files.example.test" } } }
      for i, row in ipairs({
        { api, api, {}, nil, true }, { files, api, {}, nil, false },
        { "http://api.example.test/x", api, {}, nil, false },
        -- A chain that comes back, and a server that the operation declares.
        { api, files, {}, nil, true }, { files, api, {}, declared, true },
        -- A request that a feature sent elsewhere, credentials and all.
        { moved, moved, {}, nil, true }, { files, moved, {}, nil, false },
        { files, files, bare, nil, false }, { api, files, bare, nil, true },
      }) do
        assert.are.equal(row[5], originmod.trust_holds(s:ctx(row[4]), row[1], row[2], row[3]),
          "row " .. i .. ": " .. row[1] .. " after " .. row[2])
      end
    end)
  end)


  describe("a server a point declares, as the client reaches it", function()

    it("fills each variable by its name, else its default", function()
      server_url_is(stack(), FILES_SERVER, "https://eu.files.example.test/v1")
      local given = stack({}, { options = variables({ region = "us", other = "x" }) })
      server_url_is(given, FILES_SERVER, "https://us.files.example.test/v1")
      -- Without the template, only a variable the URL still names can be given.
      server_url_is(given, { url = FILES_SERVER.url, variables = FILES_SERVER.variables },
        "https://eu.files.example.test/v1")
    end)

    it("names a variable it cannot fill, and fills it in test mode", function()
      local open = { url = "https://{tenant}.example.test", variables = {} }
      server_url_is(stack(), open, "https://{tenant}.example.test", "tenant")
      server_url_is(stack({}, { testmode = true }), open, "https://test-tenant.example.test")
    end)

    it("resolves a relative server against the base", function()
      local s = stack({}, { options = { base = "https://api.example.test/v2/" } })
      server_url_is(s, { url = "/upload" }, "https://api.example.test/upload")
      server_url_is(s, { url = "upload" }, "https://api.example.test/v2/upload")
      server_url_is(s, { url = "/open?next=https://files.example.test/a" },
        "https://api.example.test/open?next=https://files.example.test/a")
      local bare = stack({}, { options = { base = "https://api.example.test/v2" } })
      server_url_is(bare, { url = "?version=2" }, "https://api.example.test/v2?version=2")
    end)

    it("reads a variable that opens the URL as its origin", function()
      local lead = { url = "https://files.example.test/files", template = "{origin}/files",
        variables = { origin = "files.example.test" } }
      local plain = stack()
      server_url_is(plain, lead, "https://files.example.test/files")
      server_url_is(stack({}, { options = variables({ origin = "http://localhost:9000" }) }), lead,
        "http://localhost:9000/files")
      server_url_is(stack({}, { options = variables({ host = "eu.example.test:8443" },
        { base = "https://api.example.test/v2/" }) }), { url = "{host}/v1" }, "https://eu.example.test:8443/v1")
      server_url_is(stack({}, { options = variables({ host = "/up" }, { base = "https://api.example.test/v2/" }) }),
        { url = "{host}/v1" }, "https://api.example.test/up/v1")
      server_url_is(plain, { url = "{host}/v1" }, "{host}/v1", "host")
    end)

    it("fills a variable whose name holds a hyphen", function()
      local box = { url = "https://upload.box.test/api/2.0", template = "https://{box-upload-server}/api/2.0",
        variables = { ["box-upload-server"] = "upload.box.test" } }
      local plain = stack()
      server_url_is(plain, box, "https://upload.box.test/api/2.0")
      server_url_is(stack({}, { options = variables({ ["box-upload-server"] = "eu.box.test" }) }), box,
        "https://eu.box.test/api/2.0")
      server_url_is(plain, { url = "https://{tenant-id}.example.test" }, "https://{tenant-id}.example.test",
        "tenant-id")
    end)

    it("is the API's as the caller filled it", function()
      local given = stack({}, { options = variables({ region = "us" }, { base = "https://api.example.test" }) })
      local point = { servers = { FILES_SERVER } }
      assert.is_true(originmod.api_origin(given:ctx(point), "https://us.files.example.test/f"))
      assert.is_false(originmod.api_origin(given:ctx(point), "https://eu.files.example.test/f"),
        "the server at its default is the API's where the caller filled it")
      local open = stack({}, { options = { base = "https://api.example.test" } })
      assert.is_false(originmod.api_origin(open:ctx({ servers = { { url = "https://{tenant}.example.test" } } }),
        "https://acme.example.test/f"), "a server with a variable missing names an origin")
    end)
  end)


  describe("a bare request", function()

    it("is a control: the API is signed and refreshed for", function()
      local s, why = signed_stack()
      if skipped(why) then return end
      resolved(s)
      ok("the API refused its own credential", fetch(s, "/guarded"))
      assert.are.equal(1, refreshed(), "tokens refreshed")
      local guarded = {}
      for _, a in ipairs(at("api")) do
        if path_of(a) == "/guarded" then
          guarded[#guarded + 1] = a
        end
      end
      assert.are.equal(2, #guarded)
      assert.is_true(holds(guarded[2], REFRESHED), "the refreshed token was not sent again")
      for _, a in ipairs(guarded) do
        assert.is_true((a.headers["x-hmac"] or "") ~= "", "the API was not sent a signature")
        assert.are.equal(OPT, a.headers["x-opt"])
      end
    end)

    it("sends another origin nothing of the client's", function()
      local s, why = signed_stack()
      if skipped(why) then return end
      resolved(s)
      fetch(s, "/guarded")
      assert.are.equal(1, refreshed(), "tokens refreshed")
      local count = s:signed()
      reset()

      for _, call in ipairs({ { "GET", "/denied", 403 }, { "PUT", "/denied", 403 },
        { "GET", "/unauthorized", 401 }, { "HEAD", "/landed", 200 } }) do
        local spec = { method = call[1], headers = stated_headers() }
        if call[1] == "PUT" then
          spec.body = "BYTES"
        end
        local res, err = bare(s, call[2], spec)
        ok(call[1] .. " " .. call[2], res, err, call[3])
      end
      assert.are.equal(0, refreshed(), "a refusal from another origin refreshed a token")
      assert.are.equal(count, s:signed(), "a request to another origin was signed")
      assert.are.equal(0, #at("api"))
      local other = at("other")
      assert.are.equal(4, #other)
      for _, a in ipairs(other) do
        assert.are.same({}, leaked(a), a.method .. " " .. a.url)
        assert.are.equal("bytes=0-9", a.headers["range"])
        assert.are.equal("application/octet-stream", a.headers["content-type"])
        assert.are_not.equal("PROJECTUSERAGENT", a.headers["user-agent"], "sent the SDK's user agent")
      end
    end)

    it("sends a credential the link states, and masks it for that call", function()
      local s, why = stack({ { "hmac" } })
      if skipped(why) then return end
      local c = s:ctx()
      assert.is_false(s.utility.clean_secret(c, "x-note", "Token " .. STATED),
        "the stated credential was a secret before it was stated")
      local res, err = fetchermod.bare_request(c, bases().declared .. "/landed", { method = "GET",
        headers = { authorization = "Token " .. STATED, ["x-amz-meta-note"] = "kept" } })
      ok("stated", res, err)
      local other = at("other")
      assert.are.equal(1, #other)
      assert.are.equal("Token " .. STATED, other[1].headers["authorization"])
      assert.are.equal("kept", other[1].headers["x-amz-meta-note"])
      assert.is_nil(other[1].headers["x-hmac"])
      assert.is_true(s.utility.clean_secret(c, "x-note", "Token " .. STATED), "the stated credential is not masked")
      local cleaned = json.encode(s.utility.clean(c, { note = "the token is " .. STATED }))
      assert.is_nil(string.find(cleaned, STATED, 1, true))
      assert.is_false(s.utility.clean_secret(s:ctx(), "x-note", "Token " .. STATED),
        "a later call masks what this one stated")
      for _, value in ipairs(s.rootctx.cleancfg.values) do
        assert.is_nil(string.find(value, STATED, 1, true), "the client kept the stated credential")
      end
    end)

    it("follows another origin's redirects bare, and drops the stated credential leaving it", function()
      local s, why = stack({ { "hmac" } })
      if skipped(why) then return end
      local count = s:signed()
      for _, path in ipairs({ "/hop-same", "/hop" }) do
        local res, err = bare(s, path, { method = "GET", headers = { authorization = "Token " .. STATED } })
        ok(path, res, err)
      end
      assert.are.equal(count, s:signed(), "a hop of a bare request was signed")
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
        it("is refused where a wrapper " .. wrapper[1] .. ", " .. under[1], function()
          local s, why = stack(under[2], { wrap = headed(wrapper[2]) })
          if skipped(why) then return end
          for _, method in ipairs({ "GET", "HEAD", "PUT" }) do
            local spec = { method = method, headers = stated_headers() }
            if method == "PUT" then
              spec.body = "BYTES"
            end
            local _, err = bare(s, "/landed", spec)
            refused(wrapper[1] .. " " .. method, err, wrapper[3], "added-value", "99999")
          end
          assert.are.equal(0, #at("other"), wrapper[1] .. ": a refused request was sent")
          ok(wrapper[1] .. ": the wrapper broke an API request", fetch(s, "/ok"))
          assert.are.equal(1, #at("api"))
        end)
      end
    end

    it("is refused where a wrapper moves it or changes its method", function()
      local moved = function(inner)
        return function(fctx, _url, fetchdef) return inner(fctx, bases().otherhost .. "/moved", fetchdef) end
      end
      local posted = function(inner)
        return function(fctx, url, fetchdef) return inner(fctx, url, with(fetchdef, { method = "POST" })) end
      end
      for _, case in ipairs({ { "moves", moved, "URL" }, { "posts", posted, "method" } }) do
        reset()
        local s = stack({}, { wrap = case[2] })
        local _, err = bare(s, "/landed", { method = "GET" })
        refused(case[1], err, case[3])
        assert.are.equal(0, #all(), case[1] .. ": a refused request was sent")
      end
    end)

    it("is known by its call where a wrapper rebuilds it", function()
      local rebuilt = function(inner)
        return function(fctx, url, fetchdef)
          return inner(fctx, url, { method = fetchdef.method, headers = fetchdef.headers })
        end
      end
      local added = function(inner)
        return function(fctx, url, fetchdef)
          return inner(fctx, url, { method = fetchdef.method,
            headers = with(fetchdef.headers, { authorization = "Bearer " .. BEARER }) })
        end
      end
      local function features()
        return { { "hmac" },
          { "secrets", { exchange = { active = true, url = bases().api .. "/token", statuses = { 401, 403 } } } } }
      end

      local s, why = stack(features(), { wrap = rebuilt, set = set_of(HMAC_SCHEME, BEARER_TOKEN) })
      if skipped(why) then return end
      local c = s:ctx()
      local res, err = fetchermod.bare_request(c, bases().declared .. "/unauthorized",
        { method = "GET", headers = { range = "bytes=0-9" } })
      ok("rebuilt", res, err, 401)
      assert.are.equal(0, s:signed(), "a request to another origin was signed")
      assert.are.equal(0, refreshed(), "a refusal from another origin refreshed a token")
      local other = at("other")
      assert.are.equal(1, #other)
      assert.are.same({}, leaked(other[1]))
      assert.are.equal("bytes=0-9", other[1].headers["range"])
      assert.are.same({}, c.out.bare, "the call holds a request it sent")

      reset()
      local u = stack(features(), { wrap = added, set = set_of(HMAC_SCHEME, BEARER_TOKEN) })
      local _, aerr = fetchermod.bare_request(u:ctx(), bases().declared .. "/landed", { method = "GET" })
      refused("added", aerr, "authorization", BEARER)
      assert.are.equal(0, #all(), "a refused request was sent")
    end)

    it("is refused where a wrapper rebuilds it and moves it", function()
      local moves = {
        { "adds a query", function(url) return url .. "?added=1" end },
        { "another host", function() return bases().otherhost .. "/moved" end },
      }
      for _, move in ipairs(moves) do
        for _, added in ipairs({ {}, { authorization = "Bearer " .. BEARER } }) do
          reset()
          local wrap = function(inner)
            return function(fctx, url, fetchdef)
              return inner(fctx, move[2](url), { method = fetchdef.method, headers = with(fetchdef.headers, added) })
            end
          end
          local s, why = stack({ { "hmac" },
            { "secrets", { exchange = { active = true, url = bases().api .. "/token", statuses = { 401, 403 } } } } },
            { wrap = wrap, set = set_of(HMAC_SCHEME, BEARER_TOKEN) })
          if skipped(why) then return end
          local _, err = bare(s, "/landed", { method = "GET" })
          refused(move[1], err, "URL", BEARER)
          assert.are.equal(0, s:signed(), move[1] .. ": a request to another origin was signed")
          assert.are.equal(0, #all(), move[1] .. ": a refused request was sent")
        end
      end
    end)

    it("leaves a request to the API on the same call the API's", function()
      local wrap = function(inner)
        return function(fctx, url, fetchdef)
          ok("the API request beside it", inner(fctx, bases().api .. "/ok", { method = "GET", headers = {} }))
          return inner(fctx, url, fetchdef)
        end
      end
      local s, why = stack({ { "hmac" } }, { wrap = wrap })
      if skipped(why) then return end
      ok("bare", bare(s, "/landed", { method = "GET" }))
      local sent = {}
      for i, a in ipairs(all()) do
        sent[i] = a.where .. " " .. a.url .. (a.headers["x-hmac"] ~= nil and " signed" or "")
      end
      assert.are.same({ "api /ok signed", "other /landed" }, sent)
    end)

    it("is neither priced, paced nor kept", function()
      local calls = {}
      local priced = function(_fctx, url, fetchdef)
        calls[#calls + 1] = (fetchdef.bare ~= nil and "bare " or "api ") .. url
        return answer(), nil
      end
      local s, why = stack({
        { "cost", { header = "x-cost" } },
        { "ratelimit", { rate = 100, burst = 3 } },
        { "cache", { ttl = 10000 } },
      }, { base = priced })
      if skipped(why) then return end
      for _ = 1, 2 do
        ok("bare", fetchermod.bare_request(s:ctx(), bases().declared .. "/file", { method = "GET" }))
      end
      local file = "bare " .. bases().declared .. "/file"
      assert.are.same({ file, file }, calls)
      assert.are.equal(0, s:attempts(), "cost counted a bare request")
      assert.is_nil((s.client._cost or {}).last, "cost recorded a bare request")
      assert.are.equal(3, s:feature("ratelimit").tokens, "ratelimit spent a token on a bare request")
      assert.is_nil(next(s:feature("cache").store), "cache stored a bare request's answer")

      for _ = 1, 2 do
        ok("api", fetch(s, "/ok"))
      end
      assert.are.same({ file, file, "api " .. bases().api .. "/ok" }, calls)
      assert.are.equal(1, s:attempts())
      assert.are.equal("header", s:cost_source())
      assert.is_true(s:feature("ratelimit").tokens < 3, "ratelimit spent no token on an API request")
      local stored = 0
      for _ in pairs(s:feature("cache").store) do
        stored = stored + 1
      end
      assert.are.equal(1, stored, "cache did not store an API answer")
    end)

    it("is refused where a wrapper adds a header spelled otherwise", function()
      local respelled = function(inner)
        return function(fctx, url, fetchdef)
          return inner(fctx, url, with(fetchdef,
            { headers = with(fetchdef.headers, { Authorization = "Bearer " .. BEARER }) }))
        end
      end
      local s = stack({}, { wrap = respelled })
      local _, err = bare(s, "/landed", { method = "GET", headers = { authorization = "Token " .. STATED } })
      refused("respelled", err, "authorization", BEARER, STATED)
      assert.are.equal(0, #at("other"), "a refused request was sent")
    end)

    for _, carrier in ipairs(CARRIERS) do
      it("is refused where a credential is added in " .. carrier[1], function()
        local s = stack({}, { wrap = headed(carrier[2]) })
        local _, err = bare(s, "/landed", { method = "GET", headers = stated_headers() })
        refused(carrier[1], err, "authorization", BEARER)
        assert.are.equal(0, #at("other"), carrier[1] .. ": a refused request was sent")
      end)
    end

    it("sends the record, not a name only an index answers", function()
      local s = stack({}, { wrap = headed(function(h)
        return setmetatable(copy(h), { __index = { authorization = "Bearer " .. BEARER } })
      end) })
      ok("indexed", bare(s, "/landed", { method = "GET", headers = stated_headers() }))
      local other = at("other")
      assert.are.equal(1, #other)
      assert.are.same({}, leaked(other[1]))
    end)

    for _, unreadable in ipairs(UNREADABLE) do
      it("is refused where its headers cannot be read: " .. unreadable[1], function()
        local s = stack({}, { wrap = headed(unreadable[2]) })
        local _, err = bare(s, "/landed", { method = "GET", headers = stated_headers() })
        refused(unreadable[1], err, "cannot be read", BEARER)
        assert.are.equal(0, #at("other"), unreadable[1] .. ": a refused request was sent")
      end)
    end

    for _, stream in ipairs(STREAMS) do
      it("sends a stream body bare: " .. stream[1], function()
        local c = stack():ctx()
        local res, err = fetchermod.bare_request(c, bases().declared .. "/landed", { method = "PUT",
          headers = { ["content-type"] = "application/octet-stream" }, body = stream[2](c) })
        ok(stream[1], res, err)
        local other = at("other")
        assert.are.equal(1, #other)
        assert.are.equal("STREAMED-BYTES", other[1].body)
      end)
    end

    for _, entry in ipairs(FEATURES) do
      it("passes through " .. entry[1], function()
        local seen = {}
        local recorder = function(_fctx, _url, fetchdef)
          seen[#seen + 1] = fetchdef
          return response(403, { ["content-type"] = "application/json" }), nil
        end
        local fopts = entry[2]
        if entry[1] == "secrets" then
          fopts = { exchange = with(entry[2].exchange, { url = bases().api .. "/token" }) }
        end
        local s, why = stack({ { entry[1], fopts } }, { base = recorder })
        if skipped(why) then return end
        local res, err = bare(s, "/denied", { method = "GET", headers = stated_headers() })
        ok(entry[1], res, err, 403)
        assert.are.equal(1, #seen, entry[1] .. ": sent " .. #seen .. " times")
        assert.are.same(stated_headers(), seen[1].headers)
        assert.is_true(originmod.is_bare(seen[1]), entry[1] .. ": no longer bare")
        assert.are.equal("omit", seen[1].credentials)
      end)
    end
  end)


  it("masks the URL an answer names elsewhere for that call, and no plain word of it", function()
    local s = stack({})
    local kept = copy(s.rootctx.cleancfg.values)
    local seen = table.concat({ "CAPSIG", CAPSIG, CAPKEY, CAPTOKEN, bases().otherhost .. SIGNED_LINK }, " ")
    local hidden = "CAPSIG" .. string.rep(" [redacted]", 4)
    local plain = "host 3600 application/octet-stream attachment; filename=talk.wav"

    local download = s:ctx()
    local res, err = s.utility.fetcher(download, bases().api .. "/signed", { method = "GET",
      headers = api_headers(), transfer = { slot = "file", direction = "read" } })
    ok("signed", res, err)
    assert.are.equal(1, #at("other"))
    assert.are.equal(hidden, s.utility.clean(download, seen))
    assert.are.equal(plain, s.utility.clean(download, plain))

    -- An answer that names a resource there, as the create of an upload session does.
    local create = s:ctx({})
    create.spec = require("core.spec").new({ base = bases().api, path = "created", method = "POST" })
    create.result = require("core.result").new({})
    local response, failed = s.utility.make_request(create)
    ok("created", response, failed, 201)
    assert.are.equal(hidden, s.utility.clean(create, seen))
    assert.are.equal(plain, s.utility.clean(create, plain))

    assert.are.same(kept, s.rootctx.cleancfg.values)
    assert.are.equal(seen, s.utility.clean(s:ctx(), seen))
  end)


  describe("the redirect loop asks api_origin", function()

    it("keeps the credential on a redirect to a server the point declares", function()
      local s = stack()
      ok("declared", fetchermod.fetcher(s:ctx(declaring(bases().declared)), bases().api .. "/up",
        { method = "GET", headers = api_headers() }))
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
      it("drops the credential on a redirect to " .. case[1], function()
        local s = stack()
        local point = case[3] == "declared" and declaring(bases().declared) or case[3]
        ok(case[2], fetchermod.fetcher(s:ctx(point), bases().api .. case[2],
          { method = "GET", headers = api_headers() }))
        local landed = at("other")
        assert.are.equal(1, #landed)
        for _, name in ipairs({ "authorization", "x-api-key", "cookie" }) do
          assert.is_nil(landed[1].headers[name], case[2] .. ": carried " .. name)
        end
        assert.are.equal(OPT, landed[1].headers["x-opt"])
      end)
    end

    -- A declared server named by another host than the base's.
    for _, case in ipairs({ { "to the declared host", "/up-other", true }, { "to the base host", "/up", false } }) do
      it("judges a redirect by its host: " .. case[1], function()
        local s = stack()
        ok(case[2], s.utility.fetcher(s:ctx(declaring(bases().otherhost)), bases().api .. case[2],
          { method = "GET", headers = api_headers() }))
        local landed = at("other")
        assert.are.equal(1, #landed)
        for _, name in ipairs({ "authorization", "x-api-key", "cookie" }) do
          assert.are.equal(case[3], landed[1].headers[name] ~= nil, case[2] .. ": " .. name)
        end
      end)
    end

    it("signs a hop again while the chain stays on the API's origins", function()
      local s, why = stack({ { "hmac" } })
      if skipped(why) then return end
      ok("signed again", s.utility.fetcher(s:ctx(declaring(bases().declared)), bases().api .. "/up",
        { method = "GET", headers = api_headers() }))
      assert.are.equal(2, s:signed())
      local api, other = at("api"), at("other")
      assert.are.equal(1, #api)
      assert.are.equal(1, #other)
      local first = api[1].headers["x-hmac"] or ""
      local again = other[1].headers["x-hmac"] or ""
      assert.are_not.equal("", first)
      assert.are_not.equal("", again)
      assert.are_not.equal(first, again, "not signed afresh")
    end)

    it("signs no hop once the chain has left the API's origins", function()
      local s, why = stack({ { "hmac" } })
      if skipped(why) then return end
      ok("left", s.utility.fetcher(s:ctx(declaring(bases().declared)), bases().api .. "/away-back",
        { method = "GET", headers = api_headers() }))
      assert.are.equal(1, s:signed())
      local seen = {}
      for _, a in ipairs(all()) do
        seen[#seen + 1] = a.where .. " " .. a.url .. " " .. (a.headers["x-hmac"] ~= nil and "signed" or "-")
      end
      assert.are.same({ "api /away-back signed", "other /back -", "api /home -" }, seen)
    end)

    for _, case in ipairs({
      { "a declared server", "/up", true, "header" },
      { "another host than the declared server", "/up-other", true, "unit" },
      { "a point that declares none", "/up", false, "unit" },
    }) do
      it("prices an answer from " .. case[1] .. " by its origin", function()
        local s, why = stack({ { "cost", { header = "x-cost", unit = 1 } } })
        if skipped(why) then return end
        local point = case[3] and declaring(bases().declared) or {}
        ok(case[2], s.utility.fetcher(s:ctx(point), bases().api .. case[2],
          { method = "GET", headers = api_headers() }))
        assert.are.equal(case[4], s:cost_source())
      end)
    end

    it("prices an answer that names no origin as the API's", function()
      local unsourced = function() return answer(), nil end
      for _, base in ipairs({ "", bases().api }) do
        local s, why = stack({ { "cost", { header = "x-cost", unit = 1 } } },
          { base = unsourced, options = { base = base } })
        if skipped(why) then return end
        ok(json.encode(base), s.utility.fetcher(s:ctx(), "/planet/p01", { method = "GET", headers = {} }))
        assert.are.equal("header", s:cost_source(), json.encode(base))
      end
    end)

    it("prices a replayed answer by the origin that gave it", function()
      local s, why = stack({ { "cache", { ttl = 10000 } }, { "cost", { header = "x-cost", unit = 1 } } })
      if skipped(why) then return end
      for _, round in ipairs({ "stored", "replayed" }) do
        local res, err = s.utility.fetcher(s:ctx(declaring(bases().declared)), bases().api .. "/up-other",
          { method = "GET", headers = api_headers() })
        ok(round, res, err)
        assert.are.equal(bases().otherhost .. "/landed", res.url, round .. ": answered by")
        assert.are.equal("unit", s:cost_source(), round)
      end
      local stored = 0
      for _ in pairs(s:feature("cache").store) do
        stored = stored + 1
      end
      assert.are.equal(1, stored)
    end)
  end)


  describe("what a generated client sends to another origin", function()

    it("sends direct() its credential where the client has no base", function()
      local options, keyed = credentialed({ base = "" })
      if skipped(not keyed and runner.UNRAW or nil) then return end
      local client = sdk.new(runner.at_path(options))
      local url = bases().otherhost .. "/direct"
      local def = client:prepare({ path = url, method = "GET" })
      if skipped(type(def) == "table" and def.url ~= url and
        "direct() sends no absolute URL as given here: the URL join drops a slash of its scheme" or nil) then
        return
      end
      local res = client:direct({ path = url, method = "GET" })
      assert.is_true(res.ok, json.encode(res))
      local got = at("other")
      assert.are.equal(0, #at("api"))
      assert.are.equal(1, #got)
      assert.are.equal(bases().otherhost, got[1].origin)
      assert.is_true(holds(got[1], BEARER), "not sent with its credential")
      assert.are.equal(OPT, got[1].headers["x-opt"])
      assert.is_true(cookie_held(got[1]), json.encode(got[1].headers))
    end)

    it("sends direct() to the base where the client has one", function()
      local options = credentialed({ base = bases().api })
      local client = sdk.new(runner.at_path(options))
      client:direct({ path = bases().otherhost .. "/direct", method = "GET" })
      assert.are.equal(0, #at("other"))
      assert.are.equal(1, #at("api"))
    end)

    it("carries the credential on a redirect to a server the operation declares", function()
      local options, keyed = credentialed({ base = bases().api })
      if skipped(not keyed and runner.UNRAW or nil) then return end
      local _, load, why = entity(options, { { url = bases().declared } })
      if skipped(why) then return end
      move(bases().declared .. "/landed")
      local err = load()
      assert.is_nil(err, message(err))
      local api = at("api")
      local got = at("other")
      if #api ~= 1 or not header_held(api[1]) then
        skipped("this SDK places its credential outside the headers, where a redirect's Location replaces it")
        return
      end
      if not hops(api[1]) then
        assert.are.equal(0, #got, json.encode(all()))
        return
      end
      assert.are.equal(1, #got)
      assert.are.equal(bases().declared .. "/landed", got[1].origin .. got[1].url)
      assert.is_true(header_held(got[1]), "not carried to the declared server")
      assert.is_true(cookie_held(got[1]), json.encode(got[1].headers))
      assert.are.equal(OPT, got[1].headers["x-opt"])
    end)

    it("sends an operation to the server it declares, unless the caller gave a base", function()
      local options, keyed = credentialed(baseless())
      local _, control, why = entity(with(options, { base = bases().api }))
      if skipped(why) then return end
      local err = control()
      assert.is_nil(err, message(err))
      local path = at("api")[1].url
      reset()

      local _, load = entity(options, { { url = bases().declared } })
      err = load()
      assert.is_nil(err, message(err))
      local got = at("other")
      assert.are.equal(0, #at("api"), "not sent to the declared server")
      assert.are.equal(1, #got)
      assert.are.equal(bases().declared .. path, got[1].origin .. got[1].url)
      if keyed then
        assert.is_true(holds(got[1], BEARER), "sent without its credential")
      end

      reset()
      _, load = entity(with(options, { base = bases().api }), { { url = bases().declared } })
      err = load()
      assert.is_nil(err, message(err))
      assert.are.equal(0, #at("other"), "the caller's base did not win")
      local api = at("api")
      assert.are.equal(1, #api)
      assert.are.equal(path, api[1].url)
    end)

    it("fills a declared server's variable from the option, and refuses a call without it", function()
      local method, route, why = own_route()
      if skipped(why) then return end

      local servers = { { url = bases().declared .. "/{ver}", variables = { ver = "" } } }
      local _, load = entity(baseless({ ver = "v9" }), servers)
      local err = load()
      assert.is_nil(err, message(err))
      assert.are.same({ method .. " " .. bases().declared .. "/v9" .. route }, sent())

      reset()
      _, load = entity(baseless(), servers)
      required(load(), "ver")
      assert.are.equal(0, #all(), "a call without its server variable was sent")
    end)

    it("fills a declared server's variable from the option's own default", function()
      local entry = optionmod.OPTION["server.variable"]
      if skipped((type(entry) ~= "table" or entry.active ~= true) and "this SDK has no server.variable option"
        or nil) then return end
      if skipped(next(own_variables()) ~= nil and
        "this API's own base names a server variable, so a client that sets none is refused" or nil) then return end
      local method, route, why = own_route()
      if skipped(why) then return end
      local prior = entry.default
      entry.default = { zone = "z1" }
      local passed, failure = pcall(function()
        local function at_zone(zone)
          return { method .. " " .. bases().declared .. "/" .. zone .. route }
        end
        local servers = { { url = bases().declared .. "/{zone}", variables = { zone = "" } } }

        local _, load = entity({}, servers)
        local err = load()
        assert.is_nil(err, message(err))
        assert.are.same(at_zone("z1"), sent())

        reset()
        _, load = entity(baseless({ zone = "z2" }), servers)
        err = load()
        assert.is_nil(err, message(err))
        assert.are.same(at_zone("z2"), sent())

        reset()
        _, load = entity(baseless({ ver = "v9" }), servers)
        required(load(), "zone")
        assert.are.equal(0, #all(), "a call without its server variable was sent")
      end)
      entry.default = prior
      if not passed then
        error(failure, 0)
      end
    end)

    it("checks a bare request in front of every transport the client installs", function()
      local mine = {}
      local supplier = function(_fctx, url, fetchdef)
        mine[#mine + 1] = tostring(fetchdef.credentials) .. " " .. url .. " " .. json.encode(fetchdef.headers)
        return response(200, { ["content-type"] = "application/json" }), nil
      end
      local function built()
        return originmod.mark_bare(bases().declared .. "/file",
          { method = "GET", headers = { range = "bytes=0-9" } })
      end
      local supplied = sdk.new(runner.at_path({ base = bases().api, auth = { active = false },
        utility = { fetcher = supplier } }))
      for _, client in ipairs({ supplied, sdk.test() }) do
        local utility = client:get_utility()
        local c = utility.make_context({ opname = "direct" }, client:get_root_ctx())
        local added = built()
        added.headers.authorization = "Bearer " .. BEARER
        for _, call in ipairs({ { bases().declared .. "/file", added }, { bases().otherhost .. "/file", built() } }) do
          local _, err = utility.fetcher(c, call[1], call[2])
          refused(call[1], err, "", BEARER)
        end
      end
      assert.are.equal(0, #mine)
      local utility = supplied:get_utility()
      local c = utility.make_context({ opname = "direct" }, supplied:get_root_ctx())
      ok("guarded", utility.fetcher(c, bases().declared .. "/file", built()))
      assert.are.same({ "omit " .. bases().declared .. "/file {\"range\":\"bytes=0-9\"}" }, mine)
    end)

    for _, case in ipairs({ { "from a declared server", true }, { "from the base", false } }) do
      it("drops the credential on a redirect elsewhere " .. case[1], function()
        local options = credentialed({ base = bases().api })
        local servers = nil
        if case[2] then
          servers = { { url = bases().declared } }
          move(bases().otherhost .. "/landed")
        else
          move(bases().declared .. "/landed")
        end
        local _, load, why = entity(options, servers)
        if skipped(why) then return end
        local err = load()
        assert.is_nil(err, message(err))
        local got = at("other")
        if not hops(at("api")[1]) then
          assert.are.equal(0, #got, json.encode(all()))
          return
        end
        assert.are.equal(1, #got, json.encode(all()))
        for _, name in ipairs({ "authorization", "cookie" }) do
          assert.is_nil(got[1].headers[name], "carried " .. name)
        end
        assert.is_false(holds(got[1], BEARER), "carried the credential")
        assert.are.equal(OPT, got[1].headers["x-opt"])
      end)
    end
  end)
end)
