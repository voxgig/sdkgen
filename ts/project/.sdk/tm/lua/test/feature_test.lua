-- ProjectName SDK feature test
--
-- Behavioural + coverage tests for the enterprise features shipped with
-- this SDK. Each block runs only when its feature is present (see
-- has_feature), driving the real feature module through an offline
-- harness pipeline against a simulated network. The harness is a faithful
-- miniature of the real operation pipeline: the same hook order,
-- short-circuit rules and fetcher-chain (res, err) conventions as the
-- generated entity code, but with no live server and no API-specific
-- fixtures.

local vs = require("utility.struct.struct")
local runner = require("test.runner")
local ascii = require("utility.ascii")
local media = require("utility.media")


-- The module a pcall of require gave, or nil when it is absent; one that fails to load is raised.
local function optional(name, ok, mod)
  if ok then
    return mod
  end
  if type(mod) == "string" and mod:find("^module '[^']*" .. name .. "' not found") then
    return nil
  end
  error(mod, 0)
end


-- True when this SDK was generated with the named feature.
local function has_feature(name)
  return optional(name .. "_feature", pcall(require, "feature." .. name .. "_feature")) ~= nil
end


-- Build a feature instance by name: prefer the generated `features`
-- factory, falling back to the feature module directly (so this test also
-- runs against the raw templates).
local function make_feature(name)
  local factory = optional("features", pcall(require, "features"))
  if type(factory) == "table" and type(factory[name]) == "function" then
    return factory[name]()
  end
  local mod = require("feature." .. name .. "_feature")
  return mod.new()
end


-- A deterministic virtual clock: `now()` advances only when `sleep(ms)`
-- is called, so timing-based features can be asserted without real
-- delays.
local function make_clock(start)
  local t = start or 0
  return {
    now = function() return t end,
    sleep = function(ms) t = t + (ms or 0) end,
    advance = function(ms) t = t + (ms or 0) end,
    time = function() return t end,
  }
end


local function make_err(code, msg)
  return { is_sdk_error = true, code = code, msg = msg }
end

local function is_err(v)
  return type(v) == "table" and v.is_sdk_error == true
end


-- Build a transport-shaped response the pipeline understands (plain
-- lowercase header table, re-readable json body).
local function make_response(status, data, headers)
  local h = {}
  for k, v in pairs(headers or {}) do
    h[ascii.lower(k)] = v
  end
  return {
    status = status,
    statusText = status < 400 and "OK" or "ERR",
    body = "not-used",
    json = function() return data end,
    headers = h,
  }
end


-- make_response as the SDK's own transport answers: the text it read, and the
-- values it parsed from it.
local function make_texted(text, headers)
  local res = make_response(200, nil, headers)
  res.body = text
  res.json = media.text_json(text, (media.read_json(text)))
  res.unreadable = false
  return res
end


-- A response that counts the times it is let go.
local function held(status)
  local res = make_response(status, { ok = status < 400 })
  res.released = 0
  res.cancel = function() res.released = res.released + 1 end
  return res
end


-- What a feature that lists its records on the client keeps of them: the
-- records made, those kept, and its options. The default keeps a thousand.
local MAX_CASES = {
  { 3, 2, { max = 2 } },
  { 3, 0, { max = 0 } },
  { 1001, 1000, {} },
}

local function with(options, more)
  local out = {}
  for _, from in ipairs({ options, more }) do
    for k, v in pairs(from) do
      out[k] = v
    end
  end
  return out
end


local function shown(data)
  return vs.jsonify(data, { indent = 0 })
end

-- Changes an answer where a later one would show it: at its top and below it.
local function change(data)
  data.list[2].deep = "changed"
  data.id = "changed"
end

local function quoted(size)
  return '"' .. string.rep("x", size - 2) .. '"'
end


local function default_server(fctx, fullurl, fetchdef)
  local method = ascii.upper(fetchdef["method"] or "GET")
  if method == "GET" then
    return make_response(200, { ok = true, method = method })
  end
  return make_response(200, { ok = true, method = method, echo = fetchdef["body"] })
end


-- A server that records every call; `reply(n, fetchdef)` may customise
-- the n-th response.
local function recording_server(reply)
  local calls = {}
  local function server(fctx, fullurl, fetchdef)
    table.insert(calls, { url = fullurl, fetchdef = fetchdef })
    if reply ~= nil then
      return reply(#calls, fetchdef)
    end
    return make_response(200, { ok = true, n = #calls })
  end
  return { server = server, calls = calls }
end


-- Which request argument an operation reads, as the generated Context decides.
local function op_input(opname)
  if opname == "create" or opname == "update" or opname == "patch" then
    return "data"
  end
  return "match"
end


local function default_method(opname)
  if opname == "create" then return "POST" end
  if opname == "update" or opname == "patch" then return "PATCH" end
  if opname == "remove" then return "DELETE" end
  return "GET"
end


-- Construct a fake client wired with the given features (in init order)
-- and a mini operation pipeline. `spec.features` is a list of
-- { name = ..., options = ... }.
local function make_client(spec)
  local base = spec.base or "http://api.test"
  local server = spec.server or default_server

  -- Every feature cleans what it emits, so the fake utility carries the real
  -- clean seam beside the transport.
  local cleanmod = require("utility.clean")
  local utility = {
    fetcher = server,
    clean = cleanmod.clean,
    clean_add = cleanmod.clean_add,
    clean_add_call = cleanmod.clean_add_call,
  }

  local client = {
    mode = "test",
    features = {},
    _options = runner.at_path({ base = base, headers = spec.headers or {}, feature = {} }),
  }
  function client:options()
    local out = vs.clone(self._options)
    if type(out) == "table" then
      return out
    end
    return {}
  end

  local idseq = 0
  local function make_ctx(over)
    idseq = idseq + 1
    local ctx = {
      id = "C" .. idseq,
      client = client,
      utility = utility,
      out = {},
      ctrl = over.ctrl or {},
      meta = {},
      op = over.op,
      point = over.point,
      entity = over.entity,
      reqdata = over.reqdata or {},
      reqmatch = over.reqmatch or {},
      -- The clean registry make_options builds, beside the options.
      cleancfg = spec.cleancfg,
    }
    function ctx:make_error(code, msg)
      return make_err(code, msg)
    end
    return ctx
  end

  local function feature_hook(ctx, name)
    for _, f in ipairs(client.features) do
      local fn = f[name]
      if type(fn) == "function" then
        fn(f, ctx)
      end
    end
  end

  local rootctx = make_ctx({ op = { name = "root", entity = "_" } })

  -- Instantiate + init the requested features (skipping any not present
  -- in this SDK). PostConstruct fires via ready(), as in the real client.
  for _, fspec in ipairs(spec.features) do
    if has_feature(fspec.name) then
      local f = make_feature(fspec.name)
      local fopts = { active = true }
      for k, v in pairs(fspec.options or {}) do
        fopts[k] = v
      end
      client._options.feature[f:get_name()] = fopts
      f:init(rootctx, fopts)
      table.insert(client.features, f)
    end
  end

  local function build_url(sp)
    local q = sp.query or {}
    local keys = {}
    for k, v in pairs(q) do
      if v ~= nil then
        table.insert(keys, k)
      end
    end
    table.sort(keys, ascii.less)
    local parts = {}
    for _, k in ipairs(keys) do
      table.insert(parts, vs.escurl(tostring(k)) .. "=" .. vs.escurl(tostring(q[k])))
    end
    local qs = table.concat(parts, "&")
    if qs ~= "" then
      return sp.base .. (sp.path or "") .. "?" .. qs
    end
    return sp.base .. (sp.path or "")
  end

  local function populate_result(ctx, response, rerr)
    local result = { ok = false, status = -1, statusText = "", headers = {} }
    ctx.result = result

    if rerr ~= nil then
      result.err = rerr
      return
    end
    if response == nil then
      result.err = make_err("no_response", "response: nil")
      return
    end
    result.status = response["status"]
    result.statusText = response["statusText"]
    if type(response["headers"]) == "table" then
      for k, v in pairs(response["headers"]) do
        result.headers[k] = v
      end
    end
    if type(response["json"]) == "function" then
      local ok, body = pcall(response["json"])
      if ok then
        result.body = body
      end
    end
    result.text = response["body"]
    result.resdata = result.body
    if type(result.status) == "number" and result.status >= 400 then
      result.err = make_err("request_status",
        "request: " .. result.status .. ": " .. tostring(result.statusText))
    end
    if result.err == nil then
      result.ok = true
    end
  end

  local h = {
    client = client,
    utility = utility,
    rootctx = rootctx,
  }

  -- Fire PostConstruct (the real client does this at construction).
  function h.ready()
    feature_hook(rootctx, "PostConstruct")
  end

  function h.feature(name)
    for _, f in ipairs(client.features) do
      if f:get_name() == name then
        return f
      end
    end
    return nil
  end

  -- Run one operation through the mini pipeline (mirrors the generated
  -- _run_op: hook, short-circuit, make*, hook, ...).
  function h.op(o)
    o = o or {}
    local entity = o.entity or "widget"
    local opname = o.op or "load"
    local method = o.method or default_method(opname)

    local ctx = make_ctx({
      op = { name = opname, entity = entity, input = op_input(opname) },
      point = o.point,
      entity = { name = entity },
      ctrl = o.ctrl or {},
      reqdata = o.reqdata,
      reqmatch = o.reqmatch,
    })

    feature_hook(ctx, "PostConstructEntity")

    feature_hook(ctx, "PrePoint")
    if is_err(ctx.out["point"]) then
      ctx.ctrl.err = ctx.out["point"]
      feature_hook(ctx, "PreUnexpected")
      return { ok = false, error = ctx.out["point"], result = ctx.result, ctx = ctx }
    end

    feature_hook(ctx, "PreSpec")
    if ctx.out["spec"] ~= nil then
      ctx.spec = ctx.out["spec"]
    else
      local headers = {}
      for k, v in pairs(spec.headers or {}) do
        headers[k] = v
      end
      for k, v in pairs(o.headers or {}) do
        headers[k] = v
      end
      local query = {}
      for k, v in pairs(o.query or {}) do
        query[k] = v
      end
      ctx.spec = {
        method = method,
        base = base,
        path = o.path or ("/" .. entity),
        params = {},
        headers = headers,
        query = query,
        body = o.body,
        step = "start",
      }
    end

    feature_hook(ctx, "PreRequest")
    ctx.spec.url = build_url(ctx.spec)

    local response, rerr
    if ctx.out["request"] ~= nil then
      response = ctx.out["request"]
    else
      local body = ctx.spec.body
      local fetchdef = {
        url = ctx.spec.url,
        method = ctx.spec.method,
        headers = ctx.spec.headers,
        -- Serialised, as make_fetch_def serialises a structured body.
        body = type(body) == "table" and vs.jsonify(body, { indent = 0 }) or body,
        signal = ctx.ctrl.signal,
        transfer = ctx.ctrl.transfer,
        reopen = o.reopen,
      }
      ctx.out["fetchdef"] = fetchdef
      response, rerr = utility.fetcher(ctx, fetchdef.url, fetchdef)
    end
    ctx.response = response

    feature_hook(ctx, "PreResponse")
    populate_result(ctx, response, rerr)
    feature_hook(ctx, "PreResult")
    feature_hook(ctx, "PreDone")

    if ctx.result ~= nil and ctx.result.ok then
      return { ok = true, data = ctx.result.resdata, result = ctx.result, ctx = ctx }
    end

    local err = (ctx.result ~= nil and ctx.result.err) or
      make_err("op_failed", "operation failed")
    ctx.ctrl.err = err
    feature_hook(ctx, "PreUnexpected")
    return { ok = false, error = err, result = ctx.result, ctx = ctx }
  end

  return h
end


describe("feature", function()

  it("at least the test feature is present", function()
    assert.is_true(has_feature("test"))
  end)


  -- netsim --------------------------------------------------------------
  if has_feature("netsim") then describe("netsim", function()

    it("keeps the last max records", function()
      for _, case in ipairs(MAX_CASES) do
        local records, kept, options = table.unpack(case)
        local h = make_client({ features = {
          { name = "netsim", options = with({ errorTimes = 1, failTimes = 2 }, options) },
        } })
        for _ = 1, records do
          h.op()
        end
        local track = h.client._netsim
        assert.are.equal(records, track.calls)
        assert.are.equal(kept, #track.applied)
        assert.are.equal(kept > 0 and 503 or nil, kept > 0 and track.applied[1].failStatus or nil)
      end
    end)

    it("fixed latency then delegate", function()
      local clock = make_clock()
      local h = make_client({ features = {
        { name = "netsim", options = { latency = 250, sleep = clock.sleep } },
      } })
      local res = h.op({ op = "load", ctrl = { explain = {} } })
      assert.is_true(res.ok)
      assert.are.equal(250, clock.time())
      assert.are.equal(1, h.client._netsim.calls)
    end)

    it("ranged latency samples within [min,max)", function()
      local clock = make_clock()
      local h = make_client({ features = {
        { name = "netsim", options = {
          latency = { min = 100, max = 300 }, seed = 7, sleep = clock.sleep } },
      } })
      h.op({ op = "load" })
      assert.is_true(clock.time() >= 100 and clock.time() < 300,
        "latency in range, got " .. clock.time())
    end)

    it("equal min/max latency is exact", function()
      local clock = make_clock()
      local h = make_client({ features = {
        { name = "netsim", options = {
          latency = { min = 50, max = 50 }, sleep = clock.sleep } },
      } })
      h.op({ op = "load" })
      assert.are.equal(50, clock.time())
    end)

    it("failTimes returns a retryable status", function()
      local h = make_client({ features = {
        { name = "netsim", options = { failTimes = 2, failStatus = 503 } },
      } })
      assert.are.equal(503, h.op({ op = "load" }).result.status)
      assert.are.equal(503, h.op({ op = "load" }).result.status)
      assert.is_true(h.op({ op = "load" }).ok)
    end)

    it("failEvery fails every Nth call", function()
      local h = make_client({ features = {
        { name = "netsim", options = { failEvery = 2 } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
      assert.is_false(h.op({ op = "load" }).ok)
      assert.is_true(h.op({ op = "load" }).ok)
    end)

    it("failRate with a seed is deterministic", function()
      local h = make_client({ features = {
        { name = "netsim", options = { failRate = 1, seed = 5 } },
      } })
      assert.is_false(h.op({ op = "load" }).ok)
    end)

    it("errorTimes returns a connection error", function()
      local h = make_client({ features = {
        { name = "netsim", options = { errorTimes = 1 } },
      } })
      assert.are.equal("netsim_conn", h.op({ op = "load" }).error.code)
    end)

    it("offline fails every call", function()
      local h = make_client({ features = {
        { name = "netsim", options = { offline = true } },
      } })
      assert.are.equal("netsim_offline", h.op({ op = "load" }).error.code)
    end)

    it("rateLimitTimes returns 429 + Retry-After", function()
      local h = make_client({ features = {
        { name = "netsim", options = { rateLimitTimes = 1, retryAfter = 3 } },
      } })
      local res = h.op({ op = "load" })
      assert.are.equal(429, res.result.status)
      assert.are.equal("3", res.result.headers["retry-after"])
    end)

    it("inactive netsim does not wrap", function()
      local h = make_client({ features = {
        { name = "netsim", options = { active = false } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
      assert.is_nil(h.client._netsim)
    end)

    it("no latency option delays nothing", function()
      local h = make_client({ features = { { name = "netsim", options = {} } } })
      assert.is_true(h.op({ op = "load" }).ok)
    end)
  end) end


  -- body faults ---------------------------------------------------------
  -- The body faults of netsim and of the test feature's net block, one
  -- implementation behind both: each fetcher is driven on its own answers.
  if has_feature("netsim") or has_feature("test") then describe("body faults", function()
    local MOVING = { transfer = { slot = "", direction = "read" } }

    local function fetchers(net, status, body)
      local inner = function()
        local chunks = { "abcde", "fghij" }
        local res = make_response(status or 200, nil)
        res.body = nil
        if body ~= false then
          res.stream = function() return table.remove(chunks, 1) end
        end
        return res, nil
      end
      local out = {}
      if has_feature("netsim") then
        local opts = {}
        for k, v in pairs(net) do opts[k] = v end
        local h = make_client({ server = inner, features = { { name = "netsim", options = opts } } })
        out[#out + 1] = { "netsim", h.rootctx, h.utility.fetcher }
      end
      if has_feature("test") then
        local h = make_client({ server = inner, features = {} })
        out[#out + 1] = { "test", h.rootctx, make_feature("test"):make_netsim(net, inner) }
      end
      return out
    end

    local function drained(res)
      local got = {}
      while true do
        local ok, chunk = pcall(res.stream)
        if not ok then
          return table.concat(got), chunk.code
        end
        if chunk == nil then
          return table.concat(got), nil
        end
        got[#got + 1] = chunk
      end
    end

    it("a cut fails the body once, after its bytes", function()
      for _, f in ipairs(fetchers({ body = { cut = { after = 4, times = 1 } } })) do
        local res = f[3](f[2], "u", MOVING)
        assert.are.equal(200, res.status, f[1])
        assert.are.same({ "abcd", "netsim_cut" }, { drained(res) }, f[1])
        assert.are.same({ "abcdefghij" }, { drained(f[3](f[2], "u", MOVING)) }, f[1])
      end
    end)

    it("a corrupt byte is flipped in as many answers as times says", function()
      local flipped = "abcdef" .. string.char(string.byte("g") ~ 0xff) .. "hij"
      for _, f in ipairs(fetchers({ body = { corrupt = { at = 6, times = 2 } } })) do
        assert.are.same({ flipped }, { drained(f[3](f[2], "u", MOVING)) }, f[1])
        assert.are.same({ flipped }, { drained(f[3](f[2], "u", MOVING)) }, f[1])
        assert.are.same({ "abcdefghij" }, { drained(f[3](f[2], "u", MOVING)) }, f[1])
      end
    end)

    it("a stall waits through the injected sleep", function()
      local slept = {}
      local net = { sleep = function(ms) slept[#slept + 1] = ms end,
        body = { stall = { after = 3, ms = 250 } } }
      for _, f in ipairs(fetchers(net)) do
        slept = {}
        assert.are.same({ "abcdefghij" }, { drained(f[3](f[2], "u", MOVING)) }, f[1])
        assert.are.same({ 250 }, slept, f[1])
      end
    end)

    it("an error answer and an answer with no body are untouched", function()
      local net = { body = { cut = { after = 1 } } }
      for _, f in ipairs(fetchers(net, 404)) do
        assert.are.same({ "abcdefghij" }, { drained(f[3](f[2], "u", MOVING)) }, f[1])
      end
      for _, f in ipairs(fetchers(net, 200, false)) do
        local res = f[3](f[2], "u", MOVING)
        assert.is_nil(res.stream, f[1])
        assert.is_nil(res.body, f[1])
      end
    end)

    it("H38: a body fault touches only a transfer, and times -1 counts as one", function()
      for _, f in ipairs(fetchers({ body = { cut = { after = 2, times = -1 } } })) do
        assert.are.same({ "abcdefghij" }, { drained(f[3](f[2], "u", {})) }, f[1])
        assert.are.same({ "ab", "netsim_cut" }, { drained(f[3](f[2], "u", MOVING)) }, f[1])
        assert.are.same({ "abcdefghij" }, { drained(f[3](f[2], "u", MOVING)) }, f[1])
      end
    end)
  end) end


  -- retry ---------------------------------------------------------------
  if has_feature("retry") then describe("retry", function()

    it("keeps the last max records", function()
      for _, case in ipairs(MAX_CASES) do
        local records, kept, options = table.unpack(case)
        local clock = make_clock()
        local rec = recording_server(function(n) return make_response(n <= records and 503 or 200, {}) end)
        local h = make_client({ features = {
          { name = "retry", options = with({
            retries = records, minDelay = 1, factor = 1, jitter = false, sleep = clock.sleep }, options) },
        }, server = rec.server })
        assert.is_true(h.op().ok)
        local track = h.client._retry
        assert.are.equal(records, track.attempts)
        assert.are.equal(kept, #track.retries)
        assert.are.equal(kept > 0 and 2 or nil, kept > 0 and track.retries[1].attempt or nil)
      end
    end)

    if has_feature("netsim") then it("retries transient failures then succeeds", function()
      local clock = make_clock()
      local h = make_client({ features = {
        { name = "netsim", options = { failTimes = 2, failStatus = 503 } },
        { name = "retry", options = {
          retries = 3, minDelay = 10, jitter = false, sleep = clock.sleep } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
      assert.are.equal(2, h.client._retry.attempts)
    end) end

    if has_feature("netsim") then it("gives up after the budget", function()
      local clock = make_clock()
      local h = make_client({ features = {
        { name = "netsim", options = { failTimes = 9, failStatus = 500 } },
        { name = "retry", options = {
          retries = 2, minDelay = 1, jitter = false, sleep = clock.sleep } },
      } })
      assert.are.equal(500, h.op({ op = "load" }).result.status)
    end) end

    it("does not retry a non-retryable status", function()
      local rec = recording_server(function() return make_response(404) end)
      local h = make_client({ features = {
        { name = "retry", options = { retries = 3, minDelay = 0 } },
      }, server = rec.server })
      h.op({ op = "load" })
      assert.are.equal(1, #rec.calls)
    end)

    it("retries a transport error then surfaces it when exhausted", function()
      local clock = make_clock()
      local n = 0
      local function server()
        n = n + 1
        return nil, make_err("boom", "boom")
      end
      local h = make_client({ features = {
        { name = "retry", options = {
          retries = 2, minDelay = 1, jitter = false, sleep = clock.sleep } },
      }, server = server })
      local res = h.op({ op = "load" })
      assert.is_false(res.ok)
      assert.are.equal(3, n)
    end)

    if has_feature("netsim") then it("honours a server Retry-After", function()
      local clock = make_clock()
      local h = make_client({ features = {
        { name = "netsim", options = { rateLimitTimes = 1, retryAfter = 2 } },
        { name = "retry", options = {
          retries = 2, minDelay = 10, maxDelay = 60000,
          jitter = false, sleep = clock.sleep } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
      assert.are.equal(2000, clock.time())
    end) end

    if has_feature("netsim") then it("default jitter path still succeeds", function()
      local h = make_client({ features = {
        { name = "netsim", options = { failTimes = 1 } },
        { name = "retry", options = { retries = 2, minDelay = 0 } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
    end) end

    it("inactive retry does not wrap", function()
      local rec = recording_server(function() return make_response(503) end)
      local h = make_client({ features = {
        { name = "retry", options = { active = false } },
      }, server = rec.server })
      h.op({ op = "load" })
      assert.are.equal(1, #rec.calls)
    end)

    it("does not repeat a refusal of the SDK's own, but a failure", function()
      local once, thrice = { 1, 0, 0 }, { 3, 2, 3 }
      for code, want in pairs({
        fetch_getonly_block = once, fetch_tls = once, hmac_secret = once, request_aborted = once,
        request_body_encode = once, timeout = thrice, netsim_conn = thrice, [""] = thrice,
      }) do
        local clock = make_clock()
        local calls = 0
        local h = make_client({ features = {
          { name = "retry", options = {
            retries = 2, minDelay = 1, jitter = false, sleep = clock.sleep } },
        }, server = function()
          calls = calls + 1
          return nil, code == "" and "no answer" or make_err(code, "no answer")
        end })
        assert.is_false(h.op({ op = "load" }).ok)
        local records = (h.client._retry or { retries = {} }).retries
        assert.are.same(want, { calls, #records, clock.time() }, code)
      end
    end)

    it("refuses a fingerprint that is none once", function()
      local clock = make_clock()
      local client = require("project-name-_sdk").new(runner.at_path({
        base = "https://127.0.0.1:1", auth = { active = false }, tls = { fingerprint = "none" },
        feature = { retry = { active = true, sleep = clock.sleep } } }))
      local res = client:direct({ path = "/w" })
      assert.are.same({ "fetch_tls", 0 }, { res.err.code, clock.time() })
    end)

    it("retries a nil transport result", function()
      local n = 0
      local function server()
        n = n + 1
        if n < 2 then
          return nil
        end
        return make_response(200, { ok = true })
      end
      local h = make_client({ features = {
        { name = "retry", options = { retries = 3, minDelay = 0 } },
      }, server = server })
      assert.is_true(h.op({ op = "load" }).ok)
      assert.are.equal(2, n)
    end)

    it("non-numeric status is not retryable", function()
      local rec = recording_server(function()
        return { status = "weird", json = function() return {} end, headers = {} }
      end)
      local h = make_client({ features = {
        { name = "retry", options = { retries = 3, minDelay = 0 } },
      }, server = rec.server })
      h.op({ op = "load" })
      assert.are.equal(1, #rec.calls)
    end)

    it("an answer it tries again after is let go once", function()
      local clock = make_clock()
      local answers = {}
      local rec = recording_server(function(n)
        answers[n] = held(n < 3 and 503 or 200)
        return answers[n]
      end)
      local h = make_client({ features = {
        { name = "retry", options = {
          retries = 3, minDelay = 1, jitter = false, sleep = clock.sleep } },
      }, server = rec.server })
      assert.is_true(h.op({ op = "load" }).ok)
      local released = {}
      for i, answer in ipairs(answers) do released[i] = answer.released end
      assert.are.same({ 1, 1, 0 }, released,
        "the answers were let go [" .. table.concat(released, ", ") .. "] time(s)")
    end)

    it("an answer in hand as the wait is aborted is let go once", function()
      local stopped = false
      local answer = held(503)
      local rec = recording_server(function() return answer end)
      local h = make_client({ features = {
        { name = "retry", options = { retries = 3, minDelay = 1, jitter = false,
          sleep = function() stopped = true end } },
      }, server = rec.server })
      local res = h.op({ op = "load", ctrl = { signal = function() return stopped end } })
      assert.are.equal("request_aborted", res.error and res.error.code)
      assert.are.equal(1, answer.released, "the answer was let go " .. answer.released .. " time(s)")
    end)
  end) end


  -- timeout -------------------------------------------------------------
  -- Lua transports are synchronous: the timeout feature applies a
  -- wall-clock deadline after the attempt rather than racing it, so the
  -- shared virtual clock stands in for elapsed transport time.
  -- A signal answering true soon after the call starts ends each wait at once,
  -- and the call fails as request_aborted. The waits spin on os.clock, so the
  -- signal does.
  describe("cancel", function()

    local function cancelling()
      local finish = os.clock() + 0.05
      return { signal = function() return os.clock() >= finish end }
    end

    local function assert_aborted(res, started)
      assert.is_false(res.ok)
      assert.are.equal("request_aborted", res.error.code)
      assert.is_true(os.clock() - started < 5)
    end

    if has_feature("retry") then it("a cancel ends the retry backoff", function()
      local rec = recording_server(function() return make_response(503) end)
      local h = make_client({ features = {
        { name = "retry", options = {
          retries = 3, minDelay = 20000, maxDelay = 20000, jitter = false } },
      }, server = rec.server })
      local started = os.clock()
      assert_aborted(h.op({ op = "load", ctrl = cancelling() }), started)
      assert.are.equal(1, #rec.calls)
    end) end

    if has_feature("netsim") then it("a cancel ends the netsim latency", function()
      local h = make_client({ features = {
        { name = "netsim", options = { latency = 20000 } },
      } })
      local started = os.clock()
      assert_aborted(h.op({ op = "load", ctrl = cancelling() }), started)
    end) end

    if has_feature("ratelimit") then it("a cancel ends the ratelimit wait", function()
      local h = make_client({ features = {
        { name = "ratelimit", options = { rate = 0.05, burst = 1 } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
      local started = os.clock()
      assert_aborted(h.op({ op = "load", ctrl = cancelling() }), started)
    end) end

  end)

  if has_feature("timeout") then describe("timeout", function()

    if has_feature("netsim") then it("a slow request times out", function()
      local clock = make_clock()
      local h = make_client({ features = {
        { name = "netsim", options = { latency = 80, sleep = clock.sleep } },
        { name = "timeout", options = { ms = 10, now = clock.now } },
      } })
      local res = h.op({ op = "load" })
      assert.are.equal("timeout", res.error.code)
      assert.are.equal(1, h.client._timeout.count)
    end) end

    it("a fast request passes through", function()
      local clock = make_clock()
      local h = make_client({ features = {
        { name = "timeout", options = { ms = 1000, now = clock.now } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
    end)

    it("ms<=0 disables the timeout", function()
      local h = make_client({ features = {
        { name = "timeout", options = { ms = 0 } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
    end)

    it("inactive timeout does not wrap", function()
      local h = make_client({ features = {
        { name = "timeout", options = { active = false } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
    end)

    it("an answer that comes after the deadline is let go once", function()
      local clock = make_clock()
      local answer = held(200)
      local function server()
        clock.advance(80)
        return answer
      end
      local h = make_client({ features = {
        { name = "timeout", options = { ms = 10, now = clock.now } },
      }, server = server })
      local res = h.op({ op = "load" })
      assert.are.equal("timeout", res.error and res.error.code)
      assert.are.equal(1, answer.released, "the late answer was let go " .. answer.released .. " time(s)")
    end)

    if has_feature("retry") and pcall(require, "socket") then it("a deadline ends the retry beneath it", function()
      local socket = require("socket")
      local asked = 0
      local function server(_, _, fetchdef)
        asked = asked + 1
        local finish = socket.gettime() + 5
        while socket.gettime() < finish and not fetchdef.signal() do
          socket.sleep(0.005)
        end
        return nil, "the request was ended"
      end
      local h = make_client({ features = {
        { name = "retry", options = { minDelay = 1 } },
        { name = "timeout", options = { ms = 30 } },
      }, server = server })
      local res = h.op({ op = "load" })
      assert.are.equal("timeout", res.error and res.error.code)
      assert.are.equal(1, asked, "requests")
    end) end

    -- Answers /quick after a tenth of a second. The others are never done:
    -- /still says nothing, /half stops inside its body, /slow drips it.
    local live_server = [[
      local socket = require("socket")
      local server = assert(socket.bind("127.0.0.1", 0))
      server:settimeout(20)
      io.stdout:write(select(2, server:getsockname()), "\n")
      io.stdout:flush()
      local head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: "
      while true do
        local sock = server:accept()
        if not sock then break end
        sock:settimeout(20)
        local path = string.match(sock:receive("*l") or "", "^%S+ (%S+)")
        repeat local line = sock:receive("*l") until line == nil or line == ""
        if path == "/stop" then break end
        if path == "/quick" then
          socket.sleep(0.1)
          sock:send(head .. "2\r\n\r\n{}")
        elseif path == "/half" then
          sock:send(head .. "400\r\n\r\n{")
        elseif path == "/slow" then
          sock:send(head .. "400\r\n\r\n")
          for _ = 1, 400 do
            if not sock:send(" ") then break end
            socket.sleep(0.02)
          end
        end
        sock:receive(1)
        sock:close()
      end
    ]]

    local has_socket = pcall(require, "socket.http")

    -- Runs `work` with a function that calls one of the server's paths under
    -- a deadline, and answers the envelope and the seconds it took.
    local function live(work)
      local first = 0
      while arg and arg[first - 1] ~= nil do first = first - 1 end
      local lua = arg and first < 0 and arg[first] or "lua"
      local script = os.tmpname()
      local f = assert(io.open(script, "w"))
      f:write(string.format("package.path = %q\npackage.cpath = %q\n", package.path, package.cpath), live_server)
      f:close()
      local child = assert(io.popen(string.format("%q %q", lua, script)))
      local port = assert(child:read("*l"))
      local socket = require("socket")
      local ok, err = pcall(work, function(path, ms)
        local client = require("project-name-_sdk").new(runner.at_path({
          base = "http://127.0.0.1:" .. port, auth = { active = false },
          feature = { timeout = { active = true, ms = ms }, retry = { active = false }, cache = { active = false } },
        }))
        local started = socket.gettime()
        local res = client:direct({ path = path, method = "GET" })
        return res, socket.gettime() - started
      end)
      local stop = socket.connect("127.0.0.1", tonumber(port))
      if stop then
        stop:send("GET /stop HTTP/1.0\r\n\r\n")
        stop:close()
      end
      child:close()
      os.remove(script)
      assert(ok, err)
    end

    ;(has_socket and it or pending)("an answer in time is no timeout when the second turns", function()
      live(function(call)
        for _ = 1, 12 do
          local res = call("quick", 900)
          assert.is_true(res.ok, tostring(res.err))
        end
      end)
    end)

    ;(has_socket and it or pending)("the deadline ends a call whose server is not done", function()
      live(function(call)
        for _, path in ipairs({ "still", "half", "slow" }) do
          local res, took = call(path, 300)
          assert.are.equal("timeout", type(res.err) == "table" and res.err.code or tostring(res.err), path)
          assert.is_true(took < 5, path .. " took " .. took .. " seconds")
        end
      end)
    end)
  end) end


  -- clock ---------------------------------------------------------------
  describe("clock", function()
    for _, name in ipairs({ "audit", "cache", "debug", "metrics", "ratelimit", "telemetry" }) do
      if has_feature(name) then
        (pcall(require, "socket") and it or pending)(name .. " counts in milliseconds", function()
          local feature = make_feature(name)
          feature.options = {}
          local began = feature:_now()
          require("socket").sleep(0.03)
          local took = feature:_now() - began
          assert.is_true(0 < took and took < 900, "it counted " .. took .. " ms in 30")
        end)
      end
    end
  end)


  -- ratelimit -----------------------------------------------------------
  if has_feature("ratelimit") then describe("ratelimit", function()

    it("throttles once the burst is spent", function()
      local clock = make_clock()
      local h = make_client({ features = {
        { name = "ratelimit", options = {
          rate = 1, burst = 2, now = clock.now, sleep = clock.sleep } },
      } })
      h.op({ op = "load" })
      h.op({ op = "load" })
      h.op({ op = "load" })
      assert.are.equal(1, h.client._ratelimit.throttled)
      assert.is_true(clock.time() > 0)
    end)

    it("burst defaults to rate and refills over time", function()
      local clock = make_clock()
      local h = make_client({ features = {
        { name = "ratelimit", options = {
          rate = 2, now = clock.now, sleep = clock.sleep } },
      } })
      h.op({ op = "load" })
      h.op({ op = "load" })
      clock.advance(1000) -- refill
      h.op({ op = "load" })
      local throttled = h.client._ratelimit == nil and 0 or h.client._ratelimit.throttled
      assert.are.equal(0, throttled)
    end)

    it("inactive ratelimit does not wrap", function()
      local h = make_client({ features = {
        { name = "ratelimit", options = { active = false } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
    end)
  end) end


  -- cache ---------------------------------------------------------------
  if has_feature("cache") then describe("cache", function()

    it("serves a repeated read from cache", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000 } },
      }, server = rec.server })
      local a = h.op({ op = "load", path = "/w/1" })
      local b = h.op({ op = "load", path = "/w/1" })
      assert.are.equal(1, #rec.calls)
      assert.are.same(a.data, b.data)
      assert.are.equal(1, h.client._cache.hit)
    end)

    it("does not cache non-GET", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "cache" },
      }, server = rec.server })
      h.op({ op = "create", path = "/w" })
      h.op({ op = "create", path = "/w" })
      assert.are.equal(2, #rec.calls)
    end)

    it("does not cache a non-2xx (bypass)", function()
      local rec = recording_server(function() return make_response(500) end)
      local h = make_client({ features = {
        { name = "cache" },
      }, server = rec.server })
      h.op({ op = "load", path = "/w" })
      h.op({ op = "load", path = "/w" })
      assert.are.equal(2, #rec.calls)
      assert.are.equal(2, h.client._cache.bypass)
    end)

    it("passes a body that declares another type than JSON by, unread", function()
      local sent = {}
      local rec = recording_server(function()
        local res = make_response(200, nil, { ["content-type"] = "audio/wav" })
        sent[#sent + 1] = res
        return res
      end)
      local h = make_client({ features = {
        { name = "cache" },
      }, server = rec.server })
      local a = h.op({ op = "load", path = "/w/1/audio" })
      local b = h.op({ op = "load", path = "/w/1/audio" })
      assert.are.equal(2, #rec.calls, "the body was stored")
      assert.are.equal(sent[1], a.ctx.response, "the cache handed on a copy it had read")
      assert.are.equal(sent[2], b.ctx.response)
      assert.are.equal(2, h.client._cache.bypass)
    end)

    it("does not cache an answer that says to ask again", function()
      local rec = recording_server(function(n)
        return make_response(202, { n = n }, n == 2 and {} or { ["Retry-After"] = "1" })
      end)
      local h, seen = make_client({ features = { { name = "cache" } }, server = rec.server }), {}
      for i = 1, 3 do seen[i] = h.op({ op = "load", path = "/w" }).data.n end
      assert.are.same({ 1, 2, 2 }, seen)
      assert.are.same({ hit = 1, miss = 1, bypass = 1 }, h.client._cache)
    end)

    it("asks each time for the answer of a point that hands out a link to a file", function()
      local rec = recording_server(function(n)
        return make_texted('{"url":"https://files.example.test/e1?sig=' .. n .. '"}')
      end)
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000 } },
      }, server = rec.server })
      local function load(point)
        return h.op({ op = "load", path = "/episode/e1/audio-link", point = point }).data.url
      end

      local linked = { links = { { url = "url", slot = "audio", dir = "read" } } }
      assert.are.equal("https://files.example.test/e1?sig=1", load(linked))
      assert.are.equal("https://files.example.test/e1?sig=2", load(linked))
      assert.are.same({ hit = 0, miss = 0, bypass = 2 }, h.client._cache)
      assert.is_nil(next(h.feature("cache").store))

      -- Another point's answer is stored as before.
      assert.are.equal(load({}), load({}))
      assert.are.equal(3, #rec.calls)
    end)

    it("lets go once an answer the replay stands in for, its body unread", function()
      local shapes = {}
      for _, shape in ipairs({ { "no reader", false, nil }, { "a null body", true, nil },
          { "read by its json", true, nil }, { "another type than json", false, "audio/wav" } }) do
        local name, reads, mtype = shape[1], shape[2], shape[3]
        local answer = held(200)
        if not reads then
          answer.json = nil
        end
        if name == "a null body" then
          answer.body = require("dkjson").null
        end
        if mtype ~= nil then
          answer.headers = { ["content-type"] = mtype }
        end
        local rec = recording_server(function() return answer end)
        make_client({ features = { { name = "cache" } }, server = rec.server }).op({ op = "load", path = "/w/1" })
        shapes[name] = answer.released
      end
      assert.are.same({ ["no reader"] = 1, ["a null body"] = 1, ["read by its json"] = 0,
        ["another type than json"] = 0 }, shapes)
    end)

    it("re-fetches after the ttl", function()
      local clock = make_clock()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 1000, now = clock.now } },
      }, server = rec.server })
      h.op({ op = "load", path = "/w" })
      clock.advance(1500)
      h.op({ op = "load", path = "/w" })
      assert.are.equal(2, #rec.calls)
    end)

    it("evicts the oldest entry past max", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000, max = 1 } },
      }, server = rec.server })
      h.op({ op = "load", path = "/a" })
      h.op({ op = "load", path = "/b" }) -- evicts /a
      h.op({ op = "load", path = "/a" }) -- miss again
      assert.are.equal(3, #rec.calls)
    end)

    it("inactive cache does not wrap", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "cache", options = { active = false } },
      }, server = rec.server })
      h.op({ op = "load", path = "/x" })
      h.op({ op = "load", path = "/x" })
      assert.are.equal(2, #rec.calls)
    end)

    -- The reference vectors of the SipHash paper: key 00..0f, message 00..len-1.
    it("matches the SipHash reference vectors", function()
      local CacheFeature = require("feature.cache_feature")
      local bytes = {}
      for i = 0, 63 do bytes[#bytes + 1] = string.char(i) end
      local msg = table.concat(bytes)
      local key = string.sub(msg, 1, 16)
      for _, v in ipairs({
        { 0, "726fdb47dd0e0e31" },
        { 1, "74f839c593dc67fd" },
        { 2, "0d6c8009d9a94f5a" },
        { 3, "85676696d7fb7e2d" },
        { 4, "cf2794e0277187b7" },
        { 5, "18765564cd99a68d" },
        { 6, "cbc9466e58fee3ce" },
        { 7, "ab0200f58b01d137" },
        { 8, "93f5f5799a932462" },
        { 15, "a129ca6149be45e5" },
        { 16, "3f2acc7f57c29bdb" },
        { 63, "958a324ceb064572" },
      }) do
        assert.are.equal(v[2], string.format("%016x", CacheFeature._siphash24(key, string.sub(msg, 1, v[1]))))
      end
    end)

    it("gives each answer a body of its own", function()
      local text = '{"bare":{},"empty":[],"id":"w1","list":[1,{"deep":true}],"part":1.5,"whole":3}'
      local rec = recording_server(function() return make_texted(text) end)
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000 } },
      }, server = rec.server })
      local miss = h.op({ op = "load", path = "/w/1" })
      local hit = h.op({ op = "load", path = "/w/1" })
      for _, answer in ipairs({ miss, hit }) do
        assert.are.equal(text, shown(answer.data))
        assert.are.equal("integer", math.type(answer.data.whole))
        change(answer.data)
        assert.are.equal(text, shown(h.op({ op = "load", path = "/w/1" }).data))
      end
      assert.are.equal(1, #rec.calls)
      assert.are.equal(text, hit.ctx.response.body)
      -- An entry counts the values it holds beside its text.
      assert.are.equal(#text, h.feature("cache").size)
    end)

    it("keeps a byte-order mark in the text alone", function()
      local text = '\239\187\191{"id":"w1"}'
      local rec = recording_server(function()
        local res = make_texted('{"id":"w1"}')
        res.body = text
        return res
      end)
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000 } },
      }, server = rec.server })
      for _ = 1, 2 do
        local answer = h.op({ op = "load", path = "/w/1" })
        assert.are.equal('{"id":"w1"}', shown(answer.data))
        assert.are.equal(text, answer.ctx.response.body)
      end
      assert.are.equal(1, #rec.calls)
      assert.are.equal(#text, h.feature("cache").size)
    end)

    -- Read from its text, the float would be an integer.
    it("gives values back as the transport gave them", function()
      for _, text in ipairs({ "not-used", '{"id":"w1","list":[1,{"deep":true}],"moons":3}' }) do
        local seed = media.read_json('{"id":"w1","list":[1,{"deep":true}],"moons":3.0}')
        local want = shown(seed)
        local rec = recording_server(function()
          local res = make_response(200, seed)
          res.body = text
          return res
        end)
        local h = make_client({ features = {
          { name = "cache", options = { ttl = 10000 } },
        }, server = rec.server })
        for _ = 1, 2 do
          local seen = h.op({ op = "load", path = "/w/1" }).data
          assert.are.equal(want, shown(seen))
          assert.are.equal("float", math.type(seen.moons))
          change(seen)
          assert.are.equal(want, shown(seed), "a change reached the transport's own value")
        end
        seed.id = "theirs"
        assert.are.equal(want, shown(h.op({ op = "load", path = "/w/1" }).data))
        assert.are.equal(1, #rec.calls)
      end
    end)

    it("keeps what a wrapper beneath it changed", function()
      for how, wrap in pairs({
        ["in place"] = function(res) res.json().name = "ours" end,
        ["its own json"] = function(res)
          res.json = function() return { id = "w1", name = "ours" } end
        end,
        ["in place, once read"] = function(res)
          local read = res.json
          res.json = function()
            local data = read()
            data.name = "ours"
            return data
          end
        end,
      }) do
        local rec = recording_server(function()
          local res = make_texted('{"id":"w1","name":"theirs"}')
          wrap(res)
          return res
        end)
        local h = make_client({ features = {
          { name = "cache", options = { ttl = 10000 } },
        }, server = rec.server })
        for _ = 1, 2 do
          assert.are.equal('{"id":"w1","name":"ours"}', shown(h.op({ op = "load", path = "/w/1" }).data), how)
        end
        assert.are.equal(1, #rec.calls, how)
      end
    end)

    -- No JSON, so that a reading of it shows.
    it("takes, for a miss, the value the transport read, and reads no text", function()
      local value = { id = "w1" }
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000 } },
      }, server = function()
        local res = make_response(200)
        res.body, res.json = "unread", media.text_json("unread", value)
        return res
      end })
      assert.are.equal(value, h.op({ op = "load", path = "/w/1" }).data)
      assert.are.equal(6, h.feature("cache").size)
    end)

    it("hands on unread what it will not store", function()
      for _, case in ipairs({
        { "a text over the bound", make_texted(quoted(101)), 0 },
        { "no lifetime", make_texted('"x"', { ["cache-control"] = "no-store" }), 0 },
        -- How long values are shows only once they are read.
        { "values over the bound", make_response(200, string.rep("x", 99)), 1 },
      }) do
        local what, res, reads = table.unpack(case)
        local want, seen = res.json(), 0
        res.json = function()
          seen = seen + 1
          return want
        end
        local h = make_client({ features = {
          { name = "cache", options = { ttl = 10000, size = { max = 100 } } },
        }, server = function() return res end })
        local out, err = h.utility.fetcher(h.rootctx, "http://api.test/w/1", { method = "GET" })
        assert.is_nil(err, what)
        assert.are.equal(reads, seen, what)
        assert.are.equal(want, out.json(), what)
        assert.are.equal(1, h.client._cache.bypass, what)
        assert.are.equal(0, h.feature("cache").size, what)
      end
    end)

    it("stores nothing at a max of zero or below", function()
      for _, max in ipairs({ 0, -1 }) do
        local rec = recording_server(function(n) return make_texted('"' .. n .. '"') end)
        local h = make_client({ features = {
          { name = "cache", options = { max = max } },
        }, server = rec.server })
        assert.are.equal("1", h.op({ op = "load" }).data, max)
        assert.are.equal("2", h.op({ op = "load" }).data, max)
        local track = h.client._cache
        assert.are.same({ 0, 0, 2 }, { track.hit, track.miss, track.bypass }, max)
        assert.are.equal(0, #h.feature("cache").order, max)
      end
    end)

    it("bounds the text of the store", function()
      local sizes = { ["/a"] = 40, ["/b"] = 40, ["/c"] = 40, ["/large"] = 90, ["/over"] = 101 }
      local rec = recording_server(function(_, fetchdef)
        return make_texted(quoted(sizes[string.sub(fetchdef.url, #"http://api.test" + 1)]))
      end)
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000, size = { max = 100 } } },
      }, server = rec.server })
      for _, step in ipairs({
        { "/a", 1, 40 }, { "/b", 2, 80 },
        -- The oldest goes, and the two newest stay.
        { "/c", 3, 80 }, { "/b", 3, 80 }, { "/c", 3, 80 },
        -- Longer than the bound by itself: handed on whole, and nothing goes.
        { "/over", 4, 80 }, { "/b", 4, 80 },
        { "/large", 5, 90 }, { "/large", 5, 90 }, { "/b", 6, 40 },
      }) do
        local path, wanted, total = table.unpack(step)
        assert.are.equal(sizes[path] - 2, #h.op({ op = "load", path = path }).data, path)
        assert.are.equal(wanted, #rec.calls, path)
        assert.are.equal(total, h.feature("cache").size, path)
      end
      assert.are.equal(1, h.client._cache.bypass)
    end)

    it("gives an entry's text back", function()
      local clock = make_clock()
      local rec = recording_server(function(n)
        return n == 9 and make_response(500) or make_texted('"' .. n .. '"')
      end)
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000, max = 2, now = clock.now } },
      }, server = rec.server })
      for _, step in ipairs({
        { "load", "/a", 0, 3 },
        { "load", "/a", 20000, 3 }, -- replaces the expired one
        { "load", "/b", 0, 6 },
        { "load", "/c", 0, 6 }, -- evicts /a
        { "update", "/b", 0, 3 },
        { "update", "/c", 0, 0 },
        { "load", "/d", 0, 3 },
        { "load", "/e", 20000, 6 },
        { "load", "/d", 0, 3 }, -- expired, and the read then failed
      }) do
        local opname, path, wait, total = table.unpack(step)
        clock.advance(wait)
        h.op({ op = opname, path = path })
        assert.are.equal(total, h.feature("cache").size, opname .. " " .. path)
      end
    end)

    it("keys on the request headers", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000 } },
      }, server = rec.server })
      h.op({ op = "load", path = "/w/1", headers = { ["x-tenant"] = "tenant-a" } })
      h.op({ op = "load", path = "/w/1", headers = { ["X-Tenant"] = "tenant-b" } })
      assert.are.equal(2, #rec.calls)
      h.op({ op = "load", path = "/w/1", headers = { ["x-tenant"] = "tenant-b" } })
      assert.are.equal(2, #rec.calls)
      for _, last in ipairs({ "b", "c", "c" }) do
        h.op({ op = "load", path = "/w/1", headers = { ["x-tenant"] = { "a", last } } })
      end
      assert.are.equal(4, #rec.calls, "a list tells its items")
    end)

    -- A feature, the names it gives its headers, and a header of the caller's.
    for _, case in ipairs({
      { "clienttrack", {}, "X-Client-Id" },
      { "clienttrack", { request = "X-Call" }, "X-Request-Id" },
      { "telemetry", {}, "X-Mine" },
      { "telemetry", { trace = "X-A", span = "X-B", parent = "X-C" }, "traceparent" },
    }) do
      local name, headers, own = case[1], case[2], case[3]
      if has_feature(name) then
        it("keeps a header " .. name .. " writes anew for each call out of the key, not " .. own, function()
          local rec = recording_server()
          local h = make_client({ features = {
            { name = "cache", options = { ttl = 10000 } },
            { name = name, options = { headers = headers } },
          }, server = rec.server })
          local sent = {}
          for _, mine in ipairs({ {}, {}, { [own] = "a" }, { [own] = "b" }, { [own] = "b" } }) do
            h.op({ op = "load", path = "/w/1", headers = mine })
            sent[#sent + 1] = #rec.calls
          end
          assert.are.same({ 1, 1, 2, 3, 3 }, sent)
        end)
      end
    end

    if has_feature("idempotency") then
      it("keeps two equal writes apart by their idempotency keys", function()
        local rec = recording_server()
        local h = make_client({ features = {
          { name = "cache", options = { methods = { "GET", "POST" } } },
          { name = "idempotency" },
        }, server = rec.server })
        h.op({ op = "create", path = "/w" })
        h.op({ op = "create", path = "/w" })
        assert.are.equal(2, #rec.calls)
      end)
    end

    it("drops a write's collection", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000 } },
      }, server = rec.server })
      local paths = { "/w/1", "/w", "/w/1/part", "/other/1", "/w/2" }
      for _, p in ipairs(paths) do h.op({ op = "load", path = p }) end
      h.op({ op = "update", method = "PUT", path = "/w/1" })
      for _, p in ipairs(paths) do h.op({ op = "load", path = p }) end
      assert.are.equal(9, #rec.calls)
      assert.are.equal(2, h.client._cache.hit)
    end)

    it("does not store what Cache-Control forbids", function()
      for _, control in ipairs({ "no-store", "private", "No-Cache", "max-age=60, private" }) do
        local rec = recording_server(function()
          return make_response(200, { ok = true }, { ["Cache-Control"] = control })
        end)
        local h = make_client({ features = {
          { name = "cache", options = { ttl = 10000 } },
        }, server = rec.server })
        h.op({ op = "load", path = "/w" })
        h.op({ op = "load", path = "/w" })
        assert.are.equal(2, #rec.calls, control)
      end
    end)

    it("caps the ttl by max-age", function()
      local clock = make_clock()
      local rec = recording_server(function()
        return make_response(200, { ok = true }, { ["cache-control"] = "max-age=1" })
      end)
      local h = make_client({ features = {
        { name = "cache", options = { ttl = 10000, now = clock.now } },
      }, server = rec.server })
      h.op({ op = "load", path = "/w" })
      clock.advance(500)
      h.op({ op = "load", path = "/w" })
      assert.are.equal(1, #rec.calls)
      clock.advance(600)
      h.op({ op = "load", path = "/w" })
      assert.are.equal(2, #rec.calls)
    end)
  end) end


  -- idempotency ---------------------------------------------------------
  if has_feature("idempotency") then describe("idempotency", function()

    it("adds a key to mutating ops", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "idempotency" },
      }, server = rec.server })
      h.op({ op = "create", path = "/w" })
      assert.is_not_nil(rec.calls[1].fetchdef.headers["Idempotency-Key"])
    end)

    it("adds a key based on HTTP method", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "idempotency" },
      }, server = rec.server })
      h.op({ op = "act", method = "PUT", path = "/w" })
      assert.is_not_nil(rec.calls[1].fetchdef.headers["Idempotency-Key"])
    end)

    it("leaves reads untouched", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "idempotency" },
      }, server = rec.server })
      h.op({ op = "load", path = "/w/1" })
      assert.is_nil(rec.calls[1].fetchdef.headers["Idempotency-Key"])
    end)

    it("preserves a caller key and honours a custom header", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "idempotency", options = { header = "X-Idem" } },
      }, server = rec.server })
      h.op({ op = "create", path = "/w", headers = { ["X-Idem"] = "caller-1" } })
      assert.are.equal("caller-1", rec.calls[1].fetchdef.headers["X-Idem"])
    end)

    -- Two clients that start from one seed.
    local function assert_apart()
      local seen = {}
      for _ = 1, 2 do
        math.randomseed(42)
        local rec = recording_server()
        local h = make_client({ features = {
          { name = "idempotency" },
          { name = "clienttrack" },
        }, server = rec.server })
        h.op({ op = "create", path = "/w" })
        local headers = rec.calls[1].fetchdef.headers
        for name, form in pairs({
          ["Idempotency-Key"] = "^" .. ("[0-9a-f]"):rep(24) .. "$",
          ["X-Client-Id"] = "^s%-" .. ("[0-9a-f]"):rep(18) .. "$",
          ["X-Request-Id"] = "^r%-" .. ("[0-9a-f]"):rep(18) .. "$",
        }) do
          local id = headers[name]
          assert.is_truthy(string.match(id, form), name .. ": " .. id)
          assert.is_nil(seen[id], name .. " again: " .. id)
          seen[id] = true
        end
      end
    end

    if has_feature("clienttrack") then
      it("keys and client ids do not follow a seed", assert_apart)

      it("keys and client ids differ where the system has no random device", function()
        local open = io.open
        io.open = function(path, ...)
          if path == "/dev/urandom" then
            return nil, "no such file"
          end
          return open(path, ...)
        end
        local good, err = pcall(assert_apart)
        io.open = open
        assert.is_true(good, tostring(err))
      end)
    end

    it("injected keygen is used", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "idempotency", options = { keygen = function() return "fixed-key" end } },
      }, server = rec.server })
      h.op({ op = "create", path = "/w" })
      assert.are.equal("fixed-key", rec.calls[1].fetchdef.headers["Idempotency-Key"])
      assert.are.equal("fixed-key", h.client._idempotency.last)
    end)

    it("reads an empty header option as the default", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "idempotency", options = { header = "" } },
      }, server = rec.server })
      h.op({ op = "create", path = "/w" })
      assert.is_not_nil(rec.calls[1].fetchdef.headers["Idempotency-Key"])
      assert.is_true(require("utility.transfer").idempotent(h.rootctx,
        { method = "POST", headers = { ["Idempotency-Key"] = "k1" } }))
    end)

    it("inactive idempotency adds nothing", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "idempotency", options = { active = false } },
      }, server = rec.server })
      h.op({ op = "create", path = "/w" })
      assert.is_nil(rec.calls[1].fetchdef.headers["Idempotency-Key"])
    end)
  end) end


  -- rbac ----------------------------------------------------------------
  if has_feature("rbac") then describe("rbac", function()

    it("denies before any call", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "rbac", options = {
          rules = { ["widget.remove"] = "admin" }, permissions = {} } },
      }, server = rec.server })
      local res = h.op({ op = "remove", path = "/w/1" })
      assert.are.equal("rbac_denied", res.error.code)
      assert.are.equal(0, #rec.calls)
      assert.are.equal(1, h.client._rbac.denied)
    end)

    it("allows a held permission", function()
      local h = make_client({ features = {
        { name = "rbac", options = {
          rules = { ["widget.remove"] = "admin" }, permissions = { "admin" } } },
      } })
      assert.is_true(h.op({ op = "remove", path = "/w/1" }).ok)
    end)

    it("rule by op name and wildcard grant", function()
      local h = make_client({ features = {
        { name = "rbac", options = { rules = { load = "read" }, permissions = { "*" } } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
    end)

    it("no rule allows by default; deny=true blocks", function()
      local allow = make_client({ features = {
        { name = "rbac", options = { permissions = {} } },
      } })
      assert.is_true(allow.op({ op = "load" }).ok)
      local deny = make_client({ features = {
        { name = "rbac", options = { deny = true, permissions = {} } },
      } })
      assert.are.equal("rbac_denied", deny.op({ op = "load" }).error.code)
    end)

    it("inactive rbac does not deny", function()
      local h = make_client({ features = {
        { name = "rbac", options = { active = false, deny = true, permissions = {} } },
      } })
      assert.is_true(h.op({ op = "load" }).ok)
    end)
  end) end


  -- metrics ---------------------------------------------------------------
  if has_feature("metrics") then describe("metrics", function()

    if has_feature("netsim") then it("counts ok and err per op", function()
      local h = make_client({ features = {
        { name = "netsim", options = { failTimes = 1, failStatus = 500 } },
        { name = "metrics", options = {} },
      } })
      h.op({ op = "load" })
      h.op({ op = "load" })
      h.op({ op = "list" })
      local m = h.client._metrics
      assert.are.equal(3, m.total.count)
      assert.are.equal(2, m.total.ok)
      assert.are.equal(1, m.total.err)
      assert.are.equal(2, m.ops["widget.load"].count)
    end) end

    it("injected clock accumulates durations", function()
      local t = 0
      local h = make_client({ features = {
        { name = "metrics", options = { now = function() t = t + 10; return t end } },
      } })
      h.op({ op = "load" })
      assert.is_true(h.client._metrics.total.totalMs >= 0)
      assert.are.equal(1, h.client._metrics.total.count)
    end)

    it("inactive metrics records nothing", function()
      local h = make_client({ features = {
        { name = "metrics", options = { active = false } },
      } })
      h.op({ op = "load" })
      assert.is_nil(h.client._metrics)
    end)
  end) end


  -- sensitive names -------------------------------------------------------
  -- clean masks a value by the name of its field, and an operation or an
  -- actor is no field: a name holding a sensitive word reaches the sink in full.
  describe("sensitive names", function()
    if has_feature("metrics") then
      it("metrics: the sink gets the counters of each such operation", function()
        local seen = {}
        local h = make_client({ features = {
          { name = "metrics", options = { sink = function(m) table.insert(seen, m) end } },
        } })
        h.op({ entity = "api_key_scope", op = "list" })
        h.op({ entity = "token", op = "load" })
        assert.are.equal(2, #seen)
        assert.are.equal(1, seen[2].ops["api_key_scope.list"].count)
        assert.are.equal(1, seen[2].ops["token.load"].count)
        assert.are.equal(2, seen[2].total.count)
      end)
    end

    if has_feature("cost") then
      it("cost: the sink gets each such actor and operation", function()
        local sunk = {}
        local h = make_client({ features = {
          { name = "cost", options = { unit = 1, sink = function(r) table.insert(sunk, r) end } },
        } })
        h.op({ entity = "api_key_scope", op = "list", ctrl = { actor = "token-bot" } })
        assert.are.equal("api_key_scope", sunk[1].entity)
        assert.are.equal("token-bot", sunk[1].actor)
        assert.are.same({ calls = 1, amount = 1 }, h.client._cost.ops["api_key_scope.list"])
        assert.are.same({ calls = 1, amount = 1 }, h.client._cost.actors["token-bot"])
      end)

      -- Many locales write 1.25 as 1,25.
      it("cost: a price and a budget keep their point in every locale", function()
        local h = make_client({ features = {
          { name = "cost", options = { header = "x-cost", perUnit = 1, budget = 2.5, onBudget = "deny" } },
        }, server = recording_server(function()
          return make_response(200, { ok = true }, { ["x-cost"] = "1.25" })
        end).server })
        h.op({ op = "load" })
        h.op({ op = "load" })
        local res = h.op({ op = "load" })
        assert.are.equal("cost_budget", res.error.code)
        assert.is_truthy(res.error.msg:find("Cost budget of 2.5 USD is spent (2.5 USD used)", 1, true))
      end)
    end
  end)


  -- telemetry -------------------------------------------------------------
  if has_feature("telemetry") then describe("telemetry", function()

    it("keeps the last max spans", function()
      for _, case in ipairs(MAX_CASES) do
        local records, kept, options = table.unpack(case)
        local exported = 0
        local h = make_client({ features = {
          { name = "telemetry", options = with({
            exporter = function() exported = exported + 1 end }, options) },
        } })
        for n = 1, records do
          h.op({ entity = "w" .. n })
        end
        local track = h.client._telemetry
        assert.are.equal(records, exported)
        assert.are.equal(kept, #track.spans)
        assert.are.equal(0, track.active)
        assert.are.equal(kept > 0 and "w2.load" or nil, kept > 0 and track.spans[1].name or nil)
      end
    end)

    it("opens spans and propagates trace headers", function()
      local rec = recording_server()
      local spans = {}
      local h = make_client({ features = {
        { name = "telemetry", options = { exporter = function(s) table.insert(spans, s) end } },
      }, server = rec.server })
      local res = h.op({ op = "load" })
      assert.is_true(res.ok)
      assert.are.equal(1, #h.client._telemetry.spans)
      assert.are.equal(1, #spans)
      local sent = rec.calls[1].fetchdef.headers
      assert.are.equal(h.client._telemetry.spans[1].traceId, sent["X-Trace-Id"])
      assert.is_truthy(string.match(sent["traceparent"], "^00%-.+%-.+%-01$"))
    end)

    if has_feature("netsim") then it("records a failed span on error", function()
      local h = make_client({ features = {
        { name = "netsim", options = { failTimes = 1, failStatus = 500 } },
        { name = "telemetry", options = {} },
      } })
      h.op({ op = "load" })
      assert.is_false(h.client._telemetry.spans[1].ok)
    end) end

    it("default id generation and no exporter", function()
      local h = make_client({ features = { { name = "telemetry" } } })
      h.op({ op = "load" })
      local span = h.client._telemetry.spans[1]
      assert.is_truthy(string.match(span.traceId, "^" .. string.rep("[0-9a-f]", 32) .. "$"))
      assert.is_truthy(string.match(span.traceId, "[^0]"))
      assert.is_truthy(string.match(span.spanId, "^" .. string.rep("[0-9a-f]", 16) .. "$"))
      assert.is_truthy(string.match(span.spanId, "[^0]"))
    end)

    it("injected idgen + clock", function()
      local h = make_client({ features = {
        { name = "telemetry", options = {
          idgen = function(k) return k .. "-X" end, now = function() return 5 end } },
      } })
      h.op({ op = "load" })
      local span = h.client._telemetry.spans[1]
      assert.are.equal("trace-X", span.traceId)
      assert.are.equal(0, span.durationMs)
    end)

    it("inactive telemetry records nothing", function()
      local h = make_client({ features = {
        { name = "telemetry", options = { active = false } },
      } })
      h.op({ op = "load" })
      assert.is_nil(h.client._telemetry)
    end)
  end) end


  -- debug -----------------------------------------------------------------
  if has_feature("debug") then describe("debug", function()

    it("keeps nothing at a max of zero or below", function()
      for _, max in ipairs({ 0, -1 }) do
        local seen = 0
        local h = make_client({ features = {
          { name = "debug", options = { max = max, onEntry = function() seen = seen + 1 end } },
        } })
        h.op({ op = "load" })
        h.op({ op = "list" })
        assert.are.equal(0, #h.client._debug.entries, max)
        assert.are.equal(2, seen, max)
      end
    end)

    it("captures a redacted trace and honours onEntry + max", function()
      local seen = {}
      local h = make_client({ features = {
        { name = "debug", options = {
          max = 1, onEntry = function(e) table.insert(seen, e) end } },
      } })
      h.op({ op = "load", headers = { authorization = "Bearer secret" } })
      h.op({ op = "list" })
      local entries = h.client._debug.entries
      assert.are.equal(1, #entries) -- ring buffer capped at max
      assert.are.equal(2, #seen)
      assert.are.equal("[redacted]", seen[1].headers.authorization)
    end)

    if has_feature("netsim") then it("captures failures", function()
      local h = make_client({ features = {
        { name = "netsim", options = { failTimes = 1, failStatus = 500 } },
        { name = "debug", options = {} },
      } })
      h.op({ op = "load" })
      assert.is_false(h.client._debug.entries[1].ok)
    end) end

    it("injected clock + custom redact", function()
      local h = make_client({ features = {
        { name = "debug", options = { now = function() return 7 end, redact = { "x-secret" } } },
      } })
      h.op({ op = "load", headers = { ["x-secret"] = "hide", ["x-ok"] = "show" } })
      local e = h.client._debug.entries[1]
      assert.are.equal("[redacted]", e.headers["x-secret"])
      assert.are.equal("show", e.headers["x-ok"])
    end)

    it("inactive debug records nothing", function()
      local h = make_client({ features = {
        { name = "debug", options = { active = false } },
      } })
      h.op({ op = "load" })
      assert.is_nil(h.client._debug)
    end)

    it("trace is off by default, and on records the context, spec and fetch definition", function()
      local off = make_client({ features = { { name = "debug", options = {} } } })
      off.op({ op = "load" })
      assert.is_nil(off.client._debug.entries[1].trace)

      local h = make_client({ features = { { name = "debug", options = { trace = true } } } })
      h.op({ op = "create", reqdata = { name = "w1" }, query = { q = "x" },
        body = { name = "w1" },
        headers = { authorization = "Bearer secret", ["x-plain"] = "kept" } })
      local trace = h.client._debug.entries[1].trace
      assert.are.equal("create", trace.context.op)
      assert.are.same({ "name" }, trace.context.reqdata)
      assert.are.equal("POST", trace.spec.method)
      assert.are.equal("x", trace.spec.query.q)
      assert.are.equal("w1", trace.spec.body.name)
      assert.are.equal("[redacted]", trace.spec.headers.authorization)
      assert.are.equal("POST", trace.fetchdef.method)
      assert.is_truthy(string.find(trace.fetchdef.url, "q=x", 1, true))
      assert.are.equal("kept", trace.fetchdef.headers["x-plain"])
    end)

    it("trace keeps the size of the body sent, never a field under a sensitive name", function()
      local field = "CANARY-PW-j4k8m2n6p0"
      local seen = {}
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "debug", options = {
          trace = true, onEntry = function(e) table.insert(seen, e) end } },
      }, server = rec.server })
      local data = { name = "w1", password = field }
      h.op({ op = "create", reqdata = data, body = data })
      local sent = rec.calls[1].fetchdef.body
      assert.are.equal("string", type(sent))
      assert.is_truthy(string.find(sent, field, 1, true))
      for _, out in ipairs({ h.client._debug.entries, seen }) do
        local text = vs.jsonify(out)
        assert.is_truthy(string.find(text, "fetchdef", 1, true))
        assert.is_nil(string.find(text, field, 1, true))
      end
      local fetchdef = h.client._debug.entries[1].trace.fetchdef
      assert.are.equal(#sent, fetchdef.bodySize)
      assert.is_nil(fetchdef.body)
    end)
  end) end


  -- audit -----------------------------------------------------------------
  if has_feature("audit") then describe("audit", function()

    it("keeps nothing at a max of zero or below", function()
      for _, max in ipairs({ 0, -1 }) do
        local sunk = 0
        local h = make_client({ features = {
          { name = "audit", options = { max = max, sink = function() sunk = sunk + 1 end } },
        } })
        h.op({ op = "load" })
        h.op({ op = "list" })
        assert.are.equal(0, #h.client._audit.records, max)
        assert.are.equal(2, sunk, max)
      end
    end)

    if has_feature("netsim") then it("one record per op with sink + actor", function()
      local sink = {}
      local h = make_client({ features = {
        { name = "netsim", options = { failTimes = 1, failStatus = 500 } },
        { name = "audit", options = {
          actor = "svc", sink = function(r) table.insert(sink, r) end, max = 5 } },
      } })
      h.op({ op = "remove", path = "/w/1" })
      h.op({ op = "load", ctrl = { actor = "per-call" } })
      local recs = h.client._audit.records
      assert.are.equal(2, #recs)
      assert.are.equal("error", recs[1].outcome)
      assert.are.equal("svc", recs[1].actor)
      assert.are.equal("per-call", recs[2].actor)
      assert.are.equal(2, #sink)
    end) end

    it("default actor is anonymous", function()
      local h = make_client({ features = { { name = "audit" } } })
      h.op({ op = "load" })
      assert.are.equal("anonymous", h.client._audit.records[1].actor)
    end)

    it("injected clock stamps ts", function()
      local h = make_client({ features = {
        { name = "audit", options = { now = function() return 42 end } },
      } })
      h.op({ op = "load" })
      assert.are.equal(42, h.client._audit.records[1].ts)
    end)

    it("inactive audit records nothing", function()
      local h = make_client({ features = {
        { name = "audit", options = { active = false } },
      } })
      h.op({ op = "load" })
      assert.is_nil(h.client._audit)
    end)
  end) end


  -- file transfers: retry, metrics, audit, validate ----------------------
  -- A body reader as the binary feature sends one: a source answering chunks.
  local function body_reader(text)
    local left = { text }
    return function() return table.remove(left) end
  end

  if has_feature("retry") then describe("retry of a file transfer", function()
    local retry = { name = "retry", options = { retries = 3, minDelay = 0, jitter = false,
      sleep = function() end } }

    it("D1: a stream with reopen is retried, each attempt from a new stream", function()
      local reopened, sent = 0, {}
      local rec = recording_server(function(n, def)
        local body = {}
        while true do
          local c = def.body()
          if c == nil then break end
          body[#body + 1] = c
        end
        sent[#sent + 1] = { table.concat(body), def.body }
        return n < 3 and make_response(503) or make_response(200, { ok = true })
      end)
      local h = make_client({ features = { retry }, server = rec.server })
      local res = h.op({ op = "update", method = "PUT", body = body_reader("abc"),
        reopen = function() reopened = reopened + 1 return body_reader("abc") end })
      assert.is_true(res.ok)
      assert.are.equal(2, reopened)
      assert.are.same({ "abc", "abc", "abc" }, { sent[1][1], sent[2][1], sent[3][1] })
      assert.is_true(sent[1][2] ~= sent[2][2] and sent[2][2] ~= sent[3][2])
    end)

    it("D2: a stream without reopen is sent once, and spent", function()
      local rec = recording_server(function() return make_response(503) end)
      local h = make_client({ features = { retry }, server = rec.server })
      local res = h.op({ op = "update", method = "PUT", body = body_reader("abc") })
      assert.are.equal(1, #rec.calls)
      assert.are.equal("binary_source_spent", res.error and res.error.code)
      assert.is_truthy(tostring(res.error.msg):find("status 503", 1, true))
      assert.is_truthy(tostring(res.error.msg):find("cannot be sent again", 1, true))
      assert.are.equal(503, res.error.cause and res.error.cause.status)
    end)

    it("an answer a spent stream is not sent again for is let go once", function()
      local answer = held(503)
      local rec = recording_server(function() return answer end)
      local h = make_client({ features = { retry }, server = rec.server })
      local res = h.op({ op = "update", method = "PUT", body = body_reader("abc") })
      assert.are.equal("binary_source_spent", res.error and res.error.code)
      assert.are.equal(1, answer.released, "the answer was let go " .. answer.released .. " time(s)")
    end)

    it("D3: a POST stream is not retried", function()
      local rec = recording_server(function() return make_response(503) end)
      local h = make_client({ features = { retry }, server = rec.server })
      local res = h.op({ op = "create", method = "POST", body = body_reader("abc"),
        reopen = function() return body_reader("abc") end })
      assert.are.equal(1, #rec.calls)
      assert.are.equal(503, res.result and res.result.status)
    end)

    it("D4: a keyed POST stream is retried", function()
      local rec = recording_server(function(n)
        return n < 2 and make_response(503) or make_response(200, { ok = true })
      end)
      local h = make_client({ features = { retry }, server = rec.server })
      local res = h.op({ op = "create", method = "POST", body = body_reader("abc"),
        reopen = function() return body_reader("abc") end, headers = { ["Idempotency-Key"] = "k1" } })
      assert.are.equal(2, #rec.calls)
      assert.is_true(res.ok)
    end)

    it("D5: a POST of bytes keeps the retry it had", function()
      local rec = recording_server(function(n)
        return n < 3 and make_response(503) or make_response(200, { ok = true })
      end)
      local h = make_client({ features = { retry }, server = rec.server })
      local res = h.op({ op = "create", method = "POST", body = "abc" })
      assert.are.equal(3, #rec.calls)
      assert.is_true(res.ok)
    end)

    it("D6: a download answered 200 is not requested again", function()
      local half = 0
      local rec = recording_server(function()
        local res = make_response(200, nil, { ["content-type"] = "audio/wav" })
        res.stream = function()
          half = half + 1
          if half > 1 then return nil, "the body broke after half" end
          return "half"
        end
        return res
      end)
      local h = make_client({ features = { retry }, server = rec.server })
      local res = h.op({ ctrl = { transfer = { direction = "read" } } })
      assert.are.equal(1, #rec.calls)
      local stream = res.ctx.response.stream
      assert.are.equal("half", stream())
      local chunk, err = stream()
      assert.is_nil(chunk)
      assert.is_truthy(err)
    end)
  end) end

  if has_feature("metrics") and has_feature("audit") then
    it("E1: metrics and audit count the bytes a transfer moved, never the bytes", function()
      local h = make_client({ features = { { name = "metrics" }, { name = "audit" } } })
      h.op({ ctrl = { transfer = { slot = "audio", direction = "read", count = 5 } } })
      h.op({ ctrl = { transfer = { slot = "audio", direction = "read", bytes = "abc" } } })
      h.op({ op = "update", body = "abcd", ctrl = { transfer = { slot = "audio", direction = "write" } } })
      h.op({ op = "list" })
      local m = h.client._metrics
      assert.are.same({ read = 8, written = 4 }, m.total.bytes)
      assert.are.same({ read = 8, written = 0 }, m.ops["widget.load"].bytes)
      assert.is_nil(m.ops["widget.list"].bytes)
      local recs = h.client._audit.records
      assert.are.same({ { "audio", 5 }, { "audio", 3 }, { "audio", 4 } },
        { { recs[1].slot, recs[1].bytes }, { recs[2].slot, recs[2].bytes }, { recs[3].slot, recs[3].bytes } })
      assert.is_nil(recs[4].slot)
      assert.is_nil(recs[4].bytes)
      local text = require("dkjson").encode({ m, recs })
      assert.is_nil(text:find('abcd?"'))
    end)
  end

  if has_feature("validate") then describe("validate of lifted content", function()
    local spec = { ["`$OPEN`"] = true, title = "`$STRING`", audio = "`$STRING`" }
    local lift = getmetatable(make_feature("validate")).__index._lifted_content
    local source = require("utility.binary").binary.bytes("RIFF-CANARY", { type = "audio/wav" })
    local function lifted(value)
      local payload = { title = "t" }
      local checked, errs = lift({ sources = { audio = value } }, spec, payload)
      return checked, errs, payload
    end

    it("F1, F5: a source is content, described in the payload", function()
      local checked, errs, payload = lifted(source)
      assert.are.same({}, errs)
      assert.are.equal("`$ANY`", checked.audio)
      assert.is_nil(require("dkjson").encode(payload):find("RIFF-CANARY", 1, true))
    end)

    it("F2: a list of content", function()
      local _, errs = lifted({ source, "\0\1", "text" })
      assert.are.same({}, errs)
    end)

    it("F3: a number is not content", function()
      local _, errs = lifted(7)
      assert.is_truthy(table.concat(errs, ";"):find("audio to be file content", 1, true))
    end)

    it("F4: nothing lifted keeps the spec", function()
      local checked = lift({ sources = {} }, spec, {})
      assert.are.equal("`$STRING`", checked.audio)
    end)

    it("F6: the callback hears of a wrong file, once and masked", function()
      for _, mode in ipairs({ "throw", "report" }) do
        for _, case in ipairs({ { "t", 1 }, { 5, 2 } }) do
          local seen = {}
          local h = make_client({ features = { { name = "validate", options = {
            mode = mode, onInvalid = function(r) seen[#seen + 1] = r end } } } })
          local f = h.client.features[1]
          f.spec = { episode = { op = { create = spec } } }
          local ctx = { client = h.client, utility = h.utility, out = {}, op = { name = "create", entity = "episode" },
            reqdata = { title = case[1], password = "hunter22" }, sources = { audio = 7 },
            make_error = function(_, code, msg) return { code = code, msg = msg } end }
          f:PreSpec(ctx)
          assert.are.equal(mode == "report", ctx.out["spec"] == nil)
          assert.are.equal(1, #seen)
          assert.are.equal(case[2], #seen[1].errs)
          assert.is_truthy(seen[1].errs[1]:find("audio to be file content", 1, true))
          assert.are.equal("[redacted]", seen[1].data.password)
        end
      end
    end)
  end) end

  if has_feature("validate") then
    it("validate holds an action to what its own route takes", function()
      local h = make_client({ features = { { name = "validate", options = {} } } })
      local f = h.client.features[1]
      f.spec = { episode = {
        op = { create = { ["`$OPEN`"] = true, title = "`$STRING`" } },
        action = { create = { publish = { title = "`$ANY`", shelf = "`$STRING`" } } },
      } }
      for _, case in ipairs({ { "publish", "shelf" }, { "publish", "title", "shelf" },
        { false, "shelf", "title" }, { "copy", "title" } }) do
        local action, given, lacks = case[1], case[2], case[3]
        local ctx = { client = h.client, utility = h.utility, out = {}, op = { name = "create", entity = "episode" },
          reqdata = { [given] = "a" }, point = action and { select = { ["$action"] = action } } or {},
          make_error = function(_, code, msg) return { code = code, msg = msg } end }
        f:PreSpec(ctx)
        local err = ctx.out["spec"]
        assert.are.equal(lacks == nil, err == nil, tostring(action) .. " given " .. given)
        if lacks then
          assert.is_truthy(err.msg:find("field " .. lacks, 1, true), err.msg)
        end
      end
    end)
  end


  -- action keys ---------------------------------------------------------
  -- A custom action is `$action` in the request argument, and its keys name
  -- it: `<entity>.<op>:<action>`, most specific first.
  describe("action-keys", function()
    local AUDIO = { ["$action"] = "audio", id = "e1" }
    local RECORD = { id = "e1" }

    if has_feature("rbac") then
      it("rbac: the record is granted and the action refused", function()
        local rec = recording_server()
        local h = make_client({ features = {
          { name = "rbac", options = {
            rules = { ["episode.load"] = "read", ["episode.load:audio"] = "audio" },
            permissions = { "read" } } },
        }, server = rec.server })
        assert.is_true(h.op({ entity = "episode", op = "load", reqmatch = RECORD }).ok)
        local res = h.op({ entity = "episode", op = "load", reqmatch = AUDIO })
        assert.are.equal("rbac_denied", res.error.code)
        assert.is_truthy(string.find(res.error.msg, 'operation "load:audio"', 1, true))
        assert.are.equal(1, #rec.calls)
        assert.are.equal("audio", h.client._rbac.last.action)
      end)

      it("rbac: the action is granted and the record refused", function()
        local h = make_client({ features = {
          { name = "rbac", options = {
            rules = { ["episode.load"] = "read", ["episode.load:audio"] = "audio" },
            permissions = { "audio" } } },
        } })
        assert.are.equal("rbac_denied",
          h.op({ entity = "episode", op = "load", reqmatch = RECORD }).error.code)
        assert.is_true(h.op({ entity = "episode", op = "load", reqmatch = AUDIO }).ok)
      end)

      it("rbac: with no action rule an action falls back to its operation", function()
        local h = make_client({ features = {
          { name = "rbac", options = {
            rules = { ["episode.load"] = "read" }, permissions = {} } },
        } })
        assert.are.equal("rbac_denied",
          h.op({ entity = "episode", op = "load", reqmatch = AUDIO }).error.code)
      end)
    end

    if has_feature("metrics") then
      it("metrics: an action is counted apart from its operation", function()
        local h = make_client({ features = { { name = "metrics" } } })
        h.op({ entity = "episode", op = "load", reqmatch = RECORD })
        h.op({ entity = "episode", op = "load", reqmatch = AUDIO })
        h.op({ entity = "episode", op = "load", reqmatch = AUDIO })
        assert.are.equal(3, h.client._metrics.total.count)
        assert.are.equal(1, h.client._metrics.ops["episode.load"].count)
        assert.are.equal(2, h.client._metrics.ops["episode.load:audio"].count)
      end)
    end

    if has_feature("audit") then
      it("audit: a record names its action, and a plain one has none", function()
        local h = make_client({ features = { { name = "audit" } } })
        h.op({ entity = "episode", op = "load", reqmatch = RECORD })
        h.op({ entity = "episode", op = "load", reqmatch = AUDIO })
        local recs = h.client._audit.records
        assert.is_nil(recs[1].action)
        assert.are.equal("load", recs[1].op)
        assert.are.equal("audio", recs[2].action)
        assert.are.equal("load", recs[2].op)
      end)
    end

    if has_feature("cost") then
      it("cost: an action is priced and attributed apart from its operation", function()
        local sunk = {}
        local h = make_client({ features = {
          { name = "cost", options = {
            rates = { ["episode.load"] = 1, ["episode.load:audio"] = 5 },
            sink = function(r) table.insert(sunk, r) end } },
        } })
        h.op({ entity = "episode", op = "load", reqmatch = RECORD })
        h.op({ entity = "episode", op = "load", reqmatch = AUDIO })
        local cost = h.client._cost
        assert.are.equal(6, cost.total.amount)
        assert.are.same({ calls = 1, amount = 1 }, cost.ops["episode.load"])
        assert.are.same({ calls = 1, amount = 5 }, cost.ops["episode.load:audio"])
        assert.is_nil(sunk[1].action)
        assert.are.equal("audio", sunk[2].action)
        assert.are.equal("audio", cost.last.action)
      end)
    end

    -- An action holding a registered secret is cleaned wherever a consumer
    -- reads it; a rule still matches the raw action.
    local SECRET = "ACTSECRET77"
    local SECRET_ACTION = { ["$action"] = SECRET, id = "e1" }

    local function secret_cleancfg(active, keys)
      require("utility.register")
      local ctx = require("core.context").new({ opname = "" }, nil)
      ctx.utility = require("core.utility_type").new()
      ctx.options = runner.at_path({ clean = { active = active ~= false, keys = keys, values = { SECRET } } })
      ctx.config = { options = {} }
      ctx.utility.make_options(ctx)
      return ctx.cleancfg
    end

    local function keys_hold_secret(ops)
      for k in pairs(ops) do
        if string.find(k, SECRET, 1, true) then
          return true
        end
      end
      return false
    end

    if has_feature("rbac") then
      it("rbac: an action holding a secret is cleaned in the record", function()
        local cfg = secret_cleancfg()
        local h = make_client({ cleancfg = cfg, features = {
          { name = "rbac", options = {
            rules = { ["episode.load:" .. SECRET] = "audio" }, permissions = { "audio" } } },
        } })
        assert.is_true(h.op({ entity = "episode", op = "load", reqmatch = SECRET_ACTION }).ok)
        assert.are.equal(cfg.mask, h.client._rbac.last.action)
        assert.are.equal("audio", h.client._rbac.last.required)
        assert.are.equal(1, h.client._rbac.allowed)

        local plain = make_client({ cleancfg = secret_cleancfg(false), features = {
          { name = "rbac", options = {
            rules = { ["episode.load:audio"] = "audio" }, permissions = { "audio" } } },
        } })
        assert.is_true(plain.op({ entity = "episode", op = "load", reqmatch = AUDIO }).ok)
        assert.are.equal("audio", plain.client._rbac.last.action)
      end)
    end

    if has_feature("metrics") then
      it("metrics: an action holding a secret is cleaned in the bucket name", function()
        local h = make_client({ cleancfg = secret_cleancfg(), features = { { name = "metrics" } } })
        h.op({ entity = "episode", op = "load", reqmatch = SECRET_ACTION })
        h.op({ entity = "episode", op = "load", reqmatch = AUDIO })
        assert.is_false(keys_hold_secret(h.client._metrics.ops))
        assert.are.equal(1, h.client._metrics.ops["episode.load:audio"].count)

        local off = make_client({ cleancfg = secret_cleancfg(false), features = { { name = "metrics" } } })
        off.op({ entity = "episode", op = "load", reqmatch = SECRET_ACTION })
        assert.is_true(keys_hold_secret(off.client._metrics.ops))
      end)
    end

    if has_feature("rbac") and has_feature("metrics") and has_feature("cost") then
      it("an action under a sensitive key name is masked in the record and bucket names", function()
        local cfg = secret_cleancfg(true, { "action" })
        local mask = cfg.mask
        local h = make_client({ cleancfg = cfg, features = {
          { name = "rbac", options = {
            rules = { ["episode.load:audio"] = "audio" }, permissions = { "audio" } } },
          { name = "metrics" },
          { name = "cost", options = { rates = { ["episode.load:audio"] = 5 } } },
        } })
        assert.is_true(h.op({ entity = "episode", op = "load", reqmatch = AUDIO }).ok)
        assert.are.equal(mask, h.client._rbac.last.action)
        assert.is_not_nil(h.client._metrics.ops["episode.load:" .. mask])
        assert.is_nil(h.client._metrics.ops["episode.load:audio"])
        assert.are.same({ calls = 1, amount = 5 }, h.client._cost.ops["episode.load:" .. mask])
        assert.is_nil(h.client._cost.ops["episode.load:audio"])
      end)
    end

    if has_feature("cost") then
      it("cost: an action holding a secret is cleaned in the bucket name", function()
        local h = make_client({ cleancfg = secret_cleancfg(), features = {
          { name = "cost", options = {
            rates = { ["episode.load:" .. SECRET] = 7, ["episode.load:audio"] = 5 } } },
        } })
        h.op({ entity = "episode", op = "load", reqmatch = SECRET_ACTION })
        h.op({ entity = "episode", op = "load", reqmatch = AUDIO })
        local cost = h.client._cost
        assert.is_false(keys_hold_secret(cost.ops))
        assert.are.equal(12, cost.total.amount)
        assert.are.same({ calls = 1, amount = 5 }, cost.ops["episode.load:audio"])
      end)
    end
  end)


  -- one call, one id ------------------------------------------------------
  if has_feature("telemetry") and has_feature("debug") and has_feature("audit") then
    it("telemetry, debug and audit carry one call's context id", function()
      local h = make_client({ features = {
        { name = "telemetry" }, { name = "debug" }, { name = "audit" },
      } })
      h.op({ op = "load" })
      h.op({ op = "list" })
      local function ids(recs)
        local out = {}
        for i, rec in ipairs(recs) do
          out[i] = rec.correlationId
        end
        return out
      end
      local calls = ids(h.client._audit.records)
      assert.are.equal(2, #calls)
      for _, id in ipairs(calls) do
        assert.is_true(type(id) == "string" and id ~= "")
      end
      assert.is_true(calls[1] ~= calls[2])
      assert.are.same(calls, ids(h.client._telemetry.spans))
      assert.are.same(calls, ids(h.client._debug.entries))
    end)
  end


  -- clienttrack -------------------------------------------------------------
  if has_feature("clienttrack") then describe("clienttrack", function()

    it("stable client id, unique request ids, UA", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "clienttrack", options = { clientName = "Acme", clientVersion = "2.0.0" } },
      }, server = rec.server })
      h.ready()
      h.op({ op = "load" })
      h.op({ op = "load" })
      local h0 = rec.calls[1].fetchdef.headers
      local h1 = rec.calls[2].fetchdef.headers
      assert.are.equal("Acme/2.0.0", h0["User-Agent"])
      assert.are.equal(h0["X-Client-Id"], h1["X-Client-Id"])
      assert.is_true(h0["X-Request-Id"] ~= h1["X-Request-Id"])
      assert.are.equal(2, h.client._clienttrack.requests)
    end)

    it("does not clobber a caller User-Agent", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "clienttrack" },
      }, server = rec.server })
      h.ready()
      h.op({ op = "load", headers = { ["User-Agent"] = "mine" } })
      assert.are.equal("mine", rec.calls[1].fetchdef.headers["User-Agent"])
    end)

    it("lazy session id without PostConstruct", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "clienttrack" },
      }, server = rec.server })
      -- no ready() -> PreRequest lazily creates the session id
      h.op({ op = "load" })
      assert.is_not_nil(rec.calls[1].fetchdef.headers["X-Client-Id"])
    end)

    it("injected idgen + fixed session", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "clienttrack", options = {
          sessionId = "S1", idgen = function(k) return k .. "-1" end } },
      }, server = rec.server })
      h.ready()
      h.op({ op = "load" })
      assert.are.equal("S1", rec.calls[1].fetchdef.headers["X-Client-Id"])
      assert.are.equal("request-1", rec.calls[1].fetchdef.headers["X-Request-Id"])
    end)

    it("inactive clienttrack adds nothing", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "clienttrack", options = { active = false } },
      }, server = rec.server })
      h.ready()
      h.op({ op = "load" })
      assert.is_nil(rec.calls[1].fetchdef.headers["X-Client-Id"])
    end)
  end) end


  -- paging ------------------------------------------------------------------
  if has_feature("paging") then describe("paging", function()

    local json = require("dkjson")

    -- What the config says of a list's paging, the answer the list gets, the
    -- requests it sends and the record it leaves. One with `answers` gets them
    -- in turn, and its record is that of the last one.
    local PAGING_CASES = json.decode([[
      [
        {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
          "res": {"cursor": "c1", "meta": {"after": "c2"}},
          "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
        {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
          "res": {"cursor": "c1", "meta": {"after": ""}},
          "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
          "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
          "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
          "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
        {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
          "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
          "bodies": [{"page": 1}, {"page": 2}]},
        {"name": "a more flag that wins over a cursor",
          "page": {"cursor": "body.page.end", "more": "body.page.more"},
          "res": {"has_more": true, "page": {"end": "c9", "more": false}},
          "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
        {"name": "a total", "page": {"total": "body.meta.count"},
          "res": {"meta": {"count": 240}},
          "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
        {"name": "a total the header states", "page": {"total": "body.meta.count"},
          "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
          "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
        {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
          "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
          "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
        {"name": "a route that takes a cursor", "query": ["cursor"],
          "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
        {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
          "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
        {"name": "a blank cursor",
          "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
          "urls": ["/w", "/w?cursor=c2"],
          "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
        {"name": "a blank header",
          "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
            {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
          "urls": ["/w", "/w?page=2"],
          "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
        {"name": "a cursor of 0", "query": ["cursor"],
          "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
          "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "a next page of 0",
          "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
            {"res": {}, "headers": {"x-next-page": "0"}}],
          "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
        {"name": "a next page of false",
          "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
          "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
        {"name": "more pages by their number", "query": ["page"],
          "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
            {"res": {"has_more": false}}],
          "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
          "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "more pages by their number in the body", "fields": ["page"],
          "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
          "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
          "bodies": [{"page": 1}, {"page": 2}]},
        {"name": "more pages and nothing to ask with",
          "answers": [{"res": {"has_more": true}}],
          "urls": ["/w"],
          "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
        {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
          "answers": [{"res": {"next": "/w?page=1"}}],
          "urls": ["/w?limit=5&page=1"],
          "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
        {"name": "the page number just asked for", "query": ["page"],
          "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
          "urls": ["/w?page=1", "/w?page=2"],
          "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
        {"name": "a cursor that comes back",
          "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
          "urls": ["/w", "/w?cursor=c2"],
          "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
        {"name": "a scroll until a page is empty", "query": ["cursor"],
          "page": {"cursor": "headers.x-cursor"},
          "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
            {"res": [2], "headers": {"x-cursor": "s1"}},
            {"res": [], "headers": {"x-cursor": "s1"}}],
          "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
          "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
        {"name": "an empty page with a new cursor", "query": ["cursor"],
          "page": {"cursor": "headers.x-cursor"},
          "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
          "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "a link beside the cursor just asked for", "query": ["cursor"],
          "answers": [{"res": {"next_cursor": "c2"}},
            {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
          "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
          "paging": {"cursor": null, "hasMore": false}},
        {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
          "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
          "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
        {"name": "a cursor beside an empty next cursor",
          "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
          "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "a link to another origin",
          "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
          "urls": ["/w"],
          "paging": {"next": null, "foreign": "https://other.test/w?page=2",
            "hasMore": false, "unreachable": true}},
        {"name": "a URL for the next page",
          "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
          "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
        {"name": "a path for the next page",
          "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
          "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
        {"name": "a page number where a next is a link", "options": {"next": "url"},
          "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
          "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
        {"name": "a next that is a page number", "query": ["page"],
          "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
          "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
          "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
        {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
          "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
          "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
          "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
          "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
          "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
          "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "a link inside a next",
          "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
            {"res": {"next": {"page": 4}}}],
          "urls": ["/w", "/w?after=2", "/w?after=3"],
          "paging": {"next": null, "cursor": null, "hasMore": false}},
        {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
          "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
          "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
        {"name": "a next that is a flag", "query": ["page"],
          "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
          "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
        {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
          "answers": [{"res": {"meta": {"after": true}}}],
          "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "an object where a cursor goes in the query", "query": ["cursor"],
          "answers": [{"res": {"next_cursor": {"id": 5}}}],
          "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
          "body": {"about": "x"},
          "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
            {"res": {"next_cursor": {}}}],
          "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
          "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
        {"name": "a page count", "query": ["page"],
          "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
          "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
          "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
          "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
          "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
          "bodies": [{"page": 1}, {"page": 2}]},
        {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
          "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
            {"res": {"pages": [3], "limit": 2, "total": 4}}],
          "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
        {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
          "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
            {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
          "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
        {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
          "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
          "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
        {"name": "a page size of 0", "query": ["page"],
          "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
          "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
        {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
          "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
          "urls": ["/w?page=1", "/w?page=2"],
          "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a next link whose URL holds a comma", "query": ["page"],
          "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
          "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a next page given as an object", "query": ["page"],
          "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
            {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
          "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
          "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
          "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
          "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a page count beside a link that is not next", "query": ["page"],
          "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
          "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a page count beside an empty header", "query": ["page"],
          "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
          "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a page count beside a next of null", "query": ["page"],
          "answers": [{"res": {"totalPages": 3, "next": null}}],
          "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
          "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
          "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a page count on a route that takes no page",
          "answers": [{"res": {"totalPages": 3}}],
          "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
          "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
            {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
          "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
          "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
          "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
            {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
          "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
        {"name": "a cursor under the name the model records", "query": ["marker"],
          "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
          "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
          "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
          "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
          "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
          "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
          "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
          "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
          "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
          "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "a first page an option sets over the one the model records", "query": ["page"],
          "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
          "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
        {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
          "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
          "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
        {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
          "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
          "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
          "answers": [{"res": {"next_page": 2}}, {"res": {}}],
          "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
        {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
          "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
        {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
          "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
            {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
          "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
          "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
        {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
          "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
          "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
        {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
          "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
          "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
      ]
    ]], 1, json.null)

    -- A point as the generated config writes it.
    local function paging_point(c)
      if c.vars ~= nil then
        local vars = {}
        for i, name in ipairs(c.vars) do vars[i] = { name = name } end
        return { kind = "graphql", method = "POST", graphql = { vars = vars, page = {
          connpath = "data.w", cursor = "pageInfo.endCursor", more = "pageInfo.hasNextPage" } } }
      end
      local point = { kind = "http", method = "GET", args = { query = {} },
        transform = { res = "`body.items`" } }
      if c.page ~= nil then
        point.transform.page = {}
        for part, held in pairs(c.page) do
          point.transform.page[part] = type(held) == "string" and "`" .. held .. "`" or held
        end
      end
      for _, name in ipairs(c.query or {}) do
        table.insert(point.args.query, { name = name, orig = name, kind = "query" })
      end
      if c.fields ~= nil then
        point.method = "POST"
        point.fields = c.fields
      end
      return point
    end

    local numbered = paging_point({ query = { "page" } })

    for _, c in ipairs(PAGING_CASES) do
      it("follows what the config says: " .. c.name, function()
        local answers = c.answers or { c }
        local rec = recording_server(function(n)
          local answer = answers[math.min(n, #answers)]
          return make_texted(json.encode(answer.res or {}), answer.headers)
        end)
        local h = make_client({ features = {
          { name = "paging", options = c.options },
        }, server = rec.server })
        local paging = {}
        for n, url in ipairs(c.urls) do
          local point = paging_point(c)
          h.op({ op = "list", method = point.method, path = "/w", point = point,
            body = vs.clone(c.body), ctrl = { paging = paging } })
          assert.are.equal("http://api.test" .. url, rec.calls[n].url)
          if c.bodies ~= nil then
            assert.are.same(c.bodies[n], json.decode(rec.calls[n].fetchdef.body))
          end
          if n < #answers then
            assert.is_true(paging.hasMore)
          end
          if n == #answers then
            for key, want in pairs(c.paging) do
              if want == json.null then
                assert.is_nil(paging[key])
              else
                assert.are.equal(want, paging[key])
              end
            end
          end
        end
      end)
    end

    it("stamps page/limit and reads header signals", function()
      local rec = recording_server(function()
        return make_response(200, { items = { 1, 2 } }, {
          ["x-next-page"] = "2",
          ["x-total-count"] = "5",
          ["link"] = '</w?page=2>; rel="next"',
        })
      end)
      local h = make_client({ features = {
        { name = "paging", options = { limit = 2 } },
      }, server = rec.server })
      local res = h.op({ op = "list", path = "/w", point = numbered })
      assert.is_truthy(string.find(rec.calls[1].url, "[?&]page=1"))
      assert.is_truthy(string.find(rec.calls[1].url, "[?&]limit=2"))
      assert.are.equal(2, res.result.paging.nextPage)
      assert.are.equal(5, res.result.paging.totalCount)
      assert.are.equal("/w?page=2", res.result.paging.next)
    end)

    it("body cursor + explicit cursor request", function()
      local rec = recording_server(function()
        return make_response(200, { nextCursor = "abc", hasMore = true })
      end)
      local h = make_client({ features = {
        { name = "paging" },
      }, server = rec.server })
      local res = h.op({ op = "list", path = "/w", ctrl = { paging = { cursor = "xyz" } } })
      assert.is_truthy(string.find(rec.calls[1].url, "[?&]cursor=xyz"))
      assert.are.equal("abc", res.result.paging.cursor)
      assert.is_true(res.result.paging.hasMore)
    end)

    -- The documented hasMore loop, one request per page.
    local function walk(reply, options)
      local rec = recording_server(reply)
      local h = make_client({ features = { { name = "paging", options = options } }, server = rec.server })
      local paging = {}
      local ctrl = { paging = paging }
      h.op({ op = "list", path = "/w", ctrl = ctrl, point = numbered })
      while paging.hasMore == true and #rec.calls < 4 do
        h.op({ op = "list", path = "/w", ctrl = ctrl, point = numbered })
      end
      local urls = {}
      for i, call in ipairs(rec.calls) do urls[i] = call.url end
      return urls, paging
    end

    it("a body next that is not a URL is sent back as the cursor", function()
      local pages = { "c3", "c6" }
      local urls, paging = walk(function(n) return make_response(200, { next = pages[n] }) end)
      assert.are.same({ "http://api.test/w?page=1", "http://api.test/w?cursor=c3",
        "http://api.test/w?cursor=c6" }, urls)
      assert.is_false(paging.hasMore)
    end)

    it("a body next URL is the next request", function()
      local pages = { "http://api.test/v2/w?cursor=c%2F3&limit=3", "/v2/w?cursor=c6" }
      local urls, paging = walk(function(n) return make_response(200, { next = pages[n] }) end)
      assert.are.same({ "http://api.test/w?page=1", "http://api.test/v2/w?cursor=c%2F3&limit=3",
        "http://api.test/v2/w?cursor=c6" }, urls)
      assert.is_false(paging.hasMore)
    end)

    it("a Link next URL is the next request", function()
      local links = { '<http://api.test/w?after=b3>; rel="next"', '</w?after=b6>; rel="next"' }
      local urls, paging = walk(function(n)
        return make_response(200, {}, links[n] and { link = links[n] } or nil)
      end)
      assert.are.same({ "http://api.test/w?page=1", "http://api.test/w?after=b3",
        "http://api.test/w?after=b6" }, urls)
      assert.is_false(paging.hasMore)
    end)

    it("a query-only Link keeps the path", function()
      local links = { '</v1/items?page=2>; rel="next"', '<?page=3>; rel="next"' }
      local urls = walk(function(n)
        return make_response(200, {}, links[n] and { link = links[n] } or nil)
      end)
      assert.are.same({ "http://api.test/w?page=1", "http://api.test/v1/items?page=2",
        "http://api.test/v1/items?page=3" }, urls)
    end)

    it("a path-relative Link resolves against the request", function()
      local links = { '</v1/items?page=2>; rel="next"', '<more?page=3>; rel="next"' }
      local urls = walk(function(n)
        return make_response(200, {}, links[n] and { link = links[n] } or nil)
      end)
      assert.are.same({ "http://api.test/w?page=1", "http://api.test/v1/items?page=2",
        "http://api.test/v1/more?page=3" }, urls)
    end)

    it("a link to another origin ends the walk", function()
      local urls, paging = walk(function()
        return make_response(200, {}, { link = '<https://elsewhere.test/w?after=b3>; rel="next"' })
      end)
      assert.are.same({ "http://api.test/w?page=1" }, urls)
      assert.is_false(paging.hasMore)
      assert.are.equal("https://elsewhere.test/w?after=b3", paging.foreign)
    end)

    it("a link that asks for the same page, its port spelled out, ends the walk", function()
      local urls, paging = walk(function()
        return make_response(200, {}, { link = '<http://api.test:80/w?page=1>; rel="next"' })
      end)
      assert.are.same({ "http://api.test/w?page=1" }, urls)
      assert.is_false(paging.hasMore)
      assert.is_nil(paging.foreign)
    end)

    it("next cursor sends a value starting with a slash as the cursor", function()
      local pages = { "/c3" }
      local urls, paging = walk(function(n) return make_response(200, { next = pages[n] }) end,
        { next = "cursor" })
      assert.are.same({ "http://api.test/w?page=1", "http://api.test/w?cursor=%2Fc3" }, urls)
      assert.is_false(paging.hasMore)
    end)

    it("follows a link to a server the operation declares", function()
      local point = { servers = { { url = "https://files.api.test/v1" } } }
      local link = "https://files.api.test/v1/widget?after=b3"
      local rec = recording_server(function(n)
        return make_response(200, { n }, n == 1 and { link = "<" .. link .. '>; rel="next"' } or {})
      end)
      local h = make_client({ features = { { name = "paging" } }, server = rec.server })
      local paging = {}
      h.op({ op = "list", path = "/widget", ctrl = { paging = paging }, point = point })
      assert.is_nil(paging.foreign)
      assert.is_true(paging.hasMore)
      h.op({ op = "list", path = "/widget", ctrl = { paging = paging }, point = point })
      local urls = {}
      for i, call in ipairs(rec.calls) do urls[i] = call.url end
      assert.are.same({ "http://api.test/widget", link }, urls)
      assert.is_false(paging.hasMore)

      local other = recording_server(function()
        return make_response(200, { 1 }, { link = "<" .. link .. '>; rel="next"' })
      end)
      local without = make_client({ features = { { name = "paging" } }, server = other.server })
      paging = {}
      without.op({ op = "list", path = "/widget", ctrl = { paging = paging } })
      assert.are.equal(link, paging.foreign)
      assert.is_false(paging.hasMore)
    end)

    it("keeps a path from a declared server it followed on that server", function()
      local point = { servers = { { url = "https://files.api.test/v1" } } }
      local links = { '<https://files.api.test/v1/widget?after=b3>; rel="next"',
        '</v1/widget?after=c4>; rel="next"' }
      local rec = recording_server(function(n)
        return make_response(200, { n }, links[n] and { link = links[n] } or {})
      end)
      local h = make_client({ features = { { name = "paging" } }, server = rec.server })
      local paging = {}
      h.op({ op = "list", path = "/widget", ctrl = { paging = paging }, point = point })
      h.op({ op = "list", path = "/widget", ctrl = { paging = paging }, point = point })
      assert.are.equal("https://files.api.test/v1/widget?after=c4", paging.next)
      h.op({ op = "list", path = "/widget", ctrl = { paging = paging }, point = point })
      local urls = {}
      for i, call in ipairs(rec.calls) do urls[i] = call.url end
      assert.are.same({ "http://api.test/widget", "https://files.api.test/v1/widget?after=b3",
        "https://files.api.test/v1/widget?after=c4" }, urls)
      assert.is_false(paging.hasMore)
    end)

    it("non-list op is not paged", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "paging" },
      }, server = rec.server })
      h.op({ op = "load", path = "/w/1", point = numbered })
      assert.is_nil(string.find(rec.calls[1].url, "[?&]page="))
    end)

    it("inactive paging adds nothing", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "paging", options = { active = false } },
      }, server = rec.server })
      h.op({ op = "list", path = "/w", point = numbered })
      assert.is_nil(string.find(rec.calls[1].url, "[?&]page="))
    end)
  end) end


  -- streaming ---------------------------------------------------------------
  if has_feature("streaming") then describe("streaming", function()

    it("streams list items", function()
      local clock = make_clock()
      local rec = recording_server(function()
        return make_response(200, { "a", "b", "c" })
      end)
      local h = make_client({ features = {
        { name = "streaming", options = { chunkDelay = 5, sleep = clock.sleep } },
      }, server = rec.server })
      local res = h.op({ op = "list", path = "/w" })
      assert.is_true(res.result.streaming)
      local seen = {}
      for item in res.result.stream() do
        table.insert(seen, item)
      end
      assert.are.same({ "a", "b", "c" }, seen)
      assert.are.equal(15, clock.time())
    end)

    it("batches with chunkSize", function()
      local rec = recording_server(function()
        return make_response(200, { 1, 2, 3, 4, 5 })
      end)
      local h = make_client({ features = {
        { name = "streaming", options = { chunkSize = 2 } },
      }, server = rec.server })
      local res = h.op({ op = "list", path = "/w" })
      local batches = {}
      for b in res.result.stream() do
        table.insert(batches, b)
      end
      assert.are.same({ { 1, 2 }, { 3, 4 }, { 5 } }, batches)
    end)

    it("a failed result keeps no stream", function()
      local rec = recording_server(function() return make_response(503, {}) end)
      local h = make_client({ features = { { name = "streaming" } }, server = rec.server })
      local res = h.op({ op = "list", path = "/w" })
      assert.is_nil(res.result.stream)
      assert.is_nil(res.result.streaming)
    end)

    it("an empty list streams nothing", function()
      local rec = recording_server(function() return make_response(200, {}) end)
      local h = make_client({ features = { { name = "streaming" } }, server = rec.server })
      local res = h.op({ op = "list", path = "/w" })
      local seen = {}
      for item in res.result.stream() do table.insert(seen, item) end
      assert.are.same({}, seen)
    end)

    it("non-list op is not streamed", function()
      local h = make_client({ features = { { name = "streaming" } } })
      local res = h.op({ op = "load" })
      assert.is_nil(res.result.streaming)
    end)

    it("inactive streaming attaches nothing", function()
      local rec = recording_server(function()
        return make_response(200, { "a" })
      end)
      local h = make_client({ features = {
        { name = "streaming", options = { active = false } },
      }, server = rec.server })
      local res = h.op({ op = "list", path = "/w" })
      assert.is_nil(res.result.streaming)
    end)
  end) end


  -- proxy ---------------------------------------------------------------
  if has_feature("proxy") then describe("proxy", function()

    it("routes through the proxy and invokes an agent factory", function()
      local rec = recording_server()
      local agent_url = ""
      local h = make_client({ features = {
        { name = "proxy", options = {
          url = "http://proxy:8080",
          agent = function(u) agent_url = u; return { a = 1 } end } },
      }, server = rec.server })
      h.op({ op = "load" })
      assert.are.equal("http://proxy:8080", rec.calls[1].fetchdef.proxy)
      assert.are.equal(1, rec.calls[1].fetchdef.dispatcher.a)
      assert.are.equal("http://proxy:8080", agent_url)
      assert.are.equal(1, h.client._proxy.routed)
    end)

    it("bypasses noProxy hosts", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "proxy", options = { url = "http://proxy:8080", noProxy = { "api.test" } } },
      }, server = rec.server, base = "http://api.test" })
      h.op({ op = "load" })
      assert.is_nil(rec.calls[1].fetchdef.proxy)
    end)

    it("inactive proxy does not wrap", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "proxy", options = { active = false, url = "http://proxy:8080" } },
      }, server = rec.server })
      h.op({ op = "load" })
      assert.is_nil(rec.calls[1].fetchdef.proxy)
    end)

    it("no url set is a no-op", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "proxy", options = {} },
      }, server = rec.server })
      h.op({ op = "load" })
      assert.is_nil(rec.calls[1].fetchdef.proxy)
    end)

    it("fromEnv reads HTTPS_PROXY via the injectable getenv", function()
      local rec = recording_server()
      local env = { HTTPS_PROXY = "http://env-proxy:8080" }
      local h = make_client({ features = {
        { name = "proxy", options = {
          fromEnv = true, getenv = function(k) return env[k] end } },
      }, server = rec.server })
      h.op({ op = "load" })
      assert.are.equal("http://env-proxy:8080", rec.calls[1].fetchdef.proxy)
    end)

    it("fromEnv fills an empty option", function()
      local env = { HTTPS_PROXY = "http://env-proxy:8080", NO_PROXY = "api.test" }
      local cases = { { {}, nil }, { { "other.test" }, "http://env-proxy:8080" } }
      for _, case in ipairs(cases) do
        local rec = recording_server()
        local h = make_client({ features = {
          { name = "proxy", options = {
            fromEnv = true, url = "", noProxy = case[1],
            getenv = function(k) return env[k] end } },
        }, server = rec.server, base = "http://api.test" })
        h.op({ op = "load" })
        assert.are.equal(case[2], rec.calls[1].fetchdef.proxy)
      end
    end)

    it("an empty url is no url", function()
      local rec = recording_server()
      local h = make_client({ features = {
        { name = "proxy", options = { url = "", noProxy = {} } },
      }, server = rec.server })
      h.op({ op = "load" })
      assert.is_nil(rec.calls[1].fetchdef.proxy)
    end)
  end) end


  -- composition ---------------------------------------------------------
  if has_feature("cache") and has_feature("netsim") then
    it("cache + netsim: a hit skips the simulated failure", function()
      local h = make_client({ features = {
        { name = "netsim", options = { failEvery = 2 } },
        { name = "cache", options = { ttl = 10000 } },
      } })
      assert.is_true(h.op({ op = "load", path = "/w" }).ok)
      assert.is_true(h.op({ op = "load", path = "/w" }).ok)
      assert.are.equal(1, h.client._netsim.calls)
    end)
  end
end)
