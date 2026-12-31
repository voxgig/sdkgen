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
local cleanmod = require("utility.clean")
local base64 = cleanmod.base64

local CONFIG = require("config_shared")()
local ascii = require("utility.ascii")
local helpers = require("core.helpers")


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
  local accessors = runner.accessors(client)
  local names = {}
  for name in pairs(accessors) do
    table.insert(names, name)
  end
  table.sort(names, ascii.less)
  for _, name in ipairs(names) do
    local ent = client[accessors[name]](client)
    if type(ent[op or "make"]) == "function" then
      return ent
    end
  end
  return nil
end


-- The first of forty maps that each hold them all. Read once for each way to
-- them, these would take days.
local function linked()
  local maps = {}
  for at = 1, 40 do maps[at] = { id = at } end
  for _, one in ipairs(maps) do one.near = { table.unpack(maps) } end
  return maps[1]
end


-- What has no text, with where in it that is and what the error calls it.
local function without_text()
  local ring, listed, closed = { n = 1 }, { 1 }, assert(io.open(string.sub(debug.getinfo(1, "S").source, 2)))
  ring.self, listed[2] = ring, listed
  closed:close()
  local thread, source = coroutine.create(print), require("utility.binary").binary.bytes("hi")
  return {
    { print, "", "function" }, { thread, "", "thread" }, { io.stdout, "", "FILE*" }, { closed, "", "FILE*" },
    { debug.upvalueid(an_entity, 1), "", "userdata" }, { ring, ".self", "a circular reference" },
    { listed, ".1", "a circular reference" }, { { 1, print }, ".1", "function" }, { { a = thread }, ".a", "thread" },
    { { ring }, ".0.self", "a circular reference" }, { { a = { { b = io.stdout } } }, ".a.0.b", "FILE*" },
    { { "x", y = 1 }, "", "a table of names and numbers" }, { { a = { [{}] = 1 } }, ".a", "a name of type table" },
    { source, "", "BinarySource" }, { { { k = source } }, ".0.k", "BinarySource" },
  }
end


---@param at string
---@param kind string
---@return string
local function no_text(at, kind)
  return 'request_param_encode: the value of "' .. at .. '" has no text (' .. kind .. ")"
end


-- An error's code and what it says of a value, else what the call answered.
local function refusal(err)
  return err == nil and "sent" or (string.gsub(err.code .. ": " .. err.msg, ": .-(the value of)", ": %1", 1))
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

    -- One holds what it loaded, which would choose the record a later write goes to.
    it("each call of an accessor gives an entity of its own", function()
      local client = sdk.test(nil, nil)
      local ent = an_entity(client)
      if ent == nil then return pending("this SDK has no entity") end
      ent:match_set({ id = "a" })
      local other = an_entity(client)
      assert.are.equal(ent:get_name(), other:get_name())
      assert.is_false(rawequal(ent, other))
      assert.are.same({}, other:match_get())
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
        assert.are.same({}, sent_headers(method, json.null))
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
        system = { fetch = function(url, fetchdef)
          table.insert(out.sent, fetchdef.body or "")
          out.asked = { url = url, fetchdef = fetchdef }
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

    for _, op in ipairs({ "load", "create", "update", "patch", "remove" }) do
      it("a " .. op .. " of maps that hold each other comes back at once", function()
        for _, hooked in ipairs({ false, true }) do
          local run = driven(ONE_PATH)
          local ent = an_entity(run.client, op)
          if ent == nil then return pending("this SDK has no entity with a " .. op) end
          run.hooks.PreRequest = hooked and function(ctx) ctx.spec.body = linked() end or nil
          local began = os.clock()
          local _, err = ent[op](ent, hooked and {} or linked())
          assert.is_true(os.clock() - began < 5)
          local said = 'request_body_encode: the value of "near.0" has no JSON form (a circular reference)'
          if not hooked and (op == "load" or op == "remove") then
            said = no_text("near.0", "a circular reference")
          end
          assert.are.same({ 0, said }, { #run.sent, refusal(err) })
        end
      end)
    end

    for _, case in ipairs({
      { "record", "create", "PreSpec", function(ctx, val) ctx.reqdata = val end, '{"v":"a b","w":[1,true]}' },
      { "match", "load", "PreSpec", function(ctx, val) ctx.reqmatch = val end, "?v=a%20b&w=1&w=true" },
      { "query", "load", "PreRequest", function(ctx, val) ctx.spec.query = val end, "?v=a%20b&w=1&w=true" },
      { "path parameters", "load", "PreRequest", function(ctx, val)
        ctx.spec.params, ctx.spec.path = val, ctx.spec.path .. "/{v}/{w}"
      end, "/a%20b/1,true" },
      { "headers", "load", "PreSpec", function(ctx, val) ctx.ctrl.headers = val end, " a b 1,true" },
      -- The SDK's own transport writes the text of these.
      { "headers of the request", "load", "PreRequest", function(ctx, val) ctx.spec.headers = val end, "" },
    }) do
      local place, op, stage, put, sent = table.unpack(case)
      it("what a hook sets as the " .. place .. " is read as what a call passes", function()
        local run = driven(ONE_PATH)
        local ent = an_entity(run.client, op)
        if ent == nil then return pending("this SDK has no entity with a " .. op) end
        local held = { v = setmetatable({}, { __tojson = function() return '"a b"' end }), w = { 1, true } }
        run.hooks[stage] = function(ctx) put(ctx, held) end
        local _, err = ent[op](ent, {})
        assert.is_nil(err)
        local def = run.asked.fetchdef
        local went = string.format("%s %s %s %s", run.asked.url, def.body or "", def.headers.v or "", def.headers.w or "")
        assert.is_truthy(string.find(went, sent, 1, true), went)

        held = { v = linked(), w = 1 }
        local began = os.clock()
        _, err = ent[op](ent, {}, { explain = { on = true } })
        assert.is_true(os.clock() - began < 5)
        assert.are.equal(op ~= "create" and no_text("v.near.0", "a circular reference") or
          'request_body_encode: the value of "v.near.0" has no JSON form (a circular reference)', refusal(err))
      end)
    end

    for _, op in ipairs({ "load", "create", "update", "patch", "remove" }) do
      it("a " .. op .. " refuses a value that has no text, under the name the call gives the argument", function()
        local run = driven(ONE_PATH)
        local ent = an_entity(run.client, op)
        if ent == nil then return pending("this SDK has no entity with a " .. op) end
        local function declared(name) return { { name = name, orig = "X-" .. name } } end
        run.hooks.PrePoint = function(ctx)
          ctx.out.point.parts = { "a", "{id}" }
          ctx.out.point.args = { params = { { name = "id", orig = "id" } }, query = declared("filter"),
            header = declared("trace"), cookie = declared("sid") }
        end
        local function said(by, args, ctrl)
          return refusal(select(2, by[op](by, args, ctrl)))
        end
        for _, case in ipairs(without_text()) do
          local val, at, kind = table.unpack(case)
          for _, name in ipairs({ "id", "filter", "trace", "sid" }) do
            local args = { id = "i1" }
            args[name] = val
            -- A source given as an argument is refused earlier, as one in any field that is not binary.
            local text = said(ent, args)
            if kind ~= "BinarySource" or not string.find(text, "^binary_source_refused: ") then
              assert.are.equal(no_text(name .. at, kind), text)
            end
          end
          assert.are.equal(no_text("x-a" .. at, kind), said(ent, { id = "i1" }, { headers = { ["x-a"] = val } }))
          for _, place in ipairs({ "params", "query", "headers" }) do
            run.hooks.PreRequest = function(ctx) ctx.spec[place] = vs.merge({ {}, ctx.spec[place], {} }) ctx.spec[place].v = val end
            assert.are.equal(no_text("v" .. at, kind), said(ent, { id = "i1" }), "what a hook puts in the " .. place)
          end
          run.hooks.PreRequest = nil
          local held = an_entity(run.client, op)
          held:match_set({ id = val })
          assert.are.equal("table", type(held:match_get()))
          assert.are.equal(no_text("id" .. at, kind), said(held, {}), "what the entity's own match holds")
        end
        assert.are.same({}, run.sent)
      end)
    end

    it("test mode refuses it too, and retry does not repeat the call", function()
      for _, op in ipairs({ "load", "remove" }) do
        local waits = {}
        local run = driven(ONE_PATH, { feature = {
          test = { active = true }, cache = { active = CONFIG.feature.cache ~= nil },
          retry = { active = CONFIG.feature.retry ~= nil, sleep = function(ms) waits[#waits + 1] = ms end },
        } })
        local ent = an_entity(run.client, op)
        if ent ~= nil then
          local _, err = ent[op](ent, { q = print })
          assert.are.same({ no_text("q", "function"), 0 }, { refusal(err), #waits })
        end
      end
    end)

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

    local function ring()
      local one = { list = { 1 } }
      one.self = one
      return one
    end

    -- A value a number of levels deep, and how deep one is.
    local function nested(levels)
      local held = "end"
      for _ = 1, levels do held = { ["in"] = held } end
      return held
    end

    local function levels(val)
      local count = 0
      while type(val) == "table" do
        val, count = val["in"], count + 1
      end
      return count
    end

    local function ring_text(at)
      return no_text(at .. ".self", "a circular reference")
    end

    local function ring_form(at)
      return 'request_body_encode: the value of "' .. at .. '" has no JSON form (a circular reference)'
    end

    -- What a client says of an option it refuses.
    local function refused_option(make)
      local ok, err = pcall(make)
      return not ok and err.code .. ": " .. err.msg or nil
    end

    local function circular(path)
      return "options_invalid: " .. CONFIG.main.name .. ": the " .. path .. ".self option is a circular reference"
    end

    local function seeded(seed)
      return refused_option(function() return sdk.test({ entity = { thing = { a = seed } } }) end)
    end

    it("a value that holds itself: an entity keeps it", function()
      local client = sdk.test()
      local ent = an_entity(client)
      if ent == nil then return pending("this SDK has no entity") end
      local given = ring()
      for _, name in ipairs({ "data", "match" }) do
        ent[name .. "_set"](ent, given)
        local handed = ent[name .. "_get"](ent)
        given.late, handed.mine = true, true
        local again = ent[name .. "_get"](ent)
        given.late = nil
        assert.is_true(handed.self == handed and again.self == again, "the " .. name .. " lost its shape")
        assert.is_true(again.late == nil and again.mine == nil, "the " .. name .. " is not a copy of its own")
      end
      for name, accessor in pairs(runner.accessors(client)) do
        local held = client[accessor](client, given):match_get()
        assert.is_true(held.self == held, name .. ": the match of its accessor lost its shape")
      end
    end)

    for _, op in ipairs({ "load", "create", "update", "patch", "remove" }) do
      -- A client whose calls each take an id in their path, and an entity for them.
      local function by_id()
        local run = driven(ONE_PATH)
        run.hooks.PrePoint = function(ctx)
          ctx.out.point.parts = { "a", "{id}" }
          ctx.out.point.args = { params = { { name = "id", orig = "id" } } }
        end
        return run, an_entity(run.client, op)
      end

      it("a value that holds itself: a " .. op .. " that would send it is refused by name", function()
        local run, any = by_id()
        if any == nil then return pending("this SDK has no entity with a " .. op) end
        local more = (op == "load" or op == "remove") and ring_text("more") or ring_form("more.self")
        for _, case in ipairs({
          { "the call", more, { id = "i1", more = ring() } },
          { "the path", ring_text("id"), { id = ring() } },
          { "ctrl", ring_text("x-a"), { id = "i1" }, { headers = { ["x-a"] = ring() } } },
          { "the entity's data", ring_text("id"), {}, {}, "data_set" },
          { "the entity's match", ring_text("id"), {}, {}, "match_set" },
        }) do
          local name, want, args, ctrl, set = table.unpack(case)
          local ent = an_entity(run.client, op)
          if set ~= nil then ent[set](ent, { id = ring() }) end
          assert.are.equal(want, refusal(select(2, ent[op](ent, args, ctrl))), name)
        end
        assert.are.same({}, run.sent)
      end)

      it("a value that holds itself: a " .. op .. " that does not send it succeeds", function()
        local run, ent = by_id()
        if ent == nil then return pending("this SDK has no entity with a " .. op) end
        ent:data_set(ring())
        ent:match_set(ring())
        assert.are.equal("sent", refusal(select(2, ent[op](ent, { id = "i1" }))))
        assert.are.equal(1, #run.sent)
      end)

      it("a value that holds itself: what is written of a " .. op .. " ends", function()
        local run, ent = by_id()
        if ent == nil then return pending("this SDK has no entity with a " .. op) end
        local explain = { mine = ring(), all = linked() }
        local _, err = ent[op](ent, { id = "i1", more = linked() }, { explain = explain })
        ent:data_set(ring())
        for name, written in pairs({ err = err, explain = explain, ctx = run.ctx, entity = ent }) do
          assert.is_truthy(string.find(json.encode(written), "circular", 1, true), name)
        end
        assert.is_truthy(string.find(tostring(ent), "[circular]", 1, true), "the entity's text")
      end)
    end

    it("a value that holds itself: a raw request that would send it is refused by name", function()
      local run = driven(ONE_PATH)
      for _, case in ipairs({
        { ring_form("self"), { method = "POST", body = ring() } },
        { ring_text("q"), { query = { q = ring() } } },
        { ring_text("v"), { path = "x/{v}", params = { v = ring() } } },
        { ring_text("h"), { headers = { h = ring() } } },
        { ring_text("h"), { ctrl = { headers = { h = ring() } } } },
      }) do
        local want, args = table.unpack(case)
        args.path = args.path or "x"
        assert.are.equal(want, refusal(run.client:direct(args).err), "direct")
        assert.are.equal(want, refusal(select(2, run.client:prepare(args))), "prepare")
      end
      assert.are.equal(ring_form("variables.v.self"),
        refusal(run.client:graphql("query($v: V) { a(v: $v) }", { v = ring() }).err))
      assert.are.same({}, run.sent)
    end)

    it("a value that holds itself: an option is refused by name", function()
      local feature = optionmod.OPTION.feature.path
      local cases = {
        { feature .. ".mine.held", feature, { mine = { held = ring() } } },
        { feature .. ".0.held", feature, { { name = "mine", held = ring() } } },
      }
      for _, entry in pairs(optionmod.OPTION) do
        cases[#cases + 1] = { entry.path, entry.path, ring() }
      end
      for _, case in ipairs(cases) do
        local options = {}
        runner.place(options, case[2], case[3])
        assert.are.equal(circular(case[1]), refused_option(function() return sdk.new(options) end))
      end
    end)

    it("a value that holds itself: a seed is refused by name", function()
      assert.are.equal(circular(optionmod.feature_path("test", "entity") .. ".thing.a"), seeded(ring()))
    end)

    it("200 levels work everywhere", function()
      local given = { id = "i1", deep = nested(200) }
      assert.is_nil(seeded(given))
      local run = driven(ONE_PATH)
      for name, accessor in pairs(runner.accessors(run.client)) do
        local ent = run.client[accessor](run.client, given)
        local made = ent:match_get()
        ent:match_set(given)
        ent:data_set(given)
        assert.are.same({ 200, 200, 200 },
          { levels(made.deep), levels(ent:match_get().deep), levels(ent:data_get().deep) }, name)
      end
      local ent = an_entity(run.client, "create")
      if ent ~= nil then
        assert.are.equal("sent", refusal(select(2, ent:create(given))))
        assert.are.equal(200, select(2, string.gsub(run.sent[1], '{"in":', "")))
      end
    end)
  end)


  -- What a program passes in Lua's own types goes out as the values JSON has.
  describe("what a call passes", function()
    local sdk = require("project-name-_sdk")
    local binary = require("utility.binary").binary
    local media = require("utility.media")
    local plainmod = require("utility.plain")
    local DAY = "2026-01-02T03:04:05+09:00"

    local function labelled(text, held)
      return setmetatable(held or {}, { __tostring = function() return text end })
    end

    local function day()
      return labelled(DAY, { year = 2026 })
    end

    -- A date as LuaDate has it.
    local function luadate(fraction)
      return setmetatable({ daynum = 739252 }, {
        __index = { fmt = function(_, form)
          return form == "%Y-%m-%dT%H:%M:%\f" and "2026-01-02T03:04:05" .. fraction or form
        end },
        __tostring = function() return "Fri Jan  2 03:04:05 2026" end,
      })
    end

    -- An object whose names `pairs` alone gives, each time or `once`.
    local function giving(entries, once)
      local left = { table.unpack(entries) }
      return setmetatable({}, { __pairs = function()
        left = once and left or { table.unpack(entries) }
        return function() return table.unpack(table.remove(left, 1) or {}) end
      end })
    end

    local Home = { street = function() end }
    Home.__index = Home

    local function home(held)
      return setmetatable(held, Home)
    end

    local function locked(held, text)
      return setmetatable(held, { __metatable = "locked", __tostring = text and function() return text end })
    end

    local function array(...)
      return setmetatable({ ... }, { __jsontype = "array" })
    end

    local function thread()
      return coroutine.create(function() end)
    end

    local function shown(val)
      return type(val) == "table" and vs.jsonify(val, { indent = 0 }) or tostring(val)
    end

    local function coded(err)
      return err.code .. ": " .. string.gsub(err.msg, "^ProjectNameSDK: ", "")
    end

    it("a value is read as the one JSON has for it", function()
      local both, texts = {}, {}
      for n = 1000, 99000, 1000 do both[n], both[tostring(n)], texts[tostring(n)] = "number", "text", "text" end
      for _, case in ipairs({
        { day(), DAY }, { luadate(".250000"), "2026-01-02T03:04:05.25" }, { luadate(".000000"), "2026-01-02T03:04:05" },
        { labelled("5 EUR"), "5 EUR" }, { labelled("{}"), {} }, { labelled("table: 0x5581e0a4b2c0"), {} },
        { labelled("a class's text", { at = day() }), { at = DAY } }, { home({ since = { day() } }), { since = { DAY } } },
        { setmetatable({ n = 7 }, { __tojson = function(self) return '{"shown":[' .. self.n .. "]}" end }), { shown = { 7 } } },
        { giving({ { "a", day() }, { "b", 1 }, { "b", 2 }, { "b", 3 } }), { a = DAY, b = { 1, 2, 3 } } },
        { locked({ at = day() }, "a text"), { at = DAY } }, { locked({}, "a text"), "a text" }, { both, texts },
        { { [2] = "x", [0] = day(), [1.5] = 1, [true] = 1 }, { ["0"] = DAY, ["2"] = "x", ["1.5"] = 1, ["true"] = 1 } },
        { table.pack("a", nil, day()), { "a", json.null, DAY } }, { { n = 2 }, { n = 2 } },
      }) do
        assert.are.same({ deep = { case[2] } }, plainmod.plain({ deep = { case[1] } }))
      end
    end)

    it("a value that needs no change is the same one, and so is each beside one that changes", function()
      local given = { n = 1, none = json.null, list = { { a = 1 } }, call = print, thread = thread(), file = io.stdout,
        source = binary.bytes("hi"), home = home({ a = 1 }) }
      assert.are.equal(given, plainmod.plain(given))
      local days = { day() }
      local mixed = { at = day(), days = days }
      for name, val in pairs(given) do mixed[name] = val end
      local out = plainmod.plain(mixed)
      for name, val in pairs(given) do
        assert.is_true(rawequal(val, out[name]), name)
      end
      assert.are.same({ DAY, { DAY } }, { out.at, out.days })
      assert.are.same({ "table", days, "table" }, { type(mixed.at), mixed.days, type(days[1]) }, "the caller's own changed")
    end)

    it("an operation reads its match and its data so", function()
      for _, held in ipairs({ function(held) return held end, home }) do
        local ctx = Context.new({ opname = "update", reqdata = held({ due = day(), none = json.null }),
          reqmatch = held({ id = table.pack("a"), none = json.null }) }, nil)
        assert.are.same({ { due = DAY, none = json.null }, { id = { "a" } } }, { ctx.reqdata, ctx.reqmatch })
      end
      assert.are.same({ year = 2026 }, Context.new({ opname = "create", reqdata = day() }, nil).reqdata)
    end)

    -- What a request goes out with as its body, or the code and the text of its error.
    local function body_of(ctx)
      local fetchdef, err = ctx.utility.make_fetch_def(ctx)
      return err ~= nil and coded(err) or fetchdef.body
    end

    local function sent(body)
      local ctx = base_ctx({})
      ctx.spec = Spec.new({ base = "http://h", path = "a", method = "POST", body = body, headers = {} })
      return body_of(ctx)
    end

    -- The same for the record of an operation.
    local function recorded(data, kind, req, style)
      local ctx = base_ctx({ opname = "create",
        op = Operation.new({ name = "create", entity = "x", input = "data" }) })
      ctx.point = { method = "POST", parts = { "x" }, params = {}, args = {},
        body = { kind = kind or "json", field = {},
          fields = { { name = "file", binary = true, style = style }, { name = "q", style = style } } },
        transform = { req = req or "`reqdata`", res = "`body`" } }
      ctx.reqdata = plainmod.record(data)
      ctx.spec = Spec.new({ base = "http://h", path = "x", method = "POST", headers = {} })
      local body, err = ctx.utility.prepare_body(ctx)
      ctx.spec.body = body
      return err ~= nil and coded(err) or body_of(ctx)
    end

    it("a GraphQL argument is its text, and an input object is not", function()
      local ctx = base_ctx({ op = Operation.new({ name = "update", entity = "x", input = "data" }) })
      ctx.point = { args = { params = { { name = "id" }, { name = "line" } } }, graphql = { doc = "doc", vars = {
        { name = "noteId", from = "id" }, { name = "line", from = "line", json = true },
        { name = "input", from = "" } } } }
      local own = labelled("a 1", { low = 1 })
      ctx.reqdata = { id = own, line = own, n = own }
      local variables = ctx.utility.graphql_body(ctx).variables
      assert.are.equal("a 1", variables.noteId)
      assert.is_true(rawequal(own, variables.line) and rawequal(own, variables.input.n))
    end)

    it("a GraphQL variable is the call's, else the entity's own, and else it is left out", function()
      local ctx = base_ctx({ op = Operation.new({ name = "update", entity = "x", input = "data" }) })
      ctx.point = { args = { params = { { name = "id" }, { name = "after" } } }, graphql = { doc = "doc", vars = {
        { name = "id", from = "id" }, { name = "after", from = "after" }, { name = "input", from = "" } } } }
      ctx.reqdata, ctx.data = { title = "T" }, { id = "i1", title = "S" }
      assert.are.same({ id = "i1", input = { title = "T" } }, ctx.utility.graphql_body(ctx).variables)
    end)

    it("a body is written as JSON, and a text goes out as it is", function()
      for _, case in ipairs({
        { { at = day(), none = json.null, on = { true, 2.5 } }, '{"at":"' .. DAY .. '","none":null,"on":[true,2.5]}' },
        { home({ a = 1, call = print }), '{"a":1}' }, { {}, "{}" }, { array(), "[]" }, { table.pack(1, nil, 3), "[1,null,3]" },
        { setmetatable({ "a" }, { __jsontype = "object" }), '{"1":"a"}' }, { array(nil, "b"), '[null,"b"]' },
        { day(), '"' .. DAY .. '"' }, { labelled("a=1"), "a=1" }, { 5, "5" }, { 2.5, "2.5" }, { 0, "0" }, { true, "true" },
        { false, "false" }, { "a=1", "a=1" }, { "\255", "\255" }, { "", "" }, { nil, nil }, { json.null, nil },
      }) do
        assert.are.equal(case[2], sent(case[1]))
      end
    end)

    it("a body in pieces goes on unread, and an operation reads one whole", function()
      local left = { "a", "b" }
      local function pieces() return table.remove(left, 1) end
      assert.are.equal(pieces, sent(pieces))
      assert.are.equal(2, #left)
      assert.are.equal("ab", recorded({ ["$body"] = pieces }, "raw"))
      local path = string.sub(debug.getinfo(1, "S").source, 2)
      local file, whole = assert(io.open(path, "rb")), assert(io.open(path, "rb"))
      assert.are.equal(file, sent(file))
      assert.is_true(require("utility.transfer").is_stream_body(file), "a file can be sent once")
      assert.is_true(whole:read("a") == recorded({ ["$body"] = file }, "raw"), "the file did not arrive whole")
      file:close()
      whole:close()
    end)

    it("a body with a value JSON has no form for is refused, and the error names the place", function()
      local around, file, closed = {}, binary.bytes("hi"), io.open(string.sub(debug.getinfo(1, "S").source, 2))
      closed:close()
      around.self = around
      local named = {}
      for at, one in ipairs(linked().near) do named[string.format("m%02d", at)] = one end
      local began = os.clock()
      for said, body in pairs({
        ['the value of "list.1" has no JSON form (function)'] = { list = { 1, print } },
        ['the value of "items.0.v" has no JSON form (thread)'] = { items = { { v = thread() } } },
        ['the value of "logs.0" has no JSON form (FILE*)'] = { logs = { io.stdout } },
        ['the value of "logs.1" has no JSON form (FILE*)'] = { logs = { 1, closed } },
        ['the value of "address" has no JSON form (userdata)'] = { address = debug.upvalueid(coded, 1) },
        ['the value of "self" has no JSON form (a circular reference)'] = around,
        ['the value of "near.0" has no JSON form (a circular reference)'] = linked(),
        ['the value of "m01.near.0" has no JSON form (a circular reference)'] = named,
        ['the value of "list.0" has no JSON form (BinarySource)'] = { list = { file } },
        ["the value has no JSON form (BinarySource)"] = file,
        ['the value of "at" has no JSON form (a table of names and numbers)'] = { at = { "x", y = 1 } },
        ["the value has no JSON form (a name of type table)"] = { [{}] = 1 },
        ["the value has no JSON form"] = setmetatable({ 1 }, { __len = function() error("boom") end }),
      }) do
        assert.are.equal("request_body_encode: request body: " .. said, sent(body))
      end
      local endless = {}
      endless.__pairs = function() return next, { more = setmetatable({}, endless) } end
      assert.is_truthy(string.find(sent({ v = setmetatable({}, endless) }),
        '^request_body_encode: .*"v%.more%.more%..*has no JSON form %(a circular reference%)$'))
      assert.is_nil(require("utility.binary").source_in(linked()))
      assert.is_true(os.clock() - began < 5, "each of many values that hold each other is read once")
    end)

    -- A client whose raw requests a scripted transport answers, and what that was sent.
    local function askable(options)
      local out = {}
      local given = {
        base = "http://direct.test", auth = { active = false },
        feature = { retry = { active = false }, cache = { active = false } },
        system = { fetch = function(url, fetchdef)
          out.url, out.fetchdef = url, fetchdef
          return transport_resp(200, {}), nil
        end },
      }
      for key, val in pairs(options or {}) do
        given[key] = val or nil
      end
      out.client = sdk.new(runner.at_path(given))
      return out
    end

    it("a whole body JSON has no form for goes on, and the transport decides", function()
      local body = thread()
      local refused = "request_body_encode: request body: the value has no JSON form (thread)"
      assert.are.equal(body, recorded({ ["$body"] = body }, "raw"))
      assert.are.equal(refused, "request_body_encode: " .. select(2, media.request_body({ body = { kind = "json" } }, body)))
      local run, args = askable(), { path = "x", method = "PUT", body = body }
      assert.are.equal(body, run.client:prepare(args).body)
      run.client:direct(args)
      assert.are.equal(body, run.fetchdef.body)
      local own = askable({ base = "http://127.0.0.1:1", system = false }).client
      assert.are.equal(refused, coded(own:direct(args).err))
    end)

    it("a record goes out so as it is, and shaped by a transform", function()
      for _, req in ipairs({ "`reqdata`", { home = "`reqdata.home`", list = "`reqdata.list`", shut = "`reqdata.shut`" } }) do
        assert.are.equal('{"home":{"since":"' .. DAY .. '"},"list":[],"shut":{"a":1}}',
          recorded({ home = home({ since = day() }), list = array(), shut = locked({ a = 1 }) }, "json", req))
        assert.are.equal('request_body_encode: request body: the value of "list.0.v" has no JSON form (thread)',
          recorded({ list = { { v = thread() } } }, "json", req))
      end
    end)

    -- Not pending in an SDK that sends no form: its suite runs in German too, and
    -- the count of what passed there takes none.
    local codec = Utility.new().codec or {}
    local form_it = codec.form ~= nil and it or function() end
    form_it("a form field keeps a value's text", function()
      assert.are.equal("at=2026-01-02T03%3A04%3A05%2B09%3A00&cost=5%20EUR&held=%7B%22a%22%3Anull%7D&n=2.5",
        (string.gsub(recorded({ at = day(), cost = labelled("5 EUR"), held = { { a = json.null } }, n = 2.5, none = json.null },
          "form"), "%+", "%%20")))
    end)

    local function no_form(at, kind)
      return 'request_body_encode: request body: the value of "' .. at .. '" has no JSON form (' .. kind .. ")"
    end

    form_it("a form field takes a list or a map as JSON text, and refuses what has no form", function()
      local around = {}
      around.self = around
      for _, name in ipairs({ "v", "file" }) do
        local out = {}
        for at, text in ipairs({ '{"a":["5 EUR"]}', '["a",2]', "b" }) do
          out[at] = name .. "=" .. require("utility.codec.form").form_escape(text)
        end
        assert.are.equal(table.concat(out, "&"), recorded({ [name] = { { a = { labelled("5 EUR") } }, { "a", 2 }, "b" } }, "form"))
        for _, case in ipairs({
          { { 1, thread() }, ".1", "thread" }, { thread(), "", "thread" }, { around, ".self", "a circular reference" },
          { { { around } }, ".0.0.self", "a circular reference" }, { { { "a", print } }, ".0.1", "function" },
        }) do
          assert.are.equal(no_form(name .. case[2], case[3]), recorded({ [name] = case[1] }, "form"))
        end
      end
      assert.are.equal(no_form("v", "function"), recorded({ v = print }, "form"))
      assert.are.equal("binary_source_refused", string.match(recorded({ file = print }, "form"), "^[^:]+"))
    end)

    local multipart_it = codec.multipart ~= nil and it or function() end
    multipart_it("a file of a multipart body is taken or refused as a whole body is", function()
      local function parts(val)
        local sent, out = recorded({ file = val }, "multipart"), {}
        if string.sub(sent, 1, 2) ~= "--" then return sent end
        for part in string.gmatch(sent, "\r\n\r\n(.-)\r\n%-%-") do out[#out + 1] = part end
        return out
      end
      for _, case in ipairs({
        { "hi", "hi" }, { "\255", "\255" }, { binary.bytes("hi"), "hi" }, { 7, "7" }, { 2.5, "2.5" }, { true, "true" },
        { labelled("hi"), "hi" }, { { a = { 1 } }, '{"a":[1]}' }, { { "a", json.null, 2 }, "a", "2" },
      }) do
        assert.are.same({ table.unpack(case, 2) }, parts(case[1]))
      end
      local file = assert(io.open(string.sub(debug.getinfo(1, "S").source, 2)))
      for _, stream in ipairs({ file, function() end, { "a", file } }) do
        assert.are.equal('binary_feature_inactive: The multipart field "file" holds a stream, ' ..
          "which needs the binary feature: pass bytes or a source.", parts(stream))
      end
      file:close()
      for _, case in ipairs({ { thread(), "", "thread" }, { file, "", "FILE*" }, { { "a", thread() }, ".1", "thread" },
        { { of = io.stdout }, ".of", "FILE*" }, { { "x", y = 1 }, "", "a table of names and numbers" } }) do
        assert.are.equal(no_form("file" .. case[2], case[3]), parts(case[1]))
      end
      assert.are.equal(no_form("v", "function"), recorded({ v = print }, "multipart"))
    end)

    it("a null in a record chooses no route and fills none", function()
      local byid = { method = "PUT", parts = { "x", "{id}" }, params = { "id" }, select = { exist = { "id" } } }
      local whole = { method = "PUT", parts = { "x" }, params = {}, select = { exist = {} },
        args = { query = { { name = "page", orig = "page", kind = "query" } } } }
      local ctx = base_ctx({ opname = "update",
        op = Operation.new({ name = "update", entity = "x", input = "data", points = { byid, whole } }) })
      ctx.reqdata = plainmod.record({ id = json.null, page = json.null, name = "n" })
      assert.are.equal(whole, ctx.utility.make_point(ctx))
      assert.are.same({}, ctx.utility.prepare_query(ctx))
      assert.is_nil(helpers.param_value(ctx, byid, "id"))
      ctx.data = { id = labelled("e1") }
      assert.are.equal(byid, ctx.utility.make_point(ctx))
      assert.are.equal("e1", helpers.param_value(ctx, byid, "id"))
    end)

    -- The mock's answer to an operation of an entity.
    local function mocked(ent, op, given)
      local root = ent._client:get_root_ctx()
      given.opname, given.client, given.utility, given.entity = op, ent._client, root.utility, ent
      local ctx = root.utility.make_context(given, root)
      ctx.op = Operation.new({ name = op, entity = ent:get_name(), input = "data" })
      ctx.point = { args = { params = { { name = "id", reqd = true } } } }
      local res, err = root.utility.fetcher(ctx, "", {})
      if err ~= nil then return coded(err) end
      local record = res.json()
      -- The mock answers the key under the API's own name for it as well.
      for field, val in pairs(record or {}) do
        if field ~= "id" and val == record.id then record[field] = nil end
      end
      return record
    end

    it("test mode seeds and keeps its records so", function()
      local first = an_entity(sdk.test({}))
      if first == nil then return pending("this SDK has no entity") end
      local name = first:get_name()
      local seeds = { [name] = { e1 = { at = day(), home = locked({ tags = { labelled("t") }, none = json.null }),
        none = json.null } } }
      local want = { id = "e1", at = DAY, home = { tags = { "t" } } }
      for form, client in pairs({
        test = sdk.test({ entity = seeds }),
        map = sdk.new(runner.at_path({ feature = { test = { active = true, entity = seeds } } })),
        list = sdk.new(runner.at_path({ feature = { { name = "test", active = true, entity = seeds } } })),
      }) do
        local ent = an_entity(client)
        assert.are.same(want, mocked(ent, "load", { reqmatch = { id = "e1" } }), form)
        assert.are.same({ id = "e2", at = DAY },
          mocked(ent, "create", { reqdata = { id = "e2", at = day(), none = json.null } }), form)
        assert.are.same({ id = "e1", home = { tags = { "t" }, v = 1 } }, mocked(ent, "update", {
          reqdata = { id = "e1", at = json.null, home = { v = 1, none = json.null } } }), form)
        assert.are.same({ id = "e1", home = {} }, mocked(ent, "update", {
          reqdata = { id = "e1", home = { v = json.null, tags = json.null } } }), form)
      end
      assert.are.equal("table", type(seeds[name].e1.at), "the caller's own seeds changed")
    end)

    it("test mode knows a record by the text its id has", function()
      local first = an_entity(sdk.test({}))
      if first == nil then return pending("this SDK has no entity") end
      local ent = an_entity(sdk.test({ entity = { [first:get_name()] = {} } }))
      local function id() return labelled("a b", { n = 1 }) end
      assert.are.same({ id = "a b" }, mocked(ent, "create", { reqdata = { id = id() } }))
      assert.are.same({ id = "a b", v = 2 }, mocked(ent, "update", { reqdata = { id = id(), v = 2 } }))
      assert.are.same({ id = "a b", v = 2 }, mocked(ent, "load", { reqmatch = { id = "a b" } }))
      mocked(ent, "remove", { reqmatch = { id = id() } })
      assert.is_nil(mocked(ent, "load", { reqmatch = { id = "a b" } }))
    end)

    it("an entity goes out as its data, alone and inside a record", function()
      local ent = an_entity(sdk.test({}))
      if ent == nil then return pending("this SDK has no entity") end
      ent:data_set(home({ id = "e1", at = day(), password = "own" }))
      local record = { id = "e1", at = DAY, password = "own" }
      assert.are.same({ record, record }, { ent:data_get(), (json.decode(sent(ent))) })
      assert.are.same({ held = record, list = { record } }, (json.decode(recorded({ held = ent, list = { ent } }))))
    end)

    it("an entity takes its match so", function()
      local ent = an_entity(sdk.test({}))
      if ent == nil then return pending("this SDK has no entity") end
      ent:match_set(giving({ { "id", day() } }))
      assert.are.same({ id = DAY }, ent:match_get())
      assert.are.same({ id = DAY }, getmetatable(ent).new(ent._client, giving({ { "id", day() } })):match_get())
    end)

    -- The cookie header of a call that gives one cookie argument.
    local function cookie_of(name, given)
      local ctx = Context.new({ opname = "load" }, base_ctx({}))
      ctx.reqmatch = { [name] = given }
      ctx.point = { args = { cookie = { { name = name, orig = name, kind = "cookie" } } } }
      return ctx.utility.prepare_headers(ctx).cookie
    end

    -- What a direct call sends: its method, its URL and its x-a header, or the code of its error.
    local function asked(args, options)
      local run = askable(options)
      local res = run.client:direct(args)
      if res.err ~= nil then return res.err.code end
      local header = nil
      for name, val in pairs(run.fetchdef.headers) do
        if ascii.lower(name) == "x-a" then header = val end
      end
      return { run.fetchdef.method, run.url, header }
    end

    it("a direct call takes its headers, query and parameters in any form that holds names", function()
      local wanted = asked({ path = "x/{id}", method = "POST", headers = { ["x-a"] = "one" },
        query = { q = { 1, 2 } }, params = { id = 7 } })
      assert.is_true(string.find(table.concat(wanted, " "), "^POST [^ ]+x/7%?q=1&q=2 one$") ~= nil, shown(wanted))
      for form, given in pairs({
        objects = { home({ ["x-a"] = "one" }), home({ q = { 1, 2 } }), home({ id = 7 }) },
        ["own pairs"] = { giving({ { "x-a", "one" } }), giving({ { "q", 1 }, { "q", 2 } }), giving({ { "id", 7 } }) },
        ["lists of pairs"] = { { { "x-a", labelled("one") } }, { { "q", 1 }, { "q", 2 } }, { { "id", "7" } } },
        ["a query as text"] = { { ["x-a"] = "one" }, "q=1&q=2", { id = 7 } },
        ["a query after its mark"] = { { ["x-a"] = "one" }, "?q=1&q=2", { id = 7 } },
      }) do
        local headers, query, params = table.unpack(given)
        local args = { path = labelled("x/{id}"), method = labelled("post"), query = query, params = params }
        args.headers = headers
        assert.are.same(wanted, asked(args), form)
        assert.are.same(wanted, asked(setmetatable({}, { __index = args })), form .. " in an object")
        args.headers, args.ctrl = nil, { headers = headers }
        assert.are.same(wanted, asked(args), form .. " in the control")
        args.headers = { ["x-b"] = "two" }
        assert.are.same(wanted, asked(args), form .. " in the control beside others")
      end
      assert.are.same(wanted, asked({ path = "x/{id}", method = "POST", headers = giving({ { "x-a", "one" } }, true),
        query = giving({ { "q", 1 }, { "q", 2 } }, true), params = giving({ { "id", 7 } }, true) }), "each is read once")
    end)

    it("a direct call reads a null argument as one not given", function()
      local none, null = asked(nil), {}
      for _, name in ipairs({ "path", "method", "headers", "query", "params", "body", "ctrl" }) do
        null[name] = json.null
      end
      assert.are.equal("GET", none[1])
      assert.are.same({ none, none }, { asked(null), asked(json.null) })
    end)

    it("a query's text follows the one in the path, and a list and a map in one keep their names", function()
      for _, case in ipairs({
        { "x?z=0#end", "q=1", "x?z=0&q=1#end" }, { "x?", "q=1", "x?q=1" }, { "x", "", "x" },
        { "x", { v = { { a = 1 }, json.null, day() } }, "x?v=%7B%22a%22%3A1%7D&v=&v=2026-01-02T03%3A04%3A05%2B09%3A00" },
        { "x", { v = { b = json.null, a = 1, f = print }, w = json.null }, "x?a=1&b=" },
      }) do
        local url = asked({ path = case[1], query = case[2] })[2]
        assert.are.equal(case[3], string.sub(url, -#case[3]))
      end
    end)

    it("a null in a list or a map of the query goes out empty, and a null alone is not sent", function()
      local query = { m = { a = 1, b = json.null }, q = { "a", json.null, "b" }, z = json.null }
      assert.are.equal("x?a=1&b=&q=a&q=&q=b", string.match(asked({ path = "x", query = query })[2], "[^/]*$"))
    end)

    -- A double holds 2^53 and the number after it as one.
    it("a number goes out as JavaScript writes it", function()
      for _, case in ipairs({
        { 12345678.9, "12345678.9" }, { 0.0005, "0.0005" }, { 0.00005, "0.00005" }, { 0.000001, "0.000001" },
        { 0.0000005, "5e-7" }, { -0.0000000015, "-1.5e-9" }, { 1767225600.123456, "1767225600.123456" },
        { 0.1 + 0.2, "0.30000000000000004" }, { 2.0, "2" }, { -0.0, "0" }, { 1e20, "100000000000000000000" },
        { 123456789012345683968.0, "123456789012345680000" }, { 1e21, "1e+21" }, { 1.5e300, "1.5e+300" },
        { 9007199254740993, "9007199254740993" }, { 0 / 0, "NaN" }, { math.huge, "Infinity" }, { -math.huge, "-Infinity" },
      }) do
        local given, text = case[1], case[2]
        local sent = string.gsub(text, "+", "%%2B")
        local out = asked({ path = "x/{id}", params = { id = given }, query = { q = { given, 1 } }, headers = { ["x-a"] = given } })
        assert.are.same({ sent .. "?q=" .. sent .. "&q=1", text }, { string.match(out[2], "[^/]*$"), out[3] })
        local ctx = Context.new({ opname = "load", reqmatch = { sid = given } }, base_ctx({}))
        ctx.point = { args = { cookie = { { name = "sid", orig = "sid", kind = "cookie" } } } }
        assert.are.equal("sid=" .. sent, ctx.utility.prepare_headers(ctx)["cookie"])
        assert.are.equal(text, require("utility.binary").item_text(given))
      end
    end)

    it("a number under a credential's name is a secret in the text it goes out in", function()
      local ctx, held = base_ctx({}), {}
      ctx.config = { sets = { { scheme = { { kind = "apikey", auth = { ["in"] = "query", name = "key" } } } } } }
      ctx.spec = { query = { key = 0.00005 } }
      ctx.utility.clean_add = function(_, text) held[#held + 1] = text end
      helpers.register_caller(ctx, {})
      assert.are.same({ "0.00005" }, held)
    end)

    it("a number that is a credential is a secret in each of its texts", function()
      local ctx = { cleancfg = cleanmod.make_clean_config({ keys = { "apikey" } }) }
      cleanmod.clean_add_sensitive(ctx, { apikey = 0.00005 })
      for _, text in ipairs({ vs.stringify(0.00005), "0.00005" }) do
        assert.are.equal("q=[redacted]", cleanmod.clean(ctx, "q=" .. text))
      end
    end)

    it("a list or a map in a path goes out in the simple style, and an empty one fills nothing", function()
      for _, case in ipairs({
        { { "a", "b c" }, "a,b%20c" }, { { r = 1, g = true, n = json.null }, "g,true,r,1" }, { "a,b", "a%2Cb" },
        { table.pack(2.5, nil, { a = 1 }), "2.5,%7B%22a%22%3A1%7D" }, { day(), "2026-01-02T03%3A04%3A05%2B09%3A00" },
        { labelled("a/b", { a = 1 }), "a%2Fb" }, { locked({ a = 1 }, "a/b"), "a%2Fb" }, { {}, nil }, { { json.null }, nil },
        { json.null, nil }, { nil, nil },
      }) do
        local out = asked({ path = "x/{id}", params = { id = case[1] } })
        assert.are.equal(case[2] or "url_param_missing", type(out) == "table" and string.match(out[2], ".*/x/(.*)$") or out)
      end
    end)

    it("a header goes out as text, whatever the call gives", function()
      for _, case in ipairs({
        { 5, "5" }, { 2.5, "2.5" }, { true, "true" }, { { "a", 1, json.null }, "a,1" }, { { b = 2, a = 1 }, "a,1,b,2" },
        { day(), DAY }, { labelled("5 EUR", { a = 1 }), "5 EUR" }, { locked({ a = 1 }, "5 EUR"), "5 EUR" },
        { false, nil }, { json.null, nil },
      }) do
        assert.are.equal(case[2], asked({ path = "x", headers = { ["x-a"] = case[1] } })[3])
      end
      local ctx = Context.new({ opname = "load", ctrl = { headers = { Cookie = { "a=1", "b=2" } } },
        reqmatch = { tags = { "a", "b" }, rate = 1 / 3, sid = { 1 / 3, day() }, prefs = { b = 3, f = print } } }, base_ctx({}))
      ctx.point = { args = { header = { { name = "tags", orig = "X-Tags", kind = "header" },
        { name = "rate", orig = "X-Rate", kind = "header" } }, cookie = { { name = "sid", orig = "sid", kind = "cookie" },
        { name = "prefs", orig = "prefs", kind = "cookie" } } } }
      local headers = ctx.utility.prepare_headers(ctx)
      assert.are.same({ "a,b", "0.3333333333333333" }, { headers["x-tags"], headers["x-rate"] })
      assert.are.equal("a=1; sid=0.3333333333333333; sid=2026-01-02T03%3A04%3A05%2B09%3A00; b=3",
        headers["Cookie"] or headers["cookie"])
    end)

    it("a cookie argument goes out as text, whatever the call or a hook gives", function()
      local open = setmetatable({ a = 1 }, { __tojson = function() return '["x","y"]' end })
      for _, case in ipairs({
        { "a b", "sid=a%20b" }, { day(), "sid=2026-01-02T03%3A04%3A05%2B09%3A00" }, { open, "sid=x; sid=y" },
        { table.pack(1, nil, true), "sid=1; sid=; sid=true" }, { { b = 2.5, a = true }, "a=true; b=2.5" },
        { labelled("5 EUR", { low = 1 }), "sid=5%20EUR" }, { {}, nil }, { json.null, nil }, { nil, nil },
      }) do
        assert.are.equal(case[2], cookie_of("sid", case[1]))
      end
    end)

    it("a raw request refuses a value that has no text, names its place, and sends nothing", function()
      local run = askable()
      for _, case in ipairs(without_text()) do
        local val, at, kind = table.unpack(case)
        for where, args in pairs({
          params = { path = "x/{v}", params = { v = val } }, query = { path = "x", query = { q = 1, v = val } },
          headers = { path = "x", headers = { v = val } }, control = { path = "x", ctrl = { headers = { v = val } } },
        }) do
          local _, err = run.client:prepare(args)
          local res = run.client:direct(args)
          assert.are.same({ no_text("v" .. at, kind), no_text("v" .. at, kind), false },
            { refusal(err), refusal(res.err), res.ok }, where)
        end
      end
      assert.is_nil(run.url)
      run.client:direct({ path = "x", query = { v = labelled("5 EUR", { a = 1 }) } })
      assert.are.equal("x?a=1", string.match(run.url, "x%?.*$"))
      local _, err = run.client:prepare({ path = "x", query = { v = labelled("5 EUR", { a = thread() }) } })
      assert.are.equal(no_text("v.a", "thread"), refusal(err), "a query has an object's fields")
    end)

    it("a list or a map inside another goes out as its JSON text", function()
      local held = '{"d":"' .. DAY .. '","n":null,"t":"a\\"b, c"}'
      for _, case in ipairs({
        { { a = { b = 1 } }, { "a", '{"b":1}' }, { { "a", '{"b":1}' } } },
        { { { a = 1 }, 2 }, { '{"a":1}', "2" }, { { "q", '{"a":1}' }, { "q", "2" } } },
        { { { 1, 2 }, array(3) }, { "[1,2]", "[3]" }, { { "q", "[1,2]" }, { "q", "[3]" } } },
        { { a = { 1, 2.5 } }, { "a", "[1,2.5]" }, { { "a", "[1,2.5]" } } },
        { { array(), {} }, { "[]", "{}" }, { { "q", "[]" }, { "q", "{}" } } },
        { { { t = 'a"b, c', n = json.null, d = day() } }, { held }, { { "q", held } } },
        { home({ a = { { n = labelled("5 EUR", { of = 5 }) } } }), { "a", '[{"n":{"of":5}}]' }, { { "a", '[{"n":{"of":5}}]' } } },
        { { { a = print, b = 0 / 0 } }, { '{"b":null}' }, { { "q", '{"b":null}' } } },
        { { labelled("5 EUR", { of = 5 }), 2 }, { "5 EUR", "2" }, { { "q", "5 EUR" }, { "q", "2" } } },
        { { a = labelled("5 EUR", { of = 5 }) }, { "a", "5 EUR" }, { { "a", "5 EUR" } } },
      }) do
        local given, items, query = table.unpack(case)
        local path, pairs_ = {}, {}
        for at, item in ipairs(items) do path[at] = vs.escurl(item) end
        for at, pair in ipairs(query) do pairs_[at] = pair[1] .. "=" .. vs.escurl(pair[2]) end
        local out = asked({ path = "x/{id}", params = { id = given }, query = { q = given }, headers = { ["x-a"] = given } })
        assert.are.same({ table.concat(path, ",") .. "?" .. table.concat(pairs_, "&"), table.concat(items, ","),
          table.concat(pairs_, "; ") }, { string.match(out[2], ".*/x/(.*)$"), out[3], cookie_of("q", given) })
      end
    end)

    -- The query of a request whose one argument is declared so, or the refusal.
    local function query_of(val, style, explode)
      local ctx = base_ctx({ opname = "load" })
      ctx.point = { args = { query = { { name = "q", orig = "q", style = style, explode = explode } } } }
      ctx.spec = Spec.new({ base = "http://h", path = "a", query = { q = val } })
      local fetchdef, err = ctx.utility.make_fetch_def(ctx)
      return err ~= nil and refusal(err) or (string.gsub(fetchdef.url, "^[^?]*%?", ""))
    end

    it("and so it does under every style of a query", function()
      local one, two = vs.escurl('{"b":1}'), vs.escurl("[1,2]")
      local given = { a = { b = 1 }, c = { 1, 2 } }
      assert.are.equal("q=a," .. one .. ",c," .. two, query_of(given, "form", false))
      assert.are.equal("a=" .. one .. "&c=" .. two, query_of(given))
      for style, between in pairs({ form = ",", spaceDelimited = "%20", pipeDelimited = "%7C", tabDelimited = "%09" }) do
        assert.are.equal("q=" .. table.concat({ one, two, "3" }, between), query_of({ { b = 1 }, { 1, 2 }, 3 }, style, false))
      end
    end)

    it("under deepObject a list of plain values in a map is its items", function()
      for _, case in ipairs({
        { { 500, 1000 }, "500,1000" }, { array("Brand", "a, b"), "Brand,a, b" }, { { 1, json.null, true }, "1,true" },
        { { labelled("5 EUR", { of = 5 }), day() }, "5 EUR," .. DAY }, { json.null, "" },
      }) do
        assert.are.equal("q%5Ba%5D=" .. vs.escurl(case[2]) .. "&q%5Bz%5D=1", query_of({ a = case[1], z = 1 }, "deepObject"))
      end
      for _, none in ipairs({ array(), { json.null } }) do
        assert.are.equal("q%5Bz%5D=1", query_of({ a = none, z = 1 }, "deepObject"))
      end
      assert.are.equal(no_text("q.a.1", "thread"), query_of({ a = { 1, thread() } }, "deepObject"))
    end)

    it("under deepObject a list or a map goes out in brackets, and so it does in a form and a multipart body", function()
      local null, form = json.null, codec.form and require("utility.codec.form")
      -- A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
      for _, case in ipairs({
        { "x y", "q=x y" }, { { b = 1, ["c d"] = "x y" }, "q[b]=1&q[c d]=x y" }, { { b = { d = { e = true }, c = 2 } }, "q[b][c]=2&q[b][d][e]=true" },
        { { "x y", 2, false }, "q[]=x y&q[]=2&q[]=false" }, { { { b = "p", c = 2 }, { b = "r" } }, "q[0][b]=p&q[0][c]=2&q[1][b]=r" },
        { { 1, { b = 2 }, "c" }, "q[0]=1&q[1][b]=2&q[2]=c" }, { { { 1, 2 }, array(3) }, "q[0][]=1&q[0][]=2&q[1][]=3" },
        { { b = { 1, "x y" }, c = false }, "q[b][]=1&q[b][]=x y&q[c]=false", "q[b]=1,x y&q[c]=false" },
        { { b = { c = { 1, 2 } } }, "q[b][c][]=1&q[b][c][]=2" },
        { { b = { { c = 1, d = { 2, 3 } }, 4 } }, "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4" },
        { { b = { { 1 }, 2 } }, "q[b][0][]=1&q[b][1]=2" }, { { null, 1 }, "q[]=1" }, { { null, { b = 1, c = null } }, "q[1][b]=1" },
        { { b = null, c = { d = null }, e = { null } }, "", "q[b]=" }, { {}, "" }, { array(), "" },
        { { b = {}, c = array(), d = { {} } }, "" }, { { b = "", c = { "" } }, "q[b]=&q[c][]=", "q[b]=&q[c]=" },
        { { b = day(), c = { { d = 9007199254740992 } } }, "q[b]=" .. DAY .. "&q[c][0][d]=9007199254740992" },
        { labelled("a list", { labelled("5 EUR", { of = 5 }), { d = labelled("6 EUR", { of = 6 }) } }),
          "q[0][of]=5&q[1][d][of]=6", "q[0]=5 EUR&q[1][d]=6 EUR" },
      }) do
        local val, sent, asks = case[1], case[2], case[3] or case[2]
        for _, explode in ipairs({ true, false }) do
          local want = string.gsub(asks, "[^=&]+", vs.escurl)
          assert.are.equal(want ~= "" and want or "http://h/a", query_of(val, "deepObject", explode))
        end
        if codec.form ~= nil then
          assert.are.equal((string.gsub(sent, "[^=&]+", form.form_escape)), recorded({ q = val }, "form", nil, "deepObject"))
        end
        if codec.multipart ~= nil then
          local body, parts = recorded({ q = val }, "multipart", nil, "deepObject"), {}
          local edge = string.gsub(string.match(body, "^[^\r]*"), "%-%-$", "")
          for name, part in string.gmatch(sent, "([^&]-)=([^&]*)") do
            parts[#parts + 1] = edge .. '\r\nContent-Disposition: form-data; name="' .. name .. '"\r\n\r\n' .. part .. "\r\n"
          end
          assert.are.equal(table.concat(parts) .. edge .. "--\r\n", body)
        end
      end
      assert.are.equal(no_text("q.a.0.b", "thread"), query_of({ a = { { b = thread() } } }, "deepObject"))
      for _, kind in ipairs({ "form", "multipart" }) do
        for _, case in ipairs(codec[kind] == nil and {} or
          { { { q = { { b = thread() } } }, "q.0.b", "thread" }, { { file = { b = binary.bytes("x") } }, "file.b", "BinarySource" } }) do
          assert.are.equal(no_form(case[2], case[3]), recorded(case[1], kind, nil, "deepObject"))
        end
      end
    end)

    local has_socket, http = pcall(require, "socket.http")
    ;(has_socket and it or pending)("the SDK's own transport writes what a hook left as text", function()
      local client = askable({ system = false }).client
      local utility = client:get_root_ctx().utility
      local arrived, real = nil, http.request
      http.request = function(request)
        local parts = {}
        for chunk in request.source do parts[#parts + 1] = chunk end
        request.sink("{}")
        arrived = { table.concat(parts), request.headers }
        return 1, 200, {}
      end
      local function over(body, headers)
        local ctx = utility.make_context({ opname = "load", client = client, utility = utility }, client:get_root_ctx())
        local _, err = utility.fetcher(ctx, "http://h/x", { method = "POST", body = body, headers = headers or {} })
        assert.is_nil(err)
        return arrived[1], arrived[2]
      end
      local function pieces()
        local left = { "a", "b" }
        return function() return table.remove(left, 1) end
      end
      local ok, err = pcall(function()
        local text, headers = over(pieces(), { ["x-a"] = { "a", 1 }, ["x-b"] = true, ["x-c"] = json.null, ["x-d"] = false })
        assert.are.same({ "ab", "a,1", "true", "chunked" },
          { text, headers["x-a"], headers["x-b"], headers["transfer-encoding"] })
        assert.are.same({}, { headers["x-c"], headers["x-d"], headers["content-length"] })
        text, headers = over(pieces(), { ["Content-Length"] = "2" })
        assert.are.same({ "ab" }, { text, headers["transfer-encoding"] })
        local path = string.sub(debug.getinfo(1, "S").source, 2)
        local whole = assert(io.open(path, "rb"))
        text, headers = over(assert(io.open(path, "rb")))
        assert.is_true(whole:read("a") == text, "the file did not arrive whole")
        assert.are.equal(tostring(#text), headers["content-length"])
        whole:close()
        assert.are.same({ '{"at":"' .. DAY .. '"}', "5" }, { (over({ at = day() })), (over(5)) })
      end)
      http.request = real
      if not ok then error(err, 0) end
    end)

    it("a direct call refuses an argument that holds no names, and sends nothing", function()
      local run, names = askable(), " takes names with their values, got "
      for _, case in ipairs({
        { "path", " takes a map of arguments, got string" }, { 1, " takes a map of arguments, got number" },
        { { "path", "x" }, " takes a map of arguments, got a list" }, { binary.bytes("x"), " takes a map of arguments, got BinarySource" },
        { { headers = "X-A: 1" }, ' "headers"' .. names .. "string" }, { { headers = { "X-A: 1" } }, ' "headers"' .. names .. "a list" },
        { { headers = { { "X-A", 1, 2 } } }, ' "headers"' .. names .. "a list" }, { { headers = binary.bytes("x") }, ' "headers"' .. names .. "BinarySource" },
        { { query = 5 }, ' "query"' .. names .. "number" }, { { params = print }, ' "params"' .. names .. "function" },
        { { params = { { {}, 1 } } }, ' "params"' .. names .. "a list" },
      }) do
        local _, err = run.client:prepare(case[1])
        for _, refused in ipairs({ err, run.client:direct(case[1]).err }) do
          assert.are.equal("request_args_invalid: raw request:" .. case[2], coded(refused))
        end
      end
      assert.is_nil(run.url)
    end)

    it("a GraphQL request reads its variables so", function()
      local run = askable()
      run.client:graphql("{a}", giving({ { "at", day() } }))
      assert.are.equal('{"query":"{a}","variables":{"at":"' .. DAY .. '"}}', run.fetchdef.body)
      run.client:graphql("{a}", json.null)
      assert.are.equal('{"query":"{a}","variables":{}}', run.fetchdef.body)
    end)

    it("the options of names take the same forms, in test mode too", function()
      for _, id in ipairs({ "headers", "params", "server.variable" }) do
        if not optionmod.OPTION[id].active then return pending("this SDK settles " .. id .. " itself") end
      end
      local function options(held)
        return { base = "{host}/r", headers = held({ ["x-a"] = "one" }), params = held({ id = 7 }),
          server = { variable = held({ host = "http://v.test" }) } }
      end
      local wanted = asked({ path = "x/{id}" }, options(function(held) return held end))
      assert.are.same({ "GET", "http://v.test/r/x/7", "one" }, wanted)
      for form, held in pairs({ objects = home, ["locked objects"] = locked,
          ["own pairs"] = function(held) return giving({ { next(held) } }) end,
          ["lists of pairs"] = function(held) return { { next(held) } } end,
          ["text objects"] = function(held)
            local name, val = next(held)
            return { [name] = labelled(tostring(val)) }
          end,
          ["text objects with fields"] = function(held)
            local name, val = next(held)
            return { [name] = labelled(tostring(val), { n = 1 }) }
          end }) do
        assert.are.same(wanted, asked({ path = "x/{id}" }, options(held)), form)
      end
      assert.is_nil(asked({ path = "x/{id}", headers = { ["x-a"] = json.null } }, options(home))[3])
      local client = sdk.test({}, runner.at_path({ params = locked({ id = day() }) }))
      assert.are.equal("x/2026-01-02T03%3A04%3A05%2B09%3A00", string.match(client:prepare({ path = "x/{id}" }).url, "x/.*$"))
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
        assert.are.equal(case[1], res.err.status)
      end
    end)

    it("a failed GraphQL request gives the code of the kind its server names", function()
      for _, case in ipairs({
        { { type = "NOT_FOUND", message = "No such thing" }, "request_notfound", true },
        { { extensions = { code = "THROTTLED" }, message = "Too fast" }, "request_ratelimit", false },
        { { message = "No kind" }, "request_graphql", false },
      }) do
        local first, code, missing = case[1], case[2], case[3]
        local answer = json.encode({ data = json.null, errors = { first } })
        local res = client_of(200, "application/json", answer):graphql("query { a }")
        assert.are.same({ false, code, 200, missing, "ProjectNameSDK: graphql: " .. first.message },
          { res.ok, res.err.code, res.err.status, res.err:not_found(), tostring(res.err) })
      end
    end)
  end)
end)
