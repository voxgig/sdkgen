-- ProjectName SDK pipeline test
--
-- Direct unit tests for the operation-pipeline utilities. The generated
-- entity tests exercise the happy path; these drive the error and edge
-- branches (missing spec/response/result, 4xx handling, transport
-- failures, feature ordering, auth header shaping) that a normal
-- success-path op never reaches. All utilities are reached through the
-- registered Utility type, so this suite is API-agnostic.
--
-- Adaptations from the TS suite (noted per case below):
-- - Lua utilities return `(value, err)` pairs instead of Error instances,
--   so error assertions check the second return value's `code`.
-- - `done`/`make_error` return errors rather than throwing.
-- - A body-parse exception test is inapplicable: the Lua `result_body`
--   calls `json_func` directly (transport json functions are plain Lua
--   closures, not deserialisers that can throw on re-read).

require("utility.register")

local json = require("dkjson")
local vs = require("utility.struct.struct")
local optionmod = require("utility.option")
local runner = require("test.runner")
local Utility = require("core.utility_type")
local Context = require("core.context")
local Spec = require("core.spec")
local Result = require("core.result")
local Response = require("core.response")
local Operation = require("core.operation")
local BaseFeature = require("feature.base_feature")
local ProjectNameError = require("core.error")
local base64 = require("utility.clean").base64

local CONFIG = require("config_shared")()
local ascii = require("utility.ascii")


local ALLOW = {
  op = { "load", "list", "create", "update", "remove" },
  method = { "GET", "PUT", "POST", "PATCH", "DELETE" },
}


-- Transport-shaped response with a re-readable body + plain lowercase
-- header table.
local function transport_resp(status, data, headers)
  local h = {}
  for k, v in pairs(headers or {}) do
    h[ascii.lower(k)] = v
  end
  return {
    status = status,
    statusText = status < 400 and "OK" or "ERR",
    body = "body",
    json = function() return data end,
    headers = h,
  }
end


-- The first entity the client makes that has an operation, whatever this API
-- names it.
local function an_entity(client, op)
  local names = {}
  for name in pairs(client:get_root_ctx().config.entity or {}) do
    table.insert(names, name)
  end
  table.sort(names, ascii.less)
  for _, name in ipairs(names) do
    local accessor = name:gsub("_(%l)", ascii.upper):gsub("^%l", ascii.upper)
    local ok, ent = pcall(function() return client[accessor](client) end)
    if ok and type(ent) == "table" and type(ent[op or "make"]) == "function" then
      return ent
    end
  end
  return nil
end


-- A transport's answer that counts the times it is let go; `reads` keeps its json().
local function counted(status, reads)
  local answer = transport_resp(status, { ok = status < 400 })
  if not reads then
    answer.json = nil
  end
  answer.released = 0
  answer.cancel = function() answer.released = answer.released + 1 end
  return answer
end


local function base_ctx(over)
  over = over or {}
  local ctx = Context.new({ opname = over.opname or "" }, nil)
  ctx.utility = over.utility or Utility.new()
  if over.client ~= nil then
    ctx.client = over.client
  end
  if over.op ~= nil then
    ctx.op = over.op
  end
  ctx.options = runner.at_path(over.options or { allow = ALLOW })
  return ctx
end


describe("pipeline", function()

  describe("feature order", function()
    -- options.feature accepts an ordered LIST (developer add-order)
    -- or a map (defaults test-first); make_options records the resolved order
    -- in the option table.

    -- The config declares each feature named here, and the server the options
    -- name: make_options refuses any other. The order is of the active ones, as
    -- the constructor reads it: an option filled in names its feature too.
    local function resolve(feature)
      local ctx = Context.new({}, nil)
      ctx.utility = Utility.new()
      ctx.options = runner.at_path({ feature = feature })
      local named = runner.walk(ctx.options, runner.path_of("server.name"))
      ctx.config = { options = {}, servers = { { name = named, url = "https://order.example.test" } },
        feature = { cache = {}, metrics = {}, retry = {}, test = {} } }
      ctx.utility.make_options(ctx)
      local active = {}
      for _, name in ipairs(optionmod.option(ctx, optionmod.DERIVED.featureorder)) do
        if optionmod.feature_option(ctx, name, "active") == true then active[#active + 1] = name end
      end
      return table.concat(active, ",")
    end

    it("map form is ordered test-first", function()
      assert.are.equal("test,metrics", resolve({
        metrics = { active = true },
        test = { active = true },
      }))
    end)

    it("list form preserves the explicit order", function()
      assert.are.equal("metrics,test", resolve({
        { name = "metrics", active = true },
        { name = "test", active = true },
      }))
    end)

    it("map form with no test orders deterministically", function()
      assert.are.equal("cache,retry", resolve({
        retry = { active = true },
        cache = { active = true },
      }))
    end)
  end)

  describe("makePoint + makeSpec", function()

    it("make_point rejects a disallowed operation", function()
      local ctx = base_ctx({
        op = Operation.new({ name = "nope" }),
        options = { allow = { op = { "load" } } },
      })
      local _, err = ctx.utility.make_point(ctx)
      assert.are.equal("point_op_allow", err.code)
    end)

    it("an allow list entry may name an action: <entity>.<op>:<action>", function()
      local plain = { method = "GET", parts = { "episode", "{id}" },
        select = { exist = { "id" } } }
      local audio = { method = "GET", parts = { "episode", "{id}", "audio" },
        select = { exist = { "id" }, ["$action"] = "audio" } }
      local function point(allow, reqmatch)
        local ctx = base_ctx({
          op = Operation.new({ name = "load", entity = "episode", input = "match",
            points = { plain, audio } }),
          options = { allow = { op = { allow } } },
        })
        ctx.reqmatch = reqmatch
        ctx.match = {}
        local out, err = ctx.utility.make_point(ctx)
        return err ~= nil and err.code or out
      end
      local AUDIO = { ["$action"] = "audio", id = "e1" }
      local RECORD = { id = "e1" }
      assert.are.equal(audio, point("episode.load:audio", AUDIO))
      assert.are.equal("point_op_allow", point("episode.load:audio", RECORD))
      assert.are.equal(audio, point("Episode.Load:AUDIO", AUDIO))
      assert.are.equal("point_op_allow", point("episode.load:video", AUDIO))
      assert.are.equal(audio, point("episode.load", AUDIO))
      assert.are.equal(audio, point("load", AUDIO))
      assert.are.equal(plain, point("load", RECORD))
      assert.are.equal("point_op_allow", point("list", RECORD))
    end)

    it("make_point rejects an operation with no endpoints", function()
      local ctx = base_ctx({ op = Operation.new({ name = "load" }) })
      local _, err = ctx.utility.make_point(ctx)
      assert.are.equal("point_no_points", err.code)
    end)

    it("make_point returns the single point", function()
      local point = { method = "GET", parts = { "a" } }
      local ctx = base_ctx({
        op = Operation.new({ name = "load", points = { point } }),
      })
      local out, err = ctx.utility.make_point(ctx)
      assert.is_nil(err)
      assert.are.equal(point, out)
      assert.are.equal(point, ctx.point)
    end)

    it("make_point short-circuits a feature-supplied point", function()
      local preset = { method = "GET" }
      local ctx = base_ctx({})
      ctx.out["point"] = preset
      local out, err = ctx.utility.make_point(ctx)
      assert.is_nil(err)
      assert.are.equal(preset, out)
    end)

    it("make_point surfaces a feature-supplied error (rbac short-circuit)", function()
      local denial = ProjectNameError.new("rbac_denied", "denied", nil)
      local ctx = base_ctx({})
      ctx.out["point"] = denial
      local out, err = ctx.utility.make_point(ctx)
      assert.is_nil(out)
      assert.are.equal("rbac_denied", err.code)
    end)

    it("make_spec short-circuits a feature-supplied spec", function()
      local preset = { method = "GET" }
      local ctx = base_ctx({})
      ctx.out["spec"] = preset
      local out, err = ctx.utility.make_spec(ctx)
      assert.is_nil(err)
      assert.are.equal(preset, out)
      assert.are.equal(preset, ctx.spec)
    end)
  end)


  describe("makeResponse", function()

    it("guards missing spec / response / result", function()
      local ctx = base_ctx({})
      ctx.spec = nil
      ctx.response = Response.new({})
      ctx.result = Result.new({})
      local _, err = ctx.utility.make_response(ctx)
      assert.are.equal("response_no_spec", err.code)

      ctx = base_ctx({})
      ctx.spec = Spec.new({ step = "s" })
      ctx.response = nil
      ctx.result = Result.new({})
      _, err = ctx.utility.make_response(ctx)
      assert.are.equal("response_no_response", err.code)

      ctx = base_ctx({})
      ctx.spec = Spec.new({ step = "s" })
      ctx.response = Response.new({})
      ctx.result = nil
      _, err = ctx.utility.make_response(ctx)
      assert.are.equal("response_no_result", err.code)
    end)

    it("a 4xx response sets result.err and copies headers", function()
      local ctx = base_ctx({})
      ctx.spec = Spec.new({ step = "s" })
      ctx.response = Response.new(transport_resp(404, nil, { ["x-a"] = "1" }))
      ctx.result = Result.new({})
      local _, err = ctx.utility.make_response(ctx)
      assert.is_nil(err)
      assert.is_not_nil(ctx.result.err)
      assert.are.equal(404, ctx.result.status)
      assert.are.equal("1", ctx.result.headers["x-a"])
    end)

    it("a 2xx response parses the body and marks ok", function()
      local ctx = base_ctx({})
      ctx.spec = Spec.new({ step = "s" })
      ctx.response = Response.new(transport_resp(200, { v = 1 }))
      ctx.result = Result.new({})
      local _, err = ctx.utility.make_response(ctx)
      assert.is_nil(err)
      assert.is_true(ctx.result.ok)
      assert.are.equal(1, ctx.result.body.v)
    end)

    it("records to ctrl.explain when explain is on", function()
      local ctx = base_ctx({})
      ctx.ctrl.explain = {}
      ctx.spec = Spec.new({ step = "s" })
      ctx.response = Response.new(transport_resp(200, { v = 2 }))
      ctx.result = Result.new({})
      ctx.utility.make_response(ctx)
      assert.is_not_nil(ctx.ctrl.explain["result"])
    end)

    it("short-circuits when a feature already supplied the response", function()
      local preset = Response.new(transport_resp(299))
      local ctx = base_ctx({})
      ctx.out["response"] = preset
      local out, err = ctx.utility.make_response(ctx)
      assert.is_nil(err)
      assert.are.equal(preset, out)
    end)

    -- A failed call's answer that offers no json(): no step reads its body.
    it("an unread answer to a failed call is let go once", function()
      local shapes = {}
      for _, case in ipairs({ { "its own error", 200, false }, { "a failed status", 503, false },
          { "read by its json", 503, true } }) do
        local shape, status, reads = case[1], case[2], case[3]
        local answer = counted(status, reads)
        if status == 200 then
          answer.err = ProjectNameError.new("own", "own", nil)
        end
        local ctx = base_ctx({})
        ctx.spec = Spec.new({ step = "s" })
        ctx.response = Response.new(answer)
        ctx.result = Result.new({})
        local _, err = ctx.utility.make_response(ctx)
        assert.is_nil(err, shape)
        assert.is_not_nil(ctx.result.err, shape)
        shapes[shape] = answer.released
      end
      assert.are.same({ ["its own error"] = 1, ["a failed status"] = 1, ["read by its json"] = 0 },
        shapes, "the answers were let go " .. vs.jsonify(shapes, { indent = 0 }) .. " time(s)")
    end)
  end)


  describe("makeResult", function()

    it("guards missing spec / result", function()
      local ctx = base_ctx({})
      ctx.spec = nil
      ctx.result = Result.new({})
      local _, err = ctx.utility.make_result(ctx)
      assert.are.equal("result_no_spec", err.code)

      ctx = base_ctx({})
      ctx.spec = Spec.new({ step = "s" })
      ctx.result = nil
      _, err = ctx.utility.make_result(ctx)
      assert.are.equal("result_no_result", err.code)
    end)

    it("list op wraps resdata into entity instances", function()
      local made = {}
      local entity = {}
      function entity:make()
        local ent = {}
        function ent:data_set(d)
          table.insert(made, d)
        end
        return ent
      end

      local ctx = base_ctx({ opname = "list" })
      ctx.entity = entity
      ctx.spec = Spec.new({ step = "s" })
      ctx.result = Result.new({ resdata = { { a = 1 }, { a = 2 } } })

      local r, err = ctx.utility.make_result(ctx)
      assert.is_nil(err)
      assert.are.equal(2, #r.resdata)
      assert.are.equal(2, #made)
    end)

    it("an empty list yields an empty resdata table", function()
      local entity = {}
      function entity:make()
        local ent = {}
        function ent:data_set(_) end
        return ent
      end

      local ctx = base_ctx({ opname = "list" })
      ctx.entity = entity
      ctx.spec = Spec.new({ step = "s" })
      ctx.result = Result.new({ resdata = {} })

      local r, err = ctx.utility.make_result(ctx)
      assert.is_nil(err)
      assert.are.equal(0, #r.resdata)
    end)

    it("short-circuits on a preset result", function()
      local preset = { ok = true }
      local ctx = base_ctx({})
      ctx.out["result"] = preset
      local out, err = ctx.utility.make_result(ctx)
      assert.is_nil(err)
      assert.are.equal(preset, out)
    end)
  end)


  describe("makeResult holds each listed record once", function()
    local sdk = require("project-name-_sdk")

    local function items()
      return { { id = "item0" }, { id = "item1" }, { id = "item2" } }
    end

    -- A hook that records each name it fires, in front of the client's own.
    local function recording(utility, fired)
      local hook = utility.feature_hook
      utility.feature_hook = function(ctx, name)
        table.insert(fired, name)
        return hook(ctx, name)
      end
    end

    local function count(list, name)
      local n = 0
      for _, v in ipairs(list) do
        if v == name then n = n + 1 end
      end
      return n
    end

    it("each record is one entity on the client utility, with each hook once", function()
      local client = sdk.test(nil, nil)
      local ent = an_entity(client)
      if ent == nil then return pending("this SDK has no entity") end
      local utility = client:get_root_ctx().utility
      local fired = {}
      recording(utility, fired)

      local ctx = utility.make_context({ opname = "list" }, ent._entctx)
      ctx.spec = Spec.new({ step = "s" })
      ctx.result = Result.new({ ok = true, resdata = items() })
      local r, err = utility.make_result(ctx)
      assert.is_nil(err)

      assert.are.same({ 3, 3, 0 }, {
        count(fired, "PostConstructEntity"), count(fired, "SetData"), count(fired, "GetData"),
      })
      local got = {}
      for _, listed in ipairs(r.resdata) do
        assert.are.equal(utility, listed._utility)
        table.insert(got, listed:data_get())
      end
      assert.are.same(items(), got)
    end)

    it("an entity's context makes its maps when first read", function()
      local ent = an_entity(sdk.test(nil, nil))
      if ent == nil then return pending("this SDK has no entity") end
      local ctx = ent._entctx
      for _, name in ipairs({ "out", "data", "reqdata", "match", "reqmatch" }) do
        assert.is_nil(rawget(ctx, name), name .. " was made before it was read")
        local made = ctx[name]
        assert.are.same({}, made)
        assert.are.equal(made, ctx[name])
      end
    end)

    it("an entity sees a utility member the client sets after the entity was made", function()
      local client = sdk.test(nil, nil)
      local ent = an_entity(client)
      if ent == nil then return pending("this SDK has no entity") end
      local seen = {}
      recording(client:get_root_ctx().utility, seen)
      ent:data_set({ id = "item0" })
      assert.are.same({ "SetData" }, seen)
    end)
  end)


  describe("get_utility", function()
    local sdk = require("project-name-_sdk")

    it("the copy holds every member the client utility holds", function()
      local client = sdk.test(nil, nil)
      local utility = client:get_root_ctx().utility
      local markers = {}
      for name in pairs(utility) do
        if name ~= "custom" then
          markers[name] = "marker:" .. name
        end
      end
      for name, marker in pairs(markers) do
        utility[name] = marker
      end
      utility.custom = { extra = "marker:custom" }

      local copied = client:get_utility()
      local held = {}
      for name in pairs(markers) do
        held[name] = copied[name]
      end
      assert.are.same(markers, held)
      assert.are.same(utility.custom, copied.custom)
      assert.are_not.equal(utility.custom, copied.custom)
    end)
  end)


  describe("makeRequest", function()

    local function request_ctx(fetcher)
      local u = Utility.new()
      if fetcher ~= nil then
        u.fetcher = fetcher
      end
      local ctx = base_ctx({ utility = u })
      ctx.spec = Spec.new({
        step = "s",
        method = "GET",
        headers = {},
        base = "http://h",
        prefix = "",
        suffix = "",
        parts = { "a" },
      })
      return ctx
    end

    it("guards a missing spec", function()
      local ctx = base_ctx({})
      ctx.spec = nil
      local _, err = ctx.utility.make_request(ctx)
      assert.are.equal("request_no_spec", err.code)
    end)

    it("a nil transport result becomes a response error", function()
      local ctx = request_ctx(function() return nil, nil end)
      local r, err = ctx.utility.make_request(ctx)
      assert.is_nil(err)
      assert.is_not_nil(r.err)
    end)

    it("a transport error is carried on the response", function()
      local boom = ProjectNameError.new("boom", "boom", nil)
      local ctx = request_ctx(function() return nil, boom end)
      local r, err = ctx.utility.make_request(ctx)
      assert.is_nil(err)
      assert.are.equal(boom, r.err)
    end)

    it("a normal transport response is wrapped", function()
      local ctx = request_ctx(function() return transport_resp(200, { a = 1 }), nil end)
      local r, err = ctx.utility.make_request(ctx)
      assert.is_nil(err)
      assert.are.equal(200, r.status)
    end)

    it("records the fetchdef to ctrl.explain", function()
      local ctx = request_ctx(function() return transport_resp(200, {}), nil end)
      ctx.ctrl.explain = {}
      ctx.utility.make_request(ctx)
      assert.is_not_nil(ctx.ctrl.explain["fetchdef"])
    end)

    it("the cleaned explain record keeps the body size, never a sensitive field", function()
      local field = "CANARY-PW-j4k8m2n6p0"
      local sent = nil
      local ctx = request_ctx(function(_c, _u, fd)
        sent = fd.body
        return transport_resp(200, {}), nil
      end)
      ctx.spec.method = "POST"
      ctx.spec.body = { password = field, title = "t" }
      ctx.ctrl.explain = {}
      ctx.utility.make_request(ctx)
      ctx.ctrl.explain["spec"] = ctx.spec
      ctx.result = Result.new({ ok = true })
      ctx.utility.done(ctx)
      assert.is_true(type(sent) == "string" and sent:find(field, 1, true) ~= nil,
        "the transport was not handed the field")
      assert.is_nil(vs.jsonify(ctx.ctrl.explain):find(field, 1, true),
        "the explain record carries the field")
      local fetchdef = ctx.ctrl.explain["fetchdef"]
      assert.are.equal(#sent, fetchdef.bodySize)
      assert.is_nil(fetchdef.body)
      assert.are.equal("POST", fetchdef.method)
    end)

    it("a fetchdef error surfaces as a response error", function()
      local ctx = request_ctx(nil)
      ctx.utility.make_fetch_def = function(_c)
        return nil, ProjectNameError.new("fetchdef_boom", "boom", nil)
      end
      local r, err = ctx.utility.make_request(ctx)
      assert.is_nil(err)
      assert.is_not_nil(r.err)
      assert.are.equal("fetchdef_boom", r.err.code)
    end)

    it("short-circuits a feature-supplied request", function()
      local preset = Response.new(transport_resp(201))
      local ctx = base_ctx({})
      ctx.out["request"] = preset
      local out, err = ctx.utility.make_request(ctx)
      assert.is_nil(err)
      assert.are.equal(preset, out)
    end)

    it("an answer beside an error is let go once", function()
      local boom = ProjectNameError.new("boom", "boom", nil)
      local answer = counted(200, true)
      local ctx = request_ctx(function() return answer, boom end)
      local r, err = ctx.utility.make_request(ctx)
      assert.is_nil(err)
      assert.are.equal(boom, r.err)
      assert.are.equal(1, answer.released, "the answer was let go " .. answer.released .. " time(s)")
    end)

    it("an answer that comes as the signal is set is let go once", function()
      local stopped = false
      local answer = counted(200, true)
      local ctx = request_ctx(function()
        stopped = true
        return answer, nil
      end)
      ctx.ctrl.signal = function() return stopped end
      local r, err = ctx.utility.make_request(ctx)
      assert.is_nil(err)
      assert.are.equal("request_aborted", r.err and r.err.code)
      assert.are.equal(1, answer.released, "the answer was let go " .. answer.released .. " time(s)")
    end)
  end)


  -- direct() hands on what it reads of an answer, and lets the rest go.
  describe("direct", function()

    local function direct(fetch)
      local sdk = require("project-name-_sdk")
      -- A cache would read the answer itself, and retry ask for another.
      local client = sdk.new(runner.at_path({ auth = { active = false },
        base = "http://direct.test/api", system = { fetch = fetch },
        feature = { cache = { active = false }, retry = { active = false } } }))
      return client:direct({ path = "/thing" })
    end

    it("an answer returned beside an error is let go once", function()
      local answer = counted(200, true)
      local res = direct(function() return answer, "read: connection reset by peer" end)
      assert.is_false(res.ok)
      assert.is_not_nil(res.err)
      assert.are.equal(1, answer.released,
        "the answer returned beside the error was let go " .. answer.released .. " time(s)")
    end)

    it("an answer whose body direct() does not read is let go once", function()
      local shapes = {}
      for _, case in ipairs({ { "no content", 204, true }, { "no reader", 200, false },
          { "a null body", 200, true }, { "read", 200, true } }) do
        local shape, status, reads = case[1], case[2], case[3]
        local answer = counted(status, reads)
        if shape == "a null body" then
          answer.body = json.null
        end
        local res = direct(function() return answer, nil end)
        assert.is_true(res.ok, shape)
        shapes[shape] = answer.released
      end
      assert.are.same({ ["no content"] = 1, ["no reader"] = 1, ["a null body"] = 1, ["read"] = 0 }, shapes,
        "the answers were let go " .. vs.jsonify(shapes, { indent = 0 }) .. " time(s)")
    end)
  end)


  describe("prepareBody", function()

    -- The point is what the generated config holds for an update whose
    -- definition declares no body.
    local function undeclared_body_spec(data, call)
      local ctx = base_ctx({
        opname = "update",
        op = Operation.new({ name = "update", entity = "x", input = "data" }),
      })
      ctx.point = {
        method = "PUT", parts = { "thing", "{id}", "seen" }, params = { "id" },
        args = {
          params = { { name = "id", orig = "id", kind = "param" } },
          header = { { name = "trace", orig = "X-Trace", kind = "header" } },
          query = { { name = "full", orig = "full", kind = "query" } },
          path = { { name = "id" } },
        },
        transform = { req = "`reqdata`", res = "`body`" },
        body = { kind = "none" },
      }
      ctx.reqdata = data
      ctx.ctrl.headers = call
      local headers = {}
      for k, v in pairs(call or { ["content-type"] = "application/json" }) do
        headers[k] = v
      end
      ctx.spec = Spec.new({ base = "http://h", path = "a", method = "PUT", headers = headers })
      ctx.spec.params = ctx.utility.prepare_params(ctx)
      ctx.spec.body = ctx.utility.prepare_body(ctx)
      local _, err = ctx.utility.make_fetch_def(ctx)
      assert.is_nil(err)
      return ctx.spec
    end

    it("an operation that declares no body sends its arguments without one", function()
      local spec = undeclared_body_spec({ id = "t1", trace = "a1", full = true })
      assert.is_nil(spec.body)
      assert.are.same({}, spec.headers)
      assert.are.equal("t1", spec.params["id"])
    end)

    it("without a body, the content type a call passes itself stays", function()
      local spec = undeclared_body_spec({ id = "t1" }, { ["Content-Type"] = "text/plain" })
      assert.is_nil(spec.body)
      assert.are.same({ ["Content-Type"] = "text/plain" }, spec.headers)
    end)

    it("a name beyond the arguments is sent as the body", function()
      local spec = undeclared_body_spec({ id = "t1", trace = "a1", note = "n" })
      assert.are.equal("n", spec.body["note"])
      assert.is_nil(spec.body["id"])
      assert.is_nil(spec.body["trace"])
      assert.are.same({ ["content-type"] = "application/json" }, spec.headers)
    end)
  end)


  describe("makeFetchDef", function()

    it("guards a missing spec", function()
      local ctx = base_ctx({})
      ctx.spec = nil
      local _, err = ctx.utility.make_fetch_def(ctx)
      assert.are.equal("fetchdef_no_spec", err.code)
    end)

    -- The headers a request goes out with: the call's own, or else the client's.
    local function sent_headers(method, body, call)
      local ctx = base_ctx({})
      ctx.ctrl.headers = call
      local headers = {}
      for k, v in pairs(call or { ["content-type"] = "application/json" }) do
        headers[k] = v
      end
      ctx.spec = Spec.new({ method = method, base = "http://h", path = "a", body = body, headers = headers })
      local fetchdef, err = ctx.utility.make_fetch_def(ctx)
      assert.is_nil(err)
      return fetchdef["headers"]
    end

    it("a write or a DELETE without a body states no content type", function()
      for _, method in ipairs({ "POST", "PUT", "PATCH", "DELETE" }) do
        assert.are.same({}, sent_headers(method))
      end
    end)

    it("a DELETE without a body keeps the content type its call passes", function()
      local own = { ["Content-Type"] = "text/plain" }
      assert.are.same(own, sent_headers("DELETE", nil, own))
    end)

    it("a DELETE with a body keeps that of the client, as a GET or a HEAD does without one", function()
      local client = { ["content-type"] = "application/json" }
      assert.are.same(client, sent_headers("DELETE", { x = 1 }))
      assert.are.same(client, sent_headers("GET"))
      assert.are.same(client, sent_headers("HEAD"))
    end)

    it("serialises a table body to JSON and inits a missing result", function()
      local ctx = base_ctx({})
      ctx.result = nil
      ctx.spec = Spec.new({
        step = "s",
        method = "POST",
        headers = {},
        base = "http://h",
        prefix = "",
        suffix = "",
        parts = { "a" },
        body = { x = 1 },
      })
      local fd, err = ctx.utility.make_fetch_def(ctx)
      assert.is_nil(err)
      assert.are.equal("string", type(fd["body"]))
      assert.is_truthy(string.find(fd["url"], "http://h", 1, true))
      assert.is_not_nil(ctx.result) -- result was lazily created
    end)
  end)


  describe("makeUrl", function()

    -- luasocket takes everything up to the first / as the host. The mock
    -- fetcher never parses the URL, so the built string is what is checked.
    local function url_for(base, path, query, followed)
      local ctx = base_ctx({})
      ctx.spec = Spec.new({ base = base, path = path, query = query, followed = followed })
      ctx.result = Result.new({})
      local url, err = ctx.utility.make_url(ctx)
      assert.is_nil(err)
      return url
    end

    it("gives a route at the server root the path /", function()
      assert.are.equal("https://api.test/?name=michael", url_for("https://api.test", "", { name = "michael" }))
      assert.are.equal("https://api.test/", url_for("https://api.test", ""))
      assert.are.equal("https://api.test/", url_for("https://api.test/", "/"))
    end)

    it("leaves a URL with a path, or with no authority, as it is", function()
      assert.are.equal("https://api.test/v1?name=michael", url_for("https://api.test/v1", "", { name = "michael" }))
      assert.are.equal("https://api.test/pets", url_for("https://api.test", "pets"))
      assert.are.equal("base-/p", url_for("base-", "p"))
    end)

    -- Many locales write 2.5 as 2,5.
    it("writes a fraction with a point, whatever the locale", function()
      assert.are.equal("https://api.test/?rate=2.5", url_for("https://api.test", "", { rate = 2.5 }))
      assert.are.equal("https://api.test/?rate=0.1", url_for("https://api.test", "", { rate = 0.1 }))
    end)

    -- With no origin in the base, a path that starts with // names a host.
    it("sends a followed link as written, and names no host", function()
      assert.are.equal("http://h/v1//a", url_for("http://h", "/v1//a", nil, true))
      assert.are.equal("http://h//other.test/a", url_for("http://h", "//other.test/a", nil, true))
      assert.are.equal("/other.test/a", url_for("", "//other.test/a", nil, true))
    end)

    it("puts the parameters after the query a path holds, and its fragment last", function()
      local function asked(path, query)
        local ctx = base_ctx({})
        ctx.spec = Spec.new({ base = "http://h", path = path, params = { id = "u1" }, query = query,
          authquery = { "api_key" } })
        ctx.result = Result.new({})
        local url, err = ctx.utility.make_url(ctx)
        assert.is_nil((ctx.result.resmatch or {})["api_key"])
        return err == nil and url or err.code
      end
      assert.are.equal("http://h/x?page=2", asked("/x?page=2"))
      assert.are.equal("http://h/x?page=2&size=5", asked("/x?page=2", { size = 5 }))
      assert.are.equal("http://h/x?page=2&api_key=KEY01", asked("/x?page=2", { api_key = "KEY01" }))
      assert.are.equal("http://h/x?page=2&size=5#top", asked("/x?page=2#top", { size = 5 }))
      assert.are.equal("http://h/x?size=5", asked("/x?", { size = 5 }))
      assert.are.equal("http://h/x/?next=https://a/b", asked("/x/?next=https://a/b"))
      assert.are.equal("http://h/x/u1?user=u1", asked("/x/{id}?user={id}"))
      assert.are.equal("url_param_missing", asked("/x?user={name}"))
    end)
  end)


  describe("makeError + done", function()

    it("done returns resdata on success", function()
      local ctx = base_ctx({})
      ctx.result = Result.new({ ok = true, resdata = 42 })
      local out, err = ctx.utility.done(ctx)
      assert.is_nil(err)
      assert.are.equal(42, out)
    end)

    -- Adapted: the Lua pipeline returns the error (no throw semantics).
    it("done returns the error when not ok", function()
      local ctx = base_ctx({})
      ctx.result = Result.new({ ok = false })
      local out, err = ctx.utility.done(ctx)
      assert.is_nil(out)
      assert.is_not_nil(err)
    end)

    it("done cleans ctrl.explain on success", function()
      local ctx = base_ctx({})
      ctx.ctrl.explain = { result = { err = "x" } }
      ctx.result = Result.new({ ok = true, resdata = 7 })
      local out = ctx.utility.done(ctx)
      assert.are.equal(7, out)
      assert.is_nil(ctx.ctrl.explain["result"]["err"])
    end)

    it("make_error returns resdata instead of erroring when throw is off", function()
      local ctx = base_ctx({})
      ctx.ctrl.throw_err = false
      ctx.result = Result.new({ ok = false, resdata = "fallback" })
      local out, err = ctx.utility.make_error(ctx, nil)
      assert.is_nil(err)
      assert.are.equal("fallback", out)
    end)

    it("make_error records to ctrl.explain", function()
      local ctx = base_ctx({})
      ctx.ctrl.throw_err = false
      ctx.ctrl.explain = {}
      ctx.result = Result.new({ ok = false })
      ctx.utility.make_error(ctx, nil)
      assert.is_not_nil(ctx.ctrl.explain["err"])
    end)

    it("make_error fires the PreUnexpected hook", function()
      local fired = 0
      local feat = BaseFeature.new()
      feat.PreUnexpected = function(_self, _ctx)
        fired = fired + 1
      end
      local client = { features = { feat } }
      local ctx = base_ctx({ client = client })
      ctx.result = Result.new({ ok = false })
      local _, err = ctx.utility.make_error(ctx,
        ProjectNameError.new("x", "boom", nil))
      assert.is_not_nil(err)
      assert.are.equal(1, fired)
      assert.is_not_nil(ctx.ctrl.err)
    end)
  end)


  describe("feature ordering", function()

    it("feature_add appends to the client feature list", function()
      local client = { features = { { name = "a" }, { name = "b" } } }
      local ctx = { client = client }
      local u = Utility.new()
      u.feature_add(ctx, { name = "z" })
      local names = {}
      for _, f in ipairs(client.features) do
        table.insert(names, f.name)
      end
      assert.are.equal("a,b,z", table.concat(names, ","))
    end)

    -- `_options` on an extend-feature instance positions it relative to an
    -- already-added feature (mirrors the ts featureAdd).
    it("feature_add honours __before__/__after__/__replace__", function()
      local client = { features = {} }
      local ctx = { client = client }
      local u = Utility.new()
      local function names()
        local out = {}
        for _, f in ipairs(client.features) do
          table.insert(out, f.name)
        end
        return table.concat(out, ",")
      end

      u.feature_add(ctx, { name = "a" })
      u.feature_add(ctx, { name = "b" })
      assert.are.equal("a,b", names())

      u.feature_add(ctx, { name = "z1", _options = { __before__ = "b" } })
      assert.are.equal("a,z1,b", names())

      u.feature_add(ctx, { name = "z2", _options = { __after__ = "a" } })
      assert.are.equal("a,z2,z1,b", names())

      u.feature_add(ctx, { name = "z3", _options = { __replace__ = "z1" } })
      assert.are.equal("a,z2,z3,b", names())

      -- An ordering option naming no existing feature falls back to append.
      u.feature_add(ctx, { name = "z4", _options = { __before__ = "missing" } })
      assert.are.equal("a,z2,z3,b,z4", names())
    end)

    it("feature_hook fires hooks in feature-list order", function()
      local order = {}
      local function recorder(name)
        local f = BaseFeature.new()
        f.PreRequest = function(_self, _ctx)
          table.insert(order, name)
        end
        return f
      end
      local client = { features = { recorder("a"), recorder("z") } }
      local u = Utility.new()
      u.feature_hook({ client = client }, "PreRequest")
      assert.are.equal("a,z", table.concat(order, ","))
    end)
  end)


  -- A first set of several schemes places each where the API declares it, and
  -- takes no auth.prefix.
  local first_set = type(CONFIG.sets) == "table" and CONFIG.sets[1] or nil
  local SEVERAL = type(first_set) == "table" and type(first_set.scheme) == "table" and #first_set.scheme > 1

  describe("prepareAuth", function()
    if SEVERAL then
      pending("the first set of this SDK sends several schemes, each placed where the API declares it")
      return
    end

    -- A cookie credential as prepare_auth writes it: `<scheme>=K` for the
    -- probe key, with no scheme prefix and nothing else in the bag.
    local function is_cookie_pair(value)
      return "string" == type(value) and nil ~= value:match("^[^=;]+=K$")
    end

    -- Fake client so the exact options.auth / credential shape is controlled.
    local function auth_ctx(options, spec)
      local ctx = base_ctx({})
      ctx.config = CONFIG
      -- No options of its own: the accessor reads the client's.
      ctx.options = nil
      ctx.client = {
        options = function(_self)
          return runner.at_path(options)
        end,
      }
      ctx.spec = spec
      return ctx
    end

    local function auth_bags()
      return Spec.new({ headers = {}, query = {} })
    end

    -- A cookie credential rides the header bag, because a cookie IS a header.
    local function auth_bag(spec, where)
      if "query" == where then return spec.query end
      return spec.headers
    end

    -- The options of a credential for the first scheme, and those given.
    local function credential_opts(value, second, over)
      local opts = runner.credential(value, second)
      for k, v in pairs(over or {}) do
        opts[k] = v
      end
      return opts
    end

    -- The first scheme decides what goes out: a key or a token as it is, HTTP
    -- Basic the user and password joined and base64-encoded (RFC 7617).
    local first = (type(CONFIG.schemes) == "table" and CONFIG.schemes[1]) or {}
    local BASIC = "basic" == first.kind
    -- A first scheme that takes a credential option and does not sign places it.
    local STATIC = first.kind ~= nil and "hmac" ~= first.kind
      and type(first.needs) == "table" and #first.needs > 0
    local function sent(key, pass)
      if BASIC then return base64(key .. ":" .. (pass or "")) end
      return key
    end

    -- Run prepare_auth with both containers present and see which one the
    -- generated utility writes to, and under what name. nil means this SDK
    -- places no credential at all - a public API - which is a legitimate
    -- shape, and the tests below assert exactly that instead. `pair` is the
    -- `<scheme>=` lead-in of a COOKIE credential, which rides the header bag
    -- under the key "cookie" instead of taking a header of its own.
    local function auth_probe(options)
      local ctx = auth_ctx(options, auth_bags())
      ctx.utility.prepare_auth(ctx)
      for _, where in ipairs({ "headers", "query" }) do
        for name, value in pairs(auth_bag(ctx.spec, where)) do
          local pair = ""
          if "headers" == where and "cookie" == name and is_cookie_pair(value) then
            pair = value:sub(1, -2)
          end
          return { where = where, name = name, value = value, pair = pair }
        end
      end
      return nil
    end

    local function auth_credential()
      return auth_probe(credential_opts("K", nil, { auth = { prefix = "Bearer" } }))
    end

    -- Every credential this SDK could place: each slot its scheme binds set, so
    -- something lands unless the API is public.
    local function auth_any_credential()
      return auth_probe(credential_opts("K", "S", { auth = { prefix = "Bearer" } }))
    end

    local function auth_placed(options, seed)
      local cred = auth_credential()
      local spec = auth_bags()
      if nil ~= cred and nil ~= seed then
        -- Seed what prepare_auth would have written: cred.pair is the
        -- "<scheme>=" lead-in for a cookie and "" for a header or query.
        auth_bag(spec, cred.where)[cred.name] = cred.pair .. seed
      end
      local ctx = auth_ctx(options, spec)
      ctx.utility.prepare_auth(ctx)
      if nil == cred then return nil end
      return auth_bag(ctx.spec, cred.where)[cred.name]
    end

    it("guards a missing spec", function()
      local ctx = auth_ctx(credential_opts("K", nil, { auth = { prefix = "" } }), nil)
      local _, err = ctx.utility.prepare_auth(ctx)
      assert.are.equal("auth_no_spec", err.code)
    end)

    -- Without this the cases below cannot fail for an SDK whose credential the
    -- probe misses: every one of them takes the public-API path instead.
    it("the probe finds the credential this SDK places", function()
      assert.are.equal(nil == auth_credential(), nil == auth_any_credential())
      assert.is_true(not STATIC or nil ~= auth_credential(),
        "the first scheme is static and does not sign, and the probe finds no credential")
    end)

    it("the credential is placed where this API puts it", function()
      local cred = auth_credential()
      if nil == cred then
        -- A public API places nothing, and that is the whole assertion.
        assert.is_nil(auth_placed(credential_opts("K", nil, { auth = { prefix = "Bearer" } })))
        return
      end
      assert.is_true("headers" == cred.where or "query" == cred.where)
      if "" ~= cred.pair then
        -- A cookie credential is a `<scheme>=<key>` pair, and the scheme name
        -- leaves no room for the option's prefix.
        assert.is_true(is_cookie_pair(cred.value), tostring(cred.value))
        return
      end
      -- A header credential is prefix-joined; a query credential is the raw
      -- key, because a query parameter has nowhere to put a scheme name.
      local want = "Bearer " .. sent("K")
      if "query" == cred.where then want = "K" end
      assert.are.equal(want, cred.value)
    end)

    it("a raw credential (empty prefix) goes in as-is", function()
      local placed = auth_credential()
      local want = nil
      if nil ~= placed then want = placed.pair .. sent("K") end
      assert.are.equal(want, auth_placed(credential_opts("K", nil, { auth = { prefix = "" } })))
    end)

    -- Where no credential is placed, what holds the scheme's name is the
    -- caller's and goes out.
    local function assert_none_placed(options)
      local cred = auth_credential()
      assert.are.equal(nil ~= cred and cred.pair .. "stale" or nil, auth_placed(options, "stale"))
    end

    it("an empty credential places none", function()
      assert_none_placed(credential_opts("", nil, { auth = { prefix = "Bearer" } }))
    end)

    it("auth switched off places no credential", function()
      assert_none_placed(credential_opts("K", nil, { auth = { active = false } }))
    end)

    it("a missing credential option places no credential", function()
      assert_none_placed({ auth = { prefix = "Bearer" } })
    end)

    -- A header's name has no case, the header that holds the cookies included; a
    -- cookie's and a query parameter's name has one. A query argument gives way.
    it("a credential replaces the caller's under its name, and what a call passes stays", function()
      local cred = auth_credential()
      if nil == cred then return end
      local kind = "" ~= cred.pair and "cookie" or ("query" == cred.where and "query" or "header")
      local name = "cookie" == kind and cred.pair:sub(1, -2) or cred.name
      local upper = ascii.upper(name) == name and ascii.lower(name) or ascii.upper(name)
      local seeded = ({
        header = { ["x-other"] = "1", [upper] = "stale" },
        cookie = { Cookie = "other=1; " .. upper .. "=2; " .. name .. "=stale" },
        query = { other = "1", [upper] = "2", [name] = "stale" },
      })[kind]
      local wanted = ({
        header = { ["x-other"] = "1", [name] = sent("K") },
        cookie = { cookie = "other=1; " .. upper .. "=2; " .. name .. "=K" },
        query = { other = "1", [upper] = "2", [name] = "K" },
      })[kind]
      local passed = kind == "query" and wanted or seeded
      for _, case in ipairs({ { "the caller's", {}, wanted }, { "the call's own", { own = "stale" }, passed } }) do
        local bag = {}
        for key, val in pairs(seeded) do bag[key] = val end
        local ctx = auth_ctx(credential_opts("K", nil, { auth = { prefix = "" } }), Spec.new({ [cred.where] = bag }))
        ctx.point = { args = { [kind] = { { name = "own", orig = name } } } }
        ctx.reqmatch = case[2]
        ctx.utility.prepare_auth(ctx)
        assert.are.same(case[3], auth_bag(ctx.spec, cred.where), case[1])
      end
    end)

    -- HTTP Basic joins the user with a password, which may be empty (RFC 7617):
    -- Lob documents its key as the user with a blank password.
    it("HTTP Basic sends the user with a blank password", function()
      if not BASIC then return end
      local basic = { prefix = "Basic" }
      assert.are.equal("Basic " .. base64("K:S"), auth_placed(credential_opts("K", "S", { auth = basic })))
      assert.are.equal("Basic " .. base64("K:"), auth_placed(credential_opts("K", nil, { auth = basic })))
      assert.are.equal("Basic " .. base64("K:"), auth_placed(credential_opts("K", "", { auth = basic })))
      assert.are.equal("stale", auth_placed(credential_opts("", "S", { auth = basic }), "stale"))
    end)
  end)


  describe("result helpers", function()

    it("result_headers with non-table headers yields an empty map", function()
      local ctx = base_ctx({})
      ctx.response = Response.new({ headers = "x" })
      ctx.result = Result.new({})
      ctx.utility.result_headers(ctx)
      assert.are.same({}, ctx.result.headers)
    end)

    it("result_body skips parsing when the body is null", function()
      local ctx = base_ctx({})
      ctx.response = Response.new({ body = json.null, json = function() return { a = 1 } end })
      ctx.result = Result.new({})
      ctx.utility.result_body(ctx)
      assert.is_nil(ctx.result.body)
    end)

    it("result_body reads a file point's JSON error past a byte-order mark", function()
      local chunks = { '\239\187\191{"id":"e1"}' }
      local ctx = base_ctx({})
      ctx.point = { response = { kind = "raw", binary = true } }
      ctx.response = Response.new({ status = 422, stream = function() return table.remove(chunks) end })
      ctx.result = Result.new({ status = 422 })
      ctx.utility.result_body(ctx)
      assert.are.equal("e1", ctx.result.body.id)
    end)
  end)


  -- A transport may answer with its json alone, as the README's does.
  describe("an answer and its body", function()
    local sdk = require("project-name-_sdk")
    local record = { id = "mock01" }
    local function item() return { id = "mock01" } end
    local function no_json() error("no valid JSON value at line 1, column 1", 0) end
    local function cut() error("cut off", 0) end

    -- An answer, its json, what an operation and a raw request make of it, and
    -- the calls of json in two of each, without the cache and with it. A table
    -- holds no nil, so json.null is the body that is none.
    local ANSWERS = {
      { "names no body", {}, item, { true, record }, { true, record }, 4, 2 },
      { "has a null body", { body = json.null }, item, { true }, { true }, 0, 0 },
      { "is a 204", { status = 204 }, item, { true }, { true }, 0, 0 },
      { "has no length", { headers = { ["Content-Length"] = "0" } }, item, { true }, { true }, 0, 0 },
      { "has a json that fails", {}, no_json, { false, nil, "response_json_invalid" },
        { false, nil, "response_json_invalid" }, 4, 4 },
      { "is cut off", {}, cut, { false, nil, "response_body_read" },
        { false, nil, "response_body_read" }, 4, 4 },
      { "is an HTTP failure", { status = 500 }, no_json, { false, nil, "request_status" },
        { false, nil, "request_status" }, 4, 4 },
      { "is an HTTP failure that is cut off", { status = 500 }, cut, { false, nil, "request_status" },
        { false, nil, "request_status" }, 4, 4 },
      { "is an HTTP failure that names a body", { status = 500, body = "x" }, no_json,
        { false, nil, "request_status" }, { false, nil, "request_status" }, 4, 4 },
    }

    local function operate(client)
      local utility = client:get_utility()
      local ctx = utility.make_context({ opname = "load" }, client._rootctx)
      ctx.spec = Spec.new({ base = "http://h", prefix = "", suffix = "", path = "a",
        method = "GET", headers = {}, step = "s" })
      utility.make_request(ctx)
      utility.make_response(ctx)
      return { ctx.result.ok == true, ctx.result.body, ctx.result.err and ctx.result.err.code }
    end

    local function read(more, body_json, feature)
      local calls = 0
      -- A project may start retry or the cache for every client.
      feature.retry = { active = false }
      feature.cache = feature.cache or { active = false }
      local client = sdk.new(runner.at_path({ base = "http://h", auth = { active = false },
        feature = feature, system = { fetch = function()
        local res = { status = 200, statusText = "OK", headers = {}, json = function()
          calls = calls + 1
          return body_json()
        end }
        for k, v in pairs(more) do res[k] = v end
        return res, nil
      end } }))
      local out = {}
      for i = 1, 2 do
        out[i] = operate(client)
        local res = client:direct({ path = "b" })
        assert.are.equal(more.status or 200, res.status)
        out[2 + i] = { res.ok, res.data, res.err and res.err.code }
      end
      return out, calls
    end

    for _, case in ipairs(ANSWERS) do
      local name, more, body_json, operation, direct, calls, cached = table.unpack(case)

      it("that " .. name .. " is read by its json unless it says it has none", function()
        local out, count = read(more, body_json, {})
        assert.are.same({ operation, operation, direct, direct }, out)
        assert.are.equal(calls, count)
      end)

      if CONFIG.feature.cache ~= nil then
        it("that " .. name .. " reads the same through the cache", function()
          local out, count = read(more, body_json, { cache = { active = true, ttl = 10000 } })
          assert.are.same({ operation, operation, direct, direct }, out)
          assert.are.equal(cached, count)
        end)
      end
    end
  end)


  describe("a transform that is one path", function()
    local sdk = require("project-name-_sdk")
    -- Spaced, so that no copy of the body is this text again.
    local TEXT = '{ "items": { "id": "item0", "b": [1, { "x": true }], "a": 2.5 } }'
    local ONE_PATH = { req = "`reqdata`", res = "`body.items`" }
    local SINGLE = { load = "GET", create = "POST", update = "PUT", patch = "PATCH", remove = "DELETE" }

    local function record()
      return json.decode(TEXT).items
    end

    local function change(data)
      data.id, data.b[2].x = "changed", "changed"
    end

    -- A client whose every operation takes the test's transform and answer. Its
    -- hooks are the test's alone, so that no feature of the project takes a part.
    local function driven(transform, options)
      local out = { sent = {}, hooks = {} }
      local given = {
        base = "http://h",
        auth = { active = false },
        feature = { retry = { active = false }, cache = { active = false } },
        system = { fetch = function(_, fetchdef)
          table.insert(out.sent, fetchdef.body or "")
          return { status = 200, statusText = "OK", headers = {}, body = TEXT,
            json = function() return json.decode(TEXT) end }, nil
        end },
      }
      for key, val in pairs(options or {}) do
        given[key] = val or nil
      end
      out.client = sdk.new(runner.at_path(given))
      out.client:get_root_ctx().utility.feature_hook = function(ctx, name)
        if name == "PrePoint" then
          out.ctx = ctx
          ctx.out["point"] = { method = SINGLE[ctx.op.name], parts = { "a" }, params = {}, args = {},
            transform = transform }
        end
        if out.hooks[name] ~= nil then
          out.hooks[name](ctx)
        end
      end
      return out
    end

    -- Runs the code with another function in a module's place.
    local function replaced(mod, name, stand_in, run)
      local real = mod[name]
      mod[name] = stand_in(real)
      local ok, err = pcall(run)
      mod[name] = real
      if not ok then error(err, 0) end
    end

    -- What a module's function was called with while the code ran.
    local function called(mod, name, run)
      local calls = {}
      replaced(mod, name, function(real)
        return function(...)
          table.insert(calls, (...) or "")
          return real(...)
        end
      end, run)
      return calls
    end

    for _, op in ipairs({ "load", "create", "update", "patch", "remove" }) do
      it("a " .. op .. " holds the value itself and hands out copies", function()
        local run = driven(ONE_PATH)
        local ent = an_entity(run.client, op)
        if ent == nil then return pending("this SDK has no entity with a " .. op) end
        local shaped = called(vs, "transform", function()
          local _, err = ent[op](ent, {})
          assert.is_nil(err)
        end)
        assert.are.same(record(), run.ctx.result.resdata)
        assert.are.equal(run.ctx.result.body.items, ent._data, "the record was copied")
        change(ent:data_get())
        assert.are.same(record(), ent:data_get(), "a change to what data_get gave reached the entity")
        assert.are.equal(0, #shaped)
      end)
    end

    it("a path that leads nowhere gives nothing, and a map is shaped", function()
      for _, case in ipairs({
        { "`body.nope`" }, { "`body.items.b.1.x.y`" }, { "`body.items.id`", "item0" },
        { { id = "`body.items.id`", none = "`body.nope`" }, { id = "item0" } },
      }) do
        local res, want = case[1], case[2]
        local run = driven({ req = "`reqdata`", res = res })
        local ent = an_entity(run.client, "load")
        if ent == nil then return pending("this SDK has no entity with a load") end
        local shaped = called(vs, "transform", function() ent:load() end)
        assert.are.same(want, run.ctx.result.resdata)
        assert.are.equal(type(res) == "table", 0 < #shaped)
      end
    end)

    for _, op in ipairs({ "create", "update", "patch" }) do
      it("the body of a " .. op .. " is a copy, which a hook may write into", function()
        local function made() return { name = "n", list = { { n = 1.5 } } } end
        local run, data = driven(ONE_PATH), made()
        local ent = an_entity(run.client, op)
        if ent == nil then return pending("this SDK has no entity with a " .. op) end
        local shaped = called(vs, "transform", function()
          ent[op](ent, data)
          run.hooks.PreRequest = function(ctx)
            ctx.spec.body.name, ctx.spec.body.list[1].n = "hook", "hook"
          end
          ent[op](ent, data)
        end)
        assert.are.equal(2, #run.sent)
        assert.are.same(made(), json.decode(run.sent[1]))
        assert.are.same({ name = "hook", list = { { n = "hook" } } }, json.decode(run.sent[2]))
        assert.are.same(made(), data, "a hook changed the data of the caller")
        assert.are.equal(0, #shaped)
      end)
    end

    it("an explain record holds data of its own, with clean off too", function()
      for _, active in ipairs({ true, false }) do
        local ctrl = { explain = {} }
        local ent = an_entity(driven(ONE_PATH, { clean = { active = active } }).client, "load")
        if ent == nil then return pending("this SDK has no entity with a load") end
        ent:load(nil, ctrl)
        local held = ctrl.explain.result
        for _, data in ipairs({ held.resdata, held.body.items }) do
          assert.are.same(record(), data)
          change(data)
        end
        assert.are.same(record(), ent:data_get(), "a change to the record reached the entity")
      end
    end)

    local has_socket, http = pcall(require, "socket.http")
    ;(has_socket and it or pending)("an answer is parsed once, from the server, as a miss and as a hit", function()
      local function answered(sent)
        sent.sink(TEXT)
        return 1, 200, { ["content-type"] = "application/json" }
      end
      for _, wrapped in ipairs({ "", "cache", "timeout" }) do
        if wrapped == "" or CONFIG.feature[wrapped] ~= nil then
          local run = driven(ONE_PATH, { system = false, feature = {
            retry = { active = false },
            cache = { active = wrapped ~= "" and CONFIG.feature.cache ~= nil, ttl = 10000 },
            timeout = { active = wrapped == "timeout" },
          } })
          local ent = an_entity(run.client, "load")
          if ent == nil then return pending("this SDK has no entity with a load") end
          for _, read in ipairs({
            function() return run.client:direct({ path = "b" }).data.items end,
            function() ent:load() return ent._data end,
          }) do
            for _ = 1, 3 do
              local data, texts
              replaced(http, "request", function() return answered end, function()
                texts = called(json, "decode", function() data = read() end)
              end)
              assert.are.same({ TEXT }, texts, "under " .. wrapped)
              assert.are.same(record(), data, "a change made to an answer before it is here")
              change(data)
            end
          end
        end
      end
    end)
  end)


  -- A server that answers with an event stream where the model gives JSON: its
  -- text is the record.
  describe("event stream", function()
    local sdk = require("project-name-_sdk")
    local json = require("dkjson")
    local EVENTS = "text/event-stream"
    local TEXT = "event: ping\ndata: {\"id\": \"é1\"}\n\ndata: [DONE]\n\n"

    -- A client whose transport answers so, as the built-in one does.
    local function client_of(status, ctype, text, options)
      local data, _, failed = json.decode(text)
      local opts = {
        auth = { active = false },
        base = "http://events.example.test",
        system = {
          fetch = function()
            return {
              status = status,
              statusText = "X",
              headers = { ["content-type"] = ctype },
              json = function() return data end,
              body = text,
              unreadable = failed ~= nil and text ~= "",
            }, nil
          end,
        },
      }
      for key, val in pairs(options or {}) do
        opts[key] = val
      end
      return sdk.new(runner.at_path(opts))
    end

    local function ran(opname, status, ctype, text, options)
      local client = client_of(status, ctype, text, options)
      local utility = client:get_utility()
      local ctx = utility.make_context({ opname = opname, client = client, utility = utility }, client:get_root_ctx())
      ctx.point = { response = { kind = "json", media = "application/json" }, transform = { res = "`body.item`" } }
      ctx.spec = Spec.new({
        base = "http://events.example.test", path = "thing", method = "POST", headers = {}, step = "s",
      })
      for _, step in ipairs({ "make_request", "make_response", "make_result" }) do
        local _, err = utility[step](ctx)
        assert.is_nil(err)
      end
      return ctx
    end

    it("its text is the record, which no response transform reads", function()
      for _, opname in ipairs({ "load", "create", "update", "patch", "remove" }) do
        local result = ran(opname, 200, EVENTS, TEXT).result
        assert.is_nil(result.err)
        assert.is_true(result.ok)
        assert.are.equal(TEXT, result.text)
        assert.are.same({ ["$body"] = TEXT }, result.resdata)
      end
    end)

    it("a json that fails leaves the text only where it failed at the text", function()
      for _, case in ipairs({
        { function() error("no valid JSON value at line 1, column 1", 0) end },
        { function() error("cut off", 0) end, "response_body_read" },
        { function() error(ProjectNameError.new("boom", "boom"), 0) end, "boom" },
      }) do
        local result = ran("load", 200, EVENTS, TEXT, { system = { fetch = function()
          return { status = 200, headers = { ["content-type"] = EVENTS }, json = case[1], body = TEXT }, nil
        end } }).result
        assert.are.equal(case[2], result.err and result.err.code)
        assert.are.same(case[2] == nil and { ["$body"] = TEXT } or nil, result.resdata)
      end
    end)

    it("its type counts in any case, and with parameters", function()
      for _, ctype in ipairs({ EVENTS .. "; charset=utf-8", "TEXT/Event-Stream", EVENTS .. " ;x=y" }) do
        assert.are.same({ ["$body"] = TEXT }, ran("create", 200, ctype, TEXT).result.resdata)
      end
    end)

    it("an empty one is an empty text, and a 204 has none", function()
      assert.are.same({ ["$body"] = "" }, ran("load", 200, EVENTS, "").result.resdata)
      local result = ran("load", 204, EVENTS, "").result
      assert.is_true(result.ok)
      assert.is_nil(result.resdata)
    end)

    -- A server may send plain JSON under this type, which has always given its record.
    it("a body that is one JSON value is its record, not a text", function()
      assert.are.same({ id = "e1" }, ran("load", 200, EVENTS, '{"item": {"id": "e1"}}').result.resdata)
    end)

    it("a list, another type and a failed status keep their errors", function()
      for _, case in ipairs({
        { "list", 200, EVENTS, "response_content_type" },
        { "load", 200, "text/html", "response_content_type" },
        { "load", 200, "text/plain", "response_content_type" },
        { "load", 401, EVENTS, "request_status" },
      }) do
        local result = ran(case[1], case[2], case[3], TEXT).result
        assert.is_false(result.ok)
        assert.are.equal(case[4], result.err.code)
        assert.is_truthy(string.find(result.err.msg, "body: event: ping", 1, true))
      end
    end)

    it("it is held to limit.buffer, and read once from a reader", function()
      local options = { limit = { buffer = 64 } }
      local kept = string.rep("x", 64)
      assert.are.same({ ["$body"] = kept }, ran("load", 200, EVENTS, kept, options).result.resdata)
      assert.are.equal("response_too_large", ran("load", 200, EVENTS, kept .. "x", options).result.err.code)

      local reads, cancelled = 0, 0
      options.system = {
        fetch = function()
          return {
            status = 200, statusText = "OK", headers = { ["content-type"] = EVENTS },
            stream = function()
              reads = reads + 1
              return reads <= 100 and string.rep("x", 40) or nil
            end,
            cancel = function() cancelled = cancelled + 1 end,
          }, nil
        end,
      }
      assert.are.equal("response_too_large", ran("load", 200, EVENTS, "", options).result.err.code)
      assert.are.same({ 2, 1 }, { reads, cancelled })
    end)

    it("a cleaned copy masks a secret in it, and calls it no file", function()
      local secret = "PIPELINE-STREAM-a1b2c3d4e5f6"
      local ctx = ran("load", 200, EVENTS, "data: " .. secret .. "\n\n",
        { clean = { values = { secret }, mask = "[redacted]" } })
      assert.are.same({ ["$body"] = "data: [redacted]\n\n" }, ctx.utility.clean(ctx, ctx.result.body))
    end)

    it("direct answers its text as the data", function()
      local function direct(status, ctype, text)
        return client_of(status, ctype, text):direct({ method = "POST", path = "thing", body = { stream = true } })
      end
      for _, text in ipairs({ TEXT, "" }) do
        local res = direct(200, EVENTS .. "; charset=utf-8", text)
        assert.is_true(res.ok)
        assert.is_nil(res.err)
        assert.are.equal(text, res.data)
        assert.are.equal(text, res.text)
      end
      assert.are.same({ id = "e1" }, direct(200, EVENTS, '{"id": "e1"}').data)
      for _, case in ipairs({
        { 200, "text/html", "response_content_type" },
        { 401, EVENTS, "request_status" },
      }) do
        local res = direct(case[1], case[2], TEXT)
        assert.is_false(res.ok)
        assert.are.equal(case[3], res.err.code)
      end
    end)
  end)
end)
